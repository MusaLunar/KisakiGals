/// Windows 桌面快捷方式（带游戏原图标）与可选 `kisakigals://` 协议注册服务（KG-14）。
///
/// 安全约束：
/// - 快捷方式统一指向 `kisakigals.exe --launch-game=<id>`，确保经同一启动与计时流程；
/// - `kisakigals://` 协议仅注册在 `HKCU\Software\Classes\kisakigals`，默认关闭，
///   仅由用户在设置中主动开启。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../data/models.dart';

class ShortcutService {
  /// 清理 Windows 文件名非法字符。
  static String safeShortcutName(String raw) {
    var s = raw.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
    s = s.replaceAll(RegExp(r'\.+$'), '').trim();
    return s.isEmpty ? 'KisakiGals_Game' : s;
  }

  /// 生成创建 `.lnk` 快捷方式的 PowerShell 脚本（纯参数安全转义）。
  static String buildCreateShortcutScript({
    required String shortcutPath,
    required String targetExe,
    required String arguments,
    required String workingDir,
    required String iconLocation,
    required String description,
  }) {
    String q(String s) => "'${s.replaceAll("'", "''")}'";
    return '\$ws = New-Object -ComObject WScript.Shell; '
        '\$sc = \$ws.CreateShortcut(${q(shortcutPath)}); '
        '\$sc.TargetPath = ${q(targetExe)}; '
        '\$sc.Arguments = ${q(arguments)}; '
        '\$sc.WorkingDirectory = ${q(workingDir)}; '
        '\$sc.IconLocation = ${q(iconLocation)}; '
        '\$sc.Description = ${q(description)}; '
        '\$sc.Save()';
  }

  /// 为指定作品在目标目录（默认用户桌面）创建带原游戏图标的快捷方式。
  static Future<String> createDesktopShortcut(
    Game game, {
    String? outputDir,
    String? appExePath,
  }) async {
    final gid = game.id;
    if (gid == null || gid <= 0) {
      throw StateError('作品尚未入库，无法创建快捷方式');
    }
    final dir = outputDir?.trim().isNotEmpty == true
        ? outputDir!.trim()
        : p.join(Platform.environment['USERPROFILE'] ?? '.', 'Desktop');
    await Directory(dir).create(recursive: true);
    final fileName = '${safeShortcutName(game.displayName)}.lnk';
    final shortcutPath = p.join(dir, fileName);
    final hostExe = (appExePath?.trim().isNotEmpty == true)
        ? appExePath!.trim()
        : Platform.resolvedExecutable;
    final iconSource =
        (game.exePath.trim().isNotEmpty && File(game.exePath).existsSync())
            ? '${File(game.exePath).absolute.path},0'
            : '$hostExe,0';
    final script = buildCreateShortcutScript(
      shortcutPath: shortcutPath,
      targetExe: hostExe,
      arguments: '--launch-game=$gid',
      workingDir: p.dirname(hostExe),
      iconLocation: iconSource,
      description: '通过 KisakiGals 启动 ${game.displayName}',
    );
    final res = await Process.run(
      'powershell.exe',
      ['-NoProfile', '-NonInteractive', '-Command', script],
    );
    if (res.exitCode != 0 || !File(shortcutPath).existsSync()) {
      throw StateError('创建快捷方式失败：${res.stderr}');
    }
    return shortcutPath;
  }

  /// 查询当前用户是否已注册 `kisakigals://` 协议。
  static Future<bool> isProtocolRegistered() async {
    if (!Platform.isWindows) return false;
    try {
      final res = await Process.run(
        'reg.exe',
        ['query', r'HKCU\Software\Classes\kisakigals\shell\open\command'],
      );
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// 注册 `kisakigals://` 协议至当前用户 HKCU（无需管理员权限，仅由用户主动触发）。
  static Future<void> registerProtocol({String? appExePath}) async {
    if (!Platform.isWindows) return;
    final exe = (appExePath?.trim().isNotEmpty == true)
        ? appExePath!.trim()
        : Platform.resolvedExecutable;
    final cmds = <List<String>>[
      ['add', r'HKCU\Software\Classes\kisakigals', '/ve', '/d', 'URL:KisakiGals Protocol', '/f'],
      ['add', r'HKCU\Software\Classes\kisakigals', '/v', 'URL Protocol', '/d', '', '/f'],
      [
        'add',
        r'HKCU\Software\Classes\kisakigals\DefaultIcon',
        '/ve',
        '/d',
        '"$exe",0',
        '/f',
      ],
      [
        'add',
        r'HKCU\Software\Classes\kisakigals\shell\open\command',
        '/ve',
        '/d',
        '"$exe" "%1"',
        '/f',
      ],
    ];
    for (final args in cmds) {
      final r = await Process.run('reg.exe', args);
      if (r.exitCode != 0) {
        throw StateError('注册 kisakigals:// 协议失败：${r.stderr}');
      }
    }
  }

  /// 注销 `kisakigals://` 协议。
  static Future<void> unregisterProtocol() async {
    if (!Platform.isWindows) return;
    await Process.run(
      'reg.exe',
      ['delete', r'HKCU\Software\Classes\kisakigals', '/f'],
    );
  }
}
