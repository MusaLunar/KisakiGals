import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:kisakigals/core/media_paths.dart';
import 'package:kisakigals/data/db.dart';
import 'package:kisakigals/data/game_repository.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/services/s3_sync_client.dart';
import 'package:kisakigals/services/webdav_client.dart';
import 'package:kisakigals/services/webdav_sync.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:test/test.dart';

void main() {
  sqfliteFfiInit();
  setUpAll(() {
    final dll = File('build/windows/x64/runner/Release/sqlite3.dll');
    if (Platform.isWindows && dll.existsSync()) {
      open.overrideFor(
          OperatingSystem.windows, () => DynamicLibrary.open(dll.path));
    }
  });

  group('KG-12 同步冲突复核、脱敏历史、流量估算与 S3 兼容后端', () {
    late Directory temp;
    late GameRepository repoA, repoB;
    late String homeA, homeB;
    late HttpServer s3Server;
    late Map<String, Uint8List> objects;
    late List<String> seenAuthHeaders;

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('kg12_');
      homeA = (Directory(p.join(temp.path, 'a'))..createSync()).path;
      homeB = (Directory(p.join(temp.path, 'b'))..createSync()).path;
      MediaPaths.install(homeA);
      repoA = GameRepository(await openAppDb(p.join(homeA, 'a.db')));
      repoB = GameRepository(await openAppDb(p.join(homeB, 'b.db')));
      objects = {};
      seenAuthHeaders = [];

      // 模拟隔离的本机 S3 兼容对象存储（验证 AWS4-HMAC-SHA256 签名与 If-None-Match 独占锁）
      s3Server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      s3Server.listen((req) async {
        final out = req.response;
        final auth = req.headers.value('authorization') ?? '';
        seenAuthHeaders.add(auth);
        final key = req.uri.path;
        final bytes = await req.fold<BytesBuilder>(
            BytesBuilder(), (acc, chunk) => acc..add(chunk));
        if (!auth.startsWith('AWS4-HMAC-SHA256 Credential=AKIA_TEST/')) {
          out.statusCode = 403;
          await out.close();
          return;
        }
        switch (req.method) {
          case 'PUT':
            if (req.headers.value('if-none-match') == '*' &&
                objects.containsKey(key)) {
              out.statusCode = 412;
            } else {
              objects[key] = bytes.takeBytes();
              out.statusCode = 200;
            }
          case 'GET':
            if (objects.containsKey(key)) {
              out.statusCode = 200;
              out.add(objects[key]!);
            } else {
              out.statusCode = 404;
            }
          case 'DELETE':
            objects.remove(key);
            out.statusCode = 204;
          default:
            out.statusCode = 405;
        }
        await out.close();
      });
    });

    tearDown(() async {
      await s3Server.close(force: true);
      await repoA.db.close();
      await repoB.db.close();
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('S3 兼容后端支持 SigV4、端到端加密、并发锁，历史不含任何凭据', () async {
      final cfg = DavConfig(
        'http://127.0.0.1:${s3Server.port}',
        'AKIA_TEST',
        'SUPER_SECRET_S3_KEY',
        phrase: 'e2e_secret_phrase',
        auto: false,
        extras: const {'cover'},
        backend: 's3',
        bucket: 'gal-sync-bucket',
        region: 'auto',
        prefix: 'KisakiGals/',
        pathStyle: true,
      );

      final client = createSyncRemoteClient(cfg);
      expect(client, isA<S3SyncClient>());
      await client.test();
      expect(seenAuthHeaders.any((h) => h.contains('AWS4-HMAC-SHA256')), isTrue);
      client.close();

      // 并发提交验证：已有新清单时拒绝旧版本覆写
      final c2 = S3SyncClient(cfg);
      final firstPayload = Uint8List.fromList([9, 8, 7]);
      await c2.commit(null, firstPayload);
      await expectLater(c2.commit(null, Uint8List(0)), throwsStateError);
      // 清除模拟清单以进行完整双向同步测试
      objects.clear();
      c2.close();

      final coverFile = File(p.join(homeA, 'covers', 'c1.png'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(2048, 42));
      final gid = await repoA.insertGame(Game(
        name: 'S3SyncWork',
        coverPath: coverFile.path,
        userRating: 9,
      ));
      await repoA.upsertSource(
          gid, SourceRecord(gameId: gid, source: 'vndb', sourceId: 'v777'));

      final syncA = DavSync(SettingsStore(repoA.db), homeA)..config = cfg;
      final syncB = DavSync(SettingsStore(repoB.db), homeB)..config = cfg;
      addTearDown(() {
        syncA.dispose();
        syncB.dispose();
      });

      final est = await syncA.estimateTransfer();
      expect(est.manifestBytes, greaterThan(0));
      expect(est.pendingFiles, 1);
      expect(est.pendingUploadBytes, 2048);

      await syncA.sync();
      expect(syncA.failed, isFalse, reason: syncA.status);
      await syncB.sync();
      expect(syncB.failed, isFalse, reason: syncB.status);
      expect((await repoB.allGames()).single.name, 'S3SyncWork');

      // 历史可查且严格脱敏：不得出现 AccessKey / SecretKey / 独立口令
      final hist = await syncA.loadHistory();
      expect(hist, isNotEmpty);
      expect(hist.first.backend, 's3');
      expect(hist.first.outcome, 'success');
      expect(hist.first.bytesUploaded, greaterThan(0));
      final rawHistory = await syncA.settings.getString('dav.history', '');
      expect(rawHistory, isNot(contains('AKIA_TEST')));
      expect(rawHistory, isNot(contains('SUPER_SECRET_S3_KEY')));
      expect(rawHistory, isNot(contains('e2e_secret_phrase')));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('复核时冲突值若已发生变化，绝不沿用旧决定', () async {
      final cfg = DavConfig(
        'http://127.0.0.1:${s3Server.port}',
        'AKIA_TEST',
        'SUPER_SECRET_S3_KEY',
        auto: false,
        backend: 's3',
        bucket: 'conflict-bucket',
      );
      final syncA = DavSync(SettingsStore(repoA.db), homeA)..config = cfg;
      final syncB = DavSync(SettingsStore(repoB.db), homeB)..config = cfg;
      addTearDown(() {
        syncA.dispose();
        syncB.dispose();
      });

      final idA = await repoA.insertGame(Game(name: 'ConflictGame', userRating: 7));
      await repoA.upsertSource(
          idA, SourceRecord(gameId: idA, source: 'vndb', sourceId: 'v888'));
      await syncA.sync();
      await syncB.sync();
      final idB = (await repoB.allGames()).single.id!;

      // 双端同时修改评分为 8 vs 9 -> 产生冲突 C1
      await repoA.updateGame((await repoA.getGame(idA))!..userRating = 8);
      await repoB.updateGame((await repoB.getGame(idB))!..userRating = 9);
      await syncA.sync();
      await syncB.sync();
      expect(syncB.conflicts, hasLength(1));
      final staleConflictId = syncB.conflicts.single.id;

      // 在 B 提交旧决定前，A 又把云端评分改成了 6（冲突内容已变化！）
      await repoA.updateGame((await repoA.getGame(idA))!..userRating = 6);
      await syncA.sync();

      // B 提交针对旧冲突(8 vs 9)的决定 -> 复核时发现云端已变为 6，拒绝沿用旧决定并重新提示新冲突
      await syncB.sync(choices: {staleConflictId: false});
      expect(syncB.conflicts, hasLength(1));
      expect(syncB.conflicts.single.id, isNot(staleConflictId));
      expect(syncB.conflicts.single.cloud, contains('6'));
    });
  });
}
