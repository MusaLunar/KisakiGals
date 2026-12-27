import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kisakigals/core/constants.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/providers.dart';
import 'package:kisakigals/ui/detail/edit_dialog.dart';
import 'package:kisakigals/ui/detail/game_detail_page.dart';
import 'package:kisakigals/ui/detail/play_path_tab.dart';
import 'package:kisakigals/ui/detail/rate_dialog.dart';
import 'package:kisakigals/ui/fluent/fluent_notices.dart';
import 'package:kisakigals/ui/fluent/fluent_theme.dart';
import 'package:kisakigals/ui/library/game_actions.dart';
import 'package:kisakigals/ui/shell/tabs.dart';

Widget _fluentHost({
  required Widget child,
  List<Override> overrides = const [],
}) {
  return ProviderScope(
    overrides: overrides,
    child: FluentApp(
      theme: buildFluentTheme(
        brightness: Brightness.light,
        preset: AccentPreset.azure,
        systemAccent: kDefaultWin11Azure,
        backdrop: BackdropEffectPref.solid,
      ),
      home: child,
    ),
  );
}

void main() {
  tearDown(() {
    NoticeCenter.instance.clear();
  });

  testWidgets('GameDetailPage shows R18 before score and Play Path tab',
      (tester) async {
    final g = Game(
      id: 7,
      name: 'DetailVN',
      nameCn: '详情作品',
      developer: 'Key',
      nsfw: true,
      userRating: 9.6,
      totalSeconds: 10800,
    );
    final nodes = [
      PlayPathNode(id: 1, gameId: 7, note: '第一章结局选择记录'),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gameProvider(7).overrideWith((ref) async => g),
          gameSourcesProvider(7).overrideWith((ref) async => const []),
          gameTagsProvider(7).overrideWith((ref) async => const []),
          playPathProvider(7).overrideWith((ref) async => nodes),
        ],
        child: const FluentApp(home: GameDetailPage(gameId: 7)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('详情作品'), findsWidgets);
    expect(find.text('R18'), findsWidgets);
    final r18Dx = tester.getTopLeft(find.text('R18').first).dx;
    final scoreDx = tester.getTopLeft(find.textContaining('9.6').first).dx;
    expect(r18Dx, lessThan(scoreDx));

    expect(find.text('游玩路径'), findsOneWidget);
    expect(find.text('第一章结局选择记录'), findsOneWidget);
  });

  testWidgets(
      'GameDetailPage switches tabs between Play Path, Archive/Tags, and Sessions/Saves',
      (tester) async {
    final g = Game(
      id: 8,
      name: 'Clannad Original',
      nameCn: '团子大家族',
      aliases: ['CLANNAD', 'クラナド'],
      developer: 'Key',
      releaseDate: '2004-04-28',
      summary: '光坂小镇上的家族与羁绊物语。',
      nsfw: false,
      playStatus: PlayStatus.played,
      userRating: 9.8,
      userReview: '神作无需多言。',
      totalSeconds: 14400,
      savePath: r'D:\Saves\Clannad',
      firstPlayedAt: DateTime(2026, 1, 10),
      lastPlayedAt: DateTime(2026, 11, 10),
    )..sessionCount = 4;

    final sources = [
      SourceRecord(
        gameId: 8,
        source: KisakiSources.vndb,
        sourceId: 'v4',
        rating: 9.1,
        voteCount: 12000,
      ),
    ];
    final tags = [
      TagItem(name: '纯爱', weight: 3.0, source: KisakiSources.vndb),
      TagItem(name: '催泪', weight: 2.8, source: KisakiSources.bangumi),
    ];

    final container = ProviderContainer(
      overrides: [
        gameProvider(8).overrideWith((ref) async => g),
        gameSourcesProvider(8).overrideWith((ref) async => sources),
        gameTagsProvider(8).overrideWith((ref) async => tags),
        playPathProvider(8).overrideWith((ref) async => const []),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: FluentApp(
          theme: buildFluentTheme(
            brightness: Brightness.light,
            preset: AccentPreset.azure,
            systemAccent: kDefaultWin11Azure,
            backdrop: BackdropEffectPref.solid,
          ),
          home: const GameDetailPage(gameId: 8),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(BreadcrumbBar<String>), findsOneWidget);
    expect(find.byType(CommandBar), findsOneWidget);
    expect(find.text('游玩路径'), findsOneWidget);
    expect(find.text('资料与标签'), findsOneWidget);
    expect(find.text('记录与存档'), findsOneWidget);

    // 切换到「记录与存档」
    await tester.tap(find.text('记录与存档'));
    await tester.pumpAndSettle();
    expect(find.textContaining('4.0 小时'), findsWidgets);
    expect(find.text(r'D:\Saves\Clannad'), findsOneWidget);

    // 切换到「资料与标签」并点击标签筛选跳转
    await tester.tap(find.text('资料与标签'));
    await tester.pumpAndSettle();
    expect(find.text('光坂小镇上的家族与羁绊物语。'), findsOneWidget);
    expect(find.text('CLANNAD'), findsOneWidget);
    expect(find.text('VNDB'), findsOneWidget);
    expect(find.text('#纯爱'), findsOneWidget);

    await tester.ensureVisible(find.text('#纯爱'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('#纯爱'));
    await tester.pumpAndSettle();

    expect(container.read(libraryFilterProvider).tag, '纯爱');
    expect(container.read(tabIndexProvider), Tabs.library);
  });

  testWidgets(
      'PlayPathTab displays F12 hotkey, authors notes with image, opens lightbox, edits, and deletes',
      (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('kisaki_playpath_ui_');
    addTearDown(() {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    // 1x1 valid PNG bytes
    final imgFile = File('${tempDir.path}/shot.png')
      ..writeAsBytesSync(const [
        137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0,
        1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 10, 73, 68,
        65, 84, 120, 156, 99, 0, 1, 0, 0, 5, 0, 1, 13, 10, 45, 180, 0, 0, 0,
        0, 73, 69, 78, 68, 174, 66, 96, 130,
      ]);

    final game = Game(id: 15, name: 'PlayPathTest', nameCn: '路径测试作');
    String? addedNote;
    String? addedImage;
    String? updatedNote;
    int? deletedNodeId;

    final existingNode = PlayPathNode(
      id: 99,
      gameId: 15,
      imagePath: imgFile.path,
      note: '旧分支笔记',
      createdAt: DateTime(2026, 11, 15, 10, 30),
    );

    await tester.pumpWidget(
      _fluentHost(
        overrides: [
          playPathProvider(15).overrideWith((ref) async => [existingNode]),
        ],
        child: ScaffoldPage(
          content: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: PlayPathTab(
              game: game,
              pickImageFile: () async => imgFile.path,
              onAddNode: (note, imagePath) async {
                addedNote = note;
                addedImage = imagePath;
              },
              onUpdateNode: (node) async {
                updatedNote = node.note;
              },
              onDeleteNode: (nodeId) async {
                deletedNodeId = nodeId;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('F12'), findsWidgets);
    expect(find.text('游戏内截图快捷键'), findsOneWidget);
    expect(find.text('导入截图'), findsOneWidget);
    expect(find.text('添加记录'), findsOneWidget);
    expect(find.text('旧分支笔记'), findsOneWidget);

    // 1. Authoring note + image import
    await tester.enterText(find.byType(TextBox).first, '第二章新路线');
    await tester.tap(find.text('导入截图'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加记录'));
    await tester.pumpAndSettle();

    expect(addedNote, '第二章新路线');
    expect(addedImage, imgFile.path);

    // 2. Click thumbnail -> opens showFluentLightboxDialog
    await tester.tap(find.byKey(const ValueKey('playpath-thumb-99')));
    await tester.pumpAndSettle();
    expect(find.byType(ContentDialog), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    // 3. Edit node
    await tester.tap(find.byKey(const ValueKey('playpath-edit-99')));
    await tester.pumpAndSettle();
    expect(find.byType(ContentDialog), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(ContentDialog),
        matching: find.byType(TextBox),
      ),
      '已修改分支笔记',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(updatedNote, '已修改分支笔记');

    // 4. Delete node with confirmation
    await tester.tap(find.byKey(const ValueKey('playpath-delete-99')));
    await tester.pumpAndSettle();
    expect(find.text('删除游玩记录'), findsOneWidget);
    await tester.tap(find.widgetWithText(Button, '删除').last);
    await tester.pumpAndSettle();
    expect(deletedNodeId, 99);
    NoticeCenter.instance.clear();
  });

  testWidgets('showRateGameDialog updates rating, review, and bumps library',
      (tester) async {
    final game = Game(
      id: 21,
      name: 'RateVN',
      nameCn: '评分测试作',
      playStatus: PlayStatus.wish,
      userRating: 7.5,
      userReview: '初始短评',
    );
    Game? savedGame;
    bool? dialogResult;
    int libVersion = 0;

    await tester.pumpWidget(
      _fluentHost(
        child: Consumer(
          builder: (context, ref, _) {
            libVersion = ref.watch(libraryVersionProvider);
            return ScaffoldPage(
              content: Center(
                child: FilledButton(
                  onPressed: () async {
                    dialogResult = await showRateGameDialog(
                      context,
                      ref,
                      game,
                      sources: const [],
                      onSave: (g) async {
                        savedGame = g;
                      },
                    );
                  },
                  child: const Text('打开评分'),
                ),
              ),
            );
          },
        ),
      ),
    );

    await tester.tap(find.text('打开评分'));
    await tester.pumpAndSettle();

    expect(find.byType(ContentDialog), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    expect(find.text('7.5 / 10'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('rate-inc-btn')));
    await tester.pump();
    expect(find.text('7.6 / 10'), findsOneWidget);

    await tester.enterText(find.byType(TextBox), '剧情反转精彩');
    await tester.tap(find.text('保存评分'));
    await tester.pumpAndSettle();

    expect(dialogResult, isTrue);
    expect(savedGame?.userRating, 7.6);
    expect(savedGame?.userReview, '剧情反转精彩');
    expect(savedGame?.playStatus, PlayStatus.played);
    expect(libVersion, 1);
    expect(NoticeCenter.instance.items.last.message, contains('已保存评分'));
    NoticeCenter.instance.clear();
  });

  testWidgets(
      'showRateGameDialog does not mutate game in-place when onSave fails',
      (tester) async {
    final game = Game(
      id: 22,
      name: 'FailRateVN',
      nameCn: '失败不改原对象',
      playStatus: PlayStatus.wish,
      userRating: 6.0,
      userReview: '原始短评',
    );
    bool? dialogResult;

    await tester.pumpWidget(
      _fluentHost(
        child: Consumer(
          builder: (context, ref, _) => ScaffoldPage(
            content: Center(
              child: FilledButton(
                onPressed: () async {
                  dialogResult = await showRateGameDialog(
                    context,
                    ref,
                    game,
                    sources: const [],
                    onSave: (_) async {
                      throw StateError('db write failed');
                    },
                  );
                },
                child: const Text('打开评分'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开评分'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('rate-inc-btn')));
    await tester.pump();
    await tester.enterText(find.byType(TextBox), '不应写入的短评');
    await tester.tap(find.text('保存评分'));
    await tester.pumpAndSettle();

    expect(dialogResult, isNull);
    expect(game.userRating, 6.0);
    expect(game.userReview, '原始短评');
    expect(game.playStatus, PlayStatus.wish);
    expect(NoticeCenter.instance.items.last.error, isTrue);
    expect(NoticeCenter.instance.items.last.message, contains('保存评分失败'));
    NoticeCenter.instance.clear();
  });

  testWidgets(
      'showEditGameDialog shows anchor bar, Expanders, and saves edited fields',
      (tester) async {
    final game = Game(
      id: 33,
      name: 'EditVN',
      nameCn: '编辑原名',
      aliases: ['Alias1'],
      developer: 'OldDev',
      releaseDate: '2025-01-01',
      summary: '旧简介',
      playStatus: PlayStatus.wish,
      nsfw: false,
      isFavorite: false,
      localeMode: 'none',
    );
    Game? savedGame;
    bool? dialogResult;
    int libVersion = 0;

    await tester.pumpWidget(
      _fluentHost(
        child: Consumer(
          builder: (context, ref, _) {
            libVersion = ref.watch(libraryVersionProvider);
            return ScaffoldPage(
              content: Center(
                child: FilledButton(
                  onPressed: () async {
                    dialogResult = await showEditGameDialog(
                      context,
                      ref,
                      game,
                      loadSources: (_) async => const [],
                      loadTags: (_) async => const [],
                      onSave: (g) async {
                        savedGame = g;
                      },
                    );
                  },
                  child: const Text('打开编辑'),
                ),
              ),
            );
          },
        ),
      ),
    );

    await tester.tap(find.text('打开编辑'));
    await tester.pumpAndSettle();

    expect(find.byType(ContentDialog), findsOneWidget);
    expect(find.text('基本信息'), findsWidgets);
    expect(find.text('启动与目录'), findsWidgets);
    expect(find.text('存档与备份'), findsWidgets);
    expect(find.text('封面与背景'), findsWidgets);
    expect(find.byType(Expander), findsNWidgets(4));
    expect(find.byType(ComboBox<PlayStatus>), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('edit-name-cn')),
      '编辑后中文名',
    );
    await tester.enterText(
      find.byKey(const ValueKey('edit-aliases')),
      '别名甲, 别名乙',
    );
    await tester.tap(find.byKey(const ValueKey('edit-nsfw-switch')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('edit-le-switch')), findsNothing);

    // Anchor jump to 封面与背景
    await tester.tap(find.byKey(const ValueKey('edit-anchor-media')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('保存修改'));
    await tester.pumpAndSettle();

    expect(dialogResult, isTrue);
    expect(savedGame?.nameCn, '编辑后中文名');
    expect(savedGame?.aliases, ['别名甲', '别名乙']);
    expect(savedGame?.nsfw, isTrue);
    expect(savedGame?.localeMode, 'none');
    expect(savedGame?.useLocaleEmulator, isFalse);
    expect(libVersion, 1);
    NoticeCenter.instance.clear();
  });

  testWidgets(
      'GameDetailPage three-dots menu toggles LE region launch switch',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final g = Game(
      id: 34,
      name: 'LeToggleVN',
      nameCn: '转区开关测试',
      localeMode: 'none',
    );

    await tester.pumpWidget(
      _fluentHost(
        overrides: [
          gameProvider(34).overrideWith((ref) async => g),
          gameSourcesProvider(34).overrideWith((ref) async => const []),
          gameTagsProvider(34).overrideWith((ref) async => const []),
          playPathProvider(34).overrideWith((ref) async => const []),
        ],
        child: const GameDetailPage(gameId: 34),
      ),
    );
    await tester.pumpAndSettle();

    // 主工具栏不再平铺 LE 转区启动按钮
    expect(find.text('LE 转区启动'), findsNothing);

    // 点击详情页「...」三点溢出菜单
    final moreBtn = find
        .descendant(
          of: find.byType(CommandBar),
          matching: find.byIcon(WindowsIcons.more),
        )
        .hitTestable();
    await tester.tap(moreBtn.last);
    await tester.pumpAndSettle();

    final toggleItem = find.byKey(const ValueKey('detail_le_toggle_item'));
    expect(toggleItem, findsOneWidget);
    final untopmostItem =
        find.byKey(const ValueKey('detail_untopmost_toggle_item'));
    expect(untopmostItem, findsOneWidget);
    final magpieItem = find.byKey(const ValueKey('detail_magpie_toggle_item'));
    expect(magpieItem, findsOneWidget);
    final magpiePresetItem =
        find.byKey(const ValueKey('detail_magpie_preset_item'));
    expect(magpiePresetItem, findsOneWidget);
    // 取消游戏置顶位于 LE 转区启动正下方，Magpie 超分位于其下
    expect(
      tester.getTopLeft(untopmostItem).dy,
      greaterThan(tester.getTopLeft(toggleItem).dy),
    );
    expect(
      tester.getTopLeft(magpieItem).dy,
      greaterThan(tester.getTopLeft(untopmostItem).dy),
    );

    final switchWidget = tester.widget<ToggleSwitch>(
      find.byKey(const ValueKey('detail_le_toggle_switch')),
    );
    expect(switchWidget.checked, isFalse);
    final untopmostSwitchOff = tester.widget<ToggleSwitch>(
      find.byKey(const ValueKey('detail_untopmost_toggle_switch')),
    );
    expect(untopmostSwitchOff.checked, isFalse);
    final magpieSwitchOff = tester.widget<ToggleSwitch>(
      find.byKey(const ValueKey('detail_magpie_toggle_switch')),
    );
    expect(magpieSwitchOff.checked, isFalse);

    // 点击 Magpie 超分开关
    await tester.tap(magpieItem);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ToggleSwitch>(
            find.byKey(const ValueKey('detail_magpie_toggle_switch')),
          )
          .checked,
      isTrue,
    );
    await tester.tap(magpieItem);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ToggleSwitch>(
            find.byKey(const ValueKey('detail_magpie_toggle_switch')),
          )
          .checked,
      isFalse,
    );

    // 点击取消游戏置顶开关
    await tester.tap(untopmostItem);
    await tester.pumpAndSettle();
    final untopmostSwitchOn = tester.widget<ToggleSwitch>(
      find.byKey(const ValueKey('detail_untopmost_toggle_switch')),
    );
    expect(untopmostSwitchOn.checked, isTrue);

    await tester.tap(untopmostItem);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ToggleSwitch>(
            find.byKey(const ValueKey('detail_untopmost_toggle_switch')),
          )
          .checked,
      isFalse,
    );

    // 点击菜单内开关条目启用 LE 转区
    await tester.tap(toggleItem);
    await tester.pumpAndSettle();
    expect(g.localeMode, 'japanese');
    expect(g.useLocaleEmulator, isTrue);
    final switchWidgetOn = tester.widget<ToggleSwitch>(
      find.byKey(const ValueKey('detail_le_toggle_switch')),
    );
    expect(switchWidgetOn.checked, isTrue);

    // 再次点击开关条目关闭 LE 转区
    await tester.tap(toggleItem);
    await tester.pumpAndSettle();
    expect(g.localeMode, 'none');
    expect(g.useLocaleEmulator, isFalse);
    final switchWidgetOff = tester.widget<ToggleSwitch>(
      find.byKey(const ValueKey('detail_le_toggle_switch')),
    );
    expect(switchWidgetOff.checked, isFalse);

    // 点击超分档位打开分组预设选择对话框并选择档位
    await tester.tap(magpiePresetItem);
    await tester.pumpAndSettle();
    expect(find.textContaining('选择超分档位'), findsOneWidget);
    expect(find.text('跟随插件默认'), findsOneWidget);
    expect(find.text('超高档位（4060 台式机平衡）'), findsOneWidget);
    await tester.tap(find.text('超高档位（4060 台式机平衡）'));
    await tester.pumpAndSettle();
    expect(find.textContaining('选择超分档位'), findsNothing);
    expect(NoticeCenter.instance.items.last.message, contains('超高档位'));
    NoticeCenter.instance.clear();
  });

  testWidgets(
      'GameDetailPage status RadioMenuFlyoutItem closes flyout without popping page route',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final g = Game(
      id: 77,
      name: 'StatusTestVN',
      nameCn: '状态菜单测试作品',
      playStatus: PlayStatus.playing,
    );

    await tester.pumpWidget(
      _fluentHost(
        overrides: [
          gameProvider(77).overrideWith((ref) async => g),
          gameSourcesProvider(77).overrideWith((ref) async => const []),
          gameTagsProvider(77).overrideWith((ref) async => const []),
          playPathProvider(77).overrideWith((ref) async => const []),
        ],
        child: Builder(
          builder: (context) => ScaffoldPage(
            content: Center(
              child: FilledButton(
                onPressed: () => pushFluentPage(
                  context,
                  (_) => const GameDetailPage(gameId: 77),
                ),
                child: const Text('打开详情页'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开详情页'));
    await tester.pumpAndSettle();
    expect(find.byType(GameDetailPage), findsOneWidget);

    await tester.tap(find.text('在玩').first);
    await tester.pumpAndSettle();
    expect(find.byType(MenuFlyout), findsOneWidget);

    await tester.tap(find.text('玩过').last);
    await tester.pumpAndSettle();

    // Flyout closes cleanly, while GameDetailPage remains mounted on Navigator stack.
    expect(find.byType(MenuFlyout), findsNothing);
    expect(find.byType(GameDetailPage), findsOneWidget);
    NoticeCenter.instance.clear();
  });

  testWidgets(
      'showRateGameDialog expands sub-ratings lazily and fills weighted score',
      (tester) async {
    final game = Game(
      id: 23,
      name: 'SubRateVN',
      nameCn: '分项评分测试作',
      userRating: 7.0,
      subRatings: {'story': 9.0, 'character': 8.0},
    );
    Game? saved;

    await tester.pumpWidget(
      _fluentHost(
        child: Consumer(
          builder: (context, ref, _) => ScaffoldPage(
            content: Center(
              child: FilledButton(
                onPressed: () async {
                  await showRateGameDialog(
                    context,
                    ref,
                    game,
                    sources: const [],
                    onSave: (g) async => saved = g,
                  );
                },
                child: const Text('打开分项评分'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开分项评分'));
    await tester.pumpAndSettle();

    expect(find.text('按权重填入总分'), findsOneWidget);
    await tester.ensureVisible(find.text('按权重填入总分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按权重填入总分'));
    await tester.pump();
    // story 9.0*1.5 + character 8.0*1.3 = 23.9 / 2.8 = 8.535 -> 8.5
    expect(find.text('8.5 / 10'), findsOneWidget);

    await tester.tap(find.text('保存评分'));
    await tester.pumpAndSettle();
    expect(saved?.userRating, 8.5);
    expect(saved?.subRatings['story'], 9.0);
    NoticeCenter.instance.clear();
  });
}
