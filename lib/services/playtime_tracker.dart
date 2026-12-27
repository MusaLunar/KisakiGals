/// 游玩会话跟踪：轮询进程表 + 前台窗口判定，产出会话。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../app_services.dart';
import '../core/constants.dart';
import '../data/models.dart';
import '../data/settings_store.dart';
import 'idle_audio_service.dart';
import 'process_monitor.dart';
import 'save_write_watcher.dart';
import 'window_capture.dart';

class PlaytimeTracker {
  Timer? _timer;
  Timer? _hotkeyTimer;
  Timer? _topmostBurstTimer;
  final _controller = StreamController<PlaySessionEnd>.broadcast();
  final _captureController = StreamController<PlayPathCaptureEvent>.broadcast();

  /// 可注入的 Win32 取消置顶、进程枚举、前台 PID、空闲秒数与按进程静音钩子。
  ({int matchedWindows, int clearedWindows}) Function(Set<int> pids)?
      onClearTopmost;
  List<ProcInfo> Function()? enumerateProcessesFn;
  int Function()? foregroundPidFn;
  int Function()? idleSecondsFn;
  ProcessAudioController? audioController;

  /// Magpie 无头超分协同钩子：
  /// - [extraForegroundPid] 返回超分全屏层 PID，使其计入前台时长且允许 F12 截图；
  /// - [onCaptureUpscaledScreenshot] 优先截取超分高清 PNG，返回 null 时自动回退原窗口抓取；
  /// - [getMagpieHotkey] / [onToggleMagpieHotkey] 负责会话内全局热键开关超分；
  /// - [onSessionStopping] 在会话结束/停止计时时优雅关闭超分进程。
  int? Function()? extraForegroundPid;
  Future<String?> Function(String outputPath)? onCaptureUpscaledScreenshot;
  String Function()? getMagpieHotkey;
  bool Function(String chord)? isHotkeyChordDownFn;
  void Function()? onToggleMagpieHotkey;
  void Function()? onSessionStopping;

  /// 未结束会话定时持久化钩子（崩溃恢复基础，可注入测试）。
  Future<void> Function(GameSession checkpoint)? onPersistCheckpoint;
  Future<void> Function(String sessionUid)? onDiscardCheckpoint;
  Duration checkpointInterval = const Duration(seconds: 30);

  /// 会话结束事件流。
  Stream<PlaySessionEnd> get onSessionEnd => _controller.stream;

  /// 游玩路径截图采集结果事件流。
  Stream<PlayPathCaptureEvent> get onScreenshotCaptured =>
      _captureController.stream;

  String _captureHotkeyName = 'F12';
  bool _hotkeyWasDown = false;
  bool _magpieHotkeyWasDown = false;
  bool _capturingShot = false;
  DateTime? _lastShotAt;
  DateTime? _lastMagpieToggleAt;

  bool _disableTopmost = false;
  bool _keepDisableTopmost = false;
  bool _oneShotTopmostDone = false;
  int _oneShotWindowSeenPasses = 0;
  int _topmostBurstTicks = 0;

  /// 存档写入监视：游戏运行期间「往哪些目录写过文件」是识别存档目录的最强
  /// 证据，因此在会话的开始/结束处跟着启停（UI 从 SaveWriteWatcher.lastHits 读）。
  final SaveWriteWatcher saveWatcher = SaveWriteWatcher();

  int? _gameId;
  String _exeName = '';
  String _preferredProcessName = '';
  Set<String> _watchNames = {};
  Set<int> _lastMatchedPids = {};
  int _trackingEpoch = 0;
  TimeTrackingMode _mode = TimeTrackingMode.foreground;

  // KG-02：离开暂停计时 & 切后台按进程静音
  bool _idlePauseEnabled = false;
  int _idleThresholdSeconds = 300;
  bool _autoPlayExempt = false;
  bool _isIdlePaused = false;
  bool _backgroundMuteEnabled = false;
  BackgroundMuteCoordinator? _muteCoordinator;

  DateTime? _startedAt;
  DateTime? _lastCheckpointAt;
  String _sessionUid = '';
  int _countedSeconds = 0;
  int _lastCheckpointSeconds = 0;
  bool _checkpointWritten = false;
  int _misses = 0; // 连续未见游戏进程的次数
  bool _sawProcess = false;

  /// 是否正在跟踪。
  bool get tracking => _gameId != null;

  int? get trackedGameId => _gameId;

  String get activeSessionUid => _sessionUid;

  DateTime? get activeStartedAt => _startedAt;

  bool get isIdlePaused => _isIdlePaused;

  bool get isBackgroundMuted =>
      _muteCoordinator?.isMutedByCoordinator ?? false;

  String get preferredProcessName => _preferredProcessName;

  /// 运行中动态切换追踪的进程名（例如启动器退出后追踪真正游戏主进程，KG-07）。
  void setPreferredProcessName(String processExeName) {
    final clean = processExeName.trim().toLowerCase();
    _preferredProcessName = clean;
    if (clean.isNotEmpty) {
      _watchNames.add(clean);
    }
  }

  /// 运行中切换自动播放豁免空闲暂停（KG-02）。
  void setAutoPlayExempt(bool exempt) {
    _autoPlayExempt = exempt;
    if (exempt) _isIdlePaused = false;
  }

  /// 最近一次轮询命中该游戏的进程 PID 集合。
  Set<int> get lastMatchedPids => Set.unmodifiable(_lastMatchedPids);

  /// 实时查询或返回当前跟踪游戏对应的进程 PID 集合。
  Set<int> currentMatchedPids() => _matchedPidsNow();

  /// 运行时更新全局截图热键配置（设置页修改时立即生效）。
  void reloadCaptureHotkey(String hotkeyName) {
    _captureHotkeyName = hotkeyName;
    _syncHotkeyTimer();
  }

  /// 在插件热键设置变更或插件启用状态变化时同步热键轮询器。
  void syncHotkeys() => _syncHotkeyTimer();

  void _syncHotkeyTimer() {
    _hotkeyTimer?.cancel();
    _hotkeyTimer = null;
    _hotkeyWasDown = false;
    _magpieHotkeyWasDown = false;
    final hasCaptureHotkey = _captureHotkeyName != 'disabled';
    final hasMagpieHotkey = (getMagpieHotkey?.call() ?? '').trim().isNotEmpty;
    if (_gameId == null ||
        !Platform.isWindows ||
        (!hasCaptureHotkey && !hasMagpieHotkey)) {
      return;
    }
    _hotkeyTimer = Timer.periodic(
      const Duration(milliseconds: 150),
      (_) => _pollCaptureHotkey(),
    );
  }

  Future<void> _loadHotkeySetting() async {
    try {
      final saved = await AppServices.I.settings.getString(
        SettingsStore.kScreenshotHotkey,
        'F12',
      );
      if (_captureHotkeyName != saved) {
        _captureHotkeyName = saved;
        _syncHotkeyTimer();
      }
    } catch (_) {}
  }

  List<ProcInfo> _enumerateProcesses() =>
      (enumerateProcessesFn ?? enumerateProcesses)();

  int _foregroundPid() => (foregroundPidFn ?? foregroundPid)();

  ({int matchedWindows, int clearedWindows}) _clearTopmost(Set<int> pids) =>
      (onClearTopmost ?? WindowCaptureService.clearTopmostForPids)(pids);

  /// 运行时更新「取消置顶持续守护」全局设置（设置页修改时立即生效）。
  void reloadKeepDisableTopmost(bool keepGuard) {
    _keepDisableTopmost = keepGuard;
    if (keepGuard && _disableTopmost) {
      _oneShotTopmostDone = false;
    }
  }

  /// 游戏正在运行时切换「取消游戏置顶」开关，立即更新会话策略并在开启时马上执行一次取消置顶。
  ({int matchedWindows, int clearedWindows}) updateDisableTopmostForActiveGame(
    int gameId, {
    required bool enabled,
    required bool keepGuard,
  }) {
    if (_gameId != gameId) {
      return (matchedWindows: 0, clearedWindows: 0);
    }
    _disableTopmost = enabled;
    _keepDisableTopmost = keepGuard;
    _oneShotTopmostDone = false;
    _oneShotWindowSeenPasses = 0;
    if (!enabled) {
      _topmostBurstTimer?.cancel();
      _topmostBurstTimer = null;
      return (matchedWindows: 0, clearedWindows: 0);
    }
    final pids = _matchedPidsNow();
    final res = pids.isEmpty
        ? (matchedWindows: 0, clearedWindows: 0)
        : _clearTopmost(pids);
    if (!keepGuard && res.matchedWindows > 0) {
      _oneShotTopmostDone = true;
    } else if (pids.isEmpty || res.matchedWindows == 0) {
      _startTopmostBurst();
    }
    return res;
  }

  /// 立即复核当前跟踪的游戏进程是否仍在后台存活。
  /// 若已捕获过进程但此时进程已全部退出，则立即结算结束跟踪并返回 false，
  /// 避免在 3 秒轮询宽限期内误拦用户的新启动操作。
  bool refreshAndCheckActive() {
    if (_gameId == null) return false;
    final procs = _enumerateProcesses();
    final matched = <int>{};
    for (final p in procs) {
      if (_watchNames.contains(p.exeFile.toLowerCase())) {
        matched.add(p.pid);
      }
    }
    if (matched.isNotEmpty) {
      _lastMatchedPids = matched;
      _sawProcess = true;
      _misses = 0;
      return true;
    }
    _lastMatchedPids = {};
    if (_sawProcess) {
      stopTracking(saveSession: true);
      return false;
    }
    // 刚启动尚未在进程表出现时，10 秒内视为仍在启动中
    if (_startedAt != null &&
        DateTime.now().difference(_startedAt!).inSeconds <= 10) {
      return true;
    }
    stopTracking(saveSession: _countedSeconds > 0);
    return false;
  }

  /// 开始跟踪一个游戏（先启动 exe，再调用）。
  void startTracking({
    required int gameId,
    required String exePath,
    required String directory,
    required TimeTrackingMode mode,
    bool disableTopmost = false,
    bool keepDisableTopmost = false,
    String preferredProcessName = '',
    bool idlePauseEnabled = false,
    int idleThresholdSeconds = 300,
    bool autoPlayExempt = false,
    bool backgroundMuteEnabled = false,
  }) {
    stopTracking(saveSession: true);
    _trackingEpoch++;
    final epoch = _trackingEpoch;
    _gameId = gameId;
    _mode = mode;
    _disableTopmost = disableTopmost;
    _keepDisableTopmost = keepDisableTopmost;
    _preferredProcessName = preferredProcessName.trim().toLowerCase();
    _idlePauseEnabled = idlePauseEnabled;
    _idleThresholdSeconds = idleThresholdSeconds.clamp(1, 7200);
    _autoPlayExempt = autoPlayExempt;
    _isIdlePaused = false;
    _backgroundMuteEnabled = backgroundMuteEnabled;
    _muteCoordinator = BackgroundMuteCoordinator(
      audioController ?? WindowsWasapiAudioController(),
    );
    _oneShotTopmostDone = false;
    _oneShotWindowSeenPasses = 0;
    _topmostBurstTicks = 0;
    _startedAt = DateTime.now();
    _lastCheckpointAt = _startedAt;
    _sessionUid =
        's_${_startedAt!.microsecondsSinceEpoch}_${Random().nextInt(1 << 24).toRadixString(16)}';
    _countedSeconds = 0;
    _lastCheckpointSeconds = 0;
    _checkpointWritten = false;
    _misses = 0;
    _sawProcess = false;
    _lastMatchedPids = {};

    // 存档写入监视：以会话开始时间为界，只统计运行期间新写入的文件
    saveWatcher.start(gameId, gameDir: directory, since: _startedAt!);

    _exeName = exePath.split(Platform.pathSeparator).last.toLowerCase();
    _watchNames = {
      if (_exeName.isNotEmpty) _exeName,
      if (_preferredProcessName.isNotEmpty) _preferredProcessName,
    };
    // 异步、限深扫描游戏目录下的启动器/子可执行文件，避免启动瞬间同步遍历卡顿 UI 线程
    unawaited(_scanDirectoryExesAsync(directory, epoch));
    unawaited(_loadHotkeySetting());

    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _tick());
    _syncHotkeyTimer();
    if (_disableTopmost) {
      _startTopmostBurst();
    }
  }

  void _startTopmostBurst() {
    _topmostBurstTimer?.cancel();
    _topmostBurstTicks = 0;
    if (_gameId == null || !_disableTopmost) return;
    _topmostBurstTimer = Timer.periodic(
      const Duration(milliseconds: 400),
      (_) => _pollTopmostBurst(),
    );
  }

  void _pollTopmostBurst() {
    if (_gameId == null || !_disableTopmost) {
      _topmostBurstTimer?.cancel();
      _topmostBurstTimer = null;
      return;
    }
    _topmostBurstTicks++;
    final pids = _matchedPidsNow();
    if (pids.isNotEmpty) {
      _applyDisableTopmostPass(pids);
    }
    // 启动高频探测最多持续 12 秒（30 * 400ms）；一次性模式在窗口稳定清除后提前结束
    if ((!_keepDisableTopmost && _oneShotTopmostDone) ||
        _topmostBurstTicks >= 30) {
      _topmostBurstTimer?.cancel();
      _topmostBurstTimer = null;
    }
  }

  void _applyDisableTopmostPass(Set<int> pids) {
    if (!_disableTopmost || pids.isEmpty) return;
    if (!_keepDisableTopmost && _oneShotTopmostDone) return;

    // 永远不要取消 Magpie 全屏渲染宿主窗口的置顶状态
    final extraFg = extraForegroundPid?.call();
    final safePids = extraFg != null && pids.contains(extraFg)
        ? pids.where((id) => id != extraFg).toSet()
        : pids;
    if (safePids.isEmpty) return;

    final res = _clearTopmost(safePids);
    if (!_keepDisableTopmost && res.matchedWindows > 0) {
      _oneShotWindowSeenPasses++;
      // 首次看到可见游戏窗口后再宽限补扫 4 次（约 1.6s）以覆盖「先开窗再切全屏置顶」的引擎，
      // 随后结束一次性拦截，会话剩余期间不再持续干预。
      if (_oneShotWindowSeenPasses >= 5) {
        _oneShotTopmostDone = true;
        _topmostBurstTimer?.cancel();
        _topmostBurstTimer = null;
      }
    }
  }

  bool _isGameOrHostForeground(int fgPid, Set<int> matched) {
    if (fgPid == pid || matched.contains(fgPid)) return true;
    final extraFg = extraForegroundPid?.call();
    return extraFg != null && fgPid == extraFg;
  }

  @visibleForTesting
  void pollHotkeysForTest() => _pollCaptureHotkey();

  void _pollCaptureHotkey() {
    if (_gameId == null) return;
    final now = DateTime.now();

    // 1) 游玩路径截图热键（默认 F12）
    if (!_capturingShot) {
      final vk = WindowCaptureService.virtualKeyForName(_captureHotkeyName);
      if (vk == null) {
        _hotkeyWasDown = false;
      } else {
        final isDown = WindowCaptureService.isVirtualKeyDown(vk);
        if (!isDown) {
          _hotkeyWasDown = false;
        } else if (!_hotkeyWasDown) {
          _hotkeyWasDown = true;
          if (_lastShotAt == null ||
              now.difference(_lastShotAt!).inMilliseconds >= 450) {
            // 仅在游戏本身、Magpie 超分层或本应用处于前台时响应快捷键
            final fgPid = _foregroundPid();
            final matched = _matchedPidsNow();
            if (_isGameOrHostForeground(fgPid, matched)) {
              _lastShotAt = now;
              unawaited(captureCurrentGameWindow());
            }
          }
        }
      }
    }

    // 2) Magpie 全局超分切换热键（默认 Win+Alt+A）
    final magpieChord = (getMagpieHotkey?.call() ?? '').trim();
    if (magpieChord.isEmpty || onToggleMagpieHotkey == null) {
      _magpieHotkeyWasDown = false;
      return;
    }
    final chordChecker =
        isHotkeyChordDownFn ?? WindowCaptureService.isHotkeyChordDown;
    final chordDown = chordChecker(magpieChord);
    if (!chordDown) {
      _magpieHotkeyWasDown = false;
      return;
    }
    if (_magpieHotkeyWasDown) return;
    _magpieHotkeyWasDown = true;
    if (_lastMagpieToggleAt != null &&
        now.difference(_lastMagpieToggleAt!).inMilliseconds < 600) {
      return;
    }
    final fgPid = _foregroundPid();
    final matched = _matchedPidsNow();
    if (!_isGameOrHostForeground(fgPid, matched)) {
      return;
    }
    _lastMagpieToggleAt = now;
    onToggleMagpieHotkey!.call();
  }

  Set<int> _matchedPidsNow() {
    if (_lastMatchedPids.isNotEmpty) return _lastMatchedPids;
    if (_watchNames.isEmpty) return const {};
    final procs = _enumerateProcesses();
    final found = <int>{};
    for (final proc in procs) {
      if (_watchNames.contains(proc.exeFile.toLowerCase())) {
        found.add(proc.pid);
      }
    }
    if (found.isNotEmpty) {
      _lastMatchedPids = found;
    }
    return found;
  }

  /// 截取当前运行中游戏的窗口画面并写入游玩路径。
  Future<PlayPathNode?> captureCurrentGameWindow({
    int? expectedGameId,
    String initialNote = '',
  }) async {
    final gameId = _gameId;
    if (gameId == null) return null;
    if (expectedGameId != null && expectedGameId != gameId) return null;
    if (_capturingShot) return null;

    _capturingShot = true;
    try {
      final pids = _matchedPidsNow();
      final outPath = p.join(
        AppServices.I.paths.playPath,
        '$gameId',
        '${DateTime.now().millisecondsSinceEpoch}.png',
      );
      String? saved;
      if (onCaptureUpscaledScreenshot != null) {
        try {
          saved = await onCaptureUpscaledScreenshot!(outPath);
        } catch (_) {
          saved = null;
        }
      }
      saved ??= await WindowCaptureService.captureGameWindowToFile(
        candidatePids: pids,
        outputPath: outPath,
      );
      if (saved == null) {
        _captureController.add(PlayPathCaptureEvent(
          gameId: gameId,
          error: '未检测到可截图的游戏窗口（请确保游戏窗口未最小化）',
        ));
        return null;
      }
      final node = await AppServices.I.repo.addPlayPathNode(
        gameId: gameId,
        imagePath: saved,
        note: initialNote,
      );
      _captureController.add(PlayPathCaptureEvent(gameId: gameId, node: node));
      return node;
    } catch (e) {
      _captureController.add(PlayPathCaptureEvent(
        gameId: gameId,
        error: '游戏画面截图失败：$e',
      ));
      return null;
    } finally {
      _capturingShot = false;
    }
  }

  Future<void> _scanDirectoryExesAsync(String directory, int epoch) async {
    if (directory.trim().isEmpty) return;
    try {
      final root = Directory(directory);
      if (!await root.exists()) return;
      final queue = <({Directory dir, int depth})>[(dir: root, depth: 0)];
      const maxDepth = 2;
      while (queue.isNotEmpty && _watchNames.length < 200) {
        if (_trackingEpoch != epoch || _gameId == null) return;
        final current = queue.removeAt(0);
        await for (final entity in current.dir.list(followLinks: false)) {
          if (_trackingEpoch != epoch || _gameId == null) return;
          if (entity is File) {
            final lower = entity.path.toLowerCase();
            if (lower.endsWith('.exe')) {
              _watchNames.add(lower.split(Platform.pathSeparator).last);
              if (_watchNames.length >= 200) break;
            }
          } else if (entity is Directory && current.depth < maxDepth) {
            queue.add((dir: entity, depth: current.depth + 1));
          }
        }
      }
    } catch (_) {}
  }

  void _tick() {
    final procs = _enumerateProcesses();
    final matched = <int>{};
    for (final p in procs) {
      if (_watchNames.contains(p.exeFile.toLowerCase())) {
        matched.add(p.pid);
      }
    }

    if (matched.isNotEmpty) {
      _lastMatchedPids = matched;
      _sawProcess = true;
      _misses = 0;
      if (_disableTopmost && (_keepDisableTopmost || !_oneShotTopmostDone)) {
        _applyDisableTopmostPass(matched);
      }
      final fgPid = _foregroundPid();
      final extraFg = extraForegroundPid?.call();
      final isGameFg =
          matched.contains(fgPid) || (extraFg != null && fgPid == extraFg);

      // KG-02：切后台按进程静音，切回前台立即恢复原静音状态
      _muteCoordinator?.update(
        enabled: _backgroundMuteEnabled,
        isForeground: isGameFg,
        gamePids: matched,
      );

      // KG-02：空闲暂停计时（自动播放豁免时跳过暂停）
      if (_idlePauseEnabled && !_autoPlayExempt) {
        final idleSec = (idleSecondsFn ?? querySystemIdleSeconds)();
        _isIdlePaused = idleSec >= _idleThresholdSeconds;
      } else {
        _isIdlePaused = false;
      }

      final counting =
          !_isIdlePaused && (_mode == TimeTrackingMode.elapsed || isGameFg);
      if (counting) {
        _countedSeconds += 2;
        final now = DateTime.now();
        if (_countedSeconds > _lastCheckpointSeconds &&
            (_lastCheckpointAt == null ||
                now.difference(_lastCheckpointAt!) >= checkpointInterval)) {
          unawaited(flushCheckpointNow());
        }
      }
    } else {
      _lastMatchedPids = {};
      _isIdlePaused = false;
      _muteCoordinator?.restoreAll();
      _misses++;
      // 进程消失 ≥4 秒（2 次轮询） → 会话结束（尚未出现进程时给 60s 启动宽限）
      if (_sawProcess && _misses >= 2) {
        stopTracking(saveSession: true);
      } else if (!_sawProcess &&
          _startedAt != null &&
          DateTime.now().difference(_startedAt!).inSeconds > 60) {
        stopTracking(saveSession: _countedSeconds > 0);
      }
    }
  }

  /// 立即将当前进行中的未闭合会话写入持久化检查点（供定时调用与测试）。
  Future<void> flushCheckpointNow() async {
    final gameId = _gameId;
    final start = _startedAt;
    final uid = _sessionUid;
    final sec = _countedSeconds;
    if (gameId == null || start == null || uid.isEmpty || sec <= 0) return;
    final persist = onPersistCheckpoint;
    if (persist == null) return;
    _lastCheckpointAt = DateTime.now();
    _lastCheckpointSeconds = sec;
    _checkpointWritten = true;
    try {
      await persist(GameSession(
        gameId: gameId,
        start: start,
        end: _lastCheckpointAt!,
        seconds: sec,
        closed: false,
        sessionUid: uid,
      ));
    } catch (_) {}
  }

  @visibleForTesting
  void tickForTest() => _tick();

  /// 结束跟踪；始终发出事件（session 可为 null，用于 UI 复位），有有效时长时才计会话。
  void stopTracking({bool saveSession = true}) {
    _trackingEpoch++;
    _timer?.cancel();
    _timer = null;
    _hotkeyTimer?.cancel();
    _hotkeyTimer = null;
    _topmostBurstTimer?.cancel();
    _topmostBurstTimer = null;
    _hotkeyWasDown = false;
    _magpieHotkeyWasDown = false;
    _disableTopmost = false;
    _keepDisableTopmost = false;
    _oneShotTopmostDone = false;
    _oneShotWindowSeenPasses = 0;
    _topmostBurstTicks = 0;
    _isIdlePaused = false;
    _muteCoordinator?.restoreAll();
    _muteCoordinator = null;
    onSessionStopping?.call();
    // 监视器自己会取消定时器并补最后一轮扫描，命中记入 lastHits；
    // 这里不 await（stopTracking 是同步 API，且它绝不抛异常）
    unawaited(saveWatcher.stop());
    final game = _gameId;
    final start = _startedAt;
    final uid = _sessionUid;
    final hadCheckpoint = _checkpointWritten;
    _gameId = null;
    _startedAt = null;
    _lastCheckpointAt = null;
    _sessionUid = '';
    _lastCheckpointSeconds = 0;
    _checkpointWritten = false;
    _watchNames = {};
    _lastMatchedPids = {};
    if (game == null || start == null) return;
    final end = DateTime.now();
    final elapsed = end.difference(start).inSeconds;
    final session = saveSession && _countedSeconds > 0
        ? GameSession(
            gameId: game,
            start: start,
            end: end,
            seconds: _countedSeconds,
            closed: true,
            sessionUid: uid,
          )
        : null;
    if (session == null && hadCheckpoint && uid.isNotEmpty) {
      unawaited(onDiscardCheckpoint?.call(uid));
    }
    _controller.add(PlaySessionEnd(
        session: session, elapsedSeconds: elapsed, gameId: game));
    _restoreFocusIfEnabled();
  }

  /// 游戏进程退出后根据设置自动唤醒主窗口并恢复置顶焦点。
  Future<void> _restoreFocusIfEnabled() async {
    try {
      final enabled = await AppServices.I.settings.getBool(
        SettingsStore.kFocusOnGameExit,
        def: true,
      );
      if (enabled) {
        final isMin = await windowManager.isMinimized();
        if (isMin) {
          await windowManager.restore();
        }
        await windowManager.show();
        await windowManager.focus();
      }
    } catch (_) {}
  }

  /// 当前已计入秒数（UI 实时展示）。
  int get liveSeconds => _countedSeconds;

  void dispose() {
    stopTracking(saveSession: false);
    _controller.close();
    _captureController.close();
  }
}

class PlayPathCaptureEvent {
  final int gameId;
  final PlayPathNode? node;
  final String? error;
  const PlayPathCaptureEvent({
    required this.gameId,
    this.node,
    this.error,
  });
}

class PlaySessionEnd {
  final GameSession? session; // null = 会话无效（进程未出现/零时长）
  final int elapsedSeconds;
  final int gameId;
  const PlaySessionEnd(
      {required this.session, required this.elapsedSeconds, required this.gameId});
}
