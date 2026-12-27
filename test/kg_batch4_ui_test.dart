import 'dart:typed_data';

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter_test/flutter_test.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/services/character_wall_service.dart';
import 'package:kisakigals/services/rating_milestone_service.dart';
import 'package:kisakigals/services/stats_export_service.dart';
import 'package:kisakigals/ui/fluent/fluent_theme.dart';

void main() {
  testWidgets('KG-15 RatingRadarChart 正常渲染且不溢出', (tester) async {
    await tester.pumpWidget(
      FluentApp(
        theme: buildFluentTheme(
          brightness: Brightness.light,
          preset: AccentPreset.azure,
          systemAccent: kDefaultWin11Azure,
          backdrop: BackdropEffectPref.solid,
        ),
        home: const Center(
          child: RatingRadarChart(
            dimensions: RatingDimensionsStore.defaults,
            scores: {
              'story': 9.2,
              'character': 9.5,
              'art': 8.5,
              'music': 9.0,
              'direction': 8.8,
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(RatingRadarChart), findsOneWidget);
  });

  testWidgets('KG-09 本机 Canvas 导出回顾海报、单作分享卡与全库分页评分表 PNG',
      (tester) async {
    bool isPng(Uint8List bytes) =>
        bytes.length > 32 &&
        bytes[0] == 137 &&
        bytes[1] == 80 &&
        bytes[2] == 78 &&
        bytes[3] == 71;

    await tester.runAsync(() async {
      final games = [
        for (var i = 1; i <= 25; i++)
          Game(
            id: i,
            name: 'Game $i',
            nameCn: '测试作品 $i',
            developer: '测试厂商',
            nsfw: i.isEven,
            userRating: i <= 20 ? 8.5 : 0,
            userReview: '中文评价测试',
            totalSeconds: i * 1800,
            subRatings: const {'story': 9.0, 'character': 8.5, 'music': 8.0},
          ),
      ];

      final poster = await StatsExportService.renderReviewPosterPng(
        periodLabel: '2026-01-01 至 2026-12-31',
        stats: AggStats(
          totalSeconds: 72000,
          sessionCount: 18,
          activeDays: 12,
          topGames: [TopGame(1, '测试作品 1', 14400)],
        ),
        streaks: const StreakStats(currentStreakDays: 3, longestStreakDays: 7),
        tags: [TagItem(name: '纯爱', weight: 10), TagItem(name: '催泪', weight: 8)],
        developers: [
          DeveloperRetrospective(
            name: '测试厂商',
            gameCount: 25,
            ratedCount: 20,
            averageRating: 8.5,
            totalSeconds: 72000,
            games: games,
          ),
        ],
      );
      expect(isPng(poster), isTrue);

      final card = await StatsExportService.renderGameShareCardPng(
        games[1], // nsfw == true
        nsfwMode: 'placeholder',
      );
      expect(isPng(card), isTrue);

      // 25 部作品按每页 20 部应拆分为 2 张 PNG，控制单图内存占用
      final pages = await StatsExportService.renderLibraryRatingTablePages(
        games,
        nsfwMode: 'blur',
        pageSize: 20,
      );
      expect(pages, hasLength(2));
      expect(isPng(pages[0]), isTrue);
      expect(isPng(pages[1]), isTrue);
    });
  });
}
