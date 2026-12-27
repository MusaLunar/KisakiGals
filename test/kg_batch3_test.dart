import 'dart:ffi';
import 'dart:io';

import 'package:kisakigals/core/constants.dart';
import 'package:kisakigals/core/media_paths.dart';
import 'package:kisakigals/data/db.dart';
import 'package:kisakigals/data/game_repository.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/services/deep_link_service.dart';
import 'package:kisakigals/services/game_launcher.dart';
import 'package:kisakigals/services/idle_audio_service.dart';
import 'package:kisakigals/services/launch_profile_store.dart';
import 'package:kisakigals/services/local_guide_scanner.dart';
import 'package:kisakigals/services/playtime_tracker.dart';
import 'package:kisakigals/services/process_monitor.dart';
import 'package:kisakigals/services/shortcut_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:test/test.dart';

class _FakeAudioController implements ProcessAudioController {
  final Map<int, bool> mutedByPid;
  _FakeAudioController(this.mutedByPid);

  @override
  bool? getProcessMute(int pid) => mutedByPid[pid];

  @override
  bool setProcessMute(int pid, bool muted) {
    if (!mutedByPid.containsKey(pid)) return false;
    mutedByPid[pid] = muted;
    return true;
  }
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
    temp = Directory.systemTemp.createTempSync('kg_batch3_');
    MediaPaths.install(temp.path);
    db = await openAppDb(p.join(temp.path, 'batch3.db'));
    repo = GameRepository(db);
    settings = SettingsStore(db);
  });

  tearDown(() async {
    await db.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  group('KG-07 启动参数、进程选择与启动器退出后继续追踪', () {
    test('命令行参数安全拆分与每作本机启动配置持久化', () async {
      expect(
        GameLauncher.splitCommandArgs('-windowed --dir="C:\\My Games" --fast'),
        ['-windowed', '--dir=C:\\My Games', '--fast'],
      );
      const profile = GameLaunchProfile(
        launchArgs: '-windowed',
        runAsAdmin: false,
        trackedProcessName: 'GameMain.exe',
        autoPlayExempt: true,
      );
      await LaunchProfileStore.save(settings, 42, profile);
      final loaded = await LaunchProfileStore.load(settings, 42);
      expect(loaded.launchArgs, '-windowed');
      expect(loaded.trackedProcessName, 'GameMain.exe');
      expect(loaded.autoPlayExempt, isTrue);
    });

    test('启动器退出后继续追踪所选主进程，停止计时不杀游戏进程', () {
      var procs = [
        const ProcInfo(101, 0, 'launcher.exe'),
        const ProcInfo(202, 101, 'gamemain.exe'),
      ];
      final tracker = PlaytimeTracker()
        ..enumerateProcessesFn = (() => procs)
        ..foregroundPidFn = (() => 202);
      addTearDown(tracker.dispose);

      tracker.startTracking(
        gameId: 1,
        exePath: r'C:\Game\Launcher.exe',
        directory: '',
        mode: TimeTrackingMode.foreground,
        preferredProcessName: 'GameMain.exe',
      );
      tracker.tickForTest();
      expect(tracker.liveSeconds, 2);

      // 模拟启动器退出，只剩 GameMain.exe 仍在运行
      procs = [const ProcInfo(202, 0, 'gamemain.exe')];
      tracker.tickForTest();
      tracker.tickForTest();
      expect(tracker.tracking, isTrue);
      expect(tracker.liveSeconds, 6);

      // 停止计时只结束会话追踪，不调用进程终止
      tracker.stopTracking(saveSession: true);
      expect(tracker.tracking, isFalse);
    });
  });

  group('KG-02 空闲暂停计时、自动播放豁免与切后台按进程静音恢复', () {
    test('模拟空闲与恢复计时符合设定；自动播放豁免时不暂停', () {
      var idleSec = 0;
      final tracker = PlaytimeTracker()
        ..enumerateProcessesFn = (() => [const ProcInfo(301, 0, 'vn.exe')])
        ..foregroundPidFn = (() => 301)
        ..idleSecondsFn = (() => idleSec);
      addTearDown(tracker.dispose);

      tracker.startTracking(
        gameId: 2,
        exePath: r'C:\Game\vn.exe',
        directory: '',
        mode: TimeTrackingMode.foreground,
        idlePauseEnabled: true,
        idleThresholdSeconds: 60,
      );
      tracker.tickForTest(); // idle 0 -> +2s
      expect(tracker.liveSeconds, 2);
      expect(tracker.isIdlePaused, isFalse);

      // 空闲 120s >= 60s -> 暂停计时
      idleSec = 120;
      tracker.tickForTest();
      expect(tracker.isIdlePaused, isTrue);
      expect(tracker.liveSeconds, 2);

      // 开启自动播放豁免 -> 即使空闲仍继续计时
      tracker.setAutoPlayExempt(true);
      tracker.tickForTest();
      expect(tracker.isIdlePaused, isFalse);
      expect(tracker.liveSeconds, 4);

      // 关闭豁免并恢复键鼠活动 -> 正常计时
      tracker.setAutoPlayExempt(false);
      idleSec = 5;
      tracker.tickForTest();
      expect(tracker.isIdlePaused, isFalse);
      expect(tracker.liveSeconds, 6);
    });

    test('切后台按进程静音，不影响其他程序，切回前台或退出追踪时精确恢复原有静音状态', () {
      final audio = _FakeAudioController({
        501: false, // 游戏主进程：原本未静音
        502: true,  // 游戏子进程：原本就被用户静音
        999: false, // 其他无关应用（如浏览器）
      });
      var fgPid = 501;
      final tracker = PlaytimeTracker()
        ..enumerateProcessesFn = (() => [
              const ProcInfo(501, 0, 'gal.exe'),
              const ProcInfo(502, 501, 'gal.exe'),
              const ProcInfo(999, 0, 'browser.exe'),
            ])
        ..foregroundPidFn = (() => fgPid)
        ..audioController = audio;
      addTearDown(tracker.dispose);

      tracker.startTracking(
        gameId: 3,
        exePath: r'C:\Game\gal.exe',
        directory: '',
        mode: TimeTrackingMode.foreground,
        backgroundMuteEnabled: true,
      );
      // 在前台：保持原状
      tracker.tickForTest();
      expect(audio.mutedByPid[501], isFalse);
      expect(audio.mutedByPid[502], isTrue);
      expect(audio.mutedByPid[999], isFalse);

      // 切到浏览器（后台）：仅静音 501，保留 502 原静音，999 不受影响
      fgPid = 999;
      tracker.tickForTest();
      expect(audio.mutedByPid[501], isTrue);
      expect(audio.mutedByPid[502], isTrue);
      expect(audio.mutedByPid[999], isFalse);
      expect(tracker.isBackgroundMuted, isTrue);

      // 切回游戏：501 恢复未静音，502 保持原本的静音
      fgPid = 501;
      tracker.tickForTest();
      expect(audio.mutedByPid[501], isFalse);
      expect(audio.mutedByPid[502], isTrue);
      expect(tracker.isBackgroundMuted, isFalse);

      // 再次切后台后直接结束追踪：退出时必须恢复 501 未静音、502 原静音
      fgPid = 999;
      tracker.tickForTest();
      expect(audio.mutedByPid[501], isTrue);
      tracker.stopTracking(saveSession: true);
      expect(audio.mutedByPid[501], isFalse);
      expect(audio.mutedByPid[502], isTrue);
      expect(audio.mutedByPid[999], isFalse);
    });
  });

  group('KG-14 快捷方式、kisakigals:// 协议与 CLI 严格校验', () {
    test('协议与命令行仅接受合法正整数作品 ID，拒绝任意命令与注入参数', () {
      expect(
        DeepLinkService.parseArgs(['kisakigals://launch/42']),
        const DeepLinkCommand(DeepLinkAction.launchGame, 42),
      );
      expect(
        DeepLinkService.parseArgs(['kisakigals://open/7']),
        const DeepLinkCommand(DeepLinkAction.openGame, 7),
      );
      expect(
        DeepLinkService.parseArgs(['--launch-game=15']),
        const DeepLinkCommand(DeepLinkAction.launchGame, 15),
      );
      // 严格拒绝非法命令、负数、0、路径、查询串与 shell 注入
      expect(DeepLinkService.parseArgs(['kisakigals://exec/cmd.exe']), isNull);
      expect(DeepLinkService.parseArgs(['kisakigals://launch/0']), isNull);
      expect(DeepLinkService.parseArgs(['kisakigals://launch/-5']), isNull);
      expect(
          DeepLinkService.parseArgs(['kisakigals://launch/1?cmd=calc']), isNull);
      expect(
          DeepLinkService.parseArgs(['--launch-game=1; calc.exe']), isNull);
    });

    test('在临时目录创建带原图标参数的 .lnk 快捷方式', () async {
      final fakeExe = File(p.join(temp.path, 'MyGal.exe'))
        ..writeAsBytesSync([0, 1, 2]);
      final lnk = await ShortcutService.createDesktopShortcut(
        Game(id: 9, name: '千恋:万花*', exePath: fakeExe.path),
        outputDir: temp.path,
        appExePath: fakeExe.path,
      );
      expect(File(lnk).existsSync(), isTrue);
      expect(p.basename(lnk), '千恋_万花_.lnk');
    });
  });

  group('KG-10 路线章节进度、进度历史、防剧透与本地攻略发现', () {
    test('更新两次进度后可回看完整历史；目录中有攻略才被扫描列出', () async {
      final gid = await repo.insertGame(Game(name: 'RouteVN'));
      final r = await repo.upsertRoute(GameRoute(
        gameId: gid,
        title: '芳乃线',
        chapter: '第 1 章',
        status: 'playing',
        progressPercent: 30,
        isSpoiler: false,
        note: '刚进分歧',
      ));
      r.chapter = '第 5 章';
      r.progressPercent = 100;
      r.status = 'cleared';
      r.isSpoiler = true;
      r.note = '剧透：最后真结局伏笔回收';
      await repo.upsertRoute(r);

      final routes = await repo.routesOf(gid);
      expect(routes.single.progressPercent, 100);
      expect(routes.single.isSpoiler, isTrue);

      final history = await repo.progressHistoryOf(gid);
      expect(history, hasLength(2));
      expect(history.first.progressPercent, 100);
      expect(history.first.isSpoiler, isTrue);
      expect(history.last.progressPercent, 30);

      // 无攻略目录返回空；有攻略与说明文档时准确分类且不执行
      final emptyDir = Directory(p.join(temp.path, 'no_guides'))..createSync();
      expect(await LocalGuideScanner.scan(emptyDir.path), isEmpty);

      final guideDir = Directory(p.join(temp.path, 'with_guides'))..createSync();
      File(p.join(guideDir.path, '全结局攻略.txt')).writeAsStringSync('guide');
      File(p.join(guideDir.path, 'README.md')).writeAsStringSync('readme');
      File(p.join(guideDir.path, 'game.exe')).writeAsBytesSync([1, 2]);
      final found = await LocalGuideScanner.scan(guideDir.path);
      expect(found.map((f) => f.category), ['攻略', '说明']);
      expect(found.any((f) => f.name.endsWith('.exe')), isFalse);
    });
  });
}
