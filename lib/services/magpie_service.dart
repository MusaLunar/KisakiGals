/// Magpie 无头超分引擎宿主服务与 ScalingModes 预设目录管理。
///
/// 通过 stdin/stdout JSON-lines IPC 驱动随插件自编译的纯无头 `MagpieCoreHost.exe`
/// （基于 Blinue/Magpie `Magpie.Core`，零 WinUI 窗口、零额外托盘图标），实现：
/// - 启动游戏后延迟稳定自动超分（自动过滤 < 400×300 启动器弹窗）
/// - 会话期间全局热键（默认 Win+Alt+A）或详情页按钮随时开关超分
/// - 失焦切回自动恢复超分
/// - F12 游玩路径优先截取超分后的高清 PNG（超时自动回退原始窗口）
/// - 游戏退出或应用退出时彻底关闭后台渲染进程
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'plugin_system.dart';
import 'process_monitor.dart';
import 'window_capture.dart';

/// 单条 Magpie 超分预设（包含结构化分组标题与完整原生 `effects` 管线）。
class MagpiePreset {
  final String id;
  final String group;
  final String title;
  final String subtitle;
  final String rawName;
  final List<Map<String, dynamic>> effects;

  const MagpiePreset({
    required this.id,
    required this.group,
    required this.title,
    this.subtitle = '',
    this.rawName = '',
    required this.effects,
  });

  String get displayLabel =>
      subtitle.isEmpty ? title : '$title · $subtitle';

  Map<String, dynamic> toJson() => {
        'id': id,
        'group': group,
        'title': title,
        if (subtitle.isNotEmpty) 'subtitle': subtitle,
        if (rawName.isNotEmpty) 'rawName': rawName,
        'effects': effects,
      };
}

/// 预设加载、清洗解析与自定义 `ScalingModes.json` 导入管理。
class MagpiePresetCatalog {
  static const String defaultPresetId = 'gal_high';

  /// 解析 Magpie `ScalingModes.json`（兼容原生导出的长横线注释格式与结构化格式），
  /// 自动跳过无 `effects` 字段的纯分隔占位条目。
  static List<MagpiePreset> parseScalingModesJson(String rawJson) {
    final decoded = jsonDecode(rawJson);
    final rawList = switch (decoded) {
      Map map when map['scalingModes'] is List => map['scalingModes'] as List,
      List list => list,
      _ => const <dynamic>[],
    };

    final result = <MagpiePreset>[];
    final usedIds = <String>{};

    for (var i = 0; i < rawList.length; i++) {
      final item = rawList[i];
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);

      final rawEffects = map['effects'];
      if (rawEffects is! List || rawEffects.isEmpty) continue;
      final effects = <Map<String, dynamic>>[
        for (final ef in rawEffects)
          if (ef is Map && (ef['name'] ?? '').toString().trim().isNotEmpty)
            Map<String, dynamic>.from(ef),
      ];
      if (effects.isEmpty) continue;

      // 优先读取结构化字段，其次从 Magpie 原始 `name` 自动清洗分组与副标题
      final structuredId = (map['id'] ?? '').toString().trim();
      final structuredTitle = (map['title'] ?? '').toString().trim();
      final structuredGroup = (map['group'] ?? '').toString().trim();
      final structuredSub = (map['subtitle'] ?? '').toString().trim();
      final rawName =
          (map['rawName'] ?? map['name'] ?? structuredTitle).toString().trim();

      String title;
      String subtitle;
      String group;

      if (structuredTitle.isNotEmpty) {
        title = structuredTitle;
        subtitle = structuredSub;
        group = structuredGroup.isNotEmpty ? structuredGroup : '自定义预设';
      } else {
        final parsed = _cleanRawModeName(rawName, effects);
        title = parsed.title;
        subtitle = parsed.subtitle;
        group = parsed.group;
      }

      if (title.isEmpty) continue;
      var id = structuredId.isNotEmpty
          ? structuredId
          : _slugify(title, fallbackIndex: i);
      if (!usedIds.add(id)) {
        var suffix = 2;
        while (!usedIds.add('${id}_$suffix')) {
          suffix++;
        }
        id = '${id}_$suffix';
      }

      result.add(MagpiePreset(
        id: id,
        group: group,
        title: title,
        subtitle: subtitle,
        rawName: rawName,
        effects: effects,
      ));
    }

    return result;
  }

  static ({String group, String title, String subtitle}) _cleanRawModeName(
    String rawName,
    List<Map<String, dynamic>> effects,
  ) {
    final trimmed = rawName.trim();
    // 提取末尾全角/半角括号里的推荐显卡与分辨率说明作为副标题
    var mainPart = trimmed;
    var subtitle = '';
    final parenMatch =
        RegExp(r'[（(]([^（）()]+)[）)]\s*$').firstMatch(mainPart);
    if (parenMatch != null) {
      subtitle = parenMatch.group(1)!.trim();
      mainPart = mainPart.substring(0, parenMatch.start).trim();
    }

    // 拆解长横线分隔符（如 "超高档位-------4060台式机最佳“平衡”--------"）
    final segments = mainPart
        .split(RegExp(r'-{2,}'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final title = segments.isEmpty
        ? mainPart.replaceAll(RegExp(r'-{2,}'), ' ').trim()
        : (segments.length == 1
            ? segments.first
            : '${segments.first}（${segments.sublist(1).join(' · ')}）');

    final lower = trimmed.toLowerCase();
    final isAnime4K = effects.any(
      (e) => (e['name'] ?? '').toString().toLowerCase().contains('anime4k'),
    );
    String group;
    if (trimmed.contains('4080') ||
        trimmed.contains('至尊') ||
        trimmed.contains('终极') ||
        trimmed.contains('超级')) {
      group = 'Galgame 旗舰区（4K 加强）';
    } else if (trimmed.contains('轻量') || trimmed.contains('低锐化')) {
      group = 'Galgame 能效区（1080p / 低配）';
    } else if (trimmed.contains('档位') ||
        trimmed.contains('超分到4K') ||
        (isAnime4K && trimmed != 'Anime4K')) {
      group = 'Galgame 性能区（主流首选）';
    } else if (lower == 'fsr' ||
        lower == 'lanczos' ||
        lower == 'fsrcnnx' ||
        lower == 'acnet' ||
        lower == 'anime4k' ||
        lower.contains('crt') ||
        lower.contains('integer')) {
      group = '通用预设';
    } else {
      group = '自定义预设';
    }

    return (group: group, title: title, subtitle: subtitle);
  }

  static String _slugify(String title, {required int fallbackIndex}) {
    final ascii = title
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (ascii.length >= 2) return 'custom_$ascii';
    return 'custom_mode_${fallbackIndex + 1}';
  }

  /// 读取当前生效的超分预设列表：优先使用用户导入的 `custom_scaling_modes.json`，
  /// 否则读取插件自带的 `presets/scaling_modes.json`，兜底内置核心列表。
  static List<MagpiePreset> loadForPlugin(PluginManager plugins) {
    final rt = plugins.resolveMagpieRuntime();
    if (rt.installed) {
      for (final path in [rt.customPresetsPath, rt.bundledPresetsPath]) {
        if (path.isEmpty) continue;
        final f = File(path);
        if (!f.existsSync()) continue;
        try {
          final parsed = parseScalingModesJson(f.readAsStringSync());
          if (parsed.isNotEmpty) return parsed;
        } catch (_) {}
      }
    }
    return kBuiltInFallbackPresets;
  }

  static bool hasCustomTemplate(PluginManager plugins) {
    final rt = plugins.resolveMagpieRuntime();
    return rt.installed &&
        rt.customPresetsPath.isNotEmpty &&
        File(rt.customPresetsPath).existsSync();
  }

  /// 导入自定义 Magpie `ScalingModes.json` 到插件目录。
  static Future<({bool ok, int count, String message})> importCustomTemplate(
    PluginManager plugins,
    String sourcePath,
  ) async {
    final rt = plugins.resolveMagpieRuntime();
    if (!rt.installed) {
      return (ok: false, count: 0, message: '请先安装 Magpie 无头超分引擎插件');
    }
    final src = File(sourcePath);
    if (!src.existsSync()) {
      return (ok: false, count: 0, message: '找不到所选 ScalingModes.json 文件');
    }
    try {
      final text = await src.readAsString();
      final parsed = parseScalingModesJson(text);
      if (parsed.isEmpty) {
        return (
          ok: false,
          count: 0,
          message: '文件中未找到有效的超分预设（缺少 scalingModes / effects）',
        );
      }
      final payload = {
        'schemaVersion': 1,
        'defaultPresetId': parsed.first.id,
        'scalingModes': [for (final m in parsed) m.toJson()],
      };
      final dst = File(rt.customPresetsPath);
      dst.parent.createSync(recursive: true);
      await dst.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
        flush: true,
      );
      return (
        ok: true,
        count: parsed.length,
        message: '已导入 ${parsed.length} 套自定义 Magpie 超分预设',
      );
    } catch (e) {
      return (ok: false, count: 0, message: '解析 ScalingModes.json 失败：$e');
    }
  }

  /// 删除自定义模板，恢复插件内置的 19 套 Galgame 预设。
  static Future<void> resetCustomTemplate(PluginManager plugins) async {
    final rt = plugins.resolveMagpieRuntime();
    if (!rt.installed || rt.customPresetsPath.isEmpty) return;
    final f = File(rt.customPresetsPath);
    if (f.existsSync()) {
      await f.delete();
    }
  }

  static MagpiePreset resolvePreset(
    List<MagpiePreset> catalog, {
    String? preferredId,
    String? fallbackId,
  }) {
    final list = catalog.isNotEmpty ? catalog : kBuiltInFallbackPresets;
    for (final want in [preferredId, fallbackId, defaultPresetId]) {
      final w = (want ?? '').trim();
      if (w.isEmpty) continue;
      for (final item in list) {
        if (item.id == w || item.title == w || item.rawName == w) {
          return item;
        }
      }
    }
    return list.first;
  }

  /// 离线或单测环境的精简内置兜底预设。
  static const List<MagpiePreset> kBuiltInFallbackPresets = [
    MagpiePreset(
      id: 'gal_high',
      group: 'Galgame 性能区（主流首选）',
      title: '高档位（4060 笔记本平衡）',
      subtitle: '推荐 1080p/2K · 画质 85 分 · GPU 负载中',
      effects: [
        {'name': r'Anime4K\Anime4K_Upscale_S'},
        {
          'name': 'Bicubic',
          'scalingType': 1,
          'scale': {'x': 1.0, 'y': 1.0},
        },
        {'name': r'Anime4K\Anime4K_Restore_Soft_M'},
      ],
    ),
    MagpiePreset(
      id: 'gal_ultra_high',
      group: 'Galgame 性能区（主流首选）',
      title: '超高档位（4060 台式机平衡）',
      subtitle: '推荐 2K/2.5K · 画质 95 分 · GPU 负载高',
      effects: [
        {'name': r'Anime4K\Anime4K_Upscale_VL'},
        {
          'name': 'Lanczos',
          'scalingType': 1,
          'scale': {'x': 1.0, 'y': 1.0},
        },
        {'name': r'Anime4K\Anime4K_Restore_VL'},
      ],
    ),
    MagpiePreset(
      id: 'a4k_lite',
      group: 'Galgame 能效区（1080p / 低配）',
      title: 'A4K 轻量化',
      subtitle: '推荐 1080p · 约 60% 清晰度 · GPU 负载较低',
      effects: [
        {
          'name': 'Bicubic',
          'scalingType': 1,
          'scale': {'x': 1.0, 'y': 1.0},
        },
        {'name': r'Anime4K\Anime4K_Restore_S'},
      ],
    ),
    MagpiePreset(
      id: 'fsr',
      group: '通用预设',
      title: 'AMD FSR',
      subtitle: 'EASU + RCAS 锐化，通用低耗',
      effects: [
        {
          'name': r'FSR\FSR_EASU',
          'scalingType': 1,
          'scale': {'x': 1.0, 'y': 1.0},
        },
        {
          'name': r'FSR\FSR_RCAS',
          'parameters': {'sharpness': 0.87},
        },
      ],
    ),
    MagpiePreset(
      id: 'lanczos',
      group: '通用预设',
      title: 'Lanczos',
      subtitle: '经典高质量插值缩放',
      effects: [
        {
          'name': 'Lanczos',
          'scalingType': 1,
          'scale': {'x': 1.0, 'y': 1.0},
        },
      ],
    ),
  ];
}

enum MagpieRuntimeState { idle, starting, scaling, error }

typedef MagpieProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
});

/// 管理无头 `MagpieCoreHost.exe` 子进程生命周期、自动超分、失焦恢复与高清截图。
class MagpieUpscalerService {
  final PluginManager plugins;
  final String tempRootDir;
  final MagpieProcessStarter _startProcess;
  final int? Function(Set<int> pids, {int minWidth, int minHeight})
      _findWindowHandle;
  final int Function() _foregroundPid;

  final ValueNotifier<MagpieRuntimeState> stateNotifier =
      ValueNotifier<MagpieRuntimeState>(MagpieRuntimeState.idle);

  Process? _hostProc;
  StreamSubscription<String>? _stdoutSub;
  Completer<void>? _readyCompleter;
  Timer? _autoScaleTimer;
  Timer? _autoRestoreTimer;
  Directory? _shotsDir;

  int? _sessionGameId;
  bool _sessionAutoScale = false;
  String _sessionPresetOverride = '';
  Set<int> Function()? _getGamePids;
  void Function(String message, {bool error})? _onNotify;

  int? _activeTargetHwnd;
  DateTime? _windowFirstSeenAt;
  bool _autoScaleDoneForSession = false;
  bool _manuallyStopped = false;
  bool _wantRestoreOnRefocus = false;
  int _sessionEpoch = 0;

  MagpieUpscalerService(
    this.plugins, {
    required this.tempRootDir,
    MagpieProcessStarter? startProcess,
    int? Function(Set<int> pids, {int minWidth, int minHeight})?
        findWindowHandle,
    int Function()? foregroundPidFn,
  })  : _startProcess = startProcess ?? _defaultStartProcess,
        _findWindowHandle =
            findWindowHandle ?? WindowCaptureService.findGameWindowHandle,
        _foregroundPid = foregroundPidFn ?? foregroundPid;

  static Future<Process> _defaultStartProcess(
    String exe,
    List<String> args, {
    String? workingDirectory,
  }) =>
      Process.start(
        exe,
        args,
        workingDirectory: workingDirectory,
        runInShell: false,
      );

  MagpieRuntimeState get state => stateNotifier.value;
  bool get isScaling => state == MagpieRuntimeState.scaling;
  int? get activeHostPid =>
      (_hostProc != null && isScaling) ? _hostProc!.pid : null;
  int? get activeTargetHwnd => _activeTargetHwnd;
  int? get sessionGameId => _sessionGameId;

  /// 当前插件配置的全局超分开关热键（插件未启用时返回空串）。
  String currentHotkey() {
    final rt = plugins.resolveMagpieRuntime();
    if (!rt.installed || !rt.enabled) return '';
    return (rt.config['hotkey'] ?? 'Win+Alt+A').toString().trim();
  }

  /// 是否开启「F12 游玩路径优先截取超分高清画面」。
  bool get preferHdScreenshot {
    final rt = plugins.resolveMagpieRuntime();
    if (!rt.installed || !rt.enabled) return false;
    return rt.config['hd_screenshot'] != false;
  }

  /// 绑定到新启动的游戏会话。
  void attachToSession({
    required int gameId,
    required bool autoScale,
    required String presetIdOverride,
    required Set<int> Function() getGamePids,
    required void Function(String msg, {bool error}) onNotify,
  }) {
    unawaited(detachSession());
    _sessionEpoch++;
    _sessionGameId = gameId;
    _sessionAutoScale = autoScale;
    _sessionPresetOverride = presetIdOverride.trim();
    _getGamePids = getGamePids;
    _onNotify = onNotify;
    _windowFirstSeenAt = null;
    _autoScaleDoneForSession = false;
    _manuallyStopped = false;
    _wantRestoreOnRefocus = false;

    if (!autoScale) return;

    final rt = plugins.resolveMagpieRuntime();
    if (!rt.installed || !rt.enabled) {
      onNotify('已为该作品开启 Magpie 超分，但尚未安装或启用「Magpie 无头超分引擎」插件', error: true);
      return;
    }
    if (!rt.runtimeReady) {
      onNotify(
        'Magpie 插件缺少原生引擎 MagpieCoreHost.exe 或着色器目录，请重新从插件市场安装完整包',
        error: true,
      );
      return;
    }

    _startAutoScaleWatcher(_sessionEpoch);
  }

  /// 运行中更新单作超分配置（例如在详情页切换档位或开关）。
  void updateSessionConfig({
    required int gameId,
    bool? autoScale,
    String? presetIdOverride,
  }) {
    if (_sessionGameId != gameId) return;
    if (presetIdOverride != null) {
      _sessionPresetOverride = presetIdOverride.trim();
    }
    if (autoScale != null) {
      _sessionAutoScale = autoScale;
      if (!autoScale && isScaling) {
        unawaited(stopScaling(manual: true));
      } else if (autoScale && !isScaling) {
        _manuallyStopped = false;
        unawaited(startScalingForActiveGame());
      }
    }
  }

  void _startAutoScaleWatcher(int epoch) {
    _autoScaleTimer?.cancel();
    final rt = plugins.resolveMagpieRuntime();
    final delaySec = _asInt(rt.config['startup_delay_sec'], 3).clamp(1, 15);

    _autoScaleTimer = Timer.periodic(const Duration(milliseconds: 500), (t) {
      if (epoch != _sessionEpoch ||
          _sessionGameId == null ||
          !_sessionAutoScale ||
          _autoScaleDoneForSession ||
          _manuallyStopped) {
        t.cancel();
        return;
      }
      final pids = _getGamePids?.call() ?? const <int>{};
      if (pids.isEmpty) return;

      // 自动跳过小于 400×300 的启动器/参数弹窗，等真正的游戏主窗口出现后再倒计时稳定
      final hwnd = _findWindowHandle(pids, minWidth: 400, minHeight: 300);
      if (hwnd == null) return;

      final now = DateTime.now();
      _windowFirstSeenAt ??= now;
      if (now.difference(_windowFirstSeenAt!).inMilliseconds >=
          delaySec * 1000) {
        _autoScaleDoneForSession = true;
        t.cancel();
        unawaited(startScalingForActiveGame(preferredHwnd: hwnd));
      }
    });
  }

  void _startAutoRestoreWatcher(int epoch) {
    _autoRestoreTimer?.cancel();
    _autoRestoreTimer = Timer.periodic(const Duration(milliseconds: 800), (t) {
      if (epoch != _sessionEpoch ||
          _sessionGameId == null ||
          !_wantRestoreOnRefocus ||
          _manuallyStopped ||
          isScaling) {
        t.cancel();
        return;
      }
      final pids = _getGamePids?.call() ?? const <int>{};
      if (pids.isEmpty) return;
      final fg = _foregroundPid();
      if (!pids.contains(fg)) return;
      final hwnd = _findWindowHandle(pids, minWidth: 400, minHeight: 300);
      if (hwnd == null) return;
      _wantRestoreOnRefocus = false;
      t.cancel();
      unawaited(startScalingForActiveGame(preferredHwnd: hwnd, silent: true));
    });
  }

  Future<bool> toggleScalingForActiveGame() async {
    if (isScaling || state == MagpieRuntimeState.starting) {
      await stopScaling(manual: true);
      return false;
    }
    _manuallyStopped = false;
    return startScalingForActiveGame();
  }

  Future<bool> startScalingForActiveGame({
    int? preferredHwnd,
    bool silent = false,
  }) async {
    final rt = plugins.resolveMagpieRuntime();
    if (!rt.installed || !rt.enabled) {
      if (!silent) {
        _onNotify?.call('请先在「设置 → 插件与关于」安装并启用 Magpie 无头超分引擎插件',
            error: true);
      }
      return false;
    }
    if (!rt.runtimeReady) {
      if (!silent) {
        _onNotify?.call('Magpie 无头核心未就绪（缺少 MagpieCoreHost.exe 或 effects 着色器）',
            error: true);
      }
      return false;
    }

    final pids = _getGamePids?.call() ?? const <int>{};
    final hwnd = preferredHwnd ??
        _findWindowHandle(pids, minWidth: 400, minHeight: 300) ??
        _findWindowHandle(pids, minWidth: 120, minHeight: 80);
    if (hwnd == null) {
      if (!silent) {
        _onNotify?.call('未检测到可超分的游戏窗口（请确保游戏主窗口已打开且未最小化）', error: true);
      }
      return false;
    }

    final okHost = await _ensureHostProcess(rt.hostExePath);
    if (!okHost) {
      if (!silent) {
        _onNotify?.call('无法启动 Magpie 无头超分进程', error: true);
      }
      return false;
    }

    final catalog = MagpiePresetCatalog.loadForPlugin(plugins);
    final defaultPresetId =
        (rt.config['default_preset'] ?? MagpiePresetCatalog.defaultPresetId)
            .toString();
    final preset = MagpiePresetCatalog.resolvePreset(
      catalog,
      preferredId: _sessionPresetOverride,
      fallbackId: defaultPresetId,
    );

    final shotsDir = await _ensureShotsDir();
    final captureMethod = _captureMethodCode(
      (rt.config['capture_method'] ?? 'wgc').toString(),
    );
    final windowedMode = rt.config['windowed_mode'] == true;
    final allowMaximized = rt.config['allow_maximized'] != false;
    final maxFps = _asInt(rt.config['max_frame_rate'], 0);

    _activeTargetHwnd = hwnd;
    stateNotifier.value = MagpieRuntimeState.starting;

    _sendCommand({
      'cmd': 'start',
      'hwnd': hwnd,
      'force': true,
      'captureMethod': captureMethod,
      'windowedMode': windowedMode,
      'allowScalingMaximized': allowMaximized,
      'adjustCursorSpeed': true,
      'keepScreenOn': true,
      if (maxFps >= 10) 'maxFrameRate': maxFps,
      'screenshotsDir': shotsDir.path,
      'screenshotFilenameTemplate': 'kisaki_shot',
      'effects': preset.effects,
    });

    if (!silent) {
      _onNotify?.call('Magpie 超分已启动：${preset.title}');
    }
    return true;
  }

  Future<void> stopScaling({bool manual = false}) async {
    if (manual) {
      _manuallyStopped = true;
      _wantRestoreOnRefocus = false;
      _autoRestoreTimer?.cancel();
    }
    if (_hostProc != null) {
      _sendCommand({'cmd': 'stop'});
    }
    if (state != MagpieRuntimeState.idle) {
      stateNotifier.value = MagpieRuntimeState.idle;
    }
  }

  /// 超分激活期间通过 `Magpie.Core` 原生 `TakeScreenshot` 保存超分后高清画面。
  /// 成功返回写入后的 [outputPath]；未在超分或超时返回 `null` 以便回退原窗口抓取。
  Future<String?> captureUpscaledScreenshot(String outputPath) async {
    if (!isScaling || _hostProc == null || !preferHdScreenshot) return null;
    final dir = _shotsDir;
    if (dir == null || !dir.existsSync()) return null;

    final before = <String>{
      for (final f in dir.listSync().whereType<File>()) f.path,
    };

    _sendCommand({'cmd': 'screenshot'});

    final deadline = DateTime.now().add(const Duration(milliseconds: 1800));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (!dir.existsSync()) return null;
      final newFiles = dir
          .listSync()
          .whereType<File>()
          .where((f) =>
              !before.contains(f.path) &&
              f.path.toLowerCase().endsWith('.png'))
          .toList();
      if (newFiles.isEmpty) continue;

      final shot = newFiles.first;
      // 稍作等待确保原生 PNG 写盘关闭句柄
      await Future<void>.delayed(const Duration(milliseconds: 60));
      try {
        final target = File(outputPath);
        await target.parent.create(recursive: true);
        await shot.copy(target.path);
        try {
          await shot.delete();
        } catch (_) {}
        return target.path;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Future<Directory> _ensureShotsDir() async {
    if (_shotsDir != null && _shotsDir!.existsSync()) return _shotsDir!;
    final dir = Directory(p.join(tempRootDir, 'magpie_shots'));
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    _shotsDir = dir;
    return dir;
  }

  Future<bool> _ensureHostProcess(String hostExePath) async {
    if (_hostProc != null) return true;
    final exe = File(hostExePath);
    if (!exe.existsSync()) return false;

    final ready = Completer<void>();
    _readyCompleter = ready;
    try {
      final proc = await _startProcess(
        exe.absolute.path,
        const [],
        workingDirectory: exe.parent.path,
      );
      _hostProc = proc;
      _stdoutSub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_onHostStdoutLine);
      unawaited(proc.exitCode.then((_) {
        if (_hostProc == proc) {
          _hostProc = null;
          _stdoutSub?.cancel();
          _stdoutSub = null;
          if (!ready.isCompleted) ready.complete();
          stateNotifier.value = MagpieRuntimeState.idle;
        }
      }));

      await ready.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () {},
      );
      return _hostProc != null;
    } catch (_) {
      _hostProc = null;
      return false;
    }
  }

  void _sendCommand(Map<String, dynamic> cmd) {
    final proc = _hostProc;
    if (proc == null) return;
    try {
      proc.stdin.writeln(jsonEncode(cmd));
    } catch (_) {}
  }

  void _onHostStdoutLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    try {
      final msg = jsonDecode(trimmed);
      if (msg is! Map) return;
      final event = (msg['event'] ?? '').toString();
      switch (event) {
        case 'ready':
          if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
            _readyCompleter!.complete();
          }
        case 'state':
          final st = (msg['state'] ?? 'idle').toString();
          final prev = stateNotifier.value;
          if (st == 'scaling') {
            stateNotifier.value = MagpieRuntimeState.scaling;
          } else if (st == 'waiting') {
            stateNotifier.value = MagpieRuntimeState.starting;
          } else {
            stateNotifier.value = MagpieRuntimeState.idle;
            // 若此前处于超分中且非手动停止（如用户 Alt+Tab 切出），按配置监听切回自动恢复
            final rt = plugins.resolveMagpieRuntime();
            final autoRestore = rt.config['auto_restore'] != false;
            if (prev == MagpieRuntimeState.scaling &&
                autoRestore &&
                !_manuallyStopped &&
                _sessionGameId != null) {
              _wantRestoreOnRefocus = true;
              _startAutoRestoreWatcher(_sessionEpoch);
            }
          }
        case 'error':
          final errMsg = (msg['message'] ?? '超分启动失败').toString();
          stateNotifier.value = MagpieRuntimeState.error;
          _onNotify?.call('Magpie 超分失败：${_friendlyError(errMsg)}', error: true);
      }
    } catch (_) {}
  }

  static String _friendlyError(String code) => switch (code) {
        'InvalidScalingMode' => '超分预设无效或缺少着色器文件',
        'InvalidSourceWindow' => '目标游戏窗口不支持超分',
        'Maximized' => '窗口已最大化，请在插件设置开启「允许缩放已最大化窗口」',
        'LowIntegrityLevel' => '游戏以管理员权限运行，请以管理员身份运行 KisakiGals',
        'CaptureFailed' => '窗口捕获失败，请在插件设置尝试切换 GDI 或 Desktop Duplication',
        'WindowedDesktopDuplication' => '窗口模式不支持 Desktop Duplication，请切换 Graphics Capture',
        _ => code,
      };

  static int _captureMethodCode(String raw) => switch (raw.trim().toLowerCase()) {
        'dd' || 'desktopduplication' => 1,
        'gdi' => 2,
        'dwm' || 'dwmsharedsurface' => 3,
        _ => 0,
      };

  static int _asInt(Object? raw, int def) {
    if (raw is num) return raw.toInt();
    return int.tryParse('$raw') ?? def;
  }

  /// 解除当前游戏会话绑定并优雅关闭后台无头超分进程。
  Future<void> detachSession() async {
    _sessionEpoch++;
    _autoScaleTimer?.cancel();
    _autoScaleTimer = null;
    _autoRestoreTimer?.cancel();
    _autoRestoreTimer = null;
    _sessionGameId = null;
    _sessionAutoScale = false;
    _activeTargetHwnd = null;
    _windowFirstSeenAt = null;
    _wantRestoreOnRefocus = false;
    _manuallyStopped = false;
    _getGamePids = null;

    final proc = _hostProc;
    _hostProc = null;
    final sub = _stdoutSub;
    _stdoutSub = null;
    stateNotifier.value = MagpieRuntimeState.idle;
    if (sub != null) {
      unawaited(sub.cancel());
    }

    if (proc != null) {
      try {
        proc.stdin.writeln('{"cmd":"quit"}');
        await proc.stdin.flush();
        await proc.stdin.close();
      } catch (_) {}
      try {
        await proc.exitCode.timeout(const Duration(milliseconds: 900));
      } catch (_) {
        try {
          proc.kill();
        } catch (_) {}
      }
    }
  }

  Future<void> dispose() async {
    await detachSession();
    stateNotifier.dispose();
  }
}
