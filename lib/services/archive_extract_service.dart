/// 已通关游戏安全封存/恢复与压缩包有界内存流式隔离解压入库预览服务（KG-17）。
///
/// 安全与内存约束：
/// - 全程基于 `InputFileStream` / `OutputFileStream` 与分块有界输出流解码、校验和解压，
///   严禁把整个归档或单个超大成员读入内存；
/// - 封存时超过内存压缩阈值的单文件自动以 STORE 流式直通写入，先写本次专属 `.creating`
///   临时归档并执行流式实际字节数 + CRC32 完整性复验；校验失败或取消仅删本次临时包并完整保留原目录；
/// - 解压先两遍校验：Pass 1 拦截 Zip Slip（`..`/绝对路径/盘符/空字节）、符号链接、加密成员、
///   文件数/单文件/总解压上限与目标盘剩余空间；Pass 2 流式写入本次专属暂存目录，按实际解压字节
///   实时熔断 Zip Bomb 并校验 CRC32，全部通过后原子改名发布，失败/取消仅清理本次专属暂存目录；
/// - 封存与移除原文件分两步独立确认；解压仅产出预览，绝不自动入库。
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win;

import '../core/utils.dart';
import '../data/game_repository.dart';
import '../data/models.dart';
import '../data/settings_store.dart';

class ArchiveCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class ArchiveSecurityLimits {
  final int maxFiles;
  final int maxUncompressedBytes;
  final int maxSingleFileBytes;

  /// `archive 4.3.0` 的 DEFLATE 编码会按单文件在内存压缩；超过此阈值的单文件封存时
  /// 自动切换 STORE（零全文件内存缓冲）直通文件流，确保大包封存内存有界。
  final int maxDeflateInMemoryBytes;

  const ArchiveSecurityLimits({
    this.maxFiles = 4096,
    this.maxUncompressedBytes = 2 * 1024 * 1024 * 1024, // 2 GiB
    this.maxSingleFileBytes = 2 * 1024 * 1024 * 1024, // 2 GiB
    this.maxDeflateInMemoryBytes = 32 * 1024 * 1024, // 32 MiB
  });
}

class _ArchiveAbortException implements Exception {
  final String code; // cancelled | limit | corrupt | unsupported
  final String message;
  const _ArchiveAbortException(this.code, this.message);
  @override
  String toString() => message;
}

class _SharedByteCounter {
  int total = 0;
}

/// 有界内存输出流：实时统计单文件与全局实际解压字节、增量计算 CRC32、响应取消并拦截超限。
class _BoundedZipOutputStream extends OutputStream {
  static const int _chunkSize = 64 * 1024;

  final OutputFileStream? _fileSink;
  final _SharedByteCounter _totalCounter;
  final int _maxSingleFileBytes;
  final int _maxTotalBytes;
  final ArchiveCancelToken? _cancelToken;

  int entryBytes = 0;
  int crc32 = 0;

  _BoundedZipOutputStream({
    OutputFileStream? fileSink,
    required _SharedByteCounter totalCounter,
    required int maxSingleFileBytes,
    required int maxTotalBytes,
    ArchiveCancelToken? cancelToken,
  })  : _fileSink = fileSink,
        _totalCounter = totalCounter,
        _maxSingleFileBytes = maxSingleFileBytes,
        _maxTotalBytes = maxTotalBytes,
        _cancelToken = cancelToken,
        super(byteOrder: ByteOrder.littleEndian);

  void _checkGuard(int incomingBytes) {
    if (_cancelToken?.isCancelled == true) {
      throw const _ArchiveAbortException('cancelled', '操作已取消，已清理本次暂存并保留原件');
    }
    if (entryBytes + incomingBytes > _maxSingleFileBytes) {
      throw _ArchiveAbortException(
        'limit',
        '单个成员实际解压体积超过安全上限（>$_maxSingleFileBytes 字节），已中止解压',
      );
    }
    if (_totalCounter.total + incomingBytes > _maxTotalBytes) {
      throw _ArchiveAbortException(
        'limit',
        '实际解压总体积超过安全上限（>$_maxTotalBytes 字节），已中止解压',
      );
    }
  }

  @override
  int get length => entryBytes;

  @override
  void clear() {}

  @override
  void flush() => _fileSink?.flush();

  @override
  void writeByte(int value) {
    _checkGuard(1);
    final b = value & 0xff;
    crc32 = getCrc32Byte(crc32, b);
    entryBytes++;
    _totalCounter.total++;
    _fileSink?.writeByte(b);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final len = length ?? bytes.length;
    if (len <= 0) return;
    _checkGuard(len);
    final slice = (len == bytes.length) ? bytes : bytes.sublist(0, len);
    crc32 = getCrc32(slice, crc32);
    entryBytes += len;
    _totalCounter.total += len;
    _fileSink?.writeBytes(bytes, length: len);
  }

  @override
  void writeStream(InputStream stream) {
    while (!stream.isEOS) {
      final n = math.min(_chunkSize, stream.length);
      if (n <= 0) break;
      final chunk = stream.readBytes(n).toUint8List();
      if (chunk.isEmpty) break;
      writeBytes(chunk);
    }
  }

  @override
  Uint8List subset(int start, [int? end]) =>
      throw UnsupportedError('流式有界校验/解压不支持随机内存切片');

  @override
  void closeSync() => _fileSink?.closeSync();

  @override
  Future<void> close() async => _fileSink?.close();
}

class ArchivedGameInfo {
  final int gameId;
  final String archivePath;
  final String originalDir;
  final String relativeExePath;
  final DateTime archivedAt;
  final int fileCount;

  const ArchivedGameInfo({
    required this.gameId,
    required this.archivePath,
    required this.originalDir,
    required this.relativeExePath,
    required this.archivedAt,
    required this.fileCount,
  });

  Map<String, dynamic> toJson() => {
        'gameId': gameId,
        'archivePath': archivePath,
        'originalDir': originalDir,
        'relativeExePath': relativeExePath,
        'archivedAt': archivedAt.toIso8601String(),
        'fileCount': fileCount,
      };

  static ArchivedGameInfo? fromJson(Map<String, dynamic> m) {
    final archivePath = (m['archivePath'] ?? '').toString().trim();
    if (archivePath.isEmpty) return null;
    return ArchivedGameInfo(
      gameId: (m['gameId'] as num?)?.toInt() ?? 0,
      archivePath: archivePath,
      originalDir: (m['originalDir'] ?? '').toString(),
      relativeExePath: (m['relativeExePath'] ?? '').toString(),
      archivedAt:
          DateTime.tryParse((m['archivedAt'] ?? '').toString()) ?? DateTime.now(),
      fileCount: (m['fileCount'] as num?)?.toInt() ?? 0,
    );
  }
}

class ArchiveResult {
  final bool ok;
  final bool cancelled;
  final String message;
  final String archivePath;
  final int verifiedFiles;

  const ArchiveResult({
    required this.ok,
    this.cancelled = false,
    required this.message,
    this.archivePath = '',
    this.verifiedFiles = 0,
  });
}

class ArchiveImportPreview {
  final bool ok;
  final bool cancelled;
  final String message;
  final String extractedDir;
  final String suggestedTitle;
  final List<String> candidateExes;
  final int extractedFiles;
  final int totalBytes;

  const ArchiveImportPreview({
    required this.ok,
    this.cancelled = false,
    this.message = '',
    this.extractedDir = '',
    this.suggestedTitle = '',
    this.candidateExes = const [],
    this.extractedFiles = 0,
    this.totalBytes = 0,
  });
}

class ArchiveExtractService {
  static String archiveKey(int gameId) => 'archive.game_$gameId';

  static const Set<String> supportedExtensions = {'.zip', '.7z', '.rar'};

  static final _rand = math.Random();

  static bool isSupportedArchivePath(String path) =>
      supportedExtensions.contains(p.extension(path).toLowerCase());

  static String _uniqueRunTag() =>
      '${DateTime.now().microsecondsSinceEpoch}_${_rand.nextInt(1 << 20).toRadixString(16)}';

  /// 查询目标路径所在磁盘的当前可用字节数（Windows 走 Win32 GetDiskFreeSpaceExW，失败返回 null）。
  static int? queryFreeDiskBytes(String targetPath) {
    if (!Platform.isWindows) return null;
    try {
      var probe = p.normalize(p.absolute(targetPath));
      while (probe.isNotEmpty && !Directory(probe).existsSync()) {
        final parent = p.dirname(probe);
        if (parent == probe) break;
        probe = parent;
      }
      if (probe.isEmpty) return null;
      return using((arena) {
        final lpDir = probe.toNativeUtf16(allocator: arena);
        final freeAvail = arena<Uint64>();
        final totalBytes = arena<Uint64>();
        final totalFree = arena<Uint64>();
        final ok =
            win.GetDiskFreeSpaceEx(lpDir, freeAvail, totalBytes, totalFree);
        return ok != 0 ? freeAvail.value : null;
      });
    } catch (_) {
      return null;
    }
  }

  /// 分块流式计算单个文件的大小与 CRC32（不把整文件加载进内存）。
  static Future<({int size, int crc32})> _streamFileSizeAndCrc32(
    File file, {
    ArchiveCancelToken? cancelToken,
  }) async {
    var total = 0;
    var crc = 0;
    await for (final chunk in file.openRead()) {
      if (cancelToken?.isCancelled == true) {
        throw const _ArchiveAbortException('cancelled', '已取消封存，原目录保持完好');
      }
      if (chunk.isEmpty) continue;
      crc = getCrc32(chunk, crc);
      total += chunk.length;
    }
    return (size: total, crc32: crc);
  }

  static bool _isEncryptedZipEntry(ArchiveFile entry) {
    final raw = entry.rawContent;
    if (raw is ZipFile) {
      return (raw.flags & 0x1) != 0;
    }
    return false;
  }

  static bool _isSymlinkEntry(ArchiveFile entry) =>
      entry.isSymbolicLink || ((entry.mode & 0xf000) == 0xa000);

  /// 严格校验归档内条目路径是否安全且完全落在 [destDir] 内（防 Zip Slip）。
  static String? safeResolveEntry(String entryName, String destDir) {
    if (entryName.isEmpty || entryName.contains('\x00')) return null;
    final normalizedEntry = entryName.replaceAll('\\', '/');
    if (normalizedEntry.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(normalizedEntry)) {
      return null;
    }
    final parts = normalizedEntry.split('/');
    for (final seg in parts) {
      if (seg == '..') return null;
    }
    final normDest = p.normalize(p.absolute(destDir));
    final resolved = p.normalize(p.join(normDest, normalizedEntry));
    if (resolved.toLowerCase() == normDest.toLowerCase()) return null;
    if (!p.isWithin(normDest, resolved)) return null;
    return resolved;
  }

  /// 读取单作封存元数据（若未封存则返回 null）。
  static Future<ArchivedGameInfo?> loadArchiveInfo(
    SettingsStore settings,
    int gameId,
  ) async {
    final raw = await settings.getString(archiveKey(gameId), '');
    if (raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return ArchivedGameInfo.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  /// 封存已通关游戏目录为 `.zip` 归档，流式校验通过后原子发布，默认保留原目录等待用户二次确认删除。
  static Future<ArchiveResult> archiveGame({
    required Game game,
    required String archiveTargetDir,
    required SettingsStore settings,
    ArchiveSecurityLimits limits = const ArchiveSecurityLimits(),
    ArchiveCancelToken? cancelToken,
    int? Function(String path)? freeSpaceBytesFn,
    Future<bool> Function(String zipPath, int expectedFiles)? verifyOverride,
  }) async {
    final gid = game.id;
    if (gid == null || gid <= 0) {
      return const ArchiveResult(ok: false, message: '作品尚未入库，无法封存');
    }
    final srcDirPath = game.directory.trim().isNotEmpty
        ? game.directory.trim()
        : (game.exePath.trim().isNotEmpty ? p.dirname(game.exePath.trim()) : '');
    if (srcDirPath.isEmpty || !Directory(srcDirPath).existsSync()) {
      return const ArchiveResult(ok: false, message: '原游戏目录不存在，无法封存');
    }

    final normSrc = p.normalize(p.absolute(srcDirPath));
    final normArchiveDir = p.normalize(p.absolute(archiveTargetDir.trim()));
    if (normSrc.toLowerCase() == normArchiveDir.toLowerCase() ||
        p.isWithin(normSrc, normArchiveDir)) {
      return const ArchiveResult(
        ok: false,
        message: '归档存放目录不能位于原游戏目录内部，请选择独立目录',
      );
    }
    await Directory(normArchiveDir).create(recursive: true);
    final safeBase = game.displayName
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .trim();
    final zipPath = p.join(
      normArchiveDir,
      '${safeBase.isEmpty ? 'game' : safeBase}_$gid.zip',
    );
    final tempPath = '$zipPath.${_uniqueRunTag()}.creating';

    Future<void> cleanupRunTemp() async {
      final f = File(tempPath);
      if (f.existsSync()) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }

    try {
      final expectedMeta = <String, ({int size, int crc32})>{};
      final sourceFiles = <({File file, String rel, int size})>[];
      var totalSourceBytes = 0;

      await for (final entity
          in Directory(normSrc).list(recursive: true, followLinks: false)) {
        if (cancelToken?.isCancelled == true) {
          return const ArchiveResult(
            ok: false,
            cancelled: true,
            message: '已取消封存，原目录保持完好',
          );
        }
        if (entity is Link) continue;
        if (entity is! File) continue;
        final rel = p.relative(entity.path, from: normSrc).replaceAll('\\', '/');
        if (sourceFiles.length + 1 > limits.maxFiles) {
          return ArchiveResult(
            ok: false,
            message: '原目录文件数超过封存安全上限（>${limits.maxFiles}），已拒绝封存',
          );
        }
        final stat = await _streamFileSizeAndCrc32(
          entity,
          cancelToken: cancelToken,
        );
        if (stat.size > limits.maxSingleFileBytes) {
          return ArchiveResult(
            ok: false,
            message: '单文件超过封存安全上限（>${limits.maxSingleFileBytes} 字节），已拒绝封存',
          );
        }
        totalSourceBytes += stat.size;
        if (totalSourceBytes > limits.maxUncompressedBytes) {
          return ArchiveResult(
            ok: false,
            message:
                '原目录总大小超过封存安全上限（>${limits.maxUncompressedBytes} 字节），已拒绝封存',
          );
        }
        expectedMeta[rel] = stat;
        sourceFiles.add((file: entity, rel: rel, size: stat.size));
      }

      final freeBytes = (freeSpaceBytesFn ?? queryFreeDiskBytes)(normArchiveDir);
      if (freeBytes != null && totalSourceBytes > freeBytes) {
        return ArchiveResult(
          ok: false,
          message:
              '目标磁盘可用空间不足（需要至少 $totalSourceBytes 字节，当前可用 $freeBytes 字节），已中止封存',
        );
      }

      final encoder = ZipFileEncoder();
      var encoderOpen = false;
      try {
        encoder.create(tempPath);
        encoderOpen = true;
        for (final item in sourceFiles) {
          if (cancelToken?.isCancelled == true) {
            throw const _ArchiveAbortException('cancelled', '已取消封存，原目录保持完好');
          }
          // 超过内存压缩阈值的单文件自动走 STORE 流式写入，避免 archive DEFLATE 内存膨胀
          final level = item.size > limits.maxDeflateInMemoryBytes
              ? ZipFileEncoder.store
              : ZipFileEncoder.gzip;
          await encoder.addFile(item.file, item.rel, level);
        }
        await encoder.close();
        encoderOpen = false;
      } finally {
        if (encoderOpen) {
          try {
            await encoder.close();
          } catch (_) {}
        }
      }

      // 流式有界内存完整性复验（校验全部文件实际解压字节数 + CRC32）
      final verifiedOk = verifyOverride != null
          ? await verifyOverride(tempPath, expectedMeta.length)
          : await verifyZipIntegrityStreaming(
              tempPath,
              expectedMeta: expectedMeta,
              limits: limits,
              cancelToken: cancelToken,
            );
      if (!verifiedOk) {
        await cleanupRunTemp();
        return const ArchiveResult(
          ok: false,
          message: '归档完整性校验失败，已清理临时包并完整保留原目录',
        );
      }

      if (File(zipPath).existsSync()) await File(zipPath).delete();
      await File(tempPath).rename(zipPath);

      var relExe = '';
      if (game.exePath.trim().isNotEmpty) {
        final normExe = p.normalize(p.absolute(game.exePath.trim()));
        if (p.isWithin(normSrc, normExe)) {
          relExe = p.relative(normExe, from: normSrc).replaceAll('\\', '/');
        }
      }

      final info = ArchivedGameInfo(
        gameId: gid,
        archivePath: zipPath,
        originalDir: normSrc,
        relativeExePath: relExe,
        archivedAt: DateTime.now(),
        fileCount: expectedMeta.length,
      );
      await settings.setString(archiveKey(gid), jsonEncode(info.toJson()));

      return ArchiveResult(
        ok: true,
        message: '封存并流式校验完成（${expectedMeta.length} 个文件），原目录已保留待确认清理',
        archivePath: zipPath,
        verifiedFiles: expectedMeta.length,
      );
    } on _ArchiveAbortException catch (e) {
      await cleanupRunTemp();
      return ArchiveResult(
        ok: false,
        cancelled: e.code == 'cancelled',
        message: e.message,
      );
    } catch (e) {
      await cleanupRunTemp();
      return ArchiveResult(
        ok: false,
        message: '封存失败，原目录保持完好：$e',
      );
    }
  }

  /// 有界内存流式校验 ZIP 归档完整性（基于 InputFileStream，逐成员验证实际解压大小与 CRC32）。
  static Future<bool> verifyZipIntegrityStreaming(
    String zipPath, {
    Map<String, ({int size, int crc32})>? expectedMeta,
    ArchiveSecurityLimits limits = const ArchiveSecurityLimits(),
    ArchiveCancelToken? cancelToken,
  }) async {
    InputFileStream? input;
    try {
      input = InputFileStream(zipPath, bufferSize: 64 * 1024);
      final archive = ZipDecoder().decodeStream(input);
      final totalCounter = _SharedByteCounter();
      var matched = 0;
      for (final entry in archive.files) {
        if (cancelToken?.isCancelled == true) return false;
        if (_isSymlinkEntry(entry)) return false;
        if (!entry.isFile) continue;
        if (_isEncryptedZipEntry(entry)) return false;

        final name = entry.name.replaceAll('\\', '/');
        final exp = expectedMeta?[name];
        if (expectedMeta != null && exp == null) return false;
        if (entry.size < 0 || entry.size > limits.maxSingleFileBytes) {
          return false;
        }
        if (exp != null && entry.size != exp.size) return false;

        final maxThisEntry =
            exp != null ? math.min(exp.size, limits.maxSingleFileBytes) : limits.maxSingleFileBytes;
        final verifier = _BoundedZipOutputStream(
          totalCounter: totalCounter,
          maxSingleFileBytes: maxThisEntry,
          maxTotalBytes: limits.maxUncompressedBytes,
          cancelToken: cancelToken,
        );
        entry.writeContent(verifier, freeMemory: true);

        if (verifier.entryBytes != entry.size) return false;
        if (entry.crc32 != null && verifier.crc32 != entry.crc32) return false;
        if (exp != null &&
            (verifier.entryBytes != exp.size || verifier.crc32 != exp.crc32)) {
          return false;
        }
        matched++;
        if (matched > limits.maxFiles) return false;
      }
      if (expectedMeta != null && matched != expectedMeta.length) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      if (input != null) {
        try {
          await input.close();
        } catch (_) {}
      }
    }
  }

  /// 在用户独立二次确认后移除已封存游戏的原目录（删除前再次验证归档包存在）。
  static Future<bool> removeArchivedOriginalDir({
    required SettingsStore settings,
    required int gameId,
  }) async {
    final info = await loadArchiveInfo(settings, gameId);
    if (info == null || !File(info.archivePath).existsSync()) return false;
    final dir = Directory(info.originalDir);
    if (!dir.existsSync()) return true;
    try {
      await dir.delete(recursive: true);
      return !dir.existsSync();
    } catch (_) {
      return false;
    }
  }

  /// 将封存归档恢复到可启动状态，并回写 `games.(directory, exe_path)`。
  static Future<ArchiveResult> restoreArchivedGame({
    required Game game,
    required SettingsStore settings,
    required GameRepository repo,
    String? targetDir,
    ArchiveSecurityLimits limits = const ArchiveSecurityLimits(),
    ArchiveCancelToken? cancelToken,
  }) async {
    final gid = game.id;
    if (gid == null || gid <= 0) {
      return const ArchiveResult(ok: false, message: '无效作品编号');
    }
    final info = await loadArchiveInfo(settings, gid);
    if (info == null || !File(info.archivePath).existsSync()) {
      return const ArchiveResult(ok: false, message: '未找到有效的封存归档文件');
    }
    final dest = (targetDir?.trim().isNotEmpty == true)
        ? targetDir!.trim()
        : info.originalDir;
    final preview = await extractArchiveIsolated(
      archivePath: info.archivePath,
      destDir: dest,
      limits: limits,
      cancelToken: cancelToken,
    );
    if (!preview.ok) {
      return ArchiveResult(
        ok: false,
        cancelled: preview.cancelled,
        message: '恢复解压失败：${preview.message}',
      );
    }

    var restoredExe = '';
    if (info.relativeExePath.isNotEmpty) {
      final candidate = p.normalize(p.join(dest, info.relativeExePath));
      if (File(candidate).existsSync()) {
        restoredExe = candidate;
      }
    }
    if (restoredExe.isEmpty && preview.candidateExes.isNotEmpty) {
      restoredExe = preview.candidateExes.first;
    }

    game.directory = p.normalize(p.absolute(dest));
    if (restoredExe.isNotEmpty) {
      game.exePath = restoredExe;
    }
    await repo.updateGame(game);
    await settings.setString(archiveKey(gid), '');

    return ArchiveResult(
      ok: true,
      message: '已从封存归档恢复（${preview.extractedFiles} 个文件），可直接启动',
      archivePath: info.archivePath,
      verifiedFiles: preview.extractedFiles,
    );
  }

  static final _toolExeRe = RegExp(
    r'^(unins|uninstall|setup|install|vcredist|dxsetup|config|patch|crash)',
    caseSensitive: false,
  );

  /// 有界内存流式隔离解压 `.zip` 到本次专属暂存目录，校验通过后原子发布并产出入库预览。
  ///
  /// 不会自动写入游戏库；失败/超限/取消仅清理本次专属暂存目录，绝不触碰原压缩包或目标位置已有文件。
  static Future<ArchiveImportPreview> extractArchiveIsolated({
    required String archivePath,
    required String destDir,
    ArchiveSecurityLimits limits = const ArchiveSecurityLimits(),
    ArchiveCancelToken? cancelToken,
    int? Function(String path)? freeSpaceBytesFn,
  }) async {
    final file = File(archivePath);
    if (!file.existsSync()) {
      return const ArchiveImportPreview(ok: false, message: '压缩包文件不存在');
    }
    final ext = p.extension(archivePath).toLowerCase();
    if (ext != '.zip') {
      return ArchiveImportPreview(
        ok: false,
        message: '暂仅内置支持 .zip 安全隔离解压（$ext 请先使用外部 7-Zip 解压后再拖入目录）',
      );
    }

    final normDest = p.normalize(p.absolute(destDir));
    final destDirectory = Directory(normDest);
    if (destDirectory.existsSync() && destDirectory.listSync().isNotEmpty) {
      return ArchiveImportPreview(
        ok: false,
        message: '目标解压目录已存在且非空，已拒绝覆盖：$normDest',
      );
    }

    final stagingDirPath = '$normDest.staging_${_uniqueRunTag()}';
    InputFileStream? input;

    Future<void> cleanupStagingOnly() async {
      final d = Directory(stagingDirPath);
      if (d.existsSync()) {
        try {
          await d.delete(recursive: true);
        } catch (_) {}
      }
    }

    try {
      input = InputFileStream(archivePath, bufferSize: 64 * 1024);
      final archive = ZipDecoder().decodeStream(input);

      var fileCount = 0;
      var declaredUncompressed = 0;

      // 第一遍：仅检查 Central Directory 元数据（不读取成员体），拦截越界/符号链接/加密/超限/空间不足
      for (final entry in archive.files) {
        if (cancelToken?.isCancelled == true) {
          return const ArchiveImportPreview(
            ok: false,
            cancelled: true,
            message: '已取消解压，未写入任何目标文件',
          );
        }
        if (_isSymlinkEntry(entry)) {
          return ArchiveImportPreview(
            ok: false,
            message: '检测到符号链接条目（${entry.name}），已阻止解压以防越界访问',
          );
        }
        if (!entry.isFile) {
          // 目录条目也需通过路径穿越校验
          final trimmed = entry.name.replaceAll(RegExp(r'[/\\]+$'), '');
          if (trimmed.isNotEmpty &&
              safeResolveEntry(trimmed, stagingDirPath) == null) {
            return ArchiveImportPreview(
              ok: false,
              message: '检测到恶意路径穿越目录（Zip Slip）：${entry.name}，已阻止解压',
            );
          }
          continue;
        }
        if (_isEncryptedZipEntry(entry)) {
          return ArchiveImportPreview(
            ok: false,
            message: '暂不支持加密 ZIP 条目（当前流式有界内存模式无法安全解密 ${entry.name}），请先手动解压',
          );
        }
        fileCount++;
        if (fileCount > limits.maxFiles) {
          return ArchiveImportPreview(
            ok: false,
            message: '压缩包文件数超过安全上限（>${limits.maxFiles}），已拦截解压',
          );
        }
        final entrySize = entry.size;
        if (entrySize < 0) {
          return const ArchiveImportPreview(ok: false, message: '压缩包条目大小异常');
        }
        if (entrySize > limits.maxSingleFileBytes) {
          return ArchiveImportPreview(
            ok: false,
            message:
                '单个文件体积超过安全上限（>${limits.maxSingleFileBytes} 字节）：${entry.name}，已拦截解压',
          );
        }
        declaredUncompressed += entrySize;
        if (declaredUncompressed > limits.maxUncompressedBytes) {
          return ArchiveImportPreview(
            ok: false,
            message:
                '压缩包解压体积超过安全上限（>${limits.maxUncompressedBytes} 字节），已拦截解压',
          );
        }
        if (safeResolveEntry(entry.name, stagingDirPath) == null) {
          return ArchiveImportPreview(
            ok: false,
            message: '检测到恶意路径穿越条目（Zip Slip）：${entry.name}，已阻止解压',
          );
        }
      }

      // 目标磁盘可用空间预检
      final freeBytes = (freeSpaceBytesFn ?? queryFreeDiskBytes)(p.dirname(normDest));
      if (freeBytes != null && declaredUncompressed > freeBytes) {
        return ArchiveImportPreview(
          ok: false,
          message:
              '目标磁盘可用空间不足（需要至少 $declaredUncompressed 字节，当前可用 $freeBytes 字节），已拦截解压',
        );
      }

      // 第二遍：有界内存分块流式解压到本次专属暂存目录，实时拦截实际超限（Zip Bomb）与 CRC32 损坏
      await Directory(stagingDirPath).create(recursive: true);
      final relExes = <String>[];
      final totalCounter = _SharedByteCounter();

      for (final entry in archive.files) {
        if (cancelToken?.isCancelled == true) {
          throw const _ArchiveAbortException('cancelled', '已取消解压，已清理本次暂存并保留原件');
        }
        if (!entry.isFile) continue;
        final outPath = safeResolveEntry(entry.name, stagingDirPath)!;
        await File(outPath).parent.create(recursive: true);

        final fileSink = OutputFileStream(outPath, bufferSize: 64 * 1024);
        final bounded = _BoundedZipOutputStream(
          fileSink: fileSink,
          totalCounter: totalCounter,
          maxSingleFileBytes: limits.maxSingleFileBytes,
          maxTotalBytes: limits.maxUncompressedBytes,
          cancelToken: cancelToken,
        );
        try {
          entry.writeContent(bounded, freeMemory: true);
        } finally {
          bounded.closeSync();
        }

        if (bounded.entryBytes != entry.size) {
          throw _ArchiveAbortException(
            'corrupt',
            '压缩包成员损坏或声明大小不匹配（${entry.name}），已清理暂存并中止解压',
          );
        }
        if (entry.crc32 != null && bounded.crc32 != entry.crc32) {
          throw _ArchiveAbortException(
            'corrupt',
            '压缩包成员 CRC32 校验失败（${entry.name}），文件可能已损坏，已清理暂存',
          );
        }

        if (p.extension(outPath).toLowerCase() == '.exe' &&
            !_toolExeRe.hasMatch(p.basenameWithoutExtension(outPath))) {
          relExes.add(p.relative(outPath, from: stagingDirPath));
        }
      }

      await input.close();
      input = null;

      // 全部校验通过后，将本次专属暂存目录原子发布到目标目录
      await Directory(p.dirname(normDest)).create(recursive: true);
      if (destDirectory.existsSync()) {
        if (destDirectory.listSync().isNotEmpty) {
          await cleanupStagingOnly();
          return ArchiveImportPreview(
            ok: false,
            message: '目标解压目录在解压期间变为非空，已取消发布并清理暂存：$normDest',
          );
        }
        await destDirectory.delete();
      }
      await Directory(stagingDirPath).rename(normDest);

      final exes = [for (final rel in relExes) p.join(normDest, rel)]
        ..sort((a, b) => a.length.compareTo(b.length));
      final baseName = p.basenameWithoutExtension(archivePath);
      final suggested = cleanExeName('$baseName.exe');

      return ArchiveImportPreview(
        ok: true,
        message: '已流式隔离解压并校验 $fileCount 个文件，请确认候选程序后入库',
        extractedDir: normDest,
        suggestedTitle: suggested.isNotEmpty ? suggested : baseName,
        candidateExes: exes,
        extractedFiles: fileCount,
        totalBytes: totalCounter.total,
      );
    } on _ArchiveAbortException catch (e) {
      await cleanupStagingOnly();
      return ArchiveImportPreview(
        ok: false,
        cancelled: e.code == 'cancelled',
        message: e.message,
      );
    } catch (e) {
      await cleanupStagingOnly();
      return ArchiveImportPreview(ok: false, message: '解压失败，已清理本次暂存：$e');
    } finally {
      if (input != null) {
        try {
          await input.close();
        } catch (_) {}
      }
    }
  }
}
