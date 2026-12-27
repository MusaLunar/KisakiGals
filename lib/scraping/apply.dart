/// 刮削结果落库：把合并后的元数据写入 Game，并为每个提供数据的源
/// 登记 game_sources 评分记录（支持字段锁、仅补缺失项、按字段来源优先级与手工标签保护）。
library;

import '../core/title_cleaner.dart';
import '../core/utils.dart';
import '../data/game_repository.dart';
import '../data/models.dart';
import 'metadata_fetcher.dart';
import 'scraped_game.dart';

class ScrapeApplier {
  final GameRepository repo;
  final MetadataFetcher fetcher;
  const ScrapeApplier(this.repo, this.fetcher);

  /// [all]: mergeAcrossSources / mergeGroup 的返回（[0] 为合并结果，后续为各源详情）。
  /// [backgroundPick]: 用户选择的背景图 URL；空串表示纯色（清除）；null 表示保持不变。
  /// [fillMissingOnly]: 仅补全当前为空的字段，绝不覆盖已有值。
  /// [allowedFields]: 仅允许更新的字段白名单（null 表示全部字段）。
  /// [policy]: 可选按字段来源优先级策略（KG-06），非空时按该策略重新组合 [all]。
  Future<void> apply(
    Game game,
    List<ScrapedGame> all, {
    String? backgroundPick,
    bool onlyIfUnchanged = false,
    bool fillMissingOnly = false,
    Set<String>? allowedFields,
    FieldSourcePolicy? policy,
  }) async {
    if (all.isEmpty) return;
    final merged = (policy != null && all.length > 1)
        ? policy.compose(all)
        : all.first;

    bool canWrite(String field, {required bool isCurrentlyEmpty}) {
      if (game.lockedFields.contains(field)) return false;
      if (allowedFields != null && !allowedFields.contains(field)) return false;
      if (fillMissingOnly && !isCurrentlyEmpty) return false;
      return true;
    }

    if (merged.name.isNotEmpty &&
        canWrite(MetadataFields.name, isCurrentlyEmpty: game.name.trim().isEmpty)) {
      game.name = merged.name;
    }
    if (merged.nameCn.isNotEmpty &&
        canWrite(MetadataFields.nameCn,
            isCurrentlyEmpty: game.nameCn.trim().isEmpty)) {
      game.nameCn = merged.nameCn;
    }
    if (merged.aliases.isNotEmpty &&
        canWrite(MetadataFields.aliases, isCurrentlyEmpty: game.aliases.isEmpty)) {
      game.aliases = merged.aliases;
    }
    if (merged.developer.isNotEmpty &&
        canWrite(MetadataFields.developer,
            isCurrentlyEmpty: game.developer.trim().isEmpty)) {
      game.developer = merged.developer;
    }
    if (merged.releaseDate.isNotEmpty &&
        canWrite(MetadataFields.releaseDate,
            isCurrentlyEmpty: game.releaseDate.trim().isEmpty)) {
      game.releaseDate = merged.releaseDate;
    }
    if (merged.summary.isNotEmpty &&
        canWrite(MetadataFields.summary,
            isCurrentlyEmpty: game.summary.trim().isEmpty)) {
      game.summary = merged.summary;
    }
    if (merged.nsfw &&
        canWrite(MetadataFields.nsfw, isCurrentlyEmpty: !game.nsfw)) {
      game.nsfw = true;
    }
    if (merged.screenshots.isNotEmpty && game.screenshots.isEmpty) {
      game.screenshots = merged.screenshots;
    } else if (merged.screenshots.isNotEmpty && !fillMissingOnly) {
      game.screenshots = merged.screenshots;
    }

    if (canWrite(MetadataFields.cover,
        isCurrentlyEmpty: game.coverPath.trim().isEmpty)) {
      final cover = await fetcher.downloadCover(merged, game.id!);
      if (cover.isNotEmpty) game.coverPath = cover;
    }

    if (backgroundPick != null &&
        canWrite(MetadataFields.background,
            isCurrentlyEmpty: game.backgroundUrl.trim().isEmpty)) {
      if (backgroundPick.isEmpty) {
        game.backgroundUrl = '';
      } else {
        final local =
            await fetcher.downloadImage(backgroundPick, 'bg_${game.id}');
        if (local.isNotEmpty) game.backgroundUrl = local;
      }
    }

    if (onlyIfUnchanged) {
      // A background fetch may finish after a local edit or a play session.
      final row = game.toRow();
      final changes = {
        for (final key in [
          'name',
          'name_cn',
          'aliases',
          'developer',
          'release_date',
          'summary',
          'nsfw',
          'screenshots',
          'cover_path'
        ])
          key: row[key],
        'updated_at': DateTime.now().toIso8601String()
      };
      final count = await repo.db.update('games', changes,
          where: 'id = ? AND updated_at = ?',
          whereArgs: [game.id, game.updatedAt.toIso8601String()]);
      if (count == 0) throw StateError('游戏资料已更改，保留当前版本');
    } else {
      await repo.updateGame(game);
    }

    // 标签写入：尊重 tags 字段锁，同时永远保留用户手工添加的标签（source == 'manual'）
    if (merged.tags.isNotEmpty && !game.lockedFields.contains(MetadataFields.tags)) {
      final allowTags =
          allowedFields == null || allowedFields.contains(MetadataFields.tags);
      if (allowTags) {
        final existingTags = await repo.tagsOf(game.id!);
        final shouldWriteTags = !fillMissingOnly || existingTags.isEmpty;
        if (shouldWriteTags) {
          final manualTags = existingTags
              .where((t) => t.source == 'manual')
              .toList();
          final mergedMap = <String, TagItem>{};
          for (final t in manualTags) {
            final k = normalizeForMatch(t.name);
            if (k.isNotEmpty) mergedMap[k] = t;
          }
          for (final t in merged.tags) {
            final k = normalizeForMatch(t.name);
            if (k.isEmpty || mergedMap.containsKey(k)) continue;
            mergedMap[k] = TagItem(
              name: t.name,
              weight: t.weight,
              source: merged.source,
            );
          }
          await repo.setTags(game.id!, mergedMap.values.toList());
        }
      }
    }

    // 每个有数据/有评分的源都登记一条记录（详情页显示各平台评分）
    for (final s in all) {
      if (s.source.isEmpty || (s.sourceId.isEmpty && s.rating <= 0)) continue;
      await repo.upsertSource(
        game.id!,
        SourceRecord(
          gameId: game.id!,
          source: s.source,
          sourceId: s.sourceId,
          rating: s.rating,
          voteCount: s.voteCount,
          raw: s.toJson(),
        ),
      );
    }
  }
}
