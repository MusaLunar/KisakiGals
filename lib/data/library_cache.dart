part of 'game_repository.dart';

typedef _Row = Map<String, Object?>;

/// 同一次读取尚未完成时复用 Future。错误不能让后续刷新永久失败。
class _ReadOnce<T> {
  Future<T>? _pending;

  Future<T> read(Future<T> Function() load) =>
      _pending ??= load().onError((Object e, StackTrace stack) {
        _pending = null;
        Error.throwWithStackTrace(e, stack);
      });
}

/// 每个仓储只保留一个版本。只缓存独立的只读行，不共享可编辑的 Game。
class _LibraryCache {
  final (int, int) version;
  final _rows = _ReadOnce<Map<int, GameRow>>();
  final _orders = <GameSort, _ReadOnce<List<int>>>{};
  final _search = _ReadOnce<_SearchIndex>();
  final _sources = _ReadOnce<Map<String, int>>();
  final stats = <StatsPeriod, _ReadOnce<AggStats>>{};
  String? statsDate;

  // 收藏、计时、设置等写入也会推进数据库版本。仅在所有检索字段与顺序
  // 完全一致时复用上一次的索引，不持有旧的整库行或历史版本链。
  _SearchIndex? lastIndex;

  _LibraryCache(this.version, this.lastIndex);

  Future<Map<int, GameRow>> rows(Database db) => _rows.read(() async {
        final data =
            await db.rawQuery('SELECT * FROM games ORDER BY created_at DESC');
        return {for (final row in data.map(GameRow.new)) row.id: row};
      });

  static const _orderBy = {
    GameSort.addedDesc: 'created_at DESC',
    GameSort.lastPlayedDesc: 'last_played_at DESC',
    GameSort.userRatingDesc: 'user_rating DESC',
    GameSort.playtimeDesc: 'total_seconds DESC',
    GameSort.nameAsc: 'name_cn COLLATE NOCASE ASC',
    GameSort.platformRatingDesc:
        'COALESCE((SELECT MAX(rating) FROM game_sources WHERE game_id = games.id), 0) DESC',
  };

  Future<List<Game>> listGames(
    Database db, {
    String? query,
    PlayStatus? status,
    String? tag,
    String? developer,
    String? source,
    bool? favorite,
    required GameSort sort,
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
    final text = query?.trim() ?? '';
    final hasDeveloper = developer != null && developer.isNotEmpty;
    final hasTag = tag != null && tag.isNotEmpty;
    final hasSource = source != null && source.isNotEmpty;
    final hasAdvanced = (excludeStatuses != null && excludeStatuses.isNotEmpty) ||
        (includeTags != null && includeTags.isNotEmpty) ||
        (excludeTags != null && excludeTags.isNotEmpty) ||
        collectionId != null ||
        (series != null && series.isNotEmpty) ||
        releaseYearMin != null ||
        releaseYearMax != null ||
        ratingMin != null ||
        ratingMax != null ||
        hasReviewOnly ||
        hasExePath != null ||
        secondarySort != null ||
        (vocabulary != null && vocabulary.enabled && (hasDeveloper || hasTag));

    // 有关系表约束的精确筛选保留 SQL 计划，避免小结果也必须预读全库。
    if (!hasAdvanced && text.isEmpty && (hasTag || hasSource || hasDeveloper)) {
      final where = [
        if (status != null) 'play_status = ?',
        if (hasDeveloper) 'developer = ?',
        if (favorite != null) 'is_favorite = ?',
        if (hasTag)
          'EXISTS(SELECT 1 FROM game_tags WHERE game_id = games.id AND tag = ?)',
        if (hasSource)
          'EXISTS(SELECT 1 FROM game_sources WHERE game_id = games.id AND source = ?)',
      ];
      final results = await db.query('games',
          where: where.join(' AND '),
          whereArgs: [
            if (status != null) status.value,
            if (hasDeveloper) developer,
            if (favorite != null) favorite ? 1 : 0,
            if (hasTag) tag,
            if (hasSource) source,
          ],
          orderBy: _orderBy[sort]);
      return results.map(Game.fromRow).toList();
    }

    final games = await rows(db);
    Iterable<int> ids = games.keys;
    if (sort != GameSort.addedDesc) {
      final order = _orders.putIfAbsent(sort, _ReadOnce<List<int>>.new);
      ids = await order.read(() async {
        final sorted =
            await db.query('games', columns: ['id'], orderBy: _orderBy[sort]);
        return [for (final r in sorted) r['id'] as int];
      });
    }

    Future<Set<int>> matchingIds(String sql, String value) async {
      final rows = await db.rawQuery(sql, [value]);
      return {for (final row in rows) row['game_id'] as int};
    }

    // 标签映射（仅在需要高级多标签/反选或词表归并时读取）
    final needTagMap = (includeTags != null && includeTags.isNotEmpty) ||
        (excludeTags != null && excludeTags.isNotEmpty) ||
        (hasTag && vocabulary != null && vocabulary.enabled);
    Map<int, Set<String>>? gameTagsMap;
    if (needTagMap) {
      final allTagRows = await db.query('game_tags', columns: ['game_id', 'tag']);
      gameTagsMap = <int, Set<String>>{};
      for (final r in allTagRows) {
        final gid = r['game_id'] as int;
        final rawTag = (r['tag'] ?? '').toString();
        final normTag = (vocabulary != null && vocabulary.enabled)
            ? vocabulary.canonicalTag(rawTag)
            : rawTag;
        (gameTagsMap[gid] ??= <String>{}).add(normTag);
      }
    }

    final tagged = (!needTagMap && hasTag)
        ? await matchingIds('SELECT game_id FROM game_tags WHERE tag = ?', tag)
        : null;
    final sourced = hasSource
        ? await matchingIds(
            'SELECT game_id FROM game_sources WHERE source = ?', source)
        : null;
    final inCollection = collectionId != null
        ? {
            for (final r in await db.query(
              'game_collections',
              columns: ['game_id'],
              where: 'collection_id = ?',
              whereArgs: [collectionId],
            ))
              r['game_id'] as int
          }
        : null;
    final keyword = text.isEmpty ? null : MatchText(text);
    final index = keyword == null ? null : await search(games);
    // 保留 SQLite LIKE 对通配符和大小写的原有处理方式。
    final hits = keyword == null
        ? null
        : await matchingIds(
            'SELECT DISTINCT game_id FROM game_tags WHERE tag LIKE ?',
            '%$text%');

    final effectiveIncludeTags = <String>{
      if (hasTag)
        (vocabulary != null && vocabulary.enabled
            ? vocabulary.canonicalTag(tag)
            : tag),
      if (includeTags != null)
        for (final t in includeTags)
          if (t.trim().isNotEmpty)
            (vocabulary != null && vocabulary.enabled
                ? vocabulary.canonicalTag(t.trim())
                : t.trim()),
    };
    final effectiveExcludeTags = <String>{
      if (excludeTags != null)
        for (final t in excludeTags)
          if (t.trim().isNotEmpty)
            (vocabulary != null && vocabulary.enabled
                ? vocabulary.canonicalTag(t.trim())
                : t.trim()),
    };
    final excludedStatusVals = {
      if (excludeStatuses != null)
        for (final s in excludeStatuses) s.value,
    };

    int? parseYear(String releaseDate) {
      if (releaseDate.length < 4) return null;
      return int.tryParse(releaseDate.substring(0, 4));
    }

    final result = <Game>[];
    for (final id in ids) {
      final row = games[id];
      if (row == null) continue;
      if (status != null && row.playStatus != status.value) continue;
      if (excludedStatusVals.contains(row.playStatus)) continue;
      if (favorite != null && row.isFavorite != (favorite ? 1 : 0)) {
        continue;
      }
      if (hasDeveloper) {
        final devMatches = (vocabulary != null && vocabulary.enabled)
            ? vocabulary.sameDeveloper(row.developer, developer)
            : row.developer == developer;
        if (!devMatches) continue;
      }
      if (series != null && series.isNotEmpty && row.series != series) {
        continue;
      }
      if (inCollection != null && !inCollection.contains(id)) continue;
      if (tagged != null && !tagged.contains(id)) continue;
      if (gameTagsMap != null) {
        final gTags = gameTagsMap[id] ?? const <String>{};
        if (effectiveIncludeTags.isNotEmpty) {
          final ok = matchAllTags
              ? effectiveIncludeTags.every(gTags.contains)
              : effectiveIncludeTags.any(gTags.contains);
          if (!ok) continue;
        }
        if (effectiveExcludeTags.isNotEmpty &&
            effectiveExcludeTags.any(gTags.contains)) {
          continue;
        }
      }
      if (sourced != null && !sourced.contains(id)) continue;
      if (releaseYearMin != null || releaseYearMax != null) {
        final yr = parseYear(row.releaseDate);
        if (yr == null) continue;
        if (releaseYearMin != null && yr < releaseYearMin) continue;
        if (releaseYearMax != null && yr > releaseYearMax) continue;
      }
      if (ratingMin != null && row.userRating < ratingMin) continue;
      if (ratingMax != null && row.userRating > ratingMax) continue;
      if (hasReviewOnly && row.userReview.trim().isEmpty) continue;
      if (hasExePath != null) {
        final hasExe = row.exePath.trim().isNotEmpty;
        if (hasExe != hasExePath) continue;
      }
      if (keyword != null &&
          !hits!.contains(id) &&
          !index!.matches(id, keyword)) {
        continue;
      }
      result.add(Game.fromStored(row));
    }

    if (secondarySort != null && secondarySort != sort && result.length > 1) {
      Map<int, double>? platformRatings;
      if (sort == GameSort.platformRatingDesc ||
          secondarySort == GameSort.platformRatingDesc) {
        final prRows = await db.rawQuery(
            'SELECT game_id, MAX(rating) AS r FROM game_sources GROUP BY game_id');
        platformRatings = {
          for (final r in prRows)
            r['game_id'] as int: ((r['r'] ?? 0) as num).toDouble()
        };
      }
      int cmp(Game a, Game b, GameSort s) => switch (s) {
            GameSort.addedDesc => b.createdAt.compareTo(a.createdAt),
            GameSort.lastPlayedDesc => (b.lastPlayedAt?.toIso8601String() ?? '')
                .compareTo(a.lastPlayedAt?.toIso8601String() ?? ''),
            GameSort.userRatingDesc => b.userRating.compareTo(a.userRating),
            GameSort.playtimeDesc => b.totalSeconds.compareTo(a.totalSeconds),
            GameSort.nameAsc =>
              a.nameCn.toLowerCase().compareTo(b.nameCn.toLowerCase()),
            GameSort.platformRatingDesc => (platformRatings?[b.id] ?? 0)
                .compareTo(platformRatings?[a.id] ?? 0),
          };
      result.sort((a, b) {
        final primary = cmp(a, b, sort);
        return primary != 0 ? primary : cmp(a, b, secondarySort);
      });
    }
    return result;
  }

  Future<_SearchIndex> search(Map<int, GameRow> games) =>
      _search.read(() async {
        final input = [
          for (final row in games.values)
            (
              row.id,
              row.name,
              row.nameCn,
              row.aliasesText ?? '',
              row.developer
            ),
        ];
        final previous = lastIndex;
        if (previous != null && previous.hasSameInput(input)) return previous;
        lastIndex = null;
        // 只传检索字段，避免把数据库连接、简介和截图复制到后台。
        final index = input.length < 250
            ? _SearchIndex(input)
            : await _buildInBackground(input);
        lastIndex = index;
        return index;
      });

  Future<Map<String, Game>> sourceIndex(Database db) async {
    final games = await rows(db);
    final ids = await _sources.read(() async {
      final rows = await db
          .rawQuery('SELECT game_id, source, source_id FROM game_sources');
      final map = <String, int>{};
      for (final r in rows) {
        final source = r['source'] as String;
        var sid = (r['source_id'] as String).trim();
        if (sid.isEmpty) continue;
        if (source == 'vndb' && sid.startsWith('v')) sid = sid.substring(1);
        map['$source:$sid'] ??= r['game_id'] as int;
      }
      return map;
    });
    return {
      for (final e in ids.entries)
        if (games[e.value] case final row?) e.key: Game.fromStored(row),
    };
  }
}

typedef _SearchInput = (int, String, String, String, String);

Future<_SearchIndex> _buildInBackground(List<_SearchInput> input) =>
    Isolate.run(() => _SearchIndex(input));

class _SearchIndex {
  final titles = <String, int>{};
  final _fields = <int, List<MatchText>>{};

  final List<_SearchInput> input;

  bool hasSameInput(List<_SearchInput> next) {
    if (input.length != next.length) return false;
    for (var i = 0; i < next.length; i++) {
      if (input[i] != next[i]) return false;
    }
    return true;
  }

  _SearchIndex(this.input) {
    final developers = <String, MatchText>{};
    for (final (id, name, cn, aliases, developer) in input) {
      final fields = [
        if (name.isNotEmpty) MatchText(name),
        if (cn.isNotEmpty) MatchText(cn),
        for (final alias in Game.decodeAliases(aliases))
          if (alias.isNotEmpty) MatchText(alias),
      ];
      // 按入库倒序，重名作品仍优先命中最近入库的一项，开发商不参与查重。
      for (final field in fields) {
        if (field.compact.isNotEmpty) titles[field.compact] ??= id;
      }
      if (developer.isNotEmpty) {
        fields
            .add(developers.putIfAbsent(developer, () => MatchText(developer)));
      }
      _fields[id] = fields;
    }
  }

  bool matches(int id, MatchText keyword) {
    for (final field in _fields[id]!) {
      if (keyword.matches(field)) return true;
    }
    return false;
  }
}
