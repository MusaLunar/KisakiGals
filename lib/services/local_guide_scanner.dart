/// 本地攻略与说明文档发现器（KG-10）。
///
/// 安全约束：
/// - 严格限定在游戏目录内（最大深度 2，上限 300 项，不跟随符号链接）；
/// - 严格只读：只列举文本/文档文件，绝不自动执行任何文件，仅由用户点击后打开。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

class LocalGuideFile {
  final String path;
  final String name;
  final String category; // 攻略 | 说明 | 文档
  final int bytes;

  const LocalGuideFile({
    required this.path,
    required this.name,
    required this.category,
    required this.bytes,
  });
}

class LocalGuideScanner {
  static const _allowedExt = {'.txt', '.md', '.pdf', '.html', '.htm', '.rtf'};
  static const _guideHints = [
    '攻略',
    'walkthrough',
    'guide',
    'route',
    '分支',
    '全cg',
    '结局',
    'チャート',
    '攻略チャート',
    'flowchart',
  ];
  static const _readmeHints = [
    'readme',
    'read_me',
    'manual',
    '说明',
    '說明',
    '必看',
    'faq',
    'help',
    'はじめにお読みください',
    'お読みください',
  ];

  /// 扫描 [gameDir] 内的本地攻略与说明文档；目录不存在或无文档时返回空列表。
  static Future<List<LocalGuideFile>> scan(String gameDir) async {
    final trimmed = gameDir.trim();
    if (trimmed.isEmpty) return const [];
    final root = Directory(trimmed);
    if (!await root.exists()) return const [];

    final out = <LocalGuideFile>[];
    final queue = <({Directory dir, int depth})>[(dir: root, depth: 0)];
    var visited = 0;

    while (queue.isNotEmpty && visited < 300 && out.length < 40) {
      final cur = queue.removeAt(0);
      try {
        await for (final entity in cur.dir.list(followLinks: false)) {
          visited++;
          if (visited > 300) break;
          if (entity is Directory) {
            if (cur.depth < 2) {
              final dName = p.basename(entity.path).toLowerCase();
              if (!const {'savedata', 'save', 'cache', 'logs', 'bin'}
                  .contains(dName)) {
                queue.add((dir: entity, depth: cur.depth + 1));
              }
            }
            continue;
          }
          if (entity is! File) continue;
          final name = p.basename(entity.path);
          final lower = name.toLowerCase();
          final ext = p.extension(lower);
          if (!_allowedExt.contains(ext)) continue;

          String? category;
          if (_guideHints.any(lower.contains)) {
            category = '攻略';
          } else if (_readmeHints.any(lower.contains)) {
            category = '说明';
          } else if (cur.depth == 0) {
            category = '文档';
          }
          if (category == null) continue;
          var size = 0;
          try {
            size = await entity.length();
          } catch (_) {}
          out.add(LocalGuideFile(
            path: p.normalize(entity.path),
            name: cur.depth == 0
                ? name
                : p.relative(entity.path, from: root.path),
            category: category,
            bytes: size,
          ));
        }
      } catch (_) {}
    }

    int rank(String cat) => switch (cat) {
          '攻略' => 0,
          '说明' => 1,
          _ => 2,
        };
    out.sort((a, b) {
      final r = rank(a.category).compareTo(rank(b.category));
      return r != 0 ? r : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return out;
  }
}
