/// 离开空闲探测与按进程切后台静音协调器（KG-02）。
///
/// 设计约束：
/// - 空闲检测通过 Win32 `GetLastInputInfo` 实现，支持自动播放豁免；
/// - 切后台静音严格按目标游戏 PID 操作音频会话，不触碰其他程序；
/// - 静音前记录每个 PID 原先的静音状态，切回游戏、音频设备变化或退出追踪时精确恢复原状。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

/// 读取系统距最近一次键鼠输入的空闲秒数（非 Windows 返回 0）。
int querySystemIdleSeconds() {
  if (!Platform.isWindows) return 0;
  try {
    return using((arena) {
      final info = arena<win.LASTINPUTINFO>();
      info.ref.cbSize = sizeOf<win.LASTINPUTINFO>();
      if (win.GetLastInputInfo(info) == 0) return 0;
      final nowTicks = win.GetTickCount();
      final lastTicks = info.ref.dwTime;
      final diffMs = (nowTicks - lastTicks) & 0xFFFFFFFF;
      return diffMs ~/ 1000;
    });
  } catch (_) {
    return 0;
  }
}

/// 按进程控制静音的抽象接口（生产走 WASAPI CoreAudio，测试可注入内存替身）。
abstract interface class ProcessAudioController {
  /// 读取指定 PID 的当前静音状态；未找到音频会话时返回 null。
  bool? getProcessMute(int pid);

  /// 设置指定 PID 的静音状态；返回是否成功命中并写入。
  bool setProcessMute(int pid, bool muted);
}

/// Windows CoreAudio (WASAPI) 按进程音频会话静音控制器。
///
/// 每次操作均实时查询默认渲染端点的 `IAudioSessionManager2`，自动兼容默认音频设备热切换；
/// 任何 COM 异常均安全降级返回 null/false，绝不崩溃宿主进程。
class WindowsWasapiAudioController implements ProcessAudioController {
  static const _clsidMMDeviceEnumerator =
      '{BCDE0395-E52F-467C-8E3D-C4579291692E}';
  static const _iidIMMDeviceEnumerator =
      '{A95664D2-9614-4F35-A746-DE8DB63617E6}';
  static const _iidIAudioSessionManager2 =
      '{77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F}';
  static const _iidIAudioSessionControl2 =
      '{BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D}';
  static const _iidISimpleAudioVolume =
      '{87CE5498-68D6-44E5-9215-6DA47EF883D8}';

  @override
  bool? getProcessMute(int pid) {
    if (!Platform.isWindows || pid <= 0) return null;
    bool? result;
    _withSessionForPid(pid, (vol) {
      final out = calloc<Int32>();
      try {
        if (win.SUCCEEDED(vol.getMute(out))) {
          result = out.value != 0;
        }
      } finally {
        calloc.free(out);
      }
    });
    return result;
  }

  @override
  bool setProcessMute(int pid, bool muted) {
    if (!Platform.isWindows || pid <= 0) return false;
    var ok = false;
    _withSessionForPid(pid, (vol) {
      final hr = vol.setMute(muted ? win.TRUE : win.FALSE, nullptr);
      if (win.SUCCEEDED(hr)) ok = true;
    });
    return ok;
  }

  void _withSessionForPid(int targetPid, void Function(win.ISimpleAudioVolume vol) fn) {
    final hrInit = win.CoInitializeEx(nullptr, win.COINIT_APARTMENTTHREADED);
    final shouldUninit = win.SUCCEEDED(hrInit);
    win.IMMDeviceEnumerator? enumerator;
    win.IMMDevice? device;
    win.IAudioSessionManager2? mgr;
    win.IAudioSessionEnumerator? sessionEnum;
    try {
      final pEnum = calloc<win.COMObject>();
      final hr = win.CoCreateInstance(
        win.GUIDFromString(_clsidMMDeviceEnumerator),
        nullptr,
        win.CLSCTX_ALL,
        win.GUIDFromString(_iidIMMDeviceEnumerator),
        pEnum.cast(),
      );
      if (win.FAILED(hr)) {
        calloc.free(pEnum);
        return;
      }
      enumerator = win.IMMDeviceEnumerator(pEnum);
      final ppDev = calloc<Pointer<win.COMObject>>();
      try {
        // eRender = 0, eConsole = 0
        if (win.FAILED(enumerator.getDefaultAudioEndpoint(0, 0, ppDev))) {
          return;
        }
        device = win.IMMDevice(ppDev.value);
      } finally {
        calloc.free(ppDev);
      }

      final ppMgr = calloc<Pointer<win.COMObject>>();
      final iidMgr = win.GUIDFromString(_iidIAudioSessionManager2);
      try {
        if (win.FAILED(device.activate(iidMgr, win.CLSCTX_ALL, nullptr, ppMgr))) {
          return;
        }
        mgr = win.IAudioSessionManager2(ppMgr.value);
      } finally {
        calloc.free(ppMgr);
        calloc.free(iidMgr);
      }

      final ppEnum = calloc<Pointer<win.COMObject>>();
      try {
        if (win.FAILED(mgr.getSessionEnumerator(ppEnum))) return;
        sessionEnum = win.IAudioSessionEnumerator(ppEnum.value);
      } finally {
        calloc.free(ppEnum);
      }

      final pCount = calloc<Int32>();
      var count = 0;
      try {
        if (win.SUCCEEDED(sessionEnum.getCount(pCount))) {
          count = pCount.value;
        }
      } finally {
        calloc.free(pCount);
      }

      final iidCtrl2 = win.GUIDFromString(_iidIAudioSessionControl2);
      final iidVol = win.GUIDFromString(_iidISimpleAudioVolume);
      try {
        for (var i = 0; i < count; i++) {
          final ppCtrl = calloc<Pointer<win.COMObject>>();
          win.IAudioSessionControl? ctrl;
          win.IAudioSessionControl2? ctrl2;
          win.ISimpleAudioVolume? vol;
          try {
            if (win.FAILED(sessionEnum.getSession(i, ppCtrl))) continue;
            ctrl = win.IAudioSessionControl(ppCtrl.value);
            final ppCtrl2 = calloc<Pointer<win.COMObject>>();
            try {
              if (win.FAILED(ctrl.queryInterface(iidCtrl2, ppCtrl2))) continue;
              ctrl2 = win.IAudioSessionControl2(ppCtrl2.value);
            } finally {
              calloc.free(ppCtrl2);
            }
            final pPid = calloc<Uint32>();
            var sessionPid = 0;
            try {
              if (win.SUCCEEDED(ctrl2.getProcessId(pPid))) {
                sessionPid = pPid.value;
              }
            } finally {
              calloc.free(pPid);
            }
            if (sessionPid != targetPid) continue;
            final ppVol = calloc<Pointer<win.COMObject>>();
            try {
              if (win.FAILED(ctrl.queryInterface(iidVol, ppVol))) continue;
              vol = win.ISimpleAudioVolume(ppVol.value);
              fn(vol);
            } finally {
              calloc.free(ppVol);
            }
          } finally {
            vol?.release();
            ctrl2?.release();
            ctrl?.release();
            calloc.free(ppCtrl);
          }
        }
      } finally {
        calloc.free(iidCtrl2);
        calloc.free(iidVol);
      }
    } catch (_) {
      // 安全降级：设备无声卡或服务不可用时不影响游戏计时
    } finally {
      sessionEnum?.release();
      mgr?.release();
      device?.release();
      enumerator?.release();
      if (shouldUninit) win.CoUninitialize();
    }
  }
}

/// 切后台静音状态机：
/// - 切后台时仅对当前跟踪的游戏 PID 静音，并记录每个 PID 原先的静音状态；
/// - 若游戏原先已被用户静音，切回前台或退出追踪时保持静音，绝不擅自取消原静音；
/// - 切回前台或会话结束时，精准恢复所有被本协调器修改过的 PID。
class BackgroundMuteCoordinator {
  final ProcessAudioController controller;
  final Map<int, bool> _originalMuteByPid = {};
  bool _mutedByUs = false;

  BackgroundMuteCoordinator(this.controller);

  bool get isMutedByCoordinator => _mutedByUs;

  /// 根据当前游戏是否在前台同步静音状态。
  void update({
    required bool enabled,
    required bool isForeground,
    required Set<int> gamePids,
  }) {
    if (!enabled || isForeground) {
      restoreAll();
      return;
    }
    if (gamePids.isEmpty) return;
    var anyApplied = false;
    for (final pid in gamePids) {
      if (!_originalMuteByPid.containsKey(pid)) {
        final orig = controller.getProcessMute(pid);
        if (orig == null) continue;
        _originalMuteByPid[pid] = orig;
      }
      if (_originalMuteByPid[pid] == false) {
        if (controller.setProcessMute(pid, true)) {
          anyApplied = true;
        }
      }
    }
    if (anyApplied || _originalMuteByPid.values.any((orig) => orig == false)) {
      _mutedByUs = true;
    }
  }

  /// 切回游戏、音频设备变更或会话结束时恢复所有已触碰进程的原始静音状态。
  void restoreAll() {
    if (_originalMuteByPid.isEmpty) {
      _mutedByUs = false;
      return;
    }
    for (final entry in _originalMuteByPid.entries) {
      controller.setProcessMute(entry.key, entry.value);
    }
    _originalMuteByPid.clear();
    _mutedByUs = false;
  }
}
