import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kisakigals/core/constants.dart';
import 'package:kisakigals/core/media_paths.dart';
import 'package:kisakigals/data/db.dart';
import 'package:kisakigals/data/game_repository.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/services/external_importer.dart';
import 'package:kisakigals/services/playtime_tracker.dart';
import 'package:kisakigals/services/process_monitor.dart';
import 'package:kisakigals/services/webdav_client.dart';
import 'package:kisakigals/services/webdav_sync.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

void main() {
  sqfliteFfiInit();
  setUpAll(() {
    final dll = File('build/windows/x64/runner/Release/sqlite3.dll');
    if (Platform.isWindows && dll.existsSync()) {
      open.overrideFor(
          OperatingSystem.windows, () => DynamicLibrary.open(dll.path));
    }
  });

  group('KG-01 会话补录、编辑、删除、跨天与崩溃恢复', () {
    late Directory temp;
    late Database db;
    late GameRepository repo;

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('kg01_');
      MediaPaths.install(temp.path);
      db = await openAppDb(p.join(temp.path, 'kg01.db'));
      repo = GameRepository(db);
    });

    tearDown(() async {
      await db.close();
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('跨天会话按重叠比例精确分配到每日统计且总和精确相等', () {
      final start = DateTime(2026, 5, 1, 23, 30, 0);
      final end = DateTime(2026, 5, 2, 1, 0, 0); // 共 90 分钟：前天 30 分，次日 60 分
      final split = GameSession.splitSecondsByDate(start, end, 3600);
      expect(split['2026-05-01'], 1200);
      expect(split['2026-05-02'], 2400);
      expect(split.values.fold<int>(0, (a, b) => a + b), 3600);
    });

    test('模拟计时定时持久化后崩溃中断，重启幂等只结算一次', () async {
      final gid = await repo.insertGame(Game(name: '崩溃测试'));
      final tracker = PlaytimeTracker()
        ..enumerateProcessesFn = (() => [const ProcInfo(1001, 0, 'game.exe')])
        ..foregroundPidFn = (() => 1001)
        ..checkpointInterval = Duration.zero
        ..onPersistCheckpoint = (cp) => repo.upsertActiveSessionCheckpoint(cp);

      tracker.startTracking(
        gameId: gid,
        exePath: r'C:\Games\game.exe',
        directory: '',
        mode: TimeTrackingMode.foreground,
      );
      tracker.tickForTest(); // +2s
      tracker.tickForTest(); // +2s -> 4s
      await tracker.flushCheckpointNow();
      // 模拟应用突然崩溃：直接丢弃计时器不调用 stopTracking(saveSession: true)
      tracker.dispose();

      // 崩溃前未闭合会话尚未计入 total_seconds 和统计
      expect((await repo.getGame(gid))!.totalSeconds, 0);
      expect((await repo.homeTotals()).all.totalSeconds, 0);

      // 重启第一次恢复：结算一次
      final firstRecover = await repo.recoverAllUnclosedSessions();
      expect(firstRecover.count, 1);
      expect(firstRecover.gameIds, [gid]);
      final afterFirst = await repo.getGame(gid);
      expect(afterFirst!.totalSeconds, 4);
      expect(afterFirst.sessionCount, 1);
      expect((await repo.homeTotals()).all.totalSeconds, 4);
      expect((await repo.stats(period: StatsPeriod.all)).totalSeconds, 4);

      // 再次重启恢复：严格幂等，不重复结算
      final secondRecover = await repo.recoverAllUnclosedSessions();
      expect(secondRecover.count, 0);
      expect((await repo.getGame(gid))!.totalSeconds, 4);
      expect((await repo.homeTotals()).all.totalSeconds, 4);
    });

    test('补录、编辑、删除与分页查询保持总时长、首末时间、首页与日统计完全一致', () async {
      final gid = await repo.insertGame(Game(name: '会话管理测试'));
      final now = DateTime.now();
      final d1 = DateTime(now.year, now.month, now.day, 10, 0);
      final d2 = DateTime(now.year, now.month, now.day, 15, 0);
      final s1 = GameSession(
        gameId: gid,
        start: d1,
        end: d1.add(const Duration(minutes: 30)),
        seconds: 1800,
        sessionUid: 'uid-1',
        note: '上午补录',
        manual: true,
      );
      final s2 = GameSession(
        gameId: gid,
        start: d2,
        end: d2.add(const Duration(minutes: 20)),
        seconds: 1200,
        sessionUid: 'uid-2',
      );
      await repo.addSession(s1);
      await repo.addSession(s2);
      // 重复写入同 session_uid 幂等
      await repo.addSession(GameSession(
        gameId: gid,
        start: d2,
        end: d2.add(const Duration(minutes: 20)),
        seconds: 1200,
        sessionUid: 'uid-2',
      ));

      expect(await repo.sessionCountOf(gid), 2);
      final page1 = await repo.listSessions(gid, limit: 1, offset: 0);
      final page2 = await repo.listSessions(gid, limit: 1, offset: 1);
      expect(page1.single.sessionUid, 'uid-2');
      expect(page2.single.sessionUid, 'uid-1');

      // 编辑 s1：从 1800s 改为 2400s
      await repo.updateSession(GameSession(
        id: s1.id,
        gameId: gid,
        start: d1,
        end: d1.add(const Duration(minutes: 40)),
        seconds: 2400,
        note: '修正为40分钟',
      ));
      expect((await repo.getGame(gid))!.totalSeconds, 3600);
      expect((await repo.homeTotals()).all.totalSeconds, 3600);
      expect((await repo.stats(period: StatsPeriod.all)).totalSeconds, 3600);

      // 删除 s2：剩余 2400s，并产生墓碑
      final deleted = await repo.deleteSession(s2.id!);
      expect(deleted, isTrue);
      final gameAfterDelete = await repo.getGame(gid);
      expect(gameAfterDelete!.totalSeconds, 2400);
      expect(gameAfterDelete.sessionCount, 1);
      expect(gameAfterDelete.lastPlayedAt, d1.add(const Duration(minutes: 40)));
      expect((await repo.homeTotals()).all.totalSeconds, 2400);
      expect((await repo.stats(period: StatsPeriod.all)).totalSeconds, 2400);
      final tombs = await db.query('game_session_tombstones',
          where: 'game_id = ?', whereArgs: [gid]);
      expect(tombs.single['session_uid'], 'uid-2');
    });

    test('v5 旧库升级至 v6 保留全部旧会话与统计', () async {
      final legacyPath = p.join(temp.path, 'legacy_v5.db');
      final legacyDb = await databaseFactoryFfi.openDatabase(
        legacyPath,
        options: OpenDatabaseOptions(
          version: 5,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE games (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL DEFAULT '',
                name_cn TEXT NOT NULL DEFAULT '',
                aliases TEXT NOT NULL DEFAULT '',
                cover_path TEXT NOT NULL DEFAULT '',
                developer TEXT NOT NULL DEFAULT '',
                release_date TEXT NOT NULL DEFAULT '',
                summary TEXT NOT NULL DEFAULT '',
                nsfw INTEGER NOT NULL DEFAULT 0,
                play_status INTEGER NOT NULL DEFAULT 1,
                user_rating REAL NOT NULL DEFAULT 0,
                user_review TEXT NOT NULL DEFAULT '',
                exe_path TEXT NOT NULL DEFAULT '',
                directory TEXT NOT NULL DEFAULT '',
                launch_type TEXT NOT NULL DEFAULT 'local',
                is_favorite INTEGER NOT NULL DEFAULT 0,
                total_seconds INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                first_played_at TEXT NOT NULL DEFAULT '',
                last_played_at TEXT NOT NULL DEFAULT '',
                screenshots TEXT NOT NULL DEFAULT '[]',
                background_url TEXT NOT NULL DEFAULT '',
                locale_mode TEXT NOT NULL DEFAULT 'none',
                save_path TEXT NOT NULL DEFAULT '',
                device_id TEXT NOT NULL DEFAULT '',
                rel_path TEXT NOT NULL DEFAULT '',
                dir_name TEXT NOT NULL DEFAULT ''
              )''');
            await db.execute('''
              CREATE TABLE game_sources (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                game_id INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                source TEXT NOT NULL,
                source_id TEXT NOT NULL DEFAULT '',
                rating REAL NOT NULL DEFAULT 0,
                vote_count INTEGER NOT NULL DEFAULT 0,
                raw TEXT NOT NULL DEFAULT '',
                UNIQUE(game_id, source)
              )''');
            await db.execute('''
              CREATE TABLE game_tags (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                game_id INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                tag TEXT NOT NULL,
                weight REAL NOT NULL DEFAULT 1.0,
                source TEXT NOT NULL DEFAULT ''
              )''');
            await db.execute('''
              CREATE TABLE game_sessions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                game_id INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                start_ts TEXT NOT NULL,
                end_ts TEXT NOT NULL,
                seconds INTEGER NOT NULL,
                date TEXT NOT NULL,
                hour INTEGER NOT NULL,
                closed INTEGER NOT NULL DEFAULT 1
              )''');
            await db.execute('''
              CREATE TABLE daily_stats (
                game_id INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                date TEXT NOT NULL,
                seconds INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(game_id, date)
              )''');
            await db.execute(
                "CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL DEFAULT '')");
            await db.execute(
                "CREATE TABLE accounts (platform TEXT PRIMARY KEY, token TEXT NOT NULL DEFAULT '', extra TEXT NOT NULL DEFAULT '', verified_at TEXT NOT NULL DEFAULT '')");
            await db.execute('''
              CREATE TABLE play_path_nodes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                game_id INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                image_path TEXT NOT NULL DEFAULT '',
                note TEXT NOT NULL DEFAULT '',
                created_at TEXT NOT NULL DEFAULT '',
                updated_at TEXT NOT NULL DEFAULT ''
              )''');
            await db.insert('games', {
              'name': 'OldGame',
              'total_seconds': 600,
              'created_at': '2026-01-01T00:00:00',
              'updated_at': '2026-01-01T00:00:00',
            });
            await db.insert('game_sessions', {
              'game_id': 1,
              'start_ts': '2026-01-02T10:00:00',
              'end_ts': '2026-01-02T10:10:00',
              'seconds': 600,
              'date': '2026-01-02',
              'hour': 10,
              'closed': 1,
            });
            await db.insert('daily_stats', {
              'game_id': 1,
              'date': '2026-01-02',
              'seconds': 600,
            });
          },
        ),
      );
      await legacyDb.close();

      final upgraded = await openAppDb(legacyPath);
      addTearDown(upgraded.close);
      expect(await upgraded.getVersion(), kSchemaVersion);
      final upRepo = GameRepository(upgraded);
      final sessions = await upRepo.listSessions(1);
      expect(sessions, hasLength(1));
      expect(sessions.single.seconds, 600);
      expect(sessions.single.effectiveUid, isNotEmpty);
    });
  });

  group('KG-01 WebDAV 跨设备编辑与删除会话一致性', () {
    late Directory dir;
    late GameRepository a, b;
    late DavSync x, y;
    late HttpServer server;
    late Map<String, Uint8List> files;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('kg01_dav_');
      final homeA = (Directory(p.join(dir.path, 'a'))..createSync()).path;
      final homeB = (Directory(p.join(dir.path, 'b'))..createSync()).path;
      MediaPaths.install(homeA);
      a = GameRepository(await openAppDb(p.join(homeA, 'a.db')));
      b = GameRepository(await openAppDb(p.join(homeB, 'b.db')));
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      files = {};
      server.listen((req) async {
        final key = req.uri.path;
        final out = req.response;
        final bytes = await req.fold<BytesBuilder>(
            BytesBuilder(), (acc, chunk) => acc..add(chunk));
        switch (req.method) {
          case 'MKCOL':
            if (files.containsKey(key)) {
              out.statusCode = 405;
            } else {
              files[key] = Uint8List(0);
              out.statusCode = 201;
            }
          case 'PUT':
            files[key] = bytes.takeBytes();
            out.statusCode = 201;
          case 'GET':
            if (files.containsKey(key)) {
              out.add(files[key]!);
            } else {
              out.statusCode = 404;
            }
          case 'MOVE':
            files[Uri.parse(req.headers.value('destination')!).path] =
                files.remove(key)!;
            out.statusCode = 201;
          case 'DELETE':
            files.remove(key);
            out.statusCode = 204;
          default:
            out.statusCode = 405;
        }
        await out.close();
      });
      final cfg = DavConfig(
        'http://127.0.0.1:${server.port}/dav',
        'tester',
        'secret',
        auto: false,
      );
      x = DavSync(SettingsStore(a.db), homeA)..config = cfg;
      y = DavSync(SettingsStore(b.db), homeB)..config = cfg;
    });

    tearDown(() async {
      x.dispose();
      y.dispose();
      await server.close(force: true);
      await a.db.close();
      await b.db.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    Future<void> syncOk(DavSync s) async {
      await s.sync();
      expect(s.failed, isFalse, reason: s.status);
      expect(s.conflicts, isEmpty, reason: s.status);
    }

    test('编辑与删除会话在双机同步后保持一致且旧记录绝不复活', () async {
      final idA = await a.insertGame(Game(name: 'SyncStory'));
      await a.upsertSource(
          idA, SourceRecord(gameId: idA, source: 'vndb', sourceId: 'v99'));
      final t1 = DateTime(2026, 3, 10, 20, 0);
      final t2 = DateTime(2026, 3, 11, 21, 0);
      final s1 = GameSession(
        gameId: idA,
        start: t1,
        end: t1.add(const Duration(minutes: 30)),
        seconds: 1800,
        sessionUid: 'sess-alpha',
      );
      final s2 = GameSession(
        gameId: idA,
        start: t2,
        end: t2.add(const Duration(minutes: 20)),
        seconds: 1200,
        sessionUid: 'sess-beta',
      );
      await a.addSession(s1);
      await a.addSession(s2);

      // 初次双机同步
      await syncOk(x);
      await syncOk(y);
      final idB = (await b.allGames()).single.id!;
      expect((await b.getGame(idB))!.totalSeconds, 3000);
      expect(await b.sessionCountOf(idB), 2);

      // 设备 A 编辑 s1（1800 -> 2700）并删除 s2
      await a.updateSession(GameSession(
        id: s1.id,
        gameId: idA,
        start: t1,
        end: t1.add(const Duration(minutes: 45)),
        seconds: 2700,
        note: '修改后',
      ));
      await a.deleteSession(s2.id!);

      // A -> 云端 -> B -> 再回传 A 验证绝不复活
      await syncOk(x);
      await syncOk(y);
      await syncOk(x);
      await syncOk(y);

      final gameA = await a.getGame(idA);
      final gameB = await b.getGame(idB);
      expect(gameA!.totalSeconds, 2700);
      expect(gameB!.totalSeconds, 2700);
      expect(await a.sessionCountOf(idA), 1);
      expect(await b.sessionCountOf(idB), 1);
      expect((await b.listSessions(idB)).single.note, '修改后');
      expect((await b.stats(period: StatsPeriod.all)).totalSeconds, 2700);
      expect((await b.homeTotals()).all.totalSeconds, 2700);
    });

    test('跨设备对同一会话一删一改时触发冲突，绝不静默覆盖或复活', () async {
      final idA = await a.insertGame(Game(name: 'ConflictSessionWork'));
      await a.upsertSource(
          idA, SourceRecord(gameId: idA, source: 'vndb', sourceId: 'v101'));
      final t1 = DateTime(2026, 4, 1, 19, 0);
      final s1 = GameSession(
        gameId: idA,
        start: t1,
        end: t1.add(const Duration(minutes: 30)),
        seconds: 1800,
        sessionUid: 'sess-conflict-1',
      );
      await a.addSession(s1);
      await syncOk(x);
      await syncOk(y);

      final idB = (await b.allGames()).single.id!;
      final bSess = (await b.listSessions(idB)).single;

      // 设备 A 删除该会话，同时设备 B 修改该会话时长
      await a.deleteSession(s1.id!);
      await b.updateSession(GameSession(
        id: bSess.id,
        gameId: idB,
        start: t1,
        end: t1.add(const Duration(minutes: 50)),
        seconds: 3000,
        note: 'B端修正',
      ));

      await syncOk(x);
      await y.sync();
      expect(y.failed, isFalse);
      expect(y.conflicts, hasLength(1));
      expect(y.conflicts.single.field, '游玩记录');

      // 用户选择保留本机修改（true）后完成同步，两端一致
      await y.sync(choices: {y.conflicts.single.id: true});
      expect(y.conflicts, isEmpty);
      await syncOk(x);
      expect((await a.getGame(idA))!.totalSeconds, 3000);
      expect((await b.getGame(idB))!.totalSeconds, 3000);
    });

    test('KG-03 跨设备同步外部累计总时长不重复、增长只补差值且双端并发导入不二次相加', () async {
      // 设备 A 首次导入 50h 累计总时长
      final sample50 = jsonEncode([
        {'id': 'pv-sync-1', 'Name': 'SyncTotalVN', 'TotalPlayTime': 50 * 60, 'vndbId': 'v909'}
      ]);
      final pA = ExternalImporter.previewFromText(
        ExternalImportSource.potatovn,
        sample50,
        await a.allGames(),
        existingBySource: await a.sourceIndex(),
      );
      await ExternalImporter.commit(a, pA.candidates);
      final idA = (await a.allGames()).single.id!;
      expect((await a.getGame(idA))!.totalSeconds, 50 * 3600);
      expect(await a.sessionCountOf(idA), 0);

      // 同步至设备 B
      await syncOk(x);
      await syncOk(y);
      final idB = (await b.allGames()).single.id!;
      expect((await b.getGame(idB))!.totalSeconds, 50 * 3600);
      expect(await b.sessionCountOf(idB), 0);
      expect((await b.importedPlaytimeOf(idB))['potatovn:pv-sync-1'], 50 * 3600);

      // 设备 B 重复导入同一份 50h：严格不变
      final pB50 = ExternalImporter.previewFromText(
        ExternalImportSource.potatovn,
        sample50,
        await b.allGames(),
        existingBySource: await b.sourceIndex(),
      );
      await ExternalImporter.commit(b, pB50.candidates);
      expect((await b.getGame(idB))!.totalSeconds, 50 * 3600);

      // 双端离线并发导入同源增长值：A 导入 51h，B 导入 52h -> 合并收敛为 52h，绝不叠加成 103h
      final sample51 = jsonEncode([
        {'id': 'pv-sync-1', 'Name': 'SyncTotalVN', 'TotalPlayTime': 51 * 60, 'vndbId': 'v909'}
      ]);
      final sample52 = jsonEncode([
        {'id': 'pv-sync-1', 'Name': 'SyncTotalVN', 'TotalPlayTime': 52 * 60, 'vndbId': 'v909'}
      ]);
      await ExternalImporter.commit(
        a,
        ExternalImporter.previewFromText(
          ExternalImportSource.potatovn,
          sample51,
          await a.allGames(),
          existingBySource: await a.sourceIndex(),
        ).candidates,
      );
      await ExternalImporter.commit(
        b,
        ExternalImporter.previewFromText(
          ExternalImportSource.potatovn,
          sample52,
          await b.allGames(),
          existingBySource: await b.sourceIndex(),
        ).candidates,
      );
      expect((await a.getGame(idA))!.totalSeconds, 51 * 3600);
      expect((await b.getGame(idB))!.totalSeconds, 52 * 3600);

      await syncOk(x);
      await syncOk(y);
      await syncOk(x);

      expect((await a.getGame(idA))!.totalSeconds, 52 * 3600);
      expect((await b.getGame(idB))!.totalSeconds, 52 * 3600);
      expect(await a.allActivePlayDates(), isEmpty);
      expect(await b.allActivePlayDates(), isEmpty);
    });
  });
}
