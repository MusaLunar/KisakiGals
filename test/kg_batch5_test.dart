import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:kisakigals/core/media_paths.dart';
import 'package:kisakigals/data/db.dart';
import 'package:kisakigals/data/game_repository.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/services/archive_extract_service.dart';
import 'package:kisakigals/services/device.dart';
import 'package:kisakigals/services/folder_import.dart';
import 'package:kisakigals/services/game_move_service.dart';
import 'package:kisakigals/services/gamepad_mapper_service.dart';
import 'package:kisakigals/services/storage_manager_service.dart';
import 'package:kisakigals/services/window_assist_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:test/test.dart';

class _FakeWindowBackend implements WindowAssistBackend {
  final Map<int, GameWindowGeometry> rects = {
    1001: const GameWindowGeometry(left: 10, top: 20, width: 800, height: 600),
    2002: const GameWindowGeometry(left: 0, top: 0, width: 1000, height: 700),
  };
  final Map<int, bool> topmost = {};
  final Map<int, int> opacity = {};
  final List<int> touchedHwnds = [];

  @override
  GameWindowGeometry? getWindowRect(int hwnd) => rects[hwnd];

  @override
  ({int width, int height}) getWorkAreaSize() => (width: 1920, height: 1080);

  @override
  bool moveAndResize(int hwnd, {int? x, int? y, int? width, int? height}) {
    touchedHwnds.add(hwnd);
    final cur = rects[hwnd];
    if (cur == null) return false;
    rects[hwnd] = GameWindowGeometry(
      left: x ?? cur.left,
      top: y ?? cur.top,
      width: width ?? cur.width,
      height: height ?? cur.height,
    );
    return true;
  }

  @override
  bool setTopmost(int hwnd, bool v) {
    touchedHwnds.add(hwnd);
    topmost[hwnd] = v;
    return true;
  }

  @override
  bool setOpacityPercent(int hwnd, int percent) {
    touchedHwnds.add(hwnd);
    opacity[hwnd] = percent;
    return true;
  }
}

class _FakeGamepadInput implements GamepadInputSource {
  int mask = 0;
  @override
  int readButtonsMask() => mask;
}

class _RecordingKeyboard implements SyntheticKeyboardSink {
  final List<String> events = [];
  @override
  void keyDown(int vk) => events.add('down:$vk');
  @override
  void keyUp(int vk) => events.add('up:$vk');
}

void main() {
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('kg_batch5_');
    MediaPaths.install(tempDir.path);
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('KG-11 跨盘安全搬家、路径与监听联动、空间统计与缓存清理', () {
    test('模拟复制中断时自动清理残余副本，原目录与数据库记录完好', () async {
      final db = await openAppDb(p.join(tempDir.path, 'move_fail.db'));
      addTearDown(db.close);
      final repo = GameRepository(db);

      final srcDir = Directory(p.join(tempDir.path, 'src', 'MyVN'));
      await srcDir.create(recursive: true);
      final exe = File(p.join(srcDir.path, 'MyVN.exe'))
        ..writeAsStringSync('exe-payload');
      File(p.join(srcDir.path, 'data.xp3')).writeAsStringSync('big-asset');

      final game = Game(
        name: 'MyVN',
        directory: srcDir.path,
        exePath: exe.path,
      );
      await repo.insertGame(game);

      final dstParent = Directory(p.join(tempDir.path, 'dst'));
      await dstParent.create(recursive: true);

      var count = 0;
      final res = await GameMoveService.moveGame(
        game: game,
        targetParentDir: dstParent.path,
        repo: repo,
        copyFileOverride: (src, dst) async {
          count++;
          if (count == 2) throw const FileSystemException('Simulated disk full');
          await dst.parent.create(recursive: true);
          await src.copy(dst.path);
        },
      );

      expect(res.ok, isFalse);
      // 原目录文件完好
      expect(File(p.join(srcDir.path, 'MyVN.exe')).existsSync(), isTrue);
      expect(File(p.join(srcDir.path, 'data.xp3')).existsSync(), isTrue);
      // 未完成的目标副本已回滚删除
      expect(Directory(p.join(dstParent.path, 'MyVN')).existsSync(), isFalse);
      // 数据库原路径未被改写
      final fetched = await repo.getGame(game.id!);
      expect(fetched!.exePath, exe.path);
    });

    test('迁移校验成功后更新启动与目录内存档路径，监控扫描不重复入库，单独确认后删除原目录', () async {
      final db = await openAppDb(p.join(tempDir.path, 'move_ok.db'));
      addTearDown(db.close);
      final repo = GameRepository(db);
      final settings = SettingsStore(db);
      final relocator = PathRelocator(settings, repo);

      final srcDir = Directory(p.join(tempDir.path, 'driveC', 'Clannad'));
      final saveInDir = Directory(p.join(srcDir.path, 'savedata'));
      await saveInDir.create(recursive: true);
      final exe = File(p.join(srcDir.path, 'Clannad.exe'))
        ..writeAsBytesSync(List<int>.filled(64, 7));
      File(p.join(saveInDir.path, 'slot01.sav')).writeAsStringSync('save-data');

      final game = Game(
        name: 'Clannad',
        directory: srcDir.path,
        exePath: exe.path,
        savePath: saveInDir.path,
      );
      await repo.insertGame(game);

      final dstParent = Directory(p.join(tempDir.path, 'driveD'));
      await dstParent.create(recursive: true);

      final res = await GameMoveService.moveGame(
        game: game,
        targetParentDir: dstParent.path,
        repo: repo,
        relocator: relocator,
        deleteSourceAfterVerify: false,
      );

      expect(res.ok, isTrue);
      expect(res.verifiedFiles, 2);
      expect(res.sourceDeleted, isFalse);
      expect(File(res.newExePath).existsSync(), isTrue);
      expect(res.newSavePath, p.join(res.newDirectory, 'savedata'));
      expect(Directory(srcDir.path).existsSync(), isTrue);

      // 扫描新目标目录根：已更新路径的作品绝不被重复识别为新候选
      final allGames = await repo.listGames();
      final scan = await scanFolders([dstParent.path], allGames);
      expect(scan.games, isEmpty);
      expect(scan.existing, 1);

      // 单独确认删除原目录
      final deleted = await GameMoveService.deleteOriginalDirectory(res.oldDirectory);
      expect(deleted, isTrue);
      expect(Directory(srcDir.path).existsSync(), isFalse);
    });

    test('搬家更新数据库失败时自动回滚副本且不污染原 Game 内存路径', () async {
      final db = await openAppDb(p.join(tempDir.path, 'move_db_fail.db'));
      final repo = GameRepository(db);

      final srcDir = Directory(p.join(tempDir.path, 'src_dbfail', 'NovelA'));
      await srcDir.create(recursive: true);
      final exe = File(p.join(srcDir.path, 'NovelA.exe'))
        ..writeAsStringSync('bin');
      final game = Game(name: 'NovelA', directory: srcDir.path, exePath: exe.path);
      await repo.insertGame(game);

      // 提前关库模拟数据库写入失败
      await db.close();

      final dstParent = Directory(p.join(tempDir.path, 'dst_dbfail'))..createSync();
      final res = await GameMoveService.moveGame(
        game: game,
        targetParentDir: dstParent.path,
        repo: repo,
      );
      expect(res.ok, isFalse);
      expect(game.directory, srcDir.path);
      expect(game.exePath, exe.path);
      expect(Directory(p.join(dstParent.path, 'NovelA')).existsSync(), isFalse);
      expect(exe.existsSync(), isTrue);
    });

    test('安全清理严格保留仍在使用的封面、背景、游玩截图与角色头像，仅删除孤立文件与缓存', () async {
      final db = await openAppDb(p.join(tempDir.path, 'storage_clean.db'));
      addTearDown(db.close);
      final repo = GameRepository(db);

      final dataRoot = tempDir.path;
      for (final sub in const ['covers', 'play_path', 'characters', 'cache']) {
        await Directory(p.join(dataRoot, sub)).create(recursive: true);
      }

      final usedCover = File(p.join(dataRoot, 'covers', 'used.jpg'))
        ..writeAsStringSync('cover');
      final unusedCover = File(p.join(dataRoot, 'covers', 'orphan.jpg'))
        ..writeAsStringSync('orphan');
      final usedShot = File(p.join(dataRoot, 'play_path', 'shot.png'))
        ..writeAsStringSync('shot');
      final unusedShot = File(p.join(dataRoot, 'play_path', 'orphan.png'))
        ..writeAsStringSync('orphan');
      final usedChar = File(p.join(dataRoot, 'characters', 'heroine.png'))
        ..writeAsStringSync('char');
      final unusedChar = File(p.join(dataRoot, 'characters', 'orphan_char.png'))
        ..writeAsStringSync('orphan');
      final cacheFile = File(p.join(dataRoot, 'cache', 'mc_123.json'))
        ..writeAsStringSync('{}');

      final g = Game(
        name: 'KeepImages',
        coverPath: usedCover.path,
      );
      await repo.insertGame(g);
      await repo.addPlayPathNode(gameId: g.id!, imagePath: usedShot.path, note: 'hi');
      await repo.upsertFavoriteCharacter(FavoriteCharacter(
        charUid: 'vndb:c1',
        name: 'Heroine',
        imagePath: usedChar.path,
      ));

      final breakdown = await StorageManagerService.analyze(
        repo: repo,
        dataRoot: dataRoot,
      );
      expect(breakdown.coversBytes, greaterThan(0));
      expect(breakdown.cacheBytes, greaterThan(0));

      final cleaned = await StorageManagerService.cleanSafe(
        repo: repo,
        dataRoot: dataRoot,
      );
      expect(cleaned.deletedCacheFiles, 1);
      expect(cleaned.deletedUnusedMediaFiles, 3);
      expect(cleaned.preservedReferencedFiles, 3);

      expect(usedCover.existsSync(), isTrue);
      expect(usedShot.existsSync(), isTrue);
      expect(usedChar.existsSync(), isTrue);
      expect(unusedCover.existsSync(), isFalse);
      expect(unusedShot.existsSync(), isFalse);
      expect(unusedChar.existsSync(), isFalse);
      expect(cacheFile.existsSync(), isFalse);
    });
  });

  group('KG-17 封存校验与恢复、隔离解压入库预览、Zip Slip 与资源耗尽防护', () {
    test('归档校验失败时保留原目录；成功后独立确认清理并可完整恢复至可启动状态', () async {
      final db = await openAppDb(p.join(tempDir.path, 'archive.db'));
      addTearDown(db.close);
      final repo = GameRepository(db);
      final settings = SettingsStore(db);

      final gameDir = Directory(p.join(tempDir.path, 'games', 'FinishedVN'));
      await gameDir.create(recursive: true);
      final exe = File(p.join(gameDir.path, 'FinishedVN.exe'))
        ..writeAsStringSync('exe-bin');
      File(p.join(gameDir.path, 'script.bin')).writeAsStringSync('story');
      final externalSaveDir = p.join(tempDir.path, 'external_saves');

      final game = Game(
        name: 'FinishedVN',
        directory: gameDir.path,
        exePath: exe.path,
        savePath: externalSaveDir,
      );
      await repo.insertGame(game);

      final archiveRoot = p.join(tempDir.path, 'archives');

      // 1. 模拟完整性校验失败 -> 必须保留原目录完整且不落盘最终包
      final insideFail = await ArchiveExtractService.archiveGame(
        game: game,
        archiveTargetDir: p.join(gameDir.path, 'nested_archive'),
        settings: settings,
      );
      expect(insideFail.ok, isFalse);
      expect(insideFail.message, contains('原游戏目录内部'));

      final failed = await ArchiveExtractService.archiveGame(
        game: game,
        archiveTargetDir: archiveRoot,
        settings: settings,
        verifyOverride: (_, __) async => false,
      );
      expect(failed.ok, isFalse);
      expect(exe.existsSync(), isTrue);
      expect(await ArchiveExtractService.loadArchiveInfo(settings, game.id!),
          isNull);

      // 2. 正常封存校验通过 -> 原目录默认仍保留
      final ok = await ArchiveExtractService.archiveGame(
        game: game,
        archiveTargetDir: archiveRoot,
        settings: settings,
      );
      expect(ok.ok, isTrue);
      expect(ok.verifiedFiles, 2);
      expect(File(ok.archivePath).existsSync(), isTrue);
      expect(gameDir.existsSync(), isTrue);

      // 3. 单独确认删除原目录；作品卡片与外部存档路径完好
      final removed = await ArchiveExtractService.removeArchivedOriginalDir(
        settings: settings,
        gameId: game.id!,
      );
      expect(removed, isTrue);
      expect(gameDir.existsSync(), isFalse);
      final card = await repo.getGame(game.id!);
      expect(card!.savePath, externalSaveDir);

      // 4. 一键恢复到可启动状态
      final restoredDir = p.join(tempDir.path, 'restored', 'FinishedVN');
      final restored = await ArchiveExtractService.restoreArchivedGame(
        game: card,
        settings: settings,
        repo: repo,
        targetDir: restoredDir,
      );
      expect(restored.ok, isTrue);
      final updated = await repo.getGame(game.id!);
      expect(File(updated!.exePath).existsSync(), isTrue);
      expect(await ArchiveExtractService.loadArchiveInfo(settings, game.id!),
          isNull);
    });

    test('拦截 Zip Slip 恶意路径穿越与文件数/体积资源耗尽，合法压缩包输出入库预览', () async {
      // 1. 构造含 ../outside.txt 路径穿越的恶意 zip
      final evilZip = p.join(tempDir.path, 'evil.zip');
      final evilArchive = Archive()
        ..addFile(ArchiveFile('../outside.txt', 4, 'hack'.codeUnits));
      File(evilZip).writeAsBytesSync(ZipEncoder().encode(evilArchive));

      final evilDest = p.join(tempDir.path, 'extract_evil', 'sandbox');
      final evilPreview = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: evilZip,
        destDir: evilDest,
      );
      expect(evilPreview.ok, isFalse);
      expect(evilPreview.message, contains('Zip Slip'));
      expect(File(p.join(tempDir.path, 'extract_evil', 'outside.txt')).existsSync(),
          isFalse);

      // 2. 构造超过安全上限的压缩包 -> 拦截资源耗尽
      final bigZip = p.join(tempDir.path, 'big.zip');
      final bigArchive = Archive()
        ..addFile(ArchiveFile('a.bin', 200, List<int>.filled(200, 1)))
        ..addFile(ArchiveFile('b.bin', 200, List<int>.filled(200, 2)));
      File(bigZip).writeAsBytesSync(ZipEncoder().encode(bigArchive));

      final limitPreview = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: bigZip,
        destDir: p.join(tempDir.path, 'extract_limit'),
        limits: const ArchiveSecurityLimits(
          maxFiles: 10,
          maxUncompressedBytes: 300,
        ),
      );
      expect(limitPreview.ok, isFalse);
      expect(limitPreview.message, contains('上限'));

      // 3. 合法游戏压缩包 -> 隔离解压并产出候选 exe 预览
      final goodZip = p.join(tempDir.path, 'SakuraStory.zip');
      final goodArchive = Archive()
        ..addFile(ArchiveFile('SakuraStory/SakuraStory.exe', 10, List<int>.filled(10, 5)))
        ..addFile(ArchiveFile('SakuraStory/uninstall.exe', 10, List<int>.filled(10, 5)))
        ..addFile(ArchiveFile('SakuraStory/readme.txt', 5, 'hello'.codeUnits));
      File(goodZip).writeAsBytesSync(ZipEncoder().encode(goodArchive));

      final goodPreview = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: goodZip,
        destDir: p.join(tempDir.path, 'extract_good'),
      );
      expect(goodPreview.ok, isTrue);
      expect(goodPreview.extractedFiles, 3);
      expect(goodPreview.candidateExes, hasLength(1));
      expect(goodPreview.candidateExes.first, endsWith('SakuraStory.exe'));
    });

    test('KG-17 有界内存流式封存/解压：大成员走 STORE、校验损坏包、拦截 Zip Bomb/符号链接/磁盘不足/取消且仅清本次暂存',
        () async {
      final db = await openAppDb(p.join(tempDir.path, 'archive_stream.db'));
      addTearDown(db.close);
      final repo = GameRepository(db);
      final settings = SettingsStore(db);

      // 1. 超过 maxDeflateInMemoryBytes 的大成员封存自动走 STORE 流式直通并完成流式 CRC32 校验与恢复
      final gameDir = Directory(p.join(tempDir.path, 'stream_game'))..createSync();
      final bigData = List<int>.generate(200 * 1024, (i) => (i * 31) & 0xff);
      File(p.join(gameDir.path, 'big.pak')).writeAsBytesSync(bigData);
      final exe = File(p.join(gameDir.path, 'StreamVN.exe'))
        ..writeAsStringSync('exe-header');
      final game = Game(name: 'StreamVN', directory: gameDir.path, exePath: exe.path);
      await repo.insertGame(game);

      const streamLimits = ArchiveSecurityLimits(
        maxFiles: 100,
        maxUncompressedBytes: 5 * 1024 * 1024,
        maxSingleFileBytes: 2 * 1024 * 1024,
        maxDeflateInMemoryBytes: 64 * 1024, // 强制 200KB 文件走 STORE 流式路径
      );
      final archRoot = p.join(tempDir.path, 'stream_archives');
      final archRes = await ArchiveExtractService.archiveGame(
        game: game,
        archiveTargetDir: archRoot,
        settings: settings,
        limits: streamLimits,
      );
      expect(archRes.ok, isTrue);
      expect(
        await ArchiveExtractService.verifyZipIntegrityStreaming(
          archRes.archivePath,
          limits: streamLimits,
        ),
        isTrue,
      );

      // 2. 损坏归档（篡改归档中成员载荷字节）：流式校验与解压均必须识别 CRC32 错误并清理暂存
      final corruptZip = p.join(tempDir.path, 'corrupt.zip');
      final corruptBytes = File(archRes.archivePath).readAsBytesSync();
      // 翻转载荷区间字节破坏 CRC32
      corruptBytes[100] ^= 0xff;
      File(corruptZip).writeAsBytesSync(corruptBytes);
      expect(
        await ArchiveExtractService.verifyZipIntegrityStreaming(
          corruptZip,
          limits: streamLimits,
        ),
        isFalse,
      );
      final corruptDestParent = Directory(p.join(tempDir.path, 'corrupt_out'))
        ..createSync();
      final unrelatedFile = File(p.join(corruptDestParent.path, 'keep_me.txt'))
        ..writeAsStringSync('untouched');
      final corruptRes = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: corruptZip,
        destDir: p.join(corruptDestParent.path, 'target'),
        limits: streamLimits,
      );
      expect(corruptRes.ok, isFalse);
      // 仅清理本次暂存，绝不残留 .staging_ 目录且保护外部已有文件与原压缩包
      expect(unrelatedFile.existsSync(), isTrue);
      expect(File(corruptZip).existsSync(), isTrue);
      expect(
        corruptDestParent
            .listSync()
            .where((e) => p.basename(e.path).contains('.staging_')),
        isEmpty,
      );

      // 3. 单文件超限与磁盘空间不足拦截
      final singleLimitRes = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: archRes.archivePath,
        destDir: p.join(tempDir.path, 'single_limit_out'),
        limits: const ArchiveSecurityLimits(
          maxFiles: 100,
          maxUncompressedBytes: 5 * 1024 * 1024,
          maxSingleFileBytes: 100 * 1024, // 200KB > 100KB
        ),
      );
      expect(singleLimitRes.ok, isFalse);
      expect(singleLimitRes.message, contains('安全上限'));

      final noSpaceRes = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: archRes.archivePath,
        destDir: p.join(tempDir.path, 'no_space_out'),
        limits: streamLimits,
        freeSpaceBytesFn: (_) => 1024, // 模拟磁盘剩余 1KB
      );
      expect(noSpaceRes.ok, isFalse);
      expect(noSpaceRes.message, contains('空间不足'));

      // 3b. 伪造小 header 的 Zip Bomb（header 声明 10 字节但实际 DEFLATE 膨胀 200KB）：
      // 验证 Pass 2 在流式解压过程中按实际字节实时熔断并清理暂存
      final bombRaw = List<int>.filled(200 * 1024, 0);
      final bombArchive = Archive()..addFile(ArchiveFile('bomb.bin', bombRaw.length, bombRaw));
      final bombBytes = Uint8List.fromList(ZipEncoder().encode(bombArchive));
      // 修改 Local File Header (offset 22) 与 Central Directory Header (PK\x01\x02 + 24) 的 uncompressedSize 为 10
      final bd = ByteData.sublistView(bombBytes);
      bd.setUint32(22, 10, Endian.little);
      for (var i = 0; i < bombBytes.length - 28; i++) {
        if (bombBytes[i] == 0x50 &&
            bombBytes[i + 1] == 0x4b &&
            bombBytes[i + 2] == 0x01 &&
            bombBytes[i + 3] == 0x02) {
          bd.setUint32(i + 24, 10, Endian.little);
        }
      }
      final bombZip = p.join(tempDir.path, 'spoofed_bomb.zip');
      File(bombZip).writeAsBytesSync(bombBytes);
      final bombDestParent = Directory(p.join(tempDir.path, 'bomb_out'))..createSync();
      final bombRes = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: bombZip,
        destDir: p.join(bombDestParent.path, 'target'),
        limits: const ArchiveSecurityLimits(
          maxFiles: 100,
          maxUncompressedBytes: 50 * 1024,
          maxSingleFileBytes: 50 * 1024,
        ),
      );
      expect(bombRes.ok, isFalse);
      expect(bombRes.message, contains('安全上限'));
      expect(Directory(p.join(bombDestParent.path, 'target')).existsSync(), isFalse);
      expect(
        bombDestParent
            .listSync()
            .where((e) => p.basename(e.path).contains('.staging_')),
        isEmpty,
      );

      // 4. 取消令牌：立即中止、保留原压缩包、无暂存残留
      final cancel = ArchiveCancelToken()..cancel();
      final cancelRes = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: archRes.archivePath,
        destDir: p.join(tempDir.path, 'cancel_out'),
        limits: streamLimits,
        cancelToken: cancel,
      );
      expect(cancelRes.ok, isFalse);
      expect(cancelRes.cancelled, isTrue);
      expect(Directory(p.join(tempDir.path, 'cancel_out')).existsSync(), isFalse);
      expect(File(archRes.archivePath).existsSync(), isTrue);

      // 5. 符号链接条目拦截 + 目标目录非空拒覆盖 + 非 zip 格式限制提示
      final symlinkZip = p.join(tempDir.path, 'symlink.zip');
      final symEntry = ArchiveFile.string('link.txt', '../outside.txt')
        ..mode = 0xa1ff;
      final symArchive = Archive()..addFile(symEntry);
      File(symlinkZip).writeAsBytesSync(ZipEncoder().encode(symArchive));
      final symRes = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: symlinkZip,
        destDir: p.join(tempDir.path, 'sym_out'),
      );
      expect(symRes.ok, isFalse);
      expect(symRes.message, contains('符号链接'));

      final nonEmptyDest = Directory(p.join(tempDir.path, 'non_empty_dest'))
        ..createSync();
      final existingUserFile = File(p.join(nonEmptyDest.path, 'user.txt'))
        ..writeAsStringSync('keep');
      final nonEmptyRes = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: archRes.archivePath,
        destDir: nonEmptyDest.path,
        limits: streamLimits,
      );
      expect(nonEmptyRes.ok, isFalse);
      expect(nonEmptyRes.message, contains('非空'));
      expect(existingUserFile.readAsStringSync(), 'keep');

      final fake7z = File(p.join(tempDir.path, 'sample.7z'))
        ..writeAsBytesSync([0x37, 0x7a]);
      final ext7zRes = await ArchiveExtractService.extractArchiveIsolated(
        archivePath: fake7z.path,
        destDir: p.join(tempDir.path, 'out_7z'),
      );
      expect(ext7zRes.ok, isFalse);
      expect(ext7zRes.message, contains('.7z'));
    });
  });

  group('KG-18 受控游戏窗口辅助与前台限定手柄映射', () {
    test('窗口移动、缩放、居中、置顶与透明度仅作用于选定游戏 HWND，不触碰其他窗口', () {
      final backend = _FakeWindowBackend();
      final assist = WindowAssistService(backend: backend);

      expect(assist.resizeWindow(1001, 1280, 720), isTrue);
      expect(assist.centerWindow(1001), isTrue);
      expect(assist.setTopmost(1001, true), isTrue);
      expect(assist.setOpacity(1001, 80), isTrue);

      final r1 = backend.rects[1001]!;
      expect(r1.width, 1280);
      expect(r1.height, 720);
      expect(r1.left, (1920 - 1280) ~/ 2);
      expect(r1.top, (1080 - 720) ~/ 2);
      expect(backend.topmost[1001], isTrue);
      expect(backend.opacity[1001], 80);

      // 另一无关窗口 2002 全程未被触碰
      expect(backend.touchedHwnds.every((h) => h == 1001), isTrue);
      expect(backend.topmost.containsKey(2002), isFalse);

      expect(assist.restoreDefaults(1001), isTrue);
      expect(backend.topmost[1001], isFalse);
      expect(backend.opacity[1001], 100);
    });

    test('手柄映射未启用时零组件加载；启用后仅前台生效，失焦即停止并释放按住按键', () {
      var factoryCalls = 0;
      final fakeInput = _FakeGamepadInput();
      final fakeKb = _RecordingKeyboard();
      var currentFgPid = 5000;

      final coord = GamepadAdaptationCoordinator(
        inputFactory: () {
          factoryCalls++;
          return fakeInput;
        },
        keyboard: fakeKb,
        foregroundPidProvider: () => currentFgPid,
      );

      // 1. 默认关闭时不初始化任何输入组件
      coord.attach(
        targetPids: {5000},
        profile: const GamepadMappingProfile(enabled: false),
      );
      expect(coord.isActive, isFalse);
      expect(factoryCalls, 0);
      expect(coord.inputInitialized, isFalse);

      // 2. 启用后在目标游戏前台映射 A -> Enter (0x0D)
      coord.attach(
        targetPids: {5000},
        profile: const GamepadMappingProfile(enabled: true),
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(coord.disableImmediately);
      expect(factoryCalls, 1);

      fakeInput.mask = GamepadButtonMask.a;
      coord.pollOnce();
      expect(fakeKb.events, ['down:13']);
      expect(coord.heldVirtualKeys, {13});

      // 3. 切到其他应用 (PID 9999) -> 立即停止映射并释放所有按住的键
      currentFgPid = 9999;
      fakeInput.mask = GamepadButtonMask.a | GamepadButtonMask.b;
      coord.pollOnce();
      expect(coord.isSuspendedByFocusLoss, isTrue);
      expect(coord.heldVirtualKeys, isEmpty);
      expect(fakeKb.events, ['down:13', 'up:13']);

      // 失焦期间继续按手柄键不产生任何键盘输出
      coord.pollOnce();
      expect(fakeKb.events, ['down:13', 'up:13']);

      // 4. 切回游戏前台恢复，随后一键快速停用立即释放
      currentFgPid = 5000;
      fakeInput.mask = GamepadButtonMask.x;
      coord.pollOnce();
      expect(fakeKb.events.last, 'down:17');

      coord.disableImmediately();
      expect(coord.isActive, isFalse);
      expect(coord.heldVirtualKeys, isEmpty);
      expect(fakeKb.events.last, 'up:17');
    });

    test('启动器退出后通过 targetPidsProvider 动态接管延迟出现的游戏子进程并在失焦释放', () {
      final fakeInput = _FakeGamepadInput();
      final fakeKb = _RecordingKeyboard();
      var currentFgPid = 7002;
      var trackedPids = <int>{}; // 模拟刚启动时进程表尚未捕获子进程

      final coord = GamepadAdaptationCoordinator(
        inputFactory: () => fakeInput,
        keyboard: fakeKb,
        foregroundPidProvider: () => currentFgPid,
      );

      coord.attach(
        targetPids: const {},
        targetPidsProvider: () => trackedPids,
        profile: const GamepadMappingProfile(enabled: true),
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(coord.disableImmediately);
      expect(coord.isActive, isTrue);

      // 初始未捕获子进程：不发送按键
      fakeInput.mask = GamepadButtonMask.a;
      coord.pollOnce();
      expect(fakeKb.events, isEmpty);

      // 子进程 7002 出现且位于前台：立刻开始映射
      trackedPids = {7002};
      coord.pollOnce();
      expect(fakeKb.events, ['down:13']);

      // 失焦切到其他程序：立即释放按键
      currentFgPid = 8888;
      coord.pollOnce();
      expect(fakeKb.events, ['down:13', 'up:13']);
    });
  });
}
