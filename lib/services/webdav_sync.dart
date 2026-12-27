import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../data/settings_store.dart';
import 'package:path/path.dart' as p;
import 's3_sync_client.dart';
import 'webdav_client.dart';
import 'webdav_media.dart';
import 'webdav_merge.dart';
import 'webdav_store.dart';

Set<String> _objects(Json games) {
  final result = <String>{};
  for (final g in games.values) {
    for (final key in ['cover', 'background']) {
      if (g[key] != null) result.add(g[key]);
    }
    for (final n in object(g['notes']).values) {
      if (n['image'] != null) result.add(n['image']);
    }
    for (final s in object(g['saves']).values) {
      result.addAll(object(s['files']).values.cast<String>());
    }
  }
  return result;
}

Json _decode(DavCipher codec, Uint8List manifest) {
  final data = codec.unseal(DavClient.manifest, manifest);
  final doc = object(jsonDecode(utf8.decode(gzip.decode(data))));
  if (doc['format'] != 1 || doc['games'] is! Map || doc['prefs'] is! Map) {
    throw const FormatException('格式错误');
  }
  return doc;
}

Uint8List _encode(DavCipher codec, Json doc) => codec.seal(
    DavClient.manifest, Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(doc)))));

class DavSync extends ChangeNotifier {
  final SettingsStore settings;
  final String root;
  final bool Function()? playing;
  final Future<void> Function(List<String>)? onRemoved;
  DavSync(this.settings, this.root, {this.playing, this.onRemoved});
  static const _key = 'dav.credentials';
  static const _historyKey = 'dav.history';
  static const _maxHistory = 50;
  DavConfig? config;
  bool busy = false;
  bool _closed = false;
  bool _paused = false;
  int revision = 0;
  String status = '尚未配置';
  bool failed = false;
  List<DavConflict> conflicts = [];
  List<SyncHistoryEntry> history = const [];
  final _answers = <String, bool>{};
  String _stamp = '';
  Timer? _debounce, _poll, _retry;
  SyncRemoteClient? _current;
  DavCipher? _cipher;
  void _notify() {
    if (!_closed) notifyListeners();
  }

  void _startTimers() {
    _poll?.cancel();
    _retry?.cancel();
    _debounce?.cancel();
    if (config?.auto != true || _closed) return;
    _poll = Timer.periodic(const Duration(seconds: 12), (_) async {
      if (_closed || busy || _paused || conflicts.isNotEmpty) return;
      try {
        if (_stamp != await dbStamp(settings.db)) schedule();
      } catch (_) {}
    });
    _retry = Timer.periodic(const Duration(minutes: 10), (_) {
      if (!busy && !_paused && conflicts.isEmpty) schedule();
    });
    schedule();
  }

  Future<void> start() async {
    await loadHistory();
    final stored = await settings.getString(_key, '');
    if (stored.isEmpty) return;
    try {
      config = DavConfig.decode(stored);
      status = await settings.getString('dav.last', '已配置');
      _startTimers();
    } catch (_) {
      failed = true;
      status = '当前用户无法解锁连接信息，请重新配置';
    }
    _notify();
  }

  /// 加载脱敏同步历史（绝不含密码、密钥或口令）。
  Future<List<SyncHistoryEntry>> loadHistory() async {
    try {
      final raw = await settings.getString(_historyKey, '');
      if (raw.isEmpty) {
        history = const [];
        return history;
      }
      final list = jsonDecode(raw) as List;
      history = list
          .whereType<Map>()
          .map((e) => SyncHistoryEntry.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      history = const [];
    }
    return history;
  }

  Future<void> clearHistory() async {
    history = const [];
    await settings.setString(_historyKey, '[]');
    _notify();
  }

  Future<void> _recordHistory(SyncHistoryEntry entry) async {
    final next = [entry, ...history];
    if (next.length > _maxHistory) next.removeRange(_maxHistory, next.length);
    history = next;
    try {
      await settings.setString(
        _historyKey,
        jsonEncode([for (final e in next) e.toJson()]),
      );
    } catch (_) {}
  }

  /// 估算下一次同步需要上传的清单与本地附件流量（不发起网络请求）。
  Future<SyncTransferEstimate> estimateTransfer() async {
    final cfg = config;
    if (cfg == null) {
      return const SyncTransferEstimate(
        manifestBytes: 0,
        pendingUploadBytes: 0,
        pendingFiles: 0,
        bytesByCategory: {},
      );
    }
    final store = DavStore(settings.db, cfg.identity);
    final local = await store.read(cfg.extras);
    final manifestJson = jsonEncode({
      'format': 1,
      'games': {for (final e in local.games.entries) '${e.key}': e.value},
      'prefs': local.prefs,
    });
    final manifestBytes = gzip.encode(utf8.encode(manifestJson)).length;
    final breakdown = <String, int>{};
    var pendingBytes = 0;
    var pendingFiles = 0;

    void accountFile(String category, String rel, String sub) {
      if (rel.isEmpty) return;
      final full = p.normalize(p.isAbsolute(rel) ? rel : p.join(root, rel));
      final base = p.join(root, sub);
      if (!p.isWithin(base, full)) return;
      final f = File(full);
      if (!f.existsSync()) return;
      final size = f.lengthSync();
      pendingBytes += size;
      pendingFiles++;
      breakdown[category] = (breakdown[category] ?? 0) + size;
    }

    for (final entry in local.games.entries) {
      final mediaMap = local.media[entry.key] ?? const {};
      if (cfg.extras.contains('cover')) {
        accountFile('封面', '${mediaMap['cover'] ?? ''}', 'covers');
      }
      if (cfg.extras.contains('background')) {
        accountFile('背景', '${mediaMap['background'] ?? ''}', 'covers');
      }
      if (cfg.extras.contains('shots')) {
        for (final k in object(entry.value['notes']).keys) {
          accountFile('游玩截图', '${mediaMap[k] ?? ''}', 'play_path');
        }
      }
      if (cfg.extras.contains('saves')) {
        final saveDir = Directory(p.join(root, 'saves', '${entry.key}'));
        if (saveDir.existsSync()) {
          for (final sub in saveDir.listSync(followLinks: false)) {
            if (sub is! Directory || sub.path.endsWith('.creating')) continue;
            final meta = File(p.join(sub.path, 'backup.json'));
            if (!meta.existsSync()) continue;
            try {
              final m = object(jsonDecode(meta.readAsStringSync()));
              for (final row in (m['files'] as List? ?? const [])) {
                final rel = (row as Map)['rel'] as String? ?? '';
                if (rel.isEmpty) continue;
                accountFile('存档备份', p.join(sub.path, rel), 'saves');
              }
            } catch (_) {}
          }
        }
      }
    }

    return SyncTransferEstimate(
      manifestBytes: manifestBytes,
      pendingUploadBytes: pendingBytes,
      pendingFiles: pendingFiles,
      bytesByCategory: breakdown,
    );
  }

  void schedule() {
    if (_closed || config?.auto != true || conflicts.isNotEmpty || _paused) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 5), () {
      if (!busy && !_paused) sync();
    });
  }

  Future<void> configure(DavConfig? value) async {
    if (busy) throw StateError('请等待同步结束');
    if (value != null) {
      value.base;
      if (value.phrase.isNotEmpty && value.phrase.length < 8) {
        throw StateError('独立口令至少需要 8 个字符');
      }
    }
    await settings.setString(_key, value?.encode() ?? '');
    config = value;
    _cipher = null;
    conflicts = [];
    _answers.clear();
    _paused = false;
    failed = false;
    status = value == null ? '已断开，云端数据仍然保留' : '已配置';
    await settings.setString('dav.last', status);
    _startTimers();
    _notify();
  }

  Future<void> remove(List<int> ids, {required bool everywhere}) async {
    if (busy) throw StateError('同步进行中，请稍后再移除');
    await DavStore(settings.db, config!.identity).remove(ids, everywhere);
    conflicts = [];
    _answers.clear();
    schedule();
    _notify();
  }

  Future<void> sync({Map<String, bool> choices = const {}}) async {
    final cfg = config;
    if (_closed || busy || cfg == null) return;
    if (playing?.call() == true) {
      status = '游戏结束后可同步';
      _notify();
      return;
    }
    _answers.addAll(choices);
    _debounce?.cancel();
    busy = true;
    status = cfg.isS3 ? '正在连接 S3 存储…' : '正在连接 WebDAV…';
    failed = false;
    _notify();
    final client = _current = createSyncRemoteClient(cfg);
    var syncedGames = 0;
    try {
      syncedGames = await _exchange(cfg, client);
      if (conflicts.isEmpty && !_closed) {
        _answers.clear();
        revision++;
        status = '上次同步成功  ${DateTime.now().toString().substring(0, 19)}';
        await settings.setString('dav.last', status);
        _stamp = await dbStamp(settings.db);
        _paused = false;
        await _recordHistory(SyncHistoryEntry(
          timestamp: DateTime.now(),
          backend: cfg.backend,
          endpointHost: cfg.displayEndpoint,
          outcome: 'success',
          summary: '同步完成（$syncedGames 部作品）',
          bytesUploaded: client.bytesUploaded,
          bytesDownloaded: client.bytesDownloaded,
          requests: client.requests,
          gamesCount: syncedGames,
        ));
      } else if (conflicts.isNotEmpty) {
        // 清理已不再匹配当前冲突摘要的过期决策，防止复核时沿用旧决定
        final currentIds = {for (final c in conflicts) c.id};
        _answers.removeWhere((k, _) => !currentIds.contains(k));
        status = '有 ${conflicts.length} 项待你确认';
        await _recordHistory(SyncHistoryEntry(
          timestamp: DateTime.now(),
          backend: cfg.backend,
          endpointHost: cfg.displayEndpoint,
          outcome: 'conflicts',
          summary: '发现 ${conflicts.length} 项冲突待确认',
          bytesUploaded: client.bytesUploaded,
          bytesDownloaded: client.bytesDownloaded,
          requests: client.requests,
          gamesCount: syncedGames,
          conflictsCount: conflicts.length,
        ));
      }
    } catch (e) {
      failed = true;
      _paused = true;
      status = e is StateError
          ? e.message
          : e is HandshakeException
              ? 'HTTPS 证书验证失败'
              : e is FormatException
                  ? '云端数据格式无效，已停止同步'
                  : '同步失败，请检查网络、账号和云端数据';
      await _recordHistory(SyncHistoryEntry(
        timestamp: DateTime.now(),
        backend: cfg.backend,
        endpointHost: cfg.displayEndpoint,
        outcome: 'error',
        summary: status,
        bytesUploaded: client.bytesUploaded,
        bytesDownloaded: client.bytesDownloaded,
        requests: client.requests,
      ));
      if (cfg.auto && !_closed) {
        _retry?.cancel();
        _retry = Timer(const Duration(minutes: 3), () {
          _paused = false;
          _startTimers();
        });
      }
    } finally {
      client.close();
      _current = null;
      busy = false;
      _notify();
    }
  }

  Future<int> _exchange(DavConfig cfg, SyncRemoteClient client) async {
    final store = DavStore(settings.db, cfg.identity);
    await client.prepare();
    final wire = await client.get(DavClient.manifest);
    final prior = _cipher;
    final codec = _cipher = (prior != null &&
            wire != null &&
            wire.length >= 20 &&
            listEquals(prior.salt, wire.sublist(4, 20)))
        ? prior
        : await DavCipher.create(cfg.phrase, wire);
    final remote = wire == null
        ? <String, dynamic>{
            'format': 1,
            'games': <String, dynamic>{},
            'prefs': <String, dynamic>{}
          }
        : await Isolate.run(() => _decode(codec, wire));
    final remoteGames = object(remote['games']);
    final local = await store.read(cfg.extras);
    final state = local.state;
    final previous = object(state['base']);
    if (previous.isNotEmpty && wire == null) throw StateError('云端清单不存在，已暂停同步，请检查远端目录');
    final base = object(previous['games']);
    final ids = object(state['links']);
    final hidden = Set<String>.from(state['hidden'] ?? []);
    final deletes = Set<String>.from(state['delete'] ?? []);
    for (final entry in ids.entries.toList()) {
      if (!local.games.containsKey(int.parse(entry.key))) {
        hidden.add(entry.value);
        ids.remove(entry.key);
      }
    }
    if (base.keys.any((k) => !remoteGames.containsKey(k))) {
      throw StateError('远端清单缺少已有记录，请检查是否回滚了网盘版本');
    }
    status = '正在核对游戏、游玩记录和附件…';
    _notify();
    final media =
        DavMedia(root, client, codec, _objects(remoteGames), object(state['cache']));
    await local.addMedia(media, cfg.extras);
    final merge = DavMerge(cfg.extras, _answers);
    final games = <String, dynamic>{...remoteGames};
    final occupied = {...ids.values.cast<String>(), ...hidden, ...deletes};
    for (final entry in local.games.entries) {
      final id = '${entry.key}';
      final row = entry.value;
      final saved = ids[id] as String?;
      final uid = (saved != null && remoteGames.containsKey(saved))
          ? saved
          : merge.match(id, row, remoteGames, occupied) ?? saved ?? randomId();
      ids[id] = uid;
      occupied.add(uid);
      final ancestor = object(base[uid]);
      final server = object(remoteGames[uid]);
      // A previously disabled media option must not erase the cloud copy.
      for (final key in ['cover', 'background']) {
        if (!row.containsKey(key)) ancestor.remove(key);
      }
      if (cfg.extras.contains('shots') &&
          !Set.from(state['options'] ?? []).contains('shots')) {
        ancestor.remove('notes');
      }
      games[uid] = merge.merge(uid, ancestor, row, server);
    }
    for (final uid in deletes) {
      if (remoteGames[uid] != null) {
        games[uid] = merge.merge(
            uid, object(base[uid]), {'deleted': true}, object(remoteGames[uid]));
      }
    }
    final prefs = object(remote['prefs']);
    if (cfg.extras.contains('prefs')) {
      for (final k in prefKeys) {
        final value = merge.field(
            'prefs', '普通偏好', k, previous['prefs']?[k], local.prefs[k], prefs[k]);
        if (value != null) prefs[k] = value;
      }
    }
    conflicts = merge.conflicts;
    if (conflicts.isNotEmpty) return games.length;
    if (_closed || playing?.call() == true || local.stamp != await dbStamp(settings.db)) {
      throw StateError('游戏或本机数据有变化，稍后重试');
    }
    final result = {'format': 1, 'games': games, 'prefs': prefs};
    final newLinks = !same(ids, state['links']);
    if (newLinks) {
      // Reserve identities before publishing, so retrying after disconnection
      // never creates a second entry for a game without a provider ID.
      await settings.db.transaction((tx) async {
        if (local.stamp != await dbStamp(tx)) throw StateError('本机数据有变化，稍后重试');
        await store.save(tx, {...state, 'links': ids});
        local.stamp = await dbStamp(tx);
      });
    }
    if (wire == null || !same(result, remote)) {
      status = '正在发布同步清单…';
      _notify();
      final payload = await Isolate.run(() => _encode(codec, result));
      await client.commit(wire, payload);
    }
    if (_closed || playing?.call() == true) throw StateError('下次同步继续应用云端变更');
    final removed = [
      for (final entry in ids.entries)
        if (games[entry.value]?['deleted'] == true &&
            local.paths[int.parse(entry.key)] != null)
          local.paths[int.parse(entry.key)]!
    ];
    await store.apply(local, result, ids, hidden, media, cfg.extras);
    if (removed.isNotEmpty) await onRemoved?.call(removed);
    if (cfg.extras.contains('prefs')) settings.invalidateCache();
    return games.values.where((v) => v is Map && v['deleted'] != true).length;
  }

  @override
  void dispose() {
    _closed = true;
    _retry?.cancel();
    _poll?.cancel();
    _debounce?.cancel();
    _current?.close();
    super.dispose();
  }
}
