/// 标签同义词、分组与厂商别名归并服务（KG-13）。
///
/// 核心不变量：
/// - 绝不覆盖数据库中的原始 `games.developer` 与 `game_tags.tag`；
/// - 支持一键关闭归并恢复原始显示，也支持查看原值；
/// - 同一作品的多个同义标签归并后只计一次，绝不重复计数。
library;

import 'dart:convert';

import '../core/utils.dart';
import '../data/models.dart';
import '../data/settings_store.dart';

class VocabAliasGroup {
  final String canonical;
  final String category; // 标签分组（如 题材 / 风格 / 玩法），厂商可为空
  final List<String> aliases;

  const VocabAliasGroup({
    required this.canonical,
    this.category = '',
    required this.aliases,
  });

  Map<String, dynamic> toJson() => {
        'canonical': canonical,
        if (category.isNotEmpty) 'category': category,
        'aliases': aliases,
      };

  static VocabAliasGroup fromJson(Map<String, dynamic> m) => VocabAliasGroup(
        canonical: (m['canonical'] ?? '').toString().trim(),
        category: (m['category'] ?? '').toString().trim(),
        aliases: [
          for (final a in (m['aliases'] as List? ?? const []))
            if (a.toString().trim().isNotEmpty) a.toString().trim(),
        ],
      );
}

class VocabularyService {
  static const kMergeEnabled = 'vocab.merge_enabled';
  static const kCustomTagGroups = 'vocab.custom_tag_groups';
  static const kCustomDevGroups = 'vocab.custom_dev_groups';

  /// 内置常见 Galgame 标签同义词与分组表。
  static const List<VocabAliasGroup> builtinTagGroups = [
    VocabAliasGroup(
      canonical: '纯爱',
      category: '情感',
      aliases: ['純愛', 'Pure Love', 'pure love', '甜作', '发糖', '恋爱喜剧'],
    ),
    VocabAliasGroup(
      canonical: '悬疑',
      category: '题材',
      aliases: ['懸疑', 'Mystery', 'mystery', '推理', 'サスペンス', 'Suspense'],
    ),
    VocabAliasGroup(
      canonical: '校园',
      category: '舞台',
      aliases: ['校園', 'School', 'school', '学園', '学园'],
    ),
    VocabAliasGroup(
      canonical: '科幻',
      category: '题材',
      aliases: ['Sci-Fi', 'Science Fiction', 'SF', '赛博朋克'],
    ),
    VocabAliasGroup(
      canonical: '奇幻',
      category: '题材',
      aliases: ['Fantasy', 'fantasy', 'ファンタジー', '魔幻', '异世界'],
    ),
    VocabAliasGroup(
      canonical: '催泪',
      category: '情感',
      aliases: ['泣きゲー', 'Nakige', '感动', '治愈', '致郁'],
    ),
    VocabAliasGroup(
      canonical: '日常',
      category: '风格',
      aliases: ['Slice of Life', '萌系', '废萌', '萌えゲー', 'Moege'],
    ),
    VocabAliasGroup(
      canonical: '战斗',
      category: '题材',
      aliases: ['Action', '燃系', '超能力', '异能', 'バトル'],
    ),
    VocabAliasGroup(
      canonical: '和风',
      category: '舞台',
      aliases: ['和風', 'Japanese Setting', '古风', '妖怪'],
    ),
    VocabAliasGroup(
      canonical: '时间循环',
      category: '设定',
      aliases: ['Time Loop', '轮回', 'タイムリープ', '时空穿越'],
    ),
  ];

  /// 内置常见 Galgame 厂商中/日/英别名归并表。
  static const List<VocabAliasGroup> builtinDeveloperGroups = [
    VocabAliasGroup(
      canonical: '柚子社',
      aliases: ['ゆずソフト', 'Yuzusoft', 'YUZUSOFT', 'Yuzu-Soft', '柚子社 (Yuzusoft)'],
    ),
    VocabAliasGroup(
      canonical: 'Key',
      aliases: ['Key (Visual Arts)', 'Key社', 'ビジュアルアーツ/Key', 'VisualArt\'s/Key'],
    ),
    VocabAliasGroup(
      canonical: 'Frontwing',
      aliases: ['フロントウイング', '前翼社', 'Front Wing'],
    ),
    VocabAliasGroup(
      canonical: 'TYPE-MOON',
      aliases: ['型月', 'タイプムーン', 'Type-Moon'],
    ),
    VocabAliasGroup(
      canonical: 'Palette',
      aliases: ['ぱれっと', '调色板', 'PALETTE'],
    ),
    VocabAliasGroup(
      canonical: 'August',
      aliases: ['オーガスト', '八月社', 'AUGUST'],
    ),
    VocabAliasGroup(
      canonical: 'ALICESOFT',
      aliases: ['アリスソフト', '爱丽丝社', 'AliceSoft'],
    ),
    VocabAliasGroup(
      canonical: 'Nitroplus',
      aliases: ['ニトロプラス', 'N+', 'Nitro+'],
    ),
    VocabAliasGroup(
      canonical: 'Leaf / AQUAPLUS',
      aliases: ['Leaf', 'AQUAPLUS', 'リーフ', 'アクアプラス', '叶子社'],
    ),
    VocabAliasGroup(
      canonical: '枕 (Makura)',
      aliases: ['枕', 'Makura', 'まくら'],
    ),
    VocabAliasGroup(
      canonical: 'ケロQ (KeroQ)',
      aliases: ['ケロQ', 'KeroQ', 'Keroq'],
    ),
    VocabAliasGroup(
      canonical: 'MAGES. / 5pb.',
      aliases: ['5pb.', 'MAGES.', '5pb', 'MAGES'],
    ),
    VocabAliasGroup(
      canonical: 'SAGA PLANETS',
      aliases: ['サガプラネッツ', 'Saga Planets'],
    ),
    VocabAliasGroup(
      canonical: 'Purple software',
      aliases: ['パープルソフトウェア', '紫社', 'Purple Software'],
    ),
    VocabAliasGroup(
      canonical: 'SMEE',
      aliases: ['スミー', 'HOOKSOFT/SMEE'],
    ),
    VocabAliasGroup(
      canonical: 'CIRCUS',
      aliases: ['サーカス', '马戏团'],
    ),
    VocabAliasGroup(
      canonical: 'sprite',
      aliases: ['スプライト', '雪碧社'],
    ),
    VocabAliasGroup(
      canonical: 'minori',
      aliases: ['みのり', '巨乳社'],
    ),
    VocabAliasGroup(
      canonical: 'NEKO WORKs',
      aliases: ['ネコワークス', 'NEKOWORKs'],
    ),
  ];

  bool enabled;
  List<VocabAliasGroup> customTagGroups;
  List<VocabAliasGroup> customDeveloperGroups;

  final Map<String, VocabAliasGroup> _tagLookup = {};
  final Map<String, VocabAliasGroup> _devLookup = {};

  VocabularyService({
    this.enabled = true,
    List<VocabAliasGroup>? customTagGroups,
    List<VocabAliasGroup>? customDeveloperGroups,
  })  : customTagGroups = customTagGroups ?? [],
        customDeveloperGroups = customDeveloperGroups ?? [] {
    _rebuildIndex();
  }

  static String _key(String raw) => normalizeForMatch(raw).replaceAll(' ', '');

  void _rebuildIndex() {
    _tagLookup.clear();
    _devLookup.clear();
    for (final g in [...builtinTagGroups, ...customTagGroups]) {
      final ck = _key(g.canonical);
      if (ck.isNotEmpty) _tagLookup[ck] = g;
      for (final a in g.aliases) {
        final ak = _key(a);
        if (ak.isNotEmpty) _tagLookup[ak] = g;
      }
    }
    for (final g in [...builtinDeveloperGroups, ...customDeveloperGroups]) {
      final ck = _key(g.canonical);
      if (ck.isNotEmpty) _devLookup[ck] = g;
      for (final a in g.aliases) {
        final ak = _key(a);
        if (ak.isNotEmpty) _devLookup[ak] = g;
      }
    }
  }

  Future<void> load(SettingsStore settings) async {
    enabled = await settings.getBool(kMergeEnabled, def: true);
    customTagGroups = _decodeList(await settings.getString(kCustomTagGroups, ''));
    customDeveloperGroups =
        _decodeList(await settings.getString(kCustomDevGroups, ''));
    _rebuildIndex();
  }

  Future<void> save(SettingsStore settings) async {
    await settings.setBool(kMergeEnabled, enabled);
    await settings.setString(
      kCustomTagGroups,
      jsonEncode([for (final g in customTagGroups) g.toJson()]),
    );
    await settings.setString(
      kCustomDevGroups,
      jsonEncode([for (final g in customDeveloperGroups) g.toJson()]),
    );
    _rebuildIndex();
  }

  void setEnabled(bool value) {
    enabled = value;
  }

  void upsertCustomTagGroup(VocabAliasGroup group) {
    customTagGroups.removeWhere((g) => _key(g.canonical) == _key(group.canonical));
    customTagGroups.add(group);
    _rebuildIndex();
  }

  void upsertCustomDeveloperGroup(VocabAliasGroup group) {
    customDeveloperGroups
        .removeWhere((g) => _key(g.canonical) == _key(group.canonical));
    customDeveloperGroups.add(group);
    _rebuildIndex();
  }

  static List<VocabAliasGroup> _decodeList(String raw) {
    if (raw.trim().isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List;
      return [
        for (final item in list.whereType<Map>())
          VocabAliasGroup.fromJson(Map<String, dynamic>.from(item))
      ].where((g) => g.canonical.isNotEmpty).toList();
    } catch (_) {
      return [];
    }
  }

  /// 归并后的标签显示名；关闭归并或未收录时原样返回（绝不猜测错并）。
  String canonicalTag(String raw) {
    if (!enabled) return raw;
    return _tagLookup[_key(raw)]?.canonical ?? raw;
  }

  /// 标签所属分组（空串表示未分组）。
  String tagCategory(String raw) {
    if (!enabled) return '';
    return _tagLookup[_key(raw)]?.category ?? '';
  }

  /// 归并后的厂商显示名；关闭归并或未收录时原样返回。
  String canonicalDeveloper(String raw) {
    if (!enabled) return raw;
    return _devLookup[_key(raw)]?.canonical ?? raw;
  }

  /// 判断两个厂商名是否属于同一归并组。
  bool sameDeveloper(String a, String b) {
    if (a == b) return true;
    if (!enabled) return a.trim().toLowerCase() == b.trim().toLowerCase();
    return _key(canonicalDeveloper(a)) == _key(canonicalDeveloper(b));
  }

  /// 判断两个标签名是否属于同一同义词组。
  bool sameTag(String a, String b) {
    if (a == b) return true;
    if (!enabled) return a.trim().toLowerCase() == b.trim().toLowerCase();
    return _key(canonicalTag(a)) == _key(canonicalTag(b));
  }

  /// 返回同一归并厂商组下的全部已知原始写法（供筛选展示或展开查看原值）。
  List<String> matchingDevelopers(String canonicalOrRaw, Iterable<String> allRaw) {
    if (!enabled) {
      return allRaw.where((d) => d == canonicalOrRaw).toList();
    }
    final targetKey = _key(canonicalDeveloper(canonicalOrRaw));
    return [
      for (final d in allRaw)
        if (_key(canonicalDeveloper(d)) == targetKey) d,
    ];
  }

  /// 按归并规则汇总厂商列表（保留未归并项，返回规范名及包含的原始写法）。
  List<({String display, List<String> originals})> groupDevelopers(
      Iterable<String> rawDevelopers) {
    final map = <String, List<String>>{};
    for (final raw in rawDevelopers) {
      final t = raw.trim();
      if (t.isEmpty) continue;
      final label = canonicalDeveloper(t);
      final bucket = map.putIfAbsent(label, () => []);
      if (!bucket.contains(t)) bucket.add(t);
    }
    final out = [
      for (final e in map.entries) (display: e.key, originals: e.value),
    ]..sort((a, b) => a.display.toLowerCase().compareTo(b.display.toLowerCase()));
    return out;
  }

  /// 跨作品统计标签并确保同一作品下的同义标签绝不重复计数（KG-13 验收硬要求）。
  List<({String name, String category, int gameCount, double weight, List<String> originals})>
      aggregateTags(
    Iterable<({int gameId, String tag, double weight})> rows,
  ) {
    // (canonicalTag) -> (gameId -> maxWeightForThatGame)
    final perGame = <String, Map<int, double>>{};
    final originals = <String, Set<String>>{};
    for (final row in rows) {
      final raw = row.tag.trim();
      if (raw.isEmpty) continue;
      final label = canonicalTag(raw);
      originals.putIfAbsent(label, () => <String>{}).add(raw);
      final gMap = perGame.putIfAbsent(label, () => <int, double>{});
      final prev = gMap[row.gameId];
      if (prev == null || row.weight > prev) {
        gMap[row.gameId] = row.weight;
      }
    }
    final out = [
      for (final entry in perGame.entries)
        (
          name: entry.key,
          category: tagCategory(entry.key),
          gameCount: entry.value.length,
          weight: entry.value.values.fold<double>(0, (a, b) => a + b),
          originals: originals[entry.key]!.toList()..sort(),
        ),
    ]..sort((a, b) {
        final byCount = b.gameCount.compareTo(a.gameCount);
        if (byCount != 0) return byCount;
        return b.weight.compareTo(a.weight);
      });
    return out;
  }

  /// 对单部游戏的标签列表按同义词去重（保留最高权重，绝不修改库中原值）。
  List<TagItem> deduplicateForGame(List<TagItem> rawTags) {
    if (!enabled) return rawTags;
    final map = <String, TagItem>{};
    for (final t in rawTags) {
      final label = canonicalTag(t.name);
      final prev = map[label];
      if (prev == null || t.weight > prev.weight) {
        map[label] = TagItem(name: label, weight: t.weight, source: t.source);
      }
    }
    return map.values.toList()..sort((a, b) => b.weight.compareTo(a.weight));
  }
}
