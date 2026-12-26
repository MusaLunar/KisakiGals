/// Campfire 灵感灵动动效原语库（阻尼弹簧、微过冲落位、方向切页、平滑展开与明暗圆形扩散）。
///
/// 严格遵守性能模式与系统减少动画偏好（[fluentAnimationsDisabled] 为 true 时零 Ticker 瞬时退化）。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_animate/flutter_animate.dart';

class FluentMotion {
  const FluentMotion._();

  /// 微交互（按钮按压压缩、焦点色阶）。
  static const Duration micro = Duration(milliseconds: 120);

  /// 快捷入场与悬停态切换。
  static const Duration fast = Duration(milliseconds: 180);

  /// 标准状态过渡（切页、面板展开、胶囊滑块）。
  static const Duration standard = Duration(milliseconds: 260);

  /// 区块级展开/折叠过渡。
  static const Duration section = Duration(milliseconds: 300);

  /// 卡片轻回弹落位时长（参考 Campfire Motion.Drop）。
  static const Duration settle = Duration(milliseconds: 340);

  /// 图标/徽章弹性弹跳时长（参考 Campfire Motion.Pop）。
  static const Duration pop = Duration(milliseconds: 360);

  /// 明暗主题切换圆形扩散时长（参考 Campfire ThemeSpread）。
  static const Duration themeSpread = Duration(milliseconds: 620);

  /// 标准顺滑减速曲线。
  static const Curve enterCurve = Cubic(0.20, 0.88, 0.30, 1.0);

  /// 轻过冲回弹落位曲线（等价 Campfire BackEase Amplitude≈0.55）。
  static const Curve settleCurve = Cubic(0.18, 0.90, 0.28, 1.09);

  /// 干脆弹性回弹曲线（按钮释放、悬浮回弹）。
  static const Curve springCurve = Cubic(0.22, 1.0, 0.34, 1.08);

  /// 灵动图标弹跳曲线（收藏心形、徽章弹出）。
  static const Curve popCurve = Cubic(0.18, 1.04, 0.30, 1.15);

  /// 柔和不透明度与颜色过渡。
  static const Curve softCurve = Curves.easeOutQuad;

  /// 干脆退场曲线。
  static const Curve exitCurve = Curves.easeInCubic;

  /// 对称切换曲线。
  static const Curve toggleCurve = Curves.easeInOutCubic;

  /// 圆形扩散曲线（参考 Campfire ThemeSpread KeySpline(0.3, 0, 0.12, 1)）。
  static const Curve spreadCurve = Cubic(0.30, 0.0, 0.12, 1.0);

  static const Curve curve = enterCurve;

  /// 滑动胶囊阻尼弹簧：轻微欠阻尼，保留中断速度并带细腻过冲。
  static const SpringDescription pillSpring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 29.0,
  );

  /// 触感按钮/卡片微弹阻尼弹簧。
  static const SpringDescription tactileSpring = SpringDescription(
    mass: 1.0,
    stiffness: 520.0,
    damping: 32.0,
  );
}

extension FluentMotionWidgetExt on Widget {
  /// Campfire 风格错峰回弹落位：自上方轻微垂落并以微过冲阻尼曲线停稳；
  /// 首屏最多错峰前 8 项（每项 25ms），流畅模式下零开销直返原组件。
  Widget fluentEntrance({
    int index = 0,
    double slideYOffset = -0.026,
    bool disable = false,
  }) {
    if (disable) return this;
    final capped = index.clamp(0, 8);
    final delay = Duration(milliseconds: 25 * capped);
    return animate(delay: delay)
        .fadeIn(
          duration: const Duration(milliseconds: 150),
          curve: FluentMotion.softCurve,
        )
        .slideY(
          begin: slideYOffset,
          end: 0,
          duration: FluentMotion.settle,
          curve: FluentMotion.settleCurve,
        );
  }

  /// 页面主体柔和淡入与轻回弹落位。
  Widget fluentPageTransition({bool disable = false}) {
    if (disable) return this;
    return animate()
        .fadeIn(
          duration: const Duration(milliseconds: 160),
          curve: FluentMotion.softCurve,
        )
        .slideY(
          begin: -0.016,
          end: 0,
          duration: FluentMotion.standard,
          curve: FluentMotion.settleCurve,
        );
  }

  /// 小徽章/提示条弹出（Campfire PopIn 风格）。
  Widget fluentPopIn({bool disable = false, double beginScale = 0.86}) {
    if (disable) return this;
    return animate()
        .fadeIn(
          duration: const Duration(milliseconds: 140),
          curve: FluentMotion.softCurve,
        )
        .scale(
          begin: Offset(beginScale, beginScale),
          end: const Offset(1.0, 1.0),
          duration: FluentMotion.standard,
          curve: FluentMotion.springCurve,
        );
  }

  /// 加载骨架微光效果（必须由调用方传入主题 Token 的 highlightColor）。
  Widget fluentShimmer({bool disable = false, Color? highlightColor}) {
    if (disable) return this;
    return animate(onPlay: (c) => c.repeat()).shimmer(
      duration: const Duration(milliseconds: 1150),
      color: highlightColor ?? const Color.fromRGBO(255, 255, 255, 0.16),
    );
  }
}

bool fluentAnimationsDisabled(BuildContext context) =>
    MediaQuery.maybeDisableAnimationsOf(context) ?? false;

/// Campfire 风格方向切页容器：在保留已访问页签状态（Offstage 保活）的前提下，
/// 切换页签时根据索引方向播放顺滑水平滑动 + 柔和淡入，且流畅模式零 Ticker。
class CampfireSwitchPane extends StatefulWidget {
  final int currentIndex;
  final int count;
  final bool Function(int index) isMounted;
  final Widget Function(int index) childBuilder;
  final double slideDistance;
  final bool useStackExpand;

  const CampfireSwitchPane({
    super.key,
    required this.currentIndex,
    required this.count,
    required this.isMounted,
    required this.childBuilder,
    this.slideDistance = 22.0,
    this.useStackExpand = true,
  });

  @override
  State<CampfireSwitchPane> createState() => _CampfireSwitchPaneState();
}

class _CampfireSwitchPaneState extends State<CampfireSwitchPane>
    with SingleTickerProviderStateMixin {
  AnimationController? _ctrl;
  int _direction = 1;

  void _ensureController() {
    _ctrl ??= AnimationController(
      vsync: this,
      duration: FluentMotion.standard,
      value: 1.0,
    );
  }

  @override
  void didUpdateWidget(covariant CampfireSwitchPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex) {
      _direction = widget.currentIndex >= oldWidget.currentIndex ? 1 : -1;
      if (!fluentAnimationsDisabled(context)) {
        _ensureController();
        _ctrl!.forward(from: 0.0);
      } else {
        _ctrl?.value = 1.0;
      }
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnim = fluentAnimationsDisabled(context);
    final ctrl = disableAnim ? null : _ctrl;

    Widget buildSlot(int index) {
      if (!widget.isMounted(index)) {
        return const SizedBox.shrink();
      }
      final isCurrent = index == widget.currentIndex;
      Widget child = widget.childBuilder(index);
      if (isCurrent && ctrl != null && ctrl.isAnimating) {
        child = AnimatedBuilder(
          animation: ctrl,
          child: child,
          builder: (context, staticChild) {
            final t = ctrl.value;
            final slideT = FluentMotion.settleCurve.transform(t);
            final fadeT = FluentMotion.softCurve
                .transform((t / 0.65).clamp(0.0, 1.0));
            final dx = (1.0 - slideT) * widget.slideDistance * _direction;
            return Opacity(
              opacity: fadeT,
              child: Transform.translate(
                offset: Offset(dx, 0),
                child: staticChild,
              ),
            );
          },
        );
      }
      return Offstage(
        offstage: !isCurrent,
        child: TickerMode(
          enabled: isCurrent,
          child: child,
        ),
      );
    }

    if (widget.useStackExpand) {
      return Stack(
        fit: StackFit.expand,
        children: List.generate(widget.count, buildSlot),
      );
    }
    return Stack(
      children: List.generate(widget.count, buildSlot),
    );
  }
}

/// Campfire 风格平滑展开/折叠容器（支持垂直或水平展开，流畅模式瞬时切换）。
class CampfireUnfold extends StatelessWidget {
  final bool shown;
  final Widget child;
  final Axis axis;
  final AlignmentGeometry alignment;
  final Duration duration;

  const CampfireUnfold({
    super.key,
    required this.shown,
    required this.child,
    this.axis = Axis.vertical,
    this.alignment = Alignment.topCenter,
    this.duration = FluentMotion.standard,
  });

  @override
  Widget build(BuildContext context) {
    final disableAnim = fluentAnimationsDisabled(context);
    if (disableAnim) {
      return shown ? child : const SizedBox.shrink();
    }
    return ClipRect(
      child: AnimatedSize(
        duration: duration,
        curve: FluentMotion.enterCurve,
        alignment: alignment,
        child: AnimatedOpacity(
          duration: FluentMotion.fast,
          curve: FluentMotion.softCurve,
          opacity: shown ? 1.0 : 0.0,
          child: shown ? child : const SizedBox.shrink(),
        ),
      ),
    );
  }
}

/// 明暗主题切换圆形扩散控制器（灵感源自 Campfire ThemeSpread.cs）。
///
/// 在切换主题前调用 [trigger]，捕获当前界面的位图快照，随后立即应用新主题，
/// 并以柔和羽化圆形从右上角（或指定锚点）向外扩散揭开新主题界面。
class ThemeSpreadController {
  ThemeSpreadController._();
  static final ThemeSpreadController instance = ThemeSpreadController._();

  VoidCallback Function(VoidCallback apply, Offset? origin)? _handler;

  void _attach(
    VoidCallback Function(VoidCallback apply, Offset? origin) handler,
  ) {
    _handler = handler;
  }

  void _detach(
    VoidCallback Function(VoidCallback apply, Offset? origin) handler,
  ) {
    if (_handler == handler) {
      _handler = null;
    }
  }

  /// 触发圆形扩散主题切换；若动画已关闭或宿主未就绪则立即执行 [apply]。
  void trigger(VoidCallback apply, {Offset? origin}) {
    final handler = _handler;
    if (handler == null) {
      apply();
      return;
    }
    final commit = handler(apply, origin);
    commit();
  }
}

/// 挂载在应用根部的圆形扩散遮罩宿主（[ThemeSpreadController] 的渲染载体）。
class CampfireThemeSpreadHost extends StatefulWidget {
  final Widget child;
  final GlobalKey boundaryKey;

  const CampfireThemeSpreadHost({
    super.key,
    required this.child,
    required this.boundaryKey,
  });

  @override
  State<CampfireThemeSpreadHost> createState() =>
      _CampfireThemeSpreadHostState();
}

class _CampfireThemeSpreadHostState extends State<CampfireThemeSpreadHost>
    with SingleTickerProviderStateMixin {
  AnimationController? _ctrl;
  ui.Image? _snapshot;
  Offset? _origin;

  @override
  void initState() {
    super.initState();
    ThemeSpreadController.instance._attach(_handleTrigger);
  }

  @override
  void dispose() {
    ThemeSpreadController.instance._detach(_handleTrigger);
    _clearSnapshot();
    _ctrl?.dispose();
    super.dispose();
  }

  void _clearSnapshot() {
    _snapshot?.dispose();
    _snapshot = null;
  }

  VoidCallback _handleTrigger(VoidCallback apply, Offset? origin) {
    return () {
      if (!mounted || fluentAnimationsDisabled(context)) {
        apply();
        return;
      }
      ui.Image? captured;
      try {
        final ro = widget.boundaryKey.currentContext?.findRenderObject();
        if (ro is RenderRepaintBoundary &&
            ro.attached &&
            ro.hasSize &&
            !ro.debugNeedsPaint) {
          final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
          captured = ro.toImageSync(pixelRatio: dpr.clamp(1.0, 2.0));
        }
      } catch (_) {
        captured = null;
      }

      if (captured == null) {
        apply();
        return;
      }

      _clearSnapshot();
      _snapshot = captured;
      _origin = origin;
      _ctrl ??= AnimationController(
        vsync: this,
        duration: FluentMotion.themeSpread,
      )..addStatusListener((status) {
          if (status == AnimationStatus.completed ||
              status == AnimationStatus.dismissed) {
            if (mounted) {
              setState(_clearSnapshot);
            } else {
              _clearSnapshot();
            }
          }
        });

      setState(() {});
      apply();
      _ctrl!.forward(from: 0.0);
    };
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final ctrl = _ctrl;
    final body = RepaintBoundary(
      key: widget.boundaryKey,
      child: widget.child,
    );

    if (snapshot == null || ctrl == null) {
      return body;
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        body,
        IgnorePointer(
          child: AnimatedBuilder(
            animation: ctrl,
            builder: (context, _) {
              final progress = FluentMotion.spreadCurve.transform(ctrl.value);
              return CustomPaint(
                painter: _ThemeSpreadPainter(
                  snapshot: snapshot,
                  progress: progress,
                  origin: _origin,
                ),
                size: Size.infinite,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ThemeSpreadPainter extends CustomPainter {
  final ui.Image snapshot;
  final double progress;
  final Offset? origin;

  const _ThemeSpreadPainter({
    required this.snapshot,
    required this.progress,
    required this.origin,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || progress >= 1.0) return;

    final center = origin ?? Offset(size.width - 24, 24);
    final corners = [
      Offset.zero,
      Offset(size.width, 0),
      Offset(0, size.height),
      Offset(size.width, size.height),
    ];
    var maxDist = 0.0;
    for (final c in corners) {
      final d = (c - center).distance;
      if (d > maxDist) maxDist = d;
    }

    const featherFraction = 0.12;
    final reach = maxDist / (1.0 - featherFraction);
    final radius = math.max(0.5, reach * progress);

    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint());

    final src = Rect.fromLTWH(
      0,
      0,
      snapshot.width.toDouble(),
      snapshot.height.toDouble(),
    );
    canvas.drawImageRect(
      snapshot,
      src,
      bounds,
      Paint()..filterQuality = FilterQuality.medium,
    );

    // 用带柔和羽化边缘的径向擦除（BlendMode.dstOut）揭开下方的新主题
    final maskPaint = Paint()
      ..blendMode = BlendMode.dstOut
      ..shader = ui.Gradient.radial(
        center,
        radius,
        const [
          Color(0xFFFFFFFF),
          Color(0xFFFFFFFF),
          Color(0x00FFFFFF),
        ],
        const [0.0, 1.0 - featherFraction, 1.0],
      );
    canvas.drawRect(bounds, maskPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ThemeSpreadPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.snapshot != snapshot ||
      oldDelegate.origin != origin;
}
