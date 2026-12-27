/// 游戏安全跨盘迁移服务（KG-11）。
///
/// 安全设计：
/// - 逐文件复制并支持进度回调与随时取消；
/// - 全部文件复制完成后按**文件大小 + SHA-256**逐文件核验；
/// - 任一环节失败或取消：仅清理未完成的目标副本，原目录与数据库记录完好无损；
/// - 核验 100% 通过后才更新 `games.(directory, exe_path, save_path, rel_path, dir_name)`
///   并通知 `FolderImporter` 去重抑制，避免监控目录重复入库；
/// - 删除原目录需要独立二次确认（默认保留原目录，由显式 `deleteSourceAfterVerify` 或
///   后续独立调用 `deleteOriginalDirectory` 执行）。
library;

import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../data/game_repository.dart';
import '../data/models.dart';
import 'device.dart';
import 'folder_import.dart';

class MoveCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class MoveProgress {
  final String stage; // scanning | copying | verifying | updating | done | cancelled | failed
  final int copiedFiles;
  final int totalFiles;
  final int copiedBytes;
  final int totalBytes;
  final String currentFile;

  const MoveProgress({
    required this.stage,
    required this.copiedFiles,
    required this.totalFiles,
    required this.copiedBytes,
    required this.totalBytes,
    this.currentFile = '',
  });

  double get ratio =>
      totalBytes > 0 ? (copiedBytes / totalBytes).clamp(0.0, 1.0) : 1.0;
}

class MoveGameResult {
  final bool ok;
  final bool cancelled;
  final String message;
  final String oldDirectory;
  final String newDirectory;
  final String newExePath;
  final String newSavePath;
  final bool sourceDeleted;
  final int verifiedFiles;

  const MoveGameResult({
    required this.ok,
    this.cancelled = false,
    this.message = '',
    this.oldDirectory = '',
    this.newDirectory = '',
    this.newExePath = '',
    this.newSavePath = '',
    this.sourceDeleted = false,
    this.verifiedFiles = 0,
  });
}

class GameMoveService {
  static Future<String> _sha256File(File file) async {
    final digest = await crypto.sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  static Future<void> _defaultCopyFile(File src, File dst) async {
    await dst.parent.create(recursive: true);
    await src.copy(dst.path);
  }

  /// 执行跨盘/跨目录安全搬家。
  ///
  /// 注意：`deleteSourceAfterVerify` 默认 `false`，调用方应在迁移成功并经用户单独二次确认后再删除原目录。
  static Future<MoveGameResult> moveGame({
    required Game game,
    required String targetParentDir,
    required GameRepository repo,
    PathRelocator? relocator,
    FolderImporter? importer,
    bool deleteSourceAfterVerify = false,
    MoveCancelToken? cancelToken,
    void Function(MoveProgress)? onProgress,
    Future<void> Function(File src, File dst)? copyFileOverride,
  }) async {
    final srcDirPath = game.directory.trim().isNotEmpty
        ? game.directory.trim()
        : (game.exePath.trim().isNotEmpty ? p.dirname(game.exePath.trim()) : '');
    if (srcDirPath.isEmpty || !Directory(srcDirPath).existsSync()) {
      return const MoveGameResult(ok: false, message: '原游戏目录不存在，无法迁移');
    }

    final normSrc = p.normalize(p.absolute(srcDirPath));
    final normParent = p.normalize(p.absolute(targetParentDir.trim()));
    final dirName = p.basename(normSrc);
    final normDst = p.normalize(p.join(normParent, dirName));

    if (normSrc.toLowerCase() == normDst.toLowerCase()) {
      return const MoveGameResult(ok: false, message: '目标路径与原目录相同');
    }
    if (p.isWithin(normSrc, normDst)) {
      return const MoveGameResult(ok: false, message: '不能将游戏目录迁移到自身子目录中');
    }
    if (Directory(normDst).existsSync() &&
        Directory(normDst).listSync().isNotEmpty) {
      return MoveGameResult(
        ok: false,
        message: '目标目录已存在且非空：$normDst',
      );
    }

    onProgress?.call(const MoveProgress(
      stage: 'scanning',
      copiedFiles: 0,
      totalFiles: 0,
      copiedBytes: 0,
      totalBytes: 0,
    ));

    final files = <({File file, String rel, int size})>[];
    var totalBytes = 0;
    try {
      await for (final entity
          in Directory(normSrc).list(recursive: true, followLinks: false)) {
        if (entity is File) {
          final rel = p.relative(entity.path, from: normSrc);
          final size = await entity.length();
          files.add((file: entity, rel: rel, size: size));
          totalBytes += size;
        }
      }
    } catch (e) {
      return MoveGameResult(ok: false, message: '扫描原目录失败：$e');
    }

    final copier = copyFileOverride ?? _defaultCopyFile;
    var copiedFiles = 0;
    var copiedBytes = 0;

    Future<void> cleanupPartialTarget() async {
      try {
        final d = Directory(normDst);
        if (d.existsSync()) {
          await d.delete(recursive: true);
        }
      } catch (_) {}
    }

    try {
      await Directory(normDst).create(recursive: true);
      // 阶段 1：逐文件复制
      for (final item in files) {
        if (cancelToken?.isCancelled == true) {
          await cleanupPartialTarget();
          onProgress?.call(MoveProgress(
            stage: 'cancelled',
            copiedFiles: copiedFiles,
            totalFiles: files.length,
            copiedBytes: copiedBytes,
            totalBytes: totalBytes,
          ));
          return MoveGameResult(
            ok: false,
            cancelled: true,
            message: '已取消迁移，原目录与数据保持完好',
            oldDirectory: normSrc,
          );
        }
        final dstFile = File(p.join(normDst, item.rel));
        onProgress?.call(MoveProgress(
          stage: 'copying',
          copiedFiles: copiedFiles,
          totalFiles: files.length,
          copiedBytes: copiedBytes,
          totalBytes: totalBytes,
          currentFile: item.rel,
        ));
        await copier(item.file, dstFile);
        copiedFiles++;
        copiedBytes += item.size;
      }

      // 阶段 2：逐文件核验（大小 + SHA-256）
      var verified = 0;
      for (final item in files) {
        if (cancelToken?.isCancelled == true) {
          await cleanupPartialTarget();
          return MoveGameResult(
            ok: false,
            cancelled: true,
            message: '核验期间已取消，原目录完好',
            oldDirectory: normSrc,
          );
        }
        onProgress?.call(MoveProgress(
          stage: 'verifying',
          copiedFiles: verified,
          totalFiles: files.length,
          copiedBytes: totalBytes,
          totalBytes: totalBytes,
          currentFile: item.rel,
        ));
        final dstFile = File(p.join(normDst, item.rel));
        if (!dstFile.existsSync()) {
          throw StateError('目标文件缺失：${item.rel}');
        }
        if (await dstFile.length() != item.size) {
          throw StateError('目标文件大小不一致：${item.rel}');
        }
        final srcHash = await _sha256File(item.file);
        final dstHash = await _sha256File(dstFile);
        if (srcHash != dstHash) {
          throw StateError('目标文件 SHA-256 校验不通过：${item.rel}');
        }
        verified++;
      }

      // 阶段 3：更新数据库中的启动路径、游戏目录与位于游戏目录内的存档路径
      onProgress?.call(MoveProgress(
        stage: 'updating',
        copiedFiles: files.length,
        totalFiles: files.length,
        copiedBytes: totalBytes,
        totalBytes: totalBytes,
      ));

      final oldExe = game.exePath.trim();
      var newExe = oldExe;
      if (oldExe.isNotEmpty) {
        final normOldExe = p.normalize(p.absolute(oldExe));
        if (p.isWithin(normSrc, normOldExe)) {
          newExe = p.join(normDst, p.relative(normOldExe, from: normSrc));
        }
      }

      final oldSave = game.savePath.trim();
      var newSave = oldSave;
      if (oldSave.isNotEmpty) {
        final normOldSave = p.normalize(p.absolute(oldSave));
        if (normOldSave.toLowerCase() == normSrc.toLowerCase()) {
          newSave = normDst;
        } else if (p.isWithin(normSrc, normOldSave)) {
          newSave = p.join(normDst, p.relative(normOldSave, from: normSrc));
        }
      }

      final oldDir = game.directory;
      final oldDirName = game.dirName;
      final oldRelPath = game.relPath;
      game.directory = normDst;
      game.exePath = newExe;
      game.savePath = newSave;
      game.dirName = dirName;
      if (relocator != null) {
        await relocator.rememberRoot(normDst);
        game.relPath = await relocator.relativeFor(normDst);
      }
      try {
        await repo.updateGame(game);
      } catch (_) {
        game.directory = oldDir;
        game.exePath = oldExe;
        game.savePath = oldSave;
        game.dirName = oldDirName;
        game.relPath = oldRelPath;
        rethrow;
      }

      // 通知目录监听忽略旧启动路径，防止原目录未删前或监控重扫时出现重复入库
      if (importer != null && oldExe.isNotEmpty) {
        await importer.ignorePaths([oldExe]);
      }

      var deleted = false;
      if (deleteSourceAfterVerify) {
        deleted = await deleteOriginalDirectory(normSrc);
      }

      onProgress?.call(MoveProgress(
        stage: 'done',
        copiedFiles: files.length,
        totalFiles: files.length,
        copiedBytes: totalBytes,
        totalBytes: totalBytes,
      ));

      return MoveGameResult(
        ok: true,
        message: deleted
            ? '迁移完成并已清理原目录（核验 $verified 个文件）'
            : '迁移并核验完成（$verified 个文件），原目录已保留待确认清理',
        oldDirectory: normSrc,
        newDirectory: normDst,
        newExePath: newExe,
        newSavePath: newSave,
        sourceDeleted: deleted,
        verifiedFiles: verified,
      );
    } catch (e) {
      await cleanupPartialTarget();
      onProgress?.call(MoveProgress(
        stage: 'failed',
        copiedFiles: copiedFiles,
        totalFiles: files.length,
        copiedBytes: copiedBytes,
        totalBytes: totalBytes,
      ));
      return MoveGameResult(
        ok: false,
        message: '迁移失败已回滚，原目录保持完好：$e',
        oldDirectory: normSrc,
      );
    }
  }

  /// 独立二次确认后清理原目录。
  static Future<bool> deleteOriginalDirectory(String oldDirPath) async {
    final d = Directory(oldDirPath);
    if (!d.existsSync()) return true;
    try {
      await d.delete(recursive: true);
      return !d.existsSync();
    } catch (_) {
      return false;
    }
  }
}
