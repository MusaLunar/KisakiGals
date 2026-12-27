/// 统计页扩展弹窗与面板（KG-15 里程碑/维度配置、KG-16 角色墙/声优/厂商回顾、KG-09 自定义周期与海报/评分表导出）。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/utils.dart';
import '../../data/models.dart';
import '../../providers.dart';
import '../../services/character_wall_service.dart';
import '../../services/rating_milestone_service.dart';
import '../../services/stats_export_service.dart';
import '../fluent/fluent_icons.dart';
import '../fluent/fluent_notices.dart';
import '../fluent/fluent_surfaces.dart';
import '../fluent/fluent_theme.dart';
import '../library/game_actions.dart';

/// 自选日期区间弹窗（KG-09）。
Future<({String from, String to})?> showCustomStatsRangeDialog(
  BuildContext context, {
  String? initialFrom,
  String? initialTo,
}) async {
  final now = DateTime.now();
  final fromCtrl = TextEditingController(
    text: initialFrom ?? fmtDate(DateTime(now.year, 1, 1)),
  );
  final toCtrl = TextEditingController(text: initialTo ?? fmtDate(now));
  final dateRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  final result = await showDialog<({String from, String to})>(
    context: context,
    builder: (ctx) => ContentDialog(
      title: const Text('自选统计周期'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InfoLabel(
            label: '开始日期（YYYY-MM-DD）',
            child: TextBox(controller: fromCtrl, placeholder: '2026-01-01'),
          ),
          const SizedBox(height: 10),
          InfoLabel(
            label: '结束日期（YYYY-MM-DD）',
            child: TextBox(controller: toCtrl, placeholder: fmtDate(now)),
          ),
        ],
      ),
      actions: [
        Button(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final f = fromCtrl.text.trim();
            final t = toCtrl.text.trim();
            if (!dateRe.hasMatch(f) || !dateRe.hasMatch(t)) {
              showNotice('请输入 YYYY-MM-DD 格式的合法日期', error: true);
              return;
            }
            Navigator.of(ctx).pop((from: f, to: t));
          },
          child: const Text('应用区间'),
        ),
      ],
    ),
  );
  fromCtrl.dispose();
  toCtrl.dispose();
  return result;
}

/// 导出回顾海报、单作分享卡与分页评分长图弹窗（KG-09）。
Future<void> showStatsExportDialog(
  BuildContext context,
  WidgetRef ref, {
  required String periodLabel,
  required AggStats stats,
  required StreakStats streaks,
  required List<TagItem> tags,
}) async {
  final services = tryAppServices();
  if (services == null) {
    showNotice('应用服务未初始化', error: true);
    return;
  }
  final games = await services.repo.listGames();
  final favChars = await services.repo.listFavoriteCharacters();
  final devs = CharacterWallService.developerRetrospective(
    games,
    vocabulary: services.vocabulary,
  );
  final clearedRoutes = await services.repo.clearedRouteCount();
  final milestones = await MilestoneEvaluator.evaluate(
    settings: services.settings,
    games: games,
    longestStreakDays: streaks.longestStreakDays,
    clearedRoutes: clearedRoutes,
    favoriteCharacterCount: favChars.length,
    consumeInitialSummary: false,
  );
  final dims = await RatingDimensionsStore.load(services.settings);
  final nsfwMode = ref.read(nsfwModeProvider);
  if (!context.mounted) return;

  Game? selectedGame = games.isNotEmpty ? games.first : null;
  bool busy = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 520),
        title: const Text('导出回顾海报与评分表'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '本机离线渲染（使用内置思源黑体，沿用当前 R18 封面偏好：$nsfwMode）。',
              style: FluentTheme.of(ctx).typography.caption,
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final dir = await FilePicker.platform.getDirectoryPath(
                        dialogTitle: '选择导出目录',
                      );
                      if (dir == null || dir.isEmpty) return;
                      setState(() => busy = true);
                      try {
                        final png =
                            await StatsExportService.renderReviewPosterPng(
                          periodLabel: periodLabel,
                          stats: stats,
                          streaks: streaks,
                          tags: tags,
                          developers: devs,
                          favoriteCharacters: favChars,
                          milestones: milestones,
                        );
                        final out = p.join(
                          dir,
                          'kisakigals_poster_${fmtDate(DateTime.now())}.png',
                        );
                        await File(out).writeAsBytes(png);
                        showNotice('回顾海报已导出：$out');
                      } catch (e) {
                        showNotice('导出失败：$e', error: true);
                      } finally {
                        if (ctx.mounted) setState(() => busy = false);
                      }
                    },
              child: const Text('导出周期回顾海报 (.png)'),
            ),
            const SizedBox(height: 10),
            Button(
              onPressed: busy
                  ? null
                  : () async {
                      final dir = await FilePicker.platform.getDirectoryPath(
                        dialogTitle: '选择评分长图导出目录',
                      );
                      if (dir == null || dir.isEmpty) return;
                      setState(() => busy = true);
                      try {
                        final pages = await StatsExportService
                            .renderLibraryRatingTablePages(
                          games,
                          nsfwMode: nsfwMode,
                        );
                        for (var i = 0; i < pages.length; i++) {
                          final out = p.join(
                            dir,
                            'kisakigals_ratings_p${i + 1}_of_${pages.length}.png',
                          );
                          await File(out).writeAsBytes(pages[i]);
                        }
                        showNotice('全库评分表已分页导出（共 ${pages.length} 张 PNG）');
                      } catch (e) {
                        showNotice('导出失败：$e', error: true);
                      } finally {
                        if (ctx.mounted) setState(() => busy = false);
                      }
                    },
              child: Text('导出全库评分表（按每页 20 部自动分页 · 共 ${games.length} 部）'),
            ),
            if (games.isNotEmpty) ...[
              const SizedBox(height: 12),
              InfoLabel(
                label: '导出单作分享卡',
                child: Row(
                  children: [
                    Expanded(
                      child: ComboBox<int>(
                        isExpanded: true,
                        value: selectedGame?.id,
                        items: [
                          for (final g in games.take(100))
                            if (g.id != null)
                              ComboBoxItem<int>(
                                value: g.id!,
                                child: Text(
                                  g.displayName,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                        ],
                        onChanged: (id) {
                          if (id == null) return;
                          setState(() {
                            selectedGame =
                                games.firstWhere((g) => g.id == id);
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Button(
                      onPressed: busy || selectedGame == null
                          ? null
                          : () async {
                              final dir = await FilePicker.platform
                                  .getDirectoryPath(dialogTitle: '选择分享卡导出目录');
                              if (dir == null || dir.isEmpty) return;
                              setState(() => busy = true);
                              try {
                                final png = await StatsExportService
                                    .renderGameShareCardPng(
                                  selectedGame!,
                                  nsfwMode: nsfwMode,
                                  dimensions: dims,
                                );
                                final out = p.join(
                                  dir,
                                  'kisakigals_card_${selectedGame!.id}.png',
                                );
                                await File(out).writeAsBytes(png);
                                showNotice('单作分享卡已导出：$out');
                              } catch (e) {
                                showNotice('导出失败：$e', error: true);
                              } finally {
                                if (ctx.mounted) setState(() => busy = false);
                              }
                            },
                      child: const Text('导出分享卡'),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          Button(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    ),
  );
}

/// 角色墙、声优与厂商回顾弹窗（KG-16）。
Future<void> showCharacterAndRetrospectiveDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final services = tryAppServices();
  if (services == null) {
    showNotice('应用服务未初始化', error: true);
    return;
  }
  var chars = await services.repo.listFavoriteCharacters();
  final games = await services.repo.listGames();
  final devs = CharacterWallService.developerRetrospective(
    games,
    vocabulary: services.vocabulary,
  );
  if (!context.mounted) return;

  var tab = 0; // 0=角色墙, 1=声优, 2=厂商回顾
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final theme = FluentTheme.of(ctx);
        final cvStats = CharacterWallService.voiceActorStats(chars);
        return ContentDialog(
          constraints: const BoxConstraints(maxWidth: 740, maxHeight: 620),
          title: Row(
            children: [
              const Expanded(child: Text('角色墙 · 声优与厂商回顾')),
              FluentSegmentedControl<int>(
                compact: true,
                selected: tab,
                onChanged: (v) => setState(() => tab = v),
                items: [
                  FluentSegmentItem(value: 0, label: '角色墙 (${chars.length})'),
                  FluentSegmentItem(value: 1, label: '声优 (${cvStats.length})'),
                  FluentSegmentItem(value: 2, label: '厂商 (${devs.length})'),
                ],
              ),
            ],
          ),
          content: SizedBox(
            height: 440,
            child: SingleChildScrollView(
              child: switch (tab) {
                0 => chars.isEmpty
                    ? const FluentEmptyState(
                        icon: FluentIcons.people_20_regular,
                        title: '尚未收藏角色',
                        message: '在作品百科的「角色」页点击心形按钮，即可离线保存喜爱角色与声优资料。',
                      )
                    : Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          for (final c in chars)
                            SizedBox(
                              width: 310,
                              child: FluentSurfaceCard(
                                padding: const EdgeInsets.all(10),
                                child: Row(
                                  children: [
                                    FluentCoverImage(
                                      pathOrUrl: c.imagePath,
                                      width: 44,
                                      height: 58,
                                      radius: 6,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            c.name,
                                            style: theme.typography.bodyStrong,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          Text(
                                            '${c.gameName} · ${c.voiceActorLine}',
                                            style: theme.typography.caption
                                                ?.copyWith(
                                              color: theme.textSecondary,
                                            ),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(
                                        FluentIcons.delete_16_regular,
                                        size: 14,
                                      ),
                                      onPressed: () async {
                                        await services.repo
                                            .removeFavoriteCharacter(c.charUid);
                                        chars = await services.repo
                                            .listFavoriteCharacters();
                                        if (ctx.mounted) setState(() {});
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                1 => cvStats.isEmpty
                    ? const FluentEmptyState(
                        icon: FluentIcons.mic_20_regular,
                        title: '暂无声优统计',
                        message: '收藏带声优信息的角色后，这里将按声优归类回顾。',
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final cv in cvStats)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: FluentSurfaceCard(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            cv.name,
                                            style: theme.typography.bodyStrong,
                                          ),
                                        ),
                                        FluentBadge(
                                          text:
                                              '${cv.characterCount} 角色 / ${cv.gameCount} 作品',
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      cv.characters
                                          .map((c) => '${c.name}（${c.gameName}）')
                                          .join('  ·  '),
                                      style: theme.typography.caption?.copyWith(
                                        color: theme.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                _ => devs.isEmpty
                    ? const FluentEmptyState(
                        icon: FluentIcons.building_20_regular,
                        title: '暂无厂商记录',
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final d in devs)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: FluentSurfaceCard(
                                padding: const EdgeInsets.all(12),
                                onTap: () {
                                  Navigator.of(ctx).pop();
                                  jumpToLibraryFiltered(ref,
                                      developer: d.name);
                                },
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            d.name,
                                            style: theme.typography.bodyStrong,
                                          ),
                                          Text(
                                            '${d.gameCount} 部作品 · 累计 ${fmtDuration(d.totalSeconds)}',
                                            style: theme.typography.caption
                                                ?.copyWith(
                                              color: theme.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    FluentBadge(
                                      text: d.ratedCount > 0
                                          ? '均分 ${d.averageRating.toStringAsFixed(1)} (${d.ratedCount})'
                                          : '未评分',
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
              },
            ),
          ),
          actions: [
            Button(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
}
