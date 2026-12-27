/// 游戏仓储：games/game_sources/game_tags/game_sessions/daily_stats 的访问与聚合。
library;

import 'dart:io';
import 'dart:isolate';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/constants.dart';
import '../core/media_paths.dart';
import '../core/utils.dart';
import '../services/device.dart';
import '../services/vocabulary_service.dart';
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

  /// 批量追加标签（按游戏内去重，不覆盖既有标签，默认标记为 manual）。
  Future<void> batchAddTags(
    Iterable<int> ids,
    List<String> tags, {
    String source = 'manual',
  }) async {
    final gameIds = ids.toSet().toList();
    final cleanTags = tags
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toSet()
        .toList();
    if (gameIds.isEmpty || cleanTags.isEmpty) return;
    await db.transaction((tx) async {
      for (final gid in gameIds) {
        final existing = await tx.query(
          'game_tags',
          columns: ['tag'],
          where: 'game_id = ?',
          whereArgs: [gid],
        );
        final existingKeys = {
          for (final r in existing)
            normalizeForMatch((r['tag'] ?? '').toString())
        };
        for (final tag in cleanTags) {
          final k = normalizeForMatch(tag);
          if (existingKeys.contains(k)) continue;
          await tx.insert('game_tags', {
            'game_id': gid,
            'tag': tag,
            'weight': 1.0,
            'source': source,
          });
          existingKeys.add(k);
        }
      }
    });
  }

  /// 批量移除标签。
  Future<void> batchRemoveTags(Iterable<int> ids, List<String> tags) async {
    final gameIds = ids.toSet().toList();
    final cleanTags = tags.map((t) => t.trim()).where((t) => t.isNotEmpty).toList();
    if (gameIds.isEmpty || cleanTags.isEmpty) return;
    await db.transaction((tx) async {
      final tagPlaceholders = List.filled(cleanTags.length, '?').join(',');
      for (var start = 0; start < gameIds.length; start += 400) {
        final part = gameIds.sublist(start, (start + 400).clamp(0, gameIds.length));
        final idPlaceholders = List.filled(part.length, '?').join(',');
        await tx.execute(
          'DELETE FROM game_tags WHERE game_id IN ($idPlaceholders) AND tag IN ($tagPlaceholders)',
          [...part, ...cleanTags],
        );
      }
    });
  }

  // ---------- 自定义合集、系列与筛选预设（KG-04） ----------

  Future<List<GameCollection>> listCollections() async {
    final rows = await db.rawQuery('''
      SELECT c.*, COUNT(gc.game_id) AS game_count
      FROM collections c
      LEFT JOIN game_collections gc ON gc.collection_id = c.id
      GROUP BY c.id
      ORDER BY c.sort_order ASC, c.id ASC
    ''');
    return rows.map(GameCollection.fromRow).toList();
  }

  Future<GameCollection> createCollection(
    String name, {
    String description = '',
  }) async {
    final clean = name.trim();
    if (clean.isEmpty) throw ArgumentError('合集名称不能为空');
    final now = DateTime.now();
    final iso = now.toIso8601String();
    final id = await db.insert('collections', {
      'name': clean,
      'description': description.trim(),
      'sort_order': 0,
      'created_at': iso,
      'updated_at': iso,
    });
    return GameCollection(
      id: id,
      name: clean,
      description: description.trim(),
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<void> renameCollection(
    int id,
    String name, {
    String? description,
  }) async {
    final clean = name.trim();
    if (clean.isEmpty) throw ArgumentError('合集名称不能为空');
    await db.update(
      'collections',
      {
        'name': clean,
        if (description != null) 'description': description.trim(),
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> deleteCollection(int id) async {
    await db.delete('collections', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> addGamesToCollection(
      int collectionId, Iterable<int> gameIds) async {
    final ids = gameIds.toSet().toList();
    if (ids.isEmpty) return;
    final now = DateTime.now().toIso8601String();
    await db.transaction((tx) async {
      final batch = tx.batch();
      for (final gid in ids) {
        batch.insert(
          'game_collections',
          {
            'collection_id': collectionId,
            'game_id': gid,
            'added_at': now,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> removeGamesFromCollection(
      int collectionId, Iterable<int> gameIds) async {
    final ids = gameIds.toSet().toList();
    if (ids.isEmpty) return;
    await db.transaction((tx) async {
      for (var start = 0; start < ids.length; start += 400) {
        final part = ids.sublist(start, (start + 400).clamp(0, ids.length));
        final placeholders = List.filled(part.length, '?').join(',');
        await tx.execute(
          'DELETE FROM game_collections WHERE collection_id = ? AND game_id IN ($placeholders)',
          [collectionId, ...part],
        );
      }
    });
  }

  Future<Set<int>> gameIdsInCollection(int collectionId) async {
    final rows = await db.query(
      'game_collections',
      columns: ['game_id'],
      where: 'collection_id = ?',
      whereArgs: [collectionId],
    );
    return {for (final r in rows) r['game_id'] as int};
  }

  Future<List<GameCollection>> collectionsOfGame(int gameId) async {
    final rows = await db.rawQuery('''
      SELECT c.*, (SELECT COUNT(*) FROM game_collections WHERE collection_id = c.id) AS game_count
      FROM collections c
      INNER JOIN game_collections gc ON gc.collection_id = c.id
      WHERE gc.game_id = ?
      ORDER BY c.sort_order ASC, c.id ASC
    ''', [gameId]);
    return rows.map(GameCollection.fromRow).toList();
  }

  Future<List<({String name, int count})>> listSeries() async {
    final rows = await db.rawQuery(
      "SELECT series, COUNT(*) AS c FROM games WHERE series != '' "
      'GROUP BY series ORDER BY series ASC',
    );
    return [
      for (final r in rows)
        (
          name: (r['series'] ?? '').toString(),
          count: (r['c'] as num?)?.toInt() ?? 0,
        ),
    ];
  }

  Future<void> setGameSeries(
    int gameId,
    String series, {
    double order = 0,
  }) async {
    await db.update(
      'games',
      {
        'series': series.trim(),
        'series_order': order,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [gameId],
    );
  }

  Future<List<FilterPreset>> listFilterPresets() async {
    final rows = await db.query('filter_presets', orderBy: 'updated_at DESC, id DESC');
    return rows.map(FilterPreset.fromRow).toList();
  }

  Future<FilterPreset> saveFilterPreset(
    String name,
    Map<String, dynamic> filterJson,
  ) async {
    final clean = name.trim();
    if (clean.isEmpty) throw ArgumentError('预设名称不能为空');
    final now = DateTime.now();
    final iso = now.toIso8601String();
    final encoded = jsonEncodeMap(filterJson);
    await db.rawInsert('''
      INSERT INTO filter_presets (name, filter_json, created_at, updated_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(name) DO UPDATE SET
        filter_json = excluded.filter_json,
        updated_at = excluded.updated_at
    ''', [clean, encoded, iso, iso]);
    final rows = await db.query(
      'filter_presets',
      where: 'name = ?',
      whereArgs: [clean],
      limit: 1,
    );
    return FilterPreset.fromRow(rows.first);
  }

  Future<void> deleteFilterPreset(int id) async {
    await db.delete('filter_presets', where: 'id = ?', whereArgs: [id]);
  }

  /// 查询尚未匹配任何外部数据源的作品（供 KG-06 集中校对）。
  Future<List<Game>> unmatchedGames() async {
    final rows = await db.rawQuery(
      'SELECT * FROM games WHERE NOT EXISTS '
      '(SELECT 1 FROM game_sources WHERE game_id = games.id) '
      'ORDER BY created_at DESC',
    );
    return rows.map(Game.fromRow).toList();
  }

  /// 全库标签原始行（供 KG-13 词表归并去重计数）。
  Future<List<({int gameId, String tag, double weight})>> allTagGameRows() async {
    final rows = await db.query('game_tags', columns: ['game_id', 'tag', 'weight']);
    return [
      for (final r in rows)
        (
          gameId: r['game_id'] as int,
          tag: (r['tag'] ?? '').toString(),
          weight: ((r['weight'] ?? 1) as num).toDouble(),
        ),
    ];
  }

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
    if (rows.isEmpty) return null;
    final game = Game.fromRow(rows.first);
    game.sessionCount = await sessionCountOf(id);
    return game;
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
    Set<PlayStatus>? excludeStatuses,
    Set<String>? includeTags,
    Set<String>? excludeTags,
    bool matchAllTags = true,
    int? collectionId,
    String? series,
    int? releaseYearMin,
    int? releaseYearMax,
    double? ratingMin,
    double? ratingMax,
    bool hasReviewOnly = false,
    bool? hasExePath,
    GameSort? secondarySort,
    VocabularyService? vocabulary,
  }) async {
    final cache = await _cache();
    return cache.listGames(
      db,
      query: query,
      status: status,
      tag: tag,
      developer: developer,
      source: source,
      favorite: favorite,
      sort: sort,
      excludeStatuses: excludeStatuses,
      includeTags: includeTags,
      excludeTags: excludeTags,
      matchAllTags: matchAllTags,
      collectionId: collectionId,
      series: series,
      releaseYearMin: releaseYearMin,
      releaseYearMax: releaseYearMax,
      ratingMin: ratingMin,
      ratingMax: ratingMax,
      hasReviewOnly: hasReviewOnly,
      hasExePath: hasExePath,
      secondarySort: secondarySort,
      vocabulary: vocabulary,
    );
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

  Future<int> _closedSessionsTotal(DatabaseExecutor tx, int gameId) async {
    final rows = await tx.rawQuery(
      'SELECT COALESCE(SUM(seconds), 0) AS s FROM game_sessions '
      'WHERE game_id = ? AND closed = 1',
      [gameId],
    );
    return (rows.first['s'] as num?)?.toInt() ?? 0;
  }

  /// 按当前全部已闭合会话重算单作的 `daily_stats`、`total_seconds`、首末游玩时间，
  /// 并完整保留非会话来源的历史额外时长（legacy extra）。
  Future<void> _reconcileGamePlaytime(
    DatabaseExecutor tx,
    int gameId, {
    required int previousClosedSum,
  }) async {
    final gameRows = await tx.query(
      'games',
      columns: ['total_seconds'],
      where: 'id = ?',
      whereArgs: [gameId],
      limit: 1,
    );
    if (gameRows.isEmpty) return;
    final currentTotal = (gameRows.first['total_seconds'] as num?)?.toInt() ?? 0;
    final legacyExtra =
        currentTotal > previousClosedSum ? currentTotal - previousClosedSum : 0;

    final rows = await tx.query(
      'game_sessions',
      where: 'game_id = ? AND closed = 1',
      whereArgs: [gameId],
      orderBy: 'start_ts ASC, id ASC',
    );
    var newClosedSum = 0;
    String firstPlayed = '';
    String lastPlayed = '';
    final dailyTotals = <String, int>{};

    for (final r in rows) {
      final startTs = (r['start_ts'] ?? '') as String;
      final endTs = (r['end_ts'] ?? '') as String;
      final sec = (r['seconds'] as num?)?.toInt() ?? 0;
      if (sec < 0) continue;
      newClosedSum += sec;
      if (startTs.isNotEmpty &&
          (firstPlayed.isEmpty || startTs.compareTo(firstPlayed) < 0)) {
        firstPlayed = startTs;
      }
      if (endTs.isNotEmpty &&
          (lastPlayed.isEmpty || endTs.compareTo(lastPlayed) > 0)) {
        lastPlayed = endTs;
      }
      final start = DateTime.tryParse(startTs);
      final end = DateTime.tryParse(endTs) ?? start;
      if (start != null && end != null && sec > 0) {
        final split = GameSession.splitSecondsByDate(start, end, sec);
        for (final entry in split.entries) {
          dailyTotals[entry.key] = (dailyTotals[entry.key] ?? 0) + entry.value;
        }
      }
    }

    await tx.delete('daily_stats', where: 'game_id = ?', whereArgs: [gameId]);
    for (final entry in dailyTotals.entries) {
      if (entry.value <= 0) continue;
      await tx.insert('daily_stats', {
        'game_id': gameId,
        'date': entry.key,
        'seconds': entry.value,
      });
    }

    await tx.update(
      'games',
      {
        'total_seconds': legacyExtra + newClosedSum,
        'first_played_at': firstPlayed,
        'last_played_at': lastPlayed,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [gameId],
    );
  }

  /// 分页查询作品的全部已闭合游玩会话（按开始时间倒序）。
  Future<List<GameSession>> listSessions(
    int gameId, {
    int limit = 20,
    int offset = 0,
  }) async {
    final rows = await db.query(
      'game_sessions',
      where: 'game_id = ? AND closed = 1',
      whereArgs: [gameId],
      orderBy: 'start_ts DESC, id DESC',
      limit: limit,
      offset: offset,
    );
    return rows.map(GameSession.fromRow).toList();
  }

  /// 查询作品的已闭合游玩次数。
  Future<int> sessionCountOf(int gameId) async {
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM game_sessions WHERE game_id = ? AND closed = 1',
      [gameId],
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  /// 定时持久化进行中的未闭合会话（closed = 0），崩溃后可幂等结算。
  Future<void> upsertActiveSessionCheckpoint(GameSession s) async {
    if (s.seconds <= 0) return;
    final uid = s.effectiveUid;
    s.sessionUid = uid;
    s.closed = false;
    final nowIso = DateTime.now().toIso8601String();
    await db.transaction((tx) async {
      final existing = await tx.query(
        'game_sessions',
        columns: ['id', 'closed'],
        where: 'game_id = ? AND session_uid = ?',
        whereArgs: [s.gameId, uid],
        limit: 1,
      );
      if (existing.isEmpty) {
        final row = s.toRow()
          ..['closed'] = 0
          ..['updated_at'] = nowIso;
        s.id = await tx.insert('game_sessions', row);
      } else if (((existing.first['closed'] as num?)?.toInt() ?? 1) == 0) {
        await tx.update(
          'game_sessions',
          {
            'start_ts': s.start.toIso8601String(),
            'end_ts': s.end.toIso8601String(),
            'seconds': s.seconds,
            'date': fmtDate(s.start),
            'hour': s.start.hour,
            'note': s.note,
            'updated_at': nowIso,
          },
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
      }
    });
  }

  /// 清理已取消/零时长的未闭合检查点行。
  Future<void> deleteUnclosedSessionByUid(String sessionUid) async {
    if (sessionUid.isEmpty) return;
    await db.delete(
      'game_sessions',
      where: 'session_uid = ? AND closed = 0',
      whereArgs: [sessionUid],
    );
  }

  /// 记录会话并同步聚合（幂等支持按显式 session_uid 提升未闭合检查点，处理跨天拆分）。
  Future<void> addSession(GameSession s) async {
    final explicitUid = s.sessionUid.trim();
    s.closed = true;
    final nowIso = DateTime.now().toIso8601String();
    await db.transaction((tx) async {
      final prevClosedSum = await _closedSessionsTotal(tx, s.gameId);
      String uid = explicitUid.isNotEmpty ? explicitUid : s.effectiveUid;
      final existing = await tx.query(
        'game_sessions',
        columns: ['id', 'closed'],
        where: 'game_id = ? AND session_uid = ?',
        whereArgs: [s.gameId, uid],
        limit: 1,
      );
      if (existing.isNotEmpty && explicitUid.isNotEmpty) {
        final wasClosed =
            ((existing.first['closed'] as num?)?.toInt() ?? 1) == 1;
        if (wasClosed) {
          // 同一显式 session_uid 已结算过，幂等返回防止重复计入
          s.sessionUid = uid;
          s.id = existing.first['id'] as int?;
          return;
        }
        final rowId = existing.first['id'] as int;
        await tx.update(
          'game_sessions',
          {
            'start_ts': s.start.toIso8601String(),
            'end_ts': s.end.toIso8601String(),
            'seconds': s.seconds,
            'date': fmtDate(s.start),
            'hour': s.start.hour,
            'closed': 1,
            'note': s.note,
            'manual': s.manual ? 1 : 0,
            'updated_at': nowIso,
          },
          where: 'id = ?',
          whereArgs: [rowId],
        );
        s.sessionUid = uid;
        s.id = rowId;
      } else {
        // 未提供显式 session_uid 但碰撞同时间戳同秒数记录时，分配唯一后缀保留两次游玩
        if (existing.isNotEmpty) {
          var suffix = 2;
          while (true) {
            final candidate = '${uid}_$suffix';
            final dup = await tx.query(
              'game_sessions',
              columns: ['id'],
              where: 'game_id = ? AND session_uid = ?',
              whereArgs: [s.gameId, candidate],
              limit: 1,
            );
            if (dup.isEmpty) {
              uid = candidate;
              break;
            }
            suffix++;
          }
        }
        s.sessionUid = uid;
        final row = s.toRow()
          ..['closed'] = 1
          ..['session_uid'] = uid
          ..['updated_at'] = nowIso;
        s.id = await tx.insert('game_sessions', row);
      }
      await tx.delete(
        'game_session_tombstones',
        where: 'game_id = ? AND session_uid = ?',
        whereArgs: [s.gameId, uid],
      );
      await _reconcileGamePlaytime(
        tx,
        s.gameId,
        previousClosedSum: prevClosedSum,
      );
    });
  }

  /// 编辑已有会话（保持稳定 session_uid，同步刷新总时长、首末游玩时间与日报统计）。
  Future<void> updateSession(GameSession s) async {
    if (s.id == null) throw ArgumentError('会话缺少 ID');
    if (s.seconds < 0) throw ArgumentError('游玩时长不能为负数');
    final nowIso = DateTime.now().toIso8601String();
    await db.transaction((tx) async {
      final rows = await tx.query(
        'game_sessions',
        where: 'id = ?',
        whereArgs: [s.id],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('游玩记录不存在');
      final old = GameSession.fromRow(rows.first);
      final stableUid = old.effectiveUid;
      final prevClosedSum = await _closedSessionsTotal(tx, old.gameId);
      s.sessionUid = stableUid;
      s.manual = true;
      s.updatedAt = DateTime.parse(nowIso);
      await tx.update(
        'game_sessions',
        {
          'start_ts': s.start.toIso8601String(),
          'end_ts': s.end.toIso8601String(),
          'seconds': s.seconds,
          'date': fmtDate(s.start),
          'hour': s.start.hour,
          'closed': 1,
          'session_uid': stableUid,
          'note': s.note,
          'manual': 1,
          'updated_at': nowIso,
        },
        where: 'id = ?',
        whereArgs: [s.id],
      );
      await _reconcileGamePlaytime(
        tx,
        old.gameId,
        previousClosedSum: prevClosedSum,
      );
    });
  }

  /// 删除单条游玩会话，记录跨设备墓碑并重算累计时长与每日统计。
  Future<bool> deleteSession(int sessionId) async {
    final nowIso = DateTime.now().toIso8601String();
    return db.transaction((tx) async {
      final rows = await tx.query(
        'game_sessions',
        where: 'id = ?',
        whereArgs: [sessionId],
        limit: 1,
      );
      if (rows.isEmpty) return false;
      final old = GameSession.fromRow(rows.first);
      final stableUid = old.effectiveUid;
      final prevClosedSum = await _closedSessionsTotal(tx, old.gameId);
      await tx.delete('game_sessions', where: 'id = ?', whereArgs: [sessionId]);
      if (old.closed) {
        await tx.insert(
          'game_session_tombstones',
          {
            'game_id': old.gameId,
            'session_uid': stableUid,
            'deleted_at': nowIso,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await _reconcileGamePlaytime(
          tx,
          old.gameId,
          previousClosedSum: prevClosedSum,
        );
      }
      return true;
    });
  }

  /// 手动直接修正作品总游玩时长（调整历史 extra 偏移，不影响明细会话）。
  Future<void> setManualTotalSeconds(int gameId, int targetSeconds) async {
    final safe = targetSeconds < 0 ? 0 : targetSeconds;
    await db.update(
      'games',
      {
        'total_seconds': safe,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [gameId],
    );
  }

  /// 读取单部作品已记录的各外部来源累计时长贡献（source_key -> seconds）。
  Future<Map<String, int>> importedPlaytimeOf(int gameId) async {
    try {
      final rows = await db.query(
        'game_imported_playtime',
        columns: ['source_key', 'seconds'],
        where: 'game_id = ?',
        whereArgs: [gameId],
      );
      return {
        for (final r in rows)
          (r['source_key'] ?? '').toString(): (r['seconds'] as num?)?.toInt() ?? 0,
      };
    } catch (_) {
      return const {};
    }
  }

  /// 幂等并保守地合并外部来源累计总时长至历史时长偏移（不伪造近期会话与日历热力）。
  ///
  /// - 同一 `(gameId, sourceKey)` 重复导入相同总时长：不变（delta=0）；
  /// - 同一来源总时长增长（如 50h -> 51h）：只增加差值（+1h），保留本机真实游玩会话；
  /// - 来源总值下降：保守不删减既有总时长与记录，返回 `skippedDecreased`；
  /// - 缺少可靠标识：保守跳过并提示确认，返回 `skippedUnreliable`；
  /// - 兼容旧版写入的 `imp_<sourceType>_total_*` 闭合会话与已有历史 `extra` 偏移，
  ///   首次建账时取 `max(legacySourceTotalSum, currentExtra)` 作为保守底数，避免二次相加。
  Future<({String outcome, int deltaSeconds, int previousSeconds})>
      applyImportedTotalPlaytime({
    required int gameId,
    required String sourceType,
    required String sourceKey,
    required int reportedSeconds,
    bool reliableIdentity = true,
  }) async {
    if (reportedSeconds <= 0) {
      return (outcome: 'unchanged', deltaSeconds: 0, previousSeconds: 0);
    }
    final cleanKey = sourceKey.trim();
    if (!reliableIdentity || cleanKey.isEmpty) {
      return (outcome: 'skippedUnreliable', deltaSeconds: 0, previousSeconds: 0);
    }
    final nowIso = DateTime.now().toIso8601String();
    return db.transaction((tx) async {
      await tx.execute('''
        CREATE TABLE IF NOT EXISTS game_imported_playtime (
          game_id INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
          source_key TEXT NOT NULL,
          seconds INTEGER NOT NULL DEFAULT 0,
          updated_at TEXT NOT NULL DEFAULT '',
          PRIMARY KEY(game_id, source_key)
        )
      ''');

      final gameRows = await tx.query(
        'games',
        columns: ['total_seconds'],
        where: 'id = ?',
        whereArgs: [gameId],
        limit: 1,
      );
      if (gameRows.isEmpty) {
        return (outcome: 'unchanged', deltaSeconds: 0, previousSeconds: 0);
      }
      final currentTotal =
          (gameRows.first['total_seconds'] as num?)?.toInt() ?? 0;
      final closedSum = await _closedSessionsTotal(tx, gameId);
      final currentExtra =
          currentTotal > closedSum ? currentTotal - closedSum : 0;

      final existingRows = await tx.query(
        'game_imported_playtime',
        columns: ['seconds'],
        where: 'game_id = ? AND source_key = ?',
        whereArgs: [gameId, cleanKey],
        limit: 1,
      );

      if (existingRows.isNotEmpty) {
        final prev = (existingRows.first['seconds'] as num?)?.toInt() ?? 0;
        if (reportedSeconds == prev) {
          return (outcome: 'unchanged', deltaSeconds: 0, previousSeconds: prev);
        }
        if (reportedSeconds < prev) {
          return (
            outcome: 'skippedDecreased',
            deltaSeconds: 0,
            previousSeconds: prev,
          );
        }
        final delta = reportedSeconds - prev;
        await tx.insert(
          'game_imported_playtime',
          {
            'game_id': gameId,
            'source_key': cleanKey,
            'seconds': reportedSeconds,
            'updated_at': nowIso,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await tx.update(
          'games',
          {
            'total_seconds': currentTotal + delta,
            'updated_at': nowIso,
          },
          where: 'id = ?',
          whereArgs: [gameId],
        );
        return (outcome: 'applied', deltaSeconds: delta, previousSeconds: prev);
      }

      // 首次为该 sourceKey 建账：保守检查旧版 imp_<sourceType>_total_* 会话与既有历史偏移
      final legacyPrefix = 'imp_${sourceType.trim()}_total_%';
      final legacyRows = await tx.rawQuery(
        'SELECT COALESCE(SUM(seconds), 0) AS s FROM game_sessions '
        'WHERE game_id = ? AND closed = 1 AND session_uid LIKE ?',
        [gameId, legacyPrefix],
      );
      final legacySourceTotal = (legacyRows.first['s'] as num?)?.toInt() ?? 0;
      final baseline =
          legacySourceTotal > currentExtra ? legacySourceTotal : currentExtra;

      if (reportedSeconds < baseline) {
        return (
          outcome: 'skippedDecreased',
          deltaSeconds: 0,
          previousSeconds: baseline,
        );
      }

      final delta = reportedSeconds - baseline;
      await tx.insert(
        'game_imported_playtime',
        {
          'game_id': gameId,
          'source_key': cleanKey,
          'seconds': reportedSeconds,
          'updated_at': nowIso,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      if (delta > 0) {
        await tx.update(
          'games',
          {
            'total_seconds': currentTotal + delta,
            'updated_at': nowIso,
          },
          where: 'id = ?',
          whereArgs: [gameId],
        );
        return (
          outcome: 'applied',
          deltaSeconds: delta,
          previousSeconds: baseline,
        );
      }
      return (
        outcome: 'unchanged',
        deltaSeconds: 0,
        previousSeconds: baseline,
      );
    });
  }

  /// 崩溃恢复：把指定作品的未闭合会话按其实际时长幂等结转一次。
  Future<int> recoverUnclosedSession(GameSession s) async {
    final res = await recoverAllUnclosedSessions(onlyGameId: s.gameId);
    return res.count;
  }

  /// 启动时全局崩溃恢复：将全部 `closed = 0` 的未结束会话幂等结算一次。
  Future<({int count, List<int> gameIds})> recoverAllUnclosedSessions({
    int? onlyGameId,
  }) async {
    final nowIso = DateTime.now().toIso8601String();
    return db.transaction((tx) async {
      final rows = await tx.query(
        'game_sessions',
        where: onlyGameId == null ? 'closed = 0' : 'game_id = ? AND closed = 0',
        whereArgs: onlyGameId == null ? null : [onlyGameId],
        orderBy: 'id ASC',
      );
      if (rows.isEmpty) return (count: 0, gameIds: <int>[]);

      final byGame = <int, List<Map<String, dynamic>>>{};
      for (final r in rows) {
        final gid = r['game_id'] as int;
        (byGame[gid] ??= []).add(r);
      }

      var recovered = 0;
      final affected = <int>[];
      for (final entry in byGame.entries) {
        final gid = entry.key;
        final prevClosedSum = await _closedSessionsTotal(tx, gid);
        var settledForGame = 0;
        for (final r in entry.value) {
          final id = r['id'] as int;
          final session = GameSession.fromRow(r);
          if (session.seconds <= 0) {
            await tx.delete('game_sessions', where: 'id = ?', whereArgs: [id]);
            continue;
          }
          final uid = session.effectiveUid;
          await tx.update(
            'game_sessions',
            {
              'closed': 1,
              'session_uid': uid,
              'updated_at': nowIso,
            },
            where: 'id = ? AND closed = 0',
            whereArgs: [id],
          );
          recovered++;
          settledForGame++;
        }
        if (settledForGame > 0) {
          affected.add(gid);
          await _reconcileGamePlaytime(
            tx,
            gid,
            previousClosedSum: prevClosedSum,
          );
        }
      }
      return (count: recovered, gameIds: affected);
    });
  }

  // ---------- 聚合统计 ----------

  /// 首页仅展示三个时间段的总览，无需构造三套图表。
  Future<({AggStats week, AggStats month, AggStats all})> homeTotals() async {
    final now = DateTime.now();
    final today = fmtDate(now);
    final week = _fromDate(StatsPeriod.week, now);
    final month = _fromDate(StatsPeriod.month, now);
    final allFrom = _fromDate(StatsPeriod.all, now);
    final dailyDays = await _dailySummaryDays(allFrom, today);
    final countDays = await _sessionCountDays(allFrom, today);
    final result = (week: AggStats(), month: AggStats(), all: AggStats());
    for (final row in dailyDays) {
      final date = row['date'] as String;
      _addDailyRow(result.all, row);
      if (date.compareTo(week) >= 0) _addDailyRow(result.week, row);
      if (date.compareTo(month) >= 0) _addDailyRow(result.month, row);
    }
    for (final row in countDays) {
      final date = row['date'] as String;
      final c = (row['c'] as num?)?.toInt() ?? 0;
      result.all.sessionCount += c;
      if (date.compareTo(week) >= 0) result.week.sessionCount += c;
      if (date.compareTo(month) >= 0) result.month.sessionCount += c;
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

  Future<List<_Row>> _dailySummaryDays(String fromDate, String toDate) =>
      db.rawQuery(
          "SELECT date, CAST(strftime('%w', date) AS INTEGER) AS w, "
          'SUM(seconds) AS s FROM daily_stats '
          'WHERE date >= ? AND date <= ? AND seconds > 0 GROUP BY date',
          [fromDate, toDate]);

  Future<List<_Row>> _sessionCountDays(String fromDate, String toDate) =>
      db.rawQuery(
          'SELECT date, COUNT(*) AS c FROM game_sessions '
          'WHERE closed = 1 AND date >= ? AND date <= ? GROUP BY date',
          [fromDate, toDate]);

  void _addDailyRow(AggStats stats, _Row day) {
    final seconds = (day['s'] as num).toInt();
    stats.totalSeconds += seconds;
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

  /// 自定义日期区间统计（KG-09，闭区间 `[fromDate, toDate]`，格式 `YYYY-MM-DD`）。
  Future<AggStats> statsRange({
    required String fromDate,
    required String toDate,
  }) async {
    final start = fromDate.compareTo(toDate) <= 0 ? fromDate : toDate;
    final end = fromDate.compareTo(toDate) <= 0 ? toDate : fromDate;
    return _stats(start, end);
  }

  /// 自定义日期区间词云（KG-09）。
  Future<List<TagItem>> tagCloudRange({
    required String fromDate,
    required String toDate,
  }) async {
    final start = fromDate.compareTo(toDate) <= 0 ? fromDate : toDate;
    final end = fromDate.compareTo(toDate) <= 0 ? toDate : fromDate;
    final rows = await db.rawQuery(
        'SELECT gt.tag AS tag, SUM(gt.weight) AS w FROM game_tags gt '
        'WHERE gt.game_id IN (SELECT DISTINCT game_id FROM game_sessions '
        'WHERE closed = 1 AND date >= ? AND date <= ?) '
        'GROUP BY gt.tag ORDER BY w DESC LIMIT 60',
        [start, end]);
    return rows
        .map((r) => TagItem(
            name: r['tag'] as String,
            weight: ((r['w'] ?? 0) as num).toDouble()))
        .toList();
  }

  /// 全部有效游玩日期（升序，用于连续游玩天数统计 KG-09/KG-15）。
  Future<List<String>> allActivePlayDates() async {
    final rows = await db.rawQuery(
      'SELECT DISTINCT date FROM daily_stats WHERE seconds > 0 ORDER BY date ASC',
    );
    return [for (final r in rows) (r['date'] ?? '').toString()];
  }

  /// 已通关路线总数（里程碑统计用 KG-15）。
  Future<int> clearedRouteCount() async {
    final rows = await db.rawQuery(
      "SELECT COUNT(*) AS c FROM game_routes WHERE status = 'cleared'",
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  // ---------- 本地角色收藏（KG-16） ----------

  Future<List<FavoriteCharacter>> listFavoriteCharacters() async {
    final rows = await db.query(
      'favorite_characters',
      orderBy: 'created_at DESC, id DESC',
    );
    return rows.map(FavoriteCharacter.fromRow).toList();
  }

  Future<bool> isFavoriteCharacter(String charUid) async {
    if (charUid.trim().isEmpty) return false;
    final rows = await db.query(
      'favorite_characters',
      columns: ['id'],
      where: 'char_uid = ?',
      whereArgs: [charUid.trim()],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<FavoriteCharacter> upsertFavoriteCharacter(
      FavoriteCharacter c) async {
    final existing = await db.query(
      'favorite_characters',
      columns: ['id', 'created_at'],
      where: 'char_uid = ?',
      whereArgs: [c.charUid],
      limit: 1,
    );
    final row = c.toRow();
    if (existing.isEmpty) {
      row.remove('id');
      c.id = await db.insert('favorite_characters', row);
    } else {
      final id = existing.first['id'] as int;
      row['id'] = id;
      row['created_at'] =
          (existing.first['created_at'] ?? c.createdAt.toIso8601String())
              as String;
      await db.update(
        'favorite_characters',
        row,
        where: 'id = ?',
        whereArgs: [id],
      );
      c.id = id;
    }
    return c;
  }

  Future<bool> removeFavoriteCharacter(String charUid) async {
    final n = await db.delete(
      'favorite_characters',
      where: 'char_uid = ?',
      whereArgs: [charUid],
    );
    return n > 0;
  }

  Future<AggStats> _stats(String fromDate, String today) async {
    final agg = AggStats();
    for (final day in await _dailySummaryDays(fromDate, today)) {
      _addDailyRow(agg, day);
    }
    for (final row in await _sessionCountDays(fromDate, today)) {
      agg.sessionCount += (row['c'] as num?)?.toInt() ?? 0;
    }

    final hours = await db.rawQuery(
        'SELECT hour, SUM(seconds) AS s FROM game_sessions '
        'WHERE closed = 1 AND date >= ? AND date <= ? GROUP BY hour',
        [fromDate, today]);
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
        'WHERE date >= ? AND date <= ? GROUP BY game_id ORDER BY s DESC LIMIT 10) ds '
        'LEFT JOIN games g ON g.id = ds.game_id ORDER BY ds.s DESC',
        [fromDate, today]);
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
        'WHERE gt.game_id IN (SELECT DISTINCT game_id FROM game_sessions WHERE closed = 1 AND date >= ?) '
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
          FROM game_sessions WHERE closed = 1 ORDER BY start_ts DESC LIMIT ?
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

  /// 插入一条游玩路径节点（截图/文字笔记，支持防剧透折叠标记）。
  Future<PlayPathNode> addPlayPathNode({
    required int gameId,
    String imagePath = '',
    String note = '',
    bool isSpoiler = false,
    DateTime? createdAt,
  }) async {
    final now = createdAt ?? DateTime.now();
    final node = PlayPathNode(
      gameId: gameId,
      imagePath: MediaPaths.instance.toStored(imagePath),
      note: note,
      isSpoiler: isSpoiler,
      createdAt: now,
      updatedAt: now,
    );
    final id = await db.insert('play_path_nodes', node.toRow());
    node.id = id;
    return node;
  }

  // ---------- 路线/章节进度与历史（KG-10） ----------

  Future<List<GameRoute>> routesOf(int gameId) async {
    final rows = await db.query(
      'game_routes',
      where: 'game_id = ?',
      whereArgs: [gameId],
      orderBy: 'updated_at DESC, id DESC',
    );
    return rows.map(GameRoute.fromRow).toList();
  }

  /// 新增或更新路线/章节进度，并按需写入一条时间戳历史记录。
  Future<GameRoute> upsertRoute(
    GameRoute route, {
    bool recordHistory = true,
  }) async {
    final now = DateTime.now();
    route.updatedAt = now;
    await db.transaction((tx) async {
      if (route.id == null) {
        route.id = await tx.insert('game_routes', route.toRow());
      } else {
        await tx.update(
          'game_routes',
          route.toRow(),
          where: 'id = ?',
          whereArgs: [route.id],
        );
      }
      if (recordHistory) {
        await tx.insert('game_progress_history', {
          'game_id': route.gameId,
          'route_id': route.id,
          'route_title': route.title,
          'chapter': route.chapter,
          'progress_percent': route.progressPercent.clamp(0, 100),
          'note': route.note,
          'is_spoiler': route.isSpoiler ? 1 : 0,
          'created_at': now.toIso8601String(),
        });
      }
    });
    return route;
  }

  Future<void> deleteRoute(int routeId) async {
    await db.delete('game_routes', where: 'id = ?', whereArgs: [routeId]);
  }

  Future<List<ProgressHistoryEntry>> progressHistoryOf(
    int gameId, {
    int limit = 50,
  }) async {
    final rows = await db.query(
      'game_progress_history',
      where: 'game_id = ?',
      whereArgs: [gameId],
      orderBy: 'created_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(ProgressHistoryEntry.fromRow).toList();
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
