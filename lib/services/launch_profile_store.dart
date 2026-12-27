/// 每作本机专属启动配置与空闲/静音偏好（KG-07 & KG-02）。
///
/// 仅保存在本机 `settings` 表（绝不纳入 WebDAV 同步白名单）：
/// 包含启动参数、按需 UAC 提权、自定义追踪进程名、可选本机辅助工具、
/// 单作空闲阈值/自动播放豁免以及切后台静音开关。
library;

import 'dart:convert';

import '../data/settings_store.dart';

class GameLaunchProfile {
  final String launchArgs;
  final bool runAsAdmin;
  final String trackedProcessName;
  final List<String> helperTools;
  final bool launchHelpersEnabled;
  final bool? idlePauseOverride; // null = 跟随全局
  final int? idleThresholdSecOverride; // null = 跟随全局
  final bool autoPlayExempt; // 自动播放豁免空闲暂停
  final bool? backgroundMuteOverride; // null = 跟随全局

  const GameLaunchProfile({
    this.launchArgs = '',
    this.runAsAdmin = false,
    this.trackedProcessName = '',
    this.helperTools = const [],
    this.launchHelpersEnabled = false,
    this.idlePauseOverride,
    this.idleThresholdSecOverride,
    this.autoPlayExempt = false,
    this.backgroundMuteOverride,
  });

  Map<String, dynamic> toJson() => {
        'launchArgs': launchArgs,
        'runAsAdmin': runAsAdmin,
        'trackedProcessName': trackedProcessName,
        'helperTools': helperTools,
        'launchHelpersEnabled': launchHelpersEnabled,
        if (idlePauseOverride != null) 'idlePauseOverride': idlePauseOverride,
        if (idleThresholdSecOverride != null)
          'idleThresholdSecOverride': idleThresholdSecOverride,
        'autoPlayExempt': autoPlayExempt,
        if (backgroundMuteOverride != null)
          'backgroundMuteOverride': backgroundMuteOverride,
      };

  static GameLaunchProfile fromJson(Map<String, dynamic> m) =>
      GameLaunchProfile(
        launchArgs: (m['launchArgs'] ?? '').toString(),
        runAsAdmin: m['runAsAdmin'] == true,
        trackedProcessName: (m['trackedProcessName'] ?? '').toString().trim(),
        helperTools: [
          for (final t in (m['helperTools'] as List? ?? const []))
            if (t.toString().trim().isNotEmpty) t.toString().trim(),
        ],
        launchHelpersEnabled: m['launchHelpersEnabled'] == true,
        idlePauseOverride:
            m['idlePauseOverride'] is bool ? m['idlePauseOverride'] as bool : null,
        idleThresholdSecOverride:
            (m['idleThresholdSecOverride'] as num?)?.toInt(),
        autoPlayExempt: m['autoPlayExempt'] == true,
        backgroundMuteOverride: m['backgroundMuteOverride'] is bool
            ? m['backgroundMuteOverride'] as bool
            : null,
      );

  GameLaunchProfile copyWith({
    String? launchArgs,
    bool? runAsAdmin,
    String? trackedProcessName,
    List<String>? helperTools,
    bool? launchHelpersEnabled,
    bool? idlePauseOverride,
    bool clearIdlePauseOverride = false,
    int? idleThresholdSecOverride,
    bool clearIdleThresholdOverride = false,
    bool? autoPlayExempt,
    bool? backgroundMuteOverride,
    bool clearBgMuteOverride = false,
  }) =>
      GameLaunchProfile(
        launchArgs: launchArgs ?? this.launchArgs,
        runAsAdmin: runAsAdmin ?? this.runAsAdmin,
        trackedProcessName: trackedProcessName ?? this.trackedProcessName,
        helperTools: helperTools ?? this.helperTools,
        launchHelpersEnabled: launchHelpersEnabled ?? this.launchHelpersEnabled,
        idlePauseOverride: clearIdlePauseOverride
            ? null
            : (idlePauseOverride ?? this.idlePauseOverride),
        idleThresholdSecOverride: clearIdleThresholdOverride
            ? null
            : (idleThresholdSecOverride ?? this.idleThresholdSecOverride),
        autoPlayExempt: autoPlayExempt ?? this.autoPlayExempt,
        backgroundMuteOverride: clearBgMuteOverride
            ? null
            : (backgroundMuteOverride ?? this.backgroundMuteOverride),
      );
}

class LaunchProfileStore {
  static const kGlobalIdleEnabled = 'tracking.idle_enabled';
  static const kGlobalIdleThresholdSec = 'tracking.idle_threshold_sec';
  static const kGlobalBgMuteEnabled = 'tracking.bg_mute_enabled';

  static String profileKey(int gameId) => 'game.launch_profile_$gameId';

  static Future<GameLaunchProfile> load(SettingsStore settings, int gameId) async {
    final raw = await settings.getString(profileKey(gameId), '');
    if (raw.trim().isEmpty) return const GameLaunchProfile();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return GameLaunchProfile.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return const GameLaunchProfile();
  }

  static Future<void> save(
    SettingsStore settings,
    int gameId,
    GameLaunchProfile profile,
  ) =>
      settings.setString(profileKey(gameId), jsonEncode(profile.toJson()));

  /// 结合全局开关与单作覆写，计算当前会话最终生效的空闲与切后台静音策略。
  static Future<({
    bool idleEnabled,
    int idleThresholdSec,
    bool autoPlayExempt,
    bool backgroundMuteEnabled,
  })> resolveTrackingPolicy(
    SettingsStore settings,
    GameLaunchProfile profile,
  ) async {
    final gIdle = await settings.getBool(kGlobalIdleEnabled, def: false);
    final gThresh = await settings.getInt(kGlobalIdleThresholdSec, 300);
    final gMute = await settings.getBool(kGlobalBgMuteEnabled, def: false);
    return (
      idleEnabled:
          !profile.autoPlayExempt && (profile.idlePauseOverride ?? gIdle),
      idleThresholdSec:
          (profile.idleThresholdSecOverride ?? gThresh).clamp(30, 7200),
      autoPlayExempt: profile.autoPlayExempt,
      backgroundMuteEnabled: profile.backgroundMuteOverride ?? gMute,
    );
  }
}
