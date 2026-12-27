/// 路线与章节进度、进度历史、防剧透折叠与本地攻略发现面板（KG-10）。
library;

import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;

import '../../core/utils.dart';
import '../../data/models.dart';
import '../../services/local_guide_scanner.dart';
import '../fluent/fluent_icons.dart';
import '../fluent/fluent_notices.dart';
import '../fluent/fluent_surfaces.dart';
import '../fluent/fluent_theme.dart';
import '../library/game_actions.dart';

class RouteProgressPanel extends StatefulWidget {
  final Game game;
  const RouteProgressPanel({super.key, required this.game});

  @override
  State<RouteProgressPanel> createState() => _RouteProgressPanelState();
}

class _RouteProgressPanelState extends State<RouteProgressPanel> {
  List<GameRoute> _routes = const [];
  List<ProgressHistoryEntry> _history = const [];
  List<LocalGuideFile> _guides = const [];
  final Set<String> _revealedSpoilers = {};
  bool _showHistory = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant RouteProgressPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.game.id != widget.game.id ||
        oldWidget.game.directory != widget.game.directory) {
      _load();
    }
  }

  Future<void> _load() async {
    final services = tryAppServices();
    final gid = widget.game.id;
    final guides = await LocalGuideScanner.scan(widget.game.directory);
    List<GameRoute> routes = const [];
    List<ProgressHistoryEntry> history = const [];
    if (services != null && gid != null) {
      routes = await services.repo.routesOf(gid);
      history = await services.repo.progressHistoryOf(gid, limit: 30);
    }
    if (!mounted) return;
    setState(() {
      _guides = guides;
      _routes = routes;
      _history = history;
    });
  }

  Future<void> _editRoute({GameRoute? existing}) async {
    final services = tryAppServices();
    final gid = widget.game.id;
    if (services == null || gid == null) return;
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final chapterCtrl = TextEditingController(text: existing?.chapter ?? '');
    final noteCtrl = TextEditingController(text: existing?.note ?? '');
    final pctCtrl =
        TextEditingController(text: '${existing?.progressPercent ?? 0}');
    var status = existing?.status ?? 'playing';
    var isSpoiler = existing?.isSpoiler ?? false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => ContentDialog(
          constraints: const BoxConstraints(maxWidth: 480),
          title: Text(existing == null ? '新增路线 / 章节进度' : '更新路线进度'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InfoLabel(
                label: '路线名称 *',
                child: TextBox(
                  controller: titleCtrl,
                  placeholder: '例如：共通线 / 芳乃线 / True End',
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: InfoLabel(
                      label: '当前章节',
                      child: TextBox(
                        controller: chapterCtrl,
                        placeholder: '如：第 3 章 · 祭典之夜',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: InfoLabel(
                      label: '进度 %',
                      child: TextBox(controller: pctCtrl, placeholder: '0-100'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              InfoLabel(
                label: '状态',
                child: ComboBox<String>(
                  isExpanded: true,
                  value: status,
                  items: const [
                    ComboBoxItem(value: 'todo', child: Text('未开始')),
                    ComboBoxItem(value: 'playing', child: Text('攻略中')),
                    ComboBoxItem(value: 'cleared', child: Text('已通关')),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setState(() {
                        status = v;
                        if (v == 'cleared') pctCtrl.text = '100';
                      });
                    }
                  },
                ),
              ),
              const SizedBox(height: 8),
              InfoLabel(
                label: '剧情笔记（可选）',
                child: TextBox(
                  controller: noteCtrl,
                  maxLines: 3,
                  placeholder: '记录伏笔、选择支或通关感想',
                ),
              ),
              const SizedBox(height: 8),
              Checkbox(
                checked: isSpoiler,
                onChanged: (v) => setState(() => isSpoiler = v ?? false),
                content: const Text('包含剧透（默认收起，点击后才展开）'),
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
              child: const Text('保存进度'),
            ),
          ],
        ),
      ),
    );
    final title = titleCtrl.text.trim();
    final chapter = chapterCtrl.text.trim();
    final note = noteCtrl.text.trim();
    final pct = (int.tryParse(pctCtrl.text.trim()) ?? 0).clamp(0, 100);
    titleCtrl.dispose();
    chapterCtrl.dispose();
    noteCtrl.dispose();
    pctCtrl.dispose();
    if (ok != true || title.isEmpty) return;
    await services.repo.upsertRoute(GameRoute(
      id: existing?.id,
      gameId: gid,
      title: title,
      chapter: chapter,
      status: status,
      progressPercent: pct,
      isSpoiler: isSpoiler,
      note: note,
    ));
    showNotice('已记录路线进度');
    await _load();
  }

  Future<void> _openGuide(LocalGuideFile file) async {
    try {
      await Process.run('explorer.exe', [file.path.replaceAll('/', r'\')]);
    } catch (e) {
      showNotice('打开本地攻略失败：$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final accent = theme.accentInk;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FluentSurfaceCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(FluentIcons.book_open_20_regular,
                      size: 16, color: accent),
                  const SizedBox(width: 8),
                  Text('路线与章节进度', style: theme.typography.bodyStrong),
                  const Spacer(),
                  if (_history.isNotEmpty)
                    Button(
                      onPressed: () =>
                          setState(() => _showHistory = !_showHistory),
                      child: Text(
                          _showHistory ? '收起历史' : '进度历史 (${_history.length})'),
                    ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => _editRoute(),
                    child: const Text('记录路线进度'),
                  ),
                ],
              ),
              if (_routes.isEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '尚未记录路线进度，可点击右上角新增路线与章节。',
                  style: theme.typography.caption?.copyWith(
                    color: theme.textSecondary,
                  ),
                ),
              ] else ...[
                const SizedBox(height: 10),
                for (final r in _routes) ...[
                  _buildRouteCard(context, theme, accent, r),
                  const SizedBox(height: 8),
                ],
              ],
              if (_showHistory && _history.isNotEmpty) ...[
                const Divider(),
                const SizedBox(height: 8),
                Text('进度更新历史', style: theme.typography.bodyStrong),
                const SizedBox(height: 6),
                for (final h in _history.take(12))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${fmtDateTime(h.createdAt)} · ${h.routeTitle}'
                          '${h.chapter.isNotEmpty ? " / ${h.chapter}" : ""} (${h.progressPercent}%)',
                          style: theme.typography.caption?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (h.note.isNotEmpty)
                          _buildSpoilerText(
                            keyId: 'hist_${h.id}',
                            text: h.note,
                            isSpoiler: h.isSpoiler,
                            theme: theme,
                          ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
        // 仅当目录中确实扫描到本地攻略或说明文档时才展示入口，用户点击才打开
        if (_guides.isNotEmpty) ...[
          const SizedBox(height: 12),
          FluentSurfaceCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(FluentIcons.document_16_regular,
                        size: 16, color: accent),
                    const SizedBox(width: 8),
                    Text(
                      '本地攻略与说明文档（${_guides.length}）',
                      style: theme.typography.bodyStrong,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final g in _guides)
                      Button(
                        onPressed: () => _openGuide(g),
                        child: Text('[${g.category}] ${g.name}'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildRouteCard(
    BuildContext context,
    FluentThemeData theme,
    Color accent,
    GameRoute r,
  ) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.surfaceCardSecondary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: theme.surfaceStroke),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${r.title}${r.chapter.isNotEmpty ? " · ${r.chapter}" : ""}',
                  style: theme.typography.bodyStrong,
                ),
              ),
              FluentBadge(
                text: '${r.statusLabel} ${r.progressPercent}%',
                foreground: accent,
                background: theme.accentTint,
              ),
              const SizedBox(width: 6),
              IconButton(
                icon: const Icon(FluentIcons.edit_16_regular, size: 14),
                onPressed: () => _editRoute(existing: r),
              ),
              IconButton(
                icon: Icon(
                  FluentIcons.delete_16_regular,
                  size: 14,
                  color: theme.dangerInk,
                ),
                onPressed: () async {
                  if (r.id == null) return;
                  await tryAppServices()?.repo.deleteRoute(r.id!);
                  await _load();
                },
              ),
            ],
          ),
          const SizedBox(height: 6),
          ProgressBar(value: r.progressPercent.toDouble()),
          if (r.note.isNotEmpty) ...[
            const SizedBox(height: 6),
            _buildSpoilerText(
              keyId: 'route_${r.id}',
              text: r.note,
              isSpoiler: r.isSpoiler,
              theme: theme,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSpoilerText({
    required String keyId,
    required String text,
    required bool isSpoiler,
    required FluentThemeData theme,
  }) {
    final revealed = !isSpoiler || _revealedSpoilers.contains(keyId);
    if (!revealed) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Button(
          key: ValueKey('spoiler_reveal_$keyId'),
          onPressed: () => setState(() => _revealedSpoilers.add(keyId)),
          child: const Text('含剧透内容 · 点击展开'),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText(
          text,
          style: theme.typography.caption?.copyWith(color: theme.textPrimary),
        ),
        if (isSpoiler)
          HyperlinkButton(
            onPressed: () => setState(() => _revealedSpoilers.remove(keyId)),
            child: const Text('收起剧透'),
          ),
      ],
    );
  }
}
