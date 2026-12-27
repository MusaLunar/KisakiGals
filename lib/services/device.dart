/// 设备识别与可移植路径。
///
/// 目标：把数据库拷到另一台电脑（或换盘符/换目录）后，**不改动用户手动
/// 指定的游戏路径**，而是自动按「库根 + 相对路径」或「目录名搜索」重新定位。
///
/// 识别方式：Windows 安装唯一标识 MachineGuid（注册表），失败则退化为
/// 数据目录里持久化的随机 UUID。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../data/models.dart';
import '../data/settings_store.dart';

class DeviceInfo {
  final String id;
  final String name;
  const DeviceInfo(this.id, this.name);
}

/// 当前设备标识（缓存）。
class DeviceIdentity {
  static Future<DeviceInfo>? _pending;

  static Future<DeviceInfo> current(SettingsStore settings) =>
      _pending ??= _read(settings).onError((Object error, StackTrace trace) {
        _pending = null;
        Error.throwWithStackTrace(error, trace);
      });

  static Future<DeviceInfo> _read(SettingsStore settings) async {
    var id = '';
    try {
      final r = await Process.run('reg', [
        'query',
        r'HKLM\SOFTWARE\Microsoft\Cryptography',
        '/v',
        'MachineGuid',
      ]);
      if (r.exitCode == 0) {
        final m = RegExp(r'MachineGuid\s+REG_SZ\s+(\S+)')
            .firstMatch(r.stdout.toString());
        if (m != null) id = m.group(1)!.trim();
      }
    } catch (_) {}
    // 兜底：设置里持久化一个随机 ID（同一数据目录稳定）
    if (id.isEmpty) {
      id = await settings.getString(SettingsStore.kDeviceId, '');
      if (id.isEmpty) {
        id = 'dev-${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}';
        await settings.setString(SettingsStore.kDeviceId, id);
      }
    }
    final name = Platform.localHostname;
    return DeviceInfo(id, name);
  }
}

class RelocateResult {
  final List<String> relocated;
  final List<String> missing;
  const RelocateResult(this.relocated, this.missing);
}

/// 库根目录管理 + 缺失路径重定位。
class PathRelocator {
  final SettingsStore settings;
  final GameRepositoryLike repo;
  const PathRelocator(this.settings, this.repo);

  /// 已知库根（游戏目录的上级目录），存 settings 的 JSON 数组。
  /// 解析失败时退化为按换行分隔（容错历史/手工写入的格式）。
  Future<List<String>> roots() async {
    final raw = await settings.getString(SettingsStore.kLibraryRoots, '[]');
    if (raw.trim().isEmpty) return [];
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        return [
          for (final e in list)
            if (e.toString().trim().isNotEmpty) e.toString().trim()
        ];
      }
    } catch (_) {
      // 例如路径含未转义反斜杠：按分隔符容错解析
    }
    return [
      for (final part in raw.split(RegExp(r'[\r\n;]+')))
        if (part.replaceAll(RegExp(r'[\[\]"]'), '').trim().isNotEmpty)
          part.replaceAll(RegExp(r'[\[\]"]'), '').trim()
    ];
  }

  Future<void> rememberRoot(String gameDirectory) async {
    if (gameDirectory.isEmpty) return;
    final parent = p.dirname(gameDirectory);
    if (parent.isEmpty) return;
    final list = await roots();
    if (list.contains(parent)) return;
    list.add(parent);
    await settings.setString(
        SettingsStore.kLibraryRoots, jsonEncode(list.take(20).toList()));
  }

  /// 计算相对已知根的路径（找不到匹配根则返回空）。
  Future<String> relativeFor(String path) async =>
      _relative(path, await roots());

  String _relative(String path, List<String> roots) {
    for (final root in roots) {
      if (path.toLowerCase().startsWith(root.toLowerCase())) {
        final rel = p.relative(path, from: root);
        if (!rel.startsWith('..')) return rel;
      }
    }
    return '';
  }

  /// 为一部游戏补齐设备/相对路径信息（添加或编辑保存时调用）。
  Future<Game> stamp(Game game) async {
    final info = await DeviceIdentity.current(settings);
    game.deviceId = info.id;
    game.dirName = game.directory.isEmpty ? '' : p.basename(game.directory);
    if (game.directory.isNotEmpty) {
      await rememberRoot(game.directory);
      game.relPath = await relativeFor(game.directory);
    }
    return game;
  }

  /// 重定位所有「可执行文件已不存在」的游戏。返回结果供 UI 提示。
  Future<RelocateResult> relocateMissing(
      {List<String> monitored = const []}) async {
    final store = repo;
    final games = store is GameLocationStore
        ? await store.gamesForRelocation()
        : await store.allGames();
    if (games.isEmpty) return const RelocateResult([], []);
    bool watched(String path) =>
        monitored.any((root) => p.equals(path, root) || p.isWithin(root, path));
    final rootsList = (await roots()).where((path) => !watched(path)).toList();
    final changes = await _scanLocations(games, rootsList);
    final relocated = <String>[];
    final missing = <String>[];

    for (final (index, found) in changes) {
      final g = games[index];
      if (watched(g.directory) || (found != null && watched(found.$1))) {
        continue;
      }
      if (found == null) {
        missing.add(g.displayName);
        continue;
      }
      final previous = g.exePath;
      g.directory = found.$1;
      g.exePath = found.$2;
      g.deviceId = (await DeviceIdentity.current(settings)).id;
      g.dirName = p.basename(found.$1);
      g.relPath = _relative(found.$1, rootsList);
      if (store is GameLocationStore) {
        if (!await store.updateLocation(g, previous)) continue;
      } else {
        await store.updateGame(g);
      }
      relocated.add(g.displayName);
    }
    return RelocateResult(relocated, missing);
  }
}

// 在后台隔离区检查磁盘。库根按需扫描一次，结果不跨任务复用。
Future<List<(int, (String, String)?)>> _scanLocations(
        List<Game> games, List<String> roots) =>
    Isolate.run(() {
      final scanner = _DirectorySearch(roots);
      final changes = <(int, (String, String)?)>[];
      for (var i = 0; i < games.length; i++) {
        final g = games[i];
        if (g.exePath.isNotEmpty && !File(g.exePath).existsSync()) {
          changes.add((i, scanner._resolve(g)));
        }
      }
      return changes;
    });

class _DirectorySearch {
  final List<String> rootsList;
  final _indexes = <String, Map<String, List<String>>>{};
  _DirectorySearch(this.rootsList);

  /// 定位策略：① 相对路径 + 已知根 ② 按目录名在已知根下搜索（≤3 层）
  /// ③ 按 exe 文件名在已知根下搜索。
  (String, String)? _resolve(Game g) {
    final exeName = p.basename(g.exePath);
    final dirName = g.dirName.isNotEmpty
        ? g.dirName
        : (g.directory.isEmpty ? '' : p.basename(g.directory));

    // ① 相对路径
    if (g.relPath.isNotEmpty) {
      for (final root in rootsList) {
        final dir = p.normalize(p.join(root, g.relPath));
        final exe = p.normalize(p.join(dir, exeName));
        if (File(exe).existsSync()) return (dir, exe);
      }
    }
    // ②③ 按目录名 / exe 名搜索
    if (dirName.isEmpty && exeName.isEmpty) return null;
    for (final root in rootsList) {
      if (dirName.isEmpty) continue;
      final names =
          _indexes.putIfAbsent(root, () => _indexRoot(p.normalize(root)));
      for (final dir in names[dirName.toLowerCase()] ?? const <String>[]) {
        final exe = p.join(dir, exeName);
        if (File(exe).existsSync()) return (dir, exe);
        final alt = _pickExe(dir);
        if (alt.isNotEmpty) return (dir, alt);
      }
    }
    return null;
  }

  Map<String, List<String>> _indexRoot(String root) {
    final names = <String, List<String>>{};
    void visit(String dir, int depth) {
      (names[p.basename(dir).toLowerCase()] ??= []).add(dir);
      if (depth >= 3) return;
      try {
        for (final child in Directory(dir).listSync(followLinks: false)) {
          if (child is! Directory) continue;
          final name = p.basename(child.path);
          if (name.startsWith('.') ||
              name == 'Windows' ||
              name == r'$Recycle.Bin') {
            continue;
          }
          visit(child.path, depth + 1);
        }
      } on FileSystemException {
        // 跳过不可访问的子目录，保留其他已找到的候选。
      }
    }

    visit(root, 0);
    return names;
  }

  String _pickExe(String dir) {
    try {
      final exes = Directory(dir)
          .listSync(followLinks: false)
          .whereType<File>()
          .where((f) => f.path.toLowerCase().endsWith('.exe'))
          .toList();
      if (exes.length == 1) return exes.first.path;
    } catch (_) {}
    return '';
  }
}

/// 供 [PathRelocator] 使用的最小仓储接口（便于测试替身）。
abstract class GameRepositoryLike {
  Future<List<Game>> allGames();
  Future<void> updateGame(Game g);
}

/// SQLite 仓储可仅查询和条件更新路径，后台扫描不会覆盖编辑页的其他字段。
abstract interface class GameLocationStore implements GameRepositoryLike {
  Future<List<Game>> gamesForRelocation();
  Future<bool> updateLocation(Game game, String previousExe);
}
