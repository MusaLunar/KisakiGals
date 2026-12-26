/// Fluent 2 净白高阶主题系统（极浅白灰画布 + 纯白卡片 / 中性深灰 + Win11 DWM 材质）。
library;

import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter_acrylic/flutter_acrylic.dart' as acrylic;
import 'package:window_manager/window_manager.dart';

import '../../data/settings_store.dart';

const Color kDefaultWin11Azure = Color(0xFF0078D4);
const Color kSakuraAccent = Color(0xFFC94F77);
const Color kLavenderAccent = Color(0xFF6E56C4);

const String kAppFontFamily = 'SourceHanSansCN';

const List<String> _kFontFallback = [
  'Microsoft YaHei UI',
  'Segoe UI',
  'Yu Gothic UI',
];

// ---- 净白 / 中性深灰核心色阶（浅色极浅白灰画布 + 纯白卡片 / 深色中性炭灰）----
const Color _kLightPaperCanvas = Color(0xFFF8F9FB);
const Color _kLightPaperCard = Color(0xFFFFFFFF);
const Color _kLightPaperCardHover = Color(0xFFFFFFFF);
const Color _kLightPaperRecessed = Color(0xFFF1F3F6);
const Color _kLightPaperOverlay = Color(0xF7FFFFFF);
const Color _kLightInkPrimary = Color(0xFF14171C);
const Color _kLightInkSecondary = Color(0xFF525866);
const Color _kLightInkTertiary = Color(0xFF7B8291);
const Color _kLightInkDisabled = Color(0xFFA3AAB8);
const Color _kLightStroke = Color(0xFFE4E7EC);
const Color _kLightDivider = Color(0xFFEAEDF2);
const Color _kLightSubtleHover = Color(0x0A14171C);
const Color _kLightSubtlePressed = Color(0x1414171C);

const Color _kDarkInkCanvas = Color(0xFF141619);
const Color _kDarkInkCard = Color(0xFF1C1F24);
const Color _kDarkInkCardHover = Color(0xFF23272E);
const Color _kDarkInkRecessed = Color(0xFF1F2329);
const Color _kDarkInkSegment = Color(0xFF2A2F37);
const Color _kDarkInkOverlay = Color(0xF61C1F24);
const Color _kDarkTextPrimary = Color(0xFFF1F3F6);
const Color _kDarkTextSecondary = Color(0xFFA8B0BC);
const Color _kDarkTextTertiary = Color(0xFF7A8290);
const Color _kDarkTextDisabled = Color(0xFF545B67);
const Color _kDarkStroke = Color(0xFF2C313A);
const Color _kDarkDivider = Color(0xFF252A32);
const Color _kDarkSubtleHover = Color(0x12F1F3F6);
const Color _kDarkSubtlePressed = Color(0x1CF1F3F6);

// ---- 语义色（深色下适当降饱和、提明度，防刺眼炫光）----
const Color _kLightDangerInk = Color(0xFFB92B27);
const Color _kDarkDangerInk = Color(0xFFEB8A86);
const Color _kLightDangerFill = Color(0xFFC4312C);
const Color _kDarkDangerFill = Color(0xFFB93632);
const Color _kLightDangerHover = Color(0xFFA82722);
const Color _kDarkDangerHover = Color(0xFFCC423D);
const Color _kLightDangerPress = Color(0xFF8E1E1A);
const Color _kDarkDangerPress = Color(0xFF9F2A26);

const Color _kLightSuccessInk = Color(0xFF1A7448);
const Color _kDarkSuccessInk = Color(0xFF6BC492);
const Color _kLightWarningInk = Color(0xFF9A5B0C);
const Color _kDarkWarningInk = Color(0xFFE8BE5E);
const Color _kLightInfoInk = Color(0xFF1B65A8);
const Color _kDarkInfoInk = Color(0xFF79BCEE);
const Color _kLightFavoriteInk = Color(0xFFC0325C);
const Color _kDarkFavoriteInk = Color(0xFFED82A3);

// ---- 遮罩 / 窗控 / 骨架等共享语义 Token ----
const Color _kCloseHover = Color(0xFFC42B1C);
const Color _kClosePress = Color(0xFFA82317);
const Color _kDialogScrim = Color(0x80141619);
const Color _kMediaMaskScrim = Color(0x47141619);
const Color _kMediaBadgeBg = Color(0xCC14171C);
const Color _kMediaBadgeFg = Color(0xFFF1F3F6);
const Color _kLightMediaPlaceholder = Color(0xFFECEFF4);
const Color _kDarkMediaPlaceholder = Color(0xFF23272E);
const Color _kLightSkeletonBase = Color(0x1014171C);
const Color _kDarkSkeletonBase = Color(0x12F1F3F6);
const Color _kLightSkeletonHighlight = Color(0x88FFFFFF);
const Color _kDarkSkeletonHighlight = Color(0x1AF1F3F6);
const Color _kLightCheckChipBg = Color(0xECFFFFFF);
const Color _kDarkCheckChipBg = Color(0xDC1C1F24);

/// 浅色极浅白灰（#F8F9FB）与深色中性深灰（#141619）窗口主底色。
Color neutralWindowBackground(bool isDark) =>
    isDark ? _kDarkInkCanvas : _kLightPaperCanvas;

/// 非 Solid 材质（Mica/Tabbed/Acrylic）叠加在透明窗体上的轻量中性半透明覆层。
Color archivalBackdropOverlay(bool isDark, {bool forPane = false}) {
  final base = neutralWindowBackground(isDark);
  if (forPane) {
    return base.withValues(alpha: isDark ? 0.74 : 0.80);
  }
  return base.withValues(alpha: isDark ? 0.84 : 0.88);
}

class WindowBackdropCaps {
  final int buildNumber;
  final bool dwmEnabled;
  final bool transparencyEnabled;
  final bool isRemoteSession;
  final bool highContrast;

  const WindowBackdropCaps({
    required this.buildNumber,
    required this.dwmEnabled,
    required this.transparencyEnabled,
    required this.isRemoteSession,
    required this.highContrast,
  });

  const WindowBackdropCaps.unsupported()
      : buildNumber = 0,
        dwmEnabled = false,
        transparencyEnabled = false,
        isRemoteSession = false,
        highContrast = false;

  const WindowBackdropCaps.win11Full()
      : buildNumber = 22621,
        dwmEnabled = true,
        transparencyEnabled = true,
        isRemoteSession = false,
        highContrast = false;

  factory WindowBackdropCaps.fromMap(Map<Object?, Object?>? map) {
    if (map == null) return const WindowBackdropCaps.unsupported();
    int readInt(String key) {
      final v = map[key];
      return v is num ? v.toInt() : 0;
    }

    bool readBool(String key, bool fallback) {
      final v = map[key];
      return v is bool ? v : fallback;
    }

    return WindowBackdropCaps(
      buildNumber: readInt('buildNumber'),
      dwmEnabled: readBool('dwmEnabled', false),
      transparencyEnabled: readBool('transparencyEnabled', true),
      isRemoteSession: readBool('isRemoteSession', false),
      highContrast: readBool('highContrast', false),
    );
  }
}

BackdropEffectPref resolveEffectiveBackdrop(
  BackdropEffectPref requested,
  WindowBackdropCaps caps,
) {
  if (requested == BackdropEffectPref.solid) {
    return BackdropEffectPref.solid;
  }
  if (!caps.dwmEnabled ||
      !caps.transparencyEnabled ||
      caps.isRemoteSession ||
      caps.highContrast) {
    return BackdropEffectPref.solid;
  }
  return switch (requested) {
    BackdropEffectPref.solid => BackdropEffectPref.solid,
    BackdropEffectPref.tabbed => caps.buildNumber >= 22621
        ? BackdropEffectPref.tabbed
        : (caps.buildNumber >= 22000
            ? BackdropEffectPref.mica
            : BackdropEffectPref.solid),
    BackdropEffectPref.mica => caps.buildNumber >= 22000
        ? BackdropEffectPref.mica
        : BackdropEffectPref.solid,
    BackdropEffectPref.acrylic => caps.buildNumber >= 17763
        ? BackdropEffectPref.acrylic
        : BackdropEffectPref.solid,
  };
}

Color resolveAccentBaseColor(AccentPreset preset, Color systemAccent) {
  return switch (preset) {
    AccentPreset.system =>
      systemAccent.a == 0 ? kDefaultWin11Azure : systemAccent,
    AccentPreset.sakura => kSakuraAccent,
    AccentPreset.lavender => kLavenderAccent,
    AccentPreset.azure => kDefaultWin11Azure,
  };
}

AccentColor buildFluentAccentSwatch(Color base) {
  final hsl = HSLColor.fromColor(base);
  Color shift(double deltaL, [double deltaS = 0]) {
    return hsl
        .withLightness((hsl.lightness + deltaL).clamp(0.14, 0.90))
        .withSaturation((hsl.saturation + deltaS).clamp(0.10, 0.92))
        .toColor();
  }

  return AccentColor.swatch({
    'darkest': shift(-0.22),
    'darker': shift(-0.14),
    'dark': shift(-0.07),
    'normal': base,
    // 深色模式 defaultBrushFor(dark) 取 light：微降饱和度、提升明度避免炫光
    'light': shift(0.12, -0.08),
    'lighter': shift(0.20, -0.10),
    'lightest': shift(0.28, -0.14),
  });
}

/// 固定 1.15 工具字阶（遵循 Hallmark App screens 排版纪律，禁用夸张营销字号）。
Typography _buildFluentTypography(
  Brightness brightness,
  Color inkPrimary,
  String? fontFamily,
) {
  final isDark = brightness == Brightness.dark;
  final base = Typography.fromBrightness(
    brightness: brightness,
    color: inkPrimary,
  );
  TextStyle? patch(
    TextStyle? style, {
    double? fontSize,
    FontWeight? fontWeight,
    double? height,
  }) =>
      style?.copyWith(
        color: inkPrimary,
        fontFamily: fontFamily,
        fontFamilyFallback: _kFontFallback,
        fontSize: fontSize,
        fontWeight: fontWeight,
        height: height,
      );

  // 深色模式轻降字重 1 级权重感（浅字深底光学更粗）
  final strongWeight = isDark ? FontWeight.w500 : FontWeight.w600;

  return Typography.raw(
    display: patch(base.display, fontSize: 32, fontWeight: FontWeight.w700, height: 1.18),
    titleLarge: patch(base.titleLarge, fontSize: 24, fontWeight: strongWeight, height: 1.24),
    title: patch(base.title, fontSize: 20, fontWeight: strongWeight, height: 1.28),
    subtitle: patch(base.subtitle, fontSize: 16, fontWeight: strongWeight, height: 1.32),
    bodyLarge: patch(base.bodyLarge, fontSize: 15, fontWeight: strongWeight, height: 1.42),
    bodyStrong: patch(base.bodyStrong, fontSize: 13.5, fontWeight: strongWeight, height: 1.4),
    body: patch(base.body, fontSize: 13.5, fontWeight: FontWeight.w400, height: 1.5),
    caption: patch(base.caption, fontSize: 12, fontWeight: FontWeight.w400, height: 1.38),
  );
}

ResourceDictionary _buildArchivalResources(bool isDark) {
  if (isDark) {
    return const ResourceDictionary.dark(
      textFillColorPrimary: _kDarkTextPrimary,
      textFillColorSecondary: _kDarkTextSecondary,
      textFillColorTertiary: _kDarkTextTertiary,
      textFillColorDisabled: _kDarkTextDisabled,
      cardBackgroundFillColorDefault: _kDarkInkCard,
      cardBackgroundFillColorSecondary: _kDarkInkRecessed,
      cardStrokeColorDefault: _kDarkStroke,
      dividerStrokeColorDefault: _kDarkDivider,
      subtleFillColorSecondary: _kDarkSubtleHover,
      subtleFillColorTertiary: _kDarkSubtlePressed,
      controlFillColorDefault: _kDarkInkCard,
      controlFillColorSecondary: _kDarkInkRecessed,
      controlFillColorInputActive: _kDarkInkCardHover,
      controlStrokeColorDefault: _kDarkStroke,
      solidBackgroundFillColorBase: _kDarkInkCanvas,
      solidBackgroundFillColorSecondary: _kDarkInkCard,
      solidBackgroundFillColorTertiary: _kDarkInkRecessed,
    );
  }
  return const ResourceDictionary.light(
    textFillColorPrimary: _kLightInkPrimary,
    textFillColorSecondary: _kLightInkSecondary,
    textFillColorTertiary: _kLightInkTertiary,
    textFillColorDisabled: _kLightInkDisabled,
    cardBackgroundFillColorDefault: _kLightPaperCard,
    cardBackgroundFillColorSecondary: _kLightPaperRecessed,
    cardStrokeColorDefault: _kLightStroke,
    dividerStrokeColorDefault: _kLightDivider,
    subtleFillColorSecondary: _kLightSubtleHover,
    subtleFillColorTertiary: _kLightSubtlePressed,
    controlFillColorDefault: _kLightPaperCard,
    controlFillColorSecondary: _kLightPaperRecessed,
    controlFillColorInputActive: _kLightPaperCardHover,
    controlStrokeColorDefault: _kLightStroke,
    solidBackgroundFillColorBase: _kLightPaperCanvas,
    solidBackgroundFillColorSecondary: _kLightPaperCard,
    solidBackgroundFillColorTertiary: _kLightPaperRecessed,
  );
}

FluentThemeData buildFluentTheme({
  required Brightness brightness,
  required AccentPreset preset,
  required Color systemAccent,
  required BackdropEffectPref backdrop,
}) {
  final isDark = brightness == Brightness.dark;
  final baseAccent = resolveAccentBaseColor(preset, systemAccent);
  final accentSwatch = buildFluentAccentSwatch(baseAccent);
  final resources = _buildArchivalResources(isDark);
  const fontFamily = kAppFontFamily;
  final neutralBg = neutralWindowBackground(isDark);
  final isSolid = backdrop == BackdropEffectPref.solid;

  // Solid 直接使用完整典藏暖纸/墨黑底；Mica/Tabbed/Acrylic 叠暖色调轻量覆层兼顾通透感与典藏辨识度
  final scaffoldBg =
      isSolid ? neutralBg : archivalBackdropOverlay(isDark, forPane: false);
  final paneBg =
      isSolid ? neutralBg : archivalBackdropOverlay(isDark, forPane: true);

  return FluentThemeData(
    brightness: brightness,
    accentColor: accentSwatch,
    resources: resources,
    scaffoldBackgroundColor: scaffoldBg,
    micaBackgroundColor: neutralBg,
    cardColor: isDark ? _kDarkInkCard : _kLightPaperCard,
    fontFamily: fontFamily,
    typography: _buildFluentTypography(
      brightness,
      resources.textFillColorPrimary,
      fontFamily,
    ),
    visualDensity: VisualDensity.standard,
    navigationPaneTheme: NavigationPaneThemeData(
      backgroundColor: paneBg,
      overlayBackgroundColor: isDark ? _kDarkInkOverlay : _kLightPaperOverlay,
      highlightColor: accentSwatch.defaultBrushFor(brightness),
    ),
  );
}

/// 同步 Windows DWM Mica/Tabbed/Acrylic/Solid 窗体材质与明暗态；不支持时安全回退 Solid。
Future<bool> syncWindowBackdrop({
  required BackdropEffectPref effect,
  required bool dark,
  WindowBackdropCaps? caps,
}) async {
  if (!Platform.isWindows) return false;
  final effective =
      caps == null ? effect : resolveEffectiveBackdrop(effect, caps);
  final neutralBg = neutralWindowBackground(dark);
  try {
    try {
      await windowManager.setBackgroundColor(
        effective == BackdropEffectPref.solid ? neutralBg : Colors.transparent,
      );
    } catch (_) {}
    final winEffect = switch (effective) {
      BackdropEffectPref.mica => acrylic.WindowEffect.mica,
      BackdropEffectPref.tabbed => acrylic.WindowEffect.tabbed,
      BackdropEffectPref.acrylic => acrylic.WindowEffect.acrylic,
      BackdropEffectPref.solid => acrylic.WindowEffect.solid,
    };
    final tintColor = switch (effective) {
      BackdropEffectPref.acrylic =>
        neutralBg.withValues(alpha: dark ? 0.80 : 0.82),
      BackdropEffectPref.solid => neutralBg,
      BackdropEffectPref.mica ||
      BackdropEffectPref.tabbed =>
        Colors.transparent,
    };
    await acrylic.Window.setEffect(
      effect: winEffect,
      color: tintColor,
      dark: dark,
    );
    return effective == effect;
  } catch (e) {
    if (kDebugMode) debugPrint('syncWindowBackdrop skipped: $e');
    try {
      await windowManager.setBackgroundColor(neutralBg);
    } catch (_) {}
    return false;
  }
}

/// 典藏图鉴风全量语义 Token 扩展：全应用 UI 严禁在外部散落硬编码 `Color(0x...)`。
extension KisakiFluentTokens on FluentThemeData {
  bool get isDark => brightness == Brightness.dark;

  // ---- 文字阶 ----
  Color get textPrimary => resources.textFillColorPrimary;
  Color get textSecondary => resources.textFillColorSecondary;
  Color get textTertiary => resources.textFillColorTertiary;
  Color get textDisabled => resources.textFillColorDisabled;

  // ---- 强调色 ----
  Color get accentInk => accentColor.defaultBrushFor(brightness);
  Color get onAccentInk => resources.textOnAccentFillColorPrimary;
  Color get accentTint => accentInk.withValues(alpha: isDark ? 0.16 : 0.11);
  Color get accentBorder => accentInk.withValues(alpha: isDark ? 0.55 : 0.45);

  // ---- 语义色 ----
  Color get dangerInk => isDark ? _kDarkDangerInk : _kLightDangerInk;
  Color get dangerFill => isDark ? _kDarkDangerFill : _kLightDangerFill;
  Color get dangerHover => isDark ? _kDarkDangerHover : _kLightDangerHover;
  Color get dangerPress => isDark ? _kDarkDangerPress : _kLightDangerPress;
  Color get dangerTint => dangerInk.withValues(alpha: isDark ? 0.15 : 0.10);

  Color get successInk => isDark ? _kDarkSuccessInk : _kLightSuccessInk;
  Color get warningInk => isDark ? _kDarkWarningInk : _kLightWarningInk;
  Color get infoInk => isDark ? _kDarkInfoInk : _kLightInfoInk;
  Color get favoriteInk => isDark ? _kDarkFavoriteInk : _kLightFavoriteInk;

  // ---- 纸面与墨黑层级（深色按 +3% 亮度递升）----
  Color get surfaceCanvas => isDark ? _kDarkInkCanvas : _kLightPaperCanvas;
  Color get surfaceCard => resources.cardBackgroundFillColorDefault;
  Color get surfaceCardHover => isDark ? _kDarkInkCardHover : _kLightPaperCardHover;
  Color get surfaceCardSecondary => resources.cardBackgroundFillColorSecondary;
  Color get surfaceRecessed => isDark ? _kDarkInkRecessed : _kLightPaperRecessed;
  Color get surfaceSegmentActive =>
      isDark ? _kDarkInkSegment : _kLightPaperCard;
  Color get surfaceOverlay => isDark ? _kDarkInkOverlay : _kLightPaperOverlay;
  Color get titleBarSurface =>
      surfaceCanvas.withValues(alpha: isDark ? 0.86 : 0.88);

  // ---- 描边与交互态 ----
  Color get surfaceStroke => resources.cardStrokeColorDefault;
  Color get dividerHairline => resources.dividerStrokeColorDefault;
  Color get subtleHover => resources.subtleFillColorSecondary;
  Color get subtlePressed => resources.subtleFillColorTertiary;

  // ---- 窗口控制 / 遮罩 / 媒体 / 骨架 ----
  Color get closeButtonHover => _kCloseHover;
  Color get closeButtonPress => _kClosePress;
  Color get dialogBarrierScrim => _kDialogScrim;
  Color get mediaMaskScrim => _kMediaMaskScrim;
  Color get mediaBadgeBg => _kMediaBadgeBg;
  Color get mediaBadgeFg => _kMediaBadgeFg;
  Color get mediaPlaceholderBg =>
      isDark ? _kDarkMediaPlaceholder : _kLightMediaPlaceholder;
  Color get checkChipBg => isDark ? _kDarkCheckChipBg : _kLightCheckChipBg;
  Color get skeletonBase => isDark ? _kDarkSkeletonBase : _kLightSkeletonBase;
  Color get skeletonHighlight =>
      isDark ? _kDarkSkeletonHighlight : _kLightSkeletonHighlight;

  /// 深色模式禁用 Drop Shadow（用中性阶梯 + 1px 描边区分层次），
  /// 浅色模式在悬停或抬升浮层上给出细腻轻柔的悬浮阴影。
  List<BoxShadow>? archivalShadow({
    bool hovered = false,
    bool elevated = false,
  }) {
    if (isDark) return null;
    if (!hovered && !elevated) return null;
    return [
      BoxShadow(
        color: _kLightInkPrimary.withValues(alpha: hovered ? 0.09 : 0.05),
        blurRadius: hovered ? 16 : 8,
        offset: Offset(0, hovered ? 5 : 2),
      ),
    ];
  }
}
