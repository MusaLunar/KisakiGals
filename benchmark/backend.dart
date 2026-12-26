// Run as an AOT executable next to the Windows release sqlite3.dll.
// A fresh synthetic database is created and removed for every run.
import 'dart:convert';
import 'dart:io';

import 'package:kisakigals/core/constants.dart';
import 'package:kisakigals/data/db.dart';
import 'package:kisakigals/data/game_repository.dart';
import 'package:kisakigals/data/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> seed(Database db, int count) async {
  final batch = db.batch();
  batch.rawInsert("""
    WITH RECURSIVE ids(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM ids WHERE i<?)
    INSERT INTO games(id,name,name_cn,developer,aliases,summary,screenshots,
        play_status,is_favorite,user_rating,created_at,updated_at,last_played_at,total_seconds,cover_path)
    SELECT i,printf('Summer＊Story %05d',i),printf('夏日回音 %05d',i),
        printf('制作组 %03d',i%73),
        printf('{"list":["風之詩%05d","Echo-%05d"]}',i,i),
        ?, '["https://example.invalid/1.jpg","https://example.invalid/2.jpg"]',
        1+i%5,0,(i%101)/10.0,datetime('2021-01-01','+'||i||' minutes'),
        datetime('2022-01-01','+'||i||' minutes'),datetime('2023-01-01','+'||i||' minutes'),
        18000,'covers/'||i||'.jpg' FROM ids
    """, [count, '这是一段用来模拟真实游戏简介长度的故事。' * 14]);
  for (var t = 0; t < 4; t++) {
    batch.rawInsert(
        "INSERT INTO game_tags(game_id,tag,weight) SELECT id,printf('题材%03d', (id+?)%240),? FROM games",
        [t * 40, t + 1]);
  }
  for (final site in ['vndb', 'bgm']) {
    batch.rawInsert(
        "INSERT INTO game_sources(game_id,source,source_id,rating) SELECT id,?,id,(id%93)*0.1 FROM games",
        [site]);
  }
  batch.rawInsert("""
    WITH RECURSIVE turns(t) AS (VALUES(0) UNION ALL SELECT t+1 FROM turns WHERE t<9),
      log(gid,start) AS (SELECT id,datetime('now','localtime','start of day','+12 hours','-'||((id+t*25)%365)||' days','-'||(id%24)||' hours') FROM games,turns)
    INSERT INTO game_sessions(game_id,start_ts,end_ts,seconds,date,hour)
    SELECT gid,start,datetime(start,'+30 minutes'),1800,date(start),CAST(strftime('%H',start) AS INTEGER) FROM log
    """);
  batch.rawInsert(
      'INSERT INTO daily_stats SELECT game_id,date,SUM(seconds) FROM game_sessions GROUP BY game_id,date');
  await batch.commit(noResult: true);
  await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
}

Future<int> dashboard(GameRepository repo) async {
  final (totals, activity, count, recent) = await (
    repo.homeTotals(),
    repo.recentActivity(limit: 40),
    repo.gameCount(),
    repo.recentForHome(),
  ).wait;
  return totals.week.sessionCount +
      totals.month.activeDays +
      totals.all.totalSeconds +
      activity.length +
      count +
      recent.length;
}

Future<void> favorites(GameRepository repo, List<int> ids, bool value) =>
    repo.setFavorites(ids, value);

Future<void> main(List<String> args) async {
  final count = args.isEmpty ? 5000 : int.parse(args.first);
  final rounds = args.length < 2 ? 9 : int.parse(args[1]);
  if (count < 500 || rounds < 3) {
    throw ArgumentError('minimum 500 games, 3 rounds');
  }
  sqfliteFfiInit();
  final dir = await Directory.systemTemp.createTemp('kisaki_bench_');
  final file = '${dir.path}/bench.db';
  try {
    final db = await openAppDb(file);
    try {
      await seed(db, count);
      stdout.writeln(
          'SQLite ${await db.rawQuery("select sqlite_version()")}, games=$count, sessions=${count * 10}, rounds=$rounds');
    } finally {
      await db.close();
    }
    final data = await openAppDb(file);
    try {
      final repo = GameRepository(data);
      Future<void> run(String label, Future<int> Function(int) op,
          {int warm = 1}) async {
        final micros = <int>[];
        final results = <int>[];
        for (var i = -warm; i < rounds; i++) {
          final timer = Stopwatch()..start();
          final result = await op(i);
          timer.stop();
          if (i >= 0) {
            micros.add(timer.elapsedMicroseconds);
            results.add(result);
          }
        }
        micros.sort();
        stdout.writeln(jsonEncode({
          'op': label,
          'median_us': micros[rounds ~/ 2],
          'us': micros,
          'checks': results
        }));
      }

      int signature(List<Game> games) =>
          games.fold(0, (v, g) => (v * 31 + g.id!) & 0x7fffffff);
      String key(int i) =>
          (1 + ((i + 31) * 7919) % count).toString().padLeft(5, '0');
      await run('first_list',
          (_) async => signature(await GameRepository(data).listGames()),
          warm: 0);
      await run('first_home', (_) => dashboard(GameRepository(data)), warm: 0);
      await run('home', (_) => dashboard(repo));
      await run('list', (_) async => signature(await repo.listGames()));
      await run(
          'first_search',
          (i) async => signature(
              await GameRepository(data).listGames(query: '风之诗${key(i)}')));
      await run('search',
          (i) async => signature(await repo.listGames(query: '风之诗${key(i)}')));
      await run(
          'tag_search',
          (i) async => signature(await repo.listGames(
              query: '题材${(i % 240).toString().padLeft(3, "0")}')));
      await run(
          'status',
          (i) async => signature(
              await repo.listGames(status: PlayStatus.values[i % 5])));
      await run(
          'combined',
          (i) async => signature(await repo.listGames(
              developer: '制作组 ${(i % 73).toString().padLeft(3, "0")}',
              source: 'bgm',
              status: PlayStatus.played,
              sort: GameSort.playtimeDesc)));
      await run(
          'by_rating',
          (_) async => signature(
              await repo.listGames(sort: GameSort.platformRatingDesc)));
      await run('title',
          (i) async => (await repo.findGameByTitle('Echo${key(i)}'))!.id!);
      await run('source_index', (_) async => (await repo.sourceIndex()).length);
      await run('activities',
          (_) async => (await repo.recentActivity(limit: 40)).length);
      await run(
          'first_stats_all',
          (_) async =>
              (await GameRepository(data).stats(period: StatsPeriod.all))
                  .totalSeconds,
          warm: 0);
      await run(
          'stats_all',
          (_) async =>
              (await repo.stats(period: StatsPeriod.all)).totalSeconds);
      await run(
          'stats_week',
          (_) async =>
              (await repo.stats(period: StatsPeriod.week)).totalSeconds);
      final ids = List.generate(500, (i) => i + 1);
      await run('favorite_500', (i) async {
        await favorites(repo, ids, i.isOdd);
        return (await data.rawQuery(
                'SELECT COUNT(*) AS n FROM games WHERE is_favorite=1'))
            .first['n'] as int;
      });
    } finally {
      await data.close();
    }
  } finally {
    await dir.delete(recursive: true);
  }
}
