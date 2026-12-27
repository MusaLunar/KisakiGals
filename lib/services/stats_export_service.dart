/// 自定义周期统计衍生指标与本机 Canvas 海报/分享卡/分页评分长图导出（KG-09）。
///
/// 关键约束：
/// - 纯本机 `dart:ui` 渲染，使用随包 `SourceHanSansCN` 字体防止中文缺字；
/// - 严格沿用用户的 R18 封面隐藏偏好（`blur` / `placeholder` / `show`）；
/// - 全库评分表按页拆分渲染（默认每页 20 部，限制单张位图高度）以控制大图内存占用。
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../core/media_paths.dart';
import '../core/utils.dart';
import '../data/models.dart';
import '../ui/fluent/fluent_theme.dart';
import 'character_wall_service.dart';
import 'rating_milestone_service.dart';

class StreakStats {
  final int currentStreakDays;
  final int longestStreakDays;
  const StreakStats({
    required this.currentStreakDays,
    required this.longestStreakDays,
  });
}

class RatingBucket {
  final String label;
  final double minScore;
  final double maxScore;
  final int count;
  const RatingBucket({
    required this.label,
    required this.minScore,
    required this.maxScore,
    required this.count,
  });
}

class YearBucket {
  final int year;
  final int count;
  const YearBucket({required this.year, required this.count});
}

class StatsAnalytics {
  /// 计算当前连续游玩天数与历史最长连续游玩天数（精确处理空列表与闰年/跨月边界）。
  static StreakStats computeStreaks(
    List<String> activeDates, {
    DateTime? now,
  }) {
    if (activeDates.isEmpty) {
      return const StreakStats(currentStreakDays: 0, longestStreakDays: 0);
    }
    final parsed = <DateTime>{};
    for (final s in activeDates) {
      final parts = s.trim().split('-');
      if (parts.length != 3) continue;
      final y = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final d = int.tryParse(parts[2]);
      if (y != null && m != null && d != null) {
        parsed.add(DateTime.utc(y, m, d));
      }
    }
    if (parsed.isEmpty) {
      return const StreakStats(currentStreakDays: 0, longestStreakDays: 0);
    }
    final sorted = parsed.toList()..sort();
    var longest = 1;
    var run = 1;
    for (var i = 1; i < sorted.length; i++) {
      final diff = sorted[i].difference(sorted[i - 1]).inDays;
      if (diff == 1) {
        run++;
        if (run > longest) longest = run;
      } else if (diff > 1) {
        run = 1;
      }
    }

    final refNow = now ?? DateTime.now();
    final todayUtc = DateTime.utc(refNow.year, refNow.month, refNow.day);
    final last = sorted.last;
    final gapToToday = todayUtc.difference(last).inDays;
    var current = 0;
    if (gapToToday == 0 || gapToToday == 1) {
      current = 1;
      for (var i = sorted.length - 2; i >= 0; i--) {
        if (sorted[i + 1].difference(sorted[i]).inDays == 1) {
          current++;
        } else {
          break;
        }
      }
    }
    return StreakStats(currentStreakDays: current, longestStreakDays: longest);
  }

  /// 发行年份分布（忽略空日期或非法年份）。
  static List<YearBucket> releaseYearDistribution(List<Game> games) {
    final counts = <int, int>{};
    for (final g in games) {
      final m = RegExp(r'^(\d{4})').firstMatch(g.releaseDate.trim());
      if (m == null) continue;
      final y = int.tryParse(m.group(1)!);
      if (y != null && y >= 1980 && y <= 2100) {
        counts[y] = (counts[y] ?? 0) + 1;
      }
    }
    final years = counts.keys.toList()..sort((a, b) => b.compareTo(a));
    return [for (final y in years) YearBucket(year: y, count: counts[y]!)];
  }

  /// 个人评分分布（仅统计已评分作品，未评分作品单独计数）。
  static ({List<RatingBucket> buckets, int unratedCount})
      ratingDistribution(List<Game> games) {
    final defs = const <(String, double, double)>[
      ('9.0-10', 9.0, 10.01),
      ('8.0-8.9', 8.0, 9.0),
      ('7.0-7.9', 7.0, 8.0),
      ('6.0-6.9', 6.0, 7.0),
      ('< 6.0', 0.01, 6.0),
    ];
    final counts = List<int>.filled(defs.length, 0);
    var unrated = 0;
    for (final g in games) {
      if (g.userRating <= 0) {
        unrated++;
        continue;
      }
      for (var i = 0; i < defs.length; i++) {
        if (g.userRating >= defs[i].$2 && g.userRating < defs[i].$3) {
          counts[i]++;
          break;
        }
      }
    }
    return (
      buckets: [
        for (var i = 0; i < defs.length; i++)
          RatingBucket(
            label: defs[i].$1,
            minScore: defs[i].$2,
            maxScore: defs[i].$3 > 10 ? 10.0 : defs[i].$3 - 0.1,
            count: counts[i],
          ),
      ],
      unratedCount: unrated,
    );
  }
}

class StatsExportService {
  static const int kMaxRowsPerPage = 20;

  static Future<ui.Image?> _loadLocalImage(String path) async {
    final resolved = MediaPaths.instance.resolveStored(path);
    if (resolved.isEmpty) return null;
    final f = File(resolved);
    if (!f.existsSync()) return null;
    try {
      final bytes = await f.readAsBytes();
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 320,
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    } catch (_) {
      return null;
    }
  }

  static void _drawText(
    ui.Canvas canvas,
    String text,
    ui.Offset offset, {
    double fontSize = 16,
    ui.FontWeight weight = ui.FontWeight.w400,
    ui.Color color = const ui.Color(0xFF1A1D21),
    double maxWidth = 800,
    int? maxLines,
  }) {
    final pb = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        fontFamily: kAppFontFamily,
        fontSize: fontSize,
        fontWeight: weight,
        maxLines: maxLines,
        ellipsis: maxLines != null ? '…' : null,
      ),
    )
      ..pushStyle(ui.TextStyle(
        color: color,
        fontFamily: kAppFontFamily,
        fontSize: fontSize,
        fontWeight: weight,
      ))
      ..addText(text);
    final p = pb.build()..layout(ui.ParagraphConstraints(width: maxWidth));
    canvas.drawParagraph(p, offset);
  }

  static void _drawCoverBox(
    ui.Canvas canvas,
    ui.Rect rect,
    ui.Image? img, {
    required bool nsfw,
    required String nsfwMode,
  }) {
    final rrect = ui.RRect.fromRectAndRadius(rect, const ui.Radius.circular(10));
    canvas.save();
    canvas.clipRRect(rrect);
    canvas.drawRect(rect, ui.Paint()..color = const ui.Color(0xFFE7ECF3));

    final hideImage = nsfw && nsfwMode == 'placeholder';
    final blurImage = nsfw && nsfwMode == 'blur';

    if (img != null && !hideImage) {
      final src = ui.Rect.fromLTWH(
        0,
        0,
        img.width.toDouble(),
        img.height.toDouble(),
      );
      final paint = ui.Paint()..filterQuality = ui.FilterQuality.medium;
      if (blurImage) {
        paint.imageFilter = ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12);
      }
      canvas.drawImageRect(img, src, rect, paint);
    }
    if (hideImage || blurImage) {
      canvas.drawRect(
        rect,
        ui.Paint()
          ..color = hideImage
              ? const ui.Color(0xFF232833)
              : const ui.Color(0x66141619),
      );
      _drawText(
        canvas,
        hideImage ? 'R18 已隐藏' : 'R18 已模糊',
        ui.Offset(rect.left + 10, rect.center.dy - 10),
        fontSize: 13,
        weight: ui.FontWeight.w600,
        color: const ui.Color(0xFFFFFFFF),
        maxWidth: rect.width - 20,
        maxLines: 1,
      );
    }
    canvas.restore();
  }

  /// 导出周期回顾海报 PNG（含指标、连续游玩、Top 作品、厂商、标签及可选里程碑/收藏角色联动）。
  static Future<Uint8List> renderReviewPosterPng({
    required String periodLabel,
    required AggStats stats,
    required StreakStats streaks,
    required List<TagItem> tags,
    required List<DeveloperRetrospective> developers,
    List<FavoriteCharacter> favoriteCharacters = const [],
    MilestoneSnapshot? milestones,
  }) async {
    const width = 960;
    const height = 1120;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      const ui.Rect.fromLTWH(0, 0, 960, 1120),
    );

    // 净白典藏底色
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 960, 1120),
      ui.Paint()..color = const ui.Color(0xFFF8F9FB),
    );
    // 顶部细装饰条
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 960, 8),
      ui.Paint()..color = const ui.Color(0xFF0067C0),
    );

    _drawText(
      canvas,
      'KisakiGals · 游玩回顾海报',
      const ui.Offset(48, 38),
      fontSize: 30,
      weight: ui.FontWeight.w700,
      color: const ui.Color(0xFF141619),
      maxWidth: 860,
    );
    _drawText(
      canvas,
      '统计周期：$periodLabel',
      const ui.Offset(48, 82),
      fontSize: 16,
      color: const ui.Color(0xFF5A6577),
      maxWidth: 860,
    );

    // 4 格 KPI 卡片
    final kpis = [
      ('总游玩时长', fmtDuration(stats.totalSeconds)),
      ('游玩会话', '${stats.sessionCount} 次'),
      ('活跃天数', '${stats.activeDays} 天'),
      ('最长连续', '${streaks.longestStreakDays} 天'),
    ];
    for (var i = 0; i < kpis.length; i++) {
      final left = 48.0 + i * 218.0;
      final rect = ui.RRect.fromRectAndRadius(
        ui.Rect.fromLTWH(left, 128, 204, 102),
        const ui.Radius.circular(12),
      );
      canvas.drawRRect(rect, ui.Paint()..color = const ui.Color(0xFFFFFFFF));
      canvas.drawRRect(
        rect,
        ui.Paint()
          ..color = const ui.Color(0xFFE2E6ED)
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 1,
      );
      _drawText(
        canvas,
        kpis[i].$1,
        ui.Offset(left + 16, 146),
        fontSize: 13,
        color: const ui.Color(0xFF5A6577),
        maxWidth: 170,
      );
      _drawText(
        canvas,
        kpis[i].$2,
        ui.Offset(left + 16, 174),
        fontSize: 22,
        weight: ui.FontWeight.w700,
        color: const ui.Color(0xFF0067C0),
        maxWidth: 172,
        maxLines: 1,
      );
    }

    // Top 作品列表
    _drawText(
      canvas,
      '游玩时长排行 Top 6',
      const ui.Offset(48, 258),
      fontSize: 19,
      weight: ui.FontWeight.w700,
    );
    var y = 294.0;
    if (stats.topGames.isEmpty) {
      _drawText(
        canvas,
        '该周期内暂无游玩记录',
        ui.Offset(48, y),
        fontSize: 14,
        color: const ui.Color(0xFF6B7280),
      );
      y += 32;
    } else {
      final maxSec = math.max(1, stats.topGames.first.seconds);
      for (var i = 0; i < math.min(6, stats.topGames.length); i++) {
        final g = stats.topGames[i];
        _drawText(
          canvas,
          '${i + 1}. ${g.name}',
          ui.Offset(48, y),
          fontSize: 15,
          weight: ui.FontWeight.w600,
          maxWidth: 520,
          maxLines: 1,
        );
        _drawText(
          canvas,
          fmtDuration(g.seconds),
          ui.Offset(780, y),
          fontSize: 14,
          color: const ui.Color(0xFF0067C0),
          maxWidth: 130,
          maxLines: 1,
        );
        final barW = (g.seconds / maxSec) * 864.0;
        canvas.drawRRect(
          ui.RRect.fromRectAndRadius(
            ui.Rect.fromLTWH(48, y + 26, 864, 8),
            const ui.Radius.circular(4),
          ),
          ui.Paint()..color = const ui.Color(0xFFE6ECF5),
        );
        canvas.drawRRect(
          ui.RRect.fromRectAndRadius(
            ui.Rect.fromLTWH(48, y + 26, math.max(10, barW), 8),
            const ui.Radius.circular(4),
          ),
          ui.Paint()..color = const ui.Color(0xFF0067C0),
        );
        y += 50;
      }
    }

    // 厂商与标签
    final devTop = developers.take(5).map((d) {
      final avg = d.ratedCount > 0 ? ' · 均分 ${d.averageRating.toStringAsFixed(1)}' : '';
      return '${d.name}（${d.gameCount}部$avg）';
    }).join('   ');
    _drawText(
      canvas,
      '常玩厂商',
      const ui.Offset(48, 636),
      fontSize: 18,
      weight: ui.FontWeight.w700,
    );
    _drawText(
      canvas,
      devTop.isEmpty ? '暂无厂商统计' : devTop,
      const ui.Offset(48, 670),
      fontSize: 14,
      color: const ui.Color(0xFF334155),
      maxWidth: 864,
      maxLines: 3,
    );

    final tagLine = tags.take(12).map((t) => '#${t.name}').join('   ');
    _drawText(
      canvas,
      '高频标签',
      const ui.Offset(48, 756),
      fontSize: 18,
      weight: ui.FontWeight.w700,
    );
    _drawText(
      canvas,
      tagLine.isEmpty ? '暂无标签数据' : tagLine,
      const ui.Offset(48, 790),
      fontSize: 14,
      color: const ui.Color(0xFF0067C0),
      maxWidth: 864,
      maxLines: 3,
    );

    if (favoriteCharacters.isNotEmpty) {
      final charLine = favoriteCharacters
          .take(6)
          .map((c) => '${c.name}（${c.voiceActorLine}）')
          .join('  ·  ');
      _drawText(
        canvas,
        '收藏角色墙（共 ${favoriteCharacters.length} 位）',
        const ui.Offset(48, 880),
        fontSize: 17,
        weight: ui.FontWeight.w700,
      );
      _drawText(
        canvas,
        charLine,
        const ui.Offset(48, 912),
        fontSize: 14,
        color: const ui.Color(0xFF334155),
        maxWidth: 864,
        maxLines: 2,
      );
    }

    if (milestones != null && milestones.enabled) {
      _drawText(
        canvas,
        '已解锁里程碑：${milestones.unlockedCount} / ${milestones.entries.length}',
        const ui.Offset(48, 984),
        fontSize: 15,
        weight: ui.FontWeight.w600,
        color: const ui.Color(0xFF0F766E),
        maxWidth: 864,
      );
    }

    _drawText(
      canvas,
      '由 KisakiGals 本机离线生成 · ${fmtDate(DateTime.now())}',
      const ui.Offset(48, 1062),
      fontSize: 12,
      color: const ui.Color(0xFF8A94A6),
      maxWidth: 864,
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    return byteData!.buffer.asUint8List();
  }

  /// 导出单作分享卡 PNG（遵守 `nsfwMode`，并联动 KG-15 分项评分）。
  static Future<Uint8List> renderGameShareCardPng(
    Game game, {
    required String nsfwMode,
    List<RatingDimension> dimensions = RatingDimensionsStore.defaults,
  }) async {
    const width = 920;
    const height = 460;
    final img = game.coverPath.isNotEmpty
        ? await _loadLocalImage(game.coverPath)
        : null;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      const ui.Rect.fromLTWH(0, 0, 920, 460),
    );
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 920, 460),
      ui.Paint()..color = const ui.Color(0xFFF8F9FB),
    );
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(
        const ui.Rect.fromLTWH(24, 24, 872, 412),
        const ui.Radius.circular(14),
      ),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );

    _drawCoverBox(
      canvas,
      const ui.Rect.fromLTWH(48, 52, 230, 326),
      img,
      nsfw: game.nsfw,
      nsfwMode: nsfwMode,
    );
    img?.dispose();

    _drawText(
      canvas,
      game.displayName,
      const ui.Offset(304, 56),
      fontSize: 26,
      weight: ui.FontWeight.w700,
      maxWidth: 560,
      maxLines: 2,
    );
    if (game.name.isNotEmpty && game.name != game.displayName) {
      _drawText(
        canvas,
        game.name,
        const ui.Offset(304, 122),
        fontSize: 14,
        color: const ui.Color(0xFF6B7280),
        maxWidth: 560,
        maxLines: 1,
      );
    }
    final meta = [
      if (game.developer.isNotEmpty) game.developer,
      if (game.releaseDate.isNotEmpty) game.releaseDate,
      game.playStatus.label,
      '游玩 ${fmtDuration(game.totalSeconds)}',
    ].join('  ·  ');
    _drawText(
      canvas,
      meta,
      const ui.Offset(304, 152),
      fontSize: 14,
      color: const ui.Color(0xFF475569),
      maxWidth: 560,
      maxLines: 1,
    );

    final scoreLabel = game.userRating > 0
        ? '个人评分：${game.userRating.toStringAsFixed(1)} / 10'
        : '个人评分：未评分';
    _drawText(
      canvas,
      scoreLabel,
      const ui.Offset(304, 190),
      fontSize: 20,
      weight: ui.FontWeight.w700,
      color: const ui.Color(0xFF0067C0),
      maxWidth: 560,
    );

    if (game.subRatings.isNotEmpty) {
      final subLine = [
        for (final d in dimensions)
          if ((game.subRatings[d.key] ?? 0) > 0)
            '${d.label} ${game.subRatings[d.key]!.toStringAsFixed(1)}',
      ].join('   ');
      if (subLine.isNotEmpty) {
        _drawText(
          canvas,
          subLine,
          const ui.Offset(304, 228),
          fontSize: 13,
          color: const ui.Color(0xFF0F766E),
          maxWidth: 560,
          maxLines: 2,
        );
      }
    }

    _drawText(
      canvas,
      game.userReview.trim().isEmpty
          ? '（暂无短评）'
          : '「${game.userReview.trim()}」',
      const ui.Offset(304, 272),
      fontSize: 15,
      color: const ui.Color(0xFF1E293B),
      maxWidth: 560,
      maxLines: 4,
    );

    _drawText(
      canvas,
      'KisakiGals 单作分享卡 · ${fmtDate(DateTime.now())}',
      const ui.Offset(304, 396),
      fontSize: 12,
      color: const ui.Color(0xFF94A3B8),
      maxWidth: 560,
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    return byteData!.buffer.asUint8List();
  }

  /// 导出全库评分分页长图（限制单页最多 [pageSize] 行，严格控制单张位图内存上限）。
  static Future<List<Uint8List>> renderLibraryRatingTablePages(
    List<Game> games, {
    required String nsfwMode,
    int pageSize = kMaxRowsPerPage,
  }) async {
    final safePageSize = pageSize.clamp(5, 30);
    final sorted = List<Game>.of(games)
      ..sort((a, b) {
        final rCmp = b.userRating.compareTo(a.userRating);
        if (rCmp != 0) return rCmp;
        return b.totalSeconds.compareTo(a.totalSeconds);
      });

    final totalPages = math.max(1, (sorted.length / safePageSize).ceil());
    final pages = <Uint8List>[];

    for (var pageIdx = 0; pageIdx < totalPages; pageIdx++) {
      final start = pageIdx * safePageSize;
      final slice = sorted.isEmpty
          ? const <Game>[]
          : sorted.sublist(start, math.min(sorted.length, start + safePageSize));

      const width = 960;
      final height = 160 + math.max(1, slice.length) * 54;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(
        recorder,
        ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      );

      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        ui.Paint()..color = const ui.Color(0xFFF8F9FB),
      );

      _drawText(
        canvas,
        'KisakiGals 全库评分表（第 ${pageIdx + 1}/$totalPages 页 · 共 ${sorted.length} 部）',
        const ui.Offset(40, 32),
        fontSize: 22,
        weight: ui.FontWeight.w700,
        maxWidth: 880,
      );

      // 表头
      canvas.drawRect(
        const ui.Rect.fromLTWH(40, 78, 880, 36),
        ui.Paint()..color = const ui.Color(0xFFE9EEF6),
      );
      _drawText(canvas, '#', const ui.Offset(52, 87), fontSize: 13, weight: ui.FontWeight.w700, maxWidth: 40);
      _drawText(canvas, '作品名', const ui.Offset(96, 87), fontSize: 13, weight: ui.FontWeight.w700, maxWidth: 320);
      _drawText(canvas, '开发商', const ui.Offset(430, 87), fontSize: 13, weight: ui.FontWeight.w700, maxWidth: 160);
      _drawText(canvas, '状态', const ui.Offset(600, 87), fontSize: 13, weight: ui.FontWeight.w700, maxWidth: 70);
      _drawText(canvas, '时长', const ui.Offset(680, 87), fontSize: 13, weight: ui.FontWeight.w700, maxWidth: 110);
      _drawText(canvas, '评分', const ui.Offset(810, 87), fontSize: 13, weight: ui.FontWeight.w700, maxWidth: 90);

      if (slice.isEmpty) {
        _drawText(
          canvas,
          '游戏库为空',
          const ui.Offset(40, 128),
          fontSize: 15,
          color: const ui.Color(0xFF6B7280),
        );
      } else {
        for (var i = 0; i < slice.length; i++) {
          final g = slice[i];
          final y = 120.0 + i * 54.0;
          if (i.isOdd) {
            canvas.drawRect(
              ui.Rect.fromLTWH(40, y - 4, 880, 50),
              ui.Paint()..color = const ui.Color(0xFFFFFFFF),
            );
          }
          final title = (g.nsfw && nsfwMode == 'placeholder')
              ? '[R18] ${g.displayName}'
              : g.displayName;
          _drawText(canvas, '${start + i + 1}', ui.Offset(52, y + 8), fontSize: 13, color: const ui.Color(0xFF64748B), maxWidth: 40);
          _drawText(canvas, title, ui.Offset(96, y + 8), fontSize: 14, weight: ui.FontWeight.w600, maxWidth: 320, maxLines: 1);
          _drawText(canvas, g.developer.isEmpty ? '—' : g.developer, ui.Offset(430, y + 8), fontSize: 13, color: const ui.Color(0xFF475569), maxWidth: 160, maxLines: 1);
          _drawText(canvas, g.playStatus.label, ui.Offset(600, y + 8), fontSize: 13, color: const ui.Color(0xFF475569), maxWidth: 70);
          _drawText(canvas, fmtDuration(g.totalSeconds), ui.Offset(680, y + 8), fontSize: 13, color: const ui.Color(0xFF475569), maxWidth: 110);
          _drawText(
            canvas,
            g.userRating > 0 ? g.userRating.toStringAsFixed(1) : '未评分',
            ui.Offset(810, y + 8),
            fontSize: 14,
            weight: ui.FontWeight.w700,
            color: g.userRating > 0
                ? const ui.Color(0xFF0067C0)
                : const ui.Color(0xFF94A3B8),
            maxWidth: 90,
          );
        }
      }

      final picture = recorder.endRecording();
      final image = await picture.toImage(width, height);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      pages.add(byteData!.buffer.asUint8List());
    }

    return pages;
  }
}
