/// 受控游戏窗口辅助服务（KG-18）。
///
/// 安全约束：
/// - 严格仅对当前选中的目标游戏窗口句柄（HWND）执行移动、缩放、居中、置顶与透明度调整；
/// - 绝不枚举修改其他应用程序窗口。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

import 'window_capture.dart';

class GameWindowGeometry {
  final int left;
  final int top;
  final int width;
  final int height;
  const GameWindowGeometry({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });
}

abstract interface class WindowAssistBackend {
  GameWindowGeometry? getWindowRect(int hwnd);
  ({int width, int height}) getWorkAreaSize();
  bool moveAndResize(int hwnd, {int? x, int? y, int? width, int? height});
  bool setTopmost(int hwnd, bool topmost);
  bool setOpacityPercent(int hwnd, int percent);
}

class Win32WindowAssistBackend implements WindowAssistBackend {
  @override
  GameWindowGeometry? getWindowRect(int hwnd) {
    if (!Platform.isWindows || hwnd == 0) return null;
    return using((arena) {
      final rect = arena<win.RECT>();
      if (win.GetWindowRect(hwnd, rect) == 0) return null;
      return GameWindowGeometry(
        left: rect.ref.left,
        top: rect.ref.top,
        width: rect.ref.right - rect.ref.left,
        height: rect.ref.bottom - rect.ref.top,
      );
    });
  }

  @override
  ({int width, int height}) getWorkAreaSize() {
    if (!Platform.isWindows) return (width: 1920, height: 1080);
    final w = win.GetSystemMetrics(win.SM_CXSCREEN);
    final h = win.GetSystemMetrics(win.SM_CYSCREEN);
    return (width: w > 0 ? w : 1920, height: h > 0 ? h : 1080);
  }

  @override
  bool moveAndResize(int hwnd, {int? x, int? y, int? width, int? height}) {
    if (!Platform.isWindows || hwnd == 0) return false;
    final cur = getWindowRect(hwnd);
    if (cur == null) return false;
    var flags = win.SWP_NOZORDER | win.SWP_NOACTIVATE;
    if (x == null && y == null) flags |= win.SWP_NOMOVE;
    if (width == null && height == null) flags |= win.SWP_NOSIZE;
    return win.SetWindowPos(
          hwnd,
          0,
          x ?? cur.left,
          y ?? cur.top,
          width ?? cur.width,
          height ?? cur.height,
          flags,
        ) !=
        0;
  }

  @override
  bool setTopmost(int hwnd, bool topmost) {
    if (!Platform.isWindows || hwnd == 0) return false;
    final insertAfter = topmost ? win.HWND_TOPMOST : win.HWND_NOTOPMOST;
    return win.SetWindowPos(
          hwnd,
          insertAfter,
          0,
          0,
          0,
          0,
          win.SWP_NOMOVE | win.SWP_NOSIZE | win.SWP_NOACTIVATE,
        ) !=
        0;
  }

  @override
  bool setOpacityPercent(int hwnd, int percent) {
    if (!Platform.isWindows || hwnd == 0) return false;
    final clamped = percent.clamp(20, 100);
    final alpha = ((clamped / 100.0) * 255).round().clamp(51, 255);
    final exStyle = win.GetWindowLongPtr(hwnd, win.GWL_EXSTYLE);
    if (clamped >= 100) {
      win.SetLayeredWindowAttributes(hwnd, 0, 255, win.LWA_ALPHA);
      if ((exStyle & win.WS_EX_LAYERED) != 0) {
        win.SetWindowLongPtr(hwnd, win.GWL_EXSTYLE, exStyle & ~win.WS_EX_LAYERED);
      }
      return true;
    }
    if ((exStyle & win.WS_EX_LAYERED) == 0) {
      win.SetWindowLongPtr(hwnd, win.GWL_EXSTYLE, exStyle | win.WS_EX_LAYERED);
    }
    return win.SetLayeredWindowAttributes(hwnd, 0, alpha, win.LWA_ALPHA) != 0;
  }
}

class WindowAssistService {
  final WindowAssistBackend backend;

  WindowAssistService({WindowAssistBackend? backend})
      : backend = backend ?? Win32WindowAssistBackend();

  /// 查找目标游戏进程的受控主窗口句柄（仅匹配指定 PID 集合）。
  int? resolveGameHwnd(Set<int> gamePids) {
    if (!Platform.isWindows || gamePids.isEmpty) return null;
    final hwnd = WindowCaptureService.findGameWindowHandle(gamePids);
    if (hwnd == null || hwnd == 0) return null;
    return hwnd;
  }

  bool moveWindow(int hwnd, int x, int y) =>
      backend.moveAndResize(hwnd, x: x, y: y);

  bool resizeWindow(int hwnd, int width, int height) {
    if (width < 320 || height < 240) return false;
    return backend.moveAndResize(hwnd, width: width, height: height);
  }

  bool centerWindow(int hwnd) {
    final rect = backend.getWindowRect(hwnd);
    if (rect == null) return false;
    final screen = backend.getWorkAreaSize();
    final x = ((screen.width - rect.width) ~/ 2).clamp(0, screen.width);
    final y = ((screen.height - rect.height) ~/ 2).clamp(0, screen.height);
    return backend.moveAndResize(hwnd, x: x, y: y);
  }

  bool setTopmost(int hwnd, bool topmost) => backend.setTopmost(hwnd, topmost);

  bool setOpacity(int hwnd, int percent) =>
      backend.setOpacityPercent(hwnd, percent.clamp(20, 100));

  bool restoreDefaults(int hwnd) {
    final a = backend.setTopmost(hwnd, false);
    final b = backend.setOpacityPercent(hwnd, 100);
    return a && b;
  }
}
