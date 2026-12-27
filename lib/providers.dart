/// Riverpod 状态：主题、Tab、游戏列表（筛选/排序/搜索）、统计。
library;

import 'dart:ui' show Color;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:system_theme/system_theme.dart';

import 'app_services.dart';
import 'core/constants.dart';
import 'data/models.dart';
import 'data/settings_store.dart';
import 'ui/fluent/fluent_theme.dart';
import 'ui/shell/tabs.dart';

// ---------- 应用配置 ----------

class ThemeController extends StateNotifier<ThemeModePref> {
  ThemeController() : super(ThemeModePref.system) {
    AppServices.I.settings.themeMode().then((m) => state = m);
  }

  Future<void> set(ThemeModePref pref) async {
    state = pref;
    await AppServices.I.settings.setString(SettingsStore.kThemeMode, pref.id);
  }
}

final themeProvider = StateNotifierProvider<ThemeController, ThemeModePref>(
    (ref) => ThemeController());

class AccentPresetController extends StateNotifier<AccentPreset> {
  AccentPresetController() : super(AccentPreset.system) {
    AppServices.I.settings.accentPreset().then((p) {
      if (mounted) state = p;
    });
  }

  Future<void> set(AccentPreset preset) async {
    state = preset;
    await AppServices.I.settings
        .setString(SettingsStore.kAccentPreset, preset.id);
  }
}

final accentPresetProvider =
    StateNotifierProvider<AccentPresetController, AccentPreset>(
        (ref) => AccentPresetController());

class BackdropEffectController extends StateNotifier<BackdropEffectPref> {
  BackdropEffectController() : super(BackdropEffectPref.mica) {
    AppServices.I.settings.backdropEffect().then((e) {
      if (mounted) state = e;
    });
  }

  Future<void> set(BackdropEffectPref effect) async {
    state = effect;
    await AppServices.I.settings
        .setString(SettingsStore.kBackdropEffect, effect.id);
  }
}

final backdropEffectProvider =
    StateNotifierProvider<BackdropEffectController, BackdropEffectPref>(
        (ref) => BackdropEffectController());

/// 低性能 / 流畅模式：禁用全局过渡动效、闪烁骨架与窗口透明合成。
final performanceModeProvider = StateProvider<bool>((ref) => false);

/// 当前桌面窗口材质能力探测结果（`null` 表示测试或未探测环境，沿用所选材质）。
final windowBackdropCapsProvider =
    StateProvider<WindowBackdropCaps?>((ref) => null);

BackdropEffectPref effectiveBackdropFor(
  BackdropEffectPref requested,
  WindowBackdropCaps? caps,
) =>
    caps == null ? requested : resolveEffectiveBackdrop(requested, caps);

/// 最新 Windows 系统强调色（由 main.dart 启动时及 SystemTheme.onChange 刷新）。
final systemAccentColorProvider = StateProvider<Color>(
  (ref) => SystemTheme.accentColor.accent,
);

final tabIndexProvider = StateProvider<int>((ref) => Tabs.home);

/// 设置页内部分区索引常量，避免各页面硬编码裸数字。
abstract final class SettingsSections {
  static const int appearance = 0;
  static const int launchAndPlay = 1;
  static const int libraryAndNetwork = 2;
  static const int accountsAndSync = 3;
  static const int ai = 4;
  static const int storageAndBackup = 5;
  static const int pluginsAndAbout = 6;
}

/// 设置页分区索引（跨页跳转到「设置 → AI 服务」等分区时设置）。
final settingsSectionProvider = StateProvider<int>((ref) => 0);

/// 跳转到设置页的指定分区（使用 [SettingsSections] 常量，如 `SettingsSections.ai`）。
///
/// 注意：这里的 [section] 是**设置页内部**的分区索引，和侧栏页面索引
/// （[Tabs]）是两套编号，别混用；页面索引用 `Tabs.settings`。
void jumpToSettingsSection(WidgetRef ref, int section) {
  ref.read(settingsSectionProvider.notifier).state = section;
  ref.read(tabIndexProvider.notifier).state = Tabs.settings;
}

/// 库筛选栏展开信号：从详情页点开发商/标签跳转时置 true，
/// 游戏库页监听到后自动展开筛选栏（用户可见"跳过来就是为了筛选"）。
final librarySidebarProvider = StateProvider<bool>((ref) => false);

/// 刷新信号：任何库变更后自增，通知各页重新读取。
final libraryVersionProvider = StateProvider<int>((ref) => 0);

// ---------- NSFW 与外观（封面组件实时响应） ----------

/// NSFW 封面显示模式：blur / placeholder / show。
final nsfwModeProvider = StateProvider<String>((ref) => 'blur');

/// NSFW 模糊强度（0-20）。
final nsfwBlurProvider = StateProvider<double>((ref) => 12);

/// 详情页背景模糊度（0-20）。
final detailBgBlurProvider = StateProvider<double>((ref) => 14);

// ---------- 游戏库 ----------

class LibraryFilter {
  String query = '';
  PlayStatus? status;
  String? tag;
  String? developer;
  String? source;
  bool favoriteOnly = false;
  GameSort sort = GameSort.addedDesc;
  // KG-04 复合筛选条件
  Set<PlayStatus> excludeStatuses = {};
  Set<String> includeTags = {};
  Set<String> excludeTags = {};
  bool matchAllTags = true;
  int? collectionId;
  String? series;
  int? releaseYearMin;
  int? releaseYearMax;
  double? ratingMin;
  double? ratingMax;
  bool hasReviewOnly = false;
  bool? hasExePath;
  GameSort? secondarySort;

  bool get hasActive =>
      query.isNotEmpty ||
      status != null ||
      tag != null ||
      developer != null ||
      source != null ||
      favoriteOnly ||
      excludeStatuses.isNotEmpty ||
      includeTags.isNotEmpty ||
      excludeTags.isNotEmpty ||
      collectionId != null ||
      (series != null && series!.isNotEmpty) ||
      releaseYearMin != null ||
      releaseYearMax != null ||
      ratingMin != null ||
      ratingMax != null ||
      hasReviewOnly ||
      hasExePath != null;

  LibraryFilter clone() => LibraryFilter()
    ..query = query
    ..status = status
    ..tag = tag
    ..developer = developer
    ..source = source
    ..favoriteOnly = favoriteOnly
    ..sort = sort
    ..excludeStatuses = {...excludeStatuses}
    ..includeTags = {...includeTags}
    ..excludeTags = {...excludeTags}
    ..matchAllTags = matchAllTags
    ..collectionId = collectionId
    ..series = series
    ..releaseYearMin = releaseYearMin
    ..releaseYearMax = releaseYearMax
    ..ratingMin = ratingMin
    ..ratingMax = ratingMax
    ..hasReviewOnly = hasReviewOnly
    ..hasExePath = hasExePath
    ..secondarySort = secondarySort;

  Map<String, dynamic> toJson() => {
        'v': 1,
        'query': query,
        if (status != null) 'status': status!.value,
        if (tag != null) 'tag': tag,
        if (developer != null) 'developer': developer,
        if (source != null) 'source': source,
        'favoriteOnly': favoriteOnly,
        'sort': sort.name,
        'excludeStatuses': [for (final s in excludeStatuses) s.value],
        'includeTags': includeTags.toList(),
        'excludeTags': excludeTags.toList(),
        'matchAllTags': matchAllTags,
        if (collectionId != null) 'collectionId': collectionId,
        if (series != null && series!.isNotEmpty) 'series': series,
        if (releaseYearMin != null) 'releaseYearMin': releaseYearMin,
        if (releaseYearMax != null) 'releaseYearMax': releaseYearMax,
        if (ratingMin != null) 'ratingMin': ratingMin,
        if (ratingMax != null) 'ratingMax': ratingMax,
        'hasReviewOnly': hasReviewOnly,
        if (hasExePath != null) 'hasExePath': hasExePath,
        if (secondarySort != null) 'secondarySort': secondarySort!.name,
      };

  static LibraryFilter fromJson(Map<String, dynamic> m) {
    GameSort? parseSort(String? raw) {
      if (raw == null || raw.isEmpty) return null;
      for (final s in GameSort.values) {
        if (s.name == raw) return s;
      }
      return null;
    }

    final f = LibraryFilter()
      ..query = (m['query'] ?? '').toString()
      ..status = m['status'] is int ? PlayStatus.fromValue(m['status'] as int) : null
      ..tag = (m['tag'] as String?)?.isNotEmpty == true ? m['tag'] as String : null
      ..developer = (m['developer'] as String?)?.isNotEmpty == true
          ? m['developer'] as String
          : null
      ..source = (m['source'] as String?)?.isNotEmpty == true
          ? m['source'] as String
          : null
      ..favoriteOnly = m['favoriteOnly'] == true
      ..sort = parseSort(m['sort'] as String?) ?? GameSort.addedDesc
      ..excludeStatuses = {
        for (final v in (m['excludeStatuses'] as List? ?? const []))
          if (v is int) PlayStatus.fromValue(v),
      }
      ..includeTags = {
        for (final v in (m['includeTags'] as List? ?? const []))
          if (v.toString().trim().isNotEmpty) v.toString().trim(),
      }
      ..excludeTags = {
        for (final v in (m['excludeTags'] as List? ?? const []))
          if (v.toString().trim().isNotEmpty) v.toString().trim(),
      }
      ..matchAllTags = (m['matchAllTags'] ?? true) == true
      ..collectionId = (m['collectionId'] as num?)?.toInt()
      ..series = (m['series'] as String?)?.isNotEmpty == true
          ? m['series'] as String
          : null
      ..releaseYearMin = (m['releaseYearMin'] as num?)?.toInt()
      ..releaseYearMax = (m['releaseYearMax'] as num?)?.toInt()
      ..ratingMin = (m['ratingMin'] as num?)?.toDouble()
      ..ratingMax = (m['ratingMax'] as num?)?.toDouble()
      ..hasReviewOnly = m['hasReviewOnly'] == true
      ..hasExePath = m['hasExePath'] is bool ? m['hasExePath'] as bool : null
      ..secondarySort = parseSort(m['secondarySort'] as String?);
    return f;
  }
}

/// 游戏库排版：`grid` = 大封面网格；`list` = 紧凑列表（左封面右名称，一页看更多）
final libraryLayoutProvider = StateProvider<String>((ref) => 'grid');

/// 探索页排版：`grid` = 大封面网格；`list` = 紧凑列表（与游戏库保持一致的切换体验）
final discoverLayoutProvider = StateProvider<String>((ref) => 'grid');

/// 「待预填的关键词」：主页的「找资源」入口写入，探索页消费。
///
/// 语义是**一次性**的：探索页读走后会立刻把它清空（写进搜索框并马上发起一次
/// 关键词搜索），这样用户对同一部作品再点一次时值仍会从 '' 变化，探索页的
/// 监听才会再次触发。因此不要把它当成"当前搜索词"来读——当前的搜索状态在
/// `discoverFilterProvider` 的 `keyword` 字段里。
final resourceQueryProvider = StateProvider<String>((ref) => '');

final libraryFilterProvider =
    StateProvider<LibraryFilter>((ref) => LibraryFilter());

/// 筛选只刷新当前结果。发布新对象，避免把一次输入广播为一次全库写入。
void applyLibraryFilter(WidgetRef ref) {
  final f = ref.read(libraryFilterProvider);
  ref.read(libraryFilterProvider.notifier).state = f.clone();
}

/// KG-13 词表归并修订号（切换归并或编辑别名后刷新筛选栏与列表）。
final vocabularyRevisionProvider = StateProvider<int>((ref) => 0);

final collectionsProvider = FutureProvider<List<GameCollection>>((ref) async {
  ref.watch(libraryVersionProvider);
  try {
    return await AppServices.I.repo.listCollections();
  } catch (_) {
    return const [];
  }
});

final seriesListProvider =
    FutureProvider<List<({String name, int count})>>((ref) async {
  ref.watch(libraryVersionProvider);
  try {
    return await AppServices.I.repo.listSeries();
  } catch (_) {
    return const [];
  }
});

final filterPresetsProvider = FutureProvider<List<FilterPreset>>((ref) async {
  ref.watch(libraryVersionProvider);
  try {
    return await AppServices.I.repo.listFilterPresets();
  } catch (_) {
    return const [];
  }
});

class GamesController extends AsyncNotifier<List<Game>> {
  @override
  Future<List<Game>> build() async {
    ref.watch(libraryVersionProvider);
    ref.watch(vocabularyRevisionProvider);
    final filter = ref.watch(libraryFilterProvider);
    final services = AppServices.I;
    return services.repo.listGames(
      query: filter.query,
      status: filter.status,
      tag: filter.tag,
      developer: filter.developer,
      source: filter.source,
      favorite: filter.favoriteOnly ? true : null,
      sort: filter.sort,
      excludeStatuses: filter.excludeStatuses,
      includeTags: filter.includeTags,
      excludeTags: filter.excludeTags,
      matchAllTags: filter.matchAllTags,
      collectionId: filter.collectionId,
      series: filter.series,
      releaseYearMin: filter.releaseYearMin,
      releaseYearMax: filter.releaseYearMax,
      ratingMin: filter.ratingMin,
      ratingMax: filter.ratingMax,
      hasReviewOnly: filter.hasReviewOnly,
      hasExePath: filter.hasExePath,
      secondarySort: filter.secondarySort,
      vocabulary: services.vocabulary,
    );
  }

  void refresh() => ref.read(libraryVersionProvider.notifier).state++;
}

final gamesProvider =
    AsyncNotifierProvider<GamesController, List<Game>>(GamesController.new);

/// 全量库作品（不受游戏库筛选/搜索条件影响，供全局标题栏搜索、主页待玩清单与统计计数使用）。
final allGamesProvider = FutureProvider<List<Game>>((ref) async {
  ref.watch(libraryVersionProvider);
  try {
    final services = AppServices.I;
    if (services.ready) {
      return await services.repo.listGames(sort: GameSort.addedDesc);
    }
  } catch (_) {}
  return ref.watch(gamesProvider.future);
});

/// 库变更后调用：触发所有依赖页刷新。
void bumpLibrary(WidgetRef ref) =>
    ref.read(libraryVersionProvider.notifier).state++;

/// 筛选栏数据：全部标签/开发商/已用来源。
final allTagsProvider = FutureProvider<List<TagItem>>((ref) async {
  ref.watch(libraryVersionProvider);
  return AppServices.I.repo.allTags();
});

/// 跳转到游戏库并应用筛选（详情页点开发商/标签时调用）。
void jumpToLibraryFiltered(
  WidgetRef ref, {
  String? developer,
  String? tag,
  String? source,
}) {
  final f = ref.read(libraryFilterProvider);
  f
    ..developer = (developer != null && developer.isNotEmpty) ? developer : null
    ..tag = tag
    ..source = source
    ..status = null
    ..favoriteOnly = false;
  ref.read(tabIndexProvider.notifier).state = Tabs.library;
  // 跳过来是为了按开发商/标签筛选 → 自动展开筛选栏
  if (developer != null || tag != null || source != null) {
    ref.read(librarySidebarProvider.notifier).state = true;
  }
  applyLibraryFilter(ref);
}

/// 跨页打开「入库」标签页时的预填参数（由游戏库「添加游戏」或拖拽入库写入）。
class PendingAddGameRequest {
  final String query;
  final String? dropPath;

  const PendingAddGameRequest({
    this.query = '',
    this.dropPath,
  });
}

/// 一次性入库预填信号：[AddGamePage] 消费后立即清空。
final pendingAddGameProvider =
    StateProvider<PendingAddGameRequest?>((ref) => null);

/// 统一跳转到「入库」标签页（[Tabs.add]），可选携带预填关键词或拖入路径。
void openAddGameTab(
  WidgetRef ref, {
  String initialQuery = '',
  String? initialDropPath,
}) {
  final q = initialQuery.trim();
  final dp = initialDropPath?.trim() ?? '';
  if (q.isNotEmpty || dp.isNotEmpty) {
    ref.read(pendingAddGameProvider.notifier).state = PendingAddGameRequest(
      query: q,
      dropPath: dp.isEmpty ? null : dp,
    );
  }
  ref.read(tabIndexProvider.notifier).state = Tabs.add;
}

final developersProvider = FutureProvider<List<String>>((ref) async {
  ref.watch(libraryVersionProvider);
  return AppServices.I.repo.developers();
});

final usedSourcesProvider = FutureProvider<List<String>>((ref) async {
  ref.watch(libraryVersionProvider);
  return AppServices.I.repo.usedSources();
});

/// 已评分游戏（**不受游戏库筛选影响**，统计页评分墙专用）。
final ratedGamesProvider = FutureProvider<List<Game>>((ref) async {
  ref.watch(libraryVersionProvider);
  final all = await AppServices.I.repo.listGames(sort: GameSort.userRatingDesc);
  return all.where((g) => g.userRating > 0).toList();
});

/// 各游戏的最佳平台评分（卡片角标用，一次查询供全网格共享）。
final platformRatingsProvider = FutureProvider<Map<int, double>>((ref) async {
  ref.watch(libraryVersionProvider);
  return AppServices.I.repo.bestPlatformRatings();
});

/// 游玩路径版本号（截图采集、笔记增删改时自增触发局部刷新）。
final playPathVersionProvider = StateProvider<int>((ref) => 0);

/// 某部游戏的游玩路径节点列表（时间倒序）。
final playPathProvider =
    FutureProvider.family<List<PlayPathNode>, int>((ref, gameId) async {
  ref.watch(playPathVersionProvider);
  ref.watch(libraryVersionProvider);
  return AppServices.I.repo.playPathOf(gameId);
});

// ---------- 单个游戏 ----------

final gameProvider = FutureProvider.family<Game?, int>((ref, id) async {
  ref.watch(libraryVersionProvider);
  return AppServices.I.repo.getGame(id);
});

final gameSourcesProvider = FutureProvider.family<List<SourceRecord>, int>(
    (ref, id) async => AppServices.I.repo.sourcesOf(id));

final gameTagsProvider = FutureProvider.family<List<TagItem>, int>(
    (ref, id) async => AppServices.I.repo.tagsOf(id));

// ---------- 主页 ----------

class HomeData {
  final AggStats week;
  final AggStats month;
  final AggStats all;
  final List<Game> recentGames;
  final List<ActivityItem> activity;
  final int gameCount;
  HomeData({
    required this.week,
    required this.month,
    required this.all,
    required this.recentGames,
    required this.activity,
    required this.gameCount,
  });
}

final homeDataProvider = FutureProvider<HomeData>((ref) async {
  ref.watch(libraryVersionProvider);
  final repo = AppServices.I.repo;
  final (totals, activity, count, recent) = await (
    repo.homeTotals(),
    repo.recentActivity(limit: 40),
    repo.gameCount(),
    repo.recentForHome(),
  ).wait;
  return HomeData(
    week: totals.week,
    month: totals.month,
    all: totals.all,
    recentGames: recent,
    activity: activity,
    gameCount: count,
  );
});

// ---------- 统计 ----------

final statsProvider =
    FutureProvider.family<AggStats, StatsPeriod>((ref, period) async {
  ref.watch(libraryVersionProvider);
  return AppServices.I.repo.stats(period: period);
});

final tagCloudProvider =
    FutureProvider.family<List<TagItem>, StatsPeriod>((ref, period) async {
  ref.watch(libraryVersionProvider);
  return AppServices.I.repo.tagCloud(period: period);
});

// ---------- 游玩监控 ----------

/// 当前正在跟踪的游戏（详情页/主页 Hero 显示"游戏中"）。
final trackingGameProvider = StateProvider<int?>((ref) => null);
