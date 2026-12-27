/// 每作本机启动参数、进程追踪、空闲/静音覆写与桌面快捷方式对话框（KG-07 / KG-02 / KG-14）。
library;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;

import '../../data/models.dart';
import '../../services/launch_profile_store.dart';
import '../../services/process_monitor.dart';
import '../../services/shortcut_service.dart';
import '../fluent/fluent_notices.dart';
import '../library/game_actions.dart';

Future<void> showLaunchProfileDialog(
  BuildContext context,
  Game game,
) async {
  final services = tryAppServices();
  final gameId = game.id;
  if (services == null || gameId == null) return;
  final initial = await LaunchProfileStore.load(services.settings, gameId);
  if (!context.mounted) return;

  final argsCtrl = TextEditingController(text: initial.launchArgs);
  final procCtrl = TextEditingController(text: initial.trackedProcessName);
  final idleSecCtrl = TextEditingController(
    text: initial.idleThresholdSecOverride?.toString() ?? '',
  );
  var runAsAdmin = initial.runAsAdmin;
  var launchHelpers = initial.launchHelpersEnabled;
  final helpers = List<String>.from(initial.helperTools);
  bool? idleOverride = initial.idlePauseOverride;
  var autoPlayExempt = initial.autoPlayExempt;
  bool? bgMuteOverride = initial.backgroundMuteOverride;

  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 640),
        title: Text('启动与游玩设置（仅本机）— ${game.displayName}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '以下参数与进程偏好仅存储在本机，不会同步到其他电脑。',
                style: FluentTheme.of(ctx).typography.caption,
              ),
              const SizedBox(height: 10),
              InfoLabel(
                label: '启动参数（可选，支持引号）',
                child: TextBox(
                  controller: argsCtrl,
                  placeholder: '例如：-windowed --lang=zh',
                ),
              ),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: InfoLabel(
                      label: '指定追踪进程名（启动器退出后继续追踪真正游戏进程）',
                      child: TextBox(
                        controller: procCtrl,
                        placeholder: '留空自动追踪主程序，如 GameMain.exe',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Button(
                    onPressed: () async {
                      final procs = enumerateProcesses()
                          .map((e) => e.exeFile)
                          .where((n) => n.toLowerCase().endsWith('.exe'))
                          .toSet()
                          .toList()
                        ..sort();
                      final chosen = await showDialog<String>(
                        context: ctx,
                        builder: (pCtx) => ContentDialog(
                          constraints: const BoxConstraints(
                              maxWidth: 420, maxHeight: 480),
                          title: const Text('从当前运行进程选择'),
                          content: SizedBox(
                            width: 360,
                            height: 320,
                            child: ListView.builder(
                              itemCount: procs.length,
                              itemBuilder: (_, i) => ListTile(
                                title: Text(procs[i]),
                                onPressed: () => Navigator.pop(pCtx, procs[i]),
                              ),
                            ),
                          ),
                          actions: [
                            Button(
                              onPressed: () => Navigator.pop(pCtx),
                              child: const Text('取消'),
                            ),
                          ],
                        ),
                      );
                      if (chosen != null) {
                        setState(() => procCtrl.text = chosen);
                      }
                    },
                    child: const Text('选择运行中进程…'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Checkbox(
                checked: runAsAdmin,
                onChanged: (v) => setState(() => runAsAdmin = v ?? false),
                content: const Text('启动时请求管理员权限（标准 Windows UAC 提示）'),
              ),
              const SizedBox(height: 12),
              const Divider(),
              const SizedBox(height: 10),
              Text('空闲暂停与切后台静音（单作覆写）',
                  style: FluentTheme.of(ctx).typography.bodyStrong),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: InfoLabel(
                      label: '离开空闲暂停计时',
                      child: ComboBox<String>(
                        isExpanded: true,
                        value: idleOverride == null
                            ? 'global'
                            : (idleOverride! ? 'on' : 'off'),
                        items: const [
                          ComboBoxItem(value: 'global', child: Text('跟随全局设置')),
                          ComboBoxItem(value: 'on', child: Text('强制开启')),
                          ComboBoxItem(value: 'off', child: Text('强制关闭')),
                        ],
                        onChanged: (v) => setState(() {
                          idleOverride = v == 'on'
                              ? true
                              : (v == 'off' ? false : null);
                        }),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: InfoLabel(
                      label: '单作空闲阈值（秒，留空跟随全局）',
                      child: TextBox(
                        controller: idleSecCtrl,
                        placeholder: '如 300',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Checkbox(
                checked: autoPlayExempt,
                onChanged: (v) => setState(() => autoPlayExempt = v ?? false),
                content: const Text('自动播放豁免（开启后长段语音自动推进不会触发空闲暂停）'),
              ),
              const SizedBox(height: 8),
              InfoLabel(
                label: '切后台自动静音（切回前台/退出恢复原静音状态）',
                child: ComboBox<String>(
                  isExpanded: true,
                  value: bgMuteOverride == null
                      ? 'global'
                      : (bgMuteOverride! ? 'on' : 'off'),
                  items: const [
                    ComboBoxItem(value: 'global', child: Text('跟随全局设置')),
                    ComboBoxItem(value: 'on', child: Text('强制开启')),
                    ComboBoxItem(value: 'off', child: Text('强制关闭')),
                  ],
                  onChanged: (v) => setState(() {
                    bgMuteOverride =
                        v == 'on' ? true : (v == 'off' ? false : null);
                  }),
                ),
              ),
              const SizedBox(height: 12),
              const Divider(),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Checkbox(
                      checked: launchHelpers,
                      onChanged: (v) =>
                          setState(() => launchHelpers = v ?? false),
                      content: const Text('启动时同时运行本机辅助工具（需主动添加并开启）'),
                    ),
                  ),
                  Button(
                    onPressed: () async {
                      final res = await FilePicker.platform.pickFiles(
                        dialogTitle: '选择本机辅助程序（如翻译工具）',
                        type: FileType.custom,
                        allowedExtensions: const ['exe', 'bat', 'cmd'],
                      );
                      final path = res?.files.single.path;
                      if (path != null &&
                          path.isNotEmpty &&
                          !helpers.contains(path)) {
                        setState(() => helpers.add(path));
                      }
                    },
                    child: const Text('添加工具…'),
                  ),
                ],
              ),
              for (final h in helpers)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(h,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FluentTheme.of(ctx).typography.caption),
                      ),
                      Button(
                        onPressed: () => setState(() => helpers.remove(h)),
                        child: const Text('移除'),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: Button(
                  onPressed: () async {
                    try {
                      final lnk =
                          await ShortcutService.createDesktopShortcut(game);
                      showNotice('已创建桌面快捷方式：$lnk');
                    } catch (e) {
                      showNotice('创建桌面快捷方式失败：$e', error: true);
                    }
                  },
                  child: const Text('创建带原图标的桌面快捷方式'),
                ),
              ),
            ],
          ),
        ),
        actions: [
          Button(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存配置'),
          ),
        ],
      ),
    ),
  );

  if (saved == true) {
    final next = GameLaunchProfile(
      launchArgs: argsCtrl.text.trim(),
      runAsAdmin: runAsAdmin,
      trackedProcessName: procCtrl.text.trim(),
      helperTools: helpers,
      launchHelpersEnabled: launchHelpers,
      idlePauseOverride: idleOverride,
      idleThresholdSecOverride: int.tryParse(idleSecCtrl.text.trim()),
      autoPlayExempt: autoPlayExempt,
      backgroundMuteOverride: bgMuteOverride,
    );
    await LaunchProfileStore.save(services.settings, gameId, next);
    if (services.tracker.trackedGameId == gameId) {
      if (next.trackedProcessName.isNotEmpty) {
        services.tracker.setPreferredProcessName(next.trackedProcessName);
      }
      services.tracker.setAutoPlayExempt(next.autoPlayExempt);
    }
    showNotice('已保存本机启动与游玩配置');
  }
  argsCtrl.dispose();
  procCtrl.dispose();
  idleSecCtrl.dispose();
}
