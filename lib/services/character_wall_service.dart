/// 本地角色收藏、角色墙、声优与厂商回顾服务（KG-16）。
///
/// 关键约束：
/// - 系列作品中同一角色使用明确的来源身份（`source:sourceId`）去重；
/// - 头像按需下载并缓存至数据目录 `characters/`，入库统一保存可迁移的相对路径；
/// - 厂商统计自动遵守 KG-13 的厂商别名合并开关（不改写原库字段）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../core/media_paths.dart';
import '../core/utils.dart';
import '../data/game_repository.dart';
import '../data/models.dart';
import 'game_explore_service.dart';
import 'vocabulary_service.dart';

class VoiceActorStat {
  final String name;
  final List<FavoriteCharacter> characters;
  final List<String> games;

  const VoiceActorStat({
    required this.name,
    required this.characters,
    required this.games,
  });

  int get characterCount => characters.length;
  int get gameCount => games.length;
}

class DeveloperRetrospective {
  final String name;
  final int gameCount;
  final int ratedCount;
  final double averageRating; // 0 = 无评分作品
  final int totalSeconds;
  final List<Game> games;

  const DeveloperRetrospective({
    required this.name,
    required this.gameCount,
    required this.ratedCount,
    required this.averageRating,
    required this.totalSeconds,
    required this.games,
  });
}

class CharacterWallService {
  final GameRepository repo;
  final String dataDir;

  /// 按需限速：记录最近一次头像下载时刻，避免批量触发请求风暴。
  DateTime? _lastDownloadAt;
  final Duration minDownloadInterval;

  CharacterWallService({
    required this.repo,
    required this.dataDir,
    this.minDownloadInterval = const Duration(milliseconds: 250),
  });

  /// 生成稳定的角色跨作去重 ID：
  /// 优先使用外部明确来源 ID（如 `vndb:c1234` / `bangumi:5678`），
  /// 缺来源 ID 时退回归一化角色名 + 主声优组合。
  static String canonicalCharUid({
    required String source,
    required String sourceId,
    required String name,
    String originalName = '',
    List<String> voiceActors = const [],
  }) {
    final src = source.trim().toLowerCase();
    final sid = sourceId.trim().toLowerCase();
    if (src.isNotEmpty && sid.isNotEmpty) {
      return '$src:$sid';
    }
    final baseName = normalizeForMatch(
      originalName.trim().isNotEmpty ? originalName : name,
    ).replaceAll(' ', '');
    final primaryVa = voiceActors.isNotEmpty
        ? normalizeForMatch(voiceActors.first).replaceAll(' ', '')
        : '';
    return 'local:$baseName|$primaryVa';
  }

  /// 从百科角色卡片收藏到本地（离线重启后仍可查看人物、声优与本地缓存头像）。
  Future<FavoriteCharacter> favoriteExploreCharacter(
    ExploreCharacter character, {
    int? gameId,
    required String gameName,
    required String developer,
    required String source,
    String sourceId = '',
    String note = '',
    Future<String?> Function(String url, String destPath)? downloadImage,
  }) async {
    final uid = canonicalCharUid(
      source: source,
      sourceId: sourceId,
      name: character.name,
      originalName: character.originalName,
      voiceActors: character.voiceActors,
    );

    var storedImagePath = '';
    final url = character.imageUrl.trim();
    if (url.isNotEmpty) {
      if (url.startsWith('http://') || url.startsWith('https://')) {
        if (downloadImage != null) {
          final now = DateTime.now();
          if (_lastDownloadAt != null) {
            final gap = now.difference(_lastDownloadAt!);
            if (gap < minDownloadInterval) {
              await Future<void>.delayed(minDownloadInterval - gap);
            }
          }
          _lastDownloadAt = DateTime.now();
          final charDir = p.join(dataDir, 'characters');
          await Directory(charDir).create(recursive: true);
          final hash =
              crypto.sha256.convert(utf8.encode(uid)).toString().substring(0, 16);
          final ext = _imageExt(url);
          final dest = p.join(charDir, 'char_$hash$ext');
          if (!File(dest).existsSync()) {
            try {
              final saved = await downloadImage(url, dest);
              if (saved != null && saved.isNotEmpty && File(saved).existsSync()) {
                storedImagePath = MediaPaths.instance.toStored(saved);
              }
            } catch (_) {}
          } else {
            storedImagePath = MediaPaths.instance.toStored(dest);
          }
        }
      } else {
        storedImagePath = MediaPaths.instance.toStored(url);
      }
    }

    final entry = FavoriteCharacter(
      charUid: uid,
      gameId: gameId,
      gameName: gameName,
      developer: developer,
      name: character.name,
      originalName: character.originalName,
      role: character.role,
      voiceActors: List<String>.of(character.voiceActors),
      imagePath: storedImagePath,
      source: source,
      sourceId: sourceId,
      note: note,
    );
    return repo.upsertFavoriteCharacter(entry);
  }

  /// 切换收藏状态：已收藏则移除，未收藏则入库；返回操作后的收藏状态。
  Future<bool> toggleFavorite(
    ExploreCharacter character, {
    int? gameId,
    required String gameName,
    required String developer,
    required String source,
    String sourceId = '',
    Future<String?> Function(String url, String destPath)? downloadImage,
  }) async {
    final uid = canonicalCharUid(
      source: source,
      sourceId: sourceId,
      name: character.name,
      originalName: character.originalName,
      voiceActors: character.voiceActors,
    );
    if (await repo.isFavoriteCharacter(uid)) {
      await repo.removeFavoriteCharacter(uid);
      return false;
    }
    await favoriteExploreCharacter(
      character,
      gameId: gameId,
      gameName: gameName,
      developer: developer,
      source: source,
      sourceId: sourceId,
      downloadImage: downloadImage,
    );
    return true;
  }

  static String _imageExt(String url) {
    final clean = url.split('?').first.toLowerCase();
    for (final ext in const ['.png', '.webp', '.jpeg', '.jpg']) {
      if (clean.endsWith(ext)) return ext;
    }
    return '.jpg';
  }

  /// 按声优汇总本地收藏角色（倒序）。
  static List<VoiceActorStat> voiceActorStats(
      List<FavoriteCharacter> characters) {
    final byCv = <String, List<FavoriteCharacter>>{};
    for (final c in characters) {
      for (final raw in c.voiceActors) {
        final name = raw.trim();
        if (name.isEmpty) continue;
        (byCv[name] ??= []).add(c);
      }
    }
    final list = <VoiceActorStat>[];
    for (final e in byCv.entries) {
      final games = <String>{
        for (final c in e.value)
          if (c.gameName.trim().isNotEmpty) c.gameName.trim(),
      }.toList()
        ..sort();
      list.add(VoiceActorStat(
        name: e.key,
        characters: e.value,
        games: games,
      ));
    }
    list.sort((a, b) {
      final cmp = b.characterCount.compareTo(a.characterCount);
      if (cmp != 0) return cmp;
      return a.name.compareTo(b.name);
    });
    return list;
  }

  /// 按开发商汇总作品数、均分（排除未评分）与累计游玩时长。
  /// 当 [vocabulary] 启用合并时，自动按 KG-13 厂商规范名归并。
  static List<DeveloperRetrospective> developerRetrospective(
    List<Game> games, {
    VocabularyService? vocabulary,
  }) {
    final groups = <String, List<Game>>{};
    for (final g in games) {
      final rawDev = g.developer.trim();
      if (rawDev.isEmpty) continue;
      final canonical = vocabulary != null
          ? vocabulary.canonicalDeveloper(rawDev)
          : rawDev;
      (groups[canonical] ??= []).add(g);
    }
    final out = <DeveloperRetrospective>[];
    for (final entry in groups.entries) {
      final list = entry.value;
      var totalSec = 0;
      var ratingSum = 0.0;
      var ratedCount = 0;
      for (final g in list) {
        totalSec += g.totalSeconds;
        if (g.userRating > 0) {
          ratingSum += g.userRating;
          ratedCount++;
        }
      }
      out.add(DeveloperRetrospective(
        name: entry.key,
        gameCount: list.length,
        ratedCount: ratedCount,
        averageRating: ratedCount > 0 ? ratingSum / ratedCount : 0.0,
        totalSeconds: totalSec,
        games: list,
      ));
    }
    out.sort((a, b) {
      final cmp = b.gameCount.compareTo(a.gameCount);
      if (cmp != 0) return cmp;
      final tCmp = b.totalSeconds.compareTo(a.totalSeconds);
      if (tCmp != 0) return tCmp;
      return a.name.compareTo(b.name);
    });
    return out;
  }
}
