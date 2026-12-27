/// 游戏启动：普通启动 / Locale Emulator 转区启动，带启动锁与降级回退。
///
/// 参考 ChronoTide 的启动策略：
/// - 启动锁 + 代际计数 + 120s 安全阀，防止连点与 Process.run 挂死
/// - `ProcessStartMode.detached`，管理器退出不会带走游戏
/// - 首选失败后降级 `cmd /c start`（兼容全角/特殊字符路径）
/// - Locale Emulator 以裸参调用：`LEProc.exe <游戏exe绝对路径>`
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win;

class LaunchResult {
  final bool ok;
  final String message;
  final int? pid;
  final bool usedLocaleEmulator;
  const LaunchResult({
    required this.ok,
    this.message = '',
    this.pid,
    this.usedLocaleEmulator = false,
  });
}

class GameLauncher {
  static bool _launching = false;
  static int _generation = 0;

  /// 是否正在启动中（UI 可据此禁用按钮）。
  static bool get launching => _launching;

  /// 强制解锁（异常情况下由设置页/开发者调用）。
  static void forceResetLock() {
    _generation++;
    _launching = false;
  }

  /// 安全拆分命令行参数字符串（支持双引号与单引号包裹路径）。
  static List<String> splitCommandArgs(String raw) {
    final out = <String>[];
    final buf = StringBuffer();
    String? quote;
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (quote != null) {
        if (ch == quote) {
          quote = null;
        } else {
          buf.write(ch);
        }
      } else if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (ch.trim().isEmpty) {
        if (buf.isNotEmpty) {
          out.add(buf.toString());
          buf.clear();
        }
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty) out.add(buf.toString());
    return out;
  }

  /// 显式结束指定 PID 集合的进程（仅在用户二次确认关闭游戏后调用）。
  static Future<int> terminateProcesses(Set<int> pids) async {
    if (!Platform.isWindows || pids.isEmpty) return 0;
    var closed = 0;
    for (final pid in pids) {
      if (pid <= 0) continue;
      final handle = win.OpenProcess(win.PROCESS_TERMINATE, win.FALSE, pid);
      if (handle != 0) {
        try {
          if (win.TerminateProcess(handle, 0) != 0) closed++;
        } finally {
          win.CloseHandle(handle);
        }
      }
    }
    return closed;
  }

  /// 按用户显式配置启动随行本机辅助工具（仅启动存在的本机文件）。
  static Future<void> launchHelperTools(List<String> paths) async {
    for (final raw in paths) {
      final clean = raw.trim();
      if (clean.isEmpty) continue;
      final f = File(clean);
      if (!f.existsSync()) continue;
      try {
        await Process.start(
          f.absolute.path,
          const [],
          workingDirectory: f.parent.path,
          mode: ProcessStartMode.detached,
        );
      } catch (_) {}
    }
  }

  /// 启动游戏。
  /// [exePath] 可执行文件；[directory] 工作目录（空则用 exe 父目录）；
  /// [args] 可选每作本机启动参数；[runAsAdmin] 按需触发标准 Windows UAC 提权启动；
  /// [localeEmulatorPath] 非空时用 LE 转区启动（日文游戏防乱码）；
  /// [localeEmulatorProfileGuid] 非空时通过 `-runas <GUID>` 指定 LEConfig.xml 区域配置。
  static Future<LaunchResult> launch(
    String exePath, {
    String directory = '',
    List<String> args = const [],
    bool runAsAdmin = false,
    String localeEmulatorPath = '',
    String localeEmulatorProfileGuid = '',
  }) async {
    if (_launching) {
      return const LaunchResult(ok: false, message: '正在启动中，请稍候…');
    }
    _launching = true;
    final myGeneration = ++_generation;
    // 安全阀：杀软扫描、cmd start 卡死等情况下的兜底解锁
    final safety = Timer(const Duration(seconds: 120), () {
      if (_generation == myGeneration) _launching = false;
    });
    try {
      return await _doLaunch(
        exePath,
        directory: directory,
        args: args,
        runAsAdmin: runAsAdmin,
        localeEmulatorPath: localeEmulatorPath,
        localeEmulatorProfileGuid: localeEmulatorProfileGuid,
      );
    } finally {
      safety.cancel();
      if (_generation == myGeneration) _launching = false;
    }
  }

  static Future<LaunchResult> _doLaunch(
    String exePath, {
    required String directory,
    required List<String> args,
    required bool runAsAdmin,
    required String localeEmulatorPath,
    required String localeEmulatorProfileGuid,
  }) async {
    final exe = File(exePath.replaceAll('/', r'\'));
    if (!exe.existsSync()) {
      return const LaunchResult(ok: false, message: '可执行文件不存在');
    }
    final absExe = exe.absolute.path;
    final workDir = directory.isNotEmpty && Directory(directory).existsSync()
        ? directory
        : exe.parent.path;

    // 1) Locale Emulator 转区启动
    final le = localeEmulatorPath.trim();
    if (le.isNotEmpty) {
      final leFile = File(le);
      if (!leFile.existsSync()) {
        return const LaunchResult(
            ok: false, message: '未找到 Locale Emulator（LEProc.exe），请在插件设置中检查或重新安装插件');
      }
      try {
        final guid = localeEmulatorProfileGuid.trim();
        final leArgs = [
          if (guid.isNotEmpty) ...['-runas', guid],
          absExe,
          ...args,
        ];
        final r = await Process.run(
          leFile.absolute.path,
          leArgs,
          workingDirectory: workDir,
          runInShell: false,
          includeParentEnvironment: true,
        ).timeout(const Duration(seconds: 30), onTimeout: () {
          return ProcessResult(-1, -1, '', 'LE 启动超时');
        });
        if (r.exitCode != 0 && r.exitCode != -1) {
          // 非零退出码不视为致命：LE 常返回非零但游戏已起来
          return LaunchResult(
              ok: true,
              message: '已通过 Locale Emulator 启动（LE 返回码 ${r.exitCode}）',
              usedLocaleEmulator: true);
        }
        return const LaunchResult(
            ok: true, message: '已通过 Locale Emulator 启动', usedLocaleEmulator: true);
      } catch (e) {
        return LaunchResult(ok: false, message: 'Locale Emulator 启动失败：$e');
      }
    }

    // 2) 按需标准 Windows UAC 管理员启动（仅在用户主动勾选 runAsAdmin 时使用）
    if (runAsAdmin && Platform.isWindows) {
      final ok = using((arena) {
        final verb = 'runas'.toNativeUtf16(allocator: arena);
        final file = absExe.toNativeUtf16(allocator: arena);
        final params = args.join(' ').toNativeUtf16(allocator: arena);
        final dir = workDir.toNativeUtf16(allocator: arena);
        final res = win.ShellExecute(
          0,
          verb,
          file,
          args.isEmpty ? nullptr : params,
          dir,
          win.SW_SHOWNORMAL,
        );
        return res > 32;
      });
      return ok
          ? const LaunchResult(ok: true, message: '已请求管理员权限启动')
          : const LaunchResult(ok: false, message: '管理员启动已取消或被系统拒绝');
    }

    // 3) 普通启动（detached）
    try {
      final process = await Process.start(absExe, args,
          workingDirectory: workDir, mode: ProcessStartMode.detached);
      return LaunchResult(ok: true, pid: process.pid);
    } catch (_) {
      // 4) 降级：cmd /c start（兼容全角路径等场景）
      try {
        await Process.run('cmd.exe', ['/c', 'start', '""', absExe, ...args],
                workingDirectory: workDir, runInShell: false)
            .timeout(const Duration(seconds: 15), onTimeout: () {
          throw TimeoutException('启动超时');
        });
        return const LaunchResult(ok: true);
      } catch (e) {
        return LaunchResult(ok: false, message: '启动失败：$e');
      }
    }
  }

  static Future<void> openDirectory(String dir) async {
    if (dir.isEmpty) return;
    await Process.run('explorer.exe', [dir.replaceAll('/', r'\')]);
  }

  /// 从游戏目录自动识别可执行文件（参考 ChronoTide GameLauncherDetector）：
  /// 1. 汉化/补丁关键词且体积最大  2. 体积最大(>1MB)  3. 与文件夹同名  4. 修改时间最新
  static String detectExecutable(String directory) {
    try {
      final dir = Directory(directory);
      if (!dir.existsSync()) return '';
      const patchHints = ['汉化', 'chs', '_cn', 'cn_', 'patch', 'patched', '中文'];
      const skipHints = ['unins', 'setup', 'install', 'config', 'launcher',
        'vcredist', 'dxsetup', 'directx', 'crash', 'updater', 'update'];
      final candidates = <File>[];
      var scanned = 0;
      for (final e in dir.listSync(recursive: true, followLinks: false)) {
        if (++scanned > 20000) break; // 防御超大目录
        if (e is! File || !e.path.toLowerCase().endsWith('.exe')) continue;
        final name = p.basename(e.path).toLowerCase();
        if (skipHints.any(name.contains)) continue;
        candidates.add(e);
      }
      if (candidates.isEmpty) return '';
      int size(File f) {
        try {
          return f.lengthSync();
        } catch (_) {
          return 0;
        }
      }

      final dirName = p.basename(directory).toLowerCase();
      final patched = candidates
          .where((f) =>
              patchHints.any(p.basename(f.path).toLowerCase().contains))
          .toList();
      if (patched.isNotEmpty) {
        patched.sort((a, b) => size(b).compareTo(size(a)));
        if (size(patched.first) > 1024 * 1024) return patched.first.path;
      }
      final big = candidates.where((f) => size(f) > 1024 * 1024).toList()
        ..sort((a, b) => size(b).compareTo(size(a)));
      if (big.isNotEmpty) return big.first.path;
      final sameName =
          candidates.where((f) => p.basenameWithoutExtension(f.path).toLowerCase() == dirName);
      if (sameName.isNotEmpty) return sameName.first.path;
      DateTime mtime(File f) {
        try {
          return f.statSync().modified;
        } catch (_) {
          return DateTime.fromMillisecondsSinceEpoch(0);
        }
      }
      candidates.sort((a, b) => mtime(b).compareTo(mtime(a)));
      return candidates.first.path;
    } catch (_) {
      return '';
    }
  }
}
