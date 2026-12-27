/// 统一的游戏启动流程：校验 → （可选）LE 转区启动 → 时长监控 → 启动后动作。
///
/// 参考 ChronoTide `GameLaunchService`：把原先散落在主页与详情页的重复逻辑
/// 收敛到一处，并保证启动失败时给出可见反馈（旧实现失败后仍显示「游戏中」）。
library;

import 'dart:async';
import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../main.dart' show minimizeToTray;

import '../app_services.dart';
import '../core/constants.dart';
import '../core/utils.dart';
import '../data/models.dart';
import '../data/settings_store.dart';
import '../providers.dart';
import '../ui/detail/save_backup_dialog.dart';
import '../ui/fluent/fluent_notices.dart';
import 'game_launcher.dart';
import 'gamepad_mapper_service.dart';
import 'launch_profile_store.dart';
import 'save_backup.dart';

enum PreLaunchCloudSaveAction {
  continueLaunch,
  openSaveManager,
  cancel,
}

class GameLaunchService {
  static bool _launching = false;

  /// 测试可注入：启动前发现较新云端快照时的用户决策回调（绝不静默还原）。
  static Future<PreLaunchCloudSaveAction> Function(
    Game game,
    SaveBackupEntry cloudSnapshot,
    DateTime? localSaveMtime,
  )? preLaunchCloudSavePrompt;

  /// 启动前检查是否存在较新的云端存档快照；拒绝恢复或关闭时本机存档原样不动。
  static Future<PreLaunchCloudSaveAction> checkPreLaunchCloudSave(
    Game game, {
    BuildContext? context,
    WidgetRef? ref,
    SaveBackupService? backupService,
  }) async {
    final gameId = game.id;
    if (gameId == null) return PreLaunchCloudSaveAction.continueLaunch;
    final svc = backupService ?? SaveBackupService(AppServices.I.paths.root);
    final newer = svc.latestNewerCloudSnapshot(gameId, game.savePath);
    if (newer == null) return PreLaunchCloudSaveAction.continueLaunch;
    final localMtime = SaveBackupService.localSaveLastModified(game.savePath);

    if (preLaunchCloudSavePrompt != null) {
      return preLaunchCloudSavePrompt!(game, newer, localMtime);
    }

    if (context == null || !context.mounted) {
      showNotice(
        '检测到较新的云端存档快照（${fmtDateTime(newer.time)}），已保留本机存档并继续启动；如需恢复请打开存档备份手动确认',
      );
      return PreLaunchCloudSaveAction.continueLaunch;
    }

    final localLabel =
        localMtime != null ? fmtDateTime(localMtime) : '未配置或暂无本机存档';
    final decision = await showDialog<PreLaunchCloudSaveAction>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 520),
        title: const Text('发现较新的云端存档快照'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('作品「${game.displayName}」有一份较新的云端快照，时间差仅作提醒，绝不会自动覆盖本机存档：'),
            const SizedBox(height: 10),
            Text('云端快照时间：${fmtDateTime(newer.time)}（${newer.name}）'),
            Text('本机存档修改：$localLabel'),
            if (newer.note.isNotEmpty) Text('快照备注：${newer.note}'),
            const SizedBox(height: 10),
            const Text('如需恢复云端存档，请先进入存档管理确认本机存档目录后再手动恢复。'),
          ],
        ),
        actions: [
          Button(
            onPressed: () =>
                Navigator.pop(ctx, PreLaunchCloudSaveAction.cancel),
            child: const Text('取消启动'),
          ),
          Button(
            onPressed: () =>
                Navigator.pop(ctx, PreLaunchCloudSaveAction.openSaveManager),
            child: const Text('打开存档管理'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(ctx, PreLaunchCloudSaveAction.continueLaunch),
            child: const Text('保留本机并启动'),
          ),
        ],
      ),
    );
    final action = decision ?? PreLaunchCloudSaveAction.cancel;
    if (action == PreLaunchCloudSaveAction.openSaveManager &&
        ref != null &&
        context.mounted) {
      await showSaveBackupDialog(context, ref, game);
    }
    return action;
  }

  /// 启动游戏并开始计时。[ref] 用于刷新「游戏中」状态与库版本。
  static Future<void> launchAndTrack(
    Game game,
    WidgetRef ref, {
    BuildContext? context,
  }) async {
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

    final saveAction = await checkPreLaunchCloudSave(
      game,
      context: context,
      ref: ref,
    );
    if (saveAction != PreLaunchCloudSaveAction.continueLaunch) {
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

      final profile = await LaunchProfileStore.load(settings, game.id!);
      final trackingPolicy =
          await LaunchProfileStore.resolveTrackingPolicy(settings, profile);
      final launchArgs = GameLauncher.splitCommandArgs(profile.launchArgs);

      final result = await GameLauncher.launch(
        game.exePath,
        directory: game.directory,
        args: launchArgs,
        runAsAdmin: profile.runAsAdmin,
        localeEmulatorPath: leResolution.shouldUseLe ? leResolution.lePath : '',
        localeEmulatorProfileGuid:
            leResolution.shouldUseLe ? leResolution.leProfileGuid : '',
      );
      if (!result.ok) {
        showNotice(result.message.isEmpty ? '启动失败' : result.message, error: true);
        return;
      }
      if (result.message.isNotEmpty) showNotice(result.message);

      if (profile.launchHelpersEnabled && profile.helperTools.isNotEmpty) {
        unawaited(GameLauncher.launchHelperTools(profile.helperTools));
      }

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
        preferredProcessName: profile.trackedProcessName,
        idlePauseEnabled: trackingPolicy.idleEnabled,
        idleThresholdSeconds: trackingPolicy.idleThresholdSec,
        autoPlayExempt: trackingPolicy.autoPlayExempt,
        backgroundMuteEnabled: trackingPolicy.backgroundMuteEnabled,
      );
      AppServices.I.magpie.attachToSession(
        gameId: game.id!,
        autoScale: magpieEnabled,
        presetIdOverride: magpiePresetId,
        getGamePids: tracker.currentMatchedPids,
        onNotify: (msg, {bool error = false}) => showNotice(msg, error: error),
      );
      tracker.syncHotkeys();
      // KG-18：仅当该作品显式开启手柄映射时才按需初始化并附加前台限定映射
      final gpProfile = await GamepadProfileStore.load(settings, game.id!);
      if (gpProfile.enabled) {
        final pids = Set<int>.from(tracker.currentMatchedPids());
        if (result.pid != null && result.pid! > 0) pids.add(result.pid!);
        AppServices.I.gamepad.attach(
          targetPids: pids,
          targetPidsProvider: tracker.currentMatchedPids,
          profile: gpProfile,
        );
      } else {
        AppServices.I.gamepad.disableImmediately();
      }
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
