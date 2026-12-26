/// Fluent 2 + Hallmark 通知中心：支持悬停/聚焦暂停计时、错误驻留与可选操作按钮。
///
/// 交互灵感源自 Hallmark `microinteractions.md` 与 Uiverse Galaxy (MIT) 左侧状态色条通知卡片。
library;

import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter_animate/flutter_animate.dart';

import 'fluent_icons.dart';
import 'fluent_motion.dart';
import 'fluent_theme.dart';

class AppNotice {
  final int id;
  final String message;
  final bool error;
  final InfoBarSeverity severity;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool persistent;

  const AppNotice({
    required this.id,
    required this.message,
    this.error = false,
    InfoBarSeverity? severity,
    this.actionLabel,
    this.onAction,
    bool? persistent,
  })  : severity =
            severity ?? (error ? InfoBarSeverity.error : InfoBarSeverity.info),
        persistent = persistent ??
            (error || severity == InfoBarSeverity.error);
}

class _NoticeTimerEntry {
  Timer? timer;
  Duration remaining;
  DateTime? startedAt;
  bool paused = false;

  _NoticeTimerEntry(this.remaining);
}

class NoticeCenter extends ChangeNotifier {
  NoticeCenter._();
  static final NoticeCenter instance = NoticeCenter._();

  final List<AppNotice> _items = [];
  final Map<int, _NoticeTimerEntry> _timers = {};
  int _nextId = 1;

  List<AppNotice> get items => List.unmodifiable(_items);

  /// 查询某条通知当前是否处于暂停倒计时状态（供测试与调试观测）。
  bool isPaused(int id) => _timers[id]?.paused ?? false;

  /// 查询某条通知是否有活跃自动消失计时器。
  bool hasAutoDismissTimer(int id) => _timers[id]?.timer != null;

  void show(
    String message, {
    bool error = false,
    InfoBarSeverity? severity,
    Duration? duration,
    String? actionLabel,
    VoidCallback? onAction,
    bool? persistent,
  }) {
    final id = _nextId++;
    final effectiveError = error || severity == InfoBarSeverity.error;
    // Hallmark 规范：错误通知默认不自动消失（除非调用方显式指定 duration 且未要求 persistent）
    final isPersistent =
        persistent ?? (effectiveError && duration == null);
    final notice = AppNotice(
      id: id,
      message: message,
      error: effectiveError,
      severity: severity,
      actionLabel: actionLabel,
      onAction: onAction,
      persistent: isPersistent,
    );
    _items.add(notice);
    while (_items.length > 3) {
      final oldest = _items.first;
      _cancelTimer(oldest.id);
      _items.removeAt(0);
    }
    if (!isPersistent) {
      final ttl = duration ?? const Duration(milliseconds: 4200);
      final entry = _NoticeTimerEntry(ttl);
      _timers[id] = entry;
      _startTimer(id, entry);
    }
    notifyListeners();
  }

  void _startTimer(int id, _NoticeTimerEntry entry) {
    entry.timer?.cancel();
    entry.paused = false;
    entry.startedAt = DateTime.now();
    final wait =
        entry.remaining <= Duration.zero ? const Duration(milliseconds: 250) : entry.remaining;
    entry.timer = Timer(wait, () => dismiss(id));
  }

  /// 鼠标悬停或键盘聚焦时暂停自动消除计时器。
  void pause(int id) {
    final entry = _timers[id];
    if (entry == null || entry.paused) return;
    entry.timer?.cancel();
    entry.timer = null;
    if (entry.startedAt != null) {
      final elapsed = DateTime.now().difference(entry.startedAt!);
      final left = entry.remaining - elapsed;
      entry.remaining =
          left < const Duration(milliseconds: 900) ? const Duration(milliseconds: 900) : left;
    }
    entry.paused = true;
  }

  /// 鼠标移出且失焦后恢复倒计时。
  void resume(int id) {
    final entry = _timers[id];
    if (entry == null || !entry.paused) return;
    _startTimer(id, entry);
  }

  void _cancelTimer(int id) {
    final entry = _timers.remove(id);
    entry?.timer?.cancel();
  }

  void dismiss(int id) {
    _cancelTimer(id);
    final before = _items.length;
    _items.removeWhere((n) => n.id == id);
    if (_items.length != before) notifyListeners();
  }

  void clear() {
    for (final e in _timers.values) {
      e.timer?.cancel();
    }
    _timers.clear();
    _items.clear();
    notifyListeners();
  }
}

void showNotice(
  String message, {
  bool error = false,
  InfoBarSeverity? severity,
  Duration? duration,
  String? actionLabel,
  VoidCallback? onAction,
  bool? persistent,
}) =>
    NoticeCenter.instance.show(
      message,
      error: error,
      severity: severity,
      duration: duration,
      actionLabel: actionLabel,
      onAction: onAction,
      persistent: persistent,
    );

class FluentNoticeHost extends StatelessWidget {
  const FluentNoticeHost({super.key});

  @override
  Widget build(BuildContext context) {
    if (Overlay.maybeOf(context) != null) {
      return const _NoticeOverlayLayer();
    }
    // FluentApp.builder 与 Navigator 平级，外层没有 Overlay 祖先；
    // 通过 Overlay.wrap 兜底，确保关闭按钮上的 Tooltip 悬停时不崩溃。
    return Overlay.wrap(child: const _NoticeOverlayLayer());
  }
}

class _NoticeOverlayLayer extends StatefulWidget {
  const _NoticeOverlayLayer();

  @override
  State<_NoticeOverlayLayer> createState() => _NoticeOverlayLayerState();
}

class _NoticeOverlayLayerState extends State<_NoticeOverlayLayer> {
  @override
  void initState() {
    super.initState();
    NoticeCenter.instance.addListener(_onChanged);
  }

  @override
  void dispose() {
    NoticeCenter.instance.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final items = NoticeCenter.instance.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final disableAnim = fluentAnimationsDisabled(context);

    return Align(
      alignment: Alignment.topRight,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(top: 56, right: 16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 404),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final n in items)
                  Padding(
                    key: ValueKey(n.id),
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _NoticeInfoCard(
                      notice: n,
                      disableAnim: disableAnim,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NoticeInfoCard extends StatefulWidget {
  final AppNotice notice;
  final bool disableAnim;

  const _NoticeInfoCard({required this.notice, required this.disableAnim});

  @override
  State<_NoticeInfoCard> createState() => _NoticeInfoCardState();
}

class _NoticeInfoCardState extends State<_NoticeInfoCard> {
  bool _hovered = false;
  bool _focused = false;

  void _syncPause() {
    if (_hovered || _focused) {
      NoticeCenter.instance.pause(widget.notice.id);
    } else {
      NoticeCenter.instance.resume(widget.notice.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final notice = widget.notice;
    final (titleText, accentColor, iconData) = switch (notice.severity) {
      InfoBarSeverity.error => (
          '操作失败',
          theme.dangerInk,
          FluentIcons.error_circle_20_regular,
        ),
      InfoBarSeverity.warning => (
          '注意',
          theme.warningInk,
          FluentIcons.warning_20_regular,
        ),
      InfoBarSeverity.success => (
          '已完成',
          theme.successInk,
          FluentIcons.checkmark_circle_20_regular,
        ),
      InfoBarSeverity.info => (
          '通知',
          theme.accentInk,
          FluentIcons.info_20_regular,
        ),
    };

    final card = MouseRegion(
      onEnter: (_) {
        _hovered = true;
        _syncPause();
      },
      onExit: (_) {
        _hovered = false;
        _syncPause();
      },
      child: Focus(
        skipTraversal: true,
        onFocusChange: (focused) {
          _focused = focused;
          _syncPause();
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: theme.surfaceOverlay,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: notice.severity == InfoBarSeverity.error
                  ? theme.dangerInk.withValues(alpha: 0.45)
                  : theme.surfaceStroke,
            ),
            boxShadow: theme.archivalShadow(elevated: true),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 3, color: accentColor),
                  Flexible(
                    child: InfoBar(
                      title: Text(titleText),
                      content: Text(notice.message),
                      severity: notice.severity,
                      isLong: notice.message.length > 34,
                      style: InfoBarThemeData(
                        decoration: (_) => const BoxDecoration(),
                        iconColor: (_) => accentColor,
                        icon: (_) => iconData,
                      ),
                      action: notice.actionLabel != null &&
                              notice.onAction != null
                          ? Button(
                              onPressed: () {
                                final cb = notice.onAction!;
                                NoticeCenter.instance.dismiss(notice.id);
                                cb();
                              },
                              child: Text(notice.actionLabel!),
                            )
                          : null,
                      onClose: () => NoticeCenter.instance.dismiss(notice.id),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (widget.disableAnim) return card;
    return card
        .animate()
        .fadeIn(
          duration: const Duration(milliseconds: 160),
          curve: FluentMotion.softCurve,
        )
        .scale(
          begin: const Offset(0.94, 0.94),
          end: const Offset(1.0, 1.0),
          duration: FluentMotion.standard,
          curve: FluentMotion.springCurve,
        )
        .slideX(
          begin: 0.08,
          end: 0,
          duration: FluentMotion.settle,
          curve: FluentMotion.settleCurve,
        );
  }
}
