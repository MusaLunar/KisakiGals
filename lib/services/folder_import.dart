/// Explicit watch roots are independent of the path repair history.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/constants.dart';
import '../core/utils.dart';
import '../data/game_repository.dart';
import '../data/models.dart';
import '../data/settings_store.dart';
import '../scraping/apply.dart';
import '../scraping/metadata_fetcher.dart';
import 'device.dart';

String pathKey(String path) => p.normalize(p.absolute(path)).toLowerCase();
String _titleKey(String s) => normalizeForMatch(s).replaceAll(' ', '');

class WatchFolder {
  final String path;
  final bool automatic;
  final bool online;
  const WatchFolder(this.path, {this.automatic = false, this.online = true});
  String get key => pathKey(path);
  Map<String, dynamic> toJson() => {'path': path, 'automatic': automatic, 'online': online};
}

class ImportCandidate {
  final String root;
  final List<String> programs;
  final String key;
  final String signature;
  final bool uncertain;
  String title;
  String exe;
  List<Game> matches = [];
  Game? link;
  bool selected = false;
  bool separate = false;
  bool online = true;
  ImportCandidate(this.root, this.programs, this.title, this.signature, this.uncertain)
      : exe = programs.first,
        key = pathKey(programs.first);
  String get folder => p.dirname(exe);
  bool get needsChoice => matches.isNotEmpty && link == null && !separate;
}

class FolderScan {
  final List<ImportCandidate> games = [];
  final List<String> failed = [];
  int existing = 0;
}

// Never execute or inspect the contents of programs during discovery.
final _tools = RegExp(
    r'^(unins|uninstall|install|setup|config|settings|updat|patch|applypatch|vcredist|dxsetup|directx|crash|unitycrash|vc_redist|redist|dotnet|repair|remove|notification|readme|卸载|安装|设置|补丁|汉化补丁|注册表)|(?:crashhandler|crashreporter|uninstaller|patcher|补丁工具|汉化补丁|配置工具|更新器)',
    caseSensitive: false);
final _noise = RegExp(
    r'^(?:\.git|\.svn|\$recycle.bin|system volume information|windows|programdata|__macosx|_commonredist|redist|directx|tools?|patch(?:es)?|update|unins.*|support|extras?|plugins?|saves?|savedata|userdata|cache|lib|renpy|runtime|engine|补丁|汉化补丁|工具|安装包|运行库|特典|.*_data)$',
    caseSensitive: false);
final _generic = RegExp(
    r'^(?:game|start|main|launch(?:er)?|play|bin|x64|win64|win32|release|windows|data|app|游戏|启动游戏|汉化版|中文版|galgames?|games?)$',
    caseSensitive: false);
String _clean(String s) {
  final cleaned = cleanExeName('$s.exe');
  return cleaned.isEmpty ? s.trim() : cleaned;
}

FolderScan _scan(List<String> roots) {
  final result = FolderScan();
  final seen = <String>{};
  final folders = <String>{};
  void collect(String path, String root, {bool inside = false, int depth = 0}) {
    if (depth > 36) {
      result.failed.add(path);
      return;
    }
    try {
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      final files = <File>[];
      final sub = <Directory>[];
      if (type == FileSystemEntityType.directory) {
        if (!folders.add(pathKey(path))) return;
        for (final f in Directory(path).listSync(followLinks: false)) {
          if (f is Directory && !_noise.hasMatch(p.basename(f.path))) sub.add(f);
          if (f is File && p.extension(f.path).toLowerCase() == '.exe') files.add(f);
        }
      } else if (type == FileSystemEntityType.file &&
          ['.exe', '.lnk'].contains(p.extension(path).toLowerCase())) {
        files.add(File(path));
      } else {
        if (type == FileSystemEntityType.notFound) result.failed.add(path);
        return;
      }
      files.removeWhere((f) =>
          _tools.hasMatch(p.basenameWithoutExtension(f.path)) ||
          !seen.add(pathKey(f.path)));
      if (files.isNotEmpty) {
        final dir = p.dirname(files.first.path);
        var title = _clean(p.basename(dir));
        final general = _generic.hasMatch(title) || pathKey(dir) == pathKey(root);
        final stats = {for (final file in files) file: file.statSync()};
        int score(File file) {
          final stem = p.basenameWithoutExtension(file.path);
          return (_titleKey(title) == _titleKey(stem) ? 10 : 0) +
              (RegExp(r'汉化|中文|_chs|_cn', caseSensitive: false).hasMatch(stem) ? 5 : 0) +
              ((stats[file]?.size ?? 0) > 1024 * 1024 ? 2 : 0) -
              (stem.toLowerCase() == 'launcher' ? 3 : 0);
        }

        files.sort((a, b) {
          final s = score(b).compareTo(score(a));
          return s != 0 ? s : a.path.compareTo(b.path);
        });
        final stem = _clean(p.basenameWithoutExtension(files.first.path));
        if (general && !_generic.hasMatch(stem)) title = stem;
        if (_generic.hasMatch(title) && depth > 1) {
          title = _clean(p.basename(p.dirname(dir)));
        }
        final signature = files
            .map((f) => '${stats[f]!.size}:${stats[f]!.modified.microsecondsSinceEpoch}')
            .join(',');
        result.games.add(ImportCandidate(
            root,
            files.map((f) => f.path).toList(),
            title,
            signature,
            inside ||
                files.length != 1 ||
                general ||
                _generic.hasMatch(title) ||
                files.first.lengthSync() == 0));
      }
      for (final d in sub) {
        if (files.isNotEmpty &&
            RegExp(r'^(bin|binaries|data|x64|x86|win32|win64|game)$', caseSensitive: false)
                .hasMatch(p.basename(d.path))) {
          continue;
        }
        collect(d.path, root, inside: inside || files.isNotEmpty, depth: depth + 1);
      }
    } on FileSystemException {
      result.failed.add(path);
    }
  }

  for (final path in roots) {
    collect(path, path);
  }
  return result;
}

Future<FolderScan> scanFolders(List<String> paths, List<Game> library,
    {Set<String> ignored = const {}}) async {
  final result = await Isolate.run(() => _scan(paths));
  final occupied = <String>{};
  final index = <String, Set<Game>>{};
  final byProgram = <String, Set<Game>>{};
  for (final g in library) {
    if (g.exePath.isNotEmpty) {
      occupied.add(pathKey(g.exePath));
      final stem = p.basenameWithoutExtension(g.exePath).toLowerCase();
      if (!_generic.hasMatch(stem)) (byProgram[stem] ??= {}).add(g);
    }
    for (final n in [
      g.name,
      g.nameCn,
      ...g.aliases,
      g.dirName,
      if (g.directory.isNotEmpty) p.basename(g.directory)
    ]) {
      final k = _titleKey(n);
      if (k.isNotEmpty) (index[k] ??= {}).add(g);
    }
  }
  result.games.removeWhere((c) {
    if (c.programs.any((f) => occupied.contains(pathKey(f)))) {
      result.existing++;
      return true;
    }
    return c.programs.any((f) => ignored.contains(pathKey(f)));
  });
  final counts = <String, int>{};
  for (final c in result.games) {
    counts.update(_titleKey(c.title), (n) => n + 1, ifAbsent: () => 1);
  }
  for (final c in result.games) {
    final k = _titleKey(c.title);
    c.matches = {
      ...?index[k],
      ...?byProgram[p.basenameWithoutExtension(c.exe).toLowerCase()]
    }.toList();
    c.selected = !c.uncertain && c.matches.isEmpty && counts[k] == 1;
  }
  result.games.sort((a, b) => a.exe.compareTo(b.exe));
  return result;
}

class FolderImporter extends ChangeNotifier {
  static const _rootsKey = 'import.roots';
  static const _ignoreKey = 'import.ignored';
  final SettingsStore settings;
  final GameRepository repo;
  final MetadataFetcher? fetcher;
  final PathRelocator relocator;
  FolderImporter(this.repo, this.settings, this.relocator, {this.fetcher});

  final folders = <WatchFolder>[];
  final pending = <String, ImportCandidate>{};
  final _waiting = <String>{};
  final _firstScan = <String>{};
  final _enrichment = Queue<Game>();
  bool _fetching = false;
  int get remaining => _enrichment.length;
  final ignored = <String>{};
  final unavailable = <String>{};
  final _subscriptions = <String, StreamSubscription<FileSystemEvent>>{};
  final _timers = <String, Timer>{};
  final _revision = <String, int>{};
  Timer? _retry;
  bool _closed = false;
  bool busy = false;
  String progress = '';
  int libraryRevision = 0;
  String notice = '';
  void _emit([String message = '']) {
    if (_closed) return;
    notice = message;
    notifyListeners();
    notice = '';
  }

  Future<void> start() async {
    ignored.addAll(await settings.getStringList(_ignoreKey, []));
    _waiting.addAll(await settings.getStringList('import.pending', []));
    final values = await settings.getStringList(_rootsKey, []);
    for (final v in values) {
      try {
        final json = jsonDecode(v);
        final folder = WatchFolder(json['path'],
            automatic: json['automatic'] == true, online: json['online'] != false);
        if (!p.isAbsolute(folder.path)) continue;
        folders.add(folder);
        _listen(folder);
        _schedule(folder);
      } catch (_) {}
    }
    if (_closed) return;
    _retry = Timer.periodic(const Duration(minutes: 2), (_) {
      for (final f in folders) {
        if (!_subscriptions.containsKey(f.key) || unavailable.contains(f.key)) {
          _listen(f);
          _schedule(f);
        }
      }
    });
    _emit();
  }

  Future<void> setFolder(WatchFolder f, {bool remove = false}) async {
    if (!remove &&
        folders.any((x) =>
            x.key != f.key && (p.isWithin(x.key, f.key) || p.isWithin(f.key, x.key)))) {
      throw StateError('请勿重复监控父目录与子目录');
    }
    final fresh = !folders.any((x) => x.key == f.key);
    folders.removeWhere((x) => x.key == f.key);
    _revision[f.key] = (_revision[f.key] ?? 0) + 1;
    _timers.remove(f.key)?.cancel();
    await _subscriptions.remove(f.key)?.cancel();
    unavailable.remove(f.key);
    if (remove) {
      _firstScan.remove(f.key);
      pending.removeWhere((_, c) => pathKey(c.root) == f.key);
      _waiting.removeWhere((path) => p.isWithin(f.key, path));
      await _persistPending();
    } else {
      if (fresh) _firstScan.add(f.key);
      folders.add(f);
      for (final c in pending.values) {
        if (pathKey(c.root) == f.key) c.online = f.online;
      }
      _listen(f);
      _schedule(f, preview: fresh);
    }
    await settings.setStringList(_rootsKey, folders.map((x) => jsonEncode(x)).toList());
    _emit();
  }

  void _listen(WatchFolder f) {
    if (_closed || _subscriptions.containsKey(f.key)) return;
    void lost() {
      if (_closed || !folders.contains(f)) return;
      _subscriptions.remove(f.key)?.cancel();
      unavailable.add(f.key);
      _emit();
    }

    try {
      _subscriptions[f.key] = Directory(f.path).watch(recursive: true).listen((e) {
        if (e.isDirectory ||
            e is FileSystemCreateEvent ||
            e is FileSystemMoveEvent ||
            p.extension(e.path).toLowerCase() == '.exe' ||
            _timers.containsKey(f.key)) {
          _schedule(f);
        }
      }, onError: (_) => lost(), onDone: lost, cancelOnError: true);
    } catch (_) {
      lost();
    }
  }

  void _schedule(WatchFolder f, {bool preview = false}) {
    if (_closed || !folders.contains(f)) return;
    final rev = (_revision[f.key] ?? 0) + 1;
    _revision[f.key] = rev;
    _timers[f.key]?.cancel();
    _timers[f.key] = Timer(const Duration(seconds: 3), () async {
      bool valid() => !_closed && _revision[f.key] == rev && folders.contains(f);
      try {
        if (busy) {
          _schedule(f, preview: preview);
          return;
        }
        final scan = await scanFolders([f.path], await repo.allGames(), ignored: ignored);
        if (!valid()) return;
        if (scan.failed.contains(f.path)) {
          unavailable.add(f.key);
          _emit();
          return;
        }
        unavailable.remove(f.key);
        final candidates = scan.games;
        final added = candidates.any((c) => !pending.containsKey(c.key));
        final found = {for (final c in candidates) c.key};
        pending.removeWhere((_, c) => pathKey(c.root) == f.key && !found.contains(c.key));
        final ready = <ImportCandidate>[];
        for (final c in candidates) {
          c.online = f.online;
          if (!preview &&
              !_firstScan.contains(f.key) &&
              f.automatic &&
              c.selected &&
              !pending.containsKey(c.key) &&
              !_waiting.contains(c.key)) {
            ready.add(c);
          } else {
            pending[c.key] = c;
          }
        }
        _firstScan.remove(f.key);
        if (added &&
            candidates
                .any((c) => pending.containsKey(c.key) && !_waiting.contains(c.key))) {
          await _persistPending();
          _emit('有 ${pending.length} 部游戏待确认，请到「添加游戏 → 文件夹导入」查看');
        } else {
          _emit();
        }
        if (ready.isNotEmpty) {
          await Future<void>.delayed(const Duration(seconds: 3));
          if (!valid()) return;
          final second =
              await scanFolders([f.path], await repo.allGames(), ignored: ignored);
          if (!valid()) return;
          final stable = {
            for (final c in second.games)
              if (c.selected) c.key: c.signature
          };
          if (busy || ready.any((c) => stable[c.key] != c.signature)) {
            _schedule(f);
            return;
          }
          await import(ready);
        }
      } catch (_) {
        if (valid()) {
          _emit('未能扫描 ${f.path}，请检查目录权限');
          unavailable.add(f.key);
        }
      } finally {
        if (valid()) _timers.remove(f.key);
      }
    });
  }

  Future<void> _persistPending() {
    _waiting.addAll(pending.keys);
    return settings.setStringList('import.pending', _waiting.toList());
  }

  Future<void> ignore(ImportCandidate c) async {
    ignored.add(c.key);
    _waiting.remove(c.key);
    pending.remove(c.key);
    await settings.setStringList(_ignoreKey, ignored.toList());
    await _persistPending();
    _emit();
  }

  Future<void> ignoreRemoved(List<int> ids) async {
    if (folders.isEmpty) return;
    final wanted = ids.toSet();
    await ignorePaths([
      for (final g in await repo.gamesForRelocation())
        if (wanted.contains(g.id)) g.exePath
    ]);
  }

  Future<void> ignorePaths(List<String> paths) async {
    for (final path in paths) {
      if (path.isNotEmpty && folders.any((f) => p.isWithin(f.key, pathKey(path)))) {
        ignored.add(pathKey(path));
      }
    }
    await settings.setStringList(_ignoreKey, ignored.toList());
  }

  Future<void> clearIgnored() async {
    ignored.clear();
    await settings.setStringList(_ignoreKey, []);
    for (final f in folders) {
      _schedule(f, preview: true);
    }
    _emit();
  }

  Future<String> import(List<ImportCandidate> selected) async {
    if (busy) return '正在导入，请稍候';
    busy = true;
    int added = 0, linked = 0, skipped = 0, failed = 0, queued = 0;
    try {
      final games = await repo.allGames();
      final exePaths = {
        for (final g in games)
          if (g.exePath.isNotEmpty) pathKey(g.exePath)
      };
      final names = {
        for (final g in games)
          for (final n in [g.name, g.nameCn, ...g.aliases]) _titleKey(n)
      };
      for (final c in selected) {
        if (_closed) break;
        progress =
            '${added + linked + failed + skipped + 1} / ${selected.length}   ${c.title}';
        _emit();
        try {
          final key = pathKey(c.exe);
          if (!File(c.exe).existsSync() || c.title.trim().isEmpty) {
            failed++;
            continue;
          }
          if (exePaths.contains(key)) {
            pending.remove(c.key);
            skipped++;
            continue;
          }
          if (c.link == null &&
              !c.separate &&
              (c.needsChoice || names.contains(_titleKey(c.title)))) {
            c.matches = games
                .where((g) => [g.name, g.nameCn, ...g.aliases]
                    .any((n) => _titleKey(n) == _titleKey(c.title)))
                .toList();
            pending[c.key] = c;
            skipped++;
            continue;
          }
          final game = Game(name: c.title.trim(), exePath: c.exe, directory: c.folder);
          await relocator.stamp(game);
          if (c.link != null) {
            game.id = c.link!.id;
            if (!await repo.updateLocation(game, c.link!.exePath)) {
              failed++;
              continue;
            }
            linked++;
          } else {
            await repo.insertGame(game);
            added++;
            games.add(game);
            names.add(_titleKey(c.title));
            if (c.online && fetcher != null) {
              _enrichment.add(game);
              queued++;
            }
          }
          exePaths.add(key);
          _waiting.remove(c.key);
          pending.remove(c.key);
        } catch (_) {
          failed++;
        }
      }
      await _persistPending();
    } finally {
      busy = false;
      progress = '';
      if (added + linked > 0) libraryRevision++;
      _emit();
      unawaited(_drain());
    }
    final msg = [
      '已导入 $added 部',
      if (linked > 0) '关联 $linked 部',
      if (queued > 0) '后台补全 $queued 部',
      if (skipped > 0) '跳过 $skipped 部',
      if (failed > 0) '失败 $failed 部'
    ].join('，');
    _emit(msg);
    return msg;
  }

  Future<void> _drain() async {
    if (_fetching || _enrichment.isEmpty) return;
    _fetching = true;
    int matched = 0, missed = 0;
    try {
      while (_enrichment.isNotEmpty && !_closed) {
        final game = _enrichment.first;
        if (await _enrich(game)) {
          matched++;
          libraryRevision++;
        } else {
          missed++;
        }
        _enrichment.removeFirst();
        _emit();
      }
      _emit('已补全 $matched 部游戏资料，$missed 部保留本地资料');
    } finally {
      _fetching = false;
    }
  }

  Future<bool> _enrich(Game game) async {
    final source = fetcher;
    if (source == null) return false;
    try {
      final enabled = await settings.getStringList(
          SettingsStore.kEnabledSources, KisakiSources.defaultEnabled);
      if (enabled.isEmpty) return false;
      final groups = await source.searchGrouped(game.name, only: enabled);
      final matches = groups
          .where((g) => g.members.any((m) => [m.name, m.nameCn, ...m.aliases]
              .any((n) => _titleKey(n) == _titleKey(game.name))))
          .toList();
      if (matches.length != 1 || _closed) return false;
      final match = matches.single;
      if (match.members.map((m) => m.source).toSet().length != match.members.length) {
        return false;
      }
      final all = await source.mergeGroup(match);
      final current = await repo.getGame(game.id!);
      if (current == null ||
          current.name != game.name ||
          current.updatedAt != game.updatedAt ||
          _closed) {
        return false;
      }
      await ScrapeApplier(repo, source).apply(current, all, onlyIfUnchanged: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _closed = true;
    _retry?.cancel();
    for (final t in _timers.values) {
      t.cancel();
    }
    for (final s in _subscriptions.values) {
      s.cancel();
    }
    super.dispose();
  }
}
