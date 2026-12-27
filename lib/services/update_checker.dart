/// GitHub Releases 检查更新服务。
///
/// 通过 GitHub REST API 查询 `MusaLunar/KisakiGals` 的最新 Release / Tag，
/// 比较语义化版本号（支持 `v1.1.0`、`1.0.1`、`0.9.1-beta` 等格式），
/// 并提取 Windows 安装包/压缩包下载链接与更新日志。
library;

import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../core/constants.dart';

class UpdateCheckResult {
  final bool ok;
  final bool hasUpdate;
  final String currentVersion;
  final String latestVersion;
  final String releaseTitle;
  final String releaseNotes;
  final String htmlUrl;
  final String? downloadUrl;
  final String? publishedAt;
  final String message;

  const UpdateCheckResult({
    required this.ok,
    required this.hasUpdate,
    required this.currentVersion,
    required this.latestVersion,
    this.releaseTitle = '',
    this.releaseNotes = '',
    this.htmlUrl = '',
    this.downloadUrl,
    this.publishedAt,
    required this.message,
  });
}

class GithubUpdateChecker {
  static const _owner = 'MusaLunar';
  static const _repo = 'KisakiGals';
  static const _latestReleaseUrl =
      'https://api.github.com/repos/$_owner/$_repo/releases/latest';
  static const _releasesListUrl =
      'https://api.github.com/repos/$_owner/$_repo/releases?per_page=30';
  static const _tagsListUrl =
      'https://api.github.com/repos/$_owner/$_repo/tags?per_page=30';

  /// 仅接受正式应用语义化版本 Tag（如 `1.3.0-early-access.1`、`v1.2.1`），
  /// 排除 `plugins-v1` 等非应用/插件发布标签。
  static final RegExp _appSemVerPattern = RegExp(
    r'^[vV]?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$',
  );
  static final RegExp _digitsOnly = RegExp(r'^\d+$');

  final String? proxy;
  final Dio Function({required bool useProxy})? _dioBuilder;

  GithubUpdateChecker({
    this.proxy,
    Dio Function({required bool useProxy})? dioBuilder,
  }) : _dioBuilder = dioBuilder;

  Dio _buildDio({required bool useProxy}) {
    if (_dioBuilder != null) return _dioBuilder(useProxy: useProxy);
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
      headers: {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'MusaLunar/${AppInfo.name}/${AppInfo.version}',
        'X-GitHub-Api-Version': '2022-11-28',
      },
      validateStatus: (s) => s != null && s < 500,
    ));
    if (useProxy && proxy != null && proxy!.trim().isNotEmpty) {
      dio.httpClientAdapter = IOHttpClientAdapter()
        ..createHttpClient = () {
          final client = HttpClient();
          client.findProxy =
              (uri) => 'PROXY ${proxy!.replaceFirst(RegExp(r'^https?://'), '')}';
          return client;
        };
    }
    return dio;
  }

  /// 检查是否有新版本。若配置了代理且代理握手失败，自动回退直连重试一次。
  Future<UpdateCheckResult> check({
    String currentVersion = AppInfo.version,
  }) async {
    final hasProxy = proxy != null && proxy!.trim().isNotEmpty;
    try {
      return await _checkWithDio(_buildDio(useProxy: hasProxy), currentVersion);
    } catch (e) {
      if (hasProxy) {
        try {
          return await _checkWithDio(_buildDio(useProxy: false), currentVersion);
        } catch (e2) {
          return _errorResult(currentVersion, e2);
        }
      }
      return _errorResult(currentVersion, e);
    }
  }

  Future<UpdateCheckResult> _checkWithDio(
      Dio dio, String currentVersion) async {
    final includePreReleases = isPreRelease(currentVersion);
    try {
      if (includePreReleases) {
        // 预发布通道客户端（如 1.3.0-early-access.1）：
        // /releases/latest 仅返回稳定版，因此直接拉取 Release 列表并同时兼容后续预发布与更新的正式版，
        // 同时过滤草稿、插件/非应用 Tag，且不将旧稳定版视为更新。
        final listResp = await dio.get(_releasesListUrl);
        if (listResp.statusCode == 200 && listResp.data is List) {
          final best = selectBestRelease(
            listResp.data as List,
            includePreReleases: true,
          );
          if (best != null) {
            return _parseReleaseMap(best, currentVersion);
          }
          return await _checkTagsFallback(
            dio,
            currentVersion,
            includePreReleases: true,
          );
        }
        if (listResp.statusCode == 404) {
          return await _checkTagsFallback(
            dio,
            currentVersion,
            includePreReleases: true,
          );
        }
        return _httpErrorResult(currentVersion, listResp.statusCode);
      }

      // 稳定通道客户端：优先查询 /releases/latest，绝不推送预发布或草稿版本。
      final r = await dio.get(_latestReleaseUrl);
      if (r.statusCode == 200 && r.data is Map) {
        final m = Map<String, dynamic>.from(r.data as Map);
        if (isEligibleRelease(m, includePreReleases: false)) {
          return _parseReleaseMap(m, currentVersion);
        }
      }

      // 若 /releases/latest 为 404 或指向了非应用 Tag，从 /releases 列表筛选最高稳定应用版本。
      if (r.statusCode == 404 || r.statusCode == 200) {
        final listResp = await dio.get(_releasesListUrl);
        if (listResp.statusCode == 200 && listResp.data is List) {
          final best = selectBestRelease(
            listResp.data as List,
            includePreReleases: false,
          );
          if (best != null) {
            return _parseReleaseMap(best, currentVersion);
          }
        }
        return await _checkTagsFallback(
          dio,
          currentVersion,
          includePreReleases: false,
        );
      }

      return _httpErrorResult(currentVersion, r.statusCode);
    } finally {
      dio.close(force: true);
    }
  }

  Future<UpdateCheckResult> _checkTagsFallback(
    Dio dio,
    String currentVersion, {
    required bool includePreReleases,
  }) async {
    final tagResp = await dio.get(_tagsListUrl);
    if (tagResp.statusCode == 200 && tagResp.data is List) {
      final bestTag = selectBestTag(
        tagResp.data as List,
        includePreReleases: includePreReleases,
      );
      if (bestTag == null || bestTag.isEmpty) {
        return UpdateCheckResult(
          ok: true,
          hasUpdate: false,
          currentVersion: currentVersion,
          latestVersion: cleanVersion(currentVersion),
          htmlUrl: '${AppInfo.repository}/releases',
          message: '当前已是最新版本 v$currentVersion',
        );
      }
      final hasNew = compareVersions(bestTag, currentVersion) > 0;
      return UpdateCheckResult(
        ok: true,
        hasUpdate: hasNew,
        currentVersion: currentVersion,
        latestVersion: bestTag,
        releaseTitle: 'v$bestTag',
        htmlUrl: '${AppInfo.repository}/releases',
        message: hasNew
            ? '发现新版本 v$bestTag（当前 v$currentVersion）'
            : '当前已是最新版本 v$currentVersion',
      );
    }
    return _httpErrorResult(currentVersion, tagResp.statusCode);
  }

  UpdateCheckResult _httpErrorResult(String currentVersion, int? statusCode) {
    if (statusCode == 403 || statusCode == 429) {
      return UpdateCheckResult(
        ok: false,
        hasUpdate: false,
        currentVersion: currentVersion,
        latestVersion: currentVersion,
        htmlUrl: '${AppInfo.repository}/releases',
        message: 'GitHub API 请求受限（HTTP $statusCode），请稍后再试',
      );
    }
    return UpdateCheckResult(
      ok: false,
      hasUpdate: false,
      currentVersion: currentVersion,
      latestVersion: currentVersion,
      htmlUrl: '${AppInfo.repository}/releases',
      message: '检查更新失败（HTTP $statusCode）',
    );
  }

  UpdateCheckResult _parseReleaseMap(
      Map<String, dynamic> m, String currentVersion) {
    final rawTag = (m['tag_name'] ?? m['name'] ?? '').toString().trim();
    final latest = cleanVersion(rawTag);
    final title = (m['name'] ?? rawTag).toString().trim();
    final body = (m['body'] ?? '').toString().trim();
    final htmlUrl =
        (m['html_url'] ?? '${AppInfo.repository}/releases').toString().trim();
    final publishedAt = (m['published_at'] ?? '').toString().trim();

    String? downloadUrl;
    final assets = (m['assets'] as List?) ?? const [];
    for (final a in assets) {
      if (a is! Map) continue;
      final am = Map<String, dynamic>.from(a);
      final name = (am['name'] ?? '').toString().toLowerCase();
      final url = (am['browser_download_url'] ?? '').toString().trim();
      if (url.isEmpty) continue;
      if (name.endsWith('.exe') ||
          name.endsWith('.zip') ||
          name.endsWith('.7z') ||
          name.endsWith('.msix')) {
        downloadUrl = url;
        if (name.contains('setup') ||
            name.contains('installer') ||
            name.endsWith('.exe')) {
          break;
        }
      }
    }

    if (latest.isEmpty) {
      return UpdateCheckResult(
        ok: true,
        hasUpdate: false,
        currentVersion: currentVersion,
        latestVersion: currentVersion,
        htmlUrl: htmlUrl,
        message: '当前已是最新版本 v$currentVersion',
      );
    }

    final hasNew = compareVersions(latest, currentVersion) > 0;
    return UpdateCheckResult(
      ok: true,
      hasUpdate: hasNew,
      currentVersion: currentVersion,
      latestVersion: latest,
      releaseTitle: title.isEmpty ? 'v$latest' : title,
      releaseNotes: body,
      htmlUrl: htmlUrl,
      downloadUrl: downloadUrl,
      publishedAt: publishedAt.length >= 10
          ? publishedAt.substring(0, 10)
          : publishedAt,
      message: hasNew
          ? '发现新版本 v$latest（当前 v$currentVersion）'
          : '当前已是最新版本 v$currentVersion',
    );
  }

  UpdateCheckResult _errorResult(String currentVersion, Object e) {
    final s = e.toString().toLowerCase();
    String msg = '无法连接 GitHub 检查更新，请检查网络或代理设置';
    if (s.contains('timeout') || s.contains('timed out')) {
      msg = '连接 GitHub 超时，请检查网络或代理设置';
    }
    return UpdateCheckResult(
      ok: false,
      hasUpdate: false,
      currentVersion: currentVersion,
      latestVersion: currentVersion,
      htmlUrl: '${AppInfo.repository}/releases',
      message: msg,
    );
  }

  /// 去掉前缀 `v`/`V` 及构建号 `+...`。
  static String cleanVersion(String raw) {
    var s = raw.trim();
    s = s.replaceFirst(RegExp(r'^[vV]\s*'), '');
    final plus = s.indexOf('+');
    if (plus >= 0) s = s.substring(0, plus);
    return s.trim();
  }

  /// 判断原始 Tag 是否为合法的 KisakiGals 应用语义化版本。
  static bool isValidAppVersionTag(String raw) =>
      _appSemVerPattern.hasMatch(raw.trim());

  /// 判断版本字符串是否属于预发布版本（含 `-<prerelease>` 标识）。
  static bool isPreRelease(String raw) {
    final cleaned = cleanVersion(raw);
    final dash = cleaned.indexOf('-');
    return dash > 0 && dash < cleaned.length - 1;
  }

  /// 判断单条 GitHub Release 是否符合当前通道的更新候选条件。
  static bool isEligibleRelease(
    Map<String, dynamic> m, {
    required bool includePreReleases,
  }) {
    if (m['draft'] == true) return false;
    final rawTag = (m['tag_name'] ?? '').toString().trim();
    if (!isValidAppVersionTag(rawTag)) return false;
    final taggedPre = m['prerelease'] == true || isPreRelease(rawTag);
    if (!includePreReleases && taggedPre) return false;
    return true;
  }

  /// 从 GitHub Releases 列表中筛选出符合通道条件的最高版本 Release。
  static Map<String, dynamic>? selectBestRelease(
    List<dynamic> releases, {
    required bool includePreReleases,
  }) {
    Map<String, dynamic>? best;
    String? bestVersion;
    for (final item in releases) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      if (!isEligibleRelease(m, includePreReleases: includePreReleases)) {
        continue;
      }
      final ver = cleanVersion((m['tag_name'] ?? '').toString());
      if (best == null || compareVersions(ver, bestVersion!) > 0) {
        best = m;
        bestVersion = ver;
      }
    }
    return best;
  }

  /// 从 Git Tags 列表中筛选出符合通道条件的最高应用版本。
  static String? selectBestTag(
    List<dynamic> tags, {
    required bool includePreReleases,
  }) {
    String? best;
    for (final item in tags) {
      if (item is! Map) continue;
      final rawName = (item['name'] ?? '').toString().trim();
      if (!isValidAppVersionTag(rawName)) continue;
      if (!includePreReleases && isPreRelease(rawName)) continue;
      final ver = cleanVersion(rawName);
      if (best == null || compareVersions(ver, best) > 0) {
        best = ver;
      }
    }
    return best;
  }

  /// 按 SemVer 2.0.0 标识符规则比较两个语义化版本号：
  /// `> 0` 表示 `a > b`；`== 0` 表示相等；`< 0` 表示 `a < b`。
  ///
  /// - 忽略前缀 `v`/`V` 与构建元数据 `+...`（如 `+6`）；
  /// - 同主次修订号时正式版高于预发布版（`1.3.0 > 1.3.0-early-access.1`）；
  /// - 预发布后缀按 `.` 拆分逐标识符比较：纯数字按数值比较（`.10 > .2`），
  ///   数字标识符优先级低于非数字标识符，前缀相同时标识符更多者更高。
  static int compareVersions(String a, String b) {
    final ca = cleanVersion(a);
    final cb = cleanVersion(b);
    if (ca == cb) return 0;

    final aDash = ca.indexOf('-');
    final bDash = cb.indexOf('-');
    final aCore = aDash >= 0 ? ca.substring(0, aDash) : ca;
    final bCore = bDash >= 0 ? cb.substring(0, bDash) : cb;

    final aNums = aCore
        .split('.')
        .map((s) => int.tryParse(s.replaceAll(RegExp(r'\D'), '')) ?? 0)
        .toList();
    final bNums = bCore
        .split('.')
        .map((s) => int.tryParse(s.replaceAll(RegExp(r'\D'), '')) ?? 0)
        .toList();

    final maxLen = aNums.length > bNums.length ? aNums.length : bNums.length;
    for (var i = 0; i < maxLen; i++) {
      final na = i < aNums.length ? aNums[i] : 0;
      final nb = i < bNums.length ? bNums[i] : 0;
      if (na != nb) return na.compareTo(nb);
    }

    final aPre = aDash >= 0 ? ca.substring(aDash + 1) : '';
    final bPre = bDash >= 0 ? cb.substring(bDash + 1) : '';
    if (aPre.isEmpty && bPre.isEmpty) return 0;
    if (aPre.isEmpty && bPre.isNotEmpty) return 1;
    if (aPre.isNotEmpty && bPre.isEmpty) return -1;

    final aIds = aPre.split('.');
    final bIds = bPre.split('.');
    final minIds = aIds.length < bIds.length ? aIds.length : bIds.length;
    for (var i = 0; i < minIds; i++) {
      final ai = aIds[i];
      final bi = bIds[i];
      if (ai == bi) continue;

      final aIsNum = _digitsOnly.hasMatch(ai);
      final bIsNum = _digitsOnly.hasMatch(bi);
      if (aIsNum && bIsNum) {
        final cmp = BigInt.parse(ai).compareTo(BigInt.parse(bi));
        if (cmp != 0) return cmp;
      } else if (aIsNum && !bIsNum) {
        return -1;
      } else if (!aIsNum && bIsNum) {
        return 1;
      } else {
        final cmp = ai.compareTo(bi);
        if (cmp != 0) return cmp;
      }
    }
    return aIds.length.compareTo(bIds.length);
  }
}
