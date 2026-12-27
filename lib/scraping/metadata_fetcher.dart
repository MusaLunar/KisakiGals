/// 元数据调度器：并发查源、统一打分、磁盘缓存、封面下载、代理支持。
library;

import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:path/path.dart' as p;

import '../core/constants.dart';
import '../core/title_cleaner.dart';
import '../core/utils.dart';
import '../data/metadata_cache.dart';
import 'rate_limiter.dart';
import 'scraped_game.dart';
import 'source_adapter.dart';
import 'sources/bangumi.dart';
import 'sources/cngal.dart';
import 'sources/dlsite.dart';
import 'sources/hikarinagi.dart';
import 'sources/kun.dart';
import 'sources/steam.dart';
import 'sources/touchgal.dart';
import 'sources/ymgal.dart';
import 'sources/vndb.dart';

/// 三级代理：应用设置 > Windows 系统代理（注册表）> 环境变量。
/// **附带 TCP 存活探测**：系统代理常常是残留配置（Clash 已退出但注册表仍在），
/// 死代理会让全部刮削请求失败并被静默吞掉，表现为「搜不到任何游戏」。
Future<String?> detectProxy({String? appProxy}) async {
  if (appProxy != null && appProxy.trim().isNotEmpty) {
    return appProxy.trim();
  }
  String? candidate;
  try {
    final result = await Process.run('reg', [
      'query',
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
      '/v',
      'ProxyServer',
    ]);
    if (result.exitCode == 0) {
      final m = RegExp(r'ProxyServer\s+REG_SZ\s+(\S+)')
          .firstMatch(result.stdout.toString());
      if (m != null) {
        var server = m.group(1)!;
        if (!server.contains('://')) server = 'http://$server';
        candidate = server;
      }
    }
  } catch (_) {}
  candidate ??= Platform.environment['HTTPS_PROXY'] ??
      Platform.environment['HTTP_PROXY'];
  if (candidate == null || candidate.trim().isEmpty) return null;
  // 存活探测：连不上就当作没有代理（直连），避免整站刮削静默失败
  final alive = await _proxyAlive(candidate);
  if (!alive) {
    // 记录一次，便于用户从设置页看到「系统代理不可用，已自动直连」
    lastProxyProbeResult = '$candidate 不可用（已自动改为直连）';
    return null;
  }
  lastProxyProbeResult = '$candidate 可用';
  return candidate;
}

/// 最近一次代理探测结果（设置页展示用）。
String lastProxyProbeResult = '';

/// TCP 连接探测（2 秒超时）。
Future<bool> _proxyAlive(String proxy) async {
  try {
    var host = proxy.replaceFirst(RegExp(r'^https?://'), '');
    host = host.split('/').first;
    var port = 80;
    final idx = host.lastIndexOf(':');
    if (idx > 0) {
      port = int.tryParse(host.substring(idx + 1)) ?? 80;
      host = host.substring(0, idx);
    }
    final socket = await Socket.connect(host, port,
        timeout: const Duration(seconds: 2));
    socket.destroy();
    return true;
  } catch (_) {
    return false;
  }
}

class MetadataFetcher {
  final Map<String, SourceAdapter> _adapters = {};
  final MetadataCache cache;
  final String coversDir;
  String? _proxy;

  /// 运行中检测到代理失效后置为 true（后续请求直连）。
  bool _proxyDisabled = false;

  /// 已配置的平台凭据（vndb/bgm），init 时未显式传入则沿用。
  Map<String, String> _tokens = const {};

  /// 当前生效的凭据（诊断/展示用）。
  Map<String, String> get tokens => Map.unmodifiable(_tokens);

  MetadataFetcher({required this.cache, required this.coversDir});

  /// 初始化：构建 Dio（带代理）并注册适配器。
  /// [tokens]: vndb/bgm 用户 token；传 null 表示沿用上一次的 token
  /// （例如仅修改代理时不应丢失已配置的凭据）。
  Future<void> init({
    String? appProxy,
    Map<String, String>? tokens,
  }) async {
    // 仅当显式传入时更新凭据，避免「保存代理」把 token 清空
    if (tokens != null) {
      _tokens = {
        for (final e in tokens.entries)
          if (e.value.trim().isNotEmpty) e.key: e.value.trim(),
      };
    }
    _proxy = await detectProxy(appProxy: appProxy);
    _proxyDisabled = false;
    Dio buildDio() {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 20),
        headers: {'User-Agent': 'MusaLunar/${AppInfo.name}/${AppInfo.version} (Metadata Scraper)'},
      ));
      if (_proxy != null) {
        dio.httpClientAdapter = IOHttpClientAdapter()
          ..createHttpClient = () {
            final client = HttpClient();
            client.findProxy = (uri) {
              // 代理中途失效时自动直连，避免整站刮削静默失败
              if (_proxyDisabled) return 'DIRECT';
              return 'PROXY ${_proxy!.replaceFirst(RegExp(r'^https?://'), '')}';
            };
            return client;
          };
      }
      return dio;
    }

    final limiters = RateLimiters(defaults: {
      KisakiSources.vndb: RateLimiter(minInterval: const Duration(milliseconds: 200), maxPerWindow: 200),
      KisakiSources.bangumi: RateLimiter(minInterval: const Duration(milliseconds: 1000), maxPerWindow: 30),
      KisakiSources.steam: RateLimiter(minInterval: const Duration(milliseconds: 500), maxPerWindow: 100),
      KisakiSources.ymgal: RateLimiter(minInterval: const Duration(milliseconds: 500), maxPerWindow: 60),
      KisakiSources.hikarinagi: RateLimiter(minInterval: const Duration(milliseconds: 300), maxPerWindow: 100),
      KisakiSources.cngal: RateLimiter(minInterval: const Duration(milliseconds: 800), maxPerWindow: 60),
      KisakiSources.kun: RateLimiter(minInterval: const Duration(milliseconds: 400), maxPerWindow: 60),
      KisakiSources.touchgal: RateLimiter(minInterval: const Duration(milliseconds: 500), maxPerWindow: 60),
      KisakiSources.dlsite: RateLimiter(minInterval: const Duration(milliseconds: 800), maxPerWindow: 60),
    });

    _adapters[KisakiSources.vndb] =
        VndbAdapter(buildDio(), limiters, token: _tokens[KisakiSources.vndb]);
    _adapters[KisakiSources.bangumi] =
        BangumiAdapter(buildDio(), limiters, token: _tokens[KisakiSources.bangumi]);
    _adapters[KisakiSources.ymgal] = YmgalAdapter(buildDio(), limiters);
    _adapters[KisakiSources.hikarinagi] = HikarinagiAdapter(buildDio(), limiters);
    _adapters[KisakiSources.steam] = SteamAdapter(buildDio(), limiters);
    _adapters[KisakiSources.cngal] = CngalAdapter(buildDio(), limiters);
    _adapters[KisakiSources.kun] =
        KunAdapter(buildDio(), limiters, token: _tokens[KisakiSources.kun]);
    _adapters[KisakiSources.touchgal] =
        TouchGalAdapter(buildDio(), limiters, token: _tokens[KisakiSources.touchgal]);
    _adapters[KisakiSources.dlsite] = DlsiteAdapter(buildDio(), limiters);
  }

  String? get proxy => _proxy;

  SourceAdapter? adapter(String id) => _adapters[id];

  /// 并发搜索所有启用源（每源失败静默）。
  Future<Map<String, List<ScrapedGame>>> searchAll(String kw,
      {List<String>? only}) async {
    final ids = (only ?? KisakiSources.defaultEnabled)
        .where((id) => _adapters.containsKey(id))
        .toList();
    final results = <String, List<ScrapedGame>>{};
    var failures = 0;
    await Future.wait(ids.map((id) async {
      try {
        results[id] = await _adapters[id]!.search(kw);
      } catch (_) {
        results[id] = const [];
        failures++;
      }
    }));
    // 全部源都失败且当前在用代理 → 判定代理失效，改直连重试一次
    if (ids.isNotEmpty &&
        failures == ids.length &&
        _proxy != null &&
        !_proxyDisabled) {
      _proxyDisabled = true;
      lastProxyProbeResult = '$_proxy 已失效，自动改为直连';
      return searchAll(kw, only: only);
    }
    return results;
  }

  /// 跨源搜索并按匹配度合并为候选列表（按源间评分优先）。
  Future<List<ScrapeHit>> searchRanked(String kw, {List<String>? only}) async {
    final bySource = await searchAll(kw, only: only);
    final hits = <ScrapeHit>[];
    for (final games in bySource.values) {
      for (final g in games) {
        var score = 0;
        final candidates = [
          g.displayName,
          g.name,
          g.nameCn,
          ...g.aliases,
        ];
        for (final candidate in candidates) {
          score = bestMatchScore(kw, candidate);
          if (score > 0) break;
        }
        if (score > 0) hits.add(ScrapeHit(g, score));
      }
    }
    hits.sort((a, b) => b.score.compareTo(a.score));
    return hits;
  }

  /// 来源 ID 或页面链接直查（KG-06）：如 `v17`、`bgm:1234`、`https://vndb.org/v17`、`RJ123456`。
  Future<ScrapedGame?> fetchDirect(String input) async {
    final parsed = SourceIdParser.parse(input);
    if (parsed == null) return null;
    final ad = adapter(parsed.source);
    if (ad == null) return null;
    try {
      return await ad.fetchById(parsed.sourceId);
    } catch (_) {
      return null;
    }
  }

  /// 跨源搜索并按身份分组（同一游戏的各源条目归为一组，摘要级合并）。
  /// 自动支持来源 ID / 链接直查，普通文本则先清洗噪音标注再检索。
  Future<List<ScrapeHitGroup>> searchGrouped(String kw,
      {List<String>? only}) async {
    final direct = await fetchDirect(kw);
    if (direct != null) {
      return [
        ScrapeHitGroup(direct, [direct], 100),
      ];
    }
    final cleaned = TitleCleaner.clean(kw);
    final query = cleaned.isNotEmpty ? cleaned : kw.trim();
    final hits = await searchRanked(query, only: only);
    final groups = <ScrapeHitGroup>[];
    for (final hit in hits) {
      ScrapeHitGroup? target;
      for (final g in groups) {
        // 与组内任一成员同身份即归入该组
        if (g.members.any((m) => _sameIdentity(m, hit.game))) {
          target = g;
          break;
        }
      }
      if (target == null) {
        groups.add(ScrapeHitGroup(hit.game, [hit.game], hit.score));
      } else {
        target.add(hit.game, hit.score);
      }
    }
    groups.sort((a, b) => b.bestScore.compareTo(a.bestScore));
    return groups;
  }

  bool _sameIdentity(ScrapedGame a, ScrapedGame b) {
    if (a.source == b.source && a.sourceId == b.sourceId) return true;
    final aKeys = _identityKeys(a);
    final bKeys = _identityKeys(b);
    return aKeys.intersection(bKeys).isNotEmpty;
  }

  /// 身份键：名称/别名的归一化形式 + 去空格压扁形式
  /// （「千恋 万花」与「千恋万花」视为同一身份）。
  Set<String> _identityKeys(ScrapedGame g) {
    final keys = <String>{
      normalizeForMatch(g.displayName),
      normalizeForMatch(g.name),
      ...g.aliases.map(normalizeForMatch),
    };
    final squashed = keys.map((k) => k.replaceAll(' ', '')).toSet();
    keys.addAll(squashed);
    keys.removeWhere((s) => s.isEmpty);
    return keys;
  }

  /// 组内合并：逐成员补全详情后融合为一条完整数据。
  /// 返回 [合并结果, 各源成员...]（供登记每源评分记录）。
  Future<List<ScrapedGame>> mergeGroup(ScrapeHitGroup group) async {
    final members = [...group.members];
    var merged = members.first;
    try {
      final full = await adapter(merged.source)?.fetchById(merged.sourceId);
      if (full != null) merged = _mergeFull(merged, full);
    } catch (_) {}
    for (final m in members.skip(1)) {
      try {
        final full = await adapter(m.source)?.fetchById(m.sourceId);
        merged = _mergeTwo(merged, full ?? m);
      } catch (_) {
        merged = _mergeTwo(merged, m);
      }
    }
    return [merged, ...members.skip(1)];
  }

  /// 以用户选中的条目为主体，合并其它源中同一游戏的数据。
  ///
  /// 同一性判断：归一化后的名称/别名词典相交（ReinaManager 式
  /// 多源整合——摘要、开发商、发售日、标签、截图取各源所长）。
  /// 返回 [合并后的条目, 各源原始条目...]，调用方可据后者登记
  /// 每个平台的评分记录（game_sources）。
  Future<List<ScrapedGame>> mergeAcrossSources(
    ScrapedGame picked, {
    String? kw,
    List<String>? only,
  }) async {
    var merged = picked;
    final matches = <ScrapedGame>[];
    // 尽量补全主体条目的详情（列表结果通常缺简介/截图）
    try {
      final full = await adapter(picked.source)?.fetchById(picked.sourceId);
      if (full != null) merged = _mergeFull(merged, full);
    } catch (_) {}

    final bySource = await searchAll(
        (kw != null && kw.trim().isNotEmpty) ? kw : merged.displayName,
        only: only);
    for (final entry in bySource.entries) {
      if (entry.key == picked.source) continue;
      ScrapedGame? match;
      for (final g in entry.value) {
        if (_sameIdentity(merged, g)) {
          match = g;
          break;
        }
      }
      if (match == null) continue;
      merged = _mergeTwo(merged, match);
      matches.add(match);
    }
    return [merged, ...matches];
  }

  /// 字段级合并：主体优先、空位补全；简介偏好含中文的一方；
  /// 别名/截图并集、标签按名称合并（保留较大权重）。
  ScrapedGame _mergeTwo(ScrapedGame a, ScrapedGame b) {
    String pick(String x, String y) => x.isNotEmpty ? x : y;
    var summary = a.summary.isNotEmpty ? a.summary : b.summary;
    if (summary.isNotEmpty && !_looksCjk(summary) && _looksCjk(b.summary)) {
      summary = b.summary;
    }
    final aliases = <String>{...a.aliases, ...b.aliases}.toList();
    final screenshots = <String>{...a.screenshots, ...b.screenshots}.toList();
    final tagByName = <String, ScrapedTag>{};
    for (final t in [...a.tags, ...b.tags]) {
      final key = normalizeForMatch(t.name);
      final old = tagByName[key];
      if (old == null || t.weight > old.weight) tagByName[key] = t;
    }
    final tags = tagByName.values.toList()
      ..sort((x, y) => y.weight.compareTo(x.weight));
    return ScrapedGame(
      source: a.source,
      sourceId: a.sourceId,
      name: pick(a.name, b.name),
      nameCn: pick(a.nameCn, b.nameCn),
      aliases: aliases,
      coverUrl: pick(a.coverUrl, b.coverUrl),
      developer: pick(a.developer, b.developer),
      releaseDate: pick(a.releaseDate, b.releaseDate),
      summary: summary,
      rating: a.rating > 0 ? a.rating : b.rating,
      voteCount: a.voteCount > 0 ? a.voteCount : b.voteCount,
      tags: tags.take(24).toList(),
      screenshots: screenshots,
      nsfw: a.nsfw || b.nsfw,
    );
  }

  static bool _looksCjk(String s) =>
      s.contains(RegExp(r'[\u3400-\u9FFF\u3040-\u30FF\uF900-\uFA6D]'));

  /// 取最佳单条结果（自动刮削用）。
  Future<ScrapedGame?> fetchBest(String kw, {List<String>? only}) async {
    final cacheKey = 'best:$kw';
    final cached = cache.get(cacheKey);
    if (cached != null && cached.isNotEmpty) {
      return ScrapedGame.fromJson(cached.first);
    }
    final hits = await searchRanked(kw, only: only);
    if (hits.isEmpty) return null;
    // 打分最高且 >0；同分时取有封面/有评分者
    hits.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final aScore = (a.game.coverUrl.isNotEmpty ? 2 : 0) +
          (a.game.rating > 0 ? 1 : 0);
      final bScore = (b.game.coverUrl.isNotEmpty ? 2 : 0) +
          (b.game.rating > 0 ? 1 : 0);
      return bScore.compareTo(aScore);
    });
    var best = hits.first.game;
    if (hits.first.score < 20) return null; // 相关度过低宁缺毋滥
    if (best.summary.isEmpty || best.coverUrl.isEmpty) {
      final full = await adapter(best.source)?.fetchById(best.sourceId);
      if (full != null) best = _mergeFull(best, full);
    }
    cache.put(cacheKey, [best.toJson()]);
    return best;
  }

  ScrapedGame _mergeFull(ScrapedGame summary, ScrapedGame full) => ScrapedGame(
        source: full.source,
        sourceId: full.sourceId,
        name: full.name.isNotEmpty ? full.name : summary.name,
        nameCn: full.nameCn.isNotEmpty ? full.nameCn : summary.nameCn,
        aliases: full.aliases.isNotEmpty ? full.aliases : summary.aliases,
        coverUrl: full.coverUrl.isNotEmpty ? full.coverUrl : summary.coverUrl,
        developer: full.developer.isNotEmpty ? full.developer : summary.developer,
        releaseDate: full.releaseDate.isNotEmpty ? full.releaseDate : summary.releaseDate,
        summary: full.summary.isNotEmpty ? full.summary : summary.summary,
        rating: full.rating,
        voteCount: full.voteCount,
        tags: full.tags.isNotEmpty ? full.tags : summary.tags,
        screenshots: full.screenshots,
        nsfw: full.nsfw || summary.nsfw,
      );

  // ==================== 榜单浏览（探索页） ====================
  //
  // 与搜索的区别：搜索是「有目标地找一个作品」，浏览是「不知道玩什么，
  // 先看看榜单」。因此这里不复用 searchAll（它按关键词并发多源、失败静默），
  // 而是单源、可分页、失败必须让用户看见。

  /// 已浏览过的请求 → 「是否还有下一页」。MetadataCache 只存结果数组，
  /// 存不下 `more`，所以这一位单独在内存里记（冷启动缓存命中时按
  /// [_pageLooksFull] 推断，见 [browse]）。
  final Map<String, bool> _browseMore = {};

  /// 榜单浏览：按 [params] 向 [sourceId]（vndb / bgm）拉一页。
  ///
  /// [params] 是**请求参数**（由 UI 侧按数据源能力拼装），vndb 形如
  /// `{'sort':'rating','reverse':true,'page':1,'results':30,'minRating':8}`，
  /// bgm 形如 `{'sort':'rank','page':1,'limit':30,'year':2020}`。
  /// 带 `'keyword': '千恋万花'` 时该次浏览变成关键词搜索（见 [_browseRun]）。
  ///
  /// 缓存：沿用 24h 的 [MetadataCache]，key 由 sourceId + 全部参数拼成，
  /// 形如 `discover:vndb:page=1:results=30:reverse=true:sort=rating`。
  /// 参数**按 key 排序**后拼接 → 同样的请求永远得到同一个 key（与 Map 的
  /// 插入顺序无关），翻页/改筛选都不会互相串味。
  ///
  /// 失败**直接抛异常**：浏览是用户主动发起的操作，必须把原因显示出来
  /// （不像后台刮削可以静默）。若当前配了代理，第一次失败会按既有策略
  /// 判定代理失效并改直连重试一次（与 [searchAll] 的降级一致）。
  Future<List<ScrapedGame>> browse(
      String sourceId, Map<String, dynamic> params) async {
    final adapter = _adapters[sourceId];
    if (adapter == null) throw StateError('未注册的数据源：$sourceId');

    final key = browseCacheKey(sourceId, params);
    final cached = cache.get(key);
    if (cached != null) {
      final items = cached.map(ScrapedGame.fromJson).toList();
      // 冷启动命中缓存时没有 `more` 可用，只能保守推断：整页返回 ⇒ 当作
      // 还有下一页（宁可多请求一页空的，也不少显示条目）。
      _browseMore.putIfAbsent(key, () => _pageLooksFull(items.length, params));
      return items;
    }

    Future<List<ScrapedGame>> run() => _browseRun(adapter, sourceId, params);
    List<ScrapedGame> items;
    try {
      items = await run();
    } catch (e) {
      if (_proxy == null || _proxyDisabled) rethrow;
      // 代理半死不活（端口在、但请求全挂）时自动改直连：否则探索页只会
      // 显示「网络失败」，用户完全看不出是代理的问题
      _proxyDisabled = true;
      lastProxyProbeResult = '$_proxy 请求失败，已自动改为直连';
      items = await run();
    }

    _browseMore[key] = _adapterHasMore(adapter);
    cache.put(key, items.map((g) => g.toJson()).toList());
    return items;
  }

  /// 某次浏览请求之后是否还有下一页（与 [browse] 用同一个 key）。
  /// 页面在 `browse` 之后调用它决定还要不要继续触发 loadMore。
  bool browseHasMore(String sourceId, Map<String, dynamic> params) =>
      _browseMore[browseCacheKey(sourceId, params)] ?? false;

  /// 缓存 key：`discover:<source>:<参数按 key 升序拼接>`。
  static String browseCacheKey(String sourceId, Map<String, dynamic> params) {
    final keys = params.keys.toList()..sort();
    final parts = <String>[
      for (final k in keys)
        if (params[k] != null) '$k=${_keyValue(params[k])}',
    ];
    return 'discover:$sourceId:${parts.join(':')}';
  }

  /// 把通用参数映射到各适配器的强类型签名（适配器只认自己支持的参数）。
  ///
  /// `keyword` 非空即「关键词搜索」：vndb 加 search 谓词 + searchrank 排序，
  /// bgm 改走 POST /v0/search/subjects（各自的实现细节见适配器注释）。
  /// 参数表里多出来的 key 也参与 [browseCacheKey]，因此「同一关键词 + 同页码」
  /// 会命中同一份 24h 缓存，而「同一页码、不同关键词」不会串味。
  Future<List<ScrapedGame>> _browseRun(
      SourceAdapter adapter, String sourceId, Map<String, dynamic> params) {
    if (adapter is VndbAdapter) {
      return adapter.browse(
        sort: '${params['sort'] ?? 'rating'}',
        reverse: params['reverse'] != false,
        page: _asInt(params['page']) ?? 1,
        results: _asInt(params['results']) ?? 30,
        minRating: _asDouble(params['minRating']),
        yearFrom: _asInt(params['yearFrom']),
        yearTo: _asInt(params['yearTo']),
        tagIds: (params['tagIds'] as List?)?.map((e) => '$e').toList(),
        keyword: params['keyword'] as String?,
      );
    }
    if (adapter is BangumiAdapter) {
      return adapter.browse(
        sort: '${params['sort'] ?? 'rank'}',
        page: _asInt(params['page']) ?? 1,
        limit: _asInt(params['limit']) ?? 30,
        year: _asInt(params['year']),
        tag: params['tag'] as String?,
        keyword: params['keyword'] as String?,
      );
    }
    throw StateError('数据源 $sourceId 暂不支持榜单浏览');
  }

  bool _adapterHasMore(SourceAdapter adapter) {
    if (adapter is VndbAdapter) return adapter.lastBrowseHasMore;
    if (adapter is BangumiAdapter) return adapter.lastBrowseHasMore;
    return false;
  }

  /// 「本页条数 == 请求的每页条数」这一保守推断（仅用于缓存命中的冷启动）。
  static bool _pageLooksFull(int count, Map<String, dynamic> params) {
    final size = _asInt(params['results']) ?? _asInt(params['limit']) ?? 0;
    return size > 0 && count >= size;
  }

  static String _keyValue(Object? v) {
    if (v is List) return v.map((e) => '$e').join('+');
    return '$v';
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v == null) return null;
    return int.tryParse('$v');
  }

  static double? _asDouble(Object? v) {
    if (v is num) return v.toDouble();
    if (v == null) return null;
    return double.tryParse('$v');
  }

  /// 下载封面到本地，返回本地路径；失败返回空串。
  Future<String> downloadCover(ScrapedGame g, int gameId) =>
      downloadImage(g.coverUrl, 'game_$gameId');


  /// 下载任意图片到 covers 目录；[fileName] 不含扩展名。
  /// 与刮削请求**共用同一套代理策略**（含失效降级直连）——旧实现用的是
  /// 无代理的独立 Dio，需要代理时图片必然下载失败且被静默吞掉，
  /// 表现为「改了封面/背景但保存后没变化」。
  Future<String> downloadImage(String url, String fileName) async {
    final trimmedUrl = url.trim();
    if (trimmedUrl.isEmpty) return '';
    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return '';
    }
    final safeName = p.basename(fileName).replaceAll(RegExp(r'[^\w\-]'), '_');
    if (safeName.isEmpty) return '';

    final ext = RegExp(r'\.(jpe?g|png|webp)', caseSensitive: false)
            .firstMatch(trimmedUrl)
            ?.group(0) ??
        '.jpg';
    final normCovers = p.normalize(p.absolute(coversDir));
    final path = p.normalize(p.join(normCovers, '$safeName$ext'));
    if (!p.isWithin(normCovers, path)) return '';

    Future<bool> attempt({required bool useProxy}) async {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 30),
        headers: {
          'User-Agent': 'MusaLunar/${AppInfo.name}/${AppInfo.version}',
        },
      ));
      if (useProxy && _proxy != null) {
        dio.httpClientAdapter = IOHttpClientAdapter()
          ..createHttpClient = () {
            final client = HttpClient();
            client.findProxy = (uri) =>
                'PROXY ${_proxy!.replaceFirst(RegExp(r'^https?://'), '')}';
            return client;
          };
      }
      try {
        final r = await dio.download(url, path);
        return r.statusCode == 200 &&
            File(path).existsSync() &&
            File(path).lengthSync() > 1000;
      } catch (_) {
        return false;
      } finally {
        dio.close(force: true);
      }
    }

    final useProxy = _proxy != null && !_proxyDisabled;
    if (await attempt(useProxy: useProxy)) return path;
    if (useProxy) {
      // 代理下下载失败：判定代理对图片不可用，改直连重试一次
      _proxyDisabled = true;
      lastProxyProbeResult = '$_proxy 下载图片失败，已自动改为直连';
      if (await attempt(useProxy: false)) return path;
    }
    return '';
  }

  /// 连通性测试（设置页「测试连接」）。
  Future<bool> testSource(String id) async {
    final a = _adapters[id];
    if (a == null) return false;
    try {
      final r = await a.search('atri');
      return r.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void dispose() {
    for (final a in _adapters.values) {
      a.dio.close();
    }
    _adapters.clear();
  }
}

