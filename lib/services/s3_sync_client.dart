/// 可选 S3 兼容对象存储同步后端（AWS Signature Version 4，纯 Dart 实现）。
///
/// 安全与兼容性约束：
/// - 保留与 WebDAV 相同的 KG1 / AES-GCM 端到端加密格式与内容寻址对象布局；
/// - 除本机回环测试地址外强制 HTTPS，禁止跟随重定向泄露签名；
/// - 并发发布通过独占锁对象（`If-None-Match: *`）与发布前清单校验防止旧清单覆写新版本。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;

import 'webdav_client.dart';

class S3SyncClient implements SyncRemoteClient {
  @override
  final DavConfig config;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12);

  @override
  int requests = 0;
  @override
  int bytesUploaded = 0;
  @override
  int bytesDownloaded = 0;

  S3SyncClient(this.config);

  @override
  void close() => _http.close(force: true);

  String _objectKey(String name) {
    if (!RegExp(r'^[a-zA-Z0-9_.-]+$').hasMatch(name) ||
        name == '..' ||
        name == '.') {
      throw StateError('同步对象名不合法');
    }
    var pref = config.prefix.trim().replaceAll('\\', '/');
    while (pref.startsWith('/')) {
      pref = pref.substring(1);
    }
    if (pref.isNotEmpty && !pref.endsWith('/')) pref = '$pref/';
    return '$pref$name';
  }

  Uri _objectUri(String key) {
    final base = config.endpoint;
    final bucket = config.bucket.trim();
    final keySegments = key.split('/').where((s) => s.isNotEmpty).toList();
    if (config.pathStyle) {
      return base.replace(
        pathSegments: [
          ...base.pathSegments.where((s) => s.isNotEmpty),
          bucket,
          ...keySegments,
        ],
      );
    }
    return base.replace(
      host: '$bucket.${base.host}',
      pathSegments: [
        ...base.pathSegments.where((s) => s.isNotEmpty),
        ...keySegments,
      ],
    );
  }

  static String _awsUriEncode(String path) => path
      .split('/')
      .map((seg) => Uri.encodeComponent(seg)
          .replaceAll('!', '%21')
          .replaceAll("'", '%27')
          .replaceAll('(', '%28')
          .replaceAll(')', '%29')
          .replaceAll('*', '%2A'))
      .join('/');

  static List<int> _hmac(List<int> key, String data) =>
      hash.Hmac(hash.sha256, key).convert(utf8.encode(data)).bytes;

  static String _formatAmzDate(DateTime utc) {
    String p2(int v) => v.toString().padLeft(2, '0');
    return '${utc.year}${p2(utc.month)}${p2(utc.day)}T'
        '${p2(utc.hour)}${p2(utc.minute)}${p2(utc.second)}Z';
  }

  Map<String, String> _signHeaders({
    required String method,
    required Uri uri,
    required List<int> payload,
    Map<String, String> extraHeaders = const {},
    DateTime? nowUtc,
  }) {
    final utc = (nowUtc ?? DateTime.now()).toUtc();
    final amzDate = _formatAmzDate(utc);
    final dateStamp = amzDate.substring(0, 8);
    final region = config.region.trim().isEmpty ? 'us-east-1' : config.region.trim();
    final payloadHash = hash.sha256.convert(payload).toString();
    final hostHeader = uri.hasPort &&
            !((uri.scheme == 'https' && uri.port == 443) ||
                (uri.scheme == 'http' && uri.port == 80))
        ? '${uri.host}:${uri.port}'
        : uri.host;

    final headers = <String, String>{
      'host': hostHeader,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amzDate,
      for (final e in extraHeaders.entries) e.key.toLowerCase(): e.value.trim(),
    };
    final sortedKeys = headers.keys.toList()..sort();
    final canonicalHeaders =
        sortedKeys.map((k) => '$k:${headers[k]}\n').join();
    final signedHeaders = sortedKeys.join(';');
    final canonicalUri = _awsUriEncode(uri.path.isEmpty ? '/' : uri.path);
    final canonicalRequest = [
      method.toUpperCase(),
      canonicalUri,
      '', // no query string
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');

    final scope = '$dateStamp/$region/s3/aws4_request';
    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      scope,
      hash.sha256.convert(utf8.encode(canonicalRequest)).toString(),
    ].join('\n');

    final kDate = _hmac(utf8.encode('AWS4${config.password}'), dateStamp);
    final kRegion = _hmac(kDate, region);
    final kService = _hmac(kRegion, 's3');
    final kSigning = _hmac(kService, 'aws4_request');
    final signature = hash.Hmac(hash.sha256, kSigning)
        .convert(utf8.encode(stringToSign))
        .toString();

    return {
      ...headers,
      'authorization':
          'AWS4-HMAC-SHA256 Credential=${config.user.trim()}/$scope, '
              'SignedHeaders=$signedHeaders, Signature=$signature',
    };
  }

  Future<({int status, Uint8List body, String? etag})> _request(
    String method,
    String name, {
    List<int>? body,
    Map<String, String> extraHeaders = const {},
    bool mayMiss = false,
  }) async {
    requests++;
    final key = _objectKey(name);
    final uri = _objectUri(key);
    final payload = body ?? const <int>[];
    final signed = _signHeaders(
      method: method,
      uri: uri,
      payload: payload,
      extraHeaders: extraHeaders,
    );
    final req =
        await _http.openUrl(method, uri).timeout(const Duration(seconds: 16));
    req.followRedirects = false;
    for (final e in signed.entries) {
      if (e.key == 'host') continue;
      req.headers.set(e.key, e.value);
    }
    req.headers.set('User-Agent', 'KisakiGals/1 S3');
    if (body != null) {
      req.headers.set('Content-Type', 'application/octet-stream');
      req.contentLength = body.length;
      bytesUploaded += body.length;
      req.add(body);
    }
    final res = await req.close().timeout(const Duration(seconds: 55));
    final code = res.statusCode;
    final etag = res.headers.value('etag');
    if (code == 404 && mayMiss) {
      await res.drain<void>().timeout(const Duration(seconds: 12));
      return (status: code, body: Uint8List(0), etag: null);
    }
    if (code < 200 || code >= 300) {
      await res.drain<void>().timeout(const Duration(seconds: 12));
      final hint = switch (code) {
        401 || 403 => '请检查 Access Key、Secret Key 与 Bucket 权限',
        404 => '请确认 Bucket 名称与 Endpoint 正确',
        409 || 412 => '其他设备正在写入同步库，请稍后重试',
        413 || 507 => '对象过大或存储配额不足',
        429 => '对象存储限流，请稍后重试',
        >= 300 && < 400 => '请填写不含重定向的完整 S3 Endpoint',
        _ => '请检查对象存储服务状态与 S3 兼容性',
      };
      throw StateError('S3 $method · HTTP $code，$hint');
    }
    final buf = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(const Duration(seconds: 35))) {
      if (buf.length + chunk.length > 100 * 1024 * 1024) {
        throw StateError('单个同步文件超过 100 MB');
      }
      buf.add(chunk);
    }
    final data = buf.takeBytes();
    bytesDownloaded += data.length;
    return (status: code, body: data, etag: etag);
  }

  @override
  Future<void> prepare() async {
    // 校验 Endpoint / Bucket 配置有效性
    config.endpoint;
  }

  @override
  Future<Uint8List?> get(String name) async {
    final res = await _request('GET', name, mayMiss: true);
    return res.status == 404 ? null : res.body;
  }

  Future<void> _delete(String name) async {
    await _request('DELETE', name, mayMiss: true);
  }

  @override
  Future<void> test() async {
    await prepare();
    final name = 'test-${randomId()}';
    final value = randomBytes(32);
    try {
      await publish(name, value);
      final readBack = await get(name);
      if (digest(readBack ?? const []) != digest(value)) {
        throw StateError('S3 读回校验失败');
      }
    } finally {
      await _delete(name);
    }
  }

  @override
  Future<void> publish(String name, Uint8List data) async {
    await _request('PUT', name, body: data);
  }

  @override
  Future<void> commit(Uint8List? previous, Uint8List next) async {
    // 使用独占条件锁对象（If-None-Match: *）并在临界区内校验远端清单摘要，防止并发覆盖
    const lockName = 'writing.lock';
    var locked = false;
    try {
      await _request(
        'PUT',
        lockName,
        body: utf8.encode(DateTime.now().toUtc().toIso8601String()),
        extraHeaders: {'If-None-Match': '*'},
      );
      locked = true;
      final now = await get(DavClient.manifest);
      if ((now == null) != (previous == null) ||
          digest(now ?? const []) != digest(previous ?? const [])) {
        throw StateError('其他设备刚刚更新了同步库，请重新同步');
      }
      await publish(DavClient.manifest, next);
    } finally {
      if (locked) {
        try {
          await _delete(lockName);
        } catch (_) {}
      }
    }
  }
}

/// 根据配置创建对应的远端同步客户端（默认 WebDAV，可选 S3 兼容后端）。
SyncRemoteClient createSyncRemoteClient(DavConfig cfg) =>
    cfg.isS3 ? S3SyncClient(cfg) : DavClient(cfg);
