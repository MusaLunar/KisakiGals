/// Ludusavi 兼容离线存档清单解析与内置 Galgame 引擎存档规则库。
///
/// 设计原则：
/// - 懒加载：仅在触发存档探测或用户显式导入清单时解析，零启动开销；
/// - 纯离线：不自动发起网络下载；支持解析用户导入的标准 Ludusavi `manifest.yaml` / `manifest.json`；
/// - 许可证洁净：内置规则为常见视觉小说/Galgame 惯例路径规则，独立编写不复制上游专有数据。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/utils.dart';
import '../data/models.dart';

class LudusaviManifestRule {
  final String title;
  final List<String> aliases;
  final String? steamId;
  final List<String> filePaths;
  final List<String> registryPaths;

  const LudusaviManifestRule({
    required this.title,
    this.aliases = const [],
    this.steamId,
    this.filePaths = const [],
    this.registryPaths = const [],
  });
}

class LudusaviManifestMatch {
  final String matchedTitle;
  final String resolvedPath;
  final String sourceTag; // builtin | user_manifest

  const LudusaviManifestMatch({
    required this.matchedTitle,
    required this.resolvedPath,
    required this.sourceTag,
  });
}

class LudusaviManifestService {
  LudusaviManifestService._();
  static final LudusaviManifestService instance = LudusaviManifestService._();

  List<LudusaviManifestRule>? _userRules;
  String _loadedPath = '';
  DateTime? _loadedMtime;

  /// 内置常见 Galgame / 视觉小说离线路径规则（按常见发行商/作品惯例）。
  static const List<LudusaviManifestRule> builtinRules = [
    LudusaviManifestRule(
      title: 'ATRI -My Dear Moments-',
      aliases: ['ATRI', 'アトリ'],
      steamId: '1230140',
      filePaths: [
        '<winAppData>/Frontwing/ATRI',
        '<winDocuments>/Frontwing/ATRI',
        '<base>/savedata',
      ],
    ),
    LudusaviManifestRule(
      title: 'CLANNAD',
      aliases: ['クラナド'],
      steamId: '324160',
      filePaths: [
        '<winAppData>/KEY/CLANNAD',
        '<winDocuments>/KEY/CLANNAD',
        '<base>/savedata',
      ],
    ),
    LudusaviManifestRule(
      title: 'Summer Pockets',
      aliases: ['Summer Pockets REFLECTION BLUE', 'サマーポケッツ'],
      steamId: '897220',
      filePaths: [
        '<winDocuments>/KEY/SummerPockets',
        '<winDocuments>/KEY/SummerPocketsRB',
        '<base>/savedata',
      ],
    ),
    LudusaviManifestRule(
      title: 'Steins;Gate',
      aliases: ['STEINS;GATE', '命运石之门', 'シュタインズ・ゲート'],
      steamId: '412830',
      filePaths: [
        '<winDocuments>/My Games/mages_steam/STEINS GATE',
        '<winAppData>/5pb/STEINS;GATE',
      ],
    ),
    LudusaviManifestRule(
      title: '9-nine-',
      aliases: ['9-nine-ここのつここのかここのいろ', '9-nine-そらいろそらうたそらのおと'],
      steamId: '976390',
      filePaths: [
        '<winAppData>/Palette/9-nine-',
        '<winDocuments>/Palette/9-nine-',
        '<base>/savedata',
      ],
    ),
    LudusaviManifestRule(
      title: '千恋＊万花',
      aliases: ['Senren * Banka', '千恋万花'],
      steamId: '1144400',
      filePaths: [
        '<winAppData>/Yuzusoft/SenrenBanka',
        '<winDocuments>/Yuzusoft/SenrenBanka',
        '<base>/savedata',
      ],
    ),
    LudusaviManifestRule(
      title: 'RIDDLE JOKER',
      aliases: ['リドルジョーカー'],
      steamId: '1277930',
      filePaths: [
        '<winAppData>/Yuzusoft/RiddleJoker',
        '<winDocuments>/Yuzusoft/RiddleJoker',
        '<base>/savedata',
      ],
    ),
    LudusaviManifestRule(
      title: 'Sabbat of the Witch',
      aliases: ['サノバウィッチ', '魔女的夜宴'],
      steamId: '888790',
      filePaths: [
        '<winAppData>/Yuzusoft/SabbatOfTheWitch',
        '<base>/savedata',
      ],
    ),
    LudusaviManifestRule(
      title: 'NEKOPARA Vol. 1',
      aliases: ['ネコぱら', 'NEKOPARA'],
      steamId: '333600',
      filePaths: [
        '<winDocuments>/NEKO WORKs/NEKOPARA Vol. 1',
        '<base>/savedata',
      ],
    ),
    LudusaviManifestRule(
      title: 'White Album 2',
      aliases: ['WHITE ALBUM2', '白色相簿2', 'ホワイトアルバム2'],
      filePaths: [
        '<winDocuments>/Leaf/WHITE ALBUM2',
        '<base>/savedata',
      ],
    ),
    LudusaviManifestRule(
      title: 'Fate/stay night',
      aliases: ['Fate/stay night REMASTERED'],
      steamId: '2396980',
      filePaths: [
        '<winDocuments>/type-moon/fatestaynight',
        '<winLocalAppDataLow>/TYPE-MOON/Fate_stay night REMASTERED',
      ],
    ),
    LudusaviManifestRule(
      title: 'Rewrite',
      aliases: ['Rewrite+'],
      steamId: '1680000',
      filePaths: [
        '<winDocuments>/KEY/Rewrite',
        '<winDocuments>/KEY/Rewrite+',
      ],
    ),
    LudusaviManifestRule(
      title: 'Little Busters!',
      aliases: ['Little Busters! English Edition', 'リトルバスターズ'],
      steamId: '635940',
      filePaths: [
        '<winDocuments>/KEY/LittleBusters',
        '<winAppData>/KEY/LittleBusters',
      ],
    ),
    LudusaviManifestRule(
      title: 'ISLAND',
      aliases: ['アイランド'],
      steamId: '857450',
      filePaths: [
        '<winDocuments>/Frontwing/ISLAND',
        '<winAppData>/Frontwing/ISLAND',
      ],
    ),
    LudusaviManifestRule(
      title: 'Marco & The Galaxy Dragon',
      aliases: ['マルコと銀河竜', '丸子与银河龙'],
      steamId: '1202540',
      filePaths: [
        '<winAppData>/TOKYOTOON/Marco',
        '<base>/savedata',
      ],
    ),
  ];

  /// 懒加载用户本地 Ludusavi 清单文件（支持 JSON 与简化 YAML 结构）。
  Future<void> loadUserManifestFile(String filePath) async {
    final trimmed = filePath.trim();
    if (trimmed.isEmpty) return;
    final file = File(trimmed);
    if (!await file.exists()) return;
    final stat = await file.stat();
    if (_loadedPath == trimmed &&
        _loadedMtime != null &&
        _loadedMtime == stat.modified &&
        _userRules != null) {
      return;
    }
    final content = await file.readAsString();
    _userRules = parseManifestText(content);
    _loadedPath = trimmed;
    _loadedMtime = stat.modified;
  }

  /// 清除已加载的用户清单（测试或切换路径用）。
  void clearUserManifest() {
    _userRules = null;
    _loadedPath = '';
    _loadedMtime = null;
  }

  /// 直接注入用户清单规则（供单测与导入预览使用）。
  void setUserRulesForTest(List<LudusaviManifestRule> rules) {
    _userRules = rules;
  }

  /// 解析标准 Ludusavi manifest JSON 或 YAML 文本。
  static List<LudusaviManifestRule> parseManifestText(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const [];
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      return _parseJsonManifest(trimmed);
    }
    return _parseYamlManifest(trimmed);
  }

  static List<LudusaviManifestRule> _parseJsonManifest(String raw) {
    try {
      final decoded = jsonDecode(raw);
      final out = <LudusaviManifestRule>[];
      if (decoded is Map) {
        for (final entry in decoded.entries) {
          final title = entry.key.toString().trim();
          final val = entry.value;
          if (title.isEmpty || val is! Map) continue;
          final filesMap = val['files'];
          final files = <String>[];
          if (filesMap is Map) {
            for (final k in filesMap.keys) {
              final s = k.toString().trim();
              if (s.isNotEmpty) files.add(s);
            }
          } else if (filesMap is List) {
            for (final k in filesMap) {
              final s = k.toString().trim();
              if (s.isNotEmpty) files.add(s);
            }
          }
          final steam = val['steam'];
          String? steamId;
          if (steam is Map && steam['id'] != null) {
            steamId = steam['id'].toString();
          }
          final aliases = <String>[];
          if (val['aliases'] is List) {
            for (final a in val['aliases'] as List) {
              final s = a.toString().trim();
              if (s.isNotEmpty) aliases.add(s);
            }
          }
          if (files.isNotEmpty) {
            out.add(LudusaviManifestRule(
              title: title,
              aliases: aliases,
              steamId: steamId,
              filePaths: files,
            ));
          }
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 轻量级 Ludusavi YAML 线性解析器：只提取顶层游戏名、`steam.id` 与 `files:` 键，
  /// 避免在超大 10MB+ manifest 上构造整棵 YAML AST 消耗过高内存。
  static List<LudusaviManifestRule> _parseYamlManifest(String raw) {
    final out = <LudusaviManifestRule>[];
    String? currentTitle;
    String? currentSteamId;
    var currentFiles = <String>[];
    var section = ''; // '', 'files', 'steam'

    void flush() {
      if (currentTitle != null && currentFiles.isNotEmpty) {
        out.add(LudusaviManifestRule(
          title: currentTitle!,
          steamId: currentSteamId,
          filePaths: currentFiles,
        ));
      }
      currentTitle = null;
      currentSteamId = null;
      currentFiles = <String>[];
      section = '';
    }

    String unquote(String s) {
      var t = s.trim();
      if (t.endsWith(':')) t = t.substring(0, t.length - 1).trim();
      if ((t.startsWith('"') && t.endsWith('"')) ||
          (t.startsWith("'") && t.endsWith("'"))) {
        if (t.length >= 2) {
          t = t.substring(1, t.length - 1);
          t = t.replaceAll(r'\"', '"').replaceAll(r'\\', r'\');
        }
      }
      return t.trim();
    }

    for (final line in raw.split(RegExp(r'\r?\n'))) {
      if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
      final indent = line.length - line.trimLeft().length;
      final trimmed = line.trim();
      if (indent == 0 && trimmed.endsWith(':')) {
        flush();
        currentTitle = unquote(trimmed);
        continue;
      }
      if (currentTitle == null) continue;
      if (indent == 2) {
        if (trimmed == 'files:') {
          section = 'files';
        } else if (trimmed == 'steam:') {
          section = 'steam';
        } else {
          section = '';
        }
        continue;
      }
      if (indent == 4 && section == 'files' && trimmed.endsWith(':')) {
        final fp = unquote(trimmed);
        if (fp.isNotEmpty) currentFiles.add(fp);
      } else if (indent == 4 && section == 'steam' && trimmed.startsWith('id:')) {
        currentSteamId = trimmed.substring(3).trim();
      }
    }
    flush();
    return out;
  }

  /// 将 Ludusavi 路径模板展开为本机候选目录。
  static String? resolveTemplate(
    String template, {
    required String gameDir,
    Map<String, String>? env,
  }) {
    final e = env ?? Platform.environment;
    final userProfile = (e['USERPROFILE'] ?? e['HOME'] ?? '').trim();
    final appData = (e['APPDATA'] ?? '').trim();
    final localAppData = (e['LOCALAPPDATA'] ?? '').trim();
    final localLow = userProfile.isNotEmpty
        ? p.join(userProfile, 'AppData', 'LocalLow')
        : '';
    final docs =
        userProfile.isNotEmpty ? p.join(userProfile, 'Documents') : '';
    final publicDir = (e['PUBLIC'] ?? r'C:\Users\Public').trim();

    var s = template.trim();
    if (s.isEmpty) return null;
    final replacements = <String, String>{
      '<winAppData>': appData,
      '<winLocalAppData>': localAppData,
      '<winLocalAppDataLow>': localLow,
      '<winDocuments>': docs,
      '<winPublic>': publicDir,
      '<home>': userProfile,
      '<base>': gameDir.trim(),
      '<root>': gameDir.trim(),
      '<game>': gameDir.trim(),
    };
    for (final entry in replacements.entries) {
      if (s.contains(entry.key)) {
        if (entry.value.isEmpty) return null;
        s = s.replaceAll(entry.key, entry.value);
      }
    }
    // 未能展开的未知占位符（例如 Linux/macOS 专用占位符）直接跳过
    if (s.contains('<') && s.contains('>')) return null;
    // 去掉末尾通配符段（如 savedata/*.sav -> savedata）
    s = s.replaceAll('/', Platform.pathSeparator);
    final parts = p.split(s);
    final cleanParts = <String>[];
    for (final part in parts) {
      if (part.contains('*') || part.contains('?')) break;
      cleanParts.add(part);
    }
    if (cleanParts.isEmpty) return null;
    var resolved = p.normalize(p.joinAll(cleanParts));
    final ext = p.extension(resolved).toLowerCase();
    if (const {'.sav', '.dat', '.bin', '.json', '.ini', '.cfg', '.txt'}
        .contains(ext)) {
      resolved = p.dirname(resolved);
    }
    return resolved;
  }

  /// 按游戏名称、别名或 Steam AppID 查找离线清单候选路径。
  List<LudusaviManifestMatch> matchGame(
    Game game, {
    String? steamAppId,
    Map<String, String>? env,
  }) {
    final keys = <String>{};
    for (final raw in [game.name, game.nameCn, ...game.aliases]) {
      final k = normalizeForMatch(raw).replaceAll(' ', '');
      if (k.length >= 2) keys.add(k);
    }
    final cleanSteam = steamAppId?.trim() ?? '';
    final out = <LudusaviManifestMatch>[];
    final seen = <String>{};

    void scan(List<LudusaviManifestRule> rules, String tag) {
      for (final rule in rules) {
        var matched = false;
        if (cleanSteam.isNotEmpty && rule.steamId == cleanSteam) {
          matched = true;
        } else {
          for (final candidateName in [rule.title, ...rule.aliases]) {
            final rk = normalizeForMatch(candidateName).replaceAll(' ', '');
            if (rk.length < 2) continue;
            if (keys.contains(rk) ||
                keys.any((k) => k.length >= 4 && (k.contains(rk) || rk.contains(k)))) {
              matched = true;
              break;
            }
          }
        }
        if (!matched) continue;
        for (final tmpl in rule.filePaths) {
          final resolved = resolveTemplate(
            tmpl,
            gameDir: game.directory,
            env: env,
          );
          if (resolved == null || resolved.isEmpty) continue;
          final dedupe = resolved.toLowerCase();
          if (seen.add(dedupe)) {
            out.add(LudusaviManifestMatch(
              matchedTitle: rule.title,
              resolvedPath: resolved,
              sourceTag: tag,
            ));
          }
        }
      }
    }

    if (_userRules != null && _userRules!.isNotEmpty) {
      scan(_userRules!, 'user_manifest');
    }
    scan(builtinRules, 'builtin');
    return out;
  }
}
