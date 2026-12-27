import 'dart:convert';

import '../core/utils.dart';
import 'webdav_client.dart';

bool same(Object? a, Object? b) {
  if (a == b) return true;
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every((k) => b.containsKey(k) && same(a[k], b[k]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!same(a[i], b[i])) return false;
    }
    return true;
  }
  return false;
}

class DavConflict {
  final String id, title, field, local, cloud;
  final bool pairing;
  const DavConflict(this.id, this.title, this.field, this.local, this.cloud,
      {this.pairing = false});
}

const fields = [
  'name',
  'name_cn',
  'aliases',
  'developer',
  'release_date',
  'summary',
  'nsfw',
  'play_status',
  'user_rating',
  'user_review',
  'is_favorite'
];
const _labels = {
  'name': '原名',
  'name_cn': '中文名',
  'aliases': '别名',
  'developer': '开发商',
  'release_date': '发售日',
  'summary': '简介',
  'nsfw': '分级',
  'play_status': '游玩状态',
  'user_rating': '评分',
  'user_review': '短评',
  'is_favorite': '收藏',
  'tags': '标签',
  'note': '笔记',
  'image': '截图',
  'cover': '封面',
  'background': '背景',
  'deleted': '删除与编辑冲突',
  'extra': '历史时长',
  'notes': '游玩笔记',
  'sessions': '游玩记录',
};

/// The base is the last successfully exchanged state, never a wall clock.
/// A conflict decision applies only to the exact values shown to the user.
class DavMerge {
  final Set<String> extras;
  final Map<String, bool> answers;
  final conflicts = <DavConflict>[];
  DavMerge(this.extras, this.answers);
  bool _choose(String uid, String title, String field, dynamic local, dynamic remote,
      {bool pairing = false}) {
    final id = digest(utf8.encode(jsonEncode([uid, field, local, remote])));
    if (answers.containsKey(id)) return answers[id]!;
    String display(dynamic value) => value == null
        ? '已删除'
        : value is String
            ? value
            : jsonEncode(value);
    conflicts.add(DavConflict(
        id, title, _labels[field] ?? field, display(local), display(remote),
        pairing: pairing));
    return true;
  }

  String? match(String uid, Json local, Json cloud, Set<String> occupied) {
    final src = object(local['sources']);
    final keys = <String>{
      for (final k in ['name', 'name_cn'])
        if ('${local[k]}'.isNotEmpty) normalizeForMatch(local[k])
    }..remove('');
    final byId = <String>[];
    final byName = <String>[];
    for (final e in cloud.entries) {
      if (occupied.contains(e.key) || e.value['deleted'] == true) continue;
      final other = object(e.value['sources']);
      final shared = src.keys
          .toSet()
          .intersection(other.keys.toSet())
          .where((k) => src[k]['source_id'] != '' && other[k]['source_id'] != '');
      if (shared.any((k) => src[k]['source_id'] != other[k]['source_id'])) continue;
      if (shared.isNotEmpty) {
        byId.add(e.key);
        continue;
      }
      if (['name', 'name_cn']
          .any((k) => keys.contains(normalizeForMatch(e.value[k] ?? '')))) {
        byName.add(e.key);
      }
    }
    if (byId.length == 1) return byId.first;
    for (final key in byId.isNotEmpty ? byId : byName) {
      String label(Json g) =>
          [g['name'], g['developer'], g['release_date']].where((v) => v != '').join(' · ');
      if (!_choose('$uid-$key', local['name'], '是否为同一作品', label(local), label(cloud[key]),
          pairing: true)) {
        return key;
      }
    }
    return null;
  }

  dynamic field(
      String uid, String title, String field, dynamic base, dynamic local, dynamic remote) {
    if (same(local, remote) || same(remote, base)) return local;
    if (same(local, base)) return remote;
    if (base == null) {
      bool empty(dynamic x) => x == null || x == '' || x == 0 || x is List && x.isEmpty;
      if (empty(local)) return remote;
      if (empty(remote)) return local;
    }
    return _choose(uid, title, field, local, remote) ? local : remote;
  }

  Json merge(String uid, Json base, Json local, Json remote) {
    if (remote.isEmpty || same(local, remote)) return local;
    final name = local['name'] ?? remote['name'] ?? '游戏';
    if (remote['deleted'] == true || local['deleted'] == true) {
      final deleting = local['deleted'] == true;
      final other = deleting ? remote : local;
      final unchanged = other.keys.every((k) {
        if (!deleting && k == 'saves' && !extras.contains('saves')) return true;
        if (!deleting && k == 'notes' && !extras.contains('shots')) {
          final textOnly = {
            for (final n in object(base[k]).entries)
              if (n.value['note'] != '') n.key: {'note': n.value['note']}
          };
          return same(other[k], textOnly);
        }
        return same(other[k], base[k]);
      });
      if (unchanged || other['deleted'] == true) return {'deleted': true};
      final keepLocal = _choose(
          uid, name, 'deleted', deleting ? '移除' : '保留本机修改', deleting ? '保留云端修改' : '移除');
      return keepLocal ? local : remote;
    }
    final out = <String, dynamic>{'created_at': remote['created_at']};
    final lImp = object(local['imported_totals']);
    final rImp = object(remote['imported_totals']);
    final bImp = object(base['imported_totals']);
    final mergedImp = <String, dynamic>{};
    for (final k in {...lImp.keys, ...rImp.keys}) {
      final lv = (lImp[k] as num?)?.toInt() ?? 0;
      final rv = (rImp[k] as num?)?.toInt() ?? 0;
      final mv = lv >= rv ? lv : rv;
      if (mv > 0) mergedImp[k] = mv;
    }
    if (mergedImp.isNotEmpty) {
      out['imported_totals'] = mergedImp;
    }

    for (final key in [...fields, 'extra', 'tags', 'cover', 'background']) {
      if ((key == 'cover' || key == 'background') && !extras.contains(key)) {
        if (remote.containsKey(key)) out[key] = remote[key];
        continue;
      }
      if (key == 'extra' && mergedImp.isNotEmpty) {
        final bExtra = (base['extra'] as num?)?.toInt() ?? 0;
        final lExtra = (local['extra'] as num?)?.toInt() ?? 0;
        final rExtra = (remote['extra'] as num?)?.toInt() ?? 0;
        if (lExtra != rExtra && lExtra != bExtra && rExtra != bExtra) {
          int sumMap(Json m) => m.values
              .fold<int>(0, (acc, v) => acc + ((v as num?)?.toInt() ?? 0));
          final bImpSum = sumMap(bImp);
          final lImpSum = sumMap(lImp);
          final rImpSum = sumMap(rImp);
          final mergedImpSum = sumMap(mergedImp);
          final lDelta = lExtra - bExtra;
          final rDelta = rExtra - bExtra;
          final lImpDelta = lImpSum - bImpSum;
          final rImpDelta = rImpSum - bImpSum;
          // 若双方 extra 增量均严格来自同源累计导入更新，则按合并后的导入账本差值收敛，避免重复叠加
          if (lDelta == lImpDelta && rDelta == rImpDelta) {
            final nextExtra = bExtra + (mergedImpSum - bImpSum);
            out['extra'] = nextExtra < 0 ? 0 : nextExtra;
            continue;
          }
        }
      }
      final value = field(uid, name, key, base[key], local[key], remote[key]);
      if (value != null) out[key] = value;
    }
    // Each source is independent. Session events are immutable. A copy
    // from an older database has the same start and end timestamps.
    final src = object(local['sources']),
        rSrc = object(remote['sources']),
        bSrc = object(base['sources']);
    final sources = <String, dynamic>{};
    for (final k in {...src.keys, ...rSrc.keys}) {
      final v = field(uid, name, k, bSrc[k], src[k], rSrc[k]);
      if (v != null) sources[k] = v;
    }
    out['sources'] = sources;
    // 会话三方合并：以稳定 session_uid 识别新增、编辑与删除墓碑，避免旧记录复活或重复计入。
    final lSess = object(local['sessions']);
    final rSess = object(remote['sessions']);
    final bSess = object(base['sessions']);
    final lTomb = object(local['session_tombstones']);
    final rTomb = object(remote['session_tombstones']);
    final bTomb = object(base['session_tombstones']);
    final sessions = <String, dynamic>{};
    final tombstones = <String, dynamic>{};
    final nowIso = DateTime.now().toIso8601String();
    for (final k in {...lSess.keys, ...rSess.keys, ...lTomb.keys, ...rTomb.keys}) {
      final a = lSess[k], b = rSess[k], before = bSess[k];
      final aDel = lTomb.containsKey(k) || (a == null && before != null);
      final bDel = rTomb.containsKey(k) || (b == null && before != null);
      final baseDel = bTomb.containsKey(k) && before == null;
      if (a == null && b == null) {
        final ts = lTomb[k] ?? rTomb[k];
        if (ts != null) tombstones[k] = ts;
        continue;
      }
      if (aDel && bDel) {
        tombstones[k] = lTomb[k] ?? rTomb[k] ?? nowIso;
        continue;
      }
      if (aDel && b != null) {
        if (baseDel) {
          sessions[k] = b;
          continue;
        }
        if (before == null || same(b, before)) {
          tombstones[k] = lTomb[k] ?? nowIso;
          continue;
        }
        final v = field('$uid-session-$k', name, 'sessions', before, null, b);
        if (v == null) {
          tombstones[k] = lTomb[k] ?? nowIso;
        } else {
          sessions[k] = v;
        }
        continue;
      }
      if (bDel && a != null) {
        if (baseDel) {
          sessions[k] = a;
          continue;
        }
        if (before == null || same(a, before)) {
          tombstones[k] = rTomb[k] ?? nowIso;
          continue;
        }
        final v = field('$uid-session-$k', name, 'sessions', before, a, null);
        if (v == null) {
          tombstones[k] = rTomb[k] ?? nowIso;
        } else {
          sessions[k] = v;
        }
        continue;
      }
      if (a == null) {
        sessions[k] = b;
        continue;
      }
      if (b == null) {
        sessions[k] = a;
        continue;
      }
      if (same(a, b)) {
        sessions[k] = a;
        continue;
      }
      final v = field('$uid-session-$k', name, 'sessions', before, a, b);
      if (v != null) sessions[k] = v;
    }
    out['sessions'] = sessions;
    if (tombstones.isNotEmpty) {
      out['session_tombstones'] = tombstones;
    }
    out['saves'] = {...object(remote['saves']), ...object(local['saves'])};
    final left = object(local['notes']),
        right = object(remote['notes']),
        old = object(base['notes']);
    final notes = <String, dynamic>{};
    for (final k in {...left.keys, ...right.keys}) {
      final a = left[k], b = right[k], before = old[k];
      if (a == null || b == null) {
        if (!extras.contains('shots') &&
            a == null &&
            b?['note'] == '' &&
            b?['image'] != null) {
          notes[k] = b;
          continue;
        }
        final v = field('$uid-$k', name, 'notes', before, a, b);
        if (v != null) notes[k] = v;
        continue;
      }
      final note = field('$uid-$k', name, 'note', before?['note'], a['note'], b['note']);
      final image = extras.contains('shots')
          ? field('$uid-$k', name, 'image', before?['image'], a['image'], b['image'])
          : b['image'];
      notes[k] = {'note': note, if (image != null) 'image': image};
    }
    out['notes'] = notes;
    return out;
  }
}
