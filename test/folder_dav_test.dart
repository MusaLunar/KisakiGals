import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:kisakigals/core/media_paths.dart';
import 'package:kisakigals/data/db.dart';
import 'package:kisakigals/data/game_repository.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/metadata_cache.dart';
import 'package:kisakigals/scraping/metadata_fetcher.dart';
import 'package:kisakigals/scraping/scraped_game.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/services/device.dart';
import 'package:kisakigals/services/folder_import.dart';
import 'package:kisakigals/services/save_backup.dart';
import 'package:kisakigals/services/webdav_client.dart';
import 'package:kisakigals/services/webdav_media.dart';
import 'package:kisakigals/services/webdav_sync.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:test/test.dart';

class _Search extends MetadataFetcher {
  final List<String> queries = [];
  _Search(String home) : super(cache: MetadataCache(home), coversDir: home);
  @override
  Future<List<ScrapeHitGroup>> searchGrouped(String kw, {List<String>? only}) async {
    queries.add(kw);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final hit = ScrapedGame(name: kw, source: 'vndb', sourceId: 'v1', developer: '已匹配');
    return [
      ScrapeHitGroup(hit, [hit], 100)
    ];
  }

  @override
  Future<List<ScrapedGame>> mergeGroup(ScrapeHitGroup group) async => group.members;
}

void main() {
  sqfliteFfiInit();
  setUpAll(() {
    final dll = File('build/windows/x64/runner/Release/sqlite3.dll');
    if (Platform.isWindows && dll.existsSync()) {
      open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll.path));
    }
  });
  late Directory dir;
  late GameRepository a, b;
  late DavSync x, y;
  late HttpServer server;
  late Map<String, Uint8List> files;
  late String address;
  late String homeA, homeB;
  late bool deny;
  late DavConfig cfg;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('kg-dav-');
    homeA = (Directory(p.join(dir.path, 'a'))..createSync()).path;
    homeB = (Directory(p.join(dir.path, 'b'))..createSync()).path;
    MediaPaths.install(homeA);
    a = GameRepository(await openAppDb(p.join(homeA, 'a.db')));
    b = GameRepository(await openAppDb(p.join(homeB, 'b.db')));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    files = {};
    deny = false;
    server.listen((req) async {
      final key = req.uri.path;
      final out = req.response;
      final bytes = await req.fold<BytesBuilder>(BytesBuilder(), (a, b) => a..add(b));
      if (deny ||
          req.headers.value('authorization') !=
              'Basic ${base64Encode(utf8.encode('tester:secret'))}') {
        out.statusCode = 401;
      } else {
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
            files[Uri.parse(req.headers.value('destination')!).path] = files.remove(key)!;
            out.statusCode = 201;
          case 'DELETE':
            files.remove(key);
            out.statusCode = 204;
          default:
            out.statusCode = 405;
        }
      }
      await out.close();
    });
    address = 'http://127.0.0.1:${server.port}/dav';
    cfg = DavConfig(address, 'tester', 'secret', auto: false);
    x = DavSync(SettingsStore(a.db), homeA)..config = cfg;
    y = DavSync(SettingsStore(b.db), homeB)..config = cfg;
  });
  tearDown(() async {
    x.dispose();
    y.dispose();
    await server.close(force: true);
    await a.db.close();
    await b.db.close();
    dir.deleteSync(recursive: true);
  });
  Future<void> sync(DavSync s) async {
    await s.sync();
    expect(s.failed, isFalse, reason: s.status);
    expect(s.conflicts, isEmpty, reason: s.status);
  }

  File put(String path, [String value = 'file']) => File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(value);

  test('多根目录、嵌套、排除工具、忽略、关联与重复扫描', () async {
    final path = put('$homeA/作品/厂商/春/game.exe').path;
    put('$homeA/作品/厂商/春/patch/setup.exe');
    put('$homeA/作品/厂商/春/tools/viewer.exe');
    put('$homeA/作品/夏/unins000.exe');
    put('$homeB/秋/game.exe');
    put('$homeB/秋/秋中文版.exe');
    put('$homeB/冬/start.exe');
    final old = Game(name: '春', userRating: 9);
    await a.insertGame(old);
    final roots = ['$homeA/作品', homeB];
    final scan = await scanFolders(roots, await a.allGames());
    expect(scan.games.length, 3);
    final spring = scan.games.firstWhere((c) => c.title == '春');
    expect(spring.needsChoice, true);
    spring.link = old;
    final autumn = scan.games.firstWhere((c) => c.title == '秋');
    expect(autumn.uncertain, true);
    final svc = FolderImporter(a, x.settings, PathRelocator(x.settings, a));
    addTearDown(svc.dispose);
    await svc.ignore(autumn);
    await svc.import(scan.games.where((c) => c != autumn).toList());
    final g = await a.getGame(old.id!);
    expect(g!.userRating, 9);
    expect(pathKey(g.exePath), pathKey(path));
    expect((await a.allGames()).length, 2);
    expect((await scanFolders(roots, await a.allGames(), ignored: svc.ignored)).games,
        isEmpty);
  });
  test('确认后才发起后台查询，关闭联网或本机手动编辑时不覆盖资料', () async {
    for (final n in ['Alice', 'Bob', 'Carol']) {
      put('$homeA/works/$n/game.exe');
    }
    final result = await scanFolders(['$homeA/works'], []);
    final fetch = _Search(homeA);
    final w = FolderImporter(a, x.settings, PathRelocator(x.settings, a), fetcher: fetch);
    addTearDown(w.dispose);
    result.games.last.online = false;
    expect(fetch.queries, isEmpty);
    await w.import(result.games);
    final g = (await a.allGames()).firstWhere((g) => g.name == 'Bob');
    g.developer = '手动填写';
    await a.updateGame(g);
    for (int i = 0; i < 50 && w.remaining != 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final games = await a.allGames();
    expect(games.firstWhere((g) => g.name == 'Alice').developer, '已匹配');
    expect(games.firstWhere((g) => g.name == 'Bob').developer, '手动填写');
    expect(fetch.queries, ['Alice', 'Bob']);
  });
  test('监控首扫待确认，新增程序稳定后自动入库，停止监控', () async {
    final path = p.join(homeA, 'watch');
    put('$path/First/Game.exe');
    final w = FolderImporter(a, x.settings, PathRelocator(x.settings, a));
    addTearDown(w.dispose);
    await w.setFolder(WatchFolder(path, automatic: true, online: false));
    await Future<void>.delayed(const Duration(milliseconds: 3700));
    expect(w.pending.length, 1);
    put('$path/Second/Game.exe');
    for (int i = 0; i < 22 && (await a.allGames()).isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    expect((await a.allGames()).single.name, 'Second');
    await w.setFolder(w.folders.single, remove: true);
    expect(w.pending, isEmpty);
  });
  test('读写探测清理、认证失败、禁止明文外部地址、Windows 凭据保护', () async {
    final client = DavClient(cfg);
    addTearDown(client.close);
    await client.test();
    expect(files.keys, ['/dav/KisakiGals/']);
    deny = true;
    await x.sync();
    expect(x.status, contains('401'));
    expect(
        () => const DavConfig('http://example.com', 'abc', '123').base, throwsStateError);
    if (Platform.isWindows) {
      final encrypted = cfg.encode();
      expect(encrypted, isNot(contains('secret')));
      expect(DavConfig.decode(encrypted).password, 'secret');
    }
  });
  test('双机离线编辑、会话合并、笔记、字段冲突、凭据过滤和删除范围', () async {
    final game = Game(
        name: 'Alice',
        exePath: r'C:\secret\Alice.exe',
        savePath: r'D:\private',
        userRating: 7);
    final id = await a.insertGame(game);
    await a.upsertSource(
        id,
        SourceRecord(
            gameId: id,
            source: 'vndb',
            sourceId: 'v37',
            raw: {'credential': 'RAW_SECRET'}));
    await x.settings.setString('ai.apiKey', 'AI_SECRET');
    await a.addPlayPathNode(gameId: id, note: '记录');
    await a.setTags(id, [TagItem(name: '测试')]);
    await sync(x);
    final wire = files['/dav/KisakiGals/library.kgs']!;
    final plain = utf8.decode(gzip.decode(wire.sublist(52)));
    expect(plain, isNot(contains('secret')));
    expect(plain, isNot(contains('SECRET')));
    expect(plain, isNot(contains('private')));
    final second = await b.insertGame(Game(name: 'Alice', exePath: 'B.exe', userRating: 7));
    await b.upsertSource(
        second, SourceRecord(gameId: second, source: 'vndb', sourceId: 'v37'));
    await sync(y);
    expect((await b.allGames()).single.exePath, 'B.exe');
    expect((await b.playPathOf(second)).single.note, '记录');
    expect((await b.tagsOf(second)).single.name, '测试');
    await a.setFavorites([id], true);
    final gg = await b.getGame(second);
    gg!.userReview = '评论';
    await b.updateGame(gg);
    for (final repo in [a, b]) {
      final start = DateTime(2026, 1, 2, repo == a ? 12 : 13);
      await repo.addSession(GameSession(
          gameId: repo == a ? id : second,
          start: start,
          end: start.add(const Duration(seconds: 90)),
          seconds: 90));
    }
    await sync(x);
    await sync(y);
    await sync(x);
    await sync(x);
    expect((await a.getGame(id))!.totalSeconds, 180);
    expect((await a.getGame(id))!.userReview, '评论');
    expect((await b.getGame(second))!.isFavorite, true);
    expect((await a.db.query('daily_stats')).single['seconds'], 180);
    await a.updateGame((await a.getGame(id))!..userRating = 8);
    await b.updateGame((await b.getGame(second))!..userRating = 9);
    await sync(x);
    await y.sync();
    expect(y.conflicts.single.field, '评分');
    await y.sync(choices: {y.conflicts.single.id: true});
    await sync(x);
    expect((await a.getGame(id))!.userRating, 9);
    await y.remove([second], everywhere: false);
    await sync(y);
    await sync(x);
    expect(await b.allGames(), isEmpty);
    expect((await a.allGames()).length, 1);
    final other = await a.insertGame(Game(name: 'other'));
    await sync(x);
    await sync(y);
    expect((await b.allGames()).single.name, 'other');
    await x.remove([other], everywhere: true);
    await sync(x);
    await sync(y);
    expect(await b.allGames(), isEmpty);
  });
  test('可选媒体与偏好，存档先入备份目录，确认本机目标才恢复', () async {
    x.config = y.config = DavConfig(address, 'tester', 'secret',
        auto: false, extras: {'cover', 'background', 'shots', 'saves', 'prefs'});
    await x.settings.setString(SettingsStore.kThemeMode, 'dark');
    final cover = put('$homeA/covers/c.png', 'cover');
    final bg = put('$homeA/covers/b.png', 'background');
    final shot = put('$homeA/play_path/test.png', 'shot');
    final id = await a
        .insertGame(Game(name: 'media', coverPath: cover.path, backgroundUrl: bg.path));
    await a.addPlayPathNode(gameId: id, note: '记录', imagePath: shot.path);
    final save = put('$homeA/private/saves/1.sav', 'progress');
    await SaveBackupService(homeA).backup(id, save.parent.path);
    await sync(x);
    await sync(y);
    await sync(y);
    await sync(x);
    MediaPaths.install(homeB);
    final game = (await b.allGames()).single;
    expect(File(MediaPaths.instance.resolveStored(game.coverPath)).readAsStringSync(),
        'cover');
    expect(File(MediaPaths.instance.resolveStored(game.backgroundUrl)).readAsStringSync(),
        'background');
    expect(
        File(MediaPaths.instance
                .resolveStored((await b.playPathOf(game.id!)).single.imagePath))
            .readAsStringSync(),
        'shot');
    expect(await y.settings.getString(SettingsStore.kThemeMode, ''), 'dark');
    final service = SaveBackupService(homeB);
    final entry = service.list(game.id!).single;
    await expectLater(service.restore(game.id!, entry.name), throwsStateError);
    final dest = Directory('$homeB/target')..createSync();
    await service.restore(game.id!, entry.name, destination: dest.path);
    expect(File('${dest.path}/1.sav').readAsStringSync(), 'progress');
    expect(DavMedia.safeSaveName('../escape'), false);
    expect(DavMedia.safeSaveName('C:/somewhere'), false);
  });
  test('同名无来源要求人工配对，未提交前云端不变，离线后能重试', () async {
    await a.insertGame(Game(name: '同名'));
    await b.insertGame(Game(name: '同名'));
    await sync(x);
    final before = files['/dav/KisakiGals/library.kgs']!;
    await y.sync();
    expect(y.conflicts.single.pairing, true);
    expect(files['/dav/KisakiGals/library.kgs'], before);
    await y.sync(choices: {y.conflicts.single.id: false});
    expect(y.conflicts, isEmpty);
    expect((await b.allGames()).length, 1);
    deny = true;
    await a.setFavorites([1], true);
    await x.sync();
    expect(x.failed, true);
    deny = false;
    await sync(x);
    await sync(y);
    expect((await b.allGames()).single.isFavorite, true);
  });
  test('两个写入者的旧清单不能覆盖新版本，锁与临时文件按时清除', () async {
    final client = DavClient(cfg);
    addTearDown(client.close);
    await client.prepare();
    final first = Uint8List.fromList([1, 2, 3]);
    await client.commit(null, first);
    await expectLater(client.commit(null, Uint8List(0)), throwsStateError);
    expect(await client.get(DavClient.manifest), first);
    expect(files.keys.where((k) => k.endsWith('.part') || k.endsWith('writing')), isEmpty);
  });
  test('加密多机往返、错误口令与篡改拒绝覆盖', () async {
    x.config = y.config =
        DavConfig(address, 'tester', 'secret', phrase: 'correct horse', auto: false);
    await a.insertGame(Game(name: 'private title'));
    await sync(x);
    await sync(y);
    expect((await b.allGames()).single.name, 'private title');
    final wire = files['/dav/KisakiGals/library.kgs']!;
    expect(wire[3], 1);
    final wrong = await DavCipher.create('wrong password', wire);
    expect(() => wrong.unseal('library.kgs', wire), throwsStateError);
    wire[wire.length - 1] ^= 1;
    await y.sync();
    expect(y.failed, true);
    expect((await b.allGames()).single.name, 'private title');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
