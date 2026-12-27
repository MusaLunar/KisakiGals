/// 可跳过首启引导向导（KG-19）。
///
/// 仅在全新空库首次启动时触发（升级用户经 OnboardingPolicy 自动跳过）。
library;

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/settings_store.dart';
import '../../providers.dart';
import '../../services/export_diagnostics_service.dart';
import '../fluent/fluent_icons.dart';
import '../fluent/fluent_surfaces.dart';
import '../fluent/fluent_theme.dart';
import '../library/game_actions.dart';
import '../shell/tabs.dart';

Future<void> showFirstRunOnboardingDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _OnboardingDialog(ref: ref),
  );
  final s = tryAppServices();
  if (s != null) {
    await OnboardingPolicy.markCompleted(s.settings);
  }
}

class _OnboardingDialog extends StatefulWidget {
  final WidgetRef ref;
  const _OnboardingDialog({required this.ref});

  @override
  State<_OnboardingDialog> createState() => _OnboardingDialogState();
}

class _OnboardingDialogState extends State<_OnboardingDialog> {
  int _step = 0;

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final nsfwMode = widget.ref.watch(nsfwModeProvider);
    return ContentDialog(
      constraints: const BoxConstraints(maxWidth: 520),
      title: Row(
        children: [
          Icon(FluentIcons.sparkle_20_regular, size: 20, color: theme.accentInk),
          const SizedBox(width: 8),
          const Expanded(child: Text('欢迎使用 KisakiGals')),
          Text(
            '${_step + 1} / 3',
            style: theme.typography.caption?.copyWith(color: theme.textSecondary),
          ),
        ],
      ),
      content: switch (_step) {
        0 => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '本地优先的 Galgame 游戏库与百科管理器',
                style: theme.typography.bodyStrong,
              ),
              const SizedBox(height: 8),
              Text(
                '所有游玩记录、评分、存档快照与角色收藏均保存在本机 SQLite 与数据目录中；'
                '外部同步、云盘备份与本机只读 MCP 均默认关闭，按需开启。',
                style: theme.typography.body,
              ),
            ],
          ),
        1 => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('R18 封面显示偏好', style: theme.typography.bodyStrong),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final entry in const [
                    ('blur', '模糊保护（推荐）'),
                    ('placeholder', '完全隐藏'),
                    ('show', '直接显示'),
                  ])
                    FluentBadge(
                      text: entry.$2,
                      selected: nsfwMode == entry.$1,
                      foreground:
                          nsfwMode == entry.$1 ? theme.onAccentInk : null,
                      background: nsfwMode == entry.$1 ? theme.accentInk : null,
                      onTap: () {
                        widget.ref.read(nsfwModeProvider.notifier).state =
                            entry.$1;
                        tryAppServices()
                            ?.settings
                            .setString(SettingsStore.kNsfwMode, entry.$1);
                        setState(() {});
                      },
                    ),
                ],
              ),
            ],
          ),
        _ => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('开始整理你的作品库', style: theme.typography.bodyStrong),
              const SizedBox(height: 8),
              Text(
                '你可以拖入游戏目录或可执行文件入库，从 Steam / PotatoVN / Vnite / 文本清单迁移，'
                '或前往「设置 → 备份与数据」随时导出 CSV / JSON / Markdown。',
                style: theme.typography.body,
              ),
            ],
          ),
      },
      actions: [
        Button(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('跳过引导'),
        ),
        if (_step > 0)
          Button(
            onPressed: () => setState(() => _step--),
            child: const Text('上一步'),
          ),
        if (_step < 2)
          FilledButton(
            onPressed: () => setState(() => _step++),
            child: const Text('下一步'),
          )
        else
          FilledButton(
            onPressed: () {
              Navigator.of(context).pop();
              widget.ref.read(tabIndexProvider.notifier).state = Tabs.add;
            },
            child: const Text('前往入库'),
          ),
      ],
    );
  }
}
