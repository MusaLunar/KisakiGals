import 'dart:convert';
import 'dart:io';

import 'package:kisakigals/core/constants.dart';
import 'package:kisakigals/core/media_paths.dart';
import 'package:kisakigals/data/db.dart';
import 'package:kisakigals/data/game_repository.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/services/character_wall_service.dart';
import 'package:kisakigals/services/export_diagnostics_service.dart';
import 'package:kisakigals/services/game_explore_service.dart';
import 'package:kisakigals/services/local_mcp_server.dart';
import 'package:kisakigals/services/rating_milestone_service.dart';
import 'package:kisakigals/services/stats_export_service.dart';
import 'package:kisakigals/services/vocabulary_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('kg_batch4_');
    MediaPaths.install(tempDir.path);
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('KG-15 多维分项评分、权重复算与可关闭里程碑', () {
    test('自定义维度权重可持久化并精确复算总分；分项存库不改写原总分', () async {
      final db = await openAppDb(p.join(tempDir.path, 'kg15.db'));
      addTearDown(db.close);
      final settings = SettingsStore(db);
      final repo = GameRepository(db);

      final customDims = [
        const RatingDimension(key: 'story', label: '剧情', weight: 2.0),
        const RatingDimension(key: 'character', label: '角色', weight: 1.0),
        const RatingDimension(key: 'music', label: '音乐', weight: 1.0),
      ];
      await RatingDimensionsStore.save(settings, customDims);
      final loadedDims = await RatingDimensionsStore.load(settings);
      expect(loadedDims.map((d) => d.key), ['story', 'character', 'music']);

      final sub = {'story': 9.5, 'character': 8.0, 'music': 8.5};
      final weighted =
          RatingDimensionsStore.computeWeightedScore(sub, loadedDims);
      // (9.5*2 + 8.0 + 8.5) / 4 = 35.5 / 4 = 8.875 -> 8.9
      expect(weighted, 8.9);

      final g = Game(
        name: 'White Album 2',
        nameCn: '白色相簿2',
        userRating: 9.2,
        subRatings: sub,
      );
      await repo.insertGame(g);
      final fetched = await repo.getGame(g.id!);
      expect(fetched!.userRating, 9.2);
      expect(fetched.subRatings['story'], 9.5);
    });

    test('本地里程碑默认关闭，首次启用只展示一次历史汇总，关闭后停止评估', () async {
      final db = await openAppDb(p.join(tempDir.path, 'kg15_ms.db'));
      addTearDown(db.close);
      final settings = SettingsStore(db);
      final games = [
        Game(
          id: 1,
          name: 'Clannad',
          playStatus: PlayStatus.played,
          totalSeconds: 40000,
          userRating: 9.5,
          userReview: '神作',
        ),
      ];

      // 默认关闭：不评估
      final off = await MilestoneEvaluator.evaluate(
        settings: settings,
        games: games,
        longestStreakDays: 4,
        clearedRoutes: 3,
        favoriteCharacterCount: 3,
      );
      expect(off.enabled, isFalse);
      expect(off.entries, isEmpty);

      // 首次启用：返回历史汇总标记
      await MilestoneEvaluator.setEnabled(settings, true);
      final first = await MilestoneEvaluator.evaluate(
        settings: settings,
        games: games,
        longestStreakDays: 4,
        clearedRoutes: 3,
        favoriteCharacterCount: 3,
      );
      expect(first.enabled, isTrue);
      expect(first.isInitialHistoricalSummary, isTrue);
      expect(first.unlockedCount, greaterThanOrEqualTo(5));

      // 第二次评估不再重复触发初始历史汇总
      final second = await MilestoneEvaluator.evaluate(
        settings: settings,
        games: games,
        longestStreakDays: 4,
        clearedRoutes: 3,
        favoriteCharacterCount: 3,
      );
      expect(second.isInitialHistoricalSummary, isFalse);

      // 关闭后立即停止评估
      await MilestoneEvaluator.setEnabled(settings, false);
      final afterOff = await MilestoneEvaluator.evaluate(
        settings: settings,
        games: games,
        longestStreakDays: 4,
        clearedRoutes: 3,
        favoriteCharacterCount: 3,
      );
      expect(afterOff.enabled, isFalse);
      expect(afterOff.entries, isEmpty);
    });
  });

  group('KG-16 本地角色收藏、系列去重、相对路径与声优/厂商回顾', () {
    test('收藏后重启（重开库）离线可查；同源角色跨系列去重；厂商回顾联动别名词表', () async {
      final dbPath = p.join(tempDir.path, 'kg16.db');
      var db = await openAppDb(dbPath);
      var repo = GameRepository(db);
      final wall = CharacterWallService(
        repo: repo,
        dataDir: tempDir.path,
        minDownloadInterval: Duration.zero,
      );

      final imgSrc = File(p.join(tempDir.path, 'characters', 'sample.png'));
      await imgSrc.parent.create(recursive: true);
      await imgSrc.writeAsBytes(const [137, 80, 78, 71]);

      const exploreChar = ExploreCharacter(
        id: 'c61234',
        name: '九条都',
        originalName: '九條都',
        role: 'main',
        roleLabel: '主角',
        voiceActors: ['沢澤砂羽'],
        imageUrl: 'https://example.invalid/miyako.png',
      );

      // 系列第1作与第2作收藏同一来源身份的角色，必须去重为 1 条
      await wall.favoriteExploreCharacter(
        exploreChar,
        gameName: '9-nine- 九次九日九重色',
        developer: 'PALETTE',
        source: 'vndb',
        sourceId: 'c61234',
        downloadImage: (_, dest) async {
          await File(dest).writeAsBytes(const [137, 80, 78, 71]);
          return dest;
        },
      );
      await wall.favoriteExploreCharacter(
        exploreChar,
        gameName: '9-nine- 天色天歌天籁音',
        developer: 'PALETTE',
        source: 'vndb',
        sourceId: 'c61234',
        downloadImage: (_, dest) async => dest,
      );

      // 模拟重启应用（关闭并重开数据库）
      await db.close();
      db = await openAppDb(dbPath);
      addTearDown(db.close);
      repo = GameRepository(db);

      final savedChars = await repo.listFavoriteCharacters();
      expect(savedChars, hasLength(1));
      expect(savedChars.first.charUid, 'vndb:c61234');
      expect(savedChars.first.voiceActors, ['沢澤砂羽']);
      // 头像已转为可迁移相对路径
      expect(p.isAbsolute(savedChars.first.imagePath), isFalse);
      expect(savedChars.first.imagePath, startsWith('characters/'));

      final cvs = CharacterWallService.voiceActorStats(savedChars);
      expect(cvs, hasLength(1));
      expect(cvs.first.name, '沢澤砂羽');

      // 厂商回顾结合 KG-13 别名合并
      final vocab = VocabularyService(enabled: true);
      final games = [
        Game(name: 'A', developer: 'ゆずソフト', userRating: 9.0, totalSeconds: 3600),
        Game(name: 'B', developer: 'Yuzusoft', userRating: 8.0, totalSeconds: 1800),
        Game(name: 'C', developer: '柚子社', userRating: 0, totalSeconds: 600),
      ];
      final devs =
          CharacterWallService.developerRetrospective(games, vocabulary: vocab);
      expect(devs, hasLength(1));
      expect(devs.first.gameCount, 3);
      expect(devs.first.ratedCount, 2);
      expect(devs.first.averageRating, closeTo(8.5, 0.01));
      expect(devs.first.totalSeconds, 6000);
    });
  });

  group('KG-09 自选统计周期、连续游玩天数与分布边界', () {
    test('空库、未评分、跨月边界与自定义日期范围统计准确', () async {
      final db = await openAppDb(p.join(tempDir.path, 'kg09.db'));
      addTearDown(db.close);
      final repo = GameRepository(db);

      // 空库边界
      expect(StatsAnalytics.computeStreaks(const []).longestStreakDays, 0);
      final emptyStats = await repo.statsRange(
        fromDate: '2026-01-01',
        toDate: '2026-12-31',
      );
      expect(emptyStats.totalSeconds, 0);
      expect(emptyStats.activeDays, 0);

      // 连续天数跨月边界：2026-01-30, 2026-01-31, 2026-02-01 (3天) + 断档 + 2026-02-10, 2026-02-11 (2天)
      final streaks = StatsAnalytics.computeStreaks(
        const ['2026-01-30', '2026-01-31', '2026-02-01', '2026-02-10', '2026-02-11'],
        now: DateTime(2026, 2, 11),
      );
      expect(streaks.longestStreakDays, 3);
      expect(streaks.currentStreakDays, 2);

      // 自定义周期边界
      final g = Game(name: 'TestVN', releaseDate: '2024-05-20', userRating: 0);
      await repo.insertGame(g);
      await repo.addSession(GameSession(
        gameId: g.id!,
        start: DateTime(2026, 3, 1, 10, 0),
        end: DateTime(2026, 3, 1, 11, 0),
        seconds: 3600,
      ));
      await repo.addSession(GameSession(
        gameId: g.id!,
        start: DateTime(2026, 4, 5, 10, 0),
        end: DateTime(2026, 4, 5, 10, 30),
        seconds: 1800,
      ));

      final marchOnly = await repo.statsRange(
        fromDate: '2026-03-01',
        toDate: '2026-03-31',
      );
      expect(marchOnly.totalSeconds, 3600);
      expect(marchOnly.sessionCount, 1);

      final dist = StatsAnalytics.ratingDistribution([
        g,
        Game(name: 'High', userRating: 9.2, releaseDate: '2024-09-01'),
      ]);
      expect(dist.unratedCount, 1);
      expect(dist.buckets.first.count, 1);

      final years = StatsAnalytics.releaseYearDistribution([
        g,
        Game(name: 'Old', releaseDate: '2018-01-01'),
      ]);
      expect(years.map((y) => y.year), [2024, 2018]);
    });
  });

  group('KG-19 首启引导判定、导出、严格脱敏诊断与本机只读 MCP', () {
    test('升级用户不弹引导；CSV 带 UTF-8 BOM；诊断包扫描零隐私泄漏', () async {
      final db = await openAppDb(p.join(tempDir.path, 'kg19.db'));
      addTearDown(db.close);
      final settings = SettingsStore(db);

      // 全新空库：展示引导
      expect(
        await OnboardingPolicy.shouldShowFirstRun(
          settings: settings,
          gameCount: 0,
        ),
        isTrue,
      );

      // 升级用户（已有作品）：不弹引导
      expect(
        await OnboardingPolicy.shouldShowFirstRun(
          settings: settings,
          gameCount: 3,
        ),
        isFalse,
      );

      // CSV 带 UTF-8 BOM 且正确转义中文/逗号/引号
      final games = [
        Game(
          id: 1,
          name: 'Sabbat of the Witch',
          nameCn: '魔女的夜宴',
          developer: 'Yuzusoft',
          userRating: 8.8,
          userReview: '宁宁很可爱，"日常"舒适',
          totalSeconds: 7200,
        ),
      ];
      final csv = LibraryDataExporter.exportCsv(games);
      expect(csv.startsWith('\uFEFF'), isTrue);
      expect(csv, contains('魔女的夜宴'));
      expect(csv, contains('""日常""'));

      final jsonStr = LibraryDataExporter.exportJson(games);
      expect(jsonDecode(jsonStr)['count'], 1);
      final md = LibraryDataExporter.exportMarkdown(games);
      expect(md, contains('| 魔女的夜宴 |'));

      // 脱敏诊断包：植入模拟凭据、完整路径、邮箱与带密码 URL，核验全部剔除
      final diag = DiagnosticsSanitizer.buildSanitizedDiagnostics(
        gameCount: 1,
        sessionCount: 2,
        rawSettings: {
          'ai.api_key': 'sk-secret1234567890abcdef',
          'dav.password': 'MySuperSecretPass!',
          'data.dir': r'C:\Users\Alice\Games\KisakiGals',
          'user.email': 'alice@example.com',
          'misc.note':
              r'Saved at D:\Private\Save and contacted bob@test.org with https://u:p@dav.example.com/x',
        },
        connectedPlatforms: const ['vndb', 'bgm'],
        installedPluginIds: const ['locale-emulator'],
      );
      expect(diag, isNot(contains('sk-secret')));
      expect(diag, isNot(contains('MySuperSecretPass')));
      expect(diag, isNot(contains(r'C:\Users\Alice')));
      expect(diag, isNot(contains(r'D:\Private\Save')));
      expect(diag, isNot(contains('alice@example.com')));
      expect(diag, isNot(contains('bob@test.org')));
      expect(DiagnosticsSanitizer.scanForLeaks(diag), isEmpty);
    });

    test('脱敏诊断覆盖真实 settings 敏感键、嵌套 JSON、正斜杠与含空格本机路径', () {
      final diag = DiagnosticsSanitizer.buildSanitizedDiagnostics(
        gameCount: 2,
        sessionCount: 4,
        rawSettings: {
          'theme.mode': 'dark',
          'library.roots': jsonEncode([r'D:\My Games\Gal', 'E:/Private Games/VN']),
          'import.roots': jsonEncode([
            {'path': r'C:\Program Files\My Secret\Sub', 'automatic': true}
          ]),
          'archive.game_1': jsonEncode({
            'archivePath': r'E:\Archives\My Secret_1.zip',
            'originalDir': r'D:\My Games\My Secret',
          }),
          'game.launch_profile_1': jsonEncode({
            'launchArgs': '--lang=jp',
            'helperTools': [r'C:\Program Files\Textractor\Textractor.exe'],
          }),
          'dav.history': jsonEncode([
            {'endpointHost': 'private-nas.local:8443', 'summary': 'ok'}
          ]),
          'device.id': '11112222-3333-4444-5555-666677778888',
          'custom.blob': jsonEncode({
            'note': 'path is E:/SlashFolder/Title and normal',
            'rawDir': r'C:\Program Files\Space Path\app.exe',
          }),
        },
        connectedPlatforms: const ['vndb'],
        installedPluginIds: const [],
      );
      expect(diag, contains('"theme.mode": "dark"'));
      expect(diag, isNot(contains('My Games')));
      expect(diag, isNot(contains('Private Games')));
      expect(diag, isNot(contains('My Secret')));
      expect(diag, isNot(contains('Textractor')));
      expect(diag, isNot(contains('private-nas.local')));
      expect(diag, isNot(contains('11112222-3333')));
      expect(diag, isNot(contains('SlashFolder')));
      expect(diag, isNot(contains('Space Path')));
      expect(DiagnosticsSanitizer.scanForLeaks(diag), isEmpty);
    });

    test('本机只读 MCP 严格绑定 127.0.0.1、强制 Bearer 鉴权且拒绝未知/写入调用', () async {
      final db = await openAppDb(p.join(tempDir.path, 'kg19_mcp.db'));
      addTearDown(db.close);
      final repo = GameRepository(db);
      await repo.insertGame(Game(
        name: 'Summer Pockets',
        nameCn: '夏日口袋',
        developer: 'Key',
        exePath: r'D:\SecretFolder\SummerPockets.exe',
        userRating: 9.4,
      ));

      final server = LocalReadOnlyMcpServer(repo: repo);
      final token = LocalReadOnlyMcpServer.generateToken();
      await server.start(port: 0, token: token);
      addTearDown(server.stop);

      expect(server.endpoint, startsWith('http://127.0.0.1:'));

      final client = HttpClient();
      addTearDown(client.close);

      // 1. 无令牌请求 -> 401
      final reqNoAuth = await client.postUrl(Uri.parse(server.endpoint));
      reqNoAuth.write(jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'}));
      final respNoAuth = await reqNoAuth.close();
      expect(respNoAuth.statusCode, HttpStatus.unauthorized);
      await respNoAuth.drain<void>();

      // 2. 携带合法 Bearer 令牌调用只读 list_games -> 返回作品且不含 exePath
      final reqList = await client.postUrl(Uri.parse(server.endpoint));
      reqList.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      reqList.write(jsonEncode({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {'name': 'list_games', 'arguments': {'limit': 10}},
      }));
      final respList = await reqList.close();
      expect(respList.statusCode, HttpStatus.ok);
      final listBody = await utf8.decoder.bind(respList).join();
      expect(listBody, contains('夏日口袋'));
      expect(listBody, isNot(contains('SecretFolder')));

      // 3. 写入或未授权工具名 -> 拒绝（JSON-RPC -32601）
      final reqWrite = await client.postUrl(Uri.parse(server.endpoint));
      reqWrite.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      reqWrite.write(jsonEncode({
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {'name': 'delete_game', 'arguments': {'id': 1}},
      }));
      final respWrite = await reqWrite.close();
      final writeBody = jsonDecode(await utf8.decoder.bind(respWrite).join())
          as Map<String, dynamic>;
      expect((writeBody['error'] as Map)['code'], -32601);
    });
  });
}
