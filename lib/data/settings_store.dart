/// 设置与账号存储（settings / accounts 表的类型化封装）。
library;

import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/constants.dart';
import '../core/title_cleaner.dart';

class SettingsStore {
  final Database db;
  final Map<String, String> _cache = {};

  SettingsStore(this.db);

  Future<void>? _loading;

  void invalidateCache() {
    _cache.clear();
    _loading = null;
  }

  // 空设置表也是有效结果。并发首读共用一次查询，失败后允许重试。
  Future<void> _load() => _loading ??= _readSettings();

  Future<void> _readSettings() async {
    try {
      final rows = await db.query('settings');
      for (final r in rows) {
        _cache[r['key'] as String] = (r['value'] ?? '') as String;
      }
    } catch (_) {
      _loading = null;
      rethrow;
    }
  }

  Future<String> getString(String key, String def) async {
    await _load();
    return _cache[key] ?? def;
  }

  /// 返回全部设置键值对副本（诊断脱敏与首次引导判定用）。
  Future<Map<String, String>> all() async {
    await _load();
    return Map<String, String>.from(_cache);
  }

  Future<void> setString(String key, String value) async {
    await _load();
    _cache[key] = value;
    await db.insert('settings', {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<bool> getBool(String key, {bool def = false}) async =>
      (await getString(key, def ? '1' : '0')) == '1';

  Future<void> setBool(String key, bool v) => setString(key, v ? '1' : '0');

  Future<int> getInt(String key, int def) async =>
      int.tryParse(await getString(key, '$def')) ?? def;

  Future<void> setInt(String key, int v) => setString(key, '$v');

  Future<double> getDouble(String key, double def) async =>
      double.tryParse(await getString(key, '$def')) ?? def;

  Future<void> setDouble(String key, double v) => setString(key, '$v');

  Future<List<String>> getStringList(String key, List<String> def) async {
    final s = await getString(key, '');
    if (s.isEmpty) return def;
    try {
      return List<String>.from(jsonDecode(s) as List);
    } catch (_) {
      return def;
    }
  }

  Future<void> setStringList(String key, List<String> v) =>
      setString(key, jsonEncode(v));

  // ---------- 常用设置项 ----------

  static const kThemeMode = 'theme.mode'; // system/light/dark
  static const kPerformanceMode = 'ui.performance_mode'; // 低性能 / 流畅模式
  static const kTrackingMode = 'tracking.mode'; // foreground/elapsed
  static const kAfterLaunch = 'system.after_launch'; // none/minimize
  static const kCloseBehavior = 'system.close'; // exit/minimize_tray
  /// 游戏退出后主程序自动获取焦点 / 恢复前台（true=自动恢复前台，默认 true）
  static const kFocusOnGameExit = 'system.focus_on_game_exit';

  /// 取消游戏置顶持续守护：false=默认仅启动时取消一次，true=游玩期间每 2 秒防游戏重新抢置顶
  static const kKeepDisableTopmost = 'launch.keep_disable_topmost';

  static String disableTopmostKey(int gameId) => 'game.disable_topmost_$gameId';
  static const kNsfwMode = 'nsfw.mode'; // blur/placeholder/show
  static const kEnabledSources = 'sources.enabled';
  static const kDataDir = 'data.dir';
  static const kAutoBackup = 'plugin.auto_backup';

  // 常驻定时备份（参考 ReinaManager 0.30 的调度器）
  static const kBackupAutoEnabled = 'backup.auto_enabled';
  static const kBackupAutoHours = 'backup.auto_interval_hours';
  static const kBackupOnExit = 'backup.on_exit';
  static const kBackupExitMinHours = 'backup.exit_min_hours';
  static const kBackupLastSuccess = 'backup.last_success_at';
  static const kBackupLastAttempt = 'backup.last_attempt_at';
  static const kBackupKeep = 'plugin.backup_keep';

  // AI 助手（OpenAI 兼容端点）
  static const kAiBaseUrl = 'ai.baseUrl';
  static const kAiApiKey = 'ai.apiKey';
  static const kAiModel = 'ai.model';
  static const kAiMaxTokens = 'ai.maxTokens';

  /// Locale Emulator 的 LEProc.exe 路径（日文游戏转区启动用）
  static const kLePath = 'runtime.le_path';

  /// 游戏库排版（grid=大封面网格 / list=紧凑列表）
  static const kLibraryLayout = 'library.layout';

  /// 探索页排版（grid=大封面网格 / list=紧凑列表）
  static const kDiscoverLayout = 'discover.layout';

  /// 游戏库右侧筛选栏是否展开（工具条上的筛选图标切换）
  static const kLibrarySidebar = 'library.sidebar';

  /// 探索页右侧筛选栏是否展开（与游戏库同一个交互，独立记忆）
  static const kDiscoverSidebar = 'discover.sidebar';

  /// SearchGal 兼容聚合接口地址（可留空只用内置源）
  static const kSearchGalApi = 'search.searchgal_api';

  /// 本机设备标识（无法读取 MachineGuid 时的兜底）
  static const kDeviceId = 'device.id';

  /// 已知库根目录（JSON 数组），换机后据此重定位游戏路径
  static const kLibraryRoots = 'library.roots';

  /// 存档备份保留份数
  static const kSaveBackupKeep = 'save.backup_keep';

  /// 游玩路径全局截图热键（如 'F12' / 'F11' / 'F9' / 'PrintScreen'）
  static const kScreenshotHotkey = 'play_path.hotkey';

  /// 外观强调色来源：system（跟随 Windows）/ sakura / lavender / azure
  static const kAccentPreset = 'appearance.accent_preset';

  /// 窗口材质效果：mica / tabbed / acrylic / solid
  static const kBackdropEffect = 'appearance.backdrop_effect';

  /// 插件市场下载源 / GitHub 加速镜像：auto / direct / ghfast / ghproxy / jsdelivr
  static const kPluginMirror = 'plugin.download_mirror';

  /// 自定义插件聚合索引 URL（留空使用官方聚合仓库 index.json）
  static const kPluginRegistryUrl = 'plugin.registry_url';

  /// 多源按字段优先级策略 JSON（KG-06）
  static const kFieldSourcePolicy = 'scraping.field_source_policy';

  Future<FieldSourcePolicy> fieldSourcePolicy() async {
    final raw = await getString(kFieldSourcePolicy, '');
    if (raw.trim().isEmpty) return FieldSourcePolicy.defaultPolicy;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return FieldSourcePolicy.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return FieldSourcePolicy.defaultPolicy;
  }

  Future<void> setFieldSourcePolicy(FieldSourcePolicy policy) =>
      setString(kFieldSourcePolicy, jsonEncode(policy.toJson()));

  Future<AccentPreset> accentPreset() async => AccentPreset.fromId(
      await getString(kAccentPreset, AccentPreset.system.id));

  Future<BackdropEffectPref> backdropEffect() async =>
      BackdropEffectPref.fromId(
        await getString(kBackdropEffect, BackdropEffectPref.mica.id),
      );

  Future<ThemeModePref> themeMode() async {
    final s = await getString(kThemeMode, 'system');
    return ThemeModePref.values
        .firstWhere((e) => e.id == s, orElse: () => ThemeModePref.system);
  }

  /// 单作 Magpie 超分开关（`game.magpie_enabled_<id>`）
  static String magpieEnabledKey(int gameId) => 'game.magpie_enabled_$gameId';

  /// 单作 Magpie 超分档位覆写（`game.magpie_preset_<id>`，空串表示跟随插件默认）
  static String magpiePresetKey(int gameId) => 'game.magpie_preset_$gameId';

  Future<bool> disableTopmostForGame(int gameId) =>
      getBool(disableTopmostKey(gameId), def: false);

  Future<void> setDisableTopmostForGame(int gameId, bool value) =>
      setBool(disableTopmostKey(gameId), value);

  Future<bool> magpieEnabledForGame(int gameId) =>
      getBool(magpieEnabledKey(gameId), def: false);

  Future<void> setMagpieEnabledForGame(int gameId, bool value) =>
      setBool(magpieEnabledKey(gameId), value);

  Future<String> magpiePresetForGame(int gameId) =>
      getString(magpiePresetKey(gameId), '');

  Future<void> setMagpiePresetForGame(int gameId, String presetId) =>
      setString(magpiePresetKey(gameId), presetId.trim());

  Future<bool> keepDisableTopmost() =>
      getBool(kKeepDisableTopmost, def: false);

  Future<TimeTrackingMode> trackingMode() async {
    final s = await getString(kTrackingMode, 'foreground');
    return s == 'elapsed'
        ? TimeTrackingMode.elapsed
        : TimeTrackingMode.foreground;
  }
}

enum ThemeModePref { system, light, dark }

extension ThemeModePrefId on ThemeModePref {
  String get id => switch (this) {
        ThemeModePref.system => 'system',
        ThemeModePref.light => 'light',
        ThemeModePref.dark => 'dark',
      };
}

class AccountStore {
  final Database db;
  AccountStore(this.db);

  Future<Map<String, String>> tokens(List<String> platforms) async {
    if (platforms.isEmpty) return {};
    final params = List.filled(platforms.length, '?').join(',');
    final rows = await db.query('accounts',
        columns: ['platform', 'token'],
        where: 'platform IN ($params)',
        whereArgs: platforms);
    return {
      for (final name in platforms) name: '',
      for (final row in rows)
        row['platform'] as String: (row['token'] ?? '') as String,
    };
  }

  Future<String?> token(String platform) async {
    final rows = await db.query('accounts',
        where: 'platform = ?', whereArgs: [platform], limit: 1);
    if (rows.isEmpty) return null;
    final t = (rows.first['token'] ?? '') as String;
    return t.isEmpty ? null : t;
  }

  Future<void> setToken(String platform, String? token,
      {Map<String, dynamic> extra = const {}}) async {
    await db.insert(
        'accounts',
        {
          'platform': platform,
          'token': token ?? '',
          'extra': jsonEncode(extra),
          'verified_at': token == null ? '' : DateTime.now().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Map<String, dynamic>> info(String platform) async {
    final rows = await db.query('accounts',
        where: 'platform = ?', whereArgs: [platform], limit: 1);
    if (rows.isEmpty) return {};
    final s = (rows.first['extra'] ?? '') as String;
    try {
      return Map<String, dynamic>.from(jsonDecode(s) as Map);
    } catch (_) {
      return {};
    }
  }
}

enum AccentPreset {
  system('system', '跟随系统'),
  sakura('sakura', '绯樱'),
  lavender('lavender', '薰衣草'),
  azure('azure', 'Win11 天蓝');

  final String id;
  final String label;
  const AccentPreset(this.id, this.label);

  static AccentPreset fromId(String raw) => AccentPreset.values.firstWhere(
        (e) => e.id == raw,
        orElse: () => AccentPreset.system,
      );
}

enum BackdropEffectPref {
  mica('mica', 'Mica 云母'),
  tabbed('tabbed', 'Tabbed 透通云母'),
  acrylic('acrylic', 'Acrylic 亚克力'),
  solid('solid', '纯色底面');

  final String id;
  final String label;
  const BackdropEffectPref(this.id, this.label);

  static BackdropEffectPref fromId(String raw) =>
      BackdropEffectPref.values.firstWhere(
        (e) => e.id == raw,
        orElse: () => BackdropEffectPref.mica,
      );
}
