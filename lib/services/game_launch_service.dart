/// 统一的游戏启动流程：校验 → （可选）LE 转区启动 → 时长监控 → 启动后动作。
///
/// 参考 ChronoTide `GameLaunchService`：把原先散落在主页与详情页的重复逻辑
/// 收敛到一处，并保证启动失败时给出可见反馈（旧实现失败后仍显示「游戏中」）。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../main.dart' show minimizeToTray;

import '../app_services.dart';
import '../core/constants.dart';
import '../data/models.dart';
import '../data/settings_store.dart';
import '../providers.dart';
import '../ui/fluent/fluent_notices.dart';
import 'game_launcher.dart';

class GameLaunchService {
  static bool _launching = false;

  /// 启动游戏并开始计时。[ref] 用于刷新「游戏中」状态与库版本。
  static Future<void> launchAndTrack(Game game, WidgetRef ref) async {
    if (game.id == null) return;
    if (_launching) return;

    final tracker = AppServices.I.tracker;
    if (tracker.refreshAndCheckActive()) {
      final runningId = tracker.trackedGameId;
      if (runningId == game.id) {
        showNotice('「${game.displayName}」已在运行中，无需重复启动', error: true);
      } else {
        final runningGame =
            runningId != null ? await AppServices.I.repo.getGame(runningId) : null;
        final runningTitle = runningGame?.displayName ?? '其他游戏';
        showNotice('「$runningTitle」正在后台运行，请先关闭当前游戏或结束会话后再启动',
            error: true);
      }
      return;
    }

    if (game.exePath.isEmpty || !File(game.exePath).existsSync()) {
      showNotice('未找到游戏可执行文件，请先在「编辑信息」中设置', error: true);
      return;
    }

    _launching = true;
    try {
      final settings = AppServices.I.settings;
      final mode = await settings.trackingMode();

      // 转区启动：由「Locale Emulator 转区启动」插件接管；未安装/未配置按插件策略提示并决定回退或中止
      final leResolution = AppServices.I.plugins.resolveLaunchForGame(
        gameUseLocaleEmulator: game.useLocaleEmulator,
      );
      if (leResolution.notice != null) {
        showNotice(
          leResolution.notice!,
          error: leResolution.noticeIsError,
        );
      }
      if (leResolution.abortLaunch) {
        return;
      }

      final result = await GameLauncher.launch(
        game.exePath,
        directory: game.directory,
        localeEmulatorPath: leResolution.shouldUseLe ? leResolution.lePath : '',
        localeEmulatorProfileGuid:
            leResolution.shouldUseLe ? leResolution.leProfileGuid : '',
      );
      if (!result.ok) {
        showNotice(result.message.isEmpty ? '启动失败' : result.message, error: true);
        return;
      }
      if (result.message.isNotEmpty) showNotice(result.message);

      final disableTopmost = await settings.disableTopmostForGame(game.id!);
      final keepDisableTopmost = await settings.keepDisableTopmost();
      final magpieEnabled = await settings.magpieEnabledForGame(game.id!);
      final magpiePresetId = await settings.magpiePresetForGame(game.id!);

      tracker.startTracking(
        gameId: game.id!,
        exePath: game.exePath,
        directory: game.directory,
        mode: mode,
        disableTopmost: disableTopmost,
        keepDisableTopmost: keepDisableTopmost,
      );
      AppServices.I.magpie.attachToSession(
        gameId: game.id!,
        autoScale: magpieEnabled,
        presetIdOverride: magpiePresetId,
        getGamePids: tracker.currentMatchedPids,
        onNotify: (msg, {bool error = false}) => showNotice(msg, error: error),
      );
      tracker.syncHotkeys();
      ref.read(trackingGameProvider.notifier).state = game.id!;
      await settings.setString('runtime.last_game', '${game.id}');

      // 启动后动作：最小化主窗口
      final after = await settings.getString(SettingsStore.kAfterLaunch, 'none');
      if (after == 'minimize') {
        // 启动游戏后最小化到托盘（而不是任务栏），避免挡在游戏前面
        await minimizeToTray();
      }

      // 想玩 → 在玩
      if (game.playStatus == PlayStatus.wish) {
        game.playStatus = PlayStatus.playing;
        await AppServices.I.repo.updateGame(game);
      }
      ref.read(libraryVersionProvider.notifier).state++;
    } finally {
      _launching = false;
    }
  }
}
