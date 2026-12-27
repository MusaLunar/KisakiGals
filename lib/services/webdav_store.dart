import 'dart:convert';
import 'dart:math';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/models.dart';
import '../data/settings_store.dart';
import 'webdav_client.dart';
import 'webdav_media.dart';
import 'webdav_merge.dart';

const prefKeys = [
  SettingsStore.kThemeMode,
  SettingsStore.kAccentPreset,
  SettingsStore.kLibraryLayout,
  SettingsStore.kLibrarySidebar,
  SettingsStore.kDiscoverLayout,
  SettingsStore.kDiscoverSidebar,
  SettingsStore.kPerformanceMode,
  SettingsStore.kTrackingMode
];
const _sourceFields = ['source_id', 'rating', 'vote_count'];
const _tagFields = ['tag', 'weight', 'source'];
Json _take(Map row, List<String> keys) => {
      for (final k in keys)
        if (row.containsKey(k)) k: row[k]
    };

Future<String> dbStamp(DatabaseExecutor db) async =>
    (await db.rawQuery('SELECT total_changes(),data_version FROM pragma_data_version'))
        .single
        .values
        .join('/');

/// Additional local bookkeeping is kept outside the list of synced fields.
/// Existing v5 games/sessions remain usable by older builds.
class DavStore {
  final Database db;
  final String scope;
  DavStore(this.db, this.scope);
  Future<Json> state(DatabaseExecutor tx) async {
    await tx.execute(
        'CREATE TABLE IF NOT EXISTS dav_state(scope TEXT PRIMARY KEY, value TEXT NOT NULL)');
    final row = await tx.query('dav_state', where: 'scope=?', whereArgs: [scope]);
    return row.isEmpty
        ? <String, dynamic>{}
        : object(jsonDecode(row.single['value'] as String));
  }

  Future<void> save(DatabaseExecutor tx, Json value) async {
    await tx.insert('dav_state', {'scope': scope, 'value': jsonEncode(value)},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> remove(List<int> ids, bool all) async {
    await db.transaction((tx) async {
      final s = await state(tx);
      final hidden = Set<String>.from(s['hidden'] ?? []),
          deletes = Set<String>.from(s['delete'] ?? []);
      final links = object(s['links']);
      for (final id in ids) {
        final key = links.remove('$id');
        if (key != null) {
          if (all) {
            deletes.add(key);
          } else {
            hidden.add(key);
          }
        }
        await tx.delete('games', where: 'id=?', whereArgs: [id]);
      }
      await save(tx,
          {...s, 'links': links, 'hidden': hidden.toList(), 'delete': deletes.toList()});
    });
  }

  Future<DavLibrary> read(Set<String> extras) async {
    final result = DavLibrary();
    await db.transaction((tx) async {
      result.state = await state(tx);
      result.stamp = await dbStamp(tx);
      for (final row in await tx.query('games', columns: [
        'id',
        ...fields,
        'created_at',
        'total_seconds',
        'cover_path',
        'background_url',
        'exe_path'
      ])) {
        final id = row['id'] as int;
        result.paths[id] = row['exe_path'] as String;
        result.games[id] = {
          ..._take(row, fields),
          'created_at': row['created_at'],
          'sources': <String, dynamic>{},
          'tags': <dynamic>[],
          'extra': row['total_seconds'],
          'sessions': <String, dynamic>{},
          'notes': <String, dynamic>{},
          'saves': <String, dynamic>{}
        };
        result.media[id] = {
          'cover': row['cover_path'],
          'background': row['background_url']
        };
      }
      for (final row in await tx.query('game_sources',
          columns: ['game_id', 'source', ..._sourceFields], orderBy: 'source')) {
        result.games[row['game_id']]!['sources'][row['source']] = _take(row, _sourceFields);
      }
      for (final row in await tx.query('game_tags', orderBy: 'tag,source')) {
        result.games[row['game_id']]!['tags'].add(_take(row, _tagFields));
      }
      for (final row in await tx.query('game_sessions',
          where: 'closed = 1', orderBy: 'start_ts')) {
        final g = result.games[row['game_id']]!;
        final startTs = row['start_ts'] as String;
        final endTs = row['end_ts'] as String;
        final sec = (row['seconds'] as num).toInt();
        final rawUid = (row['session_uid'] as String?) ?? '';
        final legacyKey = GameSession.legacyUid(startTs, endTs, sec);
        final key = rawUid.isNotEmpty ? rawUid : legacyKey;
        final note = (row['note'] as String?) ?? '';
        final manual = ((row['manual'] as num?)?.toInt() ?? 0) != 0;
        final updatedAt = (row['updated_at'] as String?) ?? '';
        if (key == legacyKey && note.isEmpty && !manual) {
          g['sessions'][key] = [startTs, endTs, sec];
        } else {
          g['sessions'][key] = {
            'start': startTs,
            'end': endTs,
            'seconds': sec,
            if (note.isNotEmpty) 'note': note,
            if (manual) 'manual': true,
            if (updatedAt.isNotEmpty) 'updated_at': updatedAt,
          };
        }
        g['extra'] = max(0, (g['extra'] as int) - sec);
      }
      try {
        for (final row in await tx.query('game_session_tombstones')) {
          final g = result.games[row['game_id']];
          if (g == null) continue;
          final tombs = (g['session_tombstones'] ??= <String, dynamic>{})
              as Map<String, dynamic>;
          tombs[row['session_uid'] as String] =
              (row['deleted_at'] as String?) ?? '';
        }
      } catch (_) {}
      try {
        for (final row in await tx.query('game_imported_playtime')) {
          final g = result.games[row['game_id']];
          if (g == null) continue;
          final sec = (row['seconds'] as num?)?.toInt() ?? 0;
          if (sec <= 0) continue;
          final imp = (g['imported_totals'] ??= <String, dynamic>{})
              as Map<String, dynamic>;
          imp[row['source_key'] as String] = sec;
        }
      } catch (_) {}
      for (final row in await tx.query('play_path_nodes', orderBy: 'id')) {
        final id = row['game_id'] as int;
        var key = row['created_at'] as String;
        final notes = result.games[id]!['notes'];
        while (result.nodeIds.containsKey('$id/$key')) {
          key = '$key+';
        }
        result.nodeIds['$id/$key'] = row['id'] as int;
        result.media[id]![key] = row['image_path'];
        if ((row['note'] as String).isNotEmpty || extras.contains('shots')) {
          notes[key] = {'note': row['note']};
        }
      }
      if (extras.contains('prefs')) {
        for (final row in await tx.query('settings',
            where: 'key IN (${List.filled(prefKeys.length, '?').join(',')})',
            whereArgs: prefKeys)) {
          result.prefs[row['key'] as String] = row['value'];
        }
      }
    });
    return result;
  }

  Future<void> apply(DavLibrary local, Json cloud, Json links, Set<String> hidden,
      DavMedia files, Set<String> extras) async {
    final media = <String, Json>{};
    final games = object(cloud['games']);
    final ids = {for (final e in links.entries) e.value as String: int.parse(e.key)};
    for (final e in games.entries) {
      if (hidden.contains(e.key) || e.value['deleted'] == true) continue;
      final old = local.games[ids[e.key]];
      final g = object(e.value);
      final paths = media[e.key] = <String, dynamic>{};
      for (final key in ['cover', 'background']) {
        if (!extras.contains(key) || old?[key] == g[key]) continue;
        paths[key] = g[key] == null ? '' : await files.image(g[key], 'covers');
      }
      if (extras.contains('shots')) {
        for (final note in object(g['notes']).entries) {
          final image = note.value['image'];
          if (old?['notes'][note.key]?['image'] != image) {
            paths[note.key] = image == null ? '' : await files.image(image, 'play_path');
          }
        }
      }
    }
    await db.transaction((tx) async {
      if (await dbStamp(tx) != local.stamp) throw StateError('同步期间本机内容已更改，保留改动并稍后重试');
      final now = DateTime.now().toIso8601String();
      for (final e in games.entries) {
        if (hidden.contains(e.key)) continue;
        final g = object(e.value);
        var id = ids[e.key];
        if (g['deleted'] == true) {
          if (id != null) {
            await tx.delete('games', where: 'id=?', whereArgs: [id]);
            links.remove('$id');
          }
          continue;
        }
        final old = local.games[id];
        final paths = media[e.key]!;
        final changes = <String, dynamic>{
          for (final k in fields)
            if (old?[k] != g[k] && g.containsKey(k)) k: g[k],
          if (paths.containsKey('cover')) 'cover_path': paths['cover'],
          if (paths.containsKey('background')) 'background_url': paths['background'],
        };
        if (g['name'] is! String ||
            g['play_status'] is! int ||
            (g['play_status'] as int) < 1 ||
            (g['play_status'] as int) > 5) {
          throw const FormatException('游戏字段无效');
        }
        if (id == null) {
          id = await tx.insert('games',
              {...changes, 'created_at': g['created_at'] ?? now, 'updated_at': now});
          links['$id'] = e.key;
        } else if (changes.isNotEmpty) {
          await tx.update('games', {...changes, 'updated_at': now},
              where: 'id=?', whereArgs: [id]);
        }
        if (!same(g['tags'], old?['tags'])) {
          await tx.delete('game_tags', where: 'game_id=?', whereArgs: [id]);
          for (final t in g['tags'] as List) {
            await tx.insert('game_tags', {'game_id': id, ..._take(t, _tagFields)});
          }
        }
        final sources = object(g['sources']);
        final prev = object(old?['sources']);
        for (final key in {...sources.keys, ...prev.keys}) {
          if (same(prev[key], sources[key])) continue;
          final where = [id, key];
          if (sources[key] == null) {
            await tx.delete('game_sources',
                where: 'game_id=? AND source=?', whereArgs: where);
          } else {
            final data = _take(sources[key], _sourceFields);
            if (prev[key] == null) {
              await tx.insert('game_sources', {'game_id': id, 'source': key, ...data});
            } else {
              await tx.update('game_sources',
                  {...data, if (prev[key]['source_id'] != data['source_id']) 'raw': ''},
                  where: 'game_id=? AND source=?', whereArgs: where);
            }
          }
        }
        final sessions = object(g['sessions']);
        final previous = object(old?['sessions']);
        final tombstones = object(g['session_tombstones']);
        final prevTombstones = object(old?['session_tombstones']);
        if (old == null ||
            !same(previous, sessions) ||
            !same(prevTombstones, tombstones) ||
            old['extra'] != g['extra']) {
          int total = (g['extra'] as num? ?? 0).toInt();
          String first = '', last = '';
          final dailyTotals = <String, int>{};
          final parsedSessions =
              <String, ({String start, String end, int sec, String note, bool manual, String updatedAt, int hour})>{};

          for (final row in sessions.entries) {
            final uid = row.key;
            final val = row.value;
            String startStr;
            String endStr;
            int sec;
            String note = '';
            bool manual = false;
            String updatedAt = now;
            if (val is List && val.length >= 3) {
              startStr = val[0] as String;
              endStr = val[1] as String;
              sec = (val[2] as num).toInt();
              if (sec < 0 || digest(utf8.encode(jsonEncode(val))) != uid) {
                throw const FormatException('游玩记录无效');
              }
            } else if (val is Map) {
              startStr = (val['start'] ?? '') as String;
              endStr = (val['end'] ?? '') as String;
              sec = (val['seconds'] as num? ?? -1).toInt();
              note = (val['note'] ?? '') as String;
              manual = val['manual'] == true;
              updatedAt = (val['updated_at'] as String?)?.isNotEmpty == true
                  ? val['updated_at'] as String
                  : now;
              if (sec < 0 || uid.trim().isEmpty) {
                throw const FormatException('游玩记录无效');
              }
            } else {
              throw const FormatException('游玩记录无效');
            }
            final start = DateTime.parse(startStr);
            final end = DateTime.parse(endStr);
            total += sec;
            if (first.isEmpty || first.compareTo(startStr) > 0) first = startStr;
            if (last.compareTo(endStr) < 0) last = endStr;
            final split = GameSession.splitSecondsByDate(start, end, sec);
            for (final d in split.entries) {
              dailyTotals[d.key] = (dailyTotals[d.key] ?? 0) + d.value;
            }
            parsedSessions[uid] = (
              start: startStr,
              end: endStr,
              sec: sec,
              note: note,
              manual: manual,
              updatedAt: updatedAt,
              hour: start.hour,
            );
          }

          // 同步更新本地已闭合会话（新增 / 覆写编辑 / 移除已删会话），不动 closed=0 活跃检查点
          await tx.delete(
            'game_sessions',
            where: 'game_id = ? AND closed = 1',
            whereArgs: [id],
          );
          for (final entry in parsedSessions.entries) {
            final s = entry.value;
            await tx.insert('game_sessions', {
              'game_id': id,
              'start_ts': s.start,
              'end_ts': s.end,
              'seconds': s.sec,
              'date': s.start.substring(0, 10),
              'hour': s.hour,
              'closed': 1,
              'session_uid': entry.key,
              'note': s.note,
              'manual': s.manual ? 1 : 0,
              'updated_at': s.updatedAt,
            });
          }

          // 同步删除墓碑，避免旧记录在后续同步复活
          await tx.delete(
            'game_session_tombstones',
            where: 'game_id = ?',
            whereArgs: [id],
          );
          for (final t in tombstones.entries) {
            await tx.insert(
              'game_session_tombstones',
              {
                'game_id': id,
                'session_uid': t.key,
                'deleted_at': '${t.value ?? now}',
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }

          await tx.delete('daily_stats', where: 'game_id = ?', whereArgs: [id]);
          for (final d in dailyTotals.entries) {
            if (d.value <= 0) continue;
            await tx.insert('daily_stats', {
              'game_id': id,
              'date': d.key,
              'seconds': d.value,
            });
          }

          await tx.update(
            'games',
            {
              'total_seconds': total,
              'first_played_at': first,
              'last_played_at': last,
              'updated_at': now,
            },
            where: 'id=?',
            whereArgs: [id],
          );
        }
        final impTotals = object(g['imported_totals']);
        final prevImpTotals = object(old?['imported_totals']);
        if (old == null || !same(prevImpTotals, impTotals)) {
          await tx.execute('''
            CREATE TABLE IF NOT EXISTS game_imported_playtime (
              game_id INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
              source_key TEXT NOT NULL,
              seconds INTEGER NOT NULL DEFAULT 0,
              updated_at TEXT NOT NULL DEFAULT '',
              PRIMARY KEY(game_id, source_key)
            )
          ''');
          await tx.delete(
            'game_imported_playtime',
            where: 'game_id = ?',
            whereArgs: [id],
          );
          for (final entry in impTotals.entries) {
            final sec = (entry.value as num?)?.toInt() ?? 0;
            if (entry.key.trim().isEmpty || sec <= 0) continue;
            await tx.insert(
              'game_imported_playtime',
              {
                'game_id': id,
                'source_key': entry.key.trim(),
                'seconds': sec,
                'updated_at': now,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        }
        final notes = object(g['notes']), oldNotes = object(old?['notes']);
        for (final key in {...notes.keys, ...oldNotes.keys}) {
          if (same(notes[key], oldNotes[key])) continue;
          final nodeId = local.nodeIds['$id/$key'];
          if (notes[key] == null) {
            if (nodeId != null) {
              await tx.delete('play_path_nodes', where: 'id=?', whereArgs: [nodeId]);
            }
            continue;
          }
          final text = notes[key]['note'] as String;
          if (text.isEmpty && !extras.contains('shots')) continue;
          final row = {
            'note': text,
            if (paths.containsKey(key)) 'image_path': paths[key],
            'updated_at': now
          };
          if (nodeId == null) {
            await tx.insert('play_path_nodes', {
              'game_id': id,
              'created_at': DateTime.parse(key.replaceAll('+', '')).toIso8601String(),
              ...row
            });
          } else {
            await tx.update('play_path_nodes', row, where: 'id=?', whereArgs: [nodeId]);
          }
        }
      }
      if (extras.contains('prefs')) {
        for (final e in object(cloud['prefs']).entries) {
          if (!prefKeys.contains(e.key) ||
              e.value is! String ||
              e.value == local.prefs[e.key]) {
            continue;
          }
          await tx.insert('settings', {'key': e.key, 'value': e.value},
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      await save(tx, {
        'base': cloud,
        'links': links,
        'hidden': hidden.toList(),
        'cache': files.cache,
        'options': extras.toList()
      });
    });
    if (extras.contains('saves')) {
      for (final e in links.entries) {
        final g = games[e.value];
        if (g != null && g['deleted'] != true) {
          await files.restoreSnapshots(int.parse(e.key), object(g['saves']));
        }
      }
    }
  }
}

class DavLibrary {
  late Json state;
  late String stamp;
  final games = <int, Json>{};
  final paths = <int, String>{};
  final media = <int, Json>{};
  final nodeIds = <String, int>{};
  final prefs = <String, dynamic>{};

  Future<void> addMedia(DavMedia files, Set<String> extras) async {
    for (final entry in games.entries) {
      final g = entry.value;
      final paths = media[entry.key]!;
      for (final key in ['cover', 'background']) {
        if (extras.contains(key)) {
          final file = await files.put(paths[key], 'covers', image: true);
          if (file != null) g[key] = file;
        }
      }
      if (extras.contains('shots')) {
        for (final e in object(g['notes']).entries) {
          final file = await files.put(paths[e.key], 'play_path', image: true);
          if (file != null) e.value['image'] = file;
        }
      }
      if (extras.contains('saves')) g['saves'] = await files.snapshots(entry.key);
    }
  }
}
