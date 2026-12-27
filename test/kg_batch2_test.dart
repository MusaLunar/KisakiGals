import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:kisakigals/core/constants.dart';
import 'package:kisakigals/core/media_paths.dart';
import 'package:kisakigals/core/title_cleaner.dart';
import 'package:kisakigals/data/db.dart';
import 'package:kisakigals/data/game_repository.dart';
import 'package:kisakigals/data/metadata_cache.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/providers.dart';
import 'package:kisakigals/scraping/apply.dart';
import 'package:kisakigals/scraping/metadata_fetcher.dart';
import 'package:kisakigals/scraping/scraped_game.dart';
import 'package:kisakigals/services/batch_library_service.dart';
import 'package:kisakigals/services/external_importer.dart';
import 'package:kisakigals/services/path_health_service.dart';
import 'package:kisakigals/services/vocabulary_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:test/test.dart';

class _NoNetFetcher extends MetadataFetcher {
  _NoNetFetcher(String dir)
      : super(cache: MetadataCache(dir), coversDir: dir);

  @override
  Future<String> downloadCover(ScrapedGame g, int gameId) async =>
      g.coverUrl.isNotEmpty ? 'covers/mock_$gameId.png' : '';

  @override
  Future<String> downloadImage(String url, String prefix) async =>
      url.isNotEmpty ? 'covers/${prefix}_mock.png' : '';
}

void main() {
  sqfliteFfiInit();
  setUpAll(() {
    final dll = File('build/windows/x64/runner/Release/sqlite3.dll');
    if (Platform.isWindows && dll.existsSync()) {
      open.overrideFor(
          OperatingSystem.windows, () => DynamicLibrary.open(dll.path));
    }
  });

  late Directory temp;
  late Database db;
  late GameRepository repo;
  late SettingsStore settings;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('kg_batch2_');
    MediaPaths.install(temp.path);
    db = await openAppDb(p.join(temp.path, 'batch2.db'));
    repo = GameRepository(db);
    settings = SettingsStore(db);
  });

  tearDown(() async {
    await db.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  group('KG-05 批量整理资料、字段锁与离线卷/失效路径巡检', () {
    test('选中 20 部作品批量刷新时已锁字段保持原样，且保护手工标签并支持取消', () async {
      final games = <Game>[];
      for (var i = 1; i <= 20; i++) {
        final g = Game(
          name: 'Work $i',
          developer: i == 1 ? '手动锁定厂商' : '',
          summary: i == 1 ? '手动锁定简介' : '',
          lockedFields: i == 1
              ? {MetadataFields.developer, MetadataFields.summary}
              : const {},
        );
        final id = await repo.insertGame(g);
        g.id = id;
        if (i == 1) {
          await repo.setTags(id, [TagItem(name: '我的手工标签', source: 'manual')]);
        }
        games.add(g);
      }

      final fetcher = _NoNetFetcher(temp.path);
      final refresher = BatchMetadataRefresher(
        repo: repo,
        fetcher: fetcher,
        requestDelay: Duration.zero,
      );

      final res = await refresher.run(
        games,
        fillMissingOnly: false,
        customResolve: (g) async => [
          ScrapedGame(
            source: KisakiSources.vndb,
            sourceId: 'v${g.id}',
            name: g.name,
            nameCn: '译名 ${g.id}',
            developer: '刮削厂商',
            summary: '刮削简介',
            tags: const [ScrapedTag('纯爱', weight: 3.0)],
          ),
        ],
      );

      expect(res.succeeded, 20);
      expect(res.failures, isEmpty);
      final g1 = await repo.getGame(games.first.id!);
      expect(g1!.developer, '手动锁定厂商');
      expect(g1.summary, '手动锁定简介');
      expect(g1.nameCn, '译名 1');
      final g1Tags = await repo.tagsOf(g1.id!);
      expect(g1Tags.map((t) => t.name), containsAll(['我的手工标签', '纯爱']));

      final g2 = await repo.getGame(games[1].id!);
      expect(g2!.developer, '刮削厂商');
      expect(g2.summary, '刮削简介');

      // 批量打标与移除
      await repo.batchAddTags([games[0].id!, games[1].id!], ['年度必玩']);
      expect((await repo.tagsOf(games[1].id!)).map((t) => t.name),
          contains('年度必玩'));
      await repo.batchRemoveTags([games[1].id!], ['年度必玩']);
      expect((await repo.tagsOf(games[1].id!)).map((t) => t.name),
          isNot(contains('年度必玩')));
    });

    test('拔掉移动硬盘后区分离线卷与在线磁盘丢失程序，不误报整盘失效', () async {
      final games = [
        Game(id: 1, name: 'OnlineOK', exePath: r'C:\Games\A\a.exe'),
        Game(id: 2, name: 'OnlineMissing', exePath: r'C:\Games\B\missing.exe'),
        Game(id: 3, name: 'ExternalDisk1', exePath: r'E:\Gal\C\c.exe'),
        Game(id: 4, name: 'ExternalDisk2', exePath: r'E:\Gal\D\d.exe'),
      ];
      final report = await PathHealthService.inspect(
        games,
        volumeExistsFn: (vol) => vol == r'C:\',
        fileExistsFn: (f) => f == r'C:\Games\A\a.exe',
      );
      expect(report.healthyCount, 1);
      expect(report.offlineVolumes, {r'E:\'});
      expect(report.offlineVolumeItems.map((e) => e.game.id), [3, 4]);
      expect(report.missingExeItems.map((e) => e.game.id), [2]);
    });
  });

  group('KG-06 名称清洗、来源 ID/URL 直查与按字段选择来源', () {
    test('清洗标题剥离噪音但严格保留 9-nine-、11eyes 等正式名称中的数字', () {
      expect(TitleCleaner.clean('[汉化组] 9-nine-ここのつここのかここのいろ [CHS][v1.2]'),
          '9-nine-ここのつここのかここのいろ');
      expect(TitleCleaner.clean('11eyes -罪と罰と贖いの少女- (硬盘版)'),
          '11eyes -罪と罰と贖いの少女-');
      expect(TitleCleaner.clean('428 ～封鎖された渋谷で～ [1080p]'),
          '428 ～封鎖された渋谷で～');
      expect(TitleCleaner.clean('WHITE ALBUM2 [全CG][免安装].zip'), 'WHITE ALBUM2');
    });

    test('支持各平台来源 ID 与页面 URL 直查解析', () {
      expect(SourceIdParser.parse('v17')?.toString(), 'vndb:v17');
      expect(SourceIdParser.parse('https://vndb.org/v19256')?.toString(),
          'vndb:v19256');
      expect(SourceIdParser.parse('https://bgm.tv/subject/12345')?.toString(),
          'bgm:12345');
      expect(SourceIdParser.parse('bgm:678')?.toString(), 'bgm:678');
      expect(
          SourceIdParser.parse(
                  'https://store.steampowered.com/app/1230140/ATRI/')
              ?.toString(),
          'steam:1230140');
      expect(SourceIdParser.parse('RJ01234567')?.toString(),
          'dlsite:RJ01234567');
    });

    test('为简介和封面分别指定不同来源优先级，应用后各自准确写入', () async {
      final policy = const FieldSourcePolicy({
        MetadataFields.summary: [KisakiSources.bangumi, KisakiSources.vndb],
        MetadataFields.cover: [KisakiSources.vndb, KisakiSources.bangumi],
      });
      final vndbItem = const ScrapedGame(
        source: KisakiSources.vndb,
        sourceId: 'v100',
        name: 'ATRI',
        summary: 'VNDB English Summary',
        coverUrl: 'https://vndb.example/cover.jpg',
      );
      final bgmItem = const ScrapedGame(
        source: KisakiSources.bangumi,
        sourceId: '296199',
        name: 'ATRI',
        nameCn: '亚托莉',
        summary: 'Bangumi 中文简介',
        coverUrl: 'https://bgm.example/cover.jpg',
      );

      final composed = policy.compose([vndbItem, bgmItem]);
      expect(composed.summary, 'Bangumi 中文简介');
      expect(composed.coverUrl, 'https://vndb.example/cover.jpg');

      final g = Game(name: 'ATRI');
      g.id = await repo.insertGame(g);
      await ScrapeApplier(repo, _NoNetFetcher(temp.path))
          .apply(g, [vndbItem, bgmItem], policy: policy);
      final saved = await repo.getGame(g.id!);
      expect(saved!.summary, 'Bangumi 中文简介');
      expect(saved.coverPath, 'covers/mock_${g.id}.png');
    });
  });

  group('KG-13 归并同义标签与厂商别名（绝不破坏源数据）', () {
    test('中/日/英同一厂商归为一组；关闭归并恢复原值；同作品同义标签不重复计数', () async {
      final vocab = VocabularyService(enabled: true);
      final id1 = await repo.insertGame(Game(name: '千恋万花', developer: 'ゆずソフト'));
      final id2 = await repo.insertGame(Game(name: '魔女的夜宴', developer: 'Yuzusoft'));
      final id3 = await repo.insertGame(Game(name: '星光咖啡馆', developer: '柚子社'));
      await repo.setTags(id1, [
        TagItem(name: '纯爱', weight: 3),
        TagItem(name: 'Pure Love', weight: 2),
        TagItem(name: '純愛', weight: 1),
      ]);
      await repo.setTags(id2, [TagItem(name: '甜作', weight: 2)]);

      // 开启归并：按「柚子社」筛选命中三部不同写法的作品
      final mergedDevs = await repo.listGames(
        developer: '柚子社',
        vocabulary: vocab,
      );
      expect(mergedDevs.map((g) => g.id), unorderedEquals([id1, id2, id3]));

      // 同一作品的三个同义标签只计 1 次（总计 id1 + id2 = 2 部作品）
      final agg = vocab.aggregateTags(await repo.allTagGameRows());
      final pureLove = agg.firstWhere((t) => t.name == '纯爱');
      expect(pureLove.gameCount, 2);
      expect(pureLove.originals, containsAll(['纯爱', 'Pure Love', '純愛', '甜作']));

      // 关闭归并：恢复原始显示与精确匹配，数据库源数据丝毫未改
      vocab.setEnabled(false);
      expect((await repo.getGame(id1))!.developer, 'ゆずソフト');
      expect((await repo.getGame(id2))!.developer, 'Yuzusoft');
      final exactOnly = await repo.listGames(
        developer: '柚子社',
        vocabulary: vocab,
      );
      expect(exactOnly.map((g) => g.id), [id3]);
    });
  });

  group('KG-04 自定义合集、系列与复合筛选预设', () {
    test('排除已玩 + 双标签 + 年份范围保存为预设，重启重载后结果完全一致', () async {
      final id1 = await repo.insertGame(Game(
        name: 'TargetGame',
        playStatus: PlayStatus.wish,
        releaseDate: '2022-07-29',
        userRating: 9.0,
        userReview: '神作',
        series: '9-nine-',
        seriesOrder: 1,
      ));
      final id2 = await repo.insertGame(Game(
        name: 'AlreadyPlayed',
        playStatus: PlayStatus.played,
        releaseDate: '2022-08-01',
        userRating: 8.5,
        series: '9-nine-',
        seriesOrder: 2,
      ));
      final id3 = await repo.insertGame(Game(
        name: 'TooOld',
        playStatus: PlayStatus.wish,
        releaseDate: '2015-03-01',
      ));
      await repo.setTags(id1, [TagItem(name: '纯爱'), TagItem(name: '悬疑')]);
      await repo.setTags(id2, [TagItem(name: '纯爱'), TagItem(name: '悬疑')]);
      await repo.setTags(id3, [TagItem(name: '纯爱'), TagItem(name: '悬疑')]);

      final col = await repo.createCollection('待推神作');
      await repo.addGamesToCollection(col.id!, [id1, id2]);

      final filter = LibraryFilter()
        ..excludeStatuses = {PlayStatus.played}
        ..includeTags = {'纯爱', '悬疑'}
        ..releaseYearMin = 2020
        ..releaseYearMax = 2025
        ..collectionId = col.id;
      await repo.saveFilterPreset('未玩悬疑纯爱', filter.toJson());

      // 模拟重启重新读取预设
      final presets = await repo.listFilterPresets();
      final reloaded = LibraryFilter.fromJson(presets.single.filterJson);
      final hits = await repo.listGames(
        excludeStatuses: reloaded.excludeStatuses,
        includeTags: reloaded.includeTags,
        releaseYearMin: reloaded.releaseYearMin,
        releaseYearMax: reloaded.releaseYearMax,
        collectionId: reloaded.collectionId,
      );
      expect(hits.map((g) => g.id), [id1]);

      // 系列查询
      final seriesGames = await repo.listGames(series: '9-nine-');
      expect(seriesGames.map((g) => g.id), unorderedEquals([id1, id2]));
    });
  });

  group('KG-03 外部管理器、Steam、CSV 与文本迁入（覆盖全部 8 种格式）', () {
    test('覆盖 8 种适配器、坏行不阻断预览、原始文件只读不变且重复导入不重复计时', () async {
      // 1. Steam .acf 样本
      final steamDir = Directory(p.join(temp.path, 'steamapps'))..createSync();
      final acf = File(p.join(steamDir.path, 'appmanifest_1230140.acf'))
        ..writeAsStringSync('''
"AppState"
{
  "appid" "1230140"
  "name" "ATRI -My Dear Moments-"
  "installdir" "ATRI"
}
''');
      final acfBefore = acf.readAsStringSync();
      final steamPvw =
          await ExternalImporter.previewFromPath(ExternalImportSource.steam, steamDir.path, []);
      expect(steamPvw.candidates.single.sourceIds[KisakiSources.steam], '1230140');
      expect(acf.readAsStringSync(), acfBefore);

      // 2-6. PotatoVN / Vnite / Playnite / ReinaManager / YukiHub 脱敏样本
      final samples = <(ExternalImportSource, String)>[
        (
          ExternalImportSource.potatovn,
          jsonEncode([
            {'Name': 'PotatoWork', 'TotalPlayTime': 120, 'MyRate': 9, 'PlayType': 'played'}
          ]),
        ),
        (
          ExternalImportSource.vnite,
          jsonEncode({
            'games': [
              {'name': 'VniteWork', 'playtimeSeconds': 3600, 'vndbId': 'v555'}
            ]
          }),
        ),
        (
          ExternalImportSource.playnite,
          jsonEncode([
            {'Name': 'PlayniteWork', 'Playtime': 1800, 'UserScore': 85}
          ]),
        ),
        (
          ExternalImportSource.reinamanager,
          jsonEncode({
            'items': [
              {'title': 'ReinaWork', 'play_minutes': 45, 'rating': 8.0}
            ]
          }),
        ),
        (
          ExternalImportSource.yukihub,
          jsonEncode({
            'data': [
              {'name': 'YukiWork', 'playtimeHours': 2.5, 'status': 'playing'}
            ]
          }),
        ),
      ];
      for (final (src, payload) in samples) {
        final pvw = ExternalImporter.previewFromText(src, payload, []);
        expect(pvw.errors, isEmpty, reason: src.id);
        expect(pvw.candidates, hasLength(1), reason: src.id);
        expect(pvw.candidates.single.playtimeSeconds, greaterThan(0),
            reason: src.id);
      }

      // 7. CSV（含错误行）：列出错误原因，其余正常行仍可预览并迁入
      const csvRaw = 'name,status,rating,playtime_minutes,tags\n'
          'CSVGameA,played,9.5,60,纯爱;校园\n'
          ',played,8,30,\n'
          'CSVGameBadRating,wish,not_a_number,10,\n'
          'CSVGameB,playing,8.0,90,悬疑\n';
      final csvFile = File(p.join(temp.path, 'import.csv'))
        ..writeAsStringSync(csvRaw);
      final csvPvw = await ExternalImporter.previewFromPath(
          ExternalImportSource.csv, csvFile.path, []);
      expect(csvPvw.errors.length, 2);
      expect(csvPvw.candidates.map((c) => c.name), ['CSVGameA', 'CSVGameB']);
      expect(csvFile.readAsStringSync(), csvRaw);

      // 8. 文本清单 + 重复导入幂等去重（计入历史偏移，不虚构近期会话，不重复计时）
      const txtRaw = 'TextWorkA | played | 9 | 2h\n'
          'BadLine | wish | invalid_score | 1h\n';
      final firstPvw = ExternalImporter.previewFromText(
          ExternalImportSource.text, txtRaw, await repo.allGames());
      expect(firstPvw.errors, hasLength(1));
      expect(firstPvw.candidates, hasLength(1));
      final sum1 = await ExternalImporter.commit(repo, firstPvw.candidates);
      expect(sum1.importedNew, 1);
      expect(sum1.sessionsAdded, 0);
      expect(sum1.playtimeTotalsUpdated, 1);

      // 第二次重复导入同一份样本（确认合并到已有作品）：绝不重复计时
      final existing = await repo.allGames();
      expect(await repo.sessionCountOf(existing.single.id!), 0);
      final secondPvw = ExternalImporter.previewFromText(
          ExternalImportSource.text, txtRaw, existing);
      expect(secondPvw.candidates.single.needsTitleConfirmation, isTrue);
      secondPvw.candidates.single.selectedLink = existing.single;
      final sum2 = await ExternalImporter.commit(
        repo,
        secondPvw.candidates,
        playtimeOnly: true,
      );
      expect(sum2.mergedExisting, 1);
      expect(sum2.sessionsAdded, 0);
      expect(sum2.playtimeTotalsUpdated, 0);
      expect((await repo.getGame(existing.single.id!))!.totalSeconds, 7200);
    });

    test('KG-03 累计总时长：50h 重复不变、涨到 51h 只多 1h、保留本机真实会话且不污染日历热力，对旧记录/下降/无可靠标识保守处理',
        () async {
      // 1) 首次导入 50 小时（无明细会话）
      final sample50 = jsonEncode([
        {
          'id': 'pv-100',
          'Name': 'LongNovel',
          'TotalPlayTime': 50 * 60,
          'vndbId': 'v5000',
        }
      ]);
      final p1 = ExternalImporter.previewFromText(
        ExternalImportSource.potatovn,
        sample50,
        await repo.allGames(),
        existingBySource: await repo.sourceIndex(),
      );
      final r1 = await ExternalImporter.commit(repo, p1.candidates);
      expect(r1.importedNew, 1);
      expect(r1.sessionsAdded, 0);
      expect(r1.playtimeTotalsUpdated, 1);

      final gid = (await repo.allGames()).single.id!;
      final gAfter50 = await repo.getGame(gid);
      expect(gAfter50!.totalSeconds, 50 * 3600);
      expect(await repo.sessionCountOf(gid), 0);
      expect(gAfter50.firstPlayedAt, isNull);
      expect(gAfter50.lastPlayedAt, isNull);
      expect(await repo.allActivePlayDates(), isEmpty);

      // 2) 重复导入相同 50 小时：严格不变
      final p2 = ExternalImporter.previewFromText(
        ExternalImportSource.potatovn,
        sample50,
        await repo.allGames(),
        existingBySource: await repo.sourceIndex(),
      );
      final r2 = await ExternalImporter.commit(repo, p2.candidates);
      expect(r2.playtimeTotalsUpdated, 0);
      expect((await repo.getGame(gid))!.totalSeconds, 50 * 3600);

      // 3) 同一来源涨到 51 小时：只多 1 小时，仍不虚构日历热力
      final sample51 = jsonEncode([
        {
          'id': 'pv-100',
          'Name': 'LongNovel',
          'TotalPlayTime': 51 * 60,
          'vndbId': 'v5000',
        }
      ]);
      final p3 = ExternalImporter.previewFromText(
        ExternalImportSource.potatovn,
        sample51,
        await repo.allGames(),
        existingBySource: await repo.sourceIndex(),
      );
      final r3 = await ExternalImporter.commit(repo, p3.candidates);
      expect(r3.playtimeTotalsUpdated, 1);
      expect((await repo.getGame(gid))!.totalSeconds, 51 * 3600);
      expect(await repo.allActivePlayDates(), isEmpty);

      // 4) 本机额外真实游玩 2 小时会话 -> 总计 53h；外部再涨到 52h -> 总计 54h，本机真实会话与日报完整保留
      final localStart = DateTime(2026, 6, 10, 20, 0);
      await repo.addSession(GameSession(
        gameId: gid,
        start: localStart,
        end: localStart.add(const Duration(hours: 2)),
        seconds: 2 * 3600,
        sessionUid: 'local-real-sess-1',
      ));
      expect((await repo.getGame(gid))!.totalSeconds, 53 * 3600);
      expect(await repo.allActivePlayDates(), ['2026-06-10']);

      final sample52 = jsonEncode([
        {
          'id': 'pv-100',
          'Name': 'LongNovel',
          'TotalPlayTime': 52 * 60,
          'vndbId': 'v5000',
        }
      ]);
      final p4 = ExternalImporter.previewFromText(
        ExternalImportSource.potatovn,
        sample52,
        await repo.allGames(),
        existingBySource: await repo.sourceIndex(),
      );
      final r4 = await ExternalImporter.commit(repo, p4.candidates);
      expect(r4.playtimeTotalsUpdated, 1);
      expect((await repo.getGame(gid))!.totalSeconds, 54 * 3600);
      expect(await repo.sessionCountOf(gid), 1);
      expect(await repo.allActivePlayDates(), ['2026-06-10']);

      // 5) 来源总值下降（52h -> 40h）：保守保留原值不删减
      final sample40 = jsonEncode([
        {
          'id': 'pv-100',
          'Name': 'LongNovel',
          'TotalPlayTime': 40 * 60,
          'vndbId': 'v5000',
        }
      ]);
      final p5 = ExternalImporter.previewFromText(
        ExternalImportSource.potatovn,
        sample40,
        await repo.allGames(),
        existingBySource: await repo.sourceIndex(),
      );
      final r5 = await ExternalImporter.commit(repo, p5.candidates);
      expect(r5.skippedDecreased, 1);
      expect(r5.notices, isNotEmpty);
      expect((await repo.getGame(gid))!.totalSeconds, 54 * 3600);

      // 6) 兼容旧版 imp_<source>_total_* 会话：不删除旧会话且不二次相加，增长只补差值
      final legacyId = await repo.insertGame(Game(name: 'LegacyImported'));
      await repo.upsertSource(
        legacyId,
        SourceRecord(gameId: legacyId, source: KisakiSources.vndb, sourceId: 'v6001'),
      );
      await repo.addSession(GameSession(
        gameId: legacyId,
        start: DateTime(2026, 1, 1, 10, 0),
        end: DateTime(2026, 1, 1, 12, 0),
        seconds: 50 * 3600,
        sessionUid: 'imp_playnite_total_legacyhash01',
        manual: true,
      ));
      final pn50 = ExternalImporter.previewFromText(
        ExternalImportSource.playnite,
        jsonEncode([
          {'Id': 'pn-6001', 'Name': 'LegacyImported', 'Playtime': 50 * 3600, 'vndbId': 'v6001'}
        ]),
        await repo.allGames(),
        existingBySource: await repo.sourceIndex(),
      );
      await ExternalImporter.commit(repo, pn50.candidates);
      expect((await repo.getGame(legacyId))!.totalSeconds, 50 * 3600);
      expect(await repo.sessionCountOf(legacyId), 1);

      final pn51 = ExternalImporter.previewFromText(
        ExternalImportSource.playnite,
        jsonEncode([
          {'Id': 'pn-6001', 'Name': 'LegacyImported', 'Playtime': 51 * 3600, 'vndbId': 'v6001'}
        ]),
        await repo.allGames(),
        existingBySource: await repo.sourceIndex(),
      );
      await ExternalImporter.commit(repo, pn51.candidates);
      expect((await repo.getGame(legacyId))!.totalSeconds, 51 * 3600);

      // 7) 缺少可靠标识的候选：保守跳过累计时长写入并提示确认
      final unreliableCandidate = ExternalImportCandidate(
        externalKey: '',
        sourceType: ExternalImportSource.potatovn.id,
        name: 'NoKeyWork',
        playtimeSeconds: 3600,
        selectedLink: await repo.getGame(gid),
      );
      final rUnreliable = await ExternalImporter.commit(
        repo,
        [unreliableCandidate],
        playtimeOnly: true,
      );
      expect(rUnreliable.skippedUnreliable, 1);
      expect(rUnreliable.notices, isNotEmpty);
      expect((await repo.getGame(gid))!.totalSeconds, 54 * 3600);
    });

    test('兼容 PotatoVN 数字枚举、Playnite 对象字段并校验 CSV 秒列坏行', () {
      final potato = ExternalImporter.previewFromText(
        ExternalImportSource.potatovn,
        jsonEncode([
          {'Name': 'PotatoEnumWork', 'PlayType': 2, 'TotalPlayTime': 30},
          {'Name': 'PotatoPlaying', 'PlayType': 1, 'TotalPlayTime': 10},
        ]),
        const [],
      );
      expect(potato.errors, isEmpty);
      expect(potato.candidates[0].playStatus, PlayStatus.played);
      expect(potato.candidates[1].playStatus, PlayStatus.playing);

      final playnite = ExternalImporter.previewFromText(
        ExternalImportSource.playnite,
        jsonEncode([
          {
            'Name': 'PlayniteObjWork',
            'Playtime': 900,
            'CompletionStatus': {'Name': 'Beaten'},
            'Developers': [
              {'Name': 'Key'},
              {'Name': 'VisualArts'}
            ],
          }
        ]),
        const [],
      );
      expect(playnite.errors, isEmpty);
      expect(playnite.candidates.single.playStatus, PlayStatus.played);
      expect(playnite.candidates.single.developer, 'Key / VisualArts');

      const badSecCsv = 'name,playtime_seconds\nGoodSec,120\nBadSec,oops\n';
      final csvRes = ExternalImporter.previewFromText(
        ExternalImportSource.csv,
        badSecCsv,
        const [],
      );
      expect(csvRes.candidates.map((c) => c.name), ['GoodSec']);
      expect(csvRes.errors, hasLength(1));
      expect(csvRes.errors.single.reason, contains('时长秒'));
    });
  });

  // 确认未使用的 settings 变量也能正常读写字段策略
  test('SettingsStore 持久化 FieldSourcePolicy', () async {
    const policy = FieldSourcePolicy({
      MetadataFields.summary: [KisakiSources.ymgal, KisakiSources.bangumi],
    });
    await settings.setFieldSourcePolicy(policy);
    final loaded = await settings.fieldSourcePolicy();
    expect(loaded.orderFor(MetadataFields.summary).first, KisakiSources.ymgal);
  });
}
