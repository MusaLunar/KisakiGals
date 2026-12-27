import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kisakigals/data/models.dart';
import 'package:kisakigals/services/game_launch_service.dart';
import 'package:kisakigals/services/ludusavi_manifest.dart';
import 'package:kisakigals/services/save_backup.dart';
import 'package:kisakigals/services/save_dir_detector.dart';
import 'package:path/path.dart' as p;

void main() {
  group('KG-08 Ludusavi 离线清单解析与存档探测', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('kg08_manifest_');
    });

    tearDown(() {
      LudusaviManifestService.instance.clearUserManifest();
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('支持解析标准 YAML 与 JSON 清单并展开占位符', () {
      const yaml = '''
"Test Galgame":
  steam:
    id: 555123
  files:
    "<winDocuments>/StudioX/TestGal/savedata":
      tags:
        - save
''';
      final rules = LudusaviManifestService.parseManifestText(yaml);
      expect(rules, hasLength(1));
      expect(rules.single.title, 'Test Galgame');
      expect(rules.single.steamId, '555123');
      expect(
        rules.single.filePaths.single,
        '<winDocuments>/StudioX/TestGal/savedata',
      );

      final resolved = LudusaviManifestService.resolveTemplate(
        rules.single.filePaths.single,
        gameDir: p.join(temp.path, 'game'),
        env: {'USERPROFILE': temp.path},
      );
      expect(
        resolved,
        p.normalize(p.join(temp.path, 'Documents', 'StudioX', 'TestGal', 'savedata')),
      );
    });

    test('SaveDirDetector 融合用户本地 Ludusavi 清单候选', () async {
      final gameDir = Directory(p.join(temp.path, 'game'))..createSync();
      final saveDir = Directory(p.join(gameDir.path, 'custom_slot'))
        ..createSync();
      File(p.join(saveDir.path, 'slot1.sav')).writeAsStringSync('data');

      final manifestFile = File(p.join(temp.path, 'manifest.json'));
      manifestFile.writeAsStringSync(jsonEncode({
        'Custom Visual Novel': {
          'steam': {'id': 998877},
          'files': {
            '<base>/custom_slot': {'tags': ['save']}
          }
        }
      }));

      final candidates = await SaveDirDetector.detect(
        Game(name: 'Custom Visual Novel', directory: gameDir.path),
        steamAppId: '998877',
        manifestPath: manifestFile.path,
      );
      expect(
        candidates.any((c) =>
            p.equals(c.path, saveDir.path) && c.reason.contains('Ludusavi')),
        isTrue,
      );
    });
  });

  group('KG-08 快照锁定、备注与连续 15 次自动备份保护', () {
    late Directory root;
    late Directory saveDir;
    late SaveBackupService svc;

    setUp(() {
      root = Directory.systemTemp.createTempSync('kg08_backup_');
      saveDir = Directory(p.join(root.path, 'game_save'))..createSync();
      File(p.join(saveDir.path, 'save01.dat')).writeAsStringSync('original');
      svc = SaveBackupService(root.path);
    });

    tearDown(() {
      GameLaunchService.preLaunchCloudSavePrompt = null;
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    test('连续创建 15 次自动备份后仍完整保留手动快照和锁定快照', () async {
      final manualName = await svc.backup(
        1,
        saveDir.path,
        auto: false,
        note: '真结局前手动存档',
      );
      final lockedAutoName = await svc.backup(
        1,
        saveDir.path,
        auto: true,
        keep: 5,
        note: '锁定的关键节点',
        locked: true,
      );

      for (var i = 0; i < 15; i++) {
        await svc.backup(1, saveDir.path, auto: true, keep: 5);
      }

      final entries = svc.list(1);
      final manualEntry = entries.firstWhere((e) => e.name == manualName);
      final lockedEntry = entries.firstWhere((e) => e.name == lockedAutoName);
      expect(manualEntry.note, '真结局前手动存档');
      expect(manualEntry.auto, isFalse);
      expect(lockedEntry.locked, isTrue);
      expect(lockedEntry.note, '锁定的关键节点');

      // 未锁定的自动备份应被裁剪至 keep=5
      final unlockedAutos =
          entries.where((e) => e.auto && !e.locked && !e.fromCloud).toList();
      expect(unlockedAutos.length, 5);

      // 备注与锁定状态可修改并持久化
      svc.setNote(1, manualName, '更新后的备注');
      svc.setLocked(1, manualName, true);
      final refreshed = svc.list(1).firstWhere((e) => e.name == manualName);
      expect(refreshed.note, '更新后的备注');
      expect(refreshed.locked, isTrue);
    });

    test('启动前发现较新云端快照时触发提醒；拒绝恢复后本机存档文件原样不变', () async {
      // 模拟较新的云端快照（晚于本机存档 1 小时）
      final cloudDir = Directory(p.join(root.path, 'saves', '7', 'dav-newer001'))
        ..createSync(recursive: true);
      File(p.join(cloudDir.path, 'save01.dat')).writeAsStringSync('cloud-v2');
      File(p.join(cloudDir.path, 'backup.json')).writeAsStringSync(jsonEncode({
        'time': DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
        'source': '',
        'webdav': true,
        'auto': false,
        'note': '另一台电脑的新进度',
        'bytes': 8,
        'files': [
          {'rel': 'save01.dat'}
        ],
      }));

      final newer = svc.latestNewerCloudSnapshot(7, saveDir.path);
      expect(newer, isNotNull);
      expect(newer!.fromCloud, isTrue);
      expect(newer.note, '另一台电脑的新进度');

      var prompted = false;
      GameLaunchService.preLaunchCloudSavePrompt =
          (game, snap, localMtime) async {
        prompted = true;
        expect(snap.name, 'dav-newer001');
        // 用户选择拒绝云端恢复、保留本机并继续启动
        return PreLaunchCloudSaveAction.continueLaunch;
      };

      final action = await GameLaunchService.checkPreLaunchCloudSave(
        Game(id: 7, name: 'TestGame', savePath: saveDir.path),
        backupService: svc,
      );
      expect(prompted, isTrue);
      expect(action, PreLaunchCloudSaveAction.continueLaunch);
      // 验证本机存档文件保持原样，未被静默覆写
      expect(
        File(p.join(saveDir.path, 'save01.dat')).readAsStringSync(),
        'original',
      );
    });
  });
}
