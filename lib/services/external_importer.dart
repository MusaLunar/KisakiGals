/// 外部管理器、Steam 本地清单、CSV 与纯文本清单只读迁入引擎（KG-03）。
///
/// 支持来源：
/// - Steam 本地清单（`appmanifest_*.acf` / `libraryfolders.vdf`）
/// - PotatoVN / Vnite / Playnite / ReinaManager / YukiHub JSON 导出
/// - CSV（支持 UTF-8 BOM 与双引号转义）与纯文本清单
///
/// 安全约束：严格只读外部文件；坏行记录原因但不阻断其余条目预览；
/// 重复导入同一份样本通过稳定会话 ID 幂等去重，绝不重复计时；同名冲突保留人工确认。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../core/constants.dart';
import '../core/utils.dart';
import '../data/game_repository.dart';
import '../data/models.dart';

enum ExternalImportSource {
  steam('steam', 'Steam 本地清单 (.acf / libraryfolders.vdf)'),
  potatovn('potatovn', 'PotatoVN 导出 (JSON)'),
  vnite('vnite', 'Vnite 导出 (JSON)'),
  playnite('playnite', 'Playnite 导出 (JSON)'),
  reinamanager('reinamanager', 'ReinaManager 导出 (JSON)'),
  yukihub('yukihub', 'YukiHub 导出 (JSON)'),
  csv('csv', 'CSV 表格 (.csv)'),
  text('text', '文本清单 (.txt)');

  final String id;
  final String label;
  const ExternalImportSource(this.id, this.label);
}

class ExternalImportError {
  final int line;
  final String sourceItem;
  final String reason;
  const ExternalImportError({
    required this.line,
    required this.sourceItem,
    required this.reason,
  });
}

class ExternalImportCandidate {
  final String externalKey;
  final String sourceType;
  final String name;
  final String nameCn;
  final String developer;
  final String releaseDate;
  final PlayStatus playStatus;
  final double userRating;
  final String userReview;
  final int playtimeSeconds;
  final String exePath;
  final String directory;
  final List<String> tags;
  final Map<String, String> sourceIds; // source -> sourceId
  final List<({DateTime start, DateTime end, int seconds})> sessions;

  /// 与本地已有库比对结果
  Game? matchedBySource;
  List<Game> titleMatches;
  Game? selectedLink;
  bool selected;

  ExternalImportCandidate({
    required this.externalKey,
    required this.sourceType,
    required this.name,
    this.nameCn = '',
    this.developer = '',
    this.releaseDate = '',
    this.playStatus = PlayStatus.wish,
    this.userRating = 0,
    this.userReview = '',
    this.playtimeSeconds = 0,
    this.exePath = '',
    this.directory = '',
    this.tags = const [],
    this.sourceIds = const {},
    this.sessions = const [],
    this.matchedBySource,
    this.titleMatches = const [],
    this.selectedLink,
    this.selected = true,
  });

  bool get needsTitleConfirmation =>
      matchedBySource == null && titleMatches.isNotEmpty && selectedLink == null;

  Game? get effectiveExisting => matchedBySource ?? selectedLink;

  String get displayName => nameCn.isNotEmpty ? nameCn : name;
}

class ExternalImportPreview {
  final ExternalImportSource source;
  final List<ExternalImportCandidate> candidates;
  final List<ExternalImportError> errors;

  const ExternalImportPreview({
    required this.source,
    required this.candidates,
    required this.errors,
  });
}

class ExternalImportSummary {
  final int importedNew;
  final int mergedExisting;
  final int skippedUnconfirmed;
  final int sessionsAdded;
  final int playtimeTotalsUpdated;
  final int skippedDecreased;
  final int skippedUnreliable;
  final List<String> notices;

  const ExternalImportSummary({
    required this.importedNew,
    required this.mergedExisting,
    required this.skippedUnconfirmed,
    required this.sessionsAdded,
    this.playtimeTotalsUpdated = 0,
    this.skippedDecreased = 0,
    this.skippedUnreliable = 0,
    this.notices = const [],
  });
}

class ExternalImporter {
  /// 从本地文件或目录只读解析并预览（绝不写入外部文件）。
  static Future<ExternalImportPreview> previewFromPath(
    ExternalImportSource source,
    String path,
    List<Game> existingGames, {
    Map<String, Game> existingBySource = const {},
  }) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      return ExternalImportPreview(
        source: source,
        candidates: const [],
        errors: const [
          ExternalImportError(line: 0, sourceItem: '', reason: '路径为空'),
        ],
      );
    }
    if (source == ExternalImportSource.steam) {
      return _previewSteam(trimmed, existingGames, existingBySource);
    }
    final file = File(trimmed);
    if (!await file.exists()) {
      return ExternalImportPreview(
        source: source,
        candidates: const [],
        errors: [
          ExternalImportError(
              line: 0, sourceItem: trimmed, reason: '文件不存在：$trimmed'),
        ],
      );
    }
    final raw = await file.readAsString();
    return previewFromText(
      source,
      raw,
      existingGames,
      existingBySource: existingBySource,
    );
  }

  /// 从原始文本内容解析并匹配现有游戏库（便于单测与粘贴导入）。
  static ExternalImportPreview previewFromText(
    ExternalImportSource source,
    String raw,
    List<Game> existingGames, {
    Map<String, Game> existingBySource = const {},
  }) {
    final cleanRaw = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    final errors = <ExternalImportError>[];
    final items = <ExternalImportCandidate>[];

    switch (source) {
      case ExternalImportSource.steam:
        _parseSteamAcfText(cleanRaw, '', items, errors);
      case ExternalImportSource.potatovn:
      case ExternalImportSource.vnite:
      case ExternalImportSource.playnite:
      case ExternalImportSource.reinamanager:
      case ExternalImportSource.yukihub:
        _parseJsonManager(source, cleanRaw, items, errors);
      case ExternalImportSource.csv:
        _parseCsv(cleanRaw, items, errors);
      case ExternalImportSource.text:
        _parsePlainText(cleanRaw, items, errors);
    }

    _matchAgainstExisting(items, existingGames, existingBySource);
    return ExternalImportPreview(
      source: source,
      candidates: items,
      errors: errors,
    );
  }

  static Future<ExternalImportPreview> _previewSteam(
    String path,
    List<Game> existingGames,
    Map<String, Game> existingBySource,
  ) async {
    final items = <ExternalImportCandidate>[];
    final errors = <ExternalImportError>[];
    final f = File(path);
    final d = Directory(path);
    if (await f.exists()) {
      final lower = p.basename(path).toLowerCase();
      final text = await f.readAsString();
      if (lower.endsWith('.acf')) {
        _parseSteamAcfText(text, p.dirname(path), items, errors);
      } else if (lower.endsWith('.vdf')) {
        final roots = _parseLibraryFoldersVdf(text);
        for (final libRoot in roots) {
          final steamapps = Directory(p.join(libRoot, 'steamapps'));
          if (await steamapps.exists()) {
            await _scanSteamappsDir(steamapps, items, errors);
          }
        }
      } else {
        errors.add(ExternalImportError(
          line: 0,
          sourceItem: path,
          reason: '不支持的 Steam 清单文件名（请选 appmanifest_*.acf、libraryfolders.vdf 或 steamapps 目录）',
        ));
      }
    } else if (await d.exists()) {
      final sub = Directory(p.join(d.path, 'steamapps'));
      await _scanSteamappsDir(await sub.exists() ? sub : d, items, errors);
    } else {
      errors.add(ExternalImportError(
        line: 0,
        sourceItem: path,
        reason: 'Steam 路径不存在',
      ));
    }
    _matchAgainstExisting(items, existingGames, existingBySource);
    return ExternalImportPreview(
      source: ExternalImportSource.steam,
      candidates: items,
      errors: errors,
    );
  }

  static Future<void> _scanSteamappsDir(
    Directory dir,
    List<ExternalImportCandidate> items,
    List<ExternalImportError> errors,
  ) async {
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final base = p.basename(entity.path).toLowerCase();
      if (!base.startsWith('appmanifest_') || !base.endsWith('.acf')) continue;
      try {
        final text = await entity.readAsString();
        _parseSteamAcfText(text, dir.path, items, errors);
      } catch (e) {
        errors.add(ExternalImportError(
          line: 0,
          sourceItem: base,
          reason: '读取失败：$e',
        ));
      }
    }
  }

  static List<String> _parseLibraryFoldersVdf(String raw) {
    final out = <String>[];
    for (final m in RegExp(r'"path"\s+"([^"]+)"', caseSensitive: false)
        .allMatches(raw)) {
      final v = m.group(1)!.replaceAll(r'\\', r'\').trim();
      if (v.isNotEmpty && !out.contains(v)) out.add(v);
    }
    return out;
  }

  static void _parseSteamAcfText(
    String raw,
    String steamappsDir,
    List<ExternalImportCandidate> items,
    List<ExternalImportError> errors,
  ) {
    String? extract(String key) {
      final m = RegExp('"$key"\\s+"([^"]*)"', caseSensitive: false)
          .firstMatch(raw);
      return m?.group(1)?.trim();
    }

    final appId = extract('appid') ?? '';
    final name = extract('name') ?? '';
    final installDir = extract('installdir') ?? '';
    if (appId.isEmpty || name.isEmpty) {
      errors.add(const ExternalImportError(
        line: 1,
        sourceItem: 'appmanifest',
        reason: '缺少 appid 或 name 字段',
      ));
      return;
    }
    final gameDir = (steamappsDir.isNotEmpty && installDir.isNotEmpty)
        ? p.join(steamappsDir, 'common', installDir)
        : '';
    items.add(ExternalImportCandidate(
      externalKey: 'steam:$appId',
      sourceType: ExternalImportSource.steam.id,
      name: name,
      directory: gameDir,
      sourceIds: {KisakiSources.steam: appId},
    ));
  }

  static void _parseJsonManager(
    ExternalImportSource source,
    String raw,
    List<ExternalImportCandidate> items,
    List<ExternalImportError> errors,
  ) {
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (e) {
      errors.add(ExternalImportError(
        line: 1,
        sourceItem: source.id,
        reason: 'JSON 解析失败：$e',
      ));
      return;
    }
    List<dynamic> list;
    if (decoded is List) {
      list = decoded;
    } else if (decoded is Map) {
      final candidate = decoded['games'] ??
          decoded['items'] ??
          decoded['data'] ??
          decoded['library'] ??
          decoded['GalGames'];
      if (candidate is List) {
        list = candidate;
      } else {
        list = [decoded];
      }
    } else {
      errors.add(ExternalImportError(
        line: 1,
        sourceItem: source.id,
        reason: 'JSON 根节点必须是数组或包含 games/items 的对象',
      ));
      return;
    }

    for (var i = 0; i < list.length; i++) {
      final row = list[i];
      if (row is! Map) {
        errors.add(ExternalImportError(
          line: i + 1,
          sourceItem: '#${i + 1}',
          reason: '条目不是 JSON 对象',
        ));
        continue;
      }
      final m = Map<String, dynamic>.from(row);
      String str(List<String> keys) {
        for (final k in keys) {
          final v = m[k];
          if (v != null && v.toString().trim().isNotEmpty) {
            return v.toString().trim();
          }
        }
        return '';
      }

      final name = str([
        'name',
        'Name',
        'title',
        'Title',
        'originalName',
        'original_name',
        'jpName',
      ]);
      final nameCn = str([
        'name_cn',
        'nameCn',
        'ChineseName',
        'cnName',
        'localizedName',
      ]);
      final finalName = name.isNotEmpty ? name : nameCn;
      if (finalName.isEmpty) {
        errors.add(ExternalImportError(
          line: i + 1,
          sourceItem: '#${i + 1}',
          reason: '缺少作品名称字段',
        ));
        continue;
      }

      // 时长兼容秒/分钟/小时字段
      var seconds = 0;
      if (m['total_seconds'] is num) {
        seconds = (m['total_seconds'] as num).round();
      } else if (m['Playtime'] is num) {
        // Playnite 默认秒
        seconds = (m['Playtime'] as num).round();
      } else if (m['playtimeSeconds'] is num) {
        seconds = (m['playtimeSeconds'] as num).round();
      } else if (m['TotalPlayTime'] is num) {
        // PotatoVN 常见为分钟
        seconds = ((m['TotalPlayTime'] as num) * 60).round();
      } else if (m['playtimeMinutes'] is num || m['play_minutes'] is num) {
        final mins = (m['playtimeMinutes'] ?? m['play_minutes']) as num;
        seconds = (mins * 60).round();
      } else if (m['playtimeHours'] is num) {
        seconds = ((m['playtimeHours'] as num) * 3600).round();
      }
      if (seconds < 0) seconds = 0;

      // 评分归一化至 0-10
      var rating = 0.0;
      for (final rk in [
        'user_rating',
        'userRating',
        'MyRate',
        'UserScore',
        'score',
        'rating',
      ]) {
        final rv = m[rk];
        if (rv is num && rv > 0) {
          rating = rv > 10 ? rv / 10.0 : rv.toDouble();
          break;
        }
      }

      final status = _parsePlayStatus(
        m['play_status'] ??
            m['playStatus'] ??
            m['PlayType'] ??
            m['status'] ??
            m['CompletionStatus'],
        source: source,
      );

      final sourceIds = <String, String>{};
      void putSrc(String src, List<String> keys) {
        final v = str(keys);
        if (v.isNotEmpty) sourceIds[src] = v;
      }

      putSrc(KisakiSources.vndb, ['vndbId', 'vndb_id', 'VndbId']);
      putSrc(KisakiSources.bangumi, ['bgmId', 'bgm_id', 'BgmId', 'bangumiId']);
      putSrc(KisakiSources.steam, ['steamId', 'steam_id', 'SteamId', 'GameId']);
      putSrc(KisakiSources.ymgal, ['ymgalId', 'ymgal_id']);
      if (m['ids'] is Map) {
        final idMap = Map<String, dynamic>.from(m['ids'] as Map);
        for (final e in idMap.entries) {
          final v = e.value?.toString().trim() ?? '';
          if (v.isNotEmpty) sourceIds[e.key.toLowerCase()] = v;
        }
      }

      final tags = <String>[];
      final rawTags = m['tags'] ?? m['Tags'] ?? m['genres'];
      if (rawTags is List) {
        for (final t in rawTags) {
          if (t is Map && t['name'] != null) {
            tags.add(t['name'].toString().trim());
          } else if (t != null && t.toString().trim().isNotEmpty) {
            tags.add(t.toString().trim());
          }
        }
      }

      final sessions = <({DateTime start, DateTime end, int seconds})>[];
      if (m['sessions'] is List) {
        for (final sr in m['sessions'] as List) {
          if (sr is! Map) continue;
          final st = DateTime.tryParse('${sr['start'] ?? sr['start_ts'] ?? ''}');
          final ed = DateTime.tryParse('${sr['end'] ?? sr['end_ts'] ?? ''}');
          final sec = (sr['seconds'] as num?)?.round() ?? 0;
          if (st != null && sec > 0) {
            sessions.add((
              start: st,
              end: ed ?? st.add(Duration(seconds: sec)),
              seconds: sec,
            ));
          }
        }
      }

      final extId = str(['id', 'Id', 'uuid', 'uid']);
      final keySeed = extId.isNotEmpty
          ? '${source.id}:$extId'
          : '${source.id}:${normalizeForMatch(finalName)}';

      String extractDeveloper() {
        final rawDev = m['developer'] ??
            m['Developer'] ??
            m['Developers'] ??
            m['maker'];
        if (rawDev is List) {
          final names = <String>[];
          for (final item in rawDev) {
            if (item is Map && item['Name'] != null) {
              final n = item['Name'].toString().trim();
              if (n.isNotEmpty) names.add(n);
            } else if (item is Map && item['name'] != null) {
              final n = item['name'].toString().trim();
              if (n.isNotEmpty) names.add(n);
            } else if (item != null && item.toString().trim().isNotEmpty) {
              names.add(item.toString().trim());
            }
          }
          return names.join(' / ');
        }
        return str(['developer', 'Developer', 'Developers', 'maker']);
      }

      items.add(ExternalImportCandidate(
        externalKey: keySeed,
        sourceType: source.id,
        name: finalName,
        nameCn: nameCn,
        developer: extractDeveloper(),
        releaseDate: str(['release_date', 'releaseDate', 'ReleaseDate']),
        playStatus: status,
        userRating: rating.clamp(0, 10),
        userReview: str(['user_review', 'userReview', 'Comment', 'review']),
        playtimeSeconds: seconds,
        exePath: str(['exe_path', 'exePath', 'ExePath', 'path']),
        directory: str(['directory', 'Directory', 'InstallDirectory', 'dir']),
        tags: tags,
        sourceIds: sourceIds,
        sessions: sessions,
      ));
    }
  }

  static void _parseCsv(
    String raw,
    List<ExternalImportCandidate> items,
    List<ExternalImportError> errors,
  ) {
    final lines = raw.split(RegExp(r'\r?\n'));
    if (lines.isEmpty) return;
    final headerIdx = lines.indexWhere((l) => l.trim().isNotEmpty);
    if (headerIdx < 0) return;
    final headers = _splitCsvRow(lines[headerIdx])
        .map((h) => h.trim().toLowerCase())
        .toList();
    final nameCol = headers.indexWhere(
        (h) => const {'name', 'title', '原名', '标题', '作品名'}.contains(h));
    final cnCol = headers.indexWhere(
        (h) => const {'name_cn', 'cn', '中文名'}.contains(h));
    if (nameCol < 0 && cnCol < 0) {
      errors.add(ExternalImportError(
        line: headerIdx + 1,
        sourceItem: lines[headerIdx],
        reason: 'CSV 表头缺少 name / title / 中文名 列',
      ));
      return;
    }

    int colOf(Set<String> names) => headers.indexWhere(names.contains);
    final devCol = colOf({'developer', '开发商', '厂商'});
    final statusCol = colOf({'status', 'play_status', '状态'});
    final ratingCol = colOf({'rating', 'user_rating', '评分'});
    final minsCol = colOf({'playtime_minutes', 'minutes', '时长分钟'});
    final hoursCol = colOf({'playtime_hours', 'hours', '时长小时'});
    final secsCol = colOf({'playtime_seconds', 'seconds', '时长秒'});
    final tagsCol = colOf({'tags', '标签'});
    final exeCol = colOf({'exe_path', 'exe', '启动程序'});
    final reviewCol = colOf({'review', 'user_review', '短评'});

    for (var i = headerIdx + 1; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      final cols = _splitCsvRow(line);
      String cell(int idx) =>
          (idx >= 0 && idx < cols.length) ? cols[idx].trim() : '';
      final name = cell(nameCol);
      final cn = cell(cnCol);
      final finalName = name.isNotEmpty ? name : cn;
      if (finalName.isEmpty) {
        errors.add(ExternalImportError(
          line: i + 1,
          sourceItem: line,
          reason: '作品名为空',
        ));
        continue;
      }
      var rating = 0.0;
      if (ratingCol >= 0 && cell(ratingCol).isNotEmpty) {
        final parsed = double.tryParse(cell(ratingCol));
        if (parsed == null || parsed < 0 || parsed > 100) {
          errors.add(ExternalImportError(
            line: i + 1,
            sourceItem: line,
            reason: '评分格式无效：${cell(ratingCol)}',
          ));
          continue;
        }
        rating = parsed > 10 ? parsed / 10.0 : parsed;
      }
      var secs = 0;
      if (secsCol >= 0 && cell(secsCol).isNotEmpty) {
        final s = int.tryParse(cell(secsCol));
        if (s == null || s < 0) {
          errors.add(ExternalImportError(
            line: i + 1,
            sourceItem: line,
            reason: '时长秒格式无效：${cell(secsCol)}',
          ));
          continue;
        }
        secs = s;
      } else if (minsCol >= 0 && cell(minsCol).isNotEmpty) {
        final m = double.tryParse(cell(minsCol));
        if (m == null || m < 0) {
          errors.add(ExternalImportError(
            line: i + 1,
            sourceItem: line,
            reason: '时长分钟格式无效：${cell(minsCol)}',
          ));
          continue;
        }
        secs = (m * 60).round();
      } else if (hoursCol >= 0 && cell(hoursCol).isNotEmpty) {
        final h = double.tryParse(cell(hoursCol));
        if (h == null || h < 0) {
          errors.add(ExternalImportError(
            line: i + 1,
            sourceItem: line,
            reason: '时长小时格式无效：${cell(hoursCol)}',
          ));
          continue;
        }
        secs = (h * 3600).round();
      }
      final rawTags = cell(tagsCol);
      final tags = rawTags.isEmpty
          ? const <String>[]
          : rawTags
              .split(RegExp(r'[;|/、]+'))
              .map((t) => t.trim())
              .where((t) => t.isNotEmpty)
              .toList();

      items.add(ExternalImportCandidate(
        externalKey: 'csv:${normalizeForMatch(finalName)}',
        sourceType: ExternalImportSource.csv.id,
        name: finalName,
        nameCn: cn,
        developer: cell(devCol),
        playStatus: _parsePlayStatus(cell(statusCol)),
        userRating: rating.clamp(0, 10),
        userReview: cell(reviewCol),
        playtimeSeconds: secs,
        exePath: cell(exeCol),
        tags: tags,
      ));
    }
  }

  static void _parsePlainText(
    String raw,
    List<ExternalImportCandidate> items,
    List<ExternalImportError> errors,
  ) {
    final lines = raw.split(RegExp(r'\r?\n'));
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final parts = line.split('|').map((s) => s.trim()).toList();
      final title = parts.first;
      if (title.isEmpty) {
        errors.add(ExternalImportError(
          line: i + 1,
          sourceItem: line,
          reason: '缺少标题',
        ));
        continue;
      }
      var status = PlayStatus.wish;
      var rating = 0.0;
      var secs = 0;
      if (parts.length >= 2 && parts[1].isNotEmpty) {
        status = _parsePlayStatus(parts[1]);
      }
      if (parts.length >= 3 && parts[2].isNotEmpty) {
        final r = double.tryParse(parts[2]);
        if (r == null || r < 0 || r > 10) {
          errors.add(ExternalImportError(
            line: i + 1,
            sourceItem: line,
            reason: '评分应为 0-10 数字：${parts[2]}',
          ));
          continue;
        }
        rating = r;
      }
      if (parts.length >= 4 && parts[3].isNotEmpty) {
        final h = double.tryParse(
            parts[3].replaceAll(RegExp(r'[hH小时]+'), '').trim());
        if (h == null || h < 0) {
          errors.add(ExternalImportError(
            line: i + 1,
            sourceItem: line,
            reason: '时长格式无效：${parts[3]}',
          ));
          continue;
        }
        secs = (h * 3600).round();
      }
      items.add(ExternalImportCandidate(
        externalKey: 'text:${normalizeForMatch(title)}',
        sourceType: ExternalImportSource.text.id,
        name: title,
        playStatus: status,
        userRating: rating,
        playtimeSeconds: secs,
      ));
    }
  }

  static List<String> _splitCsvRow(String line) {
    final out = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        out.add(buf.toString());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    out.add(buf.toString());
    return out;
  }

  static PlayStatus _parsePlayStatus(
    Object? raw, {
    ExternalImportSource? source,
  }) {
    if (raw is Map) {
      return _parsePlayStatus(
        raw['Name'] ?? raw['name'] ?? raw['value'],
        source: source,
      );
    }
    if (raw is int) {
      if (source == ExternalImportSource.potatovn) {
        // PotatoVN PlayType: 0=None, 1=Playing, 2=Played, 3=Shelved, 4=Abandoned, 5=WantToPlay
        return switch (raw) {
          1 => PlayStatus.playing,
          2 => PlayStatus.played,
          3 => PlayStatus.onHold,
          4 => PlayStatus.dropped,
          _ => PlayStatus.wish,
        };
      }
      return PlayStatus.fromValue(raw);
    }
    final s = (raw ?? '').toString().trim().toLowerCase();
    return switch (s) {
      '2' || 'playing' || '在玩' || '游玩中' => PlayStatus.playing,
      '3' ||
      'played' ||
      'completed' ||
      'beaten' ||
      'finished' ||
      '玩过' ||
      '已通关' ||
      '通关' =>
        PlayStatus.played,
      '4' || 'onhold' || 'on_hold' || 'shelved' || '搁置' => PlayStatus.onHold,
      '5' || 'dropped' || 'abandoned' || '抛弃' || '弃坑' => PlayStatus.dropped,
      _ => PlayStatus.wish,
    };
  }

  static void _matchAgainstExisting(
    List<ExternalImportCandidate> items,
    List<Game> existingGames,
    Map<String, Game> existingBySource,
  ) {
    final byTitle = <String, List<Game>>{};
    for (final g in existingGames) {
      for (final t in [g.name, g.nameCn, ...g.aliases]) {
        final k = normalizeForMatch(t).replaceAll(' ', '');
        if (k.isEmpty) continue;
        final bucket = byTitle.putIfAbsent(k, () => []);
        if (!bucket.any((e) => e.id == g.id)) bucket.add(g);
      }
    }
    for (final item in items) {
      for (final e in item.sourceIds.entries) {
        var sid = e.value.trim();
        if (e.key == KisakiSources.vndb && sid.startsWith('v')) {
          sid = sid.substring(1);
        }
        final hit = existingBySource['${e.key}:$sid'];
        if (hit != null) {
          item.matchedBySource = hit;
          break;
        }
      }
      if (item.matchedBySource != null) continue;
      final hits = <Game>[];
      for (final t in [item.name, item.nameCn]) {
        final k = normalizeForMatch(t).replaceAll(' ', '');
        if (k.isEmpty) continue;
        for (final g in byTitle[k] ?? const <Game>[]) {
          if (!hits.any((e) => e.id == g.id)) hits.add(g);
        }
      }
      item.titleMatches = hits;
    }
  }

  /// 执行导入：支持完整迁入或「仅合并游玩记录」；同一样本重复导入绝不重复计时。
  ///
  /// - 含具体会话列表时：按确定性 `session_uid` 幂等写入 `game_sessions`；
  /// - 仅有累计总时长无具体会话时：按稳定的来源+作品键写入历史时长偏移，不虚构近期游玩记录，
  ///   重复导入不变、增长值只补增量、来源下降保守不删减、缺少可靠标识保守跳过并提示确认。
  static Future<ExternalImportSummary> commit(
    GameRepository repo,
    List<ExternalImportCandidate> candidates, {
    bool playtimeOnly = false,
  }) async {
    var importedNew = 0;
    var mergedExisting = 0;
    var skippedUnconfirmed = 0;
    var sessionsAdded = 0;
    var playtimeTotalsUpdated = 0;
    var skippedDecreased = 0;
    var skippedUnreliable = 0;
    final notices = <String>[];

    for (final c in candidates) {
      if (!c.selected) continue;
      if (c.needsTitleConfirmation) {
        skippedUnconfirmed++;
        continue;
      }
      var target = c.effectiveExisting;
      if (target == null) {
        if (playtimeOnly) {
          skippedUnconfirmed++;
          continue;
        }
        final created = Game(
          name: c.name,
          nameCn: c.nameCn,
          developer: c.developer,
          releaseDate: c.releaseDate,
          playStatus: c.playStatus,
          userRating: c.userRating,
          userReview: c.userReview,
          exePath: c.exePath,
          directory: c.directory,
        );
        final id = await repo.insertGame(created);
        created.id = id;
        target = created;
        importedNew++;
        if (c.tags.isNotEmpty) {
          await repo.setTags(
            id,
            [for (final t in c.tags) TagItem(name: t, source: c.sourceType)],
          );
        }
        for (final e in c.sourceIds.entries) {
          await repo.upsertSource(
            id,
            SourceRecord(gameId: id, source: e.key, sourceId: e.value),
          );
        }
      } else {
        mergedExisting++;
        if (!playtimeOnly && target.id != null) {
          final fresh = await repo.getGame(target.id!) ?? target;
          var changed = false;
          if (fresh.nameCn.isEmpty && c.nameCn.isNotEmpty) {
            fresh.nameCn = c.nameCn;
            changed = true;
          }
          if (fresh.developer.isEmpty && c.developer.isNotEmpty) {
            fresh.developer = c.developer;
            changed = true;
          }
          if (fresh.userRating <= 0 && c.userRating > 0) {
            fresh.userRating = c.userRating;
            changed = true;
          }
          if (fresh.userReview.isEmpty && c.userReview.isNotEmpty) {
            fresh.userReview = c.userReview;
            changed = true;
          }
          if (fresh.exePath.isEmpty && c.exePath.isNotEmpty) {
            fresh.exePath = c.exePath;
            changed = true;
          }
          if (changed) await repo.updateGame(fresh);
          for (final e in c.sourceIds.entries) {
            await repo.upsertSource(
              fresh.id!,
              SourceRecord(gameId: fresh.id!, source: e.key, sourceId: e.value),
            );
          }
        }
      }

      final gid = target.id;
      if (gid == null) continue;

      // 1) 有明确会话明细时，按确定性 session_uid 写入真实会话记录
      if (c.sessions.isNotEmpty) {
        for (final s in c.sessions) {
          final uid =
              'imp_${c.sourceType}_${crypto.sha256.convert(utf8.encode(jsonEncode([c.externalKey, s.start.toIso8601String(), s.end.toIso8601String(), s.seconds]))).toString().substring(0, 24)}';
          final before = await repo.sessionCountOf(gid);
          await repo.addSession(GameSession(
            gameId: gid,
            start: s.start,
            end: s.end,
            seconds: s.seconds,
            closed: true,
            sessionUid: uid,
            note: '从 ${c.sourceType} 导入',
            manual: true,
          ));
          if (await repo.sessionCountOf(gid) > before) sessionsAdded++;
        }
      } else if (c.playtimeSeconds > 0) {
        // 2) 仅含来源累计总时长、无具体会话：使用稳定来源键更新历史时长偏移，不虚构近期会话
        final stableKey = _resolveStableTotalKey(c);
        final reliable = stableKey.isNotEmpty &&
            (c.externalKey.trim().isNotEmpty || c.sourceIds.isNotEmpty);
        final res = await repo.applyImportedTotalPlaytime(
          gameId: gid,
          sourceType: c.sourceType,
          sourceKey: stableKey,
          reportedSeconds: c.playtimeSeconds,
          reliableIdentity: reliable,
        );
        if (res.outcome == 'applied') {
          playtimeTotalsUpdated++;
        } else if (res.outcome == 'skippedDecreased') {
          skippedDecreased++;
          notices.add(
            '「${c.displayName}」来源总时长（${fmtDuration(c.playtimeSeconds)}）低于已记录基线（${fmtDuration(res.previousSeconds)}），已保守保留原值',
          );
        } else if (res.outcome == 'skippedUnreliable') {
          skippedUnreliable++;
          notices.add('「${c.displayName}」缺少可靠来源标识，已保守跳过累计时长写入，请人工确认');
        }
      }
    }

    return ExternalImportSummary(
      importedNew: importedNew,
      mergedExisting: mergedExisting,
      skippedUnconfirmed: skippedUnconfirmed,
      sessionsAdded: sessionsAdded,
      playtimeTotalsUpdated: playtimeTotalsUpdated,
      skippedDecreased: skippedDecreased,
      skippedUnreliable: skippedUnreliable,
      notices: notices,
    );
  }

  /// 生成与时长值无关的稳定来源身份键，保证同一来源+作品重复/增长导入严格幂等。
  static String _resolveStableTotalKey(ExternalImportCandidate c) {
    final src = c.sourceType.trim().toLowerCase();
    final ext = c.externalKey.trim();
    if (ext.isNotEmpty && !ext.endsWith(':')) {
      return ext.startsWith('$src:') ? ext : '$src:$ext';
    }
    if (c.sourceIds.isNotEmpty) {
      final first = c.sourceIds.entries.first;
      final sid = first.value.trim();
      if (sid.isNotEmpty) return '$src:${first.key}:$sid';
    }
    return '';
  }
}
