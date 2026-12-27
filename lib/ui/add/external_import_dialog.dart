/// 外部管理器、Steam 本地清单、CSV 与文本清单迁入对话框（KG-03）。
library;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils.dart';
import '../../data/models.dart';
import '../../providers.dart';
import '../../services/external_importer.dart';
import '../fluent/fluent_notices.dart';
import '../fluent/fluent_surfaces.dart';
import '../fluent/fluent_theme.dart';
import '../library/game_actions.dart';

Future<void> showExternalImportDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final services = tryAppServices();
  if (services == null) return;

  var source = ExternalImportSource.steam;
  final pathCtrl = TextEditingController();
  final pasteCtrl = TextEditingController();
  var playtimeOnly = false;
  var busy = false;
  ExternalImportPreview? preview;

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        Future<void> pickSource() async {
          if (source == ExternalImportSource.steam) {
            final dir = await FilePicker.platform
                .getDirectoryPath(dialogTitle: '选择 Steam steamapps 目录');
            if (dir != null && dir.isNotEmpty) {
              setState(() => pathCtrl.text = dir);
            }
          } else {
            final res = await FilePicker.platform.pickFiles(
              dialogTitle: '选择 ${source.label} 文件（只读解析，绝不修改原文件）',
            );
            final filePath = res?.files.single.path;
            if (filePath != null && filePath.isNotEmpty) {
              setState(() => pathCtrl.text = filePath);
            }
          }
        }

        Future<void> parsePreview() async {
          setState(() => busy = true);
          try {
            final existing = await services.repo.allGames();
            final bySrc = await services.repo.sourceIndex();
            final res = pathCtrl.text.trim().isNotEmpty
                ? await ExternalImporter.previewFromPath(
                    source,
                    pathCtrl.text.trim(),
                    existing,
                    existingBySource: bySrc,
                  )
                : ExternalImporter.previewFromText(
                    source,
                    pasteCtrl.text,
                    existing,
                    existingBySource: bySrc,
                  );
            if (!ctx.mounted) return;
            setState(() {
              preview = res;
              busy = false;
            });
          } catch (e) {
            if (!ctx.mounted) return;
            setState(() => busy = false);
            showNotice('解析失败：$e', error: true);
          }
        }

        Future<void> doCommit() async {
          final pvw = preview;
          if (pvw == null) return;
          setState(() => busy = true);
          try {
            final summary = await ExternalImporter.commit(
              services.repo,
              pvw.candidates,
              playtimeOnly: playtimeOnly,
            );
            bumpLibrary(ref);
            services.dav.schedule();
            if (!ctx.mounted) return;
            Navigator.pop(ctx);
            final extraHints = <String>[
              if (summary.playtimeTotalsUpdated > 0)
                '更新累计时长 ${summary.playtimeTotalsUpdated} 项（不生成虚假近期游玩）',
              if (summary.skippedUnconfirmed > 0)
                '跳过 ${summary.skippedUnconfirmed} 项待确认',
              if (summary.skippedDecreased > 0)
                '${summary.skippedDecreased} 项来源时长下降已保守保留原值',
              if (summary.skippedUnreliable > 0)
                '${summary.skippedUnreliable} 项缺少可靠标识已跳过时长写入',
            ];
            showNotice(
              '迁入完成：新增 ${summary.importedNew} 部 · 合并 ${summary.mergedExisting} 部 · 新增明细会话 ${summary.sessionsAdded} 条'
              '${extraHints.isNotEmpty ? "（${extraHints.join('；')}）" : ""}',
            );
          } catch (e) {
            if (!ctx.mounted) return;
            setState(() => busy = false);
            showNotice('导入失败：$e', error: true);
          }
        }

        return ContentDialog(
          constraints: const BoxConstraints(maxWidth: 740, maxHeight: 660),
          title: const Text('从外部管理器 / Steam / CSV / 文本清单迁入'),
          content: SizedBox(
            width: 680,
            height: 480,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: InfoLabel(
                        label: '迁入来源（严格只读，不修改原文件）',
                        child: ComboBox<ExternalImportSource>(
                          isExpanded: true,
                          value: source,
                          items: [
                            for (final s in ExternalImportSource.values)
                              ComboBoxItem(value: s, child: Text(s.label)),
                          ],
                          onChanged: busy
                              ? null
                              : (v) {
                                  if (v != null) {
                                    setState(() {
                                      source = v;
                                      preview = null;
                                    });
                                  }
                                },
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Checkbox(
                      checked: playtimeOnly,
                      onChanged: busy
                          ? null
                          : (v) => setState(() => playtimeOnly = v ?? false),
                      content: const Text('仅合并游玩记录'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextBox(
                        controller: pathCtrl,
                        placeholder: source == ExternalImportSource.steam
                            ? '选择 steamapps 目录或 appmanifest_*.acf / libraryfolders.vdf'
                            : '选择本地导出文件路径（或留空在下方粘贴文本）',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Button(
                      onPressed: busy ? null : pickSource,
                      child: const Text('浏览…'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: busy ? null : parsePreview,
                      child: const Text('只读预览'),
                    ),
                  ],
                ),
                if (preview == null && source != ExternalImportSource.steam) ...[
                  const SizedBox(height: 8),
                  TextBox(
                    controller: pasteCtrl,
                    placeholder: '也可直接粘贴 JSON / CSV / 每行「标题 | 状态 | 评分 | 小时」文本进行预览',
                    maxLines: 4,
                  ),
                ],
                if (busy) ...[
                  const SizedBox(height: 8),
                  const ProgressBar(),
                ],
                if (preview != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    '预览结果：有效 ${preview!.candidates.length} 条 · 错误行 ${preview!.errors.length} 条',
                    style: FluentTheme.of(ctx).typography.bodyStrong,
                  ),
                  if (preview!.errors.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: FluentTheme.of(ctx).dangerTint,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final err in preview!.errors.take(5))
                            Text(
                              '第 ${err.line} 行：${err.reason}',
                              style: FluentTheme.of(ctx).typography.caption,
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.separated(
                      itemCount: preview!.candidates.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 6),
                      itemBuilder: (ctx, i) {
                        final item = preview!.candidates[i];
                        return FluentSurfaceCard(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 8),
                          child: Row(
                            children: [
                              Checkbox(
                                checked: item.selected,
                                onChanged: (v) => setState(
                                    () => item.selected = v ?? false),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(item.displayName,
                                        style: FluentTheme.of(ctx)
                                            .typography
                                            .bodyStrong),
                                    Text(
                                      '${item.playStatus.label}'
                                      '${item.userRating > 0 ? " · 评分 ${item.userRating.toStringAsFixed(1)}" : ""}'
                                      '${item.playtimeSeconds > 0 ? " · 时长 ${fmtDuration(item.playtimeSeconds)}" : ""}',
                                      style:
                                          FluentTheme.of(ctx).typography.caption,
                                    ),
                                  ],
                                ),
                              ),
                              if (item.matchedBySource != null)
                                const FluentBadge(text: '按来源 ID 合并')
                              else if (item.titleMatches.isNotEmpty)
                                ComboBox<Game?>(
                                  placeholder: const Text('同名待确认'),
                                  value: item.selectedLink,
                                  items: [
                                    const ComboBoxItem<Game?>(
                                      value: null,
                                      child: Text('暂不合并（跳过）'),
                                    ),
                                    for (final g in item.titleMatches)
                                      ComboBoxItem<Game?>(
                                        value: g,
                                        child: Text('合并到：${g.displayName}'),
                                      ),
                                  ],
                                  onChanged: (v) =>
                                      setState(() => item.selectedLink = v),
                                )
                              else
                                const FluentBadge(text: '新增入库'),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            Button(
              onPressed: busy ? null : () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: (busy || preview == null || preview!.candidates.isEmpty)
                  ? null
                  : doCommit,
              child: const Text('确认迁入'),
            ),
          ],
        );
      },
    ),
  );
  pathCtrl.dispose();
  pasteCtrl.dispose();
}
