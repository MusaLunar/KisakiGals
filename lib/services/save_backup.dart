/// 存档目录探测与备份。
///
/// 参考 ChronoTide 的 SaveScanner：Galgame 的存档目录名往往与游戏标题无关
/// （常见 savedata / save / セーブ / SaveData 等），因此按关键词在游戏目录内
/// 做一级 + 二级子目录扫描，命中即视为存档目录。
///
/// 备份产物为**明文目录树**（与 ChronoTide 一致，便于用户手动翻看/替换），
/// 相比参考实现补上了：保留份数上限、恢复前快照、恢复前检查游戏是否在运行、
/// 备份元数据记录恢复所需的原始绝对路径。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;


class SaveBackupEntry {
  final String name; // 备份目录名（时间戳或自定义）
  final DateTime time;
  final int fileCount;
  final int totalBytes;
  final bool auto;
  final bool locked;
  final String note;
  final bool fromCloud;
  const SaveBackupEntry({
    required this.name,
    required this.time,
    required this.fileCount,
    required this.totalBytes,
    this.auto = false,
    this.locked = false,
    this.note = '',
    this.fromCloud = false,
  });

  String get displaySize {
    final kb = totalBytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(0)} KB';
    return '${(kb / 1024).toStringAsFixed(1)} MB';
  }
}

class SaveScanner {
  static const _keywords = [
    'savedata',
    'save_data',
    'savedir',
    'savegame',
    'save',
    'セーブ',
    '存档',
    '数据',
  ];
  static const _exclude = ['screenshot', 'screen', 'screensaver', 'cache'];

  /// 在 [gameDir] 内探测存档目录；找不到返回空串。
  /// [gameName] 用于优先匹配以游戏名命名的目录。
  static String detectSaveDir(String gameDir, String gameName) {
    try {
      final root = Directory(gameDir);
      if (!root.existsSync()) return '';
      final candidates = <Directory>[];

      void consider(Directory d) {
        final name = p.basename(d.path).toLowerCase();
        if (name.isEmpty) return;
        if (_exclude.any(name.contains)) return;
        if (_keywords.any(name.contains)) candidates.add(d);
      }

      for (final e in root.listSync(followLinks: false)) {
        if (e is Directory) {
          consider(e);
          // 二级子目录（如 game/data/save）
          try {
            for (final sub in e.listSync(followLinks: false)) {
              if (sub is Directory) consider(sub);
            }
          } catch (_) {}
        }
      }
      if (candidates.isEmpty) return '';
      // 以游戏名命名的优先，其次目录内文件数多的
      final key = _norm(gameName);
      candidates.sort((a, b) {
        final an = _norm(p.basename(a.path));
        final bn = _norm(p.basename(b.path));
        final am = key.isNotEmpty && an.contains(key) ? 1 : 0;
        final bm = key.isNotEmpty && bn.contains(key) ? 1 : 0;
        if (am != bm) return bm - am;
        return _count(b).compareTo(_count(a));
      });
      return candidates.first.path;
    } catch (_) {
      return '';
    }
  }

  static String _norm(String s) => s.toLowerCase().replaceAll(
      RegExp(r'[^0-9a-z\u3400-\u9fff]+'), '');

  static int _count(Directory d) {
    try {
      return d.listSync(recursive: true).whereType<File>().length;
    } catch (_) {
      return 0;
    }
  }
}

/// 存档备份仓库：以 [root]（通常是数据目录）为根，
/// 注入式设计便于单测与自定义位置。
class SaveBackupService {
  final String root;
  const SaveBackupService(this.root);

  /// 备份保存到数据目录下 `saves/<gameId>/<name>/`，与游戏库解耦
  /// （参考实现把备份放在游戏元数据目录内，删游戏会连带删掉全部存档备份）。
  String _root(int gameId) => p.join(root, 'saves', '$gameId');

  List<SaveBackupEntry> list(int gameId) {
    final dir = Directory(_root(gameId));
    if (!dir.existsSync()) return const [];
    final out = <SaveBackupEntry>[];
    for (final e in dir.listSync()) {
      if (e is! Directory) continue;
      final meta = File(p.join(e.path, 'backup.json'));
      if (!meta.existsSync()) continue;
      try {
        final m = Map<String, dynamic>.from(
            jsonDecode(meta.readAsStringSync()) as Map);
        out.add(SaveBackupEntry(
          name: p.basename(e.path),
          time: DateTime.tryParse('${m['time']}') ?? e.statSync().modified,
          fileCount: (m['files'] as List?)?.length ?? 0,
          totalBytes: (m['bytes'] ?? 0) as int,
          auto: m['auto'] == true,
          locked: m['locked'] == true,
          note: (m['note'] ?? '').toString(),
          fromCloud: m['webdav'] == true || p.basename(e.path).startsWith('dav-'),
        ));
      } catch (_) {}
    }
    out.sort((a, b) => b.time.compareTo(a.time));
    return out;
  }

  /// 备份 [savePath] 到数据目录；返回备份名。
  /// 自动备份裁剪时仅清理未锁定的自动备份，绝不删除手动快照或已锁定快照；
  /// 手动备份超过 [keep] 份时仅清理未锁定快照。
  Future<String> backup(
    int gameId,
    String savePath, {
    bool auto = false,
    int keep = 10,
    String note = '',
    bool locked = false,
  }) async {
    final src = Directory(savePath);
    if (!src.existsSync()) throw StateError('存档目录不存在');
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(RegExp(r'[:.]'), '-')
        .substring(0, 19);
    // 同秒重复备份：用序号后缀避让，而不是递归重试 ——
    // 原实现 `return backup(...)` 会因为时间戳仍是同一秒而无限递归（栈溢出），
    // 且真正落盘前看不到任何进展。这里改为最多 999 次序号探测。
    // （参考 ReinaManager d2570a6 的 next_backup_id 做法）
    final base = auto ? 'auto-$stamp' : stamp;
    var name = base;
    var target = Directory(p.join(_root(gameId), name));
    for (var i = 1; target.existsSync() && i < 1000; i++) {
      name = '$base-${i.toString().padLeft(3, '0')}';
      target = Directory(p.join(_root(gameId), name));
    }
    // 先写到 .creating 临时目录，全部写完后原子改名为正式目录：
    // 中途失败/应用被杀不会留下"看起来像备份"的半成品。
    final staging = Directory('${target.path}.creating');
    if (staging.existsSync()) staging.deleteSync(recursive: true);
    staging.createSync(recursive: true);

    final files = <Map<String, String>>[];
    var bytes = 0;
    try {
      for (final e in src.listSync(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        final rel = p.relative(e.path, from: src.path);
        final dst = File(p.join(staging.path, rel));
        dst.parent.createSync(recursive: true);
        e.copySync(dst.path);
        bytes += e.lengthSync();
        files.add({'rel': rel.replaceAll('\\', '/'), 'src': e.path});
      }
      File(p.join(staging.path, 'backup.json')).writeAsStringSync(
        jsonEncode({
          'time': DateTime.now().toIso8601String(),
          'source': savePath,
          'auto': auto,
          'locked': locked,
          'note': note.trim(),
          'bytes': bytes,
          'files': files,
        }),
        flush: true,
      );
      // 原子发布（同卷 rename；目标已被上面避让，不会覆盖）
      staging.renameSync(target.path);
    } catch (e) {
      // 失败清理临时目录，避免留下半成品
      try {
        if (staging.existsSync()) staging.deleteSync(recursive: true);
      } catch (_) {}
      rethrow;
    }

    // 保留份数上限：自动备份严格只裁剪「自动且未锁定」的旧备份，绝不删手动与锁定快照；
    // 手动备份裁剪时同样保护已锁定快照。
    final all = list(gameId);
    final candidates = auto
        ? all.where((e) => e.auto && !e.locked && !e.fromCloud).toList()
        : all.where((e) => !e.locked).toList();
    for (var i = keep; i < candidates.length; i++) {
      try {
        Directory(p.join(_root(gameId), candidates[i].name))
            .deleteSync(recursive: true);
      } catch (_) {}
    }
    return name;
  }

  /// 更新指定快照的元数据（锁定状态 / 备注）。
  void _updateMeta(
    int gameId,
    String name,
    void Function(Map<String, dynamic> meta) mutate,
  ) {
    final dir = Directory(p.join(_root(gameId), name));
    final metaFile = File(p.join(dir.path, 'backup.json'));
    if (!metaFile.existsSync()) throw StateError('备份不存在');
    final m = Map<String, dynamic>.from(
        jsonDecode(metaFile.readAsStringSync()) as Map);
    mutate(m);
    final tmp = File('${metaFile.path}.tmp');
    tmp.writeAsStringSync(jsonEncode(m), flush: true);
    tmp.renameSync(metaFile.path);
  }

  void setLocked(int gameId, String name, bool locked) =>
      _updateMeta(gameId, name, (m) => m['locked'] = locked);

  void setNote(int gameId, String name, String note) =>
      _updateMeta(gameId, name, (m) => m['note'] = note.trim());

  /// 计算本机存档目录内文件的最新修改时间（不存在或空目录返回 null）。
  static DateTime? localSaveLastModified(String savePath) {
    final trimmed = savePath.trim();
    if (trimmed.isEmpty) return null;
    final dir = Directory(trimmed);
    if (!dir.existsSync()) return null;
    DateTime? latest;
    try {
      for (final e in dir.listSync(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        final m = e.statSync().modified;
        if (latest == null || m.isAfter(latest)) latest = m;
      }
    } catch (_) {}
    return latest;
  }

  /// 检查是否存在比本机存档更新的云端快照（时间差仅作提醒，绝不静默还原）。
  SaveBackupEntry? latestNewerCloudSnapshot(
    int gameId,
    String localSavePath, {
    Duration tolerance = const Duration(seconds: 5),
  }) {
    final cloud = list(gameId).where((e) => e.fromCloud).toList();
    if (cloud.isEmpty) return null;
    final newest = cloud.first;
    final localMtime = localSaveLastModified(localSavePath);
    if (localMtime == null) return newest;
    if (newest.time.isAfter(localMtime.add(tolerance))) {
      return newest;
    }
    return null;
  }

  /// 恢复备份。[snapshot] 为 true 时先把当前存档复制一份（恢复前快照）。
  /// 返回 (恢复文件数, 总数)。
  Future<(int, int)> restore(
    int gameId,
    String name, {
    bool snapshot = true,
    String? destination,
  }) async {
    final dir = Directory(p.join(_root(gameId), name));
    final meta = File(p.join(dir.path, 'backup.json'));
    if (!meta.existsSync()) throw StateError('备份不存在');
    final m = Map<String, dynamic>.from(jsonDecode(meta.readAsStringSync()) as Map);
    final files = (m['files'] as List?) ?? [];
    final source = m['webdav'] == true
        ? (destination?.trim() ?? '')
        : '${m['source'] ?? ''}';
    if (m['webdav'] == true &&
        (source.isEmpty ||
            !p.isAbsolute(source) ||
            !Directory(source).existsSync())) {
      throw StateError('请选择本机的存档目录后再恢复云端快照');
    }

    if (snapshot && source.isNotEmpty && Directory(source).existsSync()) {
      await backup(gameId, source, auto: true);
    }

    final normDir = p.normalize(dir.absolute.path);
    final normSource = source.trim().isNotEmpty
        ? p.normalize(Directory(source.trim()).absolute.path)
        : '';
    if (normSource.isEmpty) throw StateError('备份源目录配置无效');

    var ok = 0;
    for (final f in files) {
      final entry = Map<String, dynamic>.from(f as Map);
      final rawRel = '${entry['rel'] ?? ''}'.replaceAll('\\', '/');
      if (rawRel.isEmpty) continue;
      final srcFile = File(p.normalize(p.join(normDir, rawRel)));
      if (!p.isWithin(normDir, srcFile.path) || !srcFile.existsSync()) continue;

      // 严格还原至受保护的源存档目录下，防止恶意 backup.json 穿越覆写系统任意文件
      final dstPath = p.normalize(p.join(normSource, rawRel));
      if (!p.isWithin(normSource, dstPath)) continue;

      final dst = File(dstPath);
      dst.parent.createSync(recursive: true);
      srcFile.copySync(dst.path);
      ok++;
    }
    return (ok, files.length);
  }

  void remove(int gameId, String name) {
    final dir = Directory(p.join(_root(gameId), name));
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}
