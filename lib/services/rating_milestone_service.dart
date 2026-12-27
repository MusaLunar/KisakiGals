/// 多维分项评分、雷达图与可关闭本地成就/里程碑服务（KG-15）。
///
/// 关键约束：
/// - 细项评分仅保存在本机 `games.sub_ratings`，绝不覆盖旧总分或向外部同步平台上传；
/// - 成就/里程碑默认关闭；首次启用时只展示一次历史汇总，不连续刷屏弹窗；关闭后立即停止评估。
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;

import '../core/constants.dart';
import '../data/models.dart';
import '../data/settings_store.dart';
import '../ui/fluent/fluent_theme.dart';

class RatingDimension {
  final String key;
  final String label;
  final double weight;

  const RatingDimension({
    required this.key,
    required this.label,
    required this.weight,
  });

  Map<String, dynamic> toJson() => {
        'key': key,
        'label': label,
        'weight': weight,
      };

  static RatingDimension fromJson(Map<String, dynamic> m) => RatingDimension(
        key: (m['key'] ?? '').toString().trim(),
        label: (m['label'] ?? '').toString().trim(),
        weight: ((m['weight'] as num?)?.toDouble() ?? 1.0).clamp(0.1, 10.0),
      );
}

class RatingDimensionsStore {
  static const kDimensions = 'rating.dimensions';
  static const kMilestonesEnabled = 'milestones.enabled';
  static const kInitialSummaryShown = 'milestones.initial_summary_shown';

  static const List<RatingDimension> defaults = [
    RatingDimension(key: 'story', label: '剧情', weight: 1.5),
    RatingDimension(key: 'character', label: '角色', weight: 1.3),
    RatingDimension(key: 'art', label: '画面', weight: 1.0),
    RatingDimension(key: 'music', label: '音乐', weight: 1.0),
    RatingDimension(key: 'direction', label: '演出', weight: 1.0),
  ];

  static Future<List<RatingDimension>> load(SettingsStore settings) async {
    final raw = await settings.getString(kDimensions, '');
    if (raw.trim().isEmpty) return defaults;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final out = <RatingDimension>[];
        final seen = <String>{};
        for (final item in decoded) {
          if (item is Map) {
            final d =
                RatingDimension.fromJson(Map<String, dynamic>.from(item));
            if (d.key.isNotEmpty && d.label.isNotEmpty && seen.add(d.key)) {
              out.add(d);
            }
          }
        }
        if (out.length >= 3) return out;
      }
    } catch (_) {}
    return defaults;
  }

  static Future<void> save(
    SettingsStore settings,
    List<RatingDimension> dims,
  ) =>
      settings.setString(
        kDimensions,
        jsonEncode([for (final d in dims) d.toJson()]),
      );

  /// 按当前分项权重计算加权总分（0.1 精度）；无任何正分项时返回 null。
  static double? computeWeightedScore(
    Map<String, double> subRatings,
    List<RatingDimension> dims,
  ) {
    var weightedSum = 0.0;
    var totalWeight = 0.0;
    for (final d in dims) {
      final v = subRatings[d.key];
      if (v != null && v > 0) {
        weightedSum += v.clamp(0.0, 10.0) * d.weight;
        totalWeight += d.weight;
      }
    }
    if (totalWeight <= 0) return null;
    final avg = weightedSum / totalWeight;
    return ((avg * 10).round() / 10.0).clamp(0.0, 10.0);
  }
}

class MilestoneEntry {
  final String id;
  final String title;
  final String description;
  final String category;
  final int current;
  final int target;
  final bool unlocked;

  const MilestoneEntry({
    required this.id,
    required this.title,
    required this.description,
    required this.category,
    required this.current,
    required this.target,
    required this.unlocked,
  });

  double get ratio => target <= 0 ? 1.0 : (current / target).clamp(0.0, 1.0);
}

class MilestoneSnapshot {
  final bool enabled;
  final bool isInitialHistoricalSummary;
  final List<MilestoneEntry> entries;

  const MilestoneSnapshot({
    required this.enabled,
    required this.isInitialHistoricalSummary,
    required this.entries,
  });

  int get unlockedCount => entries.where((e) => e.unlocked).length;
}

class MilestoneEvaluator {
  static Future<bool> isEnabled(SettingsStore settings) =>
      settings.getBool(RatingDimensionsStore.kMilestonesEnabled, def: false);

  static Future<void> setEnabled(SettingsStore settings, bool enabled) =>
      settings.setBool(RatingDimensionsStore.kMilestonesEnabled, enabled);

  /// 当开启时评估全部本地里程碑；关闭时立即停止评估并返回空列表。
  /// 首次启用时 `isInitialHistoricalSummary = true`，并自动落盘标记，后续不再重复触发历史汇总。
  static Future<MilestoneSnapshot> evaluate({
    required SettingsStore settings,
    required List<Game> games,
    required int longestStreakDays,
    required int clearedRoutes,
    required int favoriteCharacterCount,
    bool consumeInitialSummary = true,
  }) async {
    final enabled = await isEnabled(settings);
    if (!enabled) {
      return const MilestoneSnapshot(
        enabled: false,
        isInitialHistoricalSummary: false,
        entries: [],
      );
    }

    final alreadyShown = await settings.getBool(
      RatingDimensionsStore.kInitialSummaryShown,
      def: false,
    );
    final isInitial = !alreadyShown;
    if (isInitial && consumeInitialSummary) {
      await settings.setBool(
        RatingDimensionsStore.kInitialSummaryShown,
        true,
      );
    }

    final totalGames = games.length;
    final totalHours =
        games.fold<int>(0, (s, g) => s + g.totalSeconds) ~/ 3600;
    final playedCount =
        games.where((g) => g.playStatus == PlayStatus.played).length;
    final ratedCount = games.where((g) => g.userRating > 0).length;
    final reviewedCount =
        games.where((g) => g.userReview.trim().isNotEmpty).length;

    MilestoneEntry m(
      String id,
      String title,
      String desc,
      String cat,
      int cur,
      int target,
    ) =>
        MilestoneEntry(
          id: id,
          title: title,
          description: desc,
          category: cat,
          current: cur,
          target: target,
          unlocked: cur >= target,
        );

    final entries = <MilestoneEntry>[
      m('lib_1', '初入书架', '收录第 1 部作品', '收藏', totalGames, 1),
      m('lib_10', '小型典藏', '库内作品达到 10 部', '收藏', totalGames, 10),
      m('lib_50', '馆藏丰厚', '库内作品达到 50 部', '收藏', totalGames, 50),
      m('time_10', '渐入佳境', '累计游玩时长达到 10 小时', '时长', totalHours, 10),
      m('time_50', '长夜旅人', '累计游玩时长达到 50 小时', '时长', totalHours, 50),
      m('time_200', '百时巡礼', '累计游玩时长达到 200 小时', '时长', totalHours, 200),
      m('played_1', '初次通关', '完成第 1 部已玩过作品', '通关', playedCount, 1),
      m('played_10', '十作见证', '已玩过作品达到 10 部', '通关', playedCount, 10),
      m('streak_3', '三日连读', '最长连续游玩达到 3 天', '坚持', longestStreakDays, 3),
      m('streak_7', '一周不辍', '最长连续游玩达到 7 天', '坚持', longestStreakDays, 7),
      m('rate_5', '品鉴初成', '为 5 部作品写下个人评分', '评论', ratedCount, 5),
      m('review_5', '留下感言', '撰写 5 条作品短评', '评论', reviewedCount, 5),
      m('route_3', '分支探索者', '标记 3 条已通关路线', '路线', clearedRoutes, 3),
      m('char_3', '心仪角色', '收藏 3 位喜爱角色', '角色', favoriteCharacterCount, 3),
    ];

    return MilestoneSnapshot(
      enabled: true,
      isInitialHistoricalSummary: isInitial,
      entries: entries,
    );
  }
}

/// 轻量自绘多维评分雷达图组件（Fluent 2 语义色，零外部依赖）。
class RatingRadarChart extends StatelessWidget {
  final List<RatingDimension> dimensions;
  final Map<String, double> scores;
  final double size;

  const RatingRadarChart({
    super.key,
    required this.dimensions,
    required this.scores,
    this.size = 188,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _RadarPainter(
          dimensions: dimensions,
          scores: scores,
          accent: theme.accentInk,
          gridColor: theme.dividerHairline,
          labelColor: theme.textSecondary,
          valueColor: theme.textPrimary,
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  final List<RatingDimension> dimensions;
  final Map<String, double> scores;
  final Color accent;
  final Color gridColor;
  final Color labelColor;
  final Color valueColor;

  _RadarPainter({
    required this.dimensions,
    required this.scores,
    required this.accent,
    required this.gridColor,
    required this.labelColor,
    required this.valueColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final n = dimensions.length;
    if (n < 3) return;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) * 0.34;

    final gridPaint = Paint()
      ..color = gridColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    Offset pointAt(int i, double ratio) {
      final angle = -math.pi / 2 + (2 * math.pi * i / n);
      return Offset(
        center.dx + math.cos(angle) * radius * ratio,
        center.dy + math.sin(angle) * radius * ratio,
      );
    }

    // 4 层网格多边形
    for (final level in const [0.25, 0.5, 0.75, 1.0]) {
      final path = Path();
      for (var i = 0; i < n; i++) {
        final pt = pointAt(i, level);
        if (i == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      path.close();
      canvas.drawPath(path, gridPaint);
    }

    // 轴线与维度文字
    for (var i = 0; i < n; i++) {
      final edge = pointAt(i, 1.0);
      canvas.drawLine(center, edge, gridPaint);
      final labelPt = pointAt(i, 1.24);
      final v = scores[dimensions[i].key] ?? 0;
      final text = v > 0
          ? '${dimensions[i].label}\n${v.toStringAsFixed(1)}'
          : dimensions[i].label;
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: 10.5,
            height: 1.2,
            color: v > 0 ? valueColor : labelColor,
            fontWeight: v > 0 ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 64);
      tp.paint(
        canvas,
        Offset(labelPt.dx - tp.width / 2, labelPt.dy - tp.height / 2),
      );
    }

    // 数据多边形
    final dataPath = Path();
    var hasAny = false;
    final vertices = <Offset>[];
    for (var i = 0; i < n; i++) {
      final v = (scores[dimensions[i].key] ?? 0).clamp(0.0, 10.0);
      if (v > 0) hasAny = true;
      final pt = pointAt(i, v / 10.0);
      vertices.add(pt);
      if (i == 0) {
        dataPath.moveTo(pt.dx, pt.dy);
      } else {
        dataPath.lineTo(pt.dx, pt.dy);
      }
    }
    dataPath.close();

    if (hasAny) {
      final fillPaint = Paint()
        ..color = accent.withValues(alpha: 0.22)
        ..style = PaintingStyle.fill;
      final strokePaint = Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0;
      canvas.drawPath(dataPath, fillPaint);
      canvas.drawPath(dataPath, strokePaint);
      final dotPaint = Paint()..color = accent;
      for (final pt in vertices) {
        canvas.drawCircle(pt, 3.0, dotPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RadarPainter old) =>
      old.scores != scores ||
      old.dimensions != dimensions ||
      old.accent != accent ||
      old.gridColor != gridColor;
}
