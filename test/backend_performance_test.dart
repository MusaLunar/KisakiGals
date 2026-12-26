import 'dart:ffi';
import 'dart:io';

import 'package:kisakigals/core/constants.dart';
import 'package:kisakigals/core/media_paths.dart';
import 'package:kisakigals/core/utils.dart';
import 'package:kisakigals/data/db.dart';
import 'package:kisakigals/data/game_repository.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/services/device.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:test/test.dart';

void main() {
  sqfliteFfiInit();
  late Directory temp;
  late Database db;
  late GameRepository repo;
  setUpAll(() {
    final dll = File('build/windows/x64/runner/Release/sqlite3.dll');
    if (Platform.isWindows && dll.existsSync()) {
      open.overrideFor(
          OperatingSystem.windows, () => DynamicLibrary.open(dll.path));
    }
  });

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('kisaki_reads_');
    MediaPaths.install(temp.path);
    db = await openAppDb(p.join(temp.path, 'library.db'));
    repo = GameRepository(db);
  });
  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });

  Future<void> seed(int n) async {
    await db.rawInsert("""
      WITH RECURSIVE ids(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM ids WHERE x<?)
      INSERT INTO games(id,name,created_at,updated_at)
      SELECT x, 'Story ' || x, '2026-01-01','2026-01-02' FROM ids""", [n]);
  }

  test('日期按需解析仍保留时区、空值和编辑后序列化', () {
    final now = DateTime(2024, 2, 29, 9, 4, 30, 123, 456);
    final input = Game(
        id: 8,
        name: 'a',
        createdAt: now,
        updatedAt: now.toUtc(),
        firstPlayedAt: now,
        lastPlayedAt: null,
        screenshots: ['a', 'b'],
        aliases: ['c']);
    final original = input.toRow();
    final game = Game.fromRow(original);
    expect(game.toRow(), original);
    final source = Map<String, dynamic>.of(original);
    final detached = Game.fromRow(source);
    source.clear();
    expect(detached.toRow(), original);
    expect(game.createdAt.isUtc, isFalse);
    expect(game.updatedAt.isUtc, isTrue);
    final edited = Game.fromRow(original)
      ..updatedAt = now
      ..aliases = ['d'];
    expect(edited.toRow()['updated_at'], now.toIso8601String());
    expect(edited.aliases, ['d']);
    expect(Game.fromRow({...original, 'last_played_at': 'bad'}).lastPlayedAt,
        isNull);
  });

  test('并发读取、普通更新、同连接 SQL 与其他连接提交均不复用脏结果', () async {
    final id = await repo.insertGame(
        Game(name: 'Title', aliases: ['Alias'], screenshots: ['img']));
    final results = await Future.wait(
        [repo.listGames(), repo.listGames(), repo.listGames(query: 'Alias')]);
    results.first.single
      ..name = 'changed'
      ..aliases.clear()
      ..screenshots.clear();
    results.first.clear();
    expect(results[1].single.name, 'Title');
    expect(results[2].single.aliases, ['Alias']);
    expect((await repo.getGame(id))!.screenshots, ['img']);
    final updated = results[1].single..name = 'updated';
    await GameRepository(db).updateGame(updated);
    expect((await repo.listGames()).single.name, 'updated');
    await db.update('games', {'name': 'sql'});
    expect((await repo.listGames()).single.name, 'sql');
    final other = await databaseFactoryFfi.openDatabase(db.path,
        options: OpenDatabaseOptions(singleInstance: false));
    try {
      await other.update('games', {'name': 'external'});
      expect((await repo.listGames()).single.name, 'external');
    } finally {
      await other.close();
    }
    await repo.deleteGame(id);
    expect(await repo.listGames(), isEmpty);
    expect(await repo.findGameByTitle('Alias'), isNull);
  });

  test('原串、归一化、反向包含、多词与标点的检索语义一致', () {
    const words = [
      '',
      '×',
      'A',
      'aa',
      'a b',
      'a b c',
      'a a',
      'a c c',
      '爱',
      '愛',
      '戀＊愛',
      '恋爱',
      'ｐｕｒｅ',
      'ＰＵＲＥ×CONNECT',
      'pure connect',
      'pure foo bar',
      '🌸桜',
      '有栖川',
      'hello-world 42',
      '42_world',
      '櫻花',
      'ヘルプ',
      'a\u0000b'
    ];
    for (final q in words.where((s) => s.isNotEmpty)) {
      for (final candidate in words.where((s) => s.isNotEmpty)) {
        final hit = candidate.toLowerCase().contains(q.toLowerCase()) ||
            bestMatchScore(q, candidate) > 0;
        expect(MatchText(q).matches(MatchText(candidate)), hit,
            reason: '$q / $candidate');
      }
    }
  });

  test('后台索引保留别名、标签通配、精确组合、排序和来源 ID 规则', () async {
    await seed(300);
    final id = await repo.insertGame(Game(
        name: 'PURE×CONNECT',
        nameCn: '千恋＊万花',
        developer: 'Key',
        isFavorite: true,
        playStatus: PlayStatus.playing,
        aliases: ['風之詩', 'PC']));
    await repo.setTags(id, [TagItem(name: 'Love42')]);
    final src =
        SourceRecord(gameId: id, source: 'vndb', sourceId: 'v023', rating: 8);
    await repo.upsertSource(id, src);
    final original = (await repo.sourcesOf(id)).single.id;
    await repo.upsertSource(id, src..rating = 9);
    expect((await repo.sourcesOf(id)).single.id, original);
    expect(
        (await repo.listGames(sort: GameSort.platformRatingDesc)).first.id, id);
    for (final q in ['PURE CONNECT', '千戀萬花', '风之诗', 'key', 'love__', '×']) {
      expect((await repo.listGames(query: q)).single.id, id);
    }
    // love_2 也会命中标题 Story 2（两个词命中其一），保留既有多词语义。
    expect((await repo.listGames(query: 'love_2')).map((g) => g.id),
        unorderedEquals([2, id]));
    expect((await repo.findGameByTitle('风 之 诗'))!.id, id);
    expect(await repo.findGameByTitle('Key'), isNull);
    for (final sort in GameSort.values) {
      for (final q in ['', '风之诗']) {
        final hits = await repo.listGames(
            query: q,
            status: PlayStatus.playing,
            developer: 'Key',
            favorite: true,
            tag: 'Love42',
            source: 'vndb',
            sort: sort);
        expect(hits.single.id, id);
      }
    }
    (await repo.sourceIndex())['vndb:023']!.name = 'unsaved';
    expect((await repo.sourceIndex())['vndb:023']!.name, 'PURE×CONNECT');
    await repo.deleteSource(id, 'vndb');
    expect(await repo.sourceIndex(), isEmpty);
    await repo.setTags(id, []);
    expect(await repo.listGames(query: 'love__'), isEmpty);
  });

  test('跨分块写入全部回滚，批量修改只更新目标字段，删除保留级联', () async {
    await seed(1100);
    final ids = List.generate(1050, (i) => i + 1);
    await db.execute("""CREATE TRIGGER reject_bulk BEFORE UPDATE ON games
        WHEN NEW.id = 501 BEGIN SELECT RAISE(ABORT, 'blocked'); END""");
    await expectLater(
        repo.setFavorites(ids, true), throwsA(isA<DatabaseException>()));
    expect(await repo.listGames(favorite: true), isEmpty);
    await db.execute('DROP TRIGGER reject_bulk');
    await repo.setFavorites([...ids, 1, 2], true);
    await repo.setPlayStatus(ids, PlayStatus.played);
    await repo.setPlayStatus([], PlayStatus.wish);
    expect(await repo.listGames(favorite: true, status: PlayStatus.played),
        hasLength(1050));
    expect((await repo.getGame(1))!.name, 'Story 1');
    await repo.setTags(1, [TagItem(name: 'tag')]);
    await repo.deleteGames(ids);
    expect(await repo.gameCount(), 50);
    expect(await repo.tagsOf(1), isEmpty);
    expect(await repo.listGames(favorite: true), isEmpty);
  });

  test('首页三周期与图表一致，跨日期、会话结束与返回对象突变均不污染缓存', () async {
    final id = await repo
        .insertGame(Game(name: 'Game', userRating: 9, userReview: 'ok'));
    final now = DateTime.now();
    for (final daysAgo in [0, 0, 1, 8, 32, 400]) {
      final start = DateTime(now.year, now.month, now.day - daysAgo, 14);
      await repo.addSession(GameSession(
          gameId: id,
          start: start,
          end: start.add(const Duration(minutes: 1)),
          seconds: 60));
    }
    final totals = await repo.homeTotals();
    for (final (period, expected) in [
      (StatsPeriod.all, totals.all),
      (StatsPeriod.week, totals.week),
      (StatsPeriod.month, totals.month)
    ]) {
      final value = await repo.stats(period: period);
      expect(value.totalSeconds, expected.totalSeconds);
      expect(value.sessionCount, expected.sessionCount);
      expect(value.activeDays, expected.activeDays);
      expect(value.byWeekday, expected.byWeekday);
      expect(value.byHour[14], value.totalSeconds);
      expect(value.daily.fold<int>(0, (n, d) => n + d.seconds),
          value.totalSeconds);
      expect(value.topGames.single.seconds, value.totalSeconds);
      value
        ..totalSeconds = 0
        ..byHour.clear()
        ..daily.clear()
        ..topGames.clear();
    }
    final first = await repo.stats(period: StatsPeriod.all);
    expect(first.byHour[14], 360);
    expect(first.daily, hasLength(5));
    expect(first.topGames.single.name, 'Game');
    final monday = DateTime(now.year, now.month, now.day - now.weekday + 1, 13);
    await repo.addSession(GameSession(
        gameId: id,
        start: monday,
        end: monday.add(const Duration(minutes: 2)),
        seconds: 120));
    final updated = await repo.stats(period: StatsPeriod.all);
    expect(updated.totalSeconds, 480);
    expect(updated.byWeekday[0], first.byWeekday[0] + 120);
    expect(updated.byHour[13], 120);
    await repo.insertGame(Game(name: 'ignored'));
    await db.rawUpdate(
        "UPDATE games SET last_played_at = 'zzz' WHERE name = 'ignored'");
    expect((await repo.recentForHome(limit: 1)).single.id, id);
    expect((await repo.recentActivity(limit: 2)), hasLength(2));
    expect(
        (await repo.recentActivity())
            .singleWhere((a) => a.type == 'rated')
            .detail,
        'ok');
  });

  test('批量检查媒体、路径重定位和后台回写不会覆盖较新的用户操作', () async {
    final folder = await Directory(p.join(temp.path, 'covers', 'sub'))
        .create(recursive: true);
    await File(p.join(folder.path, 'existing.jpg')).writeAsString('test');
    final old = p.join(temp.path, 'old', 'existing.jpg');
    final id = await repo.insertGame(Game(
        name: 'test', coverPath: 'covers/lost.jpg', exePath: 'missing.exe'));
    final ok = await repo.insertGame(Game(name: 'ok', coverPath: old));
    for (final gameId in [id, ok]) {
      await repo.upsertSource(
          gameId,
          SourceRecord(
              gameId: gameId,
              source: 'bgm',
              sourceId: 'x',
              raw: {'cover': 'url'}));
    }
    expect(await MediaPaths.instance.missingCovers({1: old, 2: 'missing.png'}),
        [2]);
    final pending = await repo.missingCoverSources().single;
    expect(pending.id, id);
    expect(pending.sources.single.raw['cover'], 'url');
    await db.update('games', {'cover_path': 'new.png', 'exe_path': 'new.exe'},
        where: 'id=?', whereArgs: [id]);
    expect(
        await repo.replaceMissingCover(id, pending.path, 'old.png'), isFalse);
    expect((await repo.getGame(id))!.coverPath, 'new.png');
    final game = (await repo.gamesForRelocation()).single;
    expect(
        await repo.updateLocation(game..exePath = 'other.exe', 'missing.exe'),
        isFalse);
    final settings = SettingsStore(db);
    final relocated = await PathRelocator(settings, repo).relocateMissing();
    expect(relocated.missing, ['test']);
    expect((await repo.getGame(id))!.exePath, 'new.exe');
    final accounts = AccountStore(db);
    await accounts.setToken('bgm', 'test');
    expect(await accounts.tokens(['bgm', 'kun']), {'bgm': 'test', 'kun': ''});
  });
}
