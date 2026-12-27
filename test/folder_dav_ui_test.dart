import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kisakigals/data/game_repository.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/data/settings_store.dart';
import 'package:kisakigals/services/device.dart';
import 'package:kisakigals/services/folder_import.dart';
import 'package:kisakigals/services/webdav_sync.dart';
import 'package:kisakigals/ui/add/folder_import_dialog.dart';
import 'package:kisakigals/ui/fluent/fluent_theme.dart';
import 'package:kisakigals/ui/settings/webdav_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _UnusedDb extends Fake implements Database {}

class _Repo extends GameRepository {
  _Repo() : super(_UnusedDb());
  @override
  Future<List<Game>> allGames() async => [Game(id: 1, name: '原有作品')];
}

Widget host(Widget child) => FluentApp(
      theme: buildFluentTheme(
          brightness: Brightness.light,
          preset: AccentPreset.azure,
          systemAccent: kDefaultWin11Azure,
          backdrop: BackdropEffectPref.solid),
      home: ScaffoldPage(content: Center(child: child)),
    );
void main() {
  testWidgets('免费服务引导、切换服务清空密码、加密及自建说明', (tester) async {
    final service = DavSync(SettingsStore(_UnusedDb()), '');
    addTearDown(service.dispose);
    await tester.pumpWidget(host(WebDavSettings(service)));
    await tester.tap(find.text('配置 WebDAV · 免费渠道'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第三方应用管理'), findsOneWidget);
    await tester.enterText(
        find
            .descendant(of: find.byType(PasswordBox), matching: find.byType(EditableText))
            .first,
        'test-only');
    for (final provider in ['Nextcloud', 'InfiniCLOUD', '自建 WebDAV', '自定义']) {
      await tester.tap(find.text(provider));
      await tester.pumpAndSettle();
      expect(find.text('test-only'), findsNothing);
      if (provider == '自建 WebDAV') expect(find.text('复制示例命令'), findsOneWidget);
    }
    await tester.ensureVisible(find.text('端到端加密'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('端到端加密'));
    await tester.pumpAndSettle();
    expect(find.byType(PasswordBox), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
  testWidgets('待确认游戏可编辑标题和启动程序、关联已有记录', (tester) async {
    final repo = _Repo();
    final prefs = SettingsStore(repo.db);
    final importer = FolderImporter(repo, prefs, PathRelocator(prefs, repo));
    addTearDown(importer.dispose);
    final candidate =
        ImportCandidate('test', ['first.exe', 'second.exe'], '新作品', '0', true);
    importer.pending[candidate.key] = candidate;
    await tester.pumpWidget(host(FolderImportDialog(importer, const [])));
    await tester.pumpAndSettle();
    await tester.tap(find.text('校对 / 关联'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('second.exe').first);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('原有作品').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认关联'));
    await tester.pumpAndSettle();
    expect(candidate.link?.id, 1);
    expect(candidate.exe, 'second.exe');
    expect(candidate.selected, true);
    expect(tester.takeException(), isNull);
  });
}
