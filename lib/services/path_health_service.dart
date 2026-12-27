/// 离线卷识别与失效路径巡检服务（KG-05）。
///
/// 区分「移动硬盘/网络盘未挂载（整卷离线）」与「磁盘在线但可执行文件确实丢失」，
/// 避免拔掉移动硬盘后误报整盘失效，始终先预览再由用户决定后续动作。
library;

import 'dart:io';

import '../data/models.dart';

enum PathIssueKind {
  healthy,
  noPath,
  offlineVolume,
  missingExecutable,
}

class PathHealthItem {
  final Game game;
  final PathIssueKind kind;
  final String volumeRoot;
  final String detail;

  const PathHealthItem({
    required this.game,
    required this.kind,
    this.volumeRoot = '',
    this.detail = '',
  });
}

class PathHealthReport {
  final int totalChecked;
  final int healthyCount;
  final int noPathCount;
  final List<PathHealthItem> offlineVolumeItems;
  final List<PathHealthItem> missingExeItems;
  final Set<String> offlineVolumes;

  const PathHealthReport({
    required this.totalChecked,
    required this.healthyCount,
    required this.noPathCount,
    required this.offlineVolumeItems,
    required this.missingExeItems,
    required this.offlineVolumes,
  });
}

class PathHealthService {
  /// 提取 Windows 盘符根（如 `E:\`）或 UNC 共享根（`\\host\share\`）。
  static String extractVolumeRoot(String rawPath) {
    final s = rawPath.trim().replaceAll('/', r'\');
    if (s.length >= 2 && s[1] == ':') {
      return '${s[0].toUpperCase()}:\\';
    }
    if (s.startsWith(r'\\')) {
      final parts = s.substring(2).split(r'\').where((e) => e.isNotEmpty).toList();
      if (parts.length >= 2) {
        return '\\\\${parts[0]}\\${parts[1]}\\';
      }
    }
    if (s.startsWith('/')) return '/';
    return '';
  }

  /// 对游戏库做只读路径健康巡检（测试可注入 [volumeExistsFn] 与 [fileExistsFn]）。
  static Future<PathHealthReport> inspect(
    List<Game> games, {
    bool Function(String volumeRoot)? volumeExistsFn,
    bool Function(String filePath)? fileExistsFn,
  }) async {
    final volExists = volumeExistsFn ?? (v) => Directory(v).existsSync();
    final fileExists = fileExistsFn ?? (f) => File(f).existsSync();
    final volumeCache = <String, bool>{};
    final offlineItems = <PathHealthItem>[];
    final missingItems = <PathHealthItem>[];
    final offlineVolumes = <String>{};
    var healthy = 0;
    var noPath = 0;

    for (final g in games) {
      final exe = g.exePath.trim();
      final dir = g.directory.trim();
      if (exe.isEmpty && dir.isEmpty) {
        noPath++;
        continue;
      }
      final target = exe.isNotEmpty ? exe : dir;
      final vol = extractVolumeRoot(target);
      if (vol.isNotEmpty) {
        final online = volumeCache.putIfAbsent(vol, () {
          try {
            return volExists(vol);
          } catch (_) {
            return false;
          }
        });
        if (!online) {
          offlineVolumes.add(vol);
          offlineItems.add(PathHealthItem(
            game: g,
            kind: PathIssueKind.offlineVolume,
            volumeRoot: vol,
            detail: '磁盘 $vol 当前离线（移动硬盘或网络盘未连接）',
          ));
          continue;
        }
      }
      final exists = exe.isNotEmpty
          ? _safeCheck(() => fileExists(exe))
          : _safeCheck(() => Directory(dir).existsSync());
      if (exists) {
        healthy++;
      } else {
        missingItems.add(PathHealthItem(
          game: g,
          kind: PathIssueKind.missingExecutable,
          volumeRoot: vol,
          detail: exe.isNotEmpty ? '启动程序不存在：$exe' : '游戏目录不存在：$dir',
        ));
      }
    }

    return PathHealthReport(
      totalChecked: games.length,
      healthyCount: healthy,
      noPathCount: noPath,
      offlineVolumeItems: offlineItems,
      missingExeItems: missingItems,
      offlineVolumes: offlineVolumes,
    );
  }

  static bool _safeCheck(bool Function() fn) {
    try {
      return fn();
    } catch (_) {
      return false;
    }
  }
}
