import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:path/path.dart' as p;

import '../../data/models.dart';
import '../../services/folder_import.dart';
import '../fluent/fluent_icons.dart';
import '../fluent/fluent_notices.dart';
import '../fluent/fluent_theme.dart';
import '../library/game_actions.dart';

Future<void> showFolderImport(BuildContext context, [List<String> paths = const []]) async {
  final importer = tryAppServices()?.importer;
  if (importer == null) return;
  await showDialog<void>(
      context: context, builder: (_) => FolderImportDialog(importer, paths));
}

class FolderWatchSettings extends StatelessWidget {
  final FolderImporter importer;
  const FolderWatchSettings(this.importer, {super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: importer,
      builder: (context, _) {
        final theme = FluentTheme.of(context);
        Future<void> save(WatchFolder folder, {bool remove = false}) async {
          try {
            await importer.setFolder(folder, remove: remove);
          } catch (e) {
            showNotice('$e', error: true);
          }
        }

        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('仅监控下列目录。运行及托盘驻留时识别新增游戏，启动时补扫。首次扫描需确认。'),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 6, children: [
            Button(
                onPressed: () async {
                  final dir = await FilePicker.platform
                      .getDirectoryPath(dialogTitle: '选择要持续监控的游戏目录');
                  if (dir == null) return;
                  if (importer.folders.any((f) => f.key == pathKey(dir))) {
                    showNotice('已在监控此目录');
                    return;
                  }
                  await save(WatchFolder(dir));
                },
                child: const Text('添加监控目录…')),
            Button(
                onPressed: () => showFolderImport(context),
                child: Text('待确认（${importer.pending.length}）')),
            if (importer.ignored.isNotEmpty)
              Button(
                  onPressed: importer.clearIgnored,
                  child: Text('清除忽略记录（${importer.ignored.length}）')),
          ]),
          for (final folder in importer.folders) ...[
            const SizedBox(height: 12),
            Text(folder.path, style: theme.typography.bodyStrong),
            if (importer.unavailable.contains(folder.key)) const Text('目录暂不可用，稍后自动重试'),
            const SizedBox(height: 6),
            Wrap(
                spacing: 16,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Checkbox(
                      checked: folder.automatic,
                      content: const Text('明确匹配时自动入库'),
                      onChanged: (v) => save(
                          WatchFolder(folder.path, automatic: v!, online: folder.online))),
                  Checkbox(
                      checked: folder.online,
                      content: const Text('联网补全'),
                      onChanged: (v) => save(WatchFolder(folder.path,
                          automatic: folder.automatic, online: v!))),
                  Button(
                      onPressed: () => showFolderImport(context, [folder.path]),
                      child: const Text('重新扫描')),
                  Button(
                      onPressed: () => save(folder, remove: true),
                      child: const Text('停止监控')),
                ])
          ],
        ]);
      });
}

class FolderImportDialog extends StatefulWidget {
  final FolderImporter importer;
  final List<String> paths;
  const FolderImportDialog(this.importer, this.paths, {super.key});
  @override
  State<FolderImportDialog> createState() => _DialogState();
}

class _DialogState extends State<FolderImportDialog> {
  FolderImporter get service => widget.importer;
  final rows = <String, ImportCandidate>{};
  final roots = <String>{};
  bool scanning = false, watch = false, online = true;
  String status = '';
  List<Game> library = [];
  @override
  void initState() {
    super.initState();
    rows.addAll(service.pending);
    _scan(widget.paths);
  }

  Future<void> _scan(List<String> paths) async {
    setState(() => scanning = true);
    try {
      library = await service.repo.allGames();
      if (paths.isEmpty) return;
      final result = await scanFolders(paths, library, ignored: service.ignored);
      for (final c in result.games) {
        rows[c.key] = c;
      }
      roots.addAll(paths.where((path) =>
          !['.exe', '.lnk'].contains(p.extension(path).toLowerCase()) &&
          !service.folders
              .any((f) => p.isWithin(f.key, pathKey(path)) || f.key == pathKey(path))));
      for (final row in rows.values) {
        for (final f in service.folders) {
          if (p.isWithin(f.key, row.key)) row.online = f.online;
        }
      }
      status = '发现 ${result.games.length} 项，跳过 ${result.existing} 个已入库游戏';
      if (result.failed.isNotEmpty) status += '，${result.failed.length} 个目录无法读取';
    } catch (e) {
      status = '扫描失败，$e';
    } finally {
      if (mounted) setState(() => scanning = false);
    }
  }

  Future<void> _commit() async {
    final selected = rows.values.where((c) => c.selected && !c.needsChoice).toList();
    try {
      if (watch) {
        for (final path in roots) {
          await service.setFolder(WatchFolder(path, online: online));
        }
      }
      for (final c in selected) {
        c.online = online && c.online;
      }
      if (selected.isNotEmpty) await service.import(selected);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => status = '导入未完成，$e');
    }
  }

  Future<void> _edit(ImportCandidate c) async {
    final title = TextEditingController(text: c.title);
    var exe = c.exe;
    String query = '';
    var link = c.link;
    final options = {...c.programs};
    final ok = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(builder: (context, update) {
              final choices = [
                ...c.matches,
                ...library.where((g) => !c.matches.any((x) => x.id == g.id))
              ].where((g) => g.displayName.toLowerCase().contains(query.toLowerCase()));
              return ContentDialog(
                  title: const Text('确认游戏和启动程序'),
                  constraints: const BoxConstraints(maxWidth: 580),
                  content: SingleChildScrollView(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                        TextBox(controller: title, placeholder: '游戏名称'),
                        const SizedBox(height: 12),
                        for (final path in options)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Checkbox(
                                  checked: exe == path,
                                  onChanged: (_) => update(() => exe = path),
                                  content: Text(p.basename(path)))),
                        Text(exe, style: FluentTheme.of(context).typography.caption),
                        const SizedBox(height: 8),
                        Button(
                            onPressed: () async {
                              final pick = await FilePicker.platform.pickFiles(
                                  type: FileType.custom,
                                  allowedExtensions: ['exe', 'lnk'],
                                  initialDirectory: p.dirname(exe));
                              final path = pick?.files.single.path;
                              if (path != null && context.mounted) {
                                update(() {
                                  options.add(path);
                                  exe = path;
                                });
                              }
                            },
                            child: const Text('另选启动程序…')),
                        const SizedBox(height: 16),
                        Checkbox(
                            checked: link == null,
                            onChanged: (_) => update(() => link = null),
                            content: const Text('作为新游戏入库')),
                        if (library.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          const Text('或关联已有游戏，仅更新本机启动路径'),
                          const SizedBox(height: 6),
                          TextBox(
                              placeholder: '搜索库中游戏',
                              onChanged: (s) => update(() => query = s)),
                          for (final g in choices.take(12))
                            Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Checkbox(
                                    checked: link?.id == g.id,
                                    onChanged: (_) => update(() => link = g),
                                    content: Text(
                                        '${g.displayName} · ${g.exePath.isEmpty ? "未绑定" : g.exePath}',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis))),
                        ],
                      ])),
                  actions: [
                    Button(
                        onPressed: () => Navigator.pop(context), child: const Text('取消')),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: Text(link == null ? '确认新游戏' : '确认关联')),
                  ]);
            }));
    if (ok == true && mounted) {
      setState(() {
        if (title.text.trim().isNotEmpty) c.title = title.text.trim();
        c.exe = exe;
        c.link = link;
        c.separate = link == null;
        c.selected = true;
      });
    }
    title.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final theme = FluentTheme.of(context);
        final busy = service.busy || scanning;
        final list = rows.values.toList();
        final count = list.where((c) => c.selected && !c.needsChoice).length;
        final height = math.min(684.0, MediaQuery.sizeOf(context).height - 46);
        return PopScope(
            canPop: !busy,
            child: ContentDialog(
                constraints: BoxConstraints(maxWidth: 860, maxHeight: height),
                title: const Text('文件夹导入'),
                content: SizedBox(
                    width: 800,
                    height: math.max(220, height - 148),
                    child:
                        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Wrap(
                          spacing: 14,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Button(
                                onPressed: busy
                                    ? null
                                    : () async {
                                        final dir = await FilePicker.platform
                                            .getDirectoryPath(dialogTitle: '选择游戏文件夹');
                                        if (dir != null && mounted) await _scan([dir]);
                                      },
                                child: const Text('选择文件夹…')),
                            if (list.isNotEmpty)
                              Checkbox(
                                  checked: count == list.length,
                                  onChanged: busy
                                      ? null
                                      : (v) => setState(() {
                                            for (final c in list) {
                                              c.selected = v! && !c.needsChoice;
                                            }
                                          }),
                                  content: Text('全选（$count/${list.length}）')),
                            if (roots.isNotEmpty)
                              Checkbox(
                                  checked: watch,
                                  onChanged:
                                      busy ? null : (v) => setState(() => watch = v!),
                                  content: const Text('继续监控所选目录')),
                            Checkbox(
                                checked: online,
                                onChanged: busy ? null : (v) => setState(() => online = v!),
                                content: const Text('联网补全资料')),
                          ]),
                      const SizedBox(height: 10),
                      Text(
                          scanning
                              ? '正在扫描…'
                              : service.busy
                                  ? service.progress
                                  : status.isEmpty
                                      ? '仅在确认导入后向已启用的数据源查询游戏名。'
                                      : status,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.caption),
                      const SizedBox(height: 10),
                      if (busy) const ProgressBar(),
                      Expanded(
                          child: list.isEmpty
                              ? Center(
                                  child: Text(busy ? '请稍候' : '选择一个或多个游戏目录，或将多个项目拖入添加页。'))
                              : ListView.builder(
                                  itemCount: list.length,
                                  itemBuilder: (context, i) {
                                    final c = list[i];
                                    return Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                        child: Row(children: [
                                          Checkbox(
                                              checked: c.selected,
                                              onChanged: busy
                                                  ? null
                                                  : (v) {
                                                      if (c.needsChoice) {
                                                        _edit(c);
                                                      } else {
                                                        setState(() => c.selected = v!);
                                                      }
                                                    }),
                                          const SizedBox(width: 12),
                                          Expanded(
                                              child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                Text(c.title,
                                                    style: theme.typography.bodyStrong,
                                                    overflow: TextOverflow.ellipsis),
                                                Tooltip(
                                                    message: c.exe,
                                                    child: Text(c.exe,
                                                        style: theme.typography.caption,
                                                        overflow: TextOverflow.ellipsis)),
                                                if (c.link != null ||
                                                    c.needsChoice ||
                                                    c.uncertain ||
                                                    !c.online)
                                                  Text(
                                                      c.link != null
                                                          ? '关联到 ${c.link!.displayName}'
                                                          : c.needsChoice
                                                              ? '库中有同名作品，请选择关联或新增'
                                                              : c.uncertain
                                                                  ? '请核对启动程序'
                                                                  : '此目录仅本地入库',
                                                      style: theme.typography.caption
                                                          ?.copyWith(
                                                              color: theme.accentInk)),
                                              ])),
                                          const SizedBox(width: 8),
                                          Button(
                                              onPressed: busy ? null : () => _edit(c),
                                              child: const Text('校对 / 关联')),
                                          IconButton(
                                              icon: const Icon(
                                                  FluentIcons.dismiss_16_regular),
                                              onPressed: busy
                                                  ? null
                                                  : () async {
                                                      await service.ignore(c);
                                                      if (mounted) {
                                                        setState(() => rows.remove(c.key));
                                                      }
                                                    }),
                                        ]));
                                  })),
                    ])),
                actions: [
                  Button(
                      onPressed: busy ? null : () => Navigator.pop(context),
                      child: const Text('关闭')),
                  FilledButton(
                      onPressed: busy || (count == 0 && !watch) ? null : _commit,
                      child: Text(count == 0 && watch ? '开始监控' : '导入所选（$count）')),
                ]));
      });
}
