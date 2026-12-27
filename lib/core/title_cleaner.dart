/// 游戏标题清洗、来源 ID/链接解析与多源字段优先级策略（KG-06 & KG-05 共用）。
library;

import '../core/constants.dart';
import '../core/utils.dart';
import '../scraping/scraped_game.dart';

/// 可被字段锁保护以及配置来源优先级的标准元数据字段。
abstract final class MetadataFields {
  static const name = 'name';
  static const nameCn = 'name_cn';
  static const aliases = 'aliases';
  static const developer = 'developer';
  static const releaseDate = 'release_date';
  static const summary = 'summary';
  static const cover = 'cover_path';
  static const background = 'background_url';
  static const tags = 'tags';
  static const nsfw = 'nsfw';

  static const List<String> all = [
    name,
    nameCn,
    aliases,
    developer,
    releaseDate,
    summary,
    cover,
    background,
    tags,
    nsfw,
  ];

  static const Map<String, String> labels = {
    name: '原名',
    nameCn: '中文名',
    aliases: '别名',
    developer: '开发商',
    releaseDate: '发售日',
    summary: '简介',
    cover: '封面',
    background: '背景',
    tags: '标签',
    nsfw: 'R18 分级',
  };
}

/// 标题清洗：去除压缩包/发布组/版本/汉化噪音标注，同时严格保留正式作品名中的数字
/// （如 `9-nine-`、`11eyes`、`428`、`WHITE ALBUM2`、`Steins;Gate 0`）。
class TitleCleaner {
  static final _bracketNoise = RegExp(
    r'[\[\(【（]\s*(?:'
    r'汉化|漢化|中文|简中|繁中|机翻|機翻|官中|硬盘版|硬盤版|免安装|绿色版|完整版|整合版|全cg|全CG|无修|無修|'
    r'chs|cht|cn|jp|eng|en|raw|repack|portable|steamrip|gog|dl|iso|pc|win|windows|'
    r'v\d+(?:\.\d+)*|ver\.?\s*\d+(?:\.\d+)*|build\s*\d+|\d{3,4}p|fhd|hd|4k|'
    r'rj\d{6,8}|vj\d{6,8}'
    r')[^\]\)】）]*[\]\)】）]',
    caseSensitive: false,
  );

  static final _trailingVersion = RegExp(
    r'(?:[\s._-]+(?:v\d+(?:\.\d+)+|ver\.?\s*\d+(?:\.\d+)*|chs|cht|repack|portable|steamrip|硬盘版|免安装|汉化版|中文版))+$',
    caseSensitive: false,
  );

  static final _leadingGroupBracket = RegExp(r'^\s*[\[【][^\]】]{1,24}[\]】]\s*');

  /// 清洗用于刮削检索的游戏标题。
  static String clean(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    // 去掉扩展名（若传入 exe 或压缩包文件名）
    s = s.replaceFirst(
      RegExp(r'\.(?:exe|lnk|zip|7z|rar|iso|msi)$', caseSensitive: false),
      '',
    );
    // 保留形如 `9-nine-` / `11eyes` / `428` 的主体，只剥离明确噪音括号
    s = s.replaceAll(_bracketNoise, ' ');
    // 若最前面仍残留形如 `[某某汉化组]` 的方括号前缀且后面还有正文，则剥离前缀
    final withoutLeading = s.replaceFirst(_leadingGroupBracket, '').trim();
    if (withoutLeading.length >= 2) {
      s = withoutLeading;
    }
    s = s.replaceAll(_trailingVersion, '');
    s = s.replaceAll(RegExp(r'[_]+'), ' ');
    s = s.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
    return s.isEmpty ? raw.trim() : s;
  }
}

/// 来源直查解析结果（如 `v17`、`https://bgm.tv/subject/1234`、`RJ123456`）。
class DirectSourceQuery {
  final String source;
  final String sourceId;
  const DirectSourceQuery(this.source, this.sourceId);

  @override
  String toString() => '$source:$sourceId';
}

/// 从用户输入的来源 ID 或页面 URL 解析出精确数据源与作品编号。
class SourceIdParser {
  static DirectSourceQuery? parse(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;

    // 1. URL 识别
    final uri = Uri.tryParse(s);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      final host = uri.host.toLowerCase();
      final path = uri.path;
      if (host.contains('vndb.org')) {
        final m = RegExp(r'/(v\d+)', caseSensitive: false).firstMatch(path);
        if (m != null) {
          return DirectSourceQuery(
              KisakiSources.vndb, m.group(1)!.toLowerCase());
        }
      }
      if (host.contains('bgm.tv') ||
          host.contains('bangumi.tv') ||
          host.contains('chii.in')) {
        final m = RegExp(r'/subject/(\d+)').firstMatch(path);
        if (m != null) {
          return DirectSourceQuery(KisakiSources.bangumi, m.group(1)!);
        }
      }
      if (host.contains('steampowered.com')) {
        final m = RegExp(r'/app/(\d+)').firstMatch(path);
        if (m != null) {
          return DirectSourceQuery(KisakiSources.steam, m.group(1)!);
        }
      }
      if (host.contains('dlsite.com')) {
        final m = RegExp(r'([RVB]J\d{6,8})', caseSensitive: false)
            .firstMatch(path);
        if (m != null) {
          return DirectSourceQuery(
              KisakiSources.dlsite, m.group(1)!.toUpperCase());
        }
      }
      if (host.contains('ymgal.games')) {
        final m = RegExp(r'/GA(\d+)', caseSensitive: false).firstMatch(path);
        if (m != null) {
          return DirectSourceQuery(KisakiSources.ymgal, m.group(1)!);
        }
      }
      if (host.contains('cngal.org')) {
        final m = RegExp(r'/entries/index/(\d+)').firstMatch(path);
        if (m != null) {
          return DirectSourceQuery(KisakiSources.cngal, m.group(1)!);
        }
      }
      if (host.contains('touchgal')) {
        final seg = uri.pathSegments.where((e) => e.isNotEmpty).toList();
        if (seg.isNotEmpty) {
          return DirectSourceQuery(KisakiSources.touchgal, seg.last);
        }
      }
      if (host.contains('kungal') || host.contains('nextmoe')) {
        final seg = uri.pathSegments.where((e) => e.isNotEmpty).toList();
        if (seg.isNotEmpty) {
          return DirectSourceQuery(KisakiSources.kun, seg.last);
        }
      }
      return null;
    }

    // 2. 显式 `source:id` 格式（如 bgm:12345 / vndb:v17 / steam:1230140）
    final prefixed =
        RegExp(r'^([a-zA-Z]+)\s*[:：]\s*(\S+)$').firstMatch(s);
    if (prefixed != null) {
      final rawSrc = prefixed.group(1)!.toLowerCase();
      final id = prefixed.group(2)!.trim();
      final src = switch (rawSrc) {
        'vndb' => KisakiSources.vndb,
        'bgm' || 'bangumi' => KisakiSources.bangumi,
        'steam' => KisakiSources.steam,
        'dlsite' => KisakiSources.dlsite,
        'ymgal' => KisakiSources.ymgal,
        'cngal' => KisakiSources.cngal,
        'kun' || 'kungal' => KisakiSources.kun,
        'touchgal' => KisakiSources.touchgal,
        'hikarinagi' || 'hn' => KisakiSources.hikarinagi,
        _ => null,
      };
      if (src != null && id.isNotEmpty) {
        final normalizedId = src == KisakiSources.vndb && !id.startsWith('v')
            ? 'v$id'
            : (src == KisakiSources.dlsite ? id.toUpperCase() : id);
        return DirectSourceQuery(src, normalizedId);
      }
    }

    // 3. 高辨识度裸 ID（v17 / RJ123456 / VJ012345 / GA12345）
    if (RegExp(r'^v\d{1,7}$', caseSensitive: false).hasMatch(s)) {
      return DirectSourceQuery(KisakiSources.vndb, s.toLowerCase());
    }
    if (RegExp(r'^[RVB]J\d{6,8}$', caseSensitive: false).hasMatch(s)) {
      return DirectSourceQuery(KisakiSources.dlsite, s.toUpperCase());
    }
    if (RegExp(r'^GA\d{1,8}$', caseSensitive: false).hasMatch(s)) {
      return DirectSourceQuery(KisakiSources.ymgal, s.substring(2));
    }
    return null;
  }
}

/// 按字段配置多源优先级（KG-06）：例如简介优先 Bangumi，封面优先 VNDB/Steam。
class FieldSourcePolicy {
  /// field -> 有序源 ID 列表（排在越前优先级越高）。
  final Map<String, List<String>> priorities;

  const FieldSourcePolicy(this.priorities);

  static const FieldSourcePolicy defaultPolicy = FieldSourcePolicy({
    MetadataFields.name: [
      KisakiSources.vndb,
      KisakiSources.bangumi,
      KisakiSources.ymgal,
      KisakiSources.kun,
      KisakiSources.steam,
    ],
    MetadataFields.nameCn: [
      KisakiSources.bangumi,
      KisakiSources.ymgal,
      KisakiSources.kun,
      KisakiSources.cngal,
      KisakiSources.steam,
      KisakiSources.vndb,
    ],
    MetadataFields.summary: [
      KisakiSources.bangumi,
      KisakiSources.ymgal,
      KisakiSources.kun,
      KisakiSources.cngal,
      KisakiSources.steam,
      KisakiSources.vndb,
    ],
    MetadataFields.cover: [
      KisakiSources.vndb,
      KisakiSources.steam,
      KisakiSources.bangumi,
      KisakiSources.ymgal,
      KisakiSources.kun,
    ],
    MetadataFields.developer: [
      KisakiSources.vndb,
      KisakiSources.bangumi,
      KisakiSources.ymgal,
      KisakiSources.steam,
    ],
    MetadataFields.releaseDate: [
      KisakiSources.vndb,
      KisakiSources.bangumi,
      KisakiSources.steam,
      KisakiSources.ymgal,
    ],
    MetadataFields.tags: [
      KisakiSources.vndb,
      KisakiSources.bangumi,
      KisakiSources.kun,
      KisakiSources.ymgal,
    ],
  });

  List<String> orderFor(String field) =>
      priorities[field] ?? defaultPolicy.priorities[field] ?? const [];

  Map<String, dynamic> toJson() => {
        for (final e in priorities.entries) e.key: e.value,
      };

  static FieldSourcePolicy fromJson(Map<String, dynamic> map) {
    if (map.isEmpty) return defaultPolicy;
    final parsed = <String, List<String>>{};
    for (final e in map.entries) {
      if (e.value is List) {
        parsed[e.key] = [for (final s in e.value as List) s.toString()];
      }
    }
    return FieldSourcePolicy({...defaultPolicy.priorities, ...parsed});
  }

  /// 按各字段来源优先级组合多源抓取结果，同时保留全部源的标签与截图并集。
  ScrapedGame compose(List<ScrapedGame> items) {
    if (items.isEmpty) {
      throw ArgumentError('items 不能为空');
    }
    if (items.length == 1) return items.first;

    List<ScrapedGame> orderedFor(String field) {
      final order = orderFor(field);
      final list = [...items];
      list.sort((a, b) {
        final ai = order.indexOf(a.source);
        final bi = order.indexOf(b.source);
        final aRank = ai < 0 ? 999 : ai;
        final bRank = bi < 0 ? 999 : bi;
        return aRank.compareTo(bRank);
      });
      return list;
    }

    String pickStr(String field, String Function(ScrapedGame g) get) {
      for (final g in orderedFor(field)) {
        final v = get(g).trim();
        if (v.isNotEmpty) return v;
      }
      return '';
    }

    final aliases = <String>{
      for (final g in items) ...g.aliases,
    }.toList();
    final screenshots = <String>{
      for (final g in items) ...g.screenshots,
    }.toList();

    final tagByKey = <String, ScrapedTag>{};
    for (final g in orderedFor(MetadataFields.tags)) {
      for (final t in g.tags) {
        final key = normalizeForMatch(t.name);
        if (key.isEmpty) continue;
        final old = tagByKey[key];
        if (old == null || t.weight > old.weight) {
          tagByKey[key] = t;
        }
      }
    }
    final tags = tagByKey.values.toList()
      ..sort((a, b) => b.weight.compareTo(a.weight));

    final primary = items.first;
    return ScrapedGame(
      source: primary.source,
      sourceId: primary.sourceId,
      name: pickStr(MetadataFields.name, (g) => g.name),
      nameCn: pickStr(MetadataFields.nameCn, (g) => g.nameCn),
      aliases: aliases,
      coverUrl: pickStr(MetadataFields.cover, (g) => g.coverUrl),
      developer: pickStr(MetadataFields.developer, (g) => g.developer),
      releaseDate: pickStr(MetadataFields.releaseDate, (g) => g.releaseDate),
      summary: pickStr(MetadataFields.summary, (g) => g.summary),
      rating: primary.rating > 0
          ? primary.rating
          : items
              .map((g) => g.rating)
              .firstWhere((r) => r > 0, orElse: () => 0),
      voteCount: primary.voteCount > 0
          ? primary.voteCount
          : items
              .map((g) => g.voteCount)
              .firstWhere((v) => v > 0, orElse: () => 0),
      tags: tags.take(30).toList(),
      screenshots: screenshots,
      nsfw: items.any((g) => g.nsfw),
    );
  }
}
