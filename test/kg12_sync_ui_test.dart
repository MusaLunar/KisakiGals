import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kisakigals/services/webdav_merge.dart';
import 'package:kisakigals/ui/settings/webdav_settings.dart';

void main() {
  testWidgets('KG-12 集中冲突处理弹窗支持批量选择后逐条覆写并提交', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final conflicts = [
      const DavConflict('c1', '作品 A', '评分', '8.0', '9.0'),
      const DavConflict('c2', '作品 B', '短评', '本机短评', '云端短评'),
    ];
    Map<String, bool>? result;

    await tester.pumpWidget(
      FluentApp(
        home: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () async {
                result = await showDialog<Map<String, bool>>(
                  context: context,
                  builder: (_) =>
                      DavConflictCenterDialog(conflicts: conflicts),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    // 批量选择：全部使用云端 (false)
    await tester.tap(find.byKey(const ValueKey('conflict_batch_cloud')));
    await tester.pumpAndSettle();

    // 逐条覆写第 2 项回「保留本机」(true)
    final secondLocal = find.byKey(const ValueKey('conflict_local_1'));
    await tester.ensureVisible(secondLocal);
    await tester.tap(secondLocal);
    await tester.pumpAndSettle();

    // 提交决策
    await tester.tap(find.byKey(const ValueKey('conflict_apply_btn')));
    await tester.pumpAndSettle();

    expect(result, {'c1': false, 'c2': true});
  });
}
