import 'dart:io';
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants.dart';
import '../../core/media_paths.dart';
import '../../core/utils.dart';
import '../../data/models.dart';
import '../../providers.dart';
import '../../services/game_launch_service.dart';
import '../../services/magpie_service.dart';
import '../../services/plugin_system.dart';
import '../../services/save_backup.dart';
import '../../services/shortcut_service.dart';
import '../add/scrape_search_dialog.dart';
import '../fluent/fluent_chrome.dart';
import '../fluent/fluent_dialogs.dart';
import '../fluent/fluent_icons.dart';
import '../fluent/fluent_motion.dart';
import '../fluent/fluent_notices.dart';
import '../fluent/fluent_surfaces.dart';
import '../fluent/fluent_theme.dart';
import '../library/game_actions.dart';
import '../shell/tabs.dart';
import '../widgets/save_dir_picker_dialog.dart';
import 'edit_dialog.dart';
import 'game_storage_assist_dialogs.dart';
import 'launch_profile_dialog.dart';
import 'play_path_tab.dart';
import 'rate_dialog.dart';
import 'save_backup_dialog.dart';

final Map<int, List<DailyPoint>> _dailyTrendCache = {};
final ValueNotifier<int> _dailyTrendEpoch = ValueNotifier<int>(0);

/// 使 [gameId] 的 30 天游玩趋势缓存失效，供会话结束后即时刷新详情图表。
void invalidateDailyTrend(int gameId) {
  _dailyTrendCache.remove(gameId);
  _dailyTrendEpoch.value++;
}

String? _safeResolveMedia(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return trimmed;
  }
  try {
    return MediaPaths.instance.resolveStored(trimmed);
  } catch (_) {
    return trimmed;
  }
}

bool _canOpenMediaLightbox(String? resolved) {
  if (resolved == null || resolved.isEmpty) return false;
  if (resolved.startsWith('http://') || resolved.startsWith('https://')) {
    return true;
  }
  try {
    return File(resolved).existsSync();
  } catch (_) {
    return false;
  }
}

/// Fluent 2 作品详情页：含无边框标题栏、渐变融合背板、Split 启动按钮、
/// 左对齐 Pivot 标签页、游玩路径时间线、档案标签与会话存档统计。
class GameDetailPage extends ConsumerStatefulWidget {
  const GameDetailPage({
    super.key,
    required this.gameId,
    this.initial,
    this.scrollToPlayPath = false,
    this.enableWindowHooks,
  });

  final int gameId;
  final Game? initial;
  final bool scrollToPlayPath;
  final bool? enableWindowHooks;

  @override
  ConsumerState<GameDetailPage> createState() => _GameDetailPageState();
}

class _GameDetailPageState extends ConsumerState<GameDetailPage> {
  final _scrollCtrl = ScrollController();
  final _tabBarKey = GlobalKey();
  final _statusFlyoutCtrl = FlyoutController();
  int _tabIndex = 0;
  int _backupReloadEpoch = 0;
  bool _disableTopmost = false;
  bool _magpieEnabled = false;
  String _magpiePresetId = '';
  MagpieUpscalerService? _boundMagpie;

  void _onMagpieStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _boundMagpie = tryAppServices()?.magpie;
    _boundMagpie?.stateNotifier.addListener(_onMagpieStateChanged);
    _loadPerGameLaunchOptions();
    if (widget.scrollToPlayPath) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final ctx = _tabBarKey.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            duration: FluentMotion.standard,
            curve: FluentMotion.enterCurve,
          );
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant GameDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.gameId != widget.gameId) {
      _loadPerGameLaunchOptions();
    }
  }

  Future<void> _loadPerGameLaunchOptions() async {
    final services = tryAppServices();
    if (services == null) return;
    final disableTopmost =
        await services.settings.disableTopmostForGame(widget.gameId);
    final magpieEnabled =
        await services.settings.magpieEnabledForGame(widget.gameId);
    final magpiePresetId =
        await services.settings.magpiePresetForGame(widget.gameId);
    if (!mounted) return;
    if (_disableTopmost != disableTopmost ||
        _magpieEnabled != magpieEnabled ||
        _magpiePresetId != magpiePresetId) {
      setState(() {
        _disableTopmost = disableTopmost;
        _magpieEnabled = magpieEnabled;
        _magpiePresetId = magpiePresetId;
      });
    }
  }

  @override
  void dispose() {
    _boundMagpie?.stateNotifier.removeListener(_onMagpieStateChanged);
    _scrollCtrl.dispose();
    _statusFlyoutCtrl.dispose();
    super.dispose();
  }

  bool get _windowHooksEnabled =>
      widget.enableWindowHooks ?? (tryAppServices() != null);

  bool _isEditingText() {
    final focus = FocusManager.instance.primaryFocus;
    final ctx = focus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  Widget build(BuildContext context) {
    return ensureFluentScope(
      context,
      CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
              _navigateBackToLibrary,
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (!_isEditingText()) {
              _navigateBackToLibrary();
            }
          },
        },
        child: Focus(
          autofocus: true,
          child: Builder(builder: _buildFluentContent),
        ),
      ),
    );
  }

  Widget _buildFluentContent(BuildContext context) {
    final theme = FluentTheme.of(context);
    final accent = theme.accentInk;
    final disableAnim = fluentAnimationsDisabled(context);

    final gameAsync = ref.watch(gameProvider(widget.gameId));
    final game = gameAsync.valueOrNull ?? widget.initial;
    final sources =
        ref.watch(gameSourcesProvider(widget.gameId)).valueOrNull ?? const [];
    final tags =
        ref.watch(gameTagsProvider(widget.gameId)).valueOrNull ?? const [];
    final nodesCount =
        ref.watch(playPathProvider(widget.gameId)).valueOrNull?.length;
    final trackingId = ref.watch(trackingGameProvider);
    final isTracking = trackingId != null && trackingId == widget.gameId;
    final blurSigma = ref.watch(detailBgBlurProvider);
    final nsfwMode = ref.watch(nsfwModeProvider);

    Widget buildSubpageFrame({
      required Widget child,
      String titleText = '作品详情',
      Game? loadedGame,
      bool showFavorite = false,
    }) {
      return ScaffoldPage(
        padding: EdgeInsets.zero,
        content: Column(
          children: [
            FluentSubpageTitleBar(
              enableWindowHooks: _windowHooksEnabled,
              onBack: _navigateBackToLibrary,
              breadcrumb: BreadcrumbBar<String>(
                items: [
                  const BreadcrumbItem<String>(
                    label: Text('游戏库'),
                    value: 'library',
                  ),
                  BreadcrumbItem<String>(
                    label: Text(
                      loadedGame?.displayName ?? titleText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    value: 'current',
                  ),
                ],
                onItemPressed: (item) {
                  if (item.value == 'library') {
                    _navigateBackToLibrary();
                  }
                },
              ),
              trailing: [
                if (isTracking)
                  FluentBadge(
                    icon: FluentIcons.play_16_filled,
                    text: '游玩计时中',
                    foreground: theme.onAccentInk,
                    background: accent,
                  ),
                if (isTracking && (_boundMagpie?.isScaling == true)) ...[
                  const SizedBox(width: 6),
                  FluentBadge(
                    icon: FluentIcons.sparkle_16_regular,
                    text: 'Magpie 超分中',
                    foreground: theme.accentInk,
                    background: theme.accentTint,
                  ),
                ],
                if (showFavorite && loadedGame != null) ...[
                  const SizedBox(width: 6),
                  FluentFavoriteButton(
                    favorite: loadedGame.isFavorite,
                    chipStyle: false,
                    tooltip: loadedGame.isFavorite ? '取消收藏' : '加入收藏',
                    onTap: () => _toggleFavorite(loadedGame),
                  ),
                ],
              ],
            ),
            Expanded(child: child),
          ],
        ),
      );
    }

    if (game == null) {
      if (gameAsync.isLoading) {
        return buildSubpageFrame(
          titleText: '加载中…',
          child: const Center(
            child: FluentArchivalLoader(size: 24, label: '正在加载作品档案…'),
          ),
        );
      }
      return buildSubpageFrame(
        titleText: '未找到作品',
        child: Center(
          child: FluentEmptyState(
            icon: FluentIcons.games_24_regular,
            title: '未找到该作品',
            message: '游戏可能已移出游戏库或尚未加载。',
            action: FilledButton(
              onPressed: _navigateBackToLibrary,
              child: const Text('返回游戏库'),
            ),
          ),
        ),
      );
    }

    final maskBackdrop = game.nsfw && nsfwMode != 'show';

    return buildSubpageFrame(
      loadedGame: game,
      showFavorite: true,
      child: Stack(
        children: [
          Positioned.fill(
            child: _DetailBackdrop(
              rawBg: game.backgroundUrl.isNotEmpty
                  ? game.backgroundUrl
                  : game.coverPath,
              blurSigma: blurSigma,
              accent: accent,
              nsfwMasked: maskBackdrop,
            ),
          ),
          Positioned.fill(
            child: SingleChildScrollView(
              controller: _scrollCtrl,
              padding: const EdgeInsets.fromLTRB(24, 18, 24, 32),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1180),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildHero(
                        context,
                        theme,
                        accent,
                        game,
                        sources,
                        isTracking,
                      ).fluentEntrance(index: 0, disable: disableAnim),
                      const SizedBox(height: 18),
                      Align(
                        key: _tabBarKey,
                        alignment: Alignment.centerLeft,
                        child: _DetailPivotTabs(
                          index: _tabIndex,
                          playPathCount: nodesCount,
                          onChanged: (i) => setState(() => _tabIndex = i),
                        ),
                      ).fluentEntrance(index: 1, disable: disableAnim),
                      const SizedBox(height: 16),
                      _LazyDetailTabBody(
                        index: _tabIndex,
                        playPathBuilder: () => PlayPathTab(game: game),
                        archiveBuilder: () => _ArchiveAndTagsTab(
                          game: game,
                          sources: sources,
                          tags: tags,
                          onEdit: () => showEditGameDialog(context, ref, game),
                          onScrape: () =>
                              showScrapeSearchDialog(context, ref, game),
                          onFilterDeveloper: (dev) =>
                              _filterLibrary(developer: dev),
                          onFilterTag: (tag) => _filterLibrary(tag: tag),
                          onFilterSource: (src) =>
                              _filterLibrary(source: src),
                        ),
                        sessionsBuilder: () => _SessionsAndSavesTab(
                          game: game,
                          reloadEpoch: _backupReloadEpoch,
                          onEditSaveDir: () => _pickSaveDir(game),
                          onOpenBackups: () async {
                            await showSaveBackupDialog(context, ref, game);
                            if (mounted) {
                              setState(() => _backupReloadEpoch++);
                            }
                          },
                          onSessionsChanged: () {
                            if (game.id != null) {
                              invalidateDailyTrend(game.id!);
                              ref.invalidate(gameProvider(game.id!));
                            }
                            bumpLibrary(ref);
                            tryAppServices()?.dav.schedule();
                            if (mounted) {
                              setState(() => _backupReloadEpoch++);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _navigateBackToLibrary() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      ref.read(tabIndexProvider.notifier).state = Tabs.library;
    }
  }

  void _filterLibrary({String? developer, String? tag, String? source}) {
    jumpToLibraryFiltered(
      ref,
      developer: developer,
      tag: tag,
      source: source,
    );
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _pickSaveDir(Game game) async {
    final picked = await showSaveDirPickerDialog(context, game);
    if (!mounted || picked == null || picked.isEmpty) return;
    game.savePath = picked;
    await tryAppServices()?.repo.updateGame(game);
    if (!mounted) return;
    if (game.id != null) ref.invalidate(gameProvider(game.id!));
    bumpLibrary(ref);
    setState(() => _backupReloadEpoch++);
    showNotice('已更新存档目录');
  }

  Future<void> _toggleFavorite(Game game) async {
    await toggleGameFavorite(ref, game);
    if (!mounted) return;
    if (game.id != null) ref.invalidate(gameProvider(game.id!));
  }

  Widget _buildHero(
    BuildContext context,
    FluentThemeData theme,
    Color accent,
    Game game,
    List<SourceRecord> sources,
    bool isTracking,
  ) {
    final coverResolved = _safeResolveMedia(game.coverPath);
    final canOpenCover = _canOpenMediaLightbox(coverResolved);
    final hasExe = game.exePath.trim().isNotEmpty;
    final remoteRating = _bestRemoteRating(sources);
    final displayScore = game.userRating > 0
        ? game.userRating
        : (remoteRating > 0 ? remoteRating : 0.0);

    Widget buildCover() {
      final cover = FluentCoverImage(
        pathOrUrl: game.coverPath,
        nsfw: game.nsfw,
        width: 158,
        height: 226,
        radius: 10,
      );
      if (!canOpenCover) return cover;
      return Tooltip(
        message: '查看大图',
        child: Semantics(
          button: true,
          label: '查看「${game.displayName}」封面大图',
          child: HoverButton(
            cursor: SystemMouseCursors.click,
            onPressed: () => showFluentLightboxDialog(
              context,
              pathOrUrl: coverResolved!,
              title: game.displayName,
            ),
            builder: (context, states) => FocusBorder(
              focused: states.isFocused,
              renderOutside: false,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: states.isHovered
                        ? accent.withValues(alpha: 0.72)
                        : Colors.transparent,
                  ),
                ),
                child: cover,
              ),
            ),
          ),
        ),
      );
    }

    Widget buildInfoColumn() {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SelectableText(
            game.displayName,
            style: theme.typography.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
              height: 1.18,
            ),
          ),
          if (game.nameCn.isNotEmpty && game.name != game.displayName) ...[
            const SizedBox(height: 4),
            SelectableText(
              game.name,
              style: theme.typography.body?.copyWith(
                color: theme.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: 12),
          // 强制约定：R18 徽章严格位于评分徽章之前
          FluentR18ScoreRow(
            nsfw: game.nsfw,
            scoreText:
                displayScore > 0 ? displayScore.toStringAsFixed(1) : null,
            trailing: [
              FlyoutTarget(
                controller: _statusFlyoutCtrl,
                child: Tooltip(
                  message: '点击切换游玩状态',
                  child: Semantics(
                    button: true,
                    label: '当前游玩状态：${game.playStatus.label}，点击更改',
                    child: HoverButton(
                      cursor: SystemMouseCursors.click,
                      onPressed: () => _openStatusMenu(game),
                      builder: (context, states) => FocusBorder(
                        focused: states.isFocused,
                        renderOutside: false,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            FluentStatusPill(status: game.playStatus),
                            const SizedBox(width: 2),
                            Icon(
                              FluentIcons.chevron_down_16_regular,
                              size: 12,
                              color: states.isHovered
                                  ? accent
                                  : theme.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (game.developer.isNotEmpty)
                FluentBadge(
                  icon: FluentIcons.building_16_regular,
                  text: game.developer,
                  tooltip: '在游戏库中筛选「${game.developer}」',
                  onTap: () => _filterLibrary(developer: game.developer),
                ),
              if (game.releaseDate.isNotEmpty)
                FluentBadge(
                  icon: FluentIcons.calendar_16_regular,
                  text: game.releaseDate,
                ),
              FluentBadge(
                icon: FluentIcons.clock_16_regular,
                text: game.totalSeconds > 0
                    ? fmtDuration(game.totalSeconds)
                    : '尚未游玩',
              ),
            ],
          ),
          const SizedBox(height: 14),
          const Divider(),
          const SizedBox(height: 10),
          Row(
            children: [
              isTracking
                  ? FluentArchivalButton(
                      variant: FluentArchivalButtonVariant.destructive,
                      icon: FluentIcons.stop_16_filled,
                      onPressed: () => stopActiveGameSession(ref),
                      child: const Text('停止计时'),
                    )
                  : FluentArchivalButton(
                      variant: FluentArchivalButtonVariant.primary,
                      icon: FluentIcons.play_16_filled,
                      tooltip:
                          hasExe ? '启动游戏并计时' : '请先设置启动程序',
                      onPressed: () {
                        if (!hasExe) {
                          showEditGameDialog(context, ref, game);
                          return;
                        }
                        GameLaunchService.launchAndTrack(
                          game,
                          ref,
                          context: context,
                        );
                      },
                      child: Text(hasExe ? '启动游戏' : '配置启动程序'),
                    ),
              const SizedBox(width: 8),
              Expanded(
                child: CommandBar(
                  overflowBehavior: CommandBarOverflowBehavior.dynamicOverflow,
                  primaryItems: [
                    CommandBarButton(
                      icon: const Icon(FluentIcons.edit_16_regular),
                      label: const Text('编辑信息'),
                      onPressed: () => showEditGameDialog(context, ref, game),
                    ),
                    CommandBarButton(
                      icon: const Icon(FluentIcons.star_16_regular),
                      label: const Text('评分'),
                      onPressed: () => showRateGameDialog(
                        context,
                        ref,
                        game,
                        sources: sources,
                      ),
                    ),
                    CommandBarButton(
                      icon: const Icon(FluentIcons.archive_16_regular),
                      label: const Text('存档备份'),
                      onPressed: () async {
                        await showSaveBackupDialog(context, ref, game);
                        if (mounted) setState(() => _backupReloadEpoch++);
                      },
                    ),
                    CommandBarButton(
                      icon: const Icon(
                        FluentIcons.compass_northwest_16_regular,
                      ),
                      label: const Text('探索百科'),
                      onPressed: () => openGameExploreForGame(context, game),
                    ),
                  ],
                  secondaryItems: [
                    CommandBarButton(
                      closeAfterClick: false,
                      icon: const Icon(FluentIcons.translate_16_regular),
                      label: const Text(
                        'LE 转区启动',
                        key: ValueKey('detail_le_toggle_item'),
                      ),
                      trailing: IgnorePointer(
                        child: ToggleSwitch(
                          key: const ValueKey('detail_le_toggle_switch'),
                          checked: game.useLocaleEmulator,
                          onChanged: (_) {},
                        ),
                      ),
                      onPressed: () => _toggleLocaleEmulatorMode(game),
                    ),
                    CommandBarButton(
                      closeAfterClick: false,
                      icon: const Icon(FluentIcons.pin_off_16_regular),
                      label: const Text(
                        '取消游戏置顶',
                        key: ValueKey('detail_untopmost_toggle_item'),
                      ),
                      trailing: IgnorePointer(
                        child: ToggleSwitch(
                          key: const ValueKey('detail_untopmost_toggle_switch'),
                          checked: _disableTopmost,
                          onChanged: (_) {},
                        ),
                      ),
                      onPressed: () => _toggleDisableTopmost(game),
                    ),
                    CommandBarButton(
                      closeAfterClick: false,
                      icon: const Icon(FluentIcons.sparkle_16_regular),
                      label: const Text(
                        'Magpie 超分',
                        key: ValueKey('detail_magpie_toggle_item'),
                      ),
                      trailing: IgnorePointer(
                        child: ToggleSwitch(
                          key: const ValueKey('detail_magpie_toggle_switch'),
                          checked: _magpieEnabled,
                          onChanged: (_) {},
                        ),
                      ),
                      onPressed: () => _toggleMagpieMode(game),
                    ),
                    CommandBarButton(
                      closeAfterClick: true,
                      icon: const Icon(FluentIcons.wand_16_regular),
                      label: Text(
                        _currentMagpiePresetLabel(),
                        key: const ValueKey('detail_magpie_preset_item'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: () => _pickMagpiePreset(game),
                    ),
                    if (isTracking)
                      CommandBarButton(
                        closeAfterClick: true,
                        icon: Icon(
                          (_boundMagpie?.isScaling == true)
                              ? FluentIcons.stop_16_regular
                              : FluentIcons.maximize_16_regular,
                        ),
                        label: Text(
                          (_boundMagpie?.isScaling == true)
                              ? '停止超分'
                              : '立即超分',
                          key: const ValueKey('detail_magpie_live_toggle_item'),
                        ),
                        onPressed: () =>
                            _boundMagpie?.toggleScalingForActiveGame(),
                      ),
                    const CommandBarSeparator(),
                    CommandBarButton(
                      closeAfterClick: true,
                      icon: const Icon(FluentIcons.settings_16_regular),
                      label: const Text('启动参数与进程设置'),
                      onPressed: () => showLaunchProfileDialog(context, game),
                    ),
                    CommandBarButton(
                      closeAfterClick: true,
                      icon: const Icon(FluentIcons.link_16_regular),
                      label: const Text('创建桌面快捷方式'),
                      onPressed: () async {
                        try {
                          final lnk =
                              await ShortcutService.createDesktopShortcut(game);
                          showNotice('已创建桌面快捷方式：$lnk');
                        } catch (e) {
                          showNotice('创建桌面快捷方式失败：$e', error: true);
                        }
                      },
                    ),
                    CommandBarButton(
                      closeAfterClick: true,
                      icon: const Icon(FluentIcons.folder_swap_16_regular),
                      label: const Text('安全搬家 / 迁移目录'),
                      onPressed: () => showMoveGameDialog(context, ref, game),
                    ),
                    CommandBarButton(
                      closeAfterClick: true,
                      icon: const Icon(FluentIcons.archive_16_regular),
                      label: const Text('封存 / 恢复归档'),
                      onPressed: () =>
                          showArchiveGameDialog(context, ref, game),
                    ),
                    CommandBarButton(
                      closeAfterClick: true,
                      icon: const Icon(FluentIcons.window_16_regular),
                      label: const Text('窗口辅助与手柄映射'),
                      onPressed: () =>
                          showWindowAndGamepadAssistDialog(context, game),
                    ),
                    CommandBarButton(
                      closeAfterClick: false,
                      icon: const Icon(FluentIcons.search_16_regular),
                      label: const Text('重新刮削'),
                      onPressed: () => showScrapeSearchDialog(context, ref, game),
                    ),
                    CommandBarButton(
                      closeAfterClick: false,
                      icon: const Icon(FluentIcons.folder_open_16_regular),
                      label: const Text('打开目录'),
                      onPressed: (game.directory.trim().isEmpty && !hasExe)
                          ? null
                          : () => openGameDir(game),
                    ),
                    CommandBarButton(
                      closeAfterClick: false,
                      icon: Icon(
                        FluentIcons.delete_16_regular,
                        color: theme.dangerInk,
                      ),
                      label: Text(
                        '移出库',
                        style: TextStyle(color: theme.dangerInk),
                      ),
                      onPressed: () async {
                        final ok = await confirmDeleteGame(context, ref, game);
                        if (ok && context.mounted) {
                          _navigateBackToLibrary();
                        }
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      );
    }

    return FluentAcrylicPanel(
      radius: 12,
      padding: const EdgeInsets.all(20),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 620) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(child: buildCover()),
                const SizedBox(height: 16),
                buildInfoColumn(),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              buildCover(),
              const SizedBox(width: 20),
              Expanded(child: buildInfoColumn()),
            ],
          );
        },
      ),
    );
  }

  Future<void> _toggleLocaleEmulatorMode(Game game) async {
    final enable = !game.useLocaleEmulator;
    game.localeMode = enable ? 'japanese' : 'none';
    if (mounted) setState(() {});
    await tryAppServices()?.repo.updateGame(game);
    bumpLibrary(ref);
    if (game.id != null) {
      ref.invalidate(gameProvider(game.id!));
    }
    if (!enable) {
      showNotice('已关闭「${game.displayName}」的 LE 转区启动');
      return;
    }
    final services = tryAppServices();
    final lePlugin = services?.plugins.byId(kLocaleEmulatorPluginId);
    if (services != null && (lePlugin == null || !lePlugin.enabled)) {
      showNotice(
        '已开启 LE 转区启动，请先在「设置 → 插件与关于」安装并启用 Locale Emulator 插件',
        error: true,
      );
      return;
    }
    if (services != null) {
      final lePath = (lePlugin?.config['le_path'] ?? '').toString().trim();
      final bundled = lePlugin != null
          ? services.plugins.bundledLocaleEmulatorPath(lePlugin)
          : null;
      if (lePath.isEmpty && bundled == null) {
        showNotice(
          '已开启 LE 转区启动，请重新安装含内置运行时的 Locale Emulator 插件或手动配置 LEProc.exe 路径',
          error: true,
        );
        return;
      }
      if (lePath.isEmpty && bundled != null) {
        showNotice('已为「${game.displayName}」开启 LE 转区启动（使用插件内置运行库）');
        return;
      }
    }
    showNotice('已为「${game.displayName}」开启 LE 转区启动');
  }

  String _currentMagpiePresetLabel() {
    final services = tryAppServices();
    final catalog = services != null
        ? MagpiePresetCatalog.loadForPlugin(services.plugins)
        : MagpiePresetCatalog.kBuiltInFallbackPresets;
    if (_magpiePresetId.isEmpty) {
      final rt = services?.plugins.resolveMagpieRuntime();
      final defId =
          (rt?.config['default_preset'] ?? MagpiePresetCatalog.defaultPresetId)
              .toString();
      final defPreset =
          MagpiePresetCatalog.resolvePreset(catalog, preferredId: defId);
      return '超分档位：默认（${defPreset.title}）';
    }
    final picked = MagpiePresetCatalog.resolvePreset(
      catalog,
      preferredId: _magpiePresetId,
    );
    return '超分档位：${picked.title}';
  }

  Future<void> _toggleMagpieMode(Game game) async {
    final enable = !_magpieEnabled;
    if (mounted) setState(() => _magpieEnabled = enable);
    final services = tryAppServices();
    final gid = game.id ?? widget.gameId;
    if (services != null) {
      await services.settings.setMagpieEnabledForGame(gid, enable);
      services.magpie.updateSessionConfig(gameId: gid, autoScale: enable);
      if (!enable) {
        showNotice('已关闭「${game.displayName}」的 Magpie 超分');
        return;
      }
      final rt = services.plugins.resolveMagpieRuntime();
      if (!rt.installed || !rt.enabled) {
        showNotice(
          '已开启 Magpie 超分，请先在「设置 → 插件与关于」安装并启用 Magpie 无头超分引擎插件',
          error: true,
        );
        return;
      }
      if (!rt.runtimeReady) {
        showNotice(
          '已开启 Magpie 超分，但插件缺少无头核心 MagpieCoreHost.exe 或着色器，请重新安装完整包',
          error: true,
        );
        return;
      }
      if (services.tracker.trackedGameId == gid) {
        showNotice('已为「${game.displayName}」开启并触发 Magpie 超分');
        return;
      }
    }
    showNotice(
      enable
          ? '已为「${game.displayName}」开启 Magpie 超分（启动游戏后自动超分）'
          : '已关闭「${game.displayName}」的 Magpie 超分',
    );
  }

  Future<void> _pickMagpiePreset(Game game) async {
    final services = tryAppServices();
    final catalog = services != null
        ? MagpiePresetCatalog.loadForPlugin(services.plugins)
        : MagpiePresetCatalog.kBuiltInFallbackPresets;
    final rt = services?.plugins.resolveMagpieRuntime();
    final defId =
        (rt?.config['default_preset'] ?? MagpiePresetCatalog.defaultPresetId)
            .toString();
    final defPreset =
        MagpiePresetCatalog.resolvePreset(catalog, preferredId: defId);

    final grouped = <String, List<MagpiePreset>>{};
    for (final preset in catalog) {
      grouped.putIfAbsent(preset.group, () => <MagpiePreset>[]).add(preset);
    }

    final chosen = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        final theme = FluentTheme.of(ctx);
        Widget buildChoiceRow({
          required String id,
          required String title,
          required String subtitle,
          required bool selected,
        }) {
          return HoverButton(
            cursor: SystemMouseCursors.click,
            onPressed: () => Navigator.pop(ctx, id),
            builder: (context, states) => Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: selected
                    ? theme.accentTint
                    : (states.isHovered
                        ? theme.surfaceCardHover
                        : theme.surfaceCard),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: selected ? theme.accentInk : theme.surfaceStroke,
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: theme.typography.bodyStrong?.copyWith(
                            color: selected ? theme.accentInk : null,
                          ),
                        ),
                        if (subtitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            style: theme.typography.caption?.copyWith(
                              color: theme.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (selected)
                    Icon(
                      FluentIcons.checkmark_circle_16_regular,
                      size: 16,
                      color: theme.accentInk,
                    ),
                ],
              ),
            ),
          );
        }

        return ContentDialog(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 580),
          title: Row(
            children: [
              Icon(
                FluentIcons.sparkle_20_regular,
                size: 20,
                color: theme.accentInk,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '选择超分档位 — ${game.displayName}',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                buildChoiceRow(
                  id: '',
                  title: '跟随插件默认',
                  subtitle: '当前全局默认：${defPreset.title}',
                  selected: _magpiePresetId.isEmpty,
                ),
                for (final entry in grouped.entries) ...[
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6, left: 2),
                    child: Text(
                      entry.key,
                      style: theme.typography.caption?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: theme.textSecondary,
                      ),
                    ),
                  ),
                  for (final preset in entry.value)
                    buildChoiceRow(
                      id: preset.id,
                      title: preset.title,
                      subtitle: preset.subtitle,
                      selected: _magpiePresetId == preset.id,
                    ),
                ],
              ],
            ),
          ),
          actions: [
            Button(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );

    if (chosen == null || !mounted) return;
    setState(() => _magpiePresetId = chosen);
    final gid = game.id ?? widget.gameId;
    if (services != null) {
      await services.settings.setMagpiePresetForGame(gid, chosen);
      services.magpie.updateSessionConfig(
        gameId: gid,
        presetIdOverride: chosen,
      );
    }
    if (chosen.isEmpty) {
      showNotice('已将「${game.displayName}」的超分档位重置为跟随插件默认');
    } else {
      final preset =
          MagpiePresetCatalog.resolvePreset(catalog, preferredId: chosen);
      showNotice('已为「${game.displayName}」设置超分档位：${preset.title}');
    }
  }

  Future<void> _toggleDisableTopmost(Game game) async {
    final enable = !_disableTopmost;
    if (mounted) setState(() => _disableTopmost = enable);
    final services = tryAppServices();
    final gid = game.id ?? widget.gameId;
    if (services != null) {
      await services.settings.setDisableTopmostForGame(gid, enable);
      final keepGuard = await services.settings.keepDisableTopmost();
      final res = services.tracker.updateDisableTopmostForActiveGame(
        gid,
        enabled: enable,
        keepGuard: keepGuard,
      );
      if (!enable) {
        showNotice('已关闭「${game.displayName}」的取消游戏置顶');
        return;
      }
      if (services.tracker.trackedGameId == gid) {
        if (res.clearedWindows > 0) {
          showNotice('已取消「${game.displayName}」当前窗口置顶');
        } else {
          showNotice('已为「${game.displayName}」开启取消游戏置顶');
        }
        return;
      }
    }
    showNotice(
      enable
          ? '已为「${game.displayName}」开启取消游戏置顶（下次启动生效）'
          : '已关闭「${game.displayName}」的取消游戏置顶',
    );
  }

  void _openStatusMenu(Game game) {
    _statusFlyoutCtrl.showFlyout<void>(
      barrierDismissible: true,
      dismissWithEsc: true,
      dismissOnPointerMoveAway: false,
      builder: (flyoutCtx) => ensureFluentTheme(
        flyoutCtx,
        MenuFlyout(
          items: [
            for (final status in PlayStatus.values)
              RadioMenuFlyoutItem<PlayStatus>(
                text: Text(status.label),
                value: status,
                groupValue: game.playStatus,
                onChanged: (_) async {
                  // MenuFlyoutItem 默认自带 closeAfterClick，切勿再次手动 pop 误关详情页。
                  await updateGamePlayStatus(ref, game, status);
                  if (!mounted) return;
                  if (game.id != null) ref.invalidate(gameProvider(game.id!));
                },
              ),
          ],
        ),
      ),
    );
  }

  static double _bestRemoteRating(List<SourceRecord> sources) {
    var best = 0.0;
    for (final s in sources) {
      if (s.rating > best) best = s.rating;
    }
    return best;
  }
}

class _DetailBackdrop extends StatefulWidget {
  const _DetailBackdrop({
    required this.rawBg,
    required this.blurSigma,
    required this.accent,
    this.nsfwMasked = false,
  });

  final String rawBg;
  final double blurSigma;
  final Color accent;
  final bool nsfwMasked;

  @override
  State<_DetailBackdrop> createState() => _DetailBackdropState();
}

class _DetailBackdropState extends State<_DetailBackdrop> {
  String? _resolved;
  bool _isUrl = false;
  bool _fileExists = false;

  @override
  void initState() {
    super.initState();
    _syncSource();
  }

  @override
  void didUpdateWidget(covariant _DetailBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rawBg != widget.rawBg ||
        oldWidget.nsfwMasked != widget.nsfwMasked) {
      _syncSource();
    }
  }

  void _syncSource() {
    if (widget.nsfwMasked) {
      _resolved = null;
      _isUrl = false;
      _fileExists = false;
      return;
    }
    final r = _safeResolveMedia(widget.rawBg);
    _resolved = r;
    if (r == null) {
      _isUrl = false;
      _fileExists = false;
      return;
    }
    _isUrl = r.startsWith('http://') || r.startsWith('https://');
    _fileExists = !_isUrl && File(r).existsSync();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final isDark = theme.isDark;
    final disableAnim = fluentAnimationsDisabled(context);

    Widget? bgImage;
    if (!widget.nsfwMasked && _resolved != null) {
      if (_isUrl) {
        bgImage = CachedNetworkImage(
          imageUrl: _resolved!,
          fit: BoxFit.cover,
          memCacheWidth: 640,
          filterQuality: FilterQuality.low,
          errorWidget: (_, __, ___) => const SizedBox.shrink(),
        );
      } else if (_fileExists) {
        bgImage = Image.file(
          File(_resolved!),
          fit: BoxFit.cover,
          cacheWidth: 640,
          filterQuality: FilterQuality.low,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        );
      }
    }

    final applyBlur =
        !disableAnim && widget.blurSigma > 0.1;

    return Stack(
      fit: StackFit.expand,
      children: [
        if (bgImage != null)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 460,
            // 垂直透明度渐隐遮罩：在 Mica / Acrylic 透明底衬下无任何硬横切缝
            child: RepaintBoundary(
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (bounds) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.white,
                    Colors.white,
                    Colors.transparent,
                  ],
                  stops: [0.0, 0.42, 1.0],
                ).createShader(bounds),
                child: ClipRect(
                  child: applyBlur
                      ? ImageFiltered(
                          imageFilter: ImageFilter.blur(
                            sigmaX: widget.blurSigma,
                            sigmaY: widget.blurSigma,
                          ),
                          child: Opacity(
                            opacity: isDark ? 0.30 : 0.22,
                            child: bgImage,
                          ),
                        )
                      : Opacity(
                          opacity: isDark ? 0.26 : 0.18,
                          child: bgImage,
                        ),
                ),
              ),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: 360,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  widget.accent.withValues(alpha: isDark ? 0.10 : 0.06),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DetailPivotTabs extends StatelessWidget {
  const _DetailPivotTabs({
    required this.index,
    required this.onChanged,
    this.playPathCount,
  });

  final int index;
  final int? playPathCount;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final accent = theme.accentInk;
    final disableAnim = fluentAnimationsDisabled(context);

    final tabs = [
      (0, '游玩路径', FluentIcons.timeline_20_regular, playPathCount),
      (1, '资料与标签', FluentIcons.document_16_regular, null),
      (2, '记录与存档', FluentIcons.history_16_regular, null),
    ];

    return CampfireSlidingPillTrack(
      selectedIndex: index,
      outerRadius: 8,
      pillRadius: 6,
      children: [
        for (final t in tabs)
          Semantics(
            button: true,
            selected: index == t.$1,
            label: t.$2,
            child: HoverButton(
              cursor: SystemMouseCursors.click,
              onPressed: () => onChanged(t.$1),
              builder: (context, states) {
                final active = index == t.$1;
                final bg = active
                    ? Colors.transparent
                    : states.isPressed
                        ? theme.subtlePressed
                        : states.isHovered
                            ? theme.subtleHover
                            : Colors.transparent;
                return FocusBorder(
                  focused: states.isFocused,
                  renderOutside: false,
                  child: AnimatedContainer(
                    duration: disableAnim ? Duration.zero : FluentMotion.fast,
                    curve: FluentMotion.softCurve,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.transparent),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          t.$3,
                          size: 15,
                          color: active ? accent : theme.textSecondary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          t.$2,
                          style: theme.typography.body?.copyWith(
                            fontWeight:
                                active ? FontWeight.w600 : FontWeight.w500,
                            color: active
                                ? theme.textPrimary
                                : theme.textSecondary,
                          ),
                        ),
                        if (t.$4 != null && t.$4! > 0) ...[
                          const SizedBox(width: 6),
                          Text(
                            '${t.$4}',
                            style: theme.typography.caption?.copyWith(
                              color: active ? accent : theme.textTertiary,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _LazyDetailTabBody extends StatefulWidget {
  final int index;
  final Widget Function() playPathBuilder;
  final Widget Function() archiveBuilder;
  final Widget Function() sessionsBuilder;

  const _LazyDetailTabBody({
    required this.index,
    required this.playPathBuilder,
    required this.archiveBuilder,
    required this.sessionsBuilder,
  });

  @override
  State<_LazyDetailTabBody> createState() => _LazyDetailTabBodyState();
}

class _LazyDetailTabBodyState extends State<_LazyDetailTabBody> {
  final Set<int> _mounted = {0};

  @override
  void didUpdateWidget(covariant _LazyDetailTabBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    _mounted.add(widget.index);
  }

  @override
  Widget build(BuildContext context) {
    return CampfireSwitchPane(
      currentIndex: widget.index,
      count: 3,
      isMounted: _mounted.contains,
      slideDistance: 24.0,
      useStackExpand: false,
      childBuilder: (i) => switch (i) {
        0 => widget.playPathBuilder(),
        1 => widget.archiveBuilder(),
        _ => widget.sessionsBuilder(),
      },
    );
  }
}

class _ArchiveAndTagsTab extends StatelessWidget {
  const _ArchiveAndTagsTab({
    required this.game,
    required this.sources,
    required this.tags,
    required this.onEdit,
    required this.onScrape,
    required this.onFilterDeveloper,
    required this.onFilterTag,
    required this.onFilterSource,
  });

  final Game game;
  final List<SourceRecord> sources;
  final List<TagItem> tags;
  final VoidCallback onEdit;
  final VoidCallback onScrape;
  final ValueChanged<String> onFilterDeveloper;
  final ValueChanged<String> onFilterTag;
  final ValueChanged<String> onFilterSource;

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final res = theme.resources;
    final accent = theme.accentInk;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (game.userReview.trim().isNotEmpty) ...[
          FluentSurfaceCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(FluentIcons.star_16_filled, size: 15, color: accent),
                    const SizedBox(width: 8),
                    Text('我的短评', style: theme.typography.bodyStrong),
                    const Spacer(),
                    if (game.userRating > 0)
                      Text(
                        '${game.userRating.toStringAsFixed(1)} / 10',
                        style: theme.typography.bodyStrong?.copyWith(
                          color: accent,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                SelectableText(
                  game.userReview,
                  style: theme.typography.body?.copyWith(height: 1.55),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
        FluentSurfaceCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    FluentIcons.document_16_regular,
                    size: 16,
                    color: accent,
                  ),
                  const SizedBox(width: 8),
                  Text('作品简介', style: theme.typography.bodyStrong),
                  const Spacer(),
                  if (game.summary.trim().isEmpty)
                    HyperlinkButton(
                      onPressed: onEdit,
                      child: const Text('去补充'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              SelectableText(
                game.summary.trim().isNotEmpty ? game.summary : '暂无作品简介',
                style: theme.typography.body?.copyWith(
                  height: 1.6,
                  color: game.summary.trim().isEmpty
                      ? theme.textSecondary
                      : null,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        FluentSurfaceCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(FluentIcons.info_16_regular, size: 16, color: accent),
                  const SizedBox(width: 8),
                  Text('游戏信息', style: theme.typography.bodyStrong),
                ],
              ),
              const SizedBox(height: 12),
              _MetaRow(label: '原名', value: game.name),
              if (game.nameCn.isNotEmpty)
                _MetaRow(label: '中文译名', value: game.nameCn),
              if (game.developer.isNotEmpty)
                _MetaRow(
                  label: '开发商',
                  value: game.developer,
                  onTap: () => onFilterDeveloper(game.developer),
                ),
              if (game.releaseDate.isNotEmpty)
                _MetaRow(label: '发售日期', value: game.releaseDate),
              if (game.directory.isNotEmpty)
                _MetaRow(label: '安装目录', value: game.directory, copyable: true),
              if (game.exePath.isNotEmpty)
                _MetaRow(label: '启动程序', value: game.exePath, copyable: true),
              if (game.aliases.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  '别名',
                  style: theme.typography.caption?.copyWith(
                    color: theme.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: game.aliases
                      .map(
                        (a) => Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: res.controlFillColorDefault,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: theme.surfaceStroke,
                            ),
                          ),
                          child: SelectableText(a, style: theme.typography.caption),
                        ),
                      )
                      .toList(),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        FluentSurfaceCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(FluentIcons.tag_16_regular, size: 16, color: accent),
                  const SizedBox(width: 8),
                  Text('作品标签', style: theme.typography.bodyStrong),
                  const Spacer(),
                  if (tags.isEmpty)
                    HyperlinkButton(
                      onPressed: onEdit,
                      child: const Text('管理标签'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (tags.isEmpty)
                Text(
                  '暂无标签',
                  style: theme.typography.caption?.copyWith(
                    color: theme.textSecondary,
                  ),
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: tags
                      .map(
                        (t) => FluentBadge(
                          text: '#${t.name}',
                          tooltip: '在游戏库筛选标签 #${t.name}',
                          onTap: () => onFilterTag(t.name),
                        ),
                      )
                      .toList(),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        FluentSurfaceCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    FluentIcons.database_16_regular,
                    size: 16,
                    color: accent,
                  ),
                  const SizedBox(width: 8),
                  Text('关联数据源', style: theme.typography.bodyStrong),
                  const Spacer(),
                  if (sources.isEmpty)
                    HyperlinkButton(
                      onPressed: onScrape,
                      child: const Text('刮削游戏资料'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (sources.isEmpty)
                Text(
                  '暂无关联数据源',
                  style: theme.typography.caption?.copyWith(
                    color: theme.textSecondary,
                  ),
                )
              else
                Column(
                  children: [
                    for (var i = 0; i < sources.length; i++) ...[
                      if (i > 0) ...[
                        const SizedBox(height: 8),
                        const Divider(),
                        const SizedBox(height: 8),
                      ],
                      _SourceLinkRow(
                        source: sources[i],
                        label: KisakiSources.labels[sources[i].source] ??
                            sources[i].source,
                        pageUrl: _sourcePageUrl(sources[i]),
                        accent: accent,
                        onFilterSource: () =>
                            onFilterSource(sources[i].source),
                        onOpenUrl: _openSourceUrl,
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  static String? _sourcePageUrl(SourceRecord s) {
    final rawUrl = (s.raw['url'] as String?)?.trim();
    if (rawUrl != null && rawUrl.startsWith('http')) return rawUrl;
    final sid = s.sourceId.trim();
    if (sid.isEmpty) return null;
    return switch (s.source) {
      KisakiSources.vndb =>
        'https://vndb.org/${sid.startsWith('v') ? sid : 'v$sid'}',
      KisakiSources.bangumi => 'https://bgm.tv/subject/$sid',
      KisakiSources.ymgal =>
        'https://www.ymgal.games/${sid.startsWith('G') ? sid : 'GA$sid'}',
      KisakiSources.steam => 'https://store.steampowered.com/app/$sid',
      KisakiSources.cngal => 'https://www.cngal.org/entries/index/$sid',
      KisakiSources.hikarinagi => 'https://www.hikarinagi.com/gal/$sid',
      KisakiSources.kun => 'https://www.kungal.com/galgame/$sid',
      KisakiSources.dlsite =>
        'https://www.dlsite.com/maniax/work/=/product_id/$sid.html',
      _ => null,
    };
  }

  Future<void> _openSourceUrl(String raw) async {
    final uri = Uri.tryParse(raw);
    if (uri == null) return;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      await Clipboard.setData(ClipboardData(text: raw));
      showNotice('无法唤起浏览器，已复制链接到剪贴板');
    }
  }
}

class _SourceLinkRow extends StatelessWidget {
  final SourceRecord source;
  final String label;
  final String? pageUrl;
  final Color accent;
  final VoidCallback onFilterSource;
  final ValueChanged<String> onOpenUrl;

  const _SourceLinkRow({
    required this.source,
    required this.label,
    required this.pageUrl,
    required this.accent,
    required this.onFilterSource,
    required this.onOpenUrl,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    return Row(
      children: [
        FluentBadge(
          text: label,
          tooltip: '按来源「$label」筛选游戏库',
          onTap: onFilterSource,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: SelectableText(
            'ID: ${source.sourceId}',
            style: theme.typography.caption?.copyWith(
              color: theme.textSecondary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        if (source.rating > 0) ...[
          Icon(FluentIcons.star_16_filled, size: 13, color: accent),
          const SizedBox(width: 4),
          Text(
            source.rating.toStringAsFixed(1),
            style: theme.typography.bodyStrong?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (source.voteCount > 0)
            Text(
              ' (${source.voteCount})',
              style: theme.typography.caption?.copyWith(
                color: theme.textSecondary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
        ],
        if (pageUrl != null) ...[
          const SizedBox(width: 8),
          Tooltip(
            message: '在浏览器中打开原页面',
            child: IconButton(
              icon: const Icon(FluentIcons.open_16_regular, size: 14),
              onPressed: () => onOpenUrl(pageUrl!),
            ),
          ),
        ],
      ],
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({
    required this.label,
    required this.value,
    this.onTap,
    this.copyable = false,
  });

  final String label;
  final String value;
  final VoidCallback? onTap;
  final bool copyable;

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final accent = theme.accentInk;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: theme.typography.caption?.copyWith(
                color: theme.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: onTap == null
                ? SelectableText(value, style: theme.typography.body)
                : Align(
                    alignment: Alignment.centerLeft,
                    child: Tooltip(
                      message: '在游戏库中筛选「$value」',
                      child: HyperlinkButton(
                        onPressed: onTap,
                        child: Text(
                          value,
                          style: TextStyle(color: accent),
                        ),
                      ),
                    ),
                  ),
          ),
          if (copyable && value.trim().isNotEmpty)
            FluentCopyButton(
              textToCopy: value,
              label: '复制',
              compact: true,
            ),
        ],
      ),
    );
  }
}

class _SessionsAndSavesTab extends StatefulWidget {
  const _SessionsAndSavesTab({
    required this.game,
    required this.reloadEpoch,
    required this.onEditSaveDir,
    required this.onOpenBackups,
    required this.onSessionsChanged,
  });

  final Game game;
  final int reloadEpoch;
  final VoidCallback onEditSaveDir;
  final Future<void> Function() onOpenBackups;
  final VoidCallback onSessionsChanged;

  @override
  State<_SessionsAndSavesTab> createState() => _SessionsAndSavesTabState();
}

class _SessionsAndSavesTabState extends State<_SessionsAndSavesTab> {
  static const int _pageSize = 15;
  List<GameSession> _sessions = const [];
  int _totalSessions = 0;
  int _pageIndex = 0;
  List<SaveBackupEntry> _backups = const [];
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void didUpdateWidget(covariant _SessionsAndSavesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.game.id != widget.game.id) {
      _pageIndex = 0;
      _loadData();
    } else if (oldWidget.reloadEpoch != widget.reloadEpoch) {
      _loadData();
    }
  }

  Future<void> _loadData() async {
    final services = tryAppServices();
    final gameId = widget.game.id;
    if (services == null || gameId == null) return;
    setState(() => _loading = true);
    try {
      final total = await services.repo.sessionCountOf(gameId);
      final maxPage = total == 0 ? 0 : (total - 1) ~/ _pageSize;
      final clampedPage = _pageIndex.clamp(0, maxPage);
      final rows = await services.repo.listSessions(
        gameId,
        limit: _pageSize,
        offset: clampedPage * _pageSize,
      );
      final backups = SaveBackupService(services.paths.root).list(gameId);
      if (!mounted) return;
      setState(() {
        _totalSessions = total;
        _pageIndex = clampedPage;
        _sessions = rows;
        _backups = backups;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openSaveFolder(String path) async {
    try {
      await Process.run('explorer.exe', [path.replaceAll('/', r'\')]);
    } catch (e) {
      showNotice('打开目录失败：$e', error: true);
    }
  }

  Future<void> _showSessionEditor({GameSession? editing}) async {
    final services = tryAppServices();
    final gameId = widget.game.id;
    if (services == null || gameId == null) return;

    final initialStart = editing?.start ??
        DateTime.now().subtract(const Duration(hours: 1));
    final initialSec = editing?.seconds ?? 3600;
    final dateCtrl = TextEditingController(text: fmtDate(initialStart));
    final timeCtrl = TextEditingController(
      text:
          '${initialStart.hour.toString().padLeft(2, '0')}:${initialStart.minute.toString().padLeft(2, '0')}',
    );
    final hoursCtrl = TextEditingController(text: '${initialSec ~/ 3600}');
    final minsCtrl =
        TextEditingController(text: '${(initialSec % 3600) ~/ 60}');
    final noteCtrl = TextEditingController(text: editing?.note ?? '');
    String? errorText;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => ContentDialog(
          constraints: const BoxConstraints(maxWidth: 460),
          title: Text(editing == null ? '补录游玩时长' : '编辑游玩记录'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: InfoLabel(
                      label: '开始日期 (YYYY-MM-DD)',
                      child: TextBox(
                        controller: dateCtrl,
                        placeholder: '2026-05-01',
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: InfoLabel(
                      label: '开始时间 (HH:mm)',
                      child: TextBox(
                        controller: timeCtrl,
                        placeholder: '21:30',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: InfoLabel(
                      label: '小时',
                      child: TextBox(
                        controller: hoursCtrl,
                        placeholder: '1',
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: InfoLabel(
                      label: '分钟',
                      child: TextBox(
                        controller: minsCtrl,
                        placeholder: '30',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              InfoLabel(
                label: '备注（可选）',
                child: TextBox(
                  controller: noteCtrl,
                  placeholder: '例如：离线补录 / 跨天游玩',
                  maxLines: 2,
                ),
              ),
              if (errorText != null) ...[
                const SizedBox(height: 10),
                Text(
                  errorText!,
                  style: TextStyle(color: FluentTheme.of(ctx).dangerInk),
                ),
              ],
            ],
          ),
          actions: [
            Button(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () async {
                final datePart = DateTime.tryParse(dateCtrl.text.trim());
                final tMatch = RegExp(r'^(\d{1,2}):(\d{1,2})$')
                    .firstMatch(timeCtrl.text.trim());
                final hh = int.tryParse(tMatch?.group(1) ?? '');
                final mm = int.tryParse(tMatch?.group(2) ?? '');
                final durH = int.tryParse(hoursCtrl.text.trim().isEmpty
                    ? '0'
                    : hoursCtrl.text.trim());
                final durM = int.tryParse(minsCtrl.text.trim().isEmpty
                    ? '0'
                    : minsCtrl.text.trim());
                if (datePart == null ||
                    hh == null ||
                    mm == null ||
                    hh < 0 ||
                    hh > 23 ||
                    mm < 0 ||
                    mm > 59) {
                  setDialogState(() => errorText = '请输入有效的日期（YYYY-MM-DD）与时间（HH:mm）');
                  return;
                }
                if (durH == null ||
                    durM == null ||
                    durH < 0 ||
                    durM < 0 ||
                    (durH == 0 && durM == 0)) {
                  setDialogState(() => errorText = '游玩时长必须大于 0 分钟');
                  return;
                }
                final sec = durH * 3600 + durM * 60;
                final start = DateTime(
                  datePart.year,
                  datePart.month,
                  datePart.day,
                  hh,
                  mm,
                );
                final end = start.add(Duration(seconds: sec));
                if (editing == null) {
                  await services.repo.addSession(GameSession(
                    gameId: gameId,
                    start: start,
                    end: end,
                    seconds: sec,
                    closed: true,
                    sessionUid:
                        'm_${DateTime.now().microsecondsSinceEpoch}_${start.millisecondsSinceEpoch}',
                    note: noteCtrl.text.trim(),
                    manual: true,
                  ));
                } else {
                  await services.repo.updateSession(GameSession(
                    id: editing.id,
                    gameId: gameId,
                    start: start,
                    end: end,
                    seconds: sec,
                    closed: true,
                    sessionUid: editing.sessionUid,
                    note: noteCtrl.text.trim(),
                    manual: true,
                  ));
                }
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    dateCtrl.dispose();
    timeCtrl.dispose();
    hoursCtrl.dispose();
    minsCtrl.dispose();
    noteCtrl.dispose();
    if (saved == true && mounted) {
      showNotice(editing == null ? '已补录游玩时长' : '已更新游玩记录');
      widget.onSessionsChanged();
      await _loadData();
    }
  }

  Future<void> _showAdjustTotalDialog() async {
    final services = tryAppServices();
    final gameId = widget.game.id;
    if (services == null || gameId == null) return;
    final current = widget.game.totalSeconds;
    final hoursCtrl = TextEditingController(text: '${current ~/ 3600}');
    final minsCtrl = TextEditingController(text: '${(current % 3600) ~/ 60}');
    String? errorText;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => ContentDialog(
          constraints: const BoxConstraints(maxWidth: 420),
          title: const Text('修正累计总时长'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '直接修正作品的累计总时长（会保留已有会话明细并调整历史差值）。',
                style: FluentTheme.of(ctx).typography.caption,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: InfoLabel(
                      label: '总小时',
                      child: TextBox(controller: hoursCtrl),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: InfoLabel(
                      label: '分钟',
                      child: TextBox(controller: minsCtrl),
                    ),
                  ),
                ],
              ),
              if (errorText != null) ...[
                const SizedBox(height: 8),
                Text(
                  errorText!,
                  style: TextStyle(color: FluentTheme.of(ctx).dangerInk),
                ),
              ],
            ],
          ),
          actions: [
            Button(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () async {
                final h = int.tryParse(
                    hoursCtrl.text.trim().isEmpty ? '0' : hoursCtrl.text.trim());
                final m = int.tryParse(
                    minsCtrl.text.trim().isEmpty ? '0' : minsCtrl.text.trim());
                if (h == null || m == null || h < 0 || m < 0) {
                  setDialogState(() => errorText = '请输入非负整数时长');
                  return;
                }
                await services.repo.setManualTotalSeconds(
                  gameId,
                  h * 3600 + m * 60,
                );
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    hoursCtrl.dispose();
    minsCtrl.dispose();
    if (saved == true && mounted) {
      showNotice('已修正累计游玩时长');
      widget.onSessionsChanged();
      await _loadData();
    }
  }

  Future<void> _deleteSession(GameSession s) async {
    final services = tryAppServices();
    if (services == null || s.id == null) return;
    final ok = await showFluentConfirmDialog(
      context,
      title: '删除游玩记录',
      content:
          '将删除 ${fmtDateTime(s.start)}（${fmtDuration(s.seconds)}）的游玩记录，并同步扣减累计时长与每日统计。确定继续？',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await services.repo.deleteSession(s.id!);
    if (!mounted) return;
    showNotice('已删除游玩记录');
    widget.onSessionsChanged();
    await _loadData();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final accent = theme.accentInk;
    final g = widget.game;
    final hoursText = '${(g.totalSeconds / 3600).toStringAsFixed(1)} 小时';
    final durationValue =
        g.totalSeconds > 0 && g.totalSeconds < 360
            ? '${fmtDuration(g.totalSeconds)} ($hoursText)'
            : hoursText;
    final saveDirConfigured = g.savePath.trim().isNotEmpty;
    final saveDirMissing =
        saveDirConfigured && !Directory(g.savePath).existsSync();
    final totalPages =
        _totalSessions == 0 ? 1 : ((_totalSessions - 1) ~/ _pageSize) + 1;

    final kpis = [
      ('累计游玩', durationValue, FluentIcons.clock_16_regular),
      (
        '游玩次数',
        '${_totalSessions > 0 ? _totalSessions : g.sessionCount} 次',
        FluentIcons.play_16_regular,
      ),
      (
        '首次游玩',
        g.firstPlayedAt != null ? fmtDate(g.firstPlayedAt!) : '尚未开始',
        FluentIcons.calendar_16_regular,
      ),
      (
        '最近游玩',
        g.lastPlayedAt != null ? fmtDate(g.lastPlayedAt!) : '尚未开始',
        FluentIcons.history_16_regular,
      ),
    ];

    Widget buildMetricCell((String, String, IconData) k) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              k.$1,
              style: theme.typography.caption?.copyWith(
                color: theme.textSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              k.$2,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.subtitle?.copyWith(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: BoxDecoration(
            border: Border.symmetric(
              horizontal: BorderSide(color: theme.dividerHairline),
            ),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth >= 680) {
                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < kpis.length; i++) ...[
                        if (i > 0)
                          Container(
                            width: 1,
                            margin: const EdgeInsets.symmetric(vertical: 10),
                            color: theme.dividerHairline,
                          ),
                        Expanded(child: buildMetricCell(kpis[i])),
                      ],
                    ],
                  ),
                );
              }
              return Column(
                children: [
                  IntrinsicHeight(
                    child: Row(
                      children: [
                        Expanded(child: buildMetricCell(kpis[0])),
                        Container(
                          width: 1,
                          margin: const EdgeInsets.symmetric(vertical: 10),
                          color: theme.dividerHairline,
                        ),
                        Expanded(child: buildMetricCell(kpis[1])),
                      ],
                    ),
                  ),
                  Container(height: 1, color: theme.dividerHairline),
                  IntrinsicHeight(
                    child: Row(
                      children: [
                        Expanded(child: buildMetricCell(kpis[2])),
                        Container(
                          width: 1,
                          margin: const EdgeInsets.symmetric(vertical: 10),
                          color: theme.dividerHairline,
                        ),
                        Expanded(child: buildMetricCell(kpis[3])),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 14),
        if (g.id != null) _DailyTrendCard(gameId: g.id!),
        const SizedBox(height: 14),
        FluentSurfaceCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(FluentIcons.archive_16_regular, size: 16, color: accent),
                  const SizedBox(width: 8),
                  Text('存档与备份', style: theme.typography.bodyStrong),
                  const Spacer(),
                  if (saveDirMissing) ...[
                    FluentBadge(
                      text: '目录不存在',
                      foreground: theme.dangerInk,
                      background: theme.dangerTint,
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (_backups.isNotEmpty)
                    FluentBadge(text: '${_backups.length} 份备份'),
                ],
              ),
              const SizedBox(height: 10),
              SelectableText(
                saveDirConfigured ? g.savePath : '尚未配置本地存档目录',
                style: theme.typography.body?.copyWith(
                  color: saveDirMissing
                      ? theme.dangerInk
                      : (saveDirConfigured ? null : theme.textSecondary),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  Button(
                    onPressed: widget.onEditSaveDir,
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(FluentIcons.wand_16_regular, size: 14),
                        SizedBox(width: 6),
                        Text('探测 / 修改存档目录'),
                      ],
                    ),
                  ),
                  if (saveDirConfigured && !saveDirMissing)
                    Button(
                      onPressed: () => _openSaveFolder(g.savePath),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(FluentIcons.folder_open_16_regular, size: 14),
                          SizedBox(width: 6),
                          Text('打开目录'),
                        ],
                      ),
                    ),
                  FilledButton(
                    onPressed: widget.onOpenBackups,
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(FluentIcons.archive_16_regular, size: 14),
                        SizedBox(width: 6),
                        Text('管理存档快照'),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        FluentSurfaceCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        FluentIcons.history_16_regular,
                        size: 16,
                        color: accent,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '游玩记录（共 $_totalSessions 条）',
                        style: theme.typography.bodyStrong,
                      ),
                    ],
                  ),
                  Button(
                    key: const ValueKey('detail_add_session_btn'),
                    onPressed: () => _showSessionEditor(),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(FluentIcons.add_16_regular, size: 14),
                        SizedBox(width: 4),
                        Text('补录时长'),
                      ],
                    ),
                  ),
                  Button(
                    key: const ValueKey('detail_adjust_total_btn'),
                    onPressed: _showAdjustTotalDialog,
                    child: const Text('修正总时长'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(child: FluentArchivalLoader(size: 20)),
                )
              else if (_sessions.isEmpty)
                Text(
                  '暂无游玩记录，可点击「补录时长」手动添加',
                  style: theme.typography.caption?.copyWith(
                    color: theme.textSecondary,
                  ),
                )
              else ...[
                Column(
                  children: _sessions.map((s) {
                    final crossDay = fmtDate(s.start) != fmtDate(s.end);
                    final timeLabel = crossDay
                        ? '${fmtDateTime(s.start)} → ${fmtDateTime(s.end)}'
                        : fmtDateTime(s.start);
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        children: [
                          Icon(
                            FluentIcons.clock_16_regular,
                            size: 13,
                            color: theme.textSecondary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        timeLabel,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.typography.body?.copyWith(
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ),
                                    if (s.manual) ...[
                                      const SizedBox(width: 6),
                                      FluentBadge(
                                        text: '手动',
                                        foreground: accent,
                                        background: theme.accentTint,
                                      ),
                                    ],
                                  ],
                                ),
                                if (s.note.isNotEmpty)
                                  Text(
                                    s.note,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.typography.caption?.copyWith(
                                      color: theme.textSecondary,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            fmtDuration(s.seconds),
                            style: theme.typography.bodyStrong?.copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Tooltip(
                            message: '编辑记录',
                            child: IconButton(
                              icon: const Icon(
                                FluentIcons.edit_16_regular,
                                size: 14,
                              ),
                              onPressed: () => _showSessionEditor(editing: s),
                            ),
                          ),
                          Tooltip(
                            message: '删除记录',
                            child: IconButton(
                              icon: Icon(
                                FluentIcons.delete_16_regular,
                                size: 14,
                                color: theme.dangerInk,
                              ),
                              onPressed: () => _deleteSession(s),
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
                if (totalPages > 1) ...[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        '第 ${_pageIndex + 1} / $totalPages 页',
                        style: theme.typography.caption?.copyWith(
                          color: theme.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Button(
                        onPressed: _pageIndex > 0
                            ? () {
                                _pageIndex--;
                                _loadData();
                              }
                            : null,
                        child: const Text('上一页'),
                      ),
                      const SizedBox(width: 6),
                      Button(
                        onPressed: _pageIndex + 1 < totalPages
                            ? () {
                                _pageIndex++;
                                _loadData();
                              }
                            : null,
                        child: const Text('下一页'),
                      ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _DailyTrendCard extends StatefulWidget {
  const _DailyTrendCard({required this.gameId});

  final int gameId;

  @override
  State<_DailyTrendCard> createState() => _DailyTrendCardState();
}

class _DailyTrendCardState extends State<_DailyTrendCard> {
  List<DailyPoint> _points = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _dailyTrendEpoch.addListener(_reload);
    _reload();
  }

  @override
  void didUpdateWidget(covariant _DailyTrendCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.gameId != widget.gameId) _reload();
  }

  @override
  void dispose() {
    _dailyTrendEpoch.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final cached = _dailyTrendCache[widget.gameId];
    if (cached != null) {
      if (mounted) {
        setState(() {
          _points = cached;
          _loading = false;
        });
      }
      return;
    }

    final services = tryAppServices();
    if (services == null) {
      if (mounted) {
        setState(() {
          _points = const [];
          _loading = false;
        });
      }
      return;
    }

    final today = DateTime.now();
    final start = today.subtract(const Duration(days: 29));
    final startStr = fmtDate(start);
    try {
      final rows = await services.db.rawQuery(
        'SELECT date, seconds FROM daily_stats '
        'WHERE game_id = ? AND date >= ? ORDER BY date ASC',
        [widget.gameId, startStr],
      );
      final byDate = <String, int>{
        for (final r in rows)
          (r['date'] as String): (r['seconds'] as num?)?.toInt() ?? 0,
      };
      final filled = <DailyPoint>[];
      for (var i = 0; i < 30; i++) {
        final d = fmtDate(start.add(Duration(days: i)));
        filled.add(DailyPoint(d, byDate[d] ?? 0));
      }
      _dailyTrendCache[widget.gameId] = filled;
      if (mounted) {
        setState(() {
          _points = filled;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _points = const [];
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final accent = theme.accentInk;
    final hasActivity = _points.any((p) => p.seconds > 0);
    final maxMinutes = _points.fold<double>(
      10,
      (prev, p) => (p.seconds / 60) > prev ? (p.seconds / 60) : prev,
    );

    return FluentSurfaceCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                FluentIcons.data_histogram_16_regular,
                size: 16,
                color: accent,
              ),
              const SizedBox(width: 8),
              Text('近 30 天游玩趋势（分钟）', style: theme.typography.bodyStrong),
            ],
          ),
          const SizedBox(height: 12),
          if (_loading)
            const FluentCardSkeleton(height: 150)
          else if (!hasActivity)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                '近 30 天暂无游玩记录',
                style: theme.typography.caption?.copyWith(
                  color: theme.textSecondary,
                ),
              ),
            )
          else
            SizedBox(
              height: 164,
              child: BarChart(
                BarChartData(
                  maxY: maxMinutes * 1.15,
                  barTouchData: BarTouchData(
                    touchTooltipData: BarTouchTooltipData(
                      tooltipRoundedRadius: 6,
                      tooltipBorder: BorderSide(color: theme.surfaceStroke),
                      getTooltipColor: (_) => theme.surfaceOverlay,
                      getTooltipItem: (group, groupIndex, rod, rodIndex) {
                        final point =
                            groupIndex >= 0 && groupIndex < _points.length
                                ? _points[groupIndex]
                                : null;
                        final label = point != null && point.date.isNotEmpty
                            ? '${point.date}\n${rod.toY.toStringAsFixed(0)} 分钟'
                            : '${rod.toY.toStringAsFixed(0)} 分钟';
                        return BarTooltipItem(
                          label,
                          (theme.typography.caption ?? const TextStyle())
                              .copyWith(
                            color: theme.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        );
                      },
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    getDrawingHorizontalLine: (_) => FlLine(
                      color: theme.dividerHairline,
                      strokeWidth: 0.8,
                    ),
                  ),
                  titlesData: FlTitlesData(
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 38,
                        getTitlesWidget: (v, meta) {
                          if (v <= 0 || v >= meta.max * 0.96) {
                            return const SizedBox.shrink();
                          }
                          return SideTitleWidget(
                            axisSide: meta.axisSide,
                            child: Text(
                              '${v.round()}m',
                              style: theme.typography.caption?.copyWith(
                                fontSize: 10.5,
                                color: theme.textSecondary,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    rightTitles: const AxisTitles(),
                    topTitles: const AxisTitles(),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 22,
                        interval: 1,
                        getTitlesWidget: (v, meta) {
                          final idx = v.round();
                          if (idx < 0 || idx >= _points.length) {
                            return const SizedBox.shrink();
                          }
                          if (idx != 0 &&
                              idx != 14 &&
                              idx != _points.length - 1) {
                            return const SizedBox.shrink();
                          }
                          final raw = _points[idx].date;
                          final shortDate =
                              raw.length >= 10 ? raw.substring(5) : raw;
                          return SideTitleWidget(
                            axisSide: meta.axisSide,
                            child: Text(
                              shortDate,
                              style: theme.typography.caption?.copyWith(
                                fontSize: 10.5,
                                color: theme.textSecondary,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  barGroups: [
                    for (var i = 0; i < _points.length; i++)
                      BarChartGroupData(
                        x: i,
                        barRods: [
                          BarChartRodData(
                            toY: _points[i].seconds / 60.0,
                            width: 6,
                            borderRadius: BorderRadius.circular(3),
                            color: _points[i].seconds > 0
                                ? accent
                                : theme.surfaceStroke,
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
