/// 按作品启用的可选手柄到键盘映射协调器（KG-18）。
///
/// 安全与隔离约束：
/// - 默认关闭；未启用/未安装组件时绝不加载 `xinput1_4.dll` 等额外原生模块；
/// - 严格仅在目标游戏进程位于前台时输出映射按键；
/// - 切换到任意其他应用（失焦）时立即停止映射并释放全部按住的合成按键；
/// - 提供快速停用开关 `disableImmediately()`，随时一键停止并清理按键状态。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

import '../data/settings_store.dart';
import 'process_monitor.dart';

/// XInput 标准按键位掩码。
class GamepadButtonMask {
  static const int dpadUp = 0x0001;
  static const int dpadDown = 0x0002;
  static const int dpadLeft = 0x0004;
  static const int dpadRight = 0x0008;
  static const int start = 0x0010;
  static const int back = 0x0020;
  static const int leftShoulder = 0x0100;
  static const int rightShoulder = 0x0200;
  static const int a = 0x1000;
  static const int b = 0x2000;
  static const int x = 0x4000;
  static const int y = 0x8000;
}

/// 单作手柄映射配置（默认关闭，按作品 opt-in）。
class GamepadMappingProfile {
  final bool enabled;

  /// 按键位掩码 -> Win32 虚拟键码 (VK_*)。
  final Map<int, int> bindings;

  const GamepadMappingProfile({
    this.enabled = false,
    this.bindings = defaultGalgameBindings,
  });

  static const Map<int, int> defaultGalgameBindings = {
    GamepadButtonMask.a: 0x0D, // VK_RETURN (下一句)
    GamepadButtonMask.b: 0x1B, // VK_ESCAPE (菜单)
    GamepadButtonMask.x: 0x11, // VK_CONTROL (快进)
    GamepadButtonMask.y: 0x20, // VK_SPACE (隐藏对话框)
    GamepadButtonMask.leftShoulder: 0x21, // VK_PRIOR (PageUp 回看)
    GamepadButtonMask.rightShoulder: 0x09, // VK_TAB (自动播放)
    GamepadButtonMask.dpadUp: 0x26, // VK_UP
    GamepadButtonMask.dpadDown: 0x28, // VK_DOWN
    GamepadButtonMask.dpadLeft: 0x25, // VK_LEFT
    GamepadButtonMask.dpadRight: 0x27, // VK_RIGHT
  };

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'bindings': {
          for (final e in bindings.entries) '${e.key}': e.value,
        },
      };

  static GamepadMappingProfile fromJson(Map<String, dynamic> m) {
    final rawBindings = m['bindings'];
    final map = <int, int>{};
    if (rawBindings is Map) {
      for (final e in rawBindings.entries) {
        final k = int.tryParse(e.key.toString());
        final v = (e.value as num?)?.toInt();
        if (k != null && v != null) map[k] = v;
      }
    }
    return GamepadMappingProfile(
      enabled: m['enabled'] == true,
      bindings: map.isEmpty ? defaultGalgameBindings : map,
    );
  }
}

class GamepadProfileStore {
  static String keyFor(int gameId) => 'game.gamepad_map_$gameId';

  static Future<GamepadMappingProfile> load(
    SettingsStore settings,
    int gameId,
  ) async {
    final raw = await settings.getString(keyFor(gameId), '');
    if (raw.trim().isEmpty) return const GamepadMappingProfile();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return GamepadMappingProfile.fromJson(
          Map<String, dynamic>.from(decoded),
        );
      }
    } catch (_) {}
    return const GamepadMappingProfile();
  }

  static Future<void> save(
    SettingsStore settings,
    int gameId,
    GamepadMappingProfile profile,
  ) =>
      settings.setString(keyFor(gameId), jsonEncode(profile.toJson()));
}

abstract interface class GamepadInputSource {
  /// 读取当前按下的按键掩码（无手柄或读取失败返回 0）。
  int readButtonsMask();
}

abstract interface class SyntheticKeyboardSink {
  void keyDown(int vk);
  void keyUp(int vk);
}

final class _XInputGamepad extends Struct {
  @Uint16()
  external int wButtons;
  @Uint8()
  external int bLeftTrigger;
  @Uint8()
  external int bRightTrigger;
  @Int16()
  external int sThumbLX;
  @Int16()
  external int sThumbLY;
  @Int16()
  external int sThumbRX;
  @Int16()
  external int sThumbRY;
}

final class _XInputState extends Struct {
  @Uint32()
  external int dwPacketNumber;
  external _XInputGamepad gamepad;
}

typedef _XInputGetStateNative = Uint32 Function(
    Uint32 dwUserIndex, Pointer<_XInputState> pState);
typedef _XInputGetStateDart = int Function(
    int dwUserIndex, Pointer<_XInputState> pState);

/// 惰性加载 XInput 的 Windows 手柄输入源：仅在真正启用映射后才打开 DLL。
class WindowsXInputSource implements GamepadInputSource {
  _XInputGetStateDart? _getState;
  bool _loaded = false;
  bool get nativeLoaded => _loaded;

  bool _ensureLoaded() {
    if (_loaded) return _getState != null;
    _loaded = true;
    if (!Platform.isWindows) return false;
    for (final dll in const ['xinput1_4.dll', 'xinput9_1_0.dll']) {
      try {
        final lib = DynamicLibrary.open(dll);
        _getState =
            lib.lookupFunction<_XInputGetStateNative, _XInputGetStateDart>(
                'XInputGetState');
        return true;
      } catch (_) {}
    }
    return false;
  }

  @override
  int readButtonsMask() {
    if (!_ensureLoaded() || _getState == null) return 0;
    return using((arena) {
      final state = arena<_XInputState>();
      for (var i = 0; i < 4; i++) {
        if (_getState!(i, state) == 0) {
          return state.ref.gamepad.wButtons;
        }
      }
      return 0;
    });
  }
}

class Win32KeyboardSink implements SyntheticKeyboardSink {
  @override
  void keyDown(int vk) => _sendKey(vk, keyUp: false);

  @override
  void keyUp(int vk) => _sendKey(vk, keyUp: true);

  void _sendKey(int vk, {required bool keyUp}) {
    if (!Platform.isWindows || vk <= 0) return;
    using((arena) {
      final input = arena<win.INPUT>();
      input.ref.type = win.INPUT_KEYBOARD;
      input.ref.ki.wVk = vk;
      input.ref.ki.dwFlags = keyUp ? win.KEYEVENTF_KEYUP : 0;
      win.SendInput(1, input, sizeOf<win.INPUT>());
    });
  }
}

/// 前台限定手柄映射协调器：失焦即刻停发并抬起全部已按下的合成按键。
class GamepadAdaptationCoordinator {
  final GamepadInputSource Function() _inputFactory;
  final SyntheticKeyboardSink _keyboard;
  final int Function() _foregroundPidProvider;

  GamepadInputSource? _input;
  Timer? _pollTimer;
  Set<int> _targetPids = const {};
  Set<int> Function()? _targetPidsProvider;
  GamepadMappingProfile _profile = const GamepadMappingProfile();
  final Set<int> _heldVks = <int>{};
  bool _active = false;
  bool _suspendedByFocusLoss = false;

  GamepadAdaptationCoordinator({
    GamepadInputSource Function()? inputFactory,
    SyntheticKeyboardSink? keyboard,
    int Function()? foregroundPidProvider,
  })  : _inputFactory = inputFactory ?? WindowsXInputSource.new,
        _keyboard = keyboard ?? Win32KeyboardSink(),
        _foregroundPidProvider = foregroundPidProvider ?? foregroundPid;

  bool get isActive => _active;
  bool get isSuspendedByFocusLoss => _suspendedByFocusLoss;
  bool get inputInitialized => _input != null;
  Set<int> get heldVirtualKeys => Set.unmodifiable(_heldVks);

  /// 仅当 [profile.enabled] 为 true 时启动轮询并按需初始化输入组件；否则零加载。
  void attach({
    required Set<int> targetPids,
    required GamepadMappingProfile profile,
    Set<int> Function()? targetPidsProvider,
    Duration pollInterval = const Duration(milliseconds: 24),
  }) {
    disableImmediately();
    if (!profile.enabled ||
        (targetPids.isEmpty && targetPidsProvider == null)) {
      return;
    }
    _targetPids = Set<int>.from(targetPids);
    _targetPidsProvider = targetPidsProvider;
    _profile = profile;
    _input ??= _inputFactory();
    _active = true;
    _suspendedByFocusLoss = false;
    _pollTimer = Timer.periodic(pollInterval, (_) => pollOnce());
  }

  void updateTargetPids(Set<int> pids) {
    _targetPids = Set<int>.from(pids);
  }

  Set<int> _effectiveTargetPids() {
    final dynamicPids = _targetPidsProvider?.call();
    if (dynamicPids == null || dynamicPids.isEmpty) return _targetPids;
    if (_targetPids.isEmpty) return dynamicPids;
    return {..._targetPids, ...dynamicPids};
  }

  /// 执行单次轮询（供定时器和单元测试直接驱动）。
  void pollOnce() {
    if (!_active || _input == null) return;
    final fgPid = _foregroundPidProvider();
    final activePids = _effectiveTargetPids();
    final isTargetFocused = fgPid > 0 && activePids.contains(fgPid);
    if (!isTargetFocused) {
      if (!_suspendedByFocusLoss || _heldVks.isNotEmpty) {
        _releaseAllHeldKeys();
        _suspendedByFocusLoss = true;
      }
      return;
    }
    _suspendedByFocusLoss = false;

    final mask = _input!.readButtonsMask();
    final desiredVks = <int>{};
    for (final entry in _profile.bindings.entries) {
      if ((mask & entry.key) != 0) {
        desiredVks.add(entry.value);
      }
    }

    // 先释放不再按下的键，再按下新触发的键
    for (final vk in List<int>.from(_heldVks)) {
      if (!desiredVks.contains(vk)) {
        _keyboard.keyUp(vk);
        _heldVks.remove(vk);
      }
    }
    for (final vk in desiredVks) {
      if (_heldVks.add(vk)) {
        _keyboard.keyDown(vk);
      }
    }
  }

  void _releaseAllHeldKeys() {
    for (final vk in List<int>.from(_heldVks)) {
      _keyboard.keyUp(vk);
    }
    _heldVks.clear();
  }

  /// 快速停用：立即释放所有合成按键并停止轮询。
  void disableImmediately() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _releaseAllHeldKeys();
    _active = false;
    _suspendedByFocusLoss = false;
    _targetPids = const {};
    _targetPidsProvider = null;
  }
}
