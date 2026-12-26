/// 游戏仓储：games/game_sources/game_tags/game_sessions/daily_stats 的访问与聚合。
library;

import 'dart:io';
import 'dart:isolate';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/constants.dart';
import '../core/media_paths.dart';
import '../core/utils.dart';
import '../services/device.dart';
import 'models.dart';

part 'library_cache.dart';

class GameRepository implements GameLocationStore {
  final Database db;
  GameRepository(this.db);

  _LibraryCache? _lastRead;

  // total_changes 反映本连接写入，data_version 反映其他连接的提交。
  // 每次读只检查一次，旧请求即使后完成也只能写回自己的版本。
  Future<_LibraryCache> _cache() async {
    final stamp = (await db.rawQuery(
      'SELECT total_changes() AS writes, data_version FROM pragma_data_version',
    ))
        .single;
    final version = (stamp['writes'] as int, stamp['data_version'] as int);
    final cache = _lastRead;
    if (cache != null && cache.version == version) return cache;
    return _lastRead = _LibraryCache(version, cache?.lastIndex);
  }

  /// 分块控制 SQLite 绑定参数数量，所有分块在同一事务中提交或回滚。
  Future<void> _writeSelection(Iterable<int> ids, String sql,
      [List<Object?> args = const []]) async {
    final keys = ids.toSet().toList();
    if (keys.isEmpty) return;
    await db.transaction((tx) async {
      for (var start = 0; start < keys.length; start += 500) {
        final part = keys.sublist(start, (start + 500).clamp(0, keys.length));
        final placeholders = List.filled(part.length, '?').join(',');
        await tx.execute('$sql id IN ($placeholders)', [...args, ...part]);
      }
    });
  }

  Future<void> setFavorites(Iterable<int> ids, bool value) {
    final flag = value ? 1 : 0;
    return _writeSelection(
        ids,
        'UPDATE games SET is_favorite = ?, updated_at = ? WHERE is_favorite != ? AND',
        [flag, DateTime.now().toIso8601String(), flag]);
  }

  Future<void> setPlayStatus(Iterable<int> ids, PlayStatus status) =>
      _writeSelection(
          ids,
          'UPDATE games SET play_status = ?, updated_at = ? WHERE',
          [status.value, DateTime.now().toIso8601String()]);

  Future<void> deleteGames(Iterable<int> ids) =>
      _writeSelection(ids, 'DELETE FROM games WHERE');

  // ---------- games ----------

  Future<int> insertGame(Game g) async {
    final id = await db.insert('games', g.toRow());
    g.id = id;
    return id;
  }

  @override
  Future<void> updateGame(Game g) async {
    g.updatedAt = DateTime.now();
    await db.update('games', g.toRow(), where: 'id = ?', whereArgs: [g.id]);
  }

  Future<void> deleteGame(int id) async {
    await db.delete('games', where: 'id = ?', whereArgs: [id]);
  }

  /// 全部游戏（重定位/统计等内部用途，不带筛选）
  @override
  Future<List<Game>> allGames() async {
    final rows = await db.query('games', orderBy: 'id');
    return rows.map(Game.fromRow).toList();
  }

  @override
  Future<List<Game>> gamesForRelocation() async {
    final rows = await db.query('games',
        columns: [
          'id',
          'name',
          'name_cn',
          'directory',
          'exe_path',
          'dir_name',
          'rel_path'
        ],
        where: "exe_path != ''",
        orderBy: 'id');
    return rows.map(Game.fromRow).toList();
  }

  @override
  Future<bool> updateLocation(Game game, String previousExe) async {
    final count = await db.update(
        'games',
        {
          'directory': game.directory,
          'exe_path': game.exePath,
          'device_id': game.deviceId,
          'dir_name': game.dirName,
          'rel_path': game.relPath,
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ? AND exe_path = ?',
        whereArgs: [game.id, previousExe]);
    return count > 0;
  }

  Future<Game?> getGame(int id) async {
    final rows =
        await db.query('games', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : Game.fromRow(rows.first);
  }

  /// 最近游玩的 N 部游戏（定制化托盘右键菜单快捷启动用）。
  /// 优先按 `last_played_at DESC` 取有过游玩记录的作品；不足时按可执行文件与最近更新补齐。
  Future<List<Game>> recentPlayedGames({int limit = 2}) async {
    final rows = await db.rawQuery('''
      SELECT * FROM games
      ORDER BY
        CASE WHEN last_played_at != '' THEN 0 ELSE 1 END ASC,
        last_played_at DESC,
        CASE WHEN exe_path != '' THEN 0 ELSE 1 END ASC,
        updated_at DESC,
        id DESC
      LIMIT ?
    ''', [limit]);
    return rows.map(Game.fromRow).toList();
  }

  /// 组合筛选 + 搜索 + 排序。
  ///
  /// 关键词搜索支持符号穿透与繁简归一（例如搜「千恋万花」可命中库内「千恋＊万花」、
  /// 搜「pure connect」可命中「PURE×CONNECT」），同时兼容原有的原串子串与标签匹配。
  Future<List<Game>> listGames({
    String? query,
    PlayStatus? status,
    String? tag,
    String? developer,
    String? source,
    bool? favorite,
    GameSort sort = GameSort.addedDesc,
  }) async {
    final cache = await _cache();
    return cache.listGames(db,
        query: query,
        status: status,
        tag: tag,
        developer: developer,
        source: source,
        favorite: favorite,
        sort: sort);
  }

  /// 平台评分最高值（排序/展示用）。
  Future<Map<int, double>> bestPlatformRatings() async {
    final rows = await db.rawQuery(
        'SELECT game_id, MAX(rating) AS r FROM game_sources GROUP BY game_id');
    return {
      for (final r in rows)
        r['game_id'] as int: ((r['r'] ?? 0) as num).toDouble()
    };
  }

  // ---------- tags / sources ----------

  Future<void> setTags(int gameId, List<TagItem> tags) async {
    await db.transaction((tx) async {
      final batch = tx.batch();
      batch.delete('game_tags', where: 'game_id = ?', whereArgs: [gameId]);
      for (final t in tags) {
        batch.insert('game_tags', t.toRow(gameId));
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<TagItem>> tagsOf(int gameId) async {
    final rows = await db.query('game_tags',
        where: 'game_id = ?', whereArgs: [gameId], orderBy: 'weight DESC');
    return rows
        .map((r) => TagItem(
              name: (r['tag'] ?? '') as String,
              weight: ((r['weight'] ?? 1) as num).toDouble(),
              source: (r['source'] ?? '') as String,
            ))
        .toList();
  }

  /// 库内全部标签（按累计权重排序），筛选栏用。
  Future<List<TagItem>> allTags({int limit = 200}) async {
    final rows = await db.rawQuery(
        'SELECT tag, SUM(weight) AS w FROM game_tags GROUP BY tag ORDER BY w DESC LIMIT ?',
        [limit]);
    return rows
        .map((r) => TagItem(
            name: r['tag'] as String,
            weight: ((r['w'] ?? 0) as num).toDouble()))
        .toList();
  }

  Future<void> upsertSource(int gameId, SourceRecord rec) async {
    rec.gameId = gameId;
    final row = rec.toRow();
    await db.rawInsert('''
      INSERT INTO game_sources (game_id, source, source_id, rating, vote_count, raw)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(game_id, source) DO UPDATE SET
        source_id=excluded.source_id, rating=excluded.rating,
        vote_count=excluded.vote_count, raw=excluded.raw
    ''', [
      gameId,
      rec.source,
      rec.sourceId,
      rec.rating,
      rec.voteCount,
      row['raw']
    ]);
  }

  Future<List<SourceRecord>> sourcesOf(int gameId) async {
    final rows = await db
        .query('game_sources', where: 'game_id = ?', whereArgs: [gameId]);
    return rows.map(SourceRecord.fromRow).toList();
  }

  /// 只投影可补抓作品的路径，缺失时才分批取来源 JSON。
  Stream<({int id, String path, List<SourceRecord> sources})>
      missingCoverSources() async* {
    final rows = await db.rawQuery('SELECT id, cover_path FROM games '
        'WHERE EXISTS (SELECT 1 FROM game_sources WHERE game_id = games.id) ORDER BY id');
    final paths = {
      for (final row in rows) row['id'] as int: row['cover_path'] as String
    };
    final missing = await MediaPaths.instance.missingCovers(paths);
    for (var i = 0; i < missing.length; i += 64) {
      final ids = missing.sublist(i, (i + 64).clamp(0, missing.length));
      final params = List.filled(ids.length, '?').join(',');
      final records = await db.query('game_sources',
          where: 'game_id IN ($params)',
          whereArgs: ids,
          orderBy: 'game_id, id');
      final grouped = <int, List<_Row>>{};
      for (final row in records) {
        (grouped[row['game_id'] as int] ??= []).add(row);
      }
      for (final entry in grouped.entries) {
        yield (
          id: entry.key,
          path: paths[entry.key]!,
          sources: entry.value.map(SourceRecord.fromRow).toList()
        );
      }
    }
  }

  Future<bool> replaceMissingCover(
      int id, String oldPath, String newPath) async {
    final changed = await db.update(
        'games',
        {
          'cover_path': MediaPaths.instance.toStored(newPath),
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ? AND cover_path = ?',
        whereArgs: [id, oldPath]);
    return changed > 0;
  }

  /// 删除某平台数据记录。
  Future<void> deleteSource(int gameId, String source) async {
    await db.delete('game_sources',
        where: 'game_id = ? AND source = ?', whereArgs: [gameId, source]);
  }

  /// 按归一化名称/别名查重（AI 推荐入库前判断是否已在库）。
  Future<Game?> findGameByTitle(String title) async {
    final key = normalizeForMatch(title).replaceAll(' ', '');
    if (key.isEmpty) return null;
    final cache = await _cache();
    final games = await cache.rows(db);
    final index = await cache.search(games);
    final row = games[index.titles[key]];
    return row == null ? null : Game.fromStored(row);
  }

  /// 平台 ID → 本地游戏。VNDB 的数字 ID 不包含 v 前缀。
  Future<Map<String, Game>> sourceIndex() async =>
      (await _cache()).sourceIndex(db);

  /// 库内开发商列表（筛选栏用）。
  Future<List<String>> developers() async {
    final rows = await db.query('games',
        columns: ['developer'],
        where: "developer != ''",
        groupBy: 'developer',
        orderBy: 'developer');
    return rows.map((r) => r['developer'] as String).toList();
  }

  Future<List<String>> usedSources() async {
    final rows = await db
        .rawQuery('SELECT DISTINCT source FROM game_sources ORDER BY source');
    return rows.map((r) => r['source'] as String).toList();
  }

  // ---------- sessions ----------

  /// 记录会话并同步聚合（games.total_seconds / last_played / first_played + daily_stats）。
  Future<void> addSession(GameSession s) async {
    await db.transaction((tx) async {
      await tx.insert('game_sessions', s.toRow());
      await tx.rawUpdate(
          'INSERT INTO daily_stats(game_id, date, seconds) VALUES(?, ?, ?) '
          'ON CONFLICT(game_id, date) DO UPDATE SET seconds = seconds + ?',
          [s.gameId, s.date, s.seconds, s.seconds]);
      await tx.rawUpdate(
          'UPDATE games SET total_seconds = total_seconds + ?, '
          'last_played_at = ?, '
          "first_played_at = CASE WHEN first_played_at = '' THEN ? ELSE first_played_at END "
          'WHERE id = ?',
          [
            s.seconds,
            s.end.toIso8601String(),
            s.start.toIso8601String(),
            s.gameId
          ]);
    });
  }

  /// 崩溃恢复：把未闭合会话按其实际时长结转。
  Future<void> recoverUnclosedSession(GameSession s) async {
    final rows = await db.query('game_sessions',
        where: 'game_id = ? AND closed = 0', whereArgs: [s.gameId]);
    for (final r in rows) {
      final session = GameSession.fromRow(r);
      await db.update('game_sessions', {'closed': 1},
          where: 'id = ?', whereArgs: [session.id]);
      await addSession(session);
    }
  }

  // ---------- 聚合统计 ----------

  /// 首页仅展示三个时间段的总览，无需构造三套图表。
  Future<({AggStats week, AggStats month, AggStats all})> homeTotals() async {
    final now = DateTime.now();
    final week = _fromDate(StatsPeriod.week, now);
    final month = _fromDate(StatsPeriod.month, now);
    final days = await _sessionDays(_fromDate(StatsPeriod.all, now));
    final result = (week: AggStats(), month: AggStats(), all: AggStats());
    for (final row in days) {
      final date = row['date'] as String;
      _addDay(result.all, row);
      if (date.compareTo(week) >= 0) _addDay(result.week, row);
      if (date.compareTo(month) >= 0) _addDay(result.month, row);
    }
    return result;
  }

  /// 使用最近游玩索引，只读首页需要的条目。跳过旧库无法解析的时间。
  Future<List<Game>> recentForHome({int limit = 10}) async {
    final result = <Game>[];
    var offset = 0;
    while (result.length < limit) {
      final count = limit - result.length;
      final rows = await db.query('games',
          where: "last_played_at != ''",
          orderBy: 'last_played_at DESC',
          limit: count,
          offset: offset);
      for (final row in rows) {
        final game = Game.fromRow(row);
        if (game.lastPlayedAt != null) result.add(game);
      }
      if (rows.length < count) break;
      offset += rows.length;
    }
    return result;
  }

  String _fromDate(StatsPeriod period, DateTime now) =>
      fmtDate(switch (period) {
        StatsPeriod.week =>
          DateTime(now.year, now.month, now.day - now.weekday + 1),
        StatsPeriod.month => DateTime(now.year, now.month),
        StatsPeriod.year => DateTime(now.year),
        StatsPeriod.all => DateTime(2000),
      });

  Future<List<_Row>> _sessionDays(String fromDate) => db.rawQuery(
      "SELECT date, CAST(strftime('%w', date) AS INTEGER) AS w, "
      'SUM(seconds) AS s, COUNT(*) AS c FROM game_sessions '
      'WHERE date >= ? GROUP BY date',
      [fromDate]);

  void _addDay(AggStats stats, _Row day) {
    final seconds = (day['s'] as num).toInt();
    stats.totalSeconds += seconds;
    stats.sessionCount += day['c'] as int;
    stats.activeDays++;
    stats.byWeekday[(((day['w'] as int?) ?? 0) + 6) % 7] += seconds;
  }

  Future<AggStats> stats({required StatsPeriod period}) async {
    final cache = await _cache();
    final now = DateTime.now();
    final today = fmtDate(now);
    if (cache.statsDate != today) {
      cache.stats.clear();
      cache.statsDate = today;
    }
    final entry = cache.stats.putIfAbsent(period, _ReadOnce<AggStats>.new);
    final value = await entry.read(() => _stats(_fromDate(period, now), today));
    return AggStats(
      totalSeconds: value.totalSeconds,
      sessionCount: value.sessionCount,
      activeDays: value.activeDays,
      byHour: [...value.byHour],
      byWeekday: [...value.byWeekday],
      daily: [...value.daily],
      topGames: [...value.topGames],
    );
  }

  Future<AggStats> _stats(String fromDate, String today) async {
    final agg = AggStats();
    for (final day in await _sessionDays(fromDate)) {
      _addDay(agg, day);
    }

    final hours = await db.rawQuery(
        'SELECT hour, SUM(seconds) AS s FROM game_sessions WHERE date >= ? GROUP BY hour',
        [fromDate]);
    for (final r in hours) {
      final h = (r['hour'] as num?)?.toInt() ?? 0;
      if (h >= 0 && h < 24) agg.byHour[h] = (r['s'] as num?)?.toInt() ?? 0;
    }

    final dailyRows = await db.rawQuery(
        'SELECT date, SUM(seconds) AS s FROM daily_stats WHERE date >= ? AND date <= ? '
        'GROUP BY date ORDER BY date',
        [fromDate, today]);
    agg.daily = dailyRows
        .map((r) => DailyPoint(
              (r['date'] ?? '').toString(),
              (r['s'] as num?)?.toInt() ?? 0,
            ))
        .toList();

    final top = await db.rawQuery(
        // 字符串字面量必须用单引号：部分 SQLite 构建关闭了双引号字符串
        // （SQLITE_DQS=0），写 "" 会直接报「no such column」（打包版实测踩到）
        "SELECT ds.game_id, COALESCE(NULLIF(g.name_cn, ''), g.name) AS name, ds.s "
        'FROM (SELECT game_id, SUM(seconds) AS s FROM daily_stats '
        'WHERE date >= ? GROUP BY game_id ORDER BY s DESC LIMIT 10) ds '
        'LEFT JOIN games g ON g.id = ds.game_id ORDER BY ds.s DESC',
        [fromDate]);
    agg.topGames = top
        .map((r) => TopGame((r['game_id'] as num?)?.toInt() ?? 0,
            (r['name'] ?? '未知').toString(), (r['s'] as num?)?.toInt() ?? 0))
        .toList();

    return agg;
  }

  /// 词云数据：库内标签累计权重，可按时段过滤。
  Future<List<TagItem>> tagCloud({required StatsPeriod period}) async {
    final now = DateTime.now();
    DateTime from;
    switch (period) {
      case StatsPeriod.week:
        from = now.subtract(const Duration(days: 7));
      case StatsPeriod.month:
        from = DateTime(now.year, now.month, 1);
      case StatsPeriod.year:
        from = DateTime(now.year, 1, 1);
      case StatsPeriod.all:
        from = DateTime(2000);
    }
    final rows = await db.rawQuery(
        'SELECT gt.tag AS tag, SUM(gt.weight) AS w FROM game_tags gt '
        'WHERE gt.game_id IN (SELECT DISTINCT game_id FROM game_sessions WHERE date >= ?) '
        'GROUP BY gt.tag ORDER BY w DESC LIMIT 60',
        [fmtDate(from)]);
    if (rows.isEmpty && period != StatsPeriod.all) {
      return tagCloud(period: StatsPeriod.all);
    }
    return rows
        .map((r) => TagItem(
            name: r['tag'] as String,
            weight: ((r['w'] ?? 0) as num).toDouble()))
        .toList();
  }

  /// 主页动态：添加 + 游玩 + 评分记录合并（单条 JOIN 查询，避免 N+1）。
  Future<List<ActivityItem>> recentActivity({int limit = 30}) async {
    // 各分支先按索引截取前 N 条，再合并和关联作品，避免全量会话联表。
    final rows = await db.rawQuery('''
      SELECT act.type, act.game_id, act.at, act.detail,
             g.name, g.name_cn, g.cover_path, g.nsfw
      FROM (
        SELECT * FROM (
          SELECT 'played' AS type, game_id, start_ts AS at, '' AS detail
          FROM game_sessions ORDER BY start_ts DESC LIMIT ?
        )
        UNION ALL
        SELECT * FROM (
          SELECT 'added' AS type, id AS game_id, created_at AS at, '' AS detail
          FROM games ORDER BY created_at DESC LIMIT ?
        )
        UNION ALL
        SELECT * FROM (
          SELECT 'rated' AS type, id AS game_id, updated_at AS at, user_review AS detail
          FROM games WHERE user_rating > 0 ORDER BY updated_at DESC LIMIT ?
        )
      ) act
      INNER JOIN games g ON g.id = act.game_id
      ORDER BY act.at DESC LIMIT ?
    ''', [limit, limit, limit, limit]);
    final result = <ActivityItem>[];
    for (final r in rows) {
      final gid = (r['game_id'] as num?)?.toInt() ?? 0;
      final nameCn = (r['name_cn'] ?? '').toString();
      final name = (r['name'] ?? '').toString();
      result.add(ActivityItem(
        type: (r['type'] ?? 'played').toString(),
        gameId: gid,
        gameName: nameCn.isNotEmpty ? nameCn : name,
        coverPath: (r['cover_path'] ?? '').toString(),
        at: DateTime.tryParse((r['at'] ?? '').toString()) ?? DateTime.now(),
        detail: (r['detail'] ?? '').toString(),
        nsfw: ((r['nsfw'] as num?)?.toInt() ?? 0) != 0,
      ));
    }
    return result;
  }

  /// 未开始游玩的游戏数量等总览。
  Future<int> gameCount() async {
    final r = await db.rawQuery('SELECT COUNT(*) AS c FROM games');
    return (r.first['c'] as num?)?.toInt() ?? 0;
  }

  // ---------- 游玩路径 (Play Path) ----------

  /// 查询某部游戏的游玩路径节点（按创建时间倒序，最新时刻在最前）。
  Future<List<PlayPathNode>> playPathOf(int gameId) async {
    final rows = await db.query(
      'play_path_nodes',
      where: 'game_id = ?',
      whereArgs: [gameId],
      orderBy: 'created_at DESC, id DESC',
    );
    return rows.map(PlayPathNode.fromRow).toList();
  }

  /// 插入一条游玩路径节点（截图/文字笔记）。
  Future<PlayPathNode> addPlayPathNode({
    required int gameId,
    String imagePath = '',
    String note = '',
    DateTime? createdAt,
  }) async {
    final now = createdAt ?? DateTime.now();
    final node = PlayPathNode(
      gameId: gameId,
      imagePath: MediaPaths.instance.toStored(imagePath),
      note: note,
      createdAt: now,
      updatedAt: now,
    );
    final id = await db.insert('play_path_nodes', node.toRow());
    node.id = id;
    return node;
  }

  /// 更新节点笔记或关联图片。
  Future<void> updatePlayPathNode(PlayPathNode node) async {
    node.updatedAt = DateTime.now();
    await db.update(
      'play_path_nodes',
      node.toRow(),
      where: 'id = ?',
      whereArgs: [node.id],
    );
  }

  /// 删除节点，并按需清理本地保存的截图文件。
  Future<void> deletePlayPathNode(int id, {bool deleteFile = true}) async {
    String? storedPath;
    if (deleteFile) {
      final rows = await db.query(
        'play_path_nodes',
        columns: ['image_path'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        storedPath = rows.first['image_path'] as String?;
      }
    }
    await db.delete('play_path_nodes', where: 'id = ?', whereArgs: [id]);
    if (deleteFile && storedPath != null && storedPath.isNotEmpty) {
      try {
        final resolved = MediaPaths.instance.resolveStored(storedPath);
        if (resolved.isNotEmpty) {
          final f = File(resolved);
          if (f.existsSync()) f.deleteSync();
        }
      } catch (_) {}
    }
  }
}
