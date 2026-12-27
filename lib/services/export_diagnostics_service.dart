/// 首启引导判定、CSV/JSON/Markdown 数据导出与严格脱敏诊断包（KG-19）。
///
/// 安全与隐私边界：
/// - 升级用户（已有游戏或历史配置）永不重复弹出首启引导；
/// - CSV 导出自带 UTF-8 BOM（`\uFEFF`），确保中文 Excel 直接打开不乱码；
/// - 诊断包递归清理全部凭据、令牌、密码、邮箱、账号和本机绝对路径，并提供自检校验函数。
library;

import 'dart:convert';
import 'dart:io';

import '../core/constants.dart';
import '../core/utils.dart';
import '../data/models.dart';
import '../data/settings_store.dart';

class OnboardingPolicy {
  static const kCompleted = 'onboarding.completed';

  /// 仅当首次全新安装（未完成引导且库内为空、无既有用户配置）时返回 true；
  /// 升级用户（已有作品或已有非空配置）自动视为已完成，绝不打扰。
  static Future<bool> shouldShowFirstRun({
    required SettingsStore settings,
    required int gameCount,
  }) async {
    if (await settings.getBool(kCompleted, def: false)) return false;
    if (gameCount > 0) {
      await markCompleted(settings);
      return false;
    }
    final allSettings = await settings.all();
    final hasExistingConfig = allSettings.keys.any(
      (k) => k != kCompleted && (allSettings[k] ?? '').trim().isNotEmpty,
    );
    if (hasExistingConfig) {
      await markCompleted(settings);
      return false;
    }
    return true;
  }

  static Future<void> markCompleted(SettingsStore settings) =>
      settings.setBool(kCompleted, true);
}

class LibraryDataExporter {
  static String _csvCell(Object? value) {
    final s = (value ?? '').toString().replaceAll('\r\n', '\n');
    if (s.contains(',') || s.contains('"') || s.contains('\n')) {
      return '"${s.replaceAll('"', '""')}"';
    }
    return s;
  }

  /// 导出 RFC-4180 CSV（含 UTF-8 BOM `\uFEFF`，中文 Excel 直接正常显示）。
  static String exportCsv(List<Game> games) {
    final buf = StringBuffer('\uFEFF');
    buf.writeln([
      'ID',
      '中文名',
      '原名',
      '开发商',
      '发售日',
      '系列',
      '状态',
      '个人评分',
      '累计游玩(分钟)',
      '收藏',
      'R18',
      '短评',
    ].join(','));
    for (final g in games) {
      buf.writeln([
        g.id ?? '',
        g.nameCn,
        g.name,
        g.developer,
        g.releaseDate,
        g.series,
        g.playStatus.label,
        g.userRating > 0 ? g.userRating.toStringAsFixed(1) : '',
        (g.totalSeconds / 60).round(),
        g.isFavorite ? '是' : '否',
        g.nsfw ? '是' : '否',
        g.userReview,
      ].map(_csvCell).join(','));
    }
    return buf.toString();
  }

  /// 导出结构化 JSON（不含任何账号凭据或本机路径隐私）。
  static String exportJson(
    List<Game> games, {
    bool includeLocalPaths = false,
  }) {
    final payload = {
      'exportedBy': '${AppInfo.name} ${AppInfo.version}',
      'exportedAt': DateTime.now().toIso8601String(),
      'count': games.length,
      'games': [
        for (final g in games)
          {
            'id': g.id,
            'name': g.name,
            'nameCn': g.nameCn,
            'aliases': g.aliases,
            'developer': g.developer,
            'releaseDate': g.releaseDate,
            'series': g.series,
            'seriesOrder': g.seriesOrder,
            'playStatus': g.playStatus.name,
            'userRating': g.userRating,
            'subRatings': g.subRatings,
            'userReview': g.userReview,
            'isFavorite': g.isFavorite,
            'nsfw': g.nsfw,
            'totalSeconds': g.totalSeconds,
            'firstPlayedAt': g.firstPlayedAt?.toIso8601String(),
            'lastPlayedAt': g.lastPlayedAt?.toIso8601String(),
            if (includeLocalPaths) 'exePath': g.exePath,
          },
      ],
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// 导出可读 Markdown 表格。
  static String exportMarkdown(List<Game> games) {
    String esc(String s) =>
        s.replaceAll('|', r'\|').replaceAll('\r', '').replaceAll('\n', ' ');
    final buf = StringBuffer()
      ..writeln('# KisakiGals 游戏库导出')
      ..writeln()
      ..writeln('> 导出时间：${fmtDate(DateTime.now())} · 共 ${games.length} 部作品')
      ..writeln()
      ..writeln('| 作品名 | 开发商 | 发售日 | 状态 | 评分 | 游玩时长 |')
      ..writeln('| :--- | :--- | :--- | :--- | :---: | :---: |');
    for (final g in games) {
      final rating =
          g.userRating > 0 ? g.userRating.toStringAsFixed(1) : '—';
      buf.writeln(
        '| ${esc(g.displayName)} | ${esc(g.developer)} | ${esc(g.releaseDate)} '
        '| ${g.playStatus.label} | $rating | ${fmtDuration(g.totalSeconds)} |',
      );
    }
    return buf.toString();
  }
}

class DiagnosticsSanitizer {
  static final _sensitiveKeyPattern = RegExp(
    r'(token|secret|password|passwd|apikey|api_key|authorization|cookie|credential|passphrase|email|account|username|user_name|proxy|path|dir|exe|save|url|endpoint|bucket|access_key|secret_key|webhook|roots|ignored|pending|archive\.game_|launch_profile_|device\.id|dav\.history|dav\.last|searchgal_api|oauth|host|client_id|client_secret|helper)',
    caseSensitive: false,
  );

  static final _winPathRe = RegExp(r'[A-Za-z]:[\\/][^\s"\x27,;<>|]+');
  static final _pureLocalPathRe = RegExp(
    r'^(?:[A-Za-z]:[\\/].+|\\\\[A-Za-z0-9_.-]+\\.+|/(?:Users|home)/.+)$',
  );
  static final _uncPathRe = RegExp(r'\\\\[A-Za-z0-9_.-]+\\[^\s"\x27,;<>|]+');
  static final _unixHomeRe = RegExp(r'/(Users|home)/[^\s"\x27,;]+');
  static final _emailRe =
      RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}');
  static final _authUrlRe = RegExp(r'(https?://)[^/\s:@]+:[^/\s@]+@');
  static final _tokenLikeRe = RegExp(
    r'\b(sk-[A-Za-z0-9_-]{8,}|ghp_[A-Za-z0-9]{10,}|Bearer\s+[A-Za-z0-9._-]{8,}|AKIA[0-9A-Z]{12,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{6,})\b',
    caseSensitive: false,
  );

  static String scrubString(String raw) {
    final trimmed = raw.trim();
    if (_pureLocalPathRe.hasMatch(trimmed)) {
      return '[REDACTED_PATH]';
    }
    var s = raw;
    s = s.replaceAllMapped(_authUrlRe, (m) => '${m.group(1)}[REDACTED]@');
    s = s.replaceAll(_tokenLikeRe, '[REDACTED_TOKEN]');
    s = s.replaceAll(_emailRe, '[REDACTED_EMAIL]');
    s = s.replaceAll(_winPathRe, '[REDACTED_PATH]');
    s = s.replaceAll(_uncPathRe, '[REDACTED_PATH]');
    s = s.replaceAll(_unixHomeRe, '[REDACTED_PATH]');
    return s;
  }

  static dynamic _scrubSettingValue(String raw) {
    final trimmed = raw.trim();
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        final decoded = jsonDecode(trimmed);
        return scrubValue(decoded);
      } catch (_) {}
    }
    return scrubString(raw);
  }

  static dynamic scrubValue(dynamic value) {
    if (value is String) return scrubString(value);
    if (value is List) return [for (final item in value) scrubValue(item)];
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final entry in value.entries) {
        final k = entry.key.toString();
        if (_sensitiveKeyPattern.hasMatch(k)) {
          final vStr = (entry.value ?? '').toString().trim();
          out[k] = vStr.isEmpty ? '' : '[REDACTED]';
        } else {
          out[k] = scrubValue(entry.value);
        }
      }
      return out;
    }
    return value;
  }

  /// 生成严格脱敏后的诊断 JSON 文本（用户自主决定是否导出或分享）。
  static String buildSanitizedDiagnostics({
    required int gameCount,
    required int sessionCount,
    required Map<String, String> rawSettings,
    required List<String> connectedPlatforms,
    required List<String> installedPluginIds,
    Map<String, dynamic> extra = const {},
  }) {
    final safeSettings = <String, dynamic>{};
    for (final e in rawSettings.entries) {
      if (_sensitiveKeyPattern.hasMatch(e.key)) {
        safeSettings[e.key] = e.value.trim().isEmpty ? '(empty)' : '[REDACTED]';
      } else {
        safeSettings[e.key] = _scrubSettingValue(e.value);
      }
    }
    final bundle = {
      'app': AppInfo.name,
      'version': AppInfo.version,
      'generatedAt': DateTime.now().toIso8601String(),
      'platform': Platform.operatingSystem,
      'dartVersion': Platform.version.split(' ').first,
      'counts': {
        'games': gameCount,
        'sessions': sessionCount,
        'connectedPlatforms': connectedPlatforms.length,
        'installedPlugins': installedPluginIds.length,
      },
      'installedPluginIds': installedPluginIds,
      'settings': safeSettings,
      'extra': scrubValue(extra),
    };
    return const JsonEncoder.withIndent('  ').convert(bundle);
  }

  /// 脱敏自检：若输出中残留任何 Windows/Unix 路径、邮箱或令牌特征，返回具体命中项列表。
  static List<String> scanForLeaks(String text) {
    final hits = <String>[];
    if (_winPathRe.hasMatch(text)) hits.add('windows_path');
    if (_uncPathRe.hasMatch(text)) hits.add('unc_path');
    if (_unixHomeRe.hasMatch(text)) hits.add('unix_home_path');
    if (_emailRe.hasMatch(text)) hits.add('email');
    if (_tokenLikeRe.hasMatch(text)) hits.add('token');
    if (_authUrlRe.hasMatch(text)) hits.add('auth_url');
    return hits;
  }
}
