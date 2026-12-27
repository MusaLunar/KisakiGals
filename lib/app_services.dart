/// 应用服务单例：初始化目录/数据库/存储/刮削/监控/插件。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'core/paths.dart';
import 'data/db.dart';
import 'data/game_repository.dart';
import 'data/metadata_cache.dart';
import 'data/settings_store.dart';
import 'scraping/metadata_fetcher.dart';
import 'scraping/tag_translator.dart';
import 'services/auto_backup_scheduler.dart';
import 'services/autostart.dart';

import 'scraping/cover_candidates.dart';
import 'services/device.dart';
import 'services/folder_import.dart';
import 'services/webdav_sync.dart';
import 'services/ai_service.dart';
import 'services/character_wall_service.dart';
import 'services/gamepad_mapper_service.dart';
import 'services/local_mcp_server.dart';
import 'services/magpie_service.dart';
import 'services/playtime_tracker.dart';
import 'services/plugin_system.dart';
import 'services/vocabulary_service.dart';
import 'ui/fluent/fluent_notices.dart';

/// 修复历史版本的数据库路径双层嵌套：
/// 旧版把文件路径再拼一层，得到 `<root>/kisakigals.db/kisakigals.db`。
/// 若发现该目录，则把其中的库文件（含 WAL）上移到正确位置并删除目录。
/// 先复制到临时名，全部成功后才删除目录，任何一步失败都保留原状。
Future<void> _flattenLegacyDbDir(String dbFile) async {
  final legacyDir = Directory(dbFile);
  if (!legacyDir.existsSync()) return;
  final inner = '$dbFile/kisakigals.db';
  if (!File(inner).existsSync()) {
    legacyDir.deleteSync(recursive: true);
    return;
  }
  final staged = <String, String>{};
  try {
    staged[inner] = '$dbFile.migrating';
    File(inner).copySync('$dbFile.migrating');
    for (final suffix in ['-wal', '-shm']) {
      final f = File('$inner$suffix');
      if (f.existsSync()) {
        staged['$inner$suffix'] = '$dbFile$suffix';
        f.copySync('$dbFile$suffix');
      }
    }
    legacyDir.deleteSync(recursive: true);
    File('$dbFile.migrating').renameSync(dbFile);
  } catch (_) {
    // 失败回滚：移除已落地的副本，目录保持原样
    for (final target in staged.values) {
      final f = File(target);
      if (f.existsSync()) f.deleteSync();
    }
    return;
  }
}

/// 最近一次启动时的重定位结果（UI 提示用）。
RelocateResult? lastRelocateResult;

/// 启动时修复的封面/背景路径条数（UI 提示用）。
int lastMediaRepairCount = 0;

/// 启动时自动补回的封面数量（UI 提示用）。
int lastCoverRefetch = 0;

/// 启动时崩溃恢复结算的未闭合会话条数（UI 提示用）。
int lastRecoveredSessions = 0;

/// 背景补齐：对本地封面缺失的游戏，按平台记录的封面 URL 重新下载。
/// 返回补回的封面数量；全程静默，失败不影响启动。
Future<int> _refetchMissingCovers(AppServices s) async {
  var fixed = 0;
  await for (final game in s.repo.missingCoverSources()) {
    if (!s.ready) break;
    final candidates = game.sources
        .map((source) => CoverCandidates.extractCoverUrl(source.raw))
        .where((url) => url.isNotEmpty)
        .take(3);
    for (final url in candidates) {
      final saved = await s.fetcher.downloadImage(url, 'game_${game.id}');
      if (saved.isNotEmpty) {
        if (await s.repo.replaceMissingCover(game.id, game.path, saved)) {
          fixed++;
        }
        break;
      }
    }
  }
  return fixed;
}

class AppServices {
  static AppServices? _i;
  static AppServices get I => _i!;

  late AppPaths paths;
  late Database db;
  late GameRepository repo;
  late SettingsStore settings;
  late AccountStore accounts;
  late MetadataFetcher fetcher;
  late PlaytimeTracker tracker;
  late PluginManager plugins;
  late MagpieUpscalerService magpie;
  late AutostartService autostart;
  late AiService ai;
  late PathRelocator relocator;
  late FolderImporter importer;
  late DavSync dav;
  late AutoBackupScheduler autoBackup;
  late VocabularyService vocabulary;
  late CharacterWallService characterWall;
  late LocalReadOnlyMcpServer mcpServer;
  late GamepadAdaptationCoordinator gamepad;
  PluginContext? pluginContext;

  bool get ready => _ready;
  bool _ready = false;

  AppServices._();

  static Future<AppServices> init() async {
    if (_i?._ready == true) return _i!;
    // SQLite FFI 初始化（Windows 桌面必需）
    sqfliteFfiInit();

    final s = AppServices._();
    s.paths = await AppPaths.init();
    await _flattenLegacyDbDir(s.paths.dbFile);
    s.db = await openAppDb(s.paths.dbFile);
    s.settings = SettingsStore(s.db);

    // 用户自定义数据目录（影响 covers/cache/backups 位置）
    final customDir = await s.settings.getString(SettingsStore.kDataDir, '');
    if (customDir.isNotEmpty && Directory(customDir).existsSync()) {
      final targetDb = p.join(customDir, 'kisakigals.db');
      final currentRoot = p.normalize(s.paths.root);
      final targetRoot = p.normalize(customDir);
      if (targetRoot != currentRoot) {
        // 数据库也一并迁移，避免「库在一处、封面缓存在另一处」
        if (!File(targetDb).existsSync() && File(s.paths.dbFile).existsSync()) {
          try {
            await s.db.close(); // 关闭前 sqflite 会把 WAL 合并回主库
            File(s.paths.dbFile).copySync(targetDb);
            for (final suffix in ['-wal', '-shm']) {
              final src = File('${s.paths.dbFile}$suffix');
              if (src.existsSync()) src.copySync('$targetDb$suffix');
            }
            // 旧库改名留档，避免下次启动又被当作主库
            File(s.paths.dbFile).renameSync('${s.paths.dbFile}.moved');
          } catch (_) {
            // 迁移失败则继续使用原位置
          }
        }
        s.paths = await AppPaths.init(customRoot: customDir);
        s.db = await openAppDb(s.paths.dbFile);
        s.settings = SettingsStore(s.db);
      }
    }
    s.repo = GameRepository(s.db);
    // 启动时幂等恢复异常退出残留的未闭合游玩会话
    try {
      final recovered = await s.repo.recoverAllUnclosedSessions();
      if (recovered.count > 0) {
        lastRecoveredSessions = recovered.count;
      }
    } catch (_) {}
    s.accounts = AccountStore(s.db);
    s.tracker = PlaytimeTracker();
    s.tracker.onPersistCheckpoint =
        (cp) => s.repo.upsertActiveSessionCheckpoint(cp);
    s.tracker.onDiscardCheckpoint =
        (uid) => s.repo.deleteUnclosedSessionByUid(uid);

    Future<void> loadTranslations() async {
      try {
        final raw =
            await rootBundle.loadString('assets/data/vndb_tags_zh_cn.json');
        TagTranslator.init(Map<String, dynamic>.from(jsonDecode(raw) as Map));
      } catch (_) {}
    }

    // 元数据刮削
    s.fetcher = MetadataFetcher(
        cache: MetadataCache(s.paths.cache), coversDir: s.paths.covers);
    Future<void> initFetcher() async {
      final tokens =
          await s.accounts.tokens(const ['vndb', 'bgm', 'hikarinagi', 'kun']);
      await s.fetcher.init(tokens: tokens);
    }

    // 插件系统（无强制内置插件；支持从插件市场或本地 .zip 包按需安装）
    s.plugins = PluginManager(s.settings, s.paths.plugins);
    final ctx = PluginContext(
      s.settings,
      s.paths.root,
      s.tracker.onSessionEnd,
      onNotify: (msg, {bool error = false}) => showNotice(msg, error: error),
    );
    s.pluginContext = ctx;
    await Future.wait([
      loadTranslations(),
      initFetcher(),
      s.plugins.loadInstalled(ctx),
    ]);

    // Magpie 无头超分宿主服务与时长追踪器协同绑定
    s.magpie = MagpieUpscalerService(
      s.plugins,
      tempRootDir: s.paths.cache,
    );
    s.tracker.extraForegroundPid = () => s.magpie.activeHostPid;
    s.tracker.onCaptureUpscaledScreenshot =
        (outPath) => s.magpie.captureUpscaledScreenshot(outPath);
    s.tracker.getMagpieHotkey = () => s.magpie.currentHotkey();
    s.tracker.onToggleMagpieHotkey =
        () => unawaited(s.magpie.toggleScalingForActiveGame());
    s.gamepad = GamepadAdaptationCoordinator();
    s.tracker.onSessionStopping = () {
      s.gamepad.disableImmediately();
      unawaited(s.magpie.detachSession());
    };

    // 设备识别与路径重定位（换机/换盘导入数据库后自动找回游戏目录）
    s.relocator = PathRelocator(s.settings, s.repo);
    s.importer =
        FolderImporter(s.repo, s.settings, s.relocator, fetcher: s.fetcher);
    await s.importer.start();
    s.dav = DavSync(s.settings, s.paths.root,
        playing: () => s.tracker.trackedGameId != null || s.importer.busy,
        onRemoved: s.importer.ignorePaths);
    await s.dav.start();
    s.autostart = AutostartService();
    s.autoBackup = AutoBackupScheduler();
    s.vocabulary = VocabularyService();
    await s.vocabulary.load(s.settings);
    s.characterWall = CharacterWallService(repo: s.repo, dataDir: s.paths.root);
    s.mcpServer = LocalReadOnlyMcpServer(repo: s.repo);
    // 可选本机只读 MCP：默认关闭，仅当用户在设置中主动开启后才在 127.0.0.1 监听
    try {
      if (await s.settings
          .getBool(LocalReadOnlyMcpServer.kEnabled, def: false)) {
        final port = await s.settings.getInt(
          LocalReadOnlyMcpServer.kPort,
          LocalReadOnlyMcpServer.kDefaultPort,
        );
        var token =
            await s.settings.getString(LocalReadOnlyMcpServer.kToken, '');
        if (token.trim().length < 16) {
          token = LocalReadOnlyMcpServer.generateToken();
          await s.settings.setString(LocalReadOnlyMcpServer.kToken, token);
        }
        await s.mcpServer.start(port: port, token: token);
      }
    } catch (_) {}
    s.ai = AiService(proxy: s.fetcher.proxy);

    s._ready = true;
    _i = s;

    // 耗时 I/O 与网络维护任务（路径修复、缺失封面补抓、跨盘重定位、每日备份）
    // 移至首帧渲染后异步执行，避免阻塞主窗口首屏启动。
    unawaited(Future<void>.delayed(
      const Duration(milliseconds: 600),
      () => _runPostInitMaintenance(s),
    ));

    return s;
  }

  static Future<void> _runPostInitMaintenance(AppServices s) async {
    if (!s._ready) return;

    // 1. 修复历史遗留的封面/背景绝对路径（换设备迁移后按文件名找回）
    try {
      final fixed = await s.paths.repairLegacyMediaPaths(s.db);
      if (fixed > 0) lastMediaRepairCount = fixed;
    } catch (_) {}

    // 2. 启动时尝试重定位缺失的游戏路径（失败静默）
    try {
      final r = await s.relocator.relocateMissing(
          monitored: [for (final f in s.importer.folders) f.path]);
      lastRelocateResult = r;
    } catch (_) {}

    // 3. 自动备份（每日一次，可在设置-数据中关闭）
    try {
      if (await s.settings.getBool(SettingsStore.kAutoBackup, def: true)) {
        final svc =
            BackupService(dbFile: s.paths.dbFile, backupsDir: s.paths.backups);
        final files = svc.list();
        if (files.isEmpty ||
            DateTime.now()
                    .difference(files.first.statSync().modified)
                    .inHours >=
                24) {
          await svc.backup(checkpointDb: s.db);
          await svc
              .prune(await s.settings.getInt(SettingsStore.kBackupKeep, 10));
        }
      }
    } catch (_) {}

    // 4. 常驻定时备份调度
    try {
      await s.autoBackup.start();
    } catch (_) {}

    // 5. 补齐缺失的本地封面（后台静默下载）
    try {
      lastCoverRefetch = await _refetchMissingCovers(s);
    } catch (_) {}
  }

  Future<void> dispose() async {
    _ready = false;
    importer.dispose();
    dav.dispose();
    await mcpServer.stop();
    gamepad.disableImmediately();
    tracker.stopTracking(saveSession: true);
    await magpie.dispose();
    fetcher.dispose();
    await db.close();
  }
}
