/// 游戏安全搬家、封存/恢复归档、压缩包隔离解压入库与窗口/手柄辅助弹窗（KG-11 / KG-17 / KG-18）。
library;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../data/models.dart';
import '../../providers.dart';
import '../../services/archive_extract_service.dart';
import '../../services/game_move_service.dart';
import '../../services/gamepad_mapper_service.dart';
import '../../services/storage_manager_service.dart';
import '../../services/window_assist_service.dart';
import '../fluent/fluent_dialogs.dart';
import '../fluent/fluent_icons.dart';
import '../fluent/fluent_notices.dart';
import '../fluent/fluent_surfaces.dart';
import '../library/game_actions.dart';

String _fmtBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// KG-11：跨盘安全迁移游戏目录（进度、取消、SHA-256 核验、原目录独立二次确认清理）。
Future<void> showMoveGameDialog(
  BuildContext context,
  WidgetRef ref,
  Game game,
) async {
  final services = tryAppServices();
  if (services == null) {
    showNotice('应用服务未初始化', error: true);
    return;
  }
  if (services.tracker.trackedGameId == game.id) {
    showNotice('游戏正在运行中，请先退出游戏后再迁移目录', error: true);
    return;
  }

  String targetParent = '';
  bool running = false;
  MoveProgress? progress;
  MoveCancelToken? token;

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 540),
        title: Text('安全搬家 · ${game.displayName}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '当前目录：${game.directory.isEmpty ? '（未设置）' : game.directory}',
              style: FluentTheme.of(ctx).typography.caption,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    targetParent.isEmpty
                        ? '尚未选择目标上级目录'
                        : '目标上级目录：$targetParent',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Button(
                  onPressed: running
                      ? null
                      : () async {
                          final picked = await FilePicker.platform
                              .getDirectoryPath(dialogTitle: '选择搬家目标目录');
                          if (picked != null && picked.isNotEmpty) {
                            setState(() => targetParent = picked);
                          }
                        },
                  child: const Text('选择目录…'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '迁移过程将逐文件复制并进行大小与 SHA-256 校验；失败或取消将保留原目录完好无损。迁移成功后才会单独确认是否清理原目录。',
              style: FluentTheme.of(ctx).typography.caption,
            ),
            if (progress != null) ...[
              const SizedBox(height: 12),
              ProgressBar(value: (progress!.ratio * 100).clamp(0, 100)),
              const SizedBox(height: 6),
              Text(
                '阶段：${progress!.stage} · ${progress!.copiedFiles}/${progress!.totalFiles} 文件'
                '（${_fmtBytes(progress!.copiedBytes)} / ${_fmtBytes(progress!.totalBytes)}）',
                style: FluentTheme.of(ctx).typography.caption,
              ),
            ],
          ],
        ),
        actions: [
          if (running)
            Button(
              onPressed: () => token?.cancel(),
              child: const Text('取消迁移'),
            )
          else
            Button(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          FilledButton(
            onPressed: running || targetParent.isEmpty
                ? null
                : () async {
                    token = MoveCancelToken();
                    setState(() => running = true);
                    final res = await GameMoveService.moveGame(
                      game: game,
                      targetParentDir: targetParent,
                      repo: services.repo,
                      relocator: services.relocator,
                      importer: services.importer,
                      deleteSourceAfterVerify: false,
                      cancelToken: token,
                      onProgress: (pInfo) {
                        if (ctx.mounted) setState(() => progress = pInfo);
                      },
                    );
                    if (ctx.mounted) setState(() => running = false);
                    showNotice(res.message, error: !res.ok && !res.cancelled);
                    if (res.ok) {
                      if (game.id != null) ref.invalidate(gameProvider(game.id!));
                      bumpLibrary(ref);
                      if (ctx.mounted) {
                        final delOld = await showFluentConfirmDialog(
                          ctx,
                          title: '清理原游戏目录',
                          content:
                              '全部 ${res.verifiedFiles} 个文件已校验通过并更新路径至：\n${res.newDirectory}\n\n'
                              '是否删除原目录以释放空间？\n${res.oldDirectory}',
                          confirmLabel: '确认删除原目录',
                          destructive: true,
                        );
                        if (delOld) {
                          final removed =
                              await GameMoveService.deleteOriginalDirectory(
                            res.oldDirectory,
                          );
                          showNotice(
                            removed ? '已清理原目录' : '原目录未能完全删除，请手动检查',
                            error: !removed,
                          );
                        }
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      }
                    }
                  },
            child: const Text('开始安全迁移'),
          ),
        ],
      ),
    ),
  );
}

/// KG-11：空间占用分析与安全缓存/未引用图片清理弹窗。
Future<void> showStorageManagerDialog(BuildContext context) async {
  final services = tryAppServices();
  if (services == null) {
    showNotice('应用服务未初始化', error: true);
    return;
  }
  StorageBreakdown? breakdown;
  bool loading = true;
  bool cleaning = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        if (loading && breakdown == null) {
          StorageManagerService.analyze(
            repo: services.repo,
            dataRoot: services.paths.root,
          ).then((b) {
            if (ctx.mounted) {
              setState(() {
                breakdown = b;
                loading = false;
              });
            }
          });
        }
        final b = breakdown;
        return ContentDialog(
          constraints: const BoxConstraints(maxWidth: 580),
          title: const Text('空间统计与安全清理'),
          content: b == null
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(
                    child: FluentArchivalLoader(size: 20, label: '正在统计磁盘占用…'),
                  ),
                )
              : SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FluentBadge(text: '游戏目录：${_fmtBytes(b.gamesTotalBytes)}'),
                          FluentBadge(text: '封面：${_fmtBytes(b.coversBytes)}'),
                          FluentBadge(text: '游玩路径：${_fmtBytes(b.playPathBytes)}'),
                          FluentBadge(text: '角色图：${_fmtBytes(b.charactersBytes)}'),
                          FluentBadge(text: '存档备份：${_fmtBytes(b.savesBytes)}'),
                          FluentBadge(text: '数据库备份：${_fmtBytes(b.backupsBytes)}'),
                          FluentBadge(text: '元数据缓存：${_fmtBytes(b.cacheBytes)}'),
                        ],
                      ),
                      if (b.topGameDirs.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        const Text('占用排行（前 10 部）'),
                        const SizedBox(height: 6),
                        for (final g in b.topGameDirs.take(10))
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    g.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                Text(_fmtBytes(g.bytes)),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
          actions: [
            Button(
              onPressed: cleaning
                  ? null
                  : () async {
                      setState(() => cleaning = true);
                      final res = await StorageManagerService.cleanSafe(
                        repo: services.repo,
                        dataRoot: services.paths.root,
                      );
                      final fresh = await StorageManagerService.analyze(
                        repo: services.repo,
                        dataRoot: services.paths.root,
                      );
                      if (ctx.mounted) {
                        setState(() {
                          breakdown = fresh;
                          cleaning = false;
                        });
                      }
                      showNotice(
                        '已清理 ${res.deletedCacheFiles} 个缓存与 ${res.deletedUnusedMediaFiles} 张未引用图片'
                        '（释放 ${_fmtBytes(res.freedBytes)}，保留 ${res.preservedReferencedFiles} 张在用图片）',
                      );
                    },
              child: const Text('安全清理缓存与未引用图片'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
}

/// KG-17：已通关游戏安全封存与恢复弹窗。
Future<void> showArchiveGameDialog(
  BuildContext context,
  WidgetRef ref,
  Game game,
) async {
  final services = tryAppServices();
  if (services == null || game.id == null) {
    showNotice('应用服务未初始化', error: true);
    return;
  }
  var info = await ArchiveExtractService.loadArchiveInfo(
    services.settings,
    game.id!,
  );
  if (!context.mounted) return;
  bool busy = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 520),
        title: Text('封存与恢复 · ${game.displayName}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (info != null) ...[
              Text('当前已封存归档：${info!.archivePath}'),
              const SizedBox(height: 6),
              Text(
                '包含 ${info!.fileCount} 个文件；卡片、评分、标签与存档目录均已完整保留。',
                style: FluentTheme.of(ctx).typography.caption,
              ),
            ] else ...[
              Text('原游戏目录：${game.directory.isEmpty ? '（未设置）' : game.directory}'),
              const SizedBox(height: 6),
              Text(
                '封存过程先打包临时归档并执行完整性校验，校验失败时绝不删除原文件。封存完成后由您单独确认是否移除原目录。',
                style: FluentTheme.of(ctx).typography.caption,
              ),
            ],
          ],
        ),
        actions: [
          Button(
            onPressed: busy ? null : () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
          if (info != null)
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final dir = await FilePicker.platform
                          .getDirectoryPath(dialogTitle: '选择恢复目录（留空取消）');
                      if (dir == null || dir.isEmpty) return;
                      setState(() => busy = true);
                      final res =
                          await ArchiveExtractService.restoreArchivedGame(
                        game: game,
                        settings: services.settings,
                        repo: services.repo,
                        targetDir: p.join(dir, p.basename(info!.originalDir)),
                      );
                      if (ctx.mounted) setState(() => busy = false);
                      showNotice(res.message, error: !res.ok);
                      if (res.ok) {
                        ref.invalidate(gameProvider(game.id!));
                        bumpLibrary(ref);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      }
                    },
              child: const Text('恢复为可启动状态'),
            )
          else
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final dir = await FilePicker.platform
                          .getDirectoryPath(dialogTitle: '选择归档保存目录');
                      if (dir == null || dir.isEmpty) return;
                      setState(() => busy = true);
                      final res = await ArchiveExtractService.archiveGame(
                        game: game,
                        archiveTargetDir: dir,
                        settings: services.settings,
                      );
                      info = await ArchiveExtractService.loadArchiveInfo(
                        services.settings,
                        game.id!,
                      );
                      if (ctx.mounted) setState(() => busy = false);
                      showNotice(res.message, error: !res.ok);
                      if (res.ok && ctx.mounted) {
                        final delOrig = await showFluentConfirmDialog(
                          ctx,
                          title: '确认移除原游戏目录',
                          content:
                              '归档已通过完整性校验：\n${res.archivePath}\n\n是否删除原游戏目录以节省磁盘空间？（游戏卡片与存档不受影响）',
                          confirmLabel: '删除原目录',
                          destructive: true,
                        );
                        if (delOrig) {
                          final ok = await ArchiveExtractService
                              .removeArchivedOriginalDir(
                            settings: services.settings,
                            gameId: game.id!,
                          );
                          showNotice(
                            ok ? '已清理原游戏目录' : '未能删除原目录，请手动检查',
                            error: !ok,
                          );
                        }
                      }
                    },
              child: const Text('封存为校验归档 (.zip)'),
            ),
        ],
      ),
    ),
  );
}

/// KG-17：压缩包安全隔离解压与入库预览弹窗。
Future<void> showArchiveImportDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final services = tryAppServices();
  if (services == null) {
    showNotice('应用服务未初始化', error: true);
    return;
  }
  final picked = await FilePicker.platform.pickFiles(
    dialogTitle: '选择游戏压缩包 (.zip)',
    type: FileType.custom,
    allowedExtensions: const ['zip'],
  );
  final archivePath = picked?.files.single.path;
  if (archivePath == null || archivePath.isEmpty || !context.mounted) return;

  final destParent = await FilePicker.platform.getDirectoryPath(
    dialogTitle: '选择解压目标目录',
  );
  if (destParent == null || destParent.isEmpty || !context.mounted) return;

  final subDir = p.join(
    destParent,
    p.basenameWithoutExtension(archivePath),
  );
  final preview = await ArchiveExtractService.extractArchiveIsolated(
    archivePath: archivePath,
    destDir: subDir,
  );
  if (!context.mounted) return;
  if (!preview.ok) {
    showNotice(preview.message, error: true);
    return;
  }

  final titleCtrl = TextEditingController(text: preview.suggestedTitle);
  String selectedExe =
      preview.candidateExes.isNotEmpty ? preview.candidateExes.first : '';

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 540),
        title: const Text('压缩包解压入库预览'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '已安全解压 ${preview.extractedFiles} 个文件（${_fmtBytes(preview.totalBytes)}）到：\n${preview.extractedDir}',
              style: FluentTheme.of(ctx).typography.caption,
            ),
            const SizedBox(height: 10),
            InfoLabel(
              label: '作品标题',
              child: TextBox(controller: titleCtrl),
            ),
            const SizedBox(height: 10),
            if (preview.candidateExes.isEmpty)
              const Text('未识别到明显的主启动程序，入库后可在编辑中手动指定。')
            else
              InfoLabel(
                label: '候选启动程序',
                child: ComboBox<String>(
                  isExpanded: true,
                  value: selectedExe,
                  items: [
                    for (final exe in preview.candidateExes)
                      ComboBoxItem<String>(
                        value: exe,
                        child: Text(
                          p.relative(exe, from: preview.extractedDir),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => selectedExe = v);
                  },
                ),
              ),
          ],
        ),
        actions: [
          Button(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消（保留已解压文件）'),
          ),
          FilledButton(
            onPressed: () async {
              final title = titleCtrl.text.trim();
              if (title.isEmpty) return;
              final g = Game(
                name: title,
                nameCn: title,
                directory: preview.extractedDir,
                exePath: selectedExe,
                dirName: p.basename(preview.extractedDir),
              );
              await services.repo.insertGame(g);
              bumpLibrary(ref);
              showNotice('已确认入库：$title');
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text('确认入库'),
          ),
        ],
      ),
    ),
  );
  titleCtrl.dispose();
}

/// KG-18：受控游戏窗口辅助与按作品启用的前台手柄映射配置弹窗。
Future<void> showWindowAndGamepadAssistDialog(
  BuildContext context,
  Game game,
) async {
  final services = tryAppServices();
  if (services == null || game.id == null) {
    showNotice('应用服务未初始化', error: true);
    return;
  }
  final assist = WindowAssistService();
  var gpProfile = await GamepadProfileStore.load(services.settings, game.id!);
  if (!context.mounted) return;

  int? currentGameHwnd() {
    if (services.tracker.trackedGameId != game.id) return null;
    return assist.resolveGameHwnd(services.tracker.currentMatchedPids());
  }

  final initHwnd = currentGameHwnd();
  final initRect =
      initHwnd != null ? assist.backend.getWindowRect(initHwnd) : null;
  final xCtrl = TextEditingController(text: '${initRect?.left ?? 0}');
  final yCtrl = TextEditingController(text: '${initRect?.top ?? 0}');
  final wCtrl = TextEditingController(text: '${initRect?.width ?? 1280}');
  final hCtrl = TextEditingController(text: '${initRect?.height ?? 720}');
  double opacity = 100;
  bool topmost = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final hwnd = currentGameHwnd();
        return ContentDialog(
          constraints: const BoxConstraints(maxWidth: 540),
          title: Row(
            children: [
              const Icon(FluentIcons.window_16_regular, size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text('窗口辅助与手柄映射 · ${game.displayName}')),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FluentSurfaceCard(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hwnd != null
                          ? '已锁定当前游戏窗口（仅作用于本游戏，不影响其他应用）'
                          : '请先启动本作品以启用实时窗口控制',
                      style: FluentTheme.of(ctx).typography.bodyStrong,
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        SizedBox(
                          width: 90,
                          child: TextBox(controller: wCtrl, placeholder: '宽'),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 6),
                          child: Text('×'),
                        ),
                        SizedBox(
                          width: 90,
                          child: TextBox(controller: hCtrl, placeholder: '高'),
                        ),
                        const SizedBox(width: 8),
                        Button(
                          onPressed: hwnd == null
                              ? null
                              : () {
                                  final w = int.tryParse(wCtrl.text) ?? 1280;
                                  final h = int.tryParse(hCtrl.text) ?? 720;
                                  assist.resizeWindow(hwnd, w, h);
                                },
                          child: const Text('调整尺寸'),
                        ),
                        const SizedBox(width: 6),
                        Button(
                          onPressed: hwnd == null
                              ? null
                              : () => assist.centerWindow(hwnd),
                          child: const Text('居中'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        SizedBox(
                          width: 90,
                          child: TextBox(controller: xCtrl, placeholder: 'X'),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 6),
                          child: Text(','),
                        ),
                        SizedBox(
                          width: 90,
                          child: TextBox(controller: yCtrl, placeholder: 'Y'),
                        ),
                        const SizedBox(width: 8),
                        Button(
                          onPressed: hwnd == null
                              ? null
                              : () {
                                  final x = int.tryParse(xCtrl.text) ?? 0;
                                  final y = int.tryParse(yCtrl.text) ?? 0;
                                  assist.moveWindow(hwnd, x, y);
                                },
                          child: const Text('移动位置'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        ToggleSwitch(
                          checked: topmost,
                          content: const Text('窗口置顶'),
                          onChanged: hwnd == null
                              ? null
                              : (v) {
                                  assist.setTopmost(hwnd, v);
                                  setState(() => topmost = v);
                                },
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Row(
                            children: [
                              Text('透明度 ${opacity.round()}%'),
                              Expanded(
                                child: Slider(
                                  value: opacity,
                                  min: 30,
                                  max: 100,
                                  divisions: 14,
                                  onChanged: hwnd == null
                                      ? null
                                      : (v) {
                                          setState(() => opacity = v);
                                          assist.setOpacity(hwnd, v.round());
                                        },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              FluentSurfaceCard(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ToggleSwitch(
                      checked: gpProfile.enabled,
                      content: const Text('为此作品启用手柄映射（仅前台生效，失焦即停）'),
                      onChanged: (v) async {
                        gpProfile = GamepadMappingProfile(
                          enabled: v,
                          bindings: gpProfile.bindings,
                        );
                        await GamepadProfileStore.save(
                          services.settings,
                          game.id!,
                          gpProfile,
                        );
                        if (!v) {
                          services.gamepad.disableImmediately();
                        } else if (services.tracker.trackedGameId == game.id) {
                          services.gamepad.attach(
                            targetPids: services.tracker.currentMatchedPids(),
                            targetPidsProvider:
                                services.tracker.currentMatchedPids,
                            profile: gpProfile,
                          );
                        }
                        if (ctx.mounted) setState(() {});
                      },
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '默认映射：A=Enter / B=Esc / X=Ctrl 快进 / Y=Space 隐藏界面 / LB=PageUp / RB=Tab / 方向键。'
                      '未启用时不加载 XInput 组件。',
                      style: FluentTheme.of(ctx).typography.caption,
                    ),
                    if (services.gamepad.isActive) ...[
                      const SizedBox(height: 8),
                      Button(
                        onPressed: () {
                          services.gamepad.disableImmediately();
                          if (ctx.mounted) setState(() {});
                          showNotice('已快速停用手柄映射');
                        },
                        child: const Text('立即停用当前手柄映射'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          actions: [
            if (hwnd != null)
              Button(
                onPressed: () {
                  assist.restoreDefaults(hwnd);
                  setState(() {
                    topmost = false;
                    opacity = 100;
                  });
                },
                child: const Text('恢复窗口默认'),
              ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('完成'),
            ),
          ],
        );
      },
    ),
  );
  xCtrl.dispose();
  yCtrl.dispose();
  wCtrl.dispose();
  hCtrl.dispose();
}
