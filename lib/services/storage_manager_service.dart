/// 本地空间统计与安全缓存/未引用媒体清理服务（KG-11）。
///
/// 安全不变量：
/// - 清理未使用图片前，必须完整汇总 `games.(cover_path, background_url)`、
///   `play_path_nodes.image_path` 与 `favorite_characters.image_path` 的全部引用路径；
/// - 绝不删除任何仍在使用的图片、数据库文件或存档备份。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/media_paths.dart';
import '../data/game_repository.dart';

class StorageBreakdown {
  final int gamesTotalBytes;
  final int coversBytes;
  final int playPathBytes;
  final int charactersBytes;
  final int savesBytes;
  final int backupsBytes;
  final int cacheBytes;
  final List<({int gameId, String title, String directory, int bytes})>
      topGameDirs;

  const StorageBreakdown({
    required this.gamesTotalBytes,
    required this.coversBytes,
    required this.playPathBytes,
    required this.charactersBytes,
    required this.savesBytes,
    required this.backupsBytes,
    required this.cacheBytes,
    required this.topGameDirs,
  });

  int get dataDirMediaAndCacheBytes =>
      coversBytes +
      playPathBytes +
      charactersBytes +
      savesBytes +
      backupsBytes +
      cacheBytes;
}

class CleanUnusedMediaResult {
  final int deletedCacheFiles;
  final int deletedUnusedMediaFiles;
  final int preservedReferencedFiles;
  final int freedBytes;

  const CleanUnusedMediaResult({
    required this.deletedCacheFiles,
    required this.deletedUnusedMediaFiles,
    required this.preservedReferencedFiles,
    required this.freedBytes,
  });
}

class StorageManagerService {
  static String _normKey(String path) =>
      p.normalize(p.absolute(path)).toLowerCase();

  static Future<int> _dirBytes(String dirPath) async {
    final d = Directory(dirPath);
    if (!d.existsSync()) return 0;
    var total = 0;
    try {
      await for (final e in d.list(recursive: true, followLinks: false)) {
        if (e is File) {
          total += await e.length();
        }
      }
    } catch (_) {}
    return total;
  }

  /// 统计数据目录各分区占用及已安装游戏目录占用排行。
  static Future<StorageBreakdown> analyze({
    required GameRepository repo,
    required String dataRoot,
    bool includeGameDirs = true,
  }) async {
    final coversBytes = await _dirBytes(p.join(dataRoot, 'covers'));
    final playPathBytes = await _dirBytes(p.join(dataRoot, 'play_path'));
    final charactersBytes = await _dirBytes(p.join(dataRoot, 'characters'));
    final savesBytes = await _dirBytes(p.join(dataRoot, 'saves'));
    final backupsBytes = await _dirBytes(p.join(dataRoot, 'backups'));
    final cacheBytes = await _dirBytes(p.join(dataRoot, 'cache'));

    var gamesTotal = 0;
    final perGame = <({int gameId, String title, String directory, int bytes})>[];
    if (includeGameDirs) {
      final games = await repo.listGames();
      final seenDirs = <String>{};
      for (final g in games) {
        final dir = g.directory.trim();
        if (dir.isEmpty || !Directory(dir).existsSync()) continue;
        if (!seenDirs.add(_normKey(dir))) continue;
        final size = await _dirBytes(dir);
        gamesTotal += size;
        perGame.add((
          gameId: g.id ?? 0,
          title: g.displayName,
          directory: dir,
          bytes: size,
        ));
      }
      perGame.sort((a, b) => b.bytes.compareTo(a.bytes));
    }

    return StorageBreakdown(
      gamesTotalBytes: gamesTotal,
      coversBytes: coversBytes,
      playPathBytes: playPathBytes,
      charactersBytes: charactersBytes,
      savesBytes: savesBytes,
      backupsBytes: backupsBytes,
      cacheBytes: cacheBytes,
      topGameDirs: perGame.take(20).toList(),
    );
  }

  /// 收集数据库中全部仍在被引用的本机图片绝对路径规范键集合。
  static Future<Set<String>> collectReferencedMediaKeys(
      GameRepository repo) async {
    final keys = <String>{};
    void addPath(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty ||
          trimmed.startsWith('http://') ||
          trimmed.startsWith('https://')) {
        return;
      }
      final resolved = MediaPaths.instance.resolveStored(trimmed);
      if (resolved.isNotEmpty) {
        keys.add(_normKey(resolved));
      }
    }

    final games = await repo.listGames();
    for (final g in games) {
      addPath(g.coverPath);
      addPath(g.backgroundUrl);
      if (g.id != null) {
        final nodes = await repo.playPathOf(g.id!);
        for (final n in nodes) {
          addPath(n.imagePath);
        }
      }
    }
    final favChars = await repo.listFavoriteCharacters();
    for (final c in favChars) {
      addPath(c.imagePath);
    }
    return keys;
  }

  /// 安全清理元数据缓存与未被任何表引用的孤立图片文件。
  static Future<CleanUnusedMediaResult> cleanSafe({
    required GameRepository repo,
    required String dataRoot,
    bool cleanMetadataCache = true,
    bool cleanUnusedMedia = true,
  }) async {
    var deletedCache = 0;
    var deletedUnused = 0;
    var preserved = 0;
    var freed = 0;

    if (cleanMetadataCache) {
      final cacheDir = Directory(p.join(dataRoot, 'cache'));
      if (cacheDir.existsSync()) {
        await for (final e
            in cacheDir.list(recursive: true, followLinks: false)) {
          if (e is File) {
            try {
              final len = await e.length();
              await e.delete();
              deletedCache++;
              freed += len;
            } catch (_) {}
          }
        }
      }
    }

    if (cleanUnusedMedia) {
      final referenced = await collectReferencedMediaKeys(repo);
      for (final sub in const ['covers', 'play_path', 'characters']) {
        final dir = Directory(p.join(dataRoot, sub));
        if (!dir.existsSync()) continue;
        await for (final e in dir.list(recursive: true, followLinks: false)) {
          if (e is! File) continue;
          final key = _normKey(e.path);
          if (referenced.contains(key)) {
            preserved++;
            continue;
          }
          try {
            final len = await e.length();
            await e.delete();
            deletedUnused++;
            freed += len;
          } catch (_) {}
        }
      }
    }

    return CleanUnusedMediaResult(
      deletedCacheFiles: deletedCache,
      deletedUnusedMediaFiles: deletedUnused,
      preservedReferencedFiles: preserved,
      freedBytes: freed,
    );
  }
}
