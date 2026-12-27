import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import 'webdav_client.dart';

/// Media uses content-addressed objects. No directory listings or file paths
/// supplied by another device are used as a destination.
class DavMedia {
  final String root;
  final SyncRemoteClient client;
  final DavCipher cipher;
  final Set<String> known;
  final Map<String, String> _paths = {};
  final Json cache;
  DavMedia(this.root, this.client, this.cipher, this.known, this.cache);

  static const maxFile = 64 * 1024 * 1024;
  static final _id = RegExp(r'^[a-f0-9]{64}$');
  static final _images =
      RegExp(r'\.(?:png|webp|jpe?g|gif|bmp|avif)$', caseSensitive: false);
  static bool safeSaveName(String path) {
    if (path.isEmpty ||
        path.length > 512 ||
        path.contains(RegExp(r'[\\:*?"<>|\x00-\x1f]'))) {
      return false;
    }
    if (path.split('/').any((s) =>
        s.isEmpty ||
        s.endsWith('.') ||
        s.endsWith(' ') ||
        RegExp(r'^(?:con|aux|prn|nul|com\d|lpt\d)(?:\.|$)', caseSensitive: false)
            .hasMatch(s))) {
      return false;
    }
    return !RegExp(
            r'(^|/)backup\.json$|\.(exe|dll|com|bat|cmd|ps1|reg|vbs|js|lnk|url|msi|scr|hta)$',
            caseSensitive: false)
        .hasMatch(path);
  }

  Future<String?> put(String relative, String sub, {bool image = false}) async {
    if (relative.isEmpty || (image && !_images.hasMatch(relative))) return null;
    final base = p.join(root, sub);
    final file =
        File(p.normalize(p.isAbsolute(relative) ? relative : p.join(root, relative)));
    if (!p.isWithin(base, file.path) || !await file.exists()) return null;
    if (!p.isWithin(
        await Directory(base).resolveSymbolicLinks(), await file.resolveSymbolicLinks())) {
      return null;
    }
    final stat = await file.stat();
    if (stat.size > maxFile) throw StateError('附件超过 64 MB，请关闭对应附件选项后重试');
    final stamp = '${stat.size}-${stat.modified.microsecondsSinceEpoch}';
    String? id = cache[file.path]?['stamp'] == stamp ? cache[file.path]['hash'] : null;
    if (id == null || !known.contains(id)) {
      final codec = cipher;
      final path = file.path;
      id = await Isolate.run(() async => codec.fileId(await File(path).readAsBytes()));
      cache[path] = {'stamp': stamp, 'hash': id};
    }
    if (id == null) throw StateError('无法生成附件标识');
    _paths[id] = file.path;
    if (known.add(id)) {
      final path = file.path;
      final codec = cipher;
      final name = '$id.kgb';
      final data = await Isolate.run(() async {
        final bytes = await File(path).readAsBytes();
        if (codec.fileId(bytes) != id) throw StateError('文件已变化，请重试');
        return codec.seal(name, bytes);
      });
      await client.publish(name, data);
    }
    return id;
  }

  Future<Json> snapshots(int gameId) async {
    final result = <String, dynamic>{};
    final dir = Directory(p.join(root, 'saves', '$gameId'));
    if (!await dir.exists()) return result;
    await for (final entry in dir.list(followLinks: false)) {
      if (entry is! Directory || entry.path.endsWith('.creating')) continue;
      final meta = File(p.join(entry.path, 'backup.json'));
      if (!await meta.exists()) continue;
      final m = object(jsonDecode(await meta.readAsString()));
      final files = <String, String>{};
      for (final row in m['files'] as List) {
        final rel = row['rel'] as String;
        if (!safeSaveName(rel)) throw StateError('备份含不可同步的文件，请检查存档目录或关闭存档备份同步');
        final id = await put(p.join(entry.path, rel), 'saves');
        if (id == null) throw StateError('存档备份不完整，请检查本机文件');
        files[rel] = id;
      }
      if (files.isEmpty) continue;
      final note = (m['note'] ?? '').toString().trim();
      final locked = m['locked'] == true;
      final snapshot = <String, dynamic>{
        'time': m['time'],
        'files': files,
        if (note.isNotEmpty) 'note': note,
        if (locked) 'locked': true,
      };
      result[digest(utf8.encode(jsonEncode(snapshot)))] = snapshot;
    }
    return result;
  }

  Future<File> _download(String id) async {
    if (!_id.hasMatch(id)) throw StateError('云端附件标识无效');
    if (_paths.containsKey(id)) return File(_paths[id]!);
    final name = '$id.kgb';
    final bytes = await client.get(name);
    if (bytes == null) throw StateError('同步附件缺失，请检查网盘');
    final codec = cipher;
    final data = await Isolate.run(() {
      final plain = codec.unseal(name, bytes);
      if (plain.length > maxFile || codec.fileId(plain) != id) throw StateError('同步附件校验失败');
      return plain;
    });
    final dir = await Directory(p.join(root, 'cache', 'dav')).create(recursive: true);
    final out = File(p.join(dir.path, id));
    await out.writeAsBytes(data, flush: true);
    _paths[id] = out.path;
    return out;
  }

  Future<String> image(String id, String sub) async {
    final file = await _download(id);
    final path = '$sub/dav_$id.png';
    final out = File(p.join(root, path));
    await out.parent.create(recursive: true);
    if (!p.equals(file.path, out.path)) await file.copy(out.path);
    return path;
  }

  Future<void> restoreSnapshots(int gameId, Json list) async {
    for (final item in list.entries) {
      if (!_id.hasMatch(item.key) ||
          digest(utf8.encode(jsonEncode(item.value))) != item.key) {
        throw StateError('存档备份标识无效');
      }
      final dir =
          Directory(p.join(root, 'saves', '$gameId', 'dav-${item.key.substring(0, 24)}'));
      if (await dir.exists()) continue;
      final tmp = Directory('${dir.path}.${randomId()}.creating');
      final rows = <Json>[];
      int size = 0;
      try {
        for (final f in object(item.value['files']).entries) {
          if (!safeSaveName(f.key)) throw StateError('存档文件路径无效');
          final src = await _download(f.value);
          final out = File(p.join(tmp.path, f.key));
          await out.parent.create(recursive: true);
          await src.copy(out.path);
          size += await out.length();
          rows.add({'rel': f.key});
        }
        if (rows.isEmpty) continue;
        await File(p.join(tmp.path, 'backup.json')).writeAsString(
            jsonEncode({
              'time': item.value['time'],
              'source': '',
              'webdav': true,
              'auto': false,
              'locked': item.value['locked'] == true,
              'note': (item.value['note'] ?? '').toString(),
              'bytes': size,
              'files': rows
            }),
            flush: true);
        await tmp.rename(dir.path);
      } finally {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      }
    }
  }
}
