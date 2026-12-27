/// 批量元数据刷新编排器（KG-05）：限速执行、支持仅补缺失项或指定字段、遵守字段锁、支持取消与失败重试。
library;

import 'dart:async';

import '../core/title_cleaner.dart';
import '../data/game_repository.dart';
import '../data/models.dart';
import '../scraping/apply.dart';
import '../scraping/metadata_fetcher.dart';
import '../scraping/scraped_game.dart';

class BatchRefreshProgress {
  final int total;
  final int completed;
  final int succeeded;
  final int skipped;
  final int failed;
  final String currentTitle;
  final bool cancelled;

  const BatchRefreshProgress({
    required this.total,
    required this.completed,
    required this.succeeded,
    required this.skipped,
    required this.failed,
    this.currentTitle = '',
    this.cancelled = false,
  });
}

class BatchRefreshFailure {
  final int gameId;
  final String title;
  final String reason;

  const BatchRefreshFailure({
    required this.gameId,
    required this.title,
    required this.reason,
  });
}

class BatchRefreshResult {
  final int total;
  final int succeeded;
  final int skipped;
  final List<BatchRefreshFailure> failures;
  final bool cancelled;

  const BatchRefreshResult({
    required this.total,
    required this.succeeded,
    required this.skipped,
    required this.failures,
    required this.cancelled,
  });
}

class BatchMetadataRefresher {
  final GameRepository repo;
  final MetadataFetcher fetcher;
  final Duration requestDelay;

  bool _cancelled = false;

  BatchMetadataRefresher({
    required this.repo,
    required this.fetcher,
    this.requestDelay = const Duration(milliseconds: 250),
  });

  void cancel() {
    _cancelled = true;
  }

  /// 对选中作品依次刷新元数据（按源限速、尊重字段锁与手工标签、支持中途取消）。
  Future<BatchRefreshResult> run(
    List<Game> games, {
    bool fillMissingOnly = true,
    Set<String>? allowedFields,
    FieldSourcePolicy? policy,
    List<String>? onlySources,
    void Function(BatchRefreshProgress progress)? onProgress,
    Future<List<ScrapedGame>> Function(Game game)? customResolve,
  }) async {
    _cancelled = false;
    final applier = ScrapeApplier(repo, fetcher);
    var completed = 0;
    var succeeded = 0;
    var skipped = 0;
    final failures = <BatchRefreshFailure>[];

    for (final item in games) {
      if (_cancelled) break;
      final gid = item.id;
      if (gid == null) {
        skipped++;
        completed++;
        continue;
      }
      onProgress?.call(BatchRefreshProgress(
        total: games.length,
        completed: completed,
        succeeded: succeeded,
        skipped: skipped,
        failed: failures.length,
        currentTitle: item.displayName,
      ));
      try {
        final fresh = await repo.getGame(gid) ?? item;
        if (allowedFields != null &&
            allowedFields.every(fresh.lockedFields.contains)) {
          skipped++;
          completed++;
          continue;
        }
        List<ScrapedGame> scraped;
        if (customResolve != null) {
          scraped = await customResolve(fresh);
        } else {
          scraped = await _resolveForGame(fresh, onlySources: onlySources);
        }
        if (_cancelled) break;
        if (scraped.isEmpty) {
          failures.add(BatchRefreshFailure(
            gameId: gid,
            title: fresh.displayName,
            reason: '未匹配到数据源条目',
          ));
        } else {
          await applier.apply(
            fresh,
            scraped,
            fillMissingOnly: fillMissingOnly,
            allowedFields: allowedFields,
            policy: policy,
          );
          succeeded++;
        }
      } catch (e) {
        failures.add(BatchRefreshFailure(
          gameId: gid,
          title: item.displayName,
          reason: '$e',
        ));
      }
      completed++;
      onProgress?.call(BatchRefreshProgress(
        total: games.length,
        completed: completed,
        succeeded: succeeded,
        skipped: skipped,
        failed: failures.length,
        currentTitle: item.displayName,
        cancelled: _cancelled,
      ));
      if (!_cancelled && completed < games.length && requestDelay > Duration.zero) {
        await Future<void>.delayed(requestDelay);
      }
    }

    return BatchRefreshResult(
      total: games.length,
      succeeded: succeeded,
      skipped: skipped,
      failures: failures,
      cancelled: _cancelled,
    );
  }

  Future<List<ScrapedGame>> _resolveForGame(
    Game game, {
    List<String>? onlySources,
  }) async {
    final gid = game.id;
    if (gid != null) {
      final sources = await repo.sourcesOf(gid);
      final fetched = <ScrapedGame>[];
      for (final s in sources) {
        if (onlySources != null && !onlySources.contains(s.source)) continue;
        if (s.sourceId.trim().isEmpty) continue;
        final hit = await fetcher.adapter(s.source)?.fetchById(s.sourceId);
        if (hit != null) fetched.add(hit);
      }
      if (fetched.isNotEmpty) return fetched;
    }
    final kw = TitleCleaner.clean(
      game.name.trim().isNotEmpty ? game.name : game.nameCn,
    );
    if (kw.isEmpty) return const [];
    final groups = await fetcher.searchGrouped(kw, only: onlySources);
    if (groups.isEmpty || groups.first.bestScore < 55) return const [];
    return fetcher.mergeGroup(groups.first);
  }
}
