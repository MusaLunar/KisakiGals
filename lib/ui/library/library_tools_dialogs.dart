/// 游戏库高级整理弹窗集合（KG-05 批量打标/合集/刷新/路径巡检、KG-06 来源策略与未匹配校对、KG-13 词表管理）。
library;

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants.dart';
import '../../core/title_cleaner.dart';
import '../../data/models.dart';
import '../../providers.dart';
import '../../scraping/apply.dart';
import '../../scraping/scraped_game.dart';
import '../../services/batch_library_service.dart';
import '../../services/path_health_service.dart';
import '../../services/vocabulary_service.dart';
import '../fluent/fluent_notices.dart';
import '../fluent/fluent_surfaces.dart';
import '../fluent/fluent_theme.dart';
import 'game_actions.dart';

/// KG-05：批量打标 / 移除标签弹窗。
Future<void> showBatchTagDialog(
  BuildContext context,
  WidgetRef ref,
  List<int> gameIds,
) async {
  if (gameIds.isEmpty) return;
  final ctrl = TextEditingController();
  var removeMode = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 460),
        title: Text('批量标签管理（已选 ${gameIds.length} 部）'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                ToggleButton(
                  checked: !removeMode,
                  onChanged: (_) => setState(() => removeMode = false),
                  child: const Text('追加标签'),
                ),
                const SizedBox(width: 8),
                ToggleButton(
                  checked: removeMode,
                  onChanged: (_) => setState(() => removeMode = true),
                  child: const Text('移除标签'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            InfoLabel(
              label: '标签名（多个用逗号或换行分隔）',
              child: TextBox(
                controller: ctrl,
                placeholder: '例如：纯爱, 柚子社, 推完必看',
                maxLines: 3,
              ),
            ),
          ],
        ),
        actions: [
          Button(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(removeMode ? '确认移除' : '确认追加'),
          ),
        ],
      ),
    ),
  );
  final raw = ctrl.text;
  ctrl.dispose();
  if (ok != true) return;
  final tags = raw
      .split(RegExp(r'[,，、;\r\n]+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (tags.isEmpty) return;
  final services = tryAppServices();
  if (services == null) return;
  if (removeMode) {
    await services.repo.batchRemoveTags(gameIds, tags);
    showNotice('已从 ${gameIds.length} 部作品移除 ${tags.length} 个标签');
  } else {
    await services.repo.batchAddTags(gameIds, tags, source: 'manual');
    showNotice('已为 ${gameIds.length} 部作品追加 ${tags.length} 个标签');
  }
  bumpLibrary(ref);
  services.dav.schedule();
}

/// KG-05 + KG-04：批量加入自定义合集（支持现场新建合集）。
Future<void> showBatchCollectionDialog(
  BuildContext context,
  WidgetRef ref,
  List<int> gameIds,
) async {
  if (gameIds.isEmpty) return;
  final services = tryAppServices();
  if (services == null) return;
  var collections = await services.repo.listCollections();
  if (!context.mounted) return;
  int? selectedId = collections.isNotEmpty ? collections.first.id : null;
  final newNameCtrl = TextEditingController();

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 480),
        title: Text('加入合集（已选 ${gameIds.length} 部）'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (collections.isNotEmpty) ...[
              InfoLabel(
                label: '选择已有合集',
                child: ComboBox<int>(
                  isExpanded: true,
                  value: selectedId,
                  items: [
                    for (final c in collections)
                      ComboBoxItem<int>(
                        value: c.id,
                        child: Text('${c.name}（${c.gameCount} 部）'),
                      ),
                  ],
                  onChanged: (v) => setState(() => selectedId = v),
                ),
              ),
              const SizedBox(height: 12),
            ],
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: InfoLabel(
                    label: '或新建合集',
                    child: TextBox(
                      controller: newNameCtrl,
                      placeholder: '输入新合集名称，如：2026 年度最爱',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Button(
                  onPressed: () async {
                    final name = newNameCtrl.text.trim();
                    if (name.isEmpty) return;
                    try {
                      final created = await services.repo.createCollection(name);
                      collections = await services.repo.listCollections();
                      newNameCtrl.clear();
                      setState(() => selectedId = created.id);
                    } catch (e) {
                      showNotice('创建合集失败：$e', error: true);
                    }
                  },
                  child: const Text('新建'),
                ),
              ],
            ),
          ],
        ),
        actions: [
          Button(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: selectedId == null ? null : () => Navigator.pop(ctx, true),
            child: const Text('加入合集'),
          ),
        ],
      ),
    ),
  );
  newNameCtrl.dispose();
  if (ok != true || selectedId == null) return;
  await services.repo.addGamesToCollection(selectedId!, gameIds);
  bumpLibrary(ref);
  showNotice('已将 ${gameIds.length} 部作品加入合集');
}

/// KG-05 + KG-06：批量刷新元数据弹窗（支持仅补缺失/按字段刷新、遵守字段锁、取消与重试失败项）。
Future<void> showBatchRefreshDialog(
  BuildContext context,
  WidgetRef ref,
  List<Game> selectedGames,
) async {
  if (selectedGames.isEmpty) return;
  final services = tryAppServices();
  if (services == null) return;

  var fillMissingOnly = true;
  final chosenFields = <String>{
    MetadataFields.nameCn,
    MetadataFields.developer,
    MetadataFields.releaseDate,
    MetadataFields.summary,
    MetadataFields.cover,
    MetadataFields.tags,
  };
  var running = false;
  BatchRefreshProgress? progress;
  BatchRefreshResult? result;
  BatchMetadataRefresher? refresher;

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        Future<void> startBatch(List<Game> targets) async {
          if (targets.isEmpty) return;
          final policy = await services.settings.fieldSourcePolicy();
          refresher = BatchMetadataRefresher(
            repo: services.repo,
            fetcher: services.fetcher,
          );
          setState(() {
            running = true;
            result = null;
            progress = BatchRefreshProgress(
              total: targets.length,
              completed: 0,
              succeeded: 0,
              skipped: 0,
              failed: 0,
            );
          });
          final res = await refresher!.run(
            targets,
            fillMissingOnly: fillMissingOnly,
            allowedFields: chosenFields.isEmpty ? null : chosenFields,
            policy: policy,
            onProgress: (p) {
              if (ctx.mounted) setState(() => progress = p);
            },
          );
          if (!ctx.mounted) return;
          setState(() {
            running = false;
            result = res;
          });
          bumpLibrary(ref);
          services.dav.schedule();
        }

        return ContentDialog(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 620),
          title: Text('批量刷新资料（已选 ${selectedGames.length} 部）'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '已加锁的字段与手工标签会自动跳过，绝不覆盖；请求按数据源限速执行。',
                  style: FluentTheme.of(ctx).typography.caption,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Checkbox(
                      checked: fillMissingOnly,
                      onChanged: running
                          ? null
                          : (v) => setState(() => fillMissingOnly = v ?? true),
                      content: const Text('仅补全缺失字段（推荐）'),
                    ),
                    const Spacer(),
                    Button(
                      onPressed: running
                          ? null
                          : () => showFieldSourcePolicyDialog(ctx),
                      child: const Text('字段来源优先级…'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final f in MetadataFields.all)
                      Checkbox(
                        checked: chosenFields.contains(f),
                        onChanged: running
                            ? null
                            : (v) => setState(() {
                                  if (v == true) {
                                    chosenFields.add(f);
                                  } else {
                                    chosenFields.remove(f);
                                  }
                                }),
                        content: Text(MetadataFields.labels[f] ?? f),
                      ),
                  ],
                ),
                if (progress != null) ...[
                  const SizedBox(height: 14),
                  const Divider(),
                  const SizedBox(height: 10),
                  ProgressBar(
                    value: progress!.total == 0
                        ? 0
                        : (progress!.completed / progress!.total) * 100,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '进度 ${progress!.completed}/${progress!.total} · 成功 ${progress!.succeeded} · 跳过 ${progress!.skipped} · 失败 ${progress!.failed}'
                    '${progress!.currentTitle.isNotEmpty ? " · ${progress!.currentTitle}" : ""}',
                  ),
                ],
                if (result != null && result!.failures.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    '失败项（${result!.failures.length}）：',
                    style: FluentTheme.of(ctx).typography.bodyStrong,
                  ),
                  const SizedBox(height: 4),
                  for (final f in result!.failures.take(8))
                    Text('• ${f.title}：${f.reason}',
                        style: FluentTheme.of(ctx).typography.caption),
                ],
              ],
            ),
          ),
          actions: [
            if (running)
              Button(
                onPressed: () => refresher?.cancel(),
                child: const Text('取消任务'),
              )
            else ...[
              Button(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'),
              ),
              if (result != null && result!.failures.isNotEmpty)
                Button(
                  onPressed: () {
                    final failedIds = {
                      for (final f in result!.failures) f.gameId
                    };
                    final retryList = selectedGames
                        .where((g) => failedIds.contains(g.id))
                        .toList();
                    startBatch(retryList);
                  },
                  child: Text('重试失败项（${result!.failures.length}）'),
                ),
              FilledButton(
                onPressed: () => startBatch(selectedGames),
                child: const Text('开始刷新'),
              ),
            ],
          ],
        );
      },
    ),
  );
}

/// KG-05：失效路径巡检与离线卷识别预览弹窗。
Future<void> showPathHealthDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final services = tryAppServices();
  if (services == null) return;
  final games = await services.repo.allGames();
  final report = await PathHealthService.inspect(games);
  if (!context.mounted) return;

  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final theme = FluentTheme.of(ctx);
      return ContentDialog(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 620),
        title: const Text('路径巡检与离线磁盘识别'),
        content: SizedBox(
          width: 620,
          height: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '共巡检 ${report.totalChecked} 部作品 · 正常 ${report.healthyCount} · 未设路径 ${report.noPathCount} · 离线磁盘 ${report.offlineVolumeItems.length} · 本机丢失 ${report.missingExeItems.length}',
                  style: theme.typography.bodyStrong,
                ),
                const SizedBox(height: 12),
                if (report.offlineVolumeItems.isNotEmpty) ...[
                  InfoBar(
                    severity: InfoBarSeverity.warning,
                    title: Text(
                      '检测到离线磁盘：${report.offlineVolumes.join("、")}（共 ${report.offlineVolumeItems.length} 部）',
                    ),
                    content: const Text(
                      '这些移动硬盘或网络盘当前未连接，不会计入失效路径，重新接入后即可恢复启动。',
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Text(
                  '本机在线磁盘中丢失启动程序的作品（${report.missingExeItems.length}）',
                  style: theme.typography.bodyStrong,
                ),
                const SizedBox(height: 8),
                if (report.missingExeItems.isEmpty)
                  Text(
                    '在线磁盘中的所有启动程序均完整可用。',
                    style: theme.typography.caption?.copyWith(
                      color: theme.textSecondary,
                    ),
                  )
                else
                  for (final item in report.missingExeItems) ...[
                    FluentSurfaceCard(
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(item.game.displayName,
                                    style: theme.typography.bodyStrong),
                                const SizedBox(height: 2),
                                SelectableText(
                                  item.detail,
                                  style: theme.typography.caption?.copyWith(
                                    color: theme.dangerInk,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Button(
                            onPressed: () {
                              Navigator.pop(ctx);
                              if (item.game.id != null) {
                                openGameDetail(context, item.game.id!,
                                    initial: item.game);
                              }
                            },
                            child: const Text('前往定位'),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}

/// KG-06：按字段配置多源优先级弹窗。
Future<void> showFieldSourcePolicyDialog(BuildContext context) async {
  final services = tryAppServices();
  if (services == null) return;
  final current = await services.settings.fieldSourcePolicy();
  if (!context.mounted) return;
  final editableFields = [
    MetadataFields.summary,
    MetadataFields.cover,
    MetadataFields.nameCn,
    MetadataFields.developer,
    MetadataFields.releaseDate,
    MetadataFields.tags,
  ];
  final choices = <String, String>{
    for (final f in editableFields)
      f: current.orderFor(f).isNotEmpty
          ? current.orderFor(f).first
          : KisakiSources.vndb,
  };

  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 520),
        title: const Text('按字段选择优先资料来源'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '多源合并与批量刷新时，各字段优先取此处指定来源；若首选源缺失该字段则自动回退到其余源。',
              style: FluentTheme.of(ctx).typography.caption,
            ),
            const SizedBox(height: 12),
            for (final f in editableFields) ...[
              Row(
                children: [
                  SizedBox(
                    width: 88,
                    child: Text(MetadataFields.labels[f] ?? f),
                  ),
                  Expanded(
                    child: ComboBox<String>(
                      isExpanded: true,
                      value: choices[f],
                      items: [
                        for (final src in KisakiSources.labels.keys
                            .where((k) => k != KisakiSources.custom))
                          ComboBoxItem<String>(
                            value: src,
                            child: Text(KisakiSources.labels[src] ?? src),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => choices[f] = v);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
          ],
        ),
        actions: [
          Button(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存策略'),
          ),
        ],
      ),
    ),
  );
  if (saved != true) return;
  final nextMap = <String, List<String>>{};
  for (final e in current.priorities.entries) {
    nextMap[e.key] = [...e.value];
  }
  for (final e in choices.entries) {
    final rest = (nextMap[e.key] ?? KisakiSources.defaultEnabled)
        .where((s) => s != e.value)
        .toList();
    nextMap[e.key] = [e.value, ...rest];
  }
  await services.settings.setFieldSourcePolicy(FieldSourcePolicy(nextMap));
  showNotice('已保存多源字段优先级策略');
}

/// KG-06：未匹配作品集中校对弹窗（支持名称清洗、来源 ID / URL 直查与人工确认候选）。
Future<void> showUnmatchedReviewDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final services = tryAppServices();
  if (services == null) return;
  var unmatched = await services.repo.unmatchedGames();
  if (!context.mounted) return;
  var idx = 0;
  final queryCtrl = TextEditingController(
    text: unmatched.isNotEmpty ? TitleCleaner.clean(unmatched.first.name) : '',
  );
  var searching = false;
  List<ScrapeHitGroup> hits = const [];
  String status = '';

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final game = idx < unmatched.length ? unmatched[idx] : null;

        Future<void> runSearch() async {
          final q = queryCtrl.text.trim();
          if (q.isEmpty) return;
          setState(() {
            searching = true;
            status = '正在检索「$q」…';
          });
          try {
            final res = await services.fetcher.searchGrouped(q);
            if (!ctx.mounted) return;
            setState(() {
              hits = res;
              searching = false;
              status = res.isEmpty ? '未找到候选，可粘贴来源链接或 ID（如 v17 / bgm:1234）直查' : '找到 ${res.length} 个候选，请人工确认';
            });
          } catch (e) {
            if (!ctx.mounted) return;
            setState(() {
              searching = false;
              status = '检索失败：$e';
            });
          }
        }

        Future<void> applyHit(ScrapeHitGroup group) async {
          if (game == null) return;
          setState(() {
            searching = true;
            status = '正在合并并写入资料…';
          });
          try {
            final policy = await services.settings.fieldSourcePolicy();
            final merged = await services.fetcher.mergeGroup(group);
            await ScrapeApplier(services.repo, services.fetcher)
                .apply(game, merged, policy: policy);
            bumpLibrary(ref);
            services.dav.schedule();
            unmatched = await services.repo.unmatchedGames();
            if (!ctx.mounted) return;
            setState(() {
              searching = false;
              hits = const [];
              idx = idx.clamp(0, unmatched.isEmpty ? 0 : unmatched.length - 1);
              queryCtrl.text = unmatched.isNotEmpty
                  ? TitleCleaner.clean(unmatched[idx].name)
                  : '';
              status = '已匹配并保存资料';
            });
          } catch (e) {
            if (!ctx.mounted) return;
            setState(() {
              searching = false;
              status = '写入失败：$e';
            });
          }
        }

        return ContentDialog(
          constraints: const BoxConstraints(maxWidth: 680, maxHeight: 620),
          title: Text('未匹配作品集中校对（剩余 ${unmatched.length} 部）'),
          content: SizedBox(
            width: 620,
            height: 430,
            child: game == null
                ? const Center(child: Text('所有作品均已关联数据源！'))
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${idx + 1}/${unmatched.length} · ${game.displayName}',
                              style: FluentTheme.of(ctx).typography.bodyStrong,
                            ),
                          ),
                          Button(
                            onPressed: () => showFieldSourcePolicyDialog(ctx),
                            child: const Text('字段来源策略'),
                          ),
                          const SizedBox(width: 6),
                          Button(
                            onPressed: idx + 1 < unmatched.length
                                ? () => setState(() {
                                      idx++;
                                      hits = const [];
                                      queryCtrl.text = TitleCleaner.clean(
                                          unmatched[idx].name);
                                      status = '';
                                    })
                                : null,
                            child: const Text('跳过此项'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextBox(
                              controller: queryCtrl,
                              placeholder: '输入清洗后名称、来源 ID（v17 / bgm:123）或页面链接',
                              onSubmitted: (_) => runSearch(),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: searching ? null : runSearch,
                            child: const Text('检索 / 直查'),
                          ),
                        ],
                      ),
                      if (status.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(status,
                            style: FluentTheme.of(ctx).typography.caption),
                      ],
                      const SizedBox(height: 8),
                      Expanded(
                        child: searching
                            ? const Center(
                                child: FluentArchivalLoader(size: 22),
                              )
                            : ListView.separated(
                                itemCount: hits.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(height: 8),
                                itemBuilder: (ctx, i) {
                                  final h = hits[i];
                                  final head = h.members.first;
                                  return FluentSurfaceCard(
                                    padding: const EdgeInsets.all(10),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(head.displayName,
                                                  style: FluentTheme.of(ctx)
                                                      .typography
                                                      .bodyStrong),
                                              Text(
                                                '${head.developer} · ${head.releaseDate} · 来源：${h.sources.join(" / ")}',
                                                style: FluentTheme.of(ctx)
                                                    .typography
                                                    .caption,
                                              ),
                                            ],
                                          ),
                                        ),
                                        FilledButton(
                                          onPressed: () => applyHit(h),
                                          child: const Text('确认匹配'),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
          ),
          actions: [
            Button(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
  queryCtrl.dispose();
}

/// KG-13：标签同义词与厂商别名词表管理弹窗（可开关归并、查看原值、追加自定义别名组）。
Future<void> showVocabularyManagerDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final services = tryAppServices();
  if (services == null) return;
  final vocab = services.vocabulary;
  final canonicalCtrl = TextEditingController();
  final aliasesCtrl = TextEditingController();
  var addingDeveloper = true;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 620),
        title: const Text('标签同义词与厂商别名归并'),
        content: SizedBox(
          width: 580,
          height: 430,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ToggleSwitch(
                checked: vocab.enabled,
                content: const Text('启用同义标签与厂商别名归并（关闭后立即恢复原始显示，绝不改动原数据）'),
                onChanged: (v) async {
                  vocab.setEnabled(v);
                  await vocab.save(services.settings);
                  ref.read(vocabularyRevisionProvider.notifier).state++;
                  setState(() {});
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  ToggleButton(
                    checked: addingDeveloper,
                    onChanged: (_) => setState(() => addingDeveloper = true),
                    child: const Text('厂商别名'),
                  ),
                  const SizedBox(width: 8),
                  ToggleButton(
                    checked: !addingDeveloper,
                    onChanged: (_) => setState(() => addingDeveloper = false),
                    child: const Text('标签同义词'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextBox(
                      controller: canonicalCtrl,
                      placeholder: addingDeveloper ? '规范厂商名（如 柚子社）' : '规范标签（如 纯爱）',
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: TextBox(
                      controller: aliasesCtrl,
                      placeholder: '别名（逗号分隔，如 ゆずソフト, Yuzusoft）',
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () async {
                      final canon = canonicalCtrl.text.trim();
                      final aliases = aliasesCtrl.text
                          .split(RegExp(r'[,，、]+'))
                          .map((s) => s.trim())
                          .where((s) => s.isNotEmpty)
                          .toList();
                      if (canon.isEmpty || aliases.isEmpty) return;
                      final grp = VocabAliasGroup(
                        canonical: canon,
                        aliases: aliases,
                      );
                      if (addingDeveloper) {
                        vocab.upsertCustomDeveloperGroup(grp);
                      } else {
                        vocab.upsertCustomTagGroup(grp);
                      }
                      await vocab.save(services.settings);
                      ref.read(vocabularyRevisionProvider.notifier).state++;
                      canonicalCtrl.clear();
                      aliasesCtrl.clear();
                      setState(() {});
                    },
                    child: const Text('添加规则'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Divider(),
              const SizedBox(height: 8),
              Expanded(
                child: ListView(
                  children: [
                    for (final g in addingDeveloper
                        ? [
                            ...vocab.customDeveloperGroups,
                            ...VocabularyService.builtinDeveloperGroups,
                          ]
                        : [
                            ...vocab.customTagGroups,
                            ...VocabularyService.builtinTagGroups,
                          ])
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: FluentSurfaceCard(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              Text(g.canonical,
                                  style: FluentTheme.of(ctx)
                                      .typography
                                      .bodyStrong),
                              if (g.category.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                FluentBadge(text: g.category),
                              ],
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  g.aliases.join(' / '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: FluentTheme.of(ctx).typography.caption,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('完成'),
          ),
        ],
      ),
    ),
  );
  canonicalCtrl.dispose();
  aliasesCtrl.dispose();
}
