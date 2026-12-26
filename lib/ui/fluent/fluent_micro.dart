/// 精选 Uiverse Galaxy (MIT) + Hallmark 微交互 Flutter 原生原语集合。
///
/// 设计原则：
/// - 所有色值严格走 [KisakiFluentTokens]，零硬编码字面量色值；
/// - 动效严格控制在 120–220ms，仅使用 transform/opacity/色阶过渡；
/// - 性能模式或系统减少动画启用时（[fluentAnimationsDisabled]）零 Ticker 瞬时退化。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter/services.dart';

import 'fluent_icons.dart';
import 'fluent_motion.dart';
import 'fluent_theme.dart';

/// 典藏风主/次操作按钮：1px 物理按压下沉 + 克制边线高光（灵感源自 Uiverse Galaxy Buttons + Hallmark 按压规范）。
enum FluentArchivalButtonVariant { primary, secondary, destructive }

class FluentArchivalButton extends StatefulWidget {
  final Widget child;
  final IconData? icon;
  final VoidCallback? onPressed;
  final FluentArchivalButtonVariant variant;
  final EdgeInsetsGeometry padding;
  final String? tooltip;
  final String? semanticLabel;
  final bool compact;

  const FluentArchivalButton({
    super.key,
    required this.child,
    this.icon,
    required this.onPressed,
    this.variant = FluentArchivalButtonVariant.primary,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
    this.tooltip,
    this.semanticLabel,
    this.compact = false,
  });

  @override
  State<FluentArchivalButton> createState() => _FluentArchivalButtonState();
}

class _FluentArchivalButtonState extends State<FluentArchivalButton> {
  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final disableAnim = fluentAnimationsDisabled(context);
    final enabled = widget.onPressed != null;

    final effectivePadding = widget.compact
        ? const EdgeInsets.symmetric(horizontal: 10, vertical: 5)
        : widget.padding;

    final button = Semantics(
      button: true,
      enabled: enabled,
      label: widget.semanticLabel,
      child: HoverButton(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onPressed: widget.onPressed,
        builder: (context, states) {
          final hovered = enabled && states.isHovered;
          final pressed = enabled && states.isPressed;

          final (bg, fg, border) = switch (widget.variant) {
            FluentArchivalButtonVariant.primary => (
                !enabled
                    ? theme.resources.accentFillColorDisabled
                    : pressed
                        ? theme.accentColor.darker
                        : hovered
                            ? theme.accentColor.dark
                            : theme.accentInk,
                !enabled ? theme.textDisabled : theme.onAccentInk,
                !enabled
                    ? Colors.transparent
                    : hovered
                        ? theme.onAccentInk.withValues(alpha: 0.24)
                        : Colors.transparent,
              ),
            FluentArchivalButtonVariant.destructive => (
                !enabled
                    ? theme.resources.accentFillColorDisabled
                    : pressed
                        ? theme.dangerPress
                        : hovered
                            ? theme.dangerHover
                            : theme.dangerFill,
                !enabled ? theme.textDisabled : theme.onAccentInk,
                Colors.transparent,
              ),
            FluentArchivalButtonVariant.secondary => (
                !enabled
                    ? theme.resources.controlFillColorDisabled
                    : pressed
                        ? Color.alphaBlend(
                            theme.subtlePressed,
                            theme.surfaceCard,
                          )
                        : hovered
                            ? theme.surfaceCardHover
                            : theme.surfaceCard,
                !enabled ? theme.textDisabled : theme.textPrimary,
                !enabled
                    ? theme.dividerHairline
                    : hovered
                        ? theme.accentBorder
                        : theme.surfaceStroke,
              ),
          };

          final pressOffset =
              (!disableAnim && pressed)
                  ? const Offset(0, 1.0)
                  : (!disableAnim && hovered)
                      ? const Offset(0, -1.0)
                      : Offset.zero;
          final pressScale = (!disableAnim && pressed) ? 0.972 : 1.0;

          return FocusBorder(
            focused: states.isFocused,
            renderOutside: false,
            child: AnimatedScale(
              scale: pressScale,
              duration: disableAnim
                  ? Duration.zero
                  : (pressed ? FluentMotion.micro : FluentMotion.fast),
              curve: pressed
                  ? FluentMotion.softCurve
                  : FluentMotion.springCurve,
              child: AnimatedContainer(
                duration: disableAnim ? Duration.zero : FluentMotion.fast,
                curve: FluentMotion.springCurve,
                transform: Matrix4.translationValues(
                  pressOffset.dx,
                  pressOffset.dy,
                  0,
                ),
                padding: effectivePadding,
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: border, width: 1),
                  boxShadow: (hovered &&
                          !pressed &&
                          widget.variant !=
                              FluentArchivalButtonVariant.secondary)
                      ? theme.archivalShadow(elevated: true)
                      : null,
                ),
                child: DefaultTextStyle.merge(
                  style: (theme.typography.bodyStrong ?? const TextStyle())
                      .copyWith(
                    color: fg,
                    fontSize: widget.compact ? 12.5 : 13,
                  ),
                  child: IconTheme.merge(
                    data:
                        IconThemeData(color: fg, size: widget.compact ? 14 : 15),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (widget.icon != null) ...[
                          Icon(widget.icon),
                          const SizedBox(width: 6),
                        ],
                        widget.child,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      return Tooltip(message: widget.tooltip!, child: button);
    }
    return button;
  }
}

/// 典藏极简双弧加载指示器（灵感源自 Uiverse Galaxy Loaders MIT；性能模式下退化为静态环零 Ticker）。
class FluentArchivalLoader extends StatefulWidget {
  final double size;
  final double strokeWidth;
  final Color? color;
  final String? label;

  const FluentArchivalLoader({
    super.key,
    this.size = 20,
    this.strokeWidth = 2.0,
    this.color,
    this.label,
  });

  @override
  State<FluentArchivalLoader> createState() => _FluentArchivalLoaderState();
}

class _FluentArchivalLoaderState extends State<FluentArchivalLoader>
    with SingleTickerProviderStateMixin {
  AnimationController? _ctrl;

  void _syncTicker(bool disableAnim) {
    if (disableAnim) {
      _ctrl?.dispose();
      _ctrl = null;
      return;
    }
    _ctrl ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 920),
    )..repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker(fluentAnimationsDisabled(context));
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final accent = widget.color ?? theme.accentInk;
    final track = theme.surfaceStroke;
    final ctrl = _ctrl;

    final spinner = SizedBox(
      width: widget.size,
      height: widget.size,
      child: ctrl == null
          ? CustomPaint(
              painter: _ArchivalLoaderPainter(
                progress: 0.2,
                accent: accent,
                track: track,
                strokeWidth: widget.strokeWidth,
              ),
            )
          : AnimatedBuilder(
              animation: ctrl,
              builder: (_, __) => CustomPaint(
                painter: _ArchivalLoaderPainter(
                  progress: ctrl.value,
                  accent: accent,
                  track: track,
                  strokeWidth: widget.strokeWidth,
                ),
              ),
            ),
    );

    if (widget.label == null || widget.label!.isEmpty) {
      return Semantics(label: '加载中', child: spinner);
    }
    return Semantics(
      label: widget.label,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          spinner,
          const SizedBox(width: 8),
          Text(
            widget.label!,
            style: theme.typography.caption?.copyWith(
              color: theme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _ArchivalLoaderPainter extends CustomPainter {
  final double progress;
  final Color accent;
  final Color track;
  final double strokeWidth;

  const _ArchivalLoaderPainter({
    required this.progress,
    required this.accent,
    required this.track,
    required this.strokeWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    if (radius <= 0) return;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..color = track
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawCircle(center, radius, trackPaint);

    final arcPaint = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    final start = progress * math.pi * 2 - math.pi / 2;
    canvas.drawArc(rect, start, math.pi * 0.78, false, arcPaint);

    final secondaryPaint = Paint()
      ..color = accent.withValues(alpha: 0.42)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, start + math.pi, math.pi * 0.36, false, secondaryPaint);
  }

  @override
  bool shouldRepaint(covariant _ArchivalLoaderPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.accent != accent ||
      oldDelegate.track != track ||
      oldDelegate.strokeWidth != strokeWidth;
}

/// 静默复制按钮（Hallmark `microinteractions.md`：点击后原地切换「已复制」2.5s，不刷 Toast）。
class FluentCopyButton extends StatefulWidget {
  final String textToCopy;
  final String label;
  final String copiedLabel;
  final Duration feedbackDuration;
  final Future<void> Function(String text)? onCopy;
  final bool compact;

  const FluentCopyButton({
    super.key,
    required this.textToCopy,
    this.label = '复制',
    this.copiedLabel = '已复制',
    this.feedbackDuration = const Duration(milliseconds: 2500),
    this.onCopy,
    this.compact = false,
  });

  @override
  State<FluentCopyButton> createState() => _FluentCopyButtonState();
}

class _FluentCopyButtonState extends State<FluentCopyButton> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _handleCopy() async {
    if (widget.onCopy != null) {
      await widget.onCopy!(widget.textToCopy);
    } else {
      await Clipboard.setData(ClipboardData(text: widget.textToCopy));
    }
    if (!mounted) return;
    _resetTimer?.cancel();
    setState(() => _copied = true);
    _resetTimer = Timer(widget.feedbackDuration, () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    return FluentArchivalButton(
      variant: FluentArchivalButtonVariant.secondary,
      compact: widget.compact,
      onPressed: _handleCopy,
      icon: _copied
          ? FluentIcons.checkmark_16_regular
          : FluentIcons.copy_16_regular,
      child: Text(
        _copied ? widget.copiedLabel : widget.label,
        style: TextStyle(
          color: _copied ? theme.successInk : theme.textPrimary,
        ),
      ),
    );
  }
}

/// 收藏心形微弹按钮（灵感源自 Uiverse Galaxy Toggle/Favorite；遵守性能模式瞬时退化）。
class FluentFavoriteButton extends StatefulWidget {
  final bool favorite;
  final VoidCallback onTap;
  final bool chipStyle;
  final String? tooltip;

  const FluentFavoriteButton({
    super.key,
    required this.favorite,
    required this.onTap,
    this.chipStyle = true,
    this.tooltip,
  });

  @override
  State<FluentFavoriteButton> createState() => _FluentFavoriteButtonState();
}

class _FluentFavoriteButtonState extends State<FluentFavoriteButton>
    with SingleTickerProviderStateMixin {
  AnimationController? _popCtrl;
  late Animation<double> _popScale;

  void _ensureController() {
    if (_popCtrl != null) return;
    _popCtrl = AnimationController(
      vsync: this,
      duration: FluentMotion.pop,
      value: 1.0,
    );
    _popScale = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(begin: 1.0, end: 0.74)
            .chain(CurveTween(curve: FluentMotion.softCurve)),
        weight: 22,
      ),
      TweenSequenceItem(
        tween: Tween(begin: 0.74, end: 1.0)
            .chain(CurveTween(curve: FluentMotion.popCurve)),
        weight: 78,
      ),
    ]).animate(_popCtrl!);
  }

  @override
  void didUpdateWidget(covariant FluentFavoriteButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.favorite != widget.favorite) {
      _triggerPop();
    }
  }

  void _triggerPop() {
    if (fluentAnimationsDisabled(context)) return;
    _ensureController();
    _popCtrl!.forward(from: 0.0);
  }

  @override
  void dispose() {
    _popCtrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final disableAnim = fluentAnimationsDisabled(context);
    final label = widget.tooltip ?? (widget.favorite ? '取消收藏' : '收藏');

    final heart = Icon(
      widget.favorite
          ? FluentIcons.heart_16_filled
          : FluentIcons.heart_16_regular,
      size: 15,
      color: widget.favorite ? theme.favoriteInk : theme.textSecondary,
    );

    final icon = (disableAnim || _popCtrl == null)
        ? heart
        : ScaleTransition(scale: _popScale, child: heart);

    if (!widget.chipStyle) {
      return Tooltip(
        message: label,
        child: Semantics(
          button: true,
          toggled: widget.favorite,
          label: label,
          child: IconButton(
            icon: icon,
            onPressed: widget.onTap,
          ),
        ),
      );
    }

    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        toggled: widget.favorite,
        label: label,
        child: HoverButton(
          cursor: SystemMouseCursors.click,
          onPressed: widget.onTap,
          builder: (context, states) {
            final bg = states.isPressed
                ? Color.alphaBlend(theme.subtlePressed, theme.checkChipBg)
                : states.isHovered
                    ? theme.surfaceCardHover
                    : theme.checkChipBg;
            return FocusBorder(
              focused: states.isFocused,
              renderOutside: false,
              child: AnimatedContainer(
                duration: disableAnim ? Duration.zero : FluentMotion.micro,
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: widget.favorite
                        ? theme.favoriteInk.withValues(alpha: 0.45)
                        : theme.surfaceStroke,
                  ),
                ),
                child: icon,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 编辑部元信息分栏行（遵循 Hallmark Floor #10：严禁使用 `·` 中间点拼接元信息）。
class FluentMetaRow extends StatelessWidget {
  final List<String> items;
  final TextStyle? style;
  final double spacing;
  final bool showHairlineDividers;
  final bool tabularFigures;

  const FluentMetaRow({
    super.key,
    required this.items,
    this.style,
    this.spacing = 10,
    this.showHairlineDividers = false,
    this.tabularFigures = true,
  });

  @override
  Widget build(BuildContext context) {
    final clean = [
      for (final raw in items)
        if (raw.trim().isNotEmpty) raw.trim(),
    ];
    if (clean.isEmpty) return const SizedBox.shrink();

    final theme = FluentTheme.of(context);
    final baseStyle = (style ??
            theme.typography.caption?.copyWith(color: theme.textSecondary))
        ?.copyWith(
      fontFeatures: tabularFigures
          ? const [FontFeature.tabularFigures()]
          : null,
    );

    if (!showHairlineDividers) {
      return Wrap(
        spacing: spacing,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final item in clean)
            Text(
              item,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: baseStyle,
            ),
        ],
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var i = 0; i < clean.length; i++) ...[
          if (i > 0)
            Container(
              width: 1,
              height: 11,
              color: theme.dividerHairline,
            ),
          Text(
            clean[i],
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: baseStyle,
          ),
        ],
      ],
    );
  }
}
