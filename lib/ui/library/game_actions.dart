/// 游戏卡片、列表条目与主页货架共用的 Fluent 2 操作与右键 Flyout 菜单。
library;

import 'dart:async';
import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app_services.dart';
import '../../core/constants.dart';
import '../../data/models.dart';
import '../../providers.dart';
import '../../scraping/scraped_game.dart';
import '../../services/game_explore_service.dart';
import '../../services/game_launch_service.dart';
import '../../services/game_launcher.dart';
import '../detail/edit_dialog.dart';
import '../detail/game_detail_page.dart';
import '../detail/rate_dialog.dart';
import '../detail/save_backup_dialog.dart';
import '../discover/game_explore_page.dart';
import '../fluent/fluent_dialogs.dart';
import '../fluent/fluent_icons.dart';
import '../fluent/fluent_notices.dart';
import '../fluent/fluent_surfaces.dart';
import '../fluent/fluent_theme.dart';

export '../fluent/fluent_surfaces.dart'
    show ensureFluentScope, ensureFluentTheme;

/// 让 Flyout 蒙层同时响应左键与右键点击关闭（符合 Windows 原生右键菜单体验）。
class _AnyButtonBarrierRecognizer extends OneSequenceGestureRecognizer {
  final VoidCallback onDismiss;
  _AnyButtonBarrierRecognizer(this.onDismiss);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    resolve(GestureDisposition.accepted);
    onDismiss();
  }

  @override
  void handleEvent(PointerEvent event) {}

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'anyButtonBarrier';
}

/// 若全局服务尚未初始化（例如独立 Widget 测试），安全返回 null。
AppServices? tryAppServices() {
  try {
    final services = AppServices.I;
    return services.ready ? services : null;
  } catch (_) {
    return null;
  }
}

/// 统一页面导航：在 FluentApp 下使用 FluentPageRoute，兼容过渡期 MaterialApp。
Future<T?> pushFluentPage<T>(BuildContext context, WidgetBuilder builder) {
  final hasFluent = FluentTheme.maybeOf(context) != null;
  final navHasFluent =
      FluentTheme.maybeOf(Navigator.of(context).context) != null;
  if (hasFluent && navHasFluent) {
    return Navigator.of(context).push<T>(FluentPageRoute<T>(builder: builder));
  }
  return Navigator.of(context).push<T>(
    PageRouteBuilder<T>(
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (ctx, _, __) => builder(ctx),
      transitionsBuilder: (_, animation, __, child) => FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
        child: child,
      ),
    ),
  );
}

/// 打开游戏详情页，返回后按需刷新库版本。
Future<void> openGameDetail(
  BuildContext context,
  int gameId, {
  Game? initial,
  bool scrollToPlayPath = false,
  WidgetRef? ref,
}) async {
  await pushFluentPage<void>(
    context,
    (_) => GameDetailPage(
      gameId: gameId,
      initial: initial,
      scrollToPlayPath: scrollToPlayPath,
    ),
  );
  if (ref != null && context.mounted) {
    bumpLibrary(ref);
  }
}

/// 打开游戏全景百科页。
Future<void> openGameExplore(
  BuildContext context, {
  required ScrapedGame seedGame,
  int? localGameId,
  List<SourceRecord> knownSources = const [],
}) {
  return pushFluentPage<void>(
    context,
    (_) => GameExplorePage(
      seedGame: seedGame,
      knownSources: knownSources,
      localGameId: localGameId,
    ),
  );
}

/// 从本地入库游戏构造百科种子并打开全景百科页。
Future<void> openGameExploreForGame(BuildContext context, Game game) async {
  final services = tryAppServices();
  List<SourceRecord> sources = const [];
  if (services != null && game.id != null) {
    try {
      sources = await services.repo.sourcesOf(game.id!);
    } catch (_) {}
  }
  if (!context.mounted) return;
  final seed = GameExploreService.seedFromLocalGame(game, sources);
  await openGameExplore(
    context,
    seedGame: seed,
    localGameId: game.id,
    knownSources: sources,
  );
}

/// 在资源管理器中打开并高亮选中游戏可执行文件或目录。
Future<void> openGameDir(Game g) async {
  final exe = g.exePath.trim();
  if (exe.isNotEmpty && File(exe).existsSync()) {
    await Process.run(
      'explorer.exe',
      ['/select,${exe.replaceAll('/', r'\')}'],
    );
    return;
  }
  final dir = g.directory.trim();
  if (dir.isNotEmpty) {
    await GameLauncher.openDirectory(dir);
    return;
  }
  showNotice('未设置游戏目录或可执行文件路径', error: true);
}

/// 停止当前追踪中的游戏会话并保存记录。
Future<void> stopActiveGameSession(WidgetRef ref) async {
  tryAppServices()?.tracker.stopTracking(saveSession: true);
  ref.read(trackingGameProvider.notifier).state = null;
  bumpLibrary(ref);
  showNotice('已停止计时并保存记录');
}

Future<void> toggleGameFavorite(WidgetRef ref, Game game) async {
  final prev = game.isFavorite;
  game.isFavorite = !prev;
  try {
    await tryAppServices()?.repo.updateGame(game);
    bumpLibrary(ref);
  } catch (e) {
    game.isFavorite = prev;
    showNotice('更新收藏状态失败：$e', error: true);
  }
}

Future<void> updateGamePlayStatus(
  WidgetRef ref,
  Game game,
  PlayStatus status,
) async {
  if (game.playStatus == status) return;
  final prev = game.playStatus;
  game.playStatus = status;
  try {
    await tryAppServices()?.repo.updateGame(game);
    bumpLibrary(ref);
  } catch (e) {
    game.playStatus = prev;
    showNotice('更新游玩状态失败：$e', error: true);
  }
}

Future<bool> removeWithScope(
    BuildContext context, List<int> ids, String label) async {
  final svc = tryAppServices();
  if (svc == null) return false;
  if (svc.dav.busy) {
    showNotice('正在同步，请稍后再移除');
    return false;
  }
  var all = false;
  if (svc.dav.config != null) {
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => ContentDialog(
                    title: const Text('移出游戏库'),
                    content: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('确定移出$label吗？本机的游玩记录和统计会一并删除。'),
                          const SizedBox(height: 12),
                          Checkbox(
                              checked: all,
                              onChanged: (v) => update(() => all = v!),
                              content: const Text('同时从所有设备移除')),
                          const SizedBox(height: 8),
                          Text(all
                              ? '下次同步时移除其他设备的库记录。保留游戏文件与独立存档备份。'
                              : '云端记录会保留，下次同步时不会重新导入。'),
                        ]),
                    actions: [
                      Button(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('取消')),
                      FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: Text(all ? '继续' : '仅移出本机')),
                    ])));
    if (ok != true || !context.mounted) return false;
  }
  if (all || svc.dav.config == null) {
    final ok = await showFluentConfirmDialog(context,
        title: all
            ? '从所有设备移除'
            : ids.length > 1
                ? '批量移出'
                : '移出游戏库',
        content: '确定要将$label移出${all ? "所有设备的" : ""}游戏库吗？\n游玩记录与统计将一并删除。',
        confirmLabel: all ? '从所有设备移除' : '移出',
        destructive: true);
    if (!ok) return false;
  }
  try {
    await svc.importer.ignoreRemoved(ids);
    if (svc.dav.config != null) {
      await svc.dav.remove(ids, everywhere: all);
    } else {
      await svc.repo.deleteGames(ids);
    }
    return true;
  } catch (e) {
    showNotice('移出失败，$e', error: true);
    return false;
  }
}

/// 单条移出库二次确认。
Future<bool> confirmDeleteGame(
  BuildContext context,
  WidgetRef ref,
  Game game,
) async {
  if (game.id == null ||
      !await removeWithScope(context, [game.id!], '「${game.displayName}」')) {
    return false;
  }
  try {
    bumpLibrary(ref);
  } catch (_) {}
  showNotice('已移出「${game.displayName}」');
  return true;
}

/// 弹出 Fluent 2 `MenuFlyout` 右键 / 更多操作菜单。
Future<void> showGameMenuFlyout(
  BuildContext context,
  WidgetRef ref, {
  required FlyoutController controller,
  required Game game,
  Offset? position,
  bool allowDetail = true,
  VoidCallback? onEdit,
  VoidCallback? onRate,
}) {
  final isRunning =
      game.id != null && ref.read(trackingGameProvider) == game.id;
  final hasExe = game.exePath.trim().isNotEmpty;
  final hasDir = game.directory.trim().isNotEmpty || hasExe;
  final hasId = game.id != null;

  void defer(VoidCallback action) {
    Future.microtask(() {
      if (context.mounted) action();
    });
  }

  late final _AnyButtonBarrierRecognizer barrierRecognizer;
  barrierRecognizer = _AnyButtonBarrierRecognizer(() {
    if (controller.isOpen) {
      controller.close<void>();
    }
  });

  return controller
      .showFlyout<void>(
    position: position,
    barrierDismissible: true,
    dismissWithEsc: true,
    barrierRecognizer: barrierRecognizer,
    builder: (flyoutCtx) => ensureFluentTheme(
      flyoutCtx,
      Builder(
        builder: (innerCtx) {
          final innerTheme = FluentTheme.of(innerCtx);
          final dangerColor = innerTheme.dangerInk;
          final favColor = innerTheme.favoriteInk;
          return MenuFlyout(
        items: [
          MenuFlyoutItem(
            leading: Icon(
              isRunning
                  ? FluentIcons.stop_16_regular
                  : FluentIcons.play_16_regular,
              size: 16,
            ),
            text: Text(
              isRunning ? '停止计时' : '启动游戏',
              style: isRunning || hasExe
                  ? const TextStyle(fontWeight: FontWeight.w600)
                  : null,
            ),
            onPressed: (!isRunning && !hasExe)
                ? null
                : () {
                    if (isRunning) {
                      stopActiveGameSession(ref);
                    } else {
                      GameLaunchService.launchAndTrack(game, ref);
                    }
                  },
          ),
          const MenuFlyoutSeparator(),
          if (allowDetail && hasId)
            MenuFlyoutItem(
              leading: const Icon(FluentIcons.open_16_regular, size: 16),
              text: const Text('查看详情'),
              onPressed: () => defer(
                () => openGameDetail(
                  context,
                  game.id!,
                  initial: game,
                  ref: ref,
                ),
              ),
            ),
          MenuFlyoutItem(
            leading:
                const Icon(FluentIcons.compass_northwest_16_regular, size: 16),
            text: const Text('探索百科'),
            onPressed: () => defer(() => openGameExploreForGame(context, game)),
          ),
          MenuFlyoutSubItem(
            leading: const Icon(FluentIcons.bookmark_16_regular, size: 16),
            text: const Text('游玩状态'),
            items: (_) => [
              for (final s in PlayStatus.values)
                RadioMenuFlyoutItem<PlayStatus>(
                  text: Text(s.label),
                  value: s,
                  groupValue: game.playStatus,
                  onChanged: (_) => updateGamePlayStatus(ref, game, s),
                ),
            ],
          ),
          MenuFlyoutItem(
            leading: Icon(
              game.isFavorite
                  ? FluentIcons.heart_16_filled
                  : FluentIcons.heart_16_regular,
              size: 16,
              color: game.isFavorite ? favColor : null,
            ),
            text: Text(game.isFavorite ? '取消收藏' : '收藏'),
            onPressed: () => toggleGameFavorite(ref, game),
          ),
          const MenuFlyoutSeparator(),
          MenuFlyoutItem(
            leading: const Icon(FluentIcons.edit_16_regular, size: 16),
            text: const Text('编辑信息'),
            onPressed: onEdit != null
                ? () => defer(onEdit)
                : (hasId
                    ? () => defer(() => showEditGameDialog(context, ref, game))
                    : null),
          ),
          MenuFlyoutItem(
            leading: const Icon(FluentIcons.star_16_regular, size: 16),
            text: const Text('评分'),
            onPressed: onRate != null
                ? () => defer(onRate)
                : (hasId
                    ? () => defer(() => showRateGameDialog(context, ref, game))
                    : null),
          ),
          MenuFlyoutItem(
            leading: const Icon(FluentIcons.archive_16_regular, size: 16),
            text: const Text('存档备份'),
            onPressed: hasId
                ? () => defer(() => showSaveBackupDialog(context, ref, game))
                : null,
          ),
          MenuFlyoutItem(
            leading: const Icon(FluentIcons.folder_open_16_regular, size: 16),
            text: const Text('打开目录'),
            onPressed: hasDir ? () => openGameDir(game) : null,
          ),
          const MenuFlyoutSeparator(),
          MenuFlyoutItem(
            leading: Icon(
              FluentIcons.delete_16_regular,
              size: 16,
              color: hasId ? dangerColor : null,
            ),
            text: Text(
              '移出库',
              style: hasId ? TextStyle(color: dangerColor) : null,
            ),
            onPressed: hasId
                ? () => defer(() => confirmDeleteGame(context, ref, game))
                : null,
          ),
        ],
      );
        },
      ),
    ),
  )
      .whenComplete(barrierRecognizer.dispose);
}

/// [showGameMenuFlyout] 的便捷别名。
Future<void> showGameContextMenu(
  BuildContext context,
  WidgetRef ref, {
  required FlyoutController controller,
  required Game game,
  Offset? position,
  bool allowDetail = true,
  VoidCallback? onEdit,
  VoidCallback? onRate,
}) =>
    showGameMenuFlyout(
      context,
      ref,
      controller: controller,
      game: game,
      position: position,
      allowDetail: allowDetail,
      onEdit: onEdit,
      onRate: onRate,
    );
