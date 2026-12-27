/// 数据模型（与 SQLite 表一一对应）。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

import '../core/constants.dart';
import '../core/media_paths.dart';
import '../core/utils.dart';

/// sqflite 的 QueryRow 引用了整个结果集。把单行值分离后，详情页持有一部作品
/// 不会让整份旧库常驻内存。只共享不可变的列值，时间和 JSON 留给 Game 按需解码。
class GameRow {
  final int id;
  final String name;
  final String nameCn;
  final String? aliasesText;
  final String coverPath;
  final String developer;
  final String releaseDate;
  final String summary;
  final bool nsfw;
  final int playStatus;
  final double userRating;
  final String userReview;
  final String exePath;
  final String directory;
  final String launchType;
  final int isFavorite;
  final int totalSeconds;
  final String? createdAtText;
  final String? updatedAtText;
  final String? firstPlayedAtText;
  final String? lastPlayedAtText;
  final String? screenshotsText;
  final String backgroundUrl;
  final String localeMode;
  final String savePath;
  final String deviceId;
  final String relPath;
  final String dirName;
  final String? lockedFieldsText;
  final String series;
  final double seriesOrder;
  final String? subRatingsText;

  GameRow(Map<String, dynamic> row)
      : id = row['id'] as int,
        name = (row['name'] ?? '') as String,
        nameCn = (row['name_cn'] ?? '') as String,
        coverPath = (row['cover_path'] ?? '') as String,
        developer = (row['developer'] ?? '') as String,
        releaseDate = (row['release_date'] ?? '') as String,
        summary = (row['summary'] ?? '') as String,
        nsfw = (row['nsfw'] ?? 0) as int == 1,
        playStatus = (row['play_status'] ?? 1) as int,
        userRating = ((row['user_rating'] ?? 0) as num).toDouble(),
        userReview = (row['user_review'] ?? '') as String,
        exePath = (row['exe_path'] ?? '') as String,
        directory = (row['directory'] ?? '') as String,
        launchType = (row['launch_type'] ?? 'local') as String,
        isFavorite = (row['is_favorite'] ?? 0) as int,
        totalSeconds = (row['total_seconds'] ?? 0) as int,
        backgroundUrl = (row['background_url'] ?? '') as String,
        localeMode = (row['locale_mode'] ?? 'none') as String,
        savePath = (row['save_path'] ?? '') as String,
        deviceId = (row['device_id'] ?? '') as String,
        relPath = (row['rel_path'] ?? '') as String,
        dirName = (row['dir_name'] ?? '') as String,
        lockedFieldsText = row['locked_fields'] as String?,
        series = (row['series'] ?? '') as String,
        seriesOrder = ((row['series_order'] ?? 0) as num).toDouble(),
        subRatingsText = row['sub_ratings'] as String?,
        aliasesText = row['aliases'] as String?,
        createdAtText = row['created_at'] as String?,
        updatedAtText = row['updated_at'] as String?,
        firstPlayedAtText = row['first_played_at'] as String?,
        lastPlayedAtText = row['last_played_at'] as String?,
        screenshotsText = row['screenshots'] as String?;
}

class Game {
  final GameRow? _row;

  Game.fromStored(GameRow row) : _row = row;
  Game.fromRow(Map<String, dynamic> row) : this.fromStored(GameRow(row));

  static DateTime? _parseDate(String? value) =>
      value == null || value.isEmpty ? null : DateTime.tryParse(value);

  late int? id = _row!.id;
  late String name = _row!.name;
  late String nameCn = _row!.nameCn;
  late List<String> aliases = decodeAliases(_row!.aliasesText);
  late String coverPath = _row!.coverPath; // 本地封面绝对路径（空=无）
  late String developer = _row!.developer;
  late String releaseDate = _row!.releaseDate; // YYYY-MM-DD
  late String summary = _row!.summary;
  late bool nsfw = _row!.nsfw;
  late PlayStatus playStatus = PlayStatus.fromValue(_row!.playStatus);
  late double userRating = _row!.userRating; // 0-10，0=未评分
  late String userReview = _row!.userReview;
  late String exePath = _row!.exePath;
  late String directory = _row!.directory;
  late String launchType = _row!.launchType; // local
  late bool isFavorite = _row!.isFavorite == 1;
  late int totalSeconds = _row!.totalSeconds;

  /// 游玩次数（非持久化列，getGame 时由 game_sessions 统计填充）
  int sessionCount = 0;
  late DateTime createdAt = _parseDate(_row!.createdAtText) ?? DateTime.now();
  late DateTime updatedAt = _parseDate(_row!.updatedAtText) ?? DateTime.now();
  late DateTime? firstPlayedAt = _parseDate(_row!.firstPlayedAtText);
  late DateTime? lastPlayedAt = _parseDate(_row!.lastPlayedAtText);
  late List<String> screenshots =
      _parseStringList(_row!.screenshotsText); // 刮削得到的截图 URL
  late String backgroundUrl = _row!.backgroundUrl; // 详情页背景（本地路径，空=纯色）
  late String localeMode =
      _row!.localeMode; // none | japanese（japanese 走 Locale Emulator 转区启动）
  late String savePath = _row!.savePath; // 存档目录（用于备份/恢复）
  late String deviceId = _row!.deviceId; // 添加时的设备标识（换机导入时用于判断路径是否需要重定位）
  late String relPath = _row!.relPath; // 相对某个库根目录的路径（换机后可据此还原）
  late String dirName = _row!.dirName; // 游戏目录名（按名搜索定位的兜底依据）
  late Set<String> lockedFields =
      _parseStringList(_row!.lockedFieldsText).toSet(); // 禁止批量刷新/刮削覆盖的字段锁
  late String series = _row!.series; // 所属系列名（如「9-nine-」「白色相簿」）
  late double seriesOrder = _row!.seriesOrder; // 系列内序号
  late Map<String, double> subRatings =
      _parseSubRatings(_row!.subRatingsText); // 仅本机多维分项评分（KG-15）

  Game({
    this.id,
    this.name = '',
    this.nameCn = '',
    List<String>? aliases,
    this.coverPath = '',
    this.developer = '',
    this.releaseDate = '',
    this.summary = '',
    this.nsfw = false,
    this.playStatus = PlayStatus.wish,
    this.userRating = 0,
    this.userReview = '',
    this.exePath = '',
    this.directory = '',
    this.launchType = 'local',
    this.isFavorite = false,
    this.totalSeconds = 0,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.firstPlayedAt,
    this.lastPlayedAt,
    List<String>? screenshots,
    this.backgroundUrl = '',
    this.localeMode = 'none',
    this.savePath = '',
    this.deviceId = '',
    this.relPath = '',
    this.dirName = '',
    Set<String>? lockedFields,
    this.series = '',
    this.seriesOrder = 0,
    Map<String, double>? subRatings,
  })  : _row = null,
        aliases = aliases ?? [],
        screenshots = screenshots ?? [],
        lockedFields = lockedFields ?? <String>{},
        subRatings = subRatings ?? <String, double>{},
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  /// 是否使用 Locale Emulator 转区启动。
  bool get useLocaleEmulator => localeMode == 'japanese';

  /// 显示名：中文名优先。
  String get displayName => nameCn.isNotEmpty ? nameCn : name;

  static List<String> decodeAliases(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    final decoded = jsonDecodeMap(raw)['list'];
    if (decoded is List) return decoded.map((e) => e.toString()).toList();
    return const [];
  }

  static List<String> _parseStringList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final values = jsonDecode(raw);
      if (values is List) {
        return [for (final e in values) e.toString()];
      }
    } catch (_) {}
    return const [];
  }

  static Map<String, double> _parseSubRatings(String? raw) {
    if (raw == null || raw.isEmpty) return <String, double>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final out = <String, double>{};
        for (final entry in decoded.entries) {
          final v = entry.value;
          if (v is num && v > 0) {
            out[entry.key.toString()] = v.toDouble().clamp(0.0, 10.0);
          }
        }
        return out;
      }
    } catch (_) {}
    return <String, double>{};
  }

  Map<String, dynamic> toRow() => {
        if (id != null) 'id': id,
        'name': name,
        'name_cn': nameCn,
        'aliases': aliases.isEmpty ? '' : jsonEncodeMap({'list': aliases}),
        // 封面/背景：尽量存相对数据目录的路径，换设备/换盘后仍能定位
        'cover_path': MediaPaths.instance.toStored(coverPath),
        'developer': developer,
        'release_date': releaseDate,
        'summary': summary,
        'nsfw': nsfw ? 1 : 0,
        'play_status': playStatus.value,
        'user_rating': userRating,
        'user_review': userReview,
        'exe_path': exePath,
        'directory': directory,
        'launch_type': launchType,
        'is_favorite': isFavorite ? 1 : 0,
        'total_seconds': totalSeconds,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
        'first_played_at': firstPlayedAt?.toIso8601String() ?? '',
        'last_played_at': lastPlayedAt?.toIso8601String() ?? '',
        'screenshots': jsonEncode(screenshots),
        'background_url': MediaPaths.instance.toStored(backgroundUrl),
        'locale_mode': localeMode,
        'save_path': savePath,
        'device_id': deviceId,
        'rel_path': relPath,
        'dir_name': dirName,
        'locked_fields': jsonEncode(lockedFields.toList()..sort()),
        'series': series,
        'series_order': seriesOrder,
        'sub_ratings': jsonEncode(subRatings),
      };
}

/// 自定义游戏合集（KG-04）。
class GameCollection {
  int? id;
  String name;
  String description;
  int sortOrder;
  DateTime createdAt;
  DateTime updatedAt;
  int gameCount;

  GameCollection({
    this.id,
    required this.name,
    this.description = '',
    this.sortOrder = 0,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.gameCount = 0,
  })  : createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  factory GameCollection.fromRow(Map<String, Object?> r) => GameCollection(
        id: r['id'] as int?,
        name: (r['name'] ?? '') as String,
        description: (r['description'] ?? '') as String,
        sortOrder: (r['sort_order'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse((r['created_at'] ?? '') as String) ??
            DateTime.now(),
        updatedAt: DateTime.tryParse((r['updated_at'] ?? '') as String) ??
            DateTime.now(),
        gameCount: (r['game_count'] as num?)?.toInt() ?? 0,
      );
}

/// 已保存的游戏库复合筛选预设（KG-04）。
class FilterPreset {
  int? id;
  String name;
  Map<String, dynamic> filterJson;
  DateTime createdAt;
  DateTime updatedAt;

  FilterPreset({
    this.id,
    required this.name,
    required this.filterJson,
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  factory FilterPreset.fromRow(Map<String, Object?> r) => FilterPreset(
        id: r['id'] as int?,
        name: (r['name'] ?? '') as String,
        filterJson: jsonDecodeMap(r['filter_json'] as String?),
        createdAt: DateTime.tryParse((r['created_at'] ?? '') as String) ??
            DateTime.now(),
        updatedAt: DateTime.tryParse((r['updated_at'] ?? '') as String) ??
            DateTime.now(),
      );
}

/// 游戏在某个平台的数据记录。
class SourceRecord {
  int? id;
  int gameId;
  String source; // KisakiSources.*
  String sourceId;
  double rating; // 0-10
  int voteCount;
  Map<String, dynamic> raw;

  SourceRecord({
    this.id,
    required this.gameId,
    required this.source,
    required this.sourceId,
    this.rating = 0,
    this.voteCount = 0,
    this.raw = const {},
  });

  static SourceRecord fromRow(Map<String, dynamic> r) => SourceRecord(
        id: r['id'] as int,
        gameId: r['game_id'] as int,
        source: (r['source'] ?? '') as String,
        sourceId: (r['source_id'] ?? '') as String,
        rating: ((r['rating'] ?? 0) as num).toDouble(),
        voteCount: (r['vote_count'] ?? 0) as int,
        raw: jsonDecodeMap(r['raw'] as String?),
      );

  Map<String, dynamic> toRow() => {
        if (id != null) 'id': id,
        'game_id': gameId,
        'source': source,
        'source_id': sourceId,
        'rating': rating,
        'vote_count': voteCount,
        'raw': jsonEncodeMap(raw),
      };
}

/// 标签。
class TagItem {
  String name;
  double weight;
  String source;
  TagItem({required this.name, this.weight = 1.0, this.source = ''});

  Map<String, dynamic> toRow(int gameId) => {
        'game_id': gameId,
        'tag': name,
        'weight': weight,
        'source': source,
      };
}

/// 游玩会话。
class GameSession {
  int? id;
  int gameId;
  DateTime start;
  DateTime end;
  int seconds;
  bool closed;
  String sessionUid;
  String note;
  bool manual;
  DateTime? updatedAt;

  GameSession({
    this.id,
    required this.gameId,
    required this.start,
    required this.end,
    required this.seconds,
    this.closed = true,
    this.sessionUid = '',
    this.note = '',
    this.manual = false,
    this.updatedAt,
  });

  String get date => fmtDate(start);

  /// 兼容旧版 WebDAV 会话事件标识的确定性摘要。
  static String legacyUid(String startTs, String endTs, int seconds) =>
      crypto.sha256
          .convert(utf8.encode(jsonEncode([startTs, endTs, seconds])))
          .toString();

  /// 跨设备稳定会话身份：优先使用持久化的 [sessionUid]，老数据回退至内容摘要。
  String get effectiveUid => sessionUid.isNotEmpty
      ? sessionUid
      : legacyUid(start.toIso8601String(), end.toIso8601String(), seconds);

  /// 按自然日拆分会话时长，确保跨天会话按重叠比例准确分配到每日统计且总和精确等于 [seconds]。
  static Map<String, int> splitSecondsByDate(
    DateTime start,
    DateTime end,
    int seconds,
  ) {
    if (seconds <= 0) return const {};
    final startDay = DateTime(start.year, start.month, start.day);
    final endDay = DateTime(end.year, end.month, end.day);
    if (!end.isAfter(start) || startDay == endDay) {
      return {fmtDate(start): seconds};
    }
    final overlaps = <({String date, int micros})>[];
    var cursor = startDay;
    var totalMicros = 0;
    while (!cursor.isAfter(endDay)) {
      final nextDay = DateTime(cursor.year, cursor.month, cursor.day + 1);
      final segStart = start.isAfter(cursor) ? start : cursor;
      final segEnd = end.isBefore(nextDay) ? end : nextDay;
      final diff = segEnd.difference(segStart).inMicroseconds;
      if (diff > 0) {
        overlaps.add((date: fmtDate(cursor), micros: diff));
        totalMicros += diff;
      }
      cursor = nextDay;
    }
    if (overlaps.isEmpty || totalMicros <= 0) {
      return {fmtDate(start): seconds};
    }
    final allocated = <String, int>{};
    final remainders = <({String date, double rem})>[];
    var used = 0;
    for (final item in overlaps) {
      final exact = seconds * (item.micros / totalMicros);
      final whole = exact.floor();
      allocated[item.date] = whole;
      used += whole;
      remainders.add((date: item.date, rem: exact - whole));
    }
    var leftover = seconds - used;
    if (leftover > 0) {
      remainders.sort((a, b) => b.rem.compareTo(a.rem));
      for (var i = 0; i < leftover && i < remainders.length; i++) {
        final d = remainders[i].date;
        allocated[d] = (allocated[d] ?? 0) + 1;
      }
    }
    allocated.removeWhere((_, v) => v <= 0);
    return allocated;
  }

  static GameSession fromRow(Map<String, dynamic> r) => GameSession(
        id: r['id'] as int?,
        gameId: r['game_id'] as int,
        start: DateTime.parse(r['start_ts'] as String),
        end: DateTime.parse(r['end_ts'] as String),
        seconds: (r['seconds'] ?? 0) as int,
        closed: (r['closed'] ?? 1) as int == 1,
        sessionUid: (r['session_uid'] ?? '') as String,
        note: (r['note'] ?? '') as String,
        manual: ((r['manual'] ?? 0) as num).toInt() != 0,
        updatedAt: (r['updated_at'] as String?)?.isNotEmpty == true
            ? DateTime.tryParse(r['updated_at'] as String)
            : null,
      );

  Map<String, dynamic> toRow() => {
        if (id != null) 'id': id,
        'game_id': gameId,
        'start_ts': start.toIso8601String(),
        'end_ts': end.toIso8601String(),
        'seconds': seconds,
        'date': fmtDate(start),
        'hour': start.hour,
        'closed': closed ? 1 : 0,
        'session_uid': effectiveUid,
        'note': note,
        'manual': manual ? 1 : 0,
        'updated_at': (updatedAt ?? DateTime.now()).toIso8601String(),
      };
}

/// 聚合统计结果。
class AggStats {
  int totalSeconds;
  int sessionCount;
  int activeDays;
  List<int> byHour; // 24
  List<int> byWeekday; // 7，周一起
  List<DailyPoint> daily; // 时间倒序最近 30/365 天
  List<TopGame> topGames;

  AggStats({
    this.totalSeconds = 0,
    this.sessionCount = 0,
    this.activeDays = 0,
    List<int>? byHour,
    List<int>? byWeekday,
    List<DailyPoint>? daily,
    List<TopGame>? topGames,
  })  : byHour = byHour ?? List.filled(24, 0),
        byWeekday = byWeekday ?? List.filled(7, 0),
        daily = daily ?? [],
        topGames = topGames ?? [];

  int get avgPerActiveDay => activeDays == 0 ? 0 : totalSeconds ~/ activeDays;
}

class DailyPoint {
  final String date; // YYYY-MM-DD
  final int seconds;
  DailyPoint(this.date, this.seconds);
}

class TopGame {
  final int gameId;
  final String name;
  final int seconds;
  TopGame(this.gameId, this.name, this.seconds);
}

/// 主页动态条目。
class ActivityItem {
  final String type; // added / played / finished / rated
  final int gameId;
  final String gameName;
  final String coverPath;
  final DateTime at;
  final String detail;
  final bool nsfw;
  ActivityItem({
    required this.type,
    required this.gameId,
    required this.gameName,
    required this.coverPath,
    required this.at,
    this.detail = '',
    this.nsfw = false,
  });
}

/// 游玩路径节点（游戏截图时刻 + 文字笔记 + 防剧透标记）。
class PlayPathNode {
  int? id;
  final int gameId;
  String imagePath;
  String note;
  bool isSpoiler;
  DateTime createdAt;
  DateTime updatedAt;

  PlayPathNode({
    this.id,
    required this.gameId,
    this.imagePath = '',
    this.note = '',
    this.isSpoiler = false,
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  /// 返回本机可读的绝对图片路径；纯文字笔记返回空字符串。
  String get resolvedImagePath =>
      imagePath.isEmpty ? '' : MediaPaths.instance.resolveStored(imagePath);

  Map<String, Object?> toRow() => {
        if (id != null) 'id': id,
        'game_id': gameId,
        'image_path': MediaPaths.instance.toStored(imagePath),
        'note': note,
        'is_spoiler': isSpoiler ? 1 : 0,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
      };

  factory PlayPathNode.fromRow(Map<String, Object?> r) => PlayPathNode(
        id: r['id'] as int?,
        gameId: (r['game_id'] ?? 0) as int,
        imagePath: (r['image_path'] ?? '') as String,
        note: (r['note'] ?? '') as String,
        isSpoiler: ((r['is_spoiler'] ?? 0) as num).toInt() != 0,
        createdAt: DateTime.tryParse((r['created_at'] ?? '') as String) ??
            DateTime.now(),
        updatedAt: DateTime.tryParse((r['updated_at'] ?? '') as String) ??
            DateTime.now(),
      );
}

/// 作品路线/章节进度（KG-10）。
class GameRoute {
  int? id;
  final int gameId;
  String title;
  String chapter;
  String status; // todo | playing | cleared
  int progressPercent;
  bool isSpoiler;
  String note;
  DateTime updatedAt;

  GameRoute({
    this.id,
    required this.gameId,
    required this.title,
    this.chapter = '',
    this.status = 'todo',
    this.progressPercent = 0,
    this.isSpoiler = false,
    this.note = '',
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now();

  String get statusLabel => switch (status) {
        'playing' => '攻略中',
        'cleared' => '已通关',
        _ => '未开始',
      };

  Map<String, Object?> toRow() => {
        if (id != null) 'id': id,
        'game_id': gameId,
        'title': title,
        'chapter': chapter,
        'status': status,
        'progress_percent': progressPercent.clamp(0, 100),
        'is_spoiler': isSpoiler ? 1 : 0,
        'note': note,
        'updated_at': updatedAt.toIso8601String(),
      };

  factory GameRoute.fromRow(Map<String, Object?> r) => GameRoute(
        id: r['id'] as int?,
        gameId: (r['game_id'] ?? 0) as int,
        title: (r['title'] ?? '') as String,
        chapter: (r['chapter'] ?? '') as String,
        status: (r['status'] ?? 'todo') as String,
        progressPercent: (r['progress_percent'] as num?)?.toInt() ?? 0,
        isSpoiler: ((r['is_spoiler'] ?? 0) as num).toInt() != 0,
        note: (r['note'] ?? '') as String,
        updatedAt: DateTime.tryParse((r['updated_at'] ?? '') as String) ??
            DateTime.now(),
      );
}

/// 路线/章节进度更新历史条目（KG-10）。
class ProgressHistoryEntry {
  final int? id;
  final int gameId;
  final int? routeId;
  final String routeTitle;
  final String chapter;
  final int progressPercent;
  final String note;
  final bool isSpoiler;
  final DateTime createdAt;

  const ProgressHistoryEntry({
    this.id,
    required this.gameId,
    this.routeId,
    required this.routeTitle,
    this.chapter = '',
    this.progressPercent = 0,
    this.note = '',
    this.isSpoiler = false,
    required this.createdAt,
  });

  factory ProgressHistoryEntry.fromRow(Map<String, Object?> r) =>
      ProgressHistoryEntry(
        id: r['id'] as int?,
        gameId: (r['game_id'] ?? 0) as int,
        routeId: r['route_id'] as int?,
        routeTitle: (r['route_title'] ?? '') as String,
        chapter: (r['chapter'] ?? '') as String,
        progressPercent: (r['progress_percent'] as num?)?.toInt() ?? 0,
        note: (r['note'] ?? '') as String,
        isSpoiler: ((r['is_spoiler'] ?? 0) as num).toInt() != 0,
        createdAt: DateTime.tryParse((r['created_at'] ?? '') as String) ??
            DateTime.now(),
      );
}

/// 本地收藏角色条目（KG-16）。
///
/// 通过 `charUid`（优先 `source:sourceId`）在系列作品间去重，`imagePath` 存相对数据目录路径。
class FavoriteCharacter {
  int? id;
  final String charUid;
  int? gameId;
  String gameName;
  String developer;
  String name;
  String originalName;
  String role;
  List<String> voiceActors;
  String imagePath;
  String source;
  String sourceId;
  String note;
  DateTime createdAt;

  FavoriteCharacter({
    this.id,
    required this.charUid,
    this.gameId,
    this.gameName = '',
    this.developer = '',
    required this.name,
    this.originalName = '',
    this.role = 'main',
    List<String>? voiceActors,
    this.imagePath = '',
    this.source = '',
    this.sourceId = '',
    this.note = '',
    DateTime? createdAt,
  })  : voiceActors = voiceActors ?? <String>[],
        createdAt = createdAt ?? DateTime.now();

  String get voiceActorLine =>
      voiceActors.isEmpty ? 'CV 未知' : voiceActors.join(' / ');

  Map<String, Object?> toRow() => {
        if (id != null) 'id': id,
        'char_uid': charUid,
        'game_id': gameId,
        'game_name': gameName,
        'developer': developer,
        'name': name,
        'original_name': originalName,
        'role': role,
        'voice_actors': jsonEncode(voiceActors),
        'image_path': MediaPaths.instance.toStored(imagePath),
        'source': source,
        'source_id': sourceId,
        'note': note,
        'created_at': createdAt.toIso8601String(),
      };

  factory FavoriteCharacter.fromRow(Map<String, Object?> r) {
    final rawVa = (r['voice_actors'] ?? '[]') as String;
    final vas = <String>[];
    try {
      final decoded = jsonDecode(rawVa);
      if (decoded is List) {
        for (final v in decoded) {
          final s = v.toString().trim();
          if (s.isNotEmpty) vas.add(s);
        }
      }
    } catch (_) {}
    return FavoriteCharacter(
      id: r['id'] as int?,
      charUid: (r['char_uid'] ?? '') as String,
      gameId: r['game_id'] as int?,
      gameName: (r['game_name'] ?? '') as String,
      developer: (r['developer'] ?? '') as String,
      name: (r['name'] ?? '') as String,
      originalName: (r['original_name'] ?? '') as String,
      role: (r['role'] ?? 'main') as String,
      voiceActors: vas,
      imagePath: (r['image_path'] ?? '') as String,
      source: (r['source'] ?? '') as String,
      sourceId: (r['source_id'] ?? '') as String,
      note: (r['note'] ?? '') as String,
      createdAt: DateTime.tryParse((r['created_at'] ?? '') as String) ??
          DateTime.now(),
    );
  }
}
