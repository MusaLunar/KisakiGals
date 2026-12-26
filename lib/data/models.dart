/// 数据模型（与 SQLite 表一一对应）。
library;

import 'dart:convert';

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
  })  : _row = null,
        aliases = aliases ?? [],
        screenshots = screenshots ?? [],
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
      };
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

  GameSession({
    this.id,
    required this.gameId,
    required this.start,
    required this.end,
    required this.seconds,
    this.closed = true,
  });

  String get date => fmtDate(start);

  static GameSession fromRow(Map<String, dynamic> r) => GameSession(
        id: r['id'] as int,
        gameId: r['game_id'] as int,
        start: DateTime.parse(r['start_ts'] as String),
        end: DateTime.parse(r['end_ts'] as String),
        seconds: (r['seconds'] ?? 0) as int,
        closed: (r['closed'] ?? 1) as int == 1,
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

/// 游玩路径节点（游戏截图时刻 + 文字笔记）。
class PlayPathNode {
  int? id;
  final int gameId;
  String imagePath;
  String note;
  DateTime createdAt;
  DateTime updatedAt;

  PlayPathNode({
    this.id,
    required this.gameId,
    this.imagePath = '',
    this.note = '',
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
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
      };

  factory PlayPathNode.fromRow(Map<String, Object?> r) => PlayPathNode(
        id: r['id'] as int?,
        gameId: (r['game_id'] ?? 0) as int,
        imagePath: (r['image_path'] ?? '') as String,
        note: (r['note'] ?? '') as String,
        createdAt: DateTime.tryParse((r['created_at'] ?? '') as String) ??
            DateTime.now(),
        updatedAt: DateTime.tryParse((r['updated_at'] ?? '') as String) ??
            DateTime.now(),
      );
}
