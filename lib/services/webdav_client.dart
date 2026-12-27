import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:ffi/ffi.dart';
import 'package:pointycastle/export.dart';
import 'package:win32/win32.dart' as win;

typedef Json = Map<String, dynamic>;
Json object(Object? data) => Map<String, dynamic>.from((data ?? const {}) as Map);
Uint8List randomBytes(int n) {
  final rng = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => rng.nextInt(256)));
}

String digest(List<int> data) => hash.sha256.convert(data).toString();
String randomId() => digest(randomBytes(32)).substring(0, 32);

/// DPAPI only. A failure must never downgrade to saving a plaintext password.
String protectDav(String input, {bool open = false}) => using((arena) {
      final bytes = open ? base64Decode(input) : utf8.encode(input);
      final data = arena<win.CRYPT_INTEGER_BLOB>();
      data.ref.cbData = bytes.length;
      data.ref.pbData = arena<Uint8>(bytes.length)
        ..asTypedList(bytes.length).setAll(0, bytes);
      final out = arena<win.CRYPT_INTEGER_BLOB>();
      final ok = open
          ? win.CryptUnprotectData(data, nullptr, nullptr, nullptr, nullptr, 1, out)
          : win.CryptProtectData(data, nullptr, nullptr, nullptr, nullptr, 1, out);
      if (ok == 0) throw StateError('无法访问当前 Windows 用户的同步凭据，请重新配置');
      try {
        final result = out.ref.pbData.asTypedList(out.ref.cbData);
        return open ? utf8.decode(result) : base64Encode(result);
      } finally {
        win.LocalFree(out.ref.pbData);
      }
    });

class DavConfig {
  final String address, user, password, phrase;
  final bool auto;
  final Set<String> extras;
  final String backend; // 'webdav' | 's3'
  final String bucket;
  final String region;
  final String prefix;
  final bool pathStyle;

  const DavConfig(
    this.address,
    this.user,
    this.password, {
    this.phrase = '',
    this.auto = true,
    this.extras = const {},
    this.backend = 'webdav',
    this.bucket = '',
    this.region = 'us-east-1',
    this.prefix = 'KisakiGals/',
    this.pathStyle = true,
  });

  bool get isS3 => backend == 's3';

  String get identity => isS3
      ? digest(utf8.encode('s3\n$endpoint\n$bucket\n$prefix\n$user'))
      : digest(utf8.encode('$base\n$user'));

  String get displayEndpoint {
    try {
      return isS3 ? '${endpoint.host}/$bucket' : base.host;
    } catch (_) {
      return isS3 ? bucket : address;
    }
  }

  Uri get endpoint {
    final url = Uri.tryParse(address.trim());
    if (url == null ||
        url.host.isEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        url.userInfo.isNotEmpty ||
        (url.scheme != 'https' &&
            !(url.scheme == 'http' &&
                ['127.0.0.1', '::1', 'localhost'].contains(url.host)))) {
      throw StateError(isS3
          ? '请输入不含账号、参数的 HTTPS S3 Endpoint 地址'
          : '请输入不含账号、参数的 HTTPS WebDAV 地址');
    }
    if (user.trim().isEmpty || password.isEmpty) {
      throw StateError(isS3 ? '请填写 Access Key ID 与 Secret Access Key' : '请填写用户名和应用密码');
    }
    if (!isS3 && user.contains(':')) {
      throw StateError('请填写用户名和应用密码');
    }
    if (isS3 && bucket.trim().isEmpty) {
      throw StateError('请填写 S3 Bucket 名称');
    }
    return url;
  }

  Uri get base {
    final url = endpoint;
    if (isS3) return url;
    return url.replace(
        pathSegments: [...url.pathSegments.where((s) => s.isNotEmpty), 'KisakiGals', '']);
  }

  String encode() => protectDav(jsonEncode({
        'address': address,
        'user': user,
        'password': password,
        'phrase': phrase,
        'auto': auto,
        'extras': extras.toList(),
        if (isS3) 'backend': 's3',
        if (bucket.isNotEmpty) 'bucket': bucket,
        if (region != 'us-east-1') 'region': region,
        if (prefix != 'KisakiGals/') 'prefix': prefix,
        if (!pathStyle) 'pathStyle': false,
      }));
  static DavConfig decode(String value) {
    final m = jsonDecode(protectDav(value, open: true));
    return DavConfig(
      m['address'],
      m['user'],
      m['password'],
      phrase: m['phrase'] ?? '',
      auto: m['auto'] ?? true,
      extras: Set<String>.from(m['extras'] ?? const []),
      backend: (m['backend'] ?? 'webdav') as String,
      bucket: (m['bucket'] ?? '') as String,
      region: (m['region'] ?? 'us-east-1') as String,
      prefix: (m['prefix'] ?? 'KisakiGals/') as String,
      pathStyle: (m['pathStyle'] ?? true) as bool,
    );
  }
}

/// 同步历史记录（严格脱敏：不包含密码、AccessKey、SecretKey 或独立口令）。
class SyncHistoryEntry {
  final DateTime timestamp;
  final String backend; // webdav | s3
  final String endpointHost;
  final String outcome; // success | conflicts | error
  final String summary;
  final int bytesUploaded;
  final int bytesDownloaded;
  final int requests;
  final int gamesCount;
  final int conflictsCount;

  const SyncHistoryEntry({
    required this.timestamp,
    required this.backend,
    required this.endpointHost,
    required this.outcome,
    required this.summary,
    this.bytesUploaded = 0,
    this.bytesDownloaded = 0,
    this.requests = 0,
    this.gamesCount = 0,
    this.conflictsCount = 0,
  });

  Json toJson() => {
        'ts': timestamp.toIso8601String(),
        'backend': backend,
        'host': endpointHost,
        'outcome': outcome,
        'summary': summary,
        'up': bytesUploaded,
        'down': bytesDownloaded,
        'req': requests,
        'games': gamesCount,
        'conflicts': conflictsCount,
      };

  static SyncHistoryEntry fromJson(Map<String, dynamic> m) => SyncHistoryEntry(
        timestamp: DateTime.tryParse('${m['ts'] ?? ''}') ?? DateTime.now(),
        backend: (m['backend'] ?? 'webdav').toString(),
        endpointHost: (m['host'] ?? '').toString(),
        outcome: (m['outcome'] ?? 'success').toString(),
        summary: (m['summary'] ?? '').toString(),
        bytesUploaded: (m['up'] as num?)?.toInt() ?? 0,
        bytesDownloaded: (m['down'] as num?)?.toInt() ?? 0,
        requests: (m['req'] as num?)?.toInt() ?? 0,
        gamesCount: (m['games'] as num?)?.toInt() ?? 0,
        conflictsCount: (m['conflicts'] as num?)?.toInt() ?? 0,
      );
}

/// 同步前本地待传流量估算结果。
class SyncTransferEstimate {
  final int manifestBytes;
  final int pendingUploadBytes;
  final int pendingFiles;
  final Map<String, int> bytesByCategory;

  const SyncTransferEstimate({
    required this.manifestBytes,
    required this.pendingUploadBytes,
    required this.pendingFiles,
    required this.bytesByCategory,
  });

  int get totalEstimatedUploadBytes => manifestBytes + pendingUploadBytes;
}

/// 远端对象同步客户端抽象（由 WebDAV 与可选 S3 兼容后端共同实现）。
abstract interface class SyncRemoteClient {
  DavConfig get config;
  int get requests;
  int get bytesUploaded;
  int get bytesDownloaded;
  Future<void> prepare();
  Future<Uint8List?> get(String name);
  Future<void> test();
  Future<void> publish(String name, Uint8List data);
  Future<void> commit(Uint8List? previous, Uint8List next);
  void close();
}

class DavCipher {
  final Uint8List salt;
  final Uint8List? _key;
  const DavCipher._(this.salt, this._key);

  static Future<DavCipher> create(String phrase, [Uint8List? manifest]) async {
    if (manifest != null) {
      if (manifest.length < 20 ||
          ascii.decode(manifest.sublist(0, 3)) != 'KG1' ||
          manifest[3] > 1) {
        throw StateError('同步文件损坏或版本不支持，已保留本机数据');
      }
      if ((manifest[3] == 1) != phrase.isNotEmpty) {
        throw StateError(manifest[3] == 1 ? '云端已加密，请输入独立口令' : '云端未加密，切换加密方式请新建空的同步目录');
      }
    }
    final salt = manifest == null ? randomBytes(16) : manifest.sublist(4, 20);
    if (phrase.isEmpty) return DavCipher._(salt, null);
    if (phrase.length < 8) throw StateError('独立口令请至少使用 8 个字符');
    final key = await Isolate.run(() {
      final kdf = Scrypt()..init(ScryptParameters(1 << 15, 8, 3, 32, salt));
      return kdf.process(utf8.encode(phrase));
    });
    return DavCipher._(salt, key);
  }

  String fileId(Uint8List bytes) =>
      hash.Hmac(hash.sha256, _key ?? salt).convert(bytes).toString();
  Uint8List seal(String name, Uint8List bytes) {
    final header = [75, 71, 49, _key == null ? 0 : 1, ...salt];
    if (_key == null) {
      return (BytesBuilder(copy: false)
            ..add(header)
            ..add(hash.sha256.convert(bytes).bytes)
            ..add(bytes))
          .takeBytes();
    }
    final iv = randomBytes(12);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
          true,
          AEADParameters(KeyParameter(_key), 128, iv,
              Uint8List.fromList([...header, ...utf8.encode(name)])));
    return (BytesBuilder(copy: false)
          ..add(header)
          ..add(iv)
          ..add(cipher.process(bytes)))
        .takeBytes();
  }

  Uint8List unseal(String name, Uint8List file) {
    try {
      final header = file.sublist(0, 20);
      if (header[3] != (_key == null ? 0 : 1) ||
          base64Encode(header.sublist(4)) != base64Encode(salt)) {
        throw const FormatException();
      }
      if (_key == null) {
        final content = Uint8List.sublistView(file, 52);
        if (base64Encode(file.sublist(20, 52)) !=
            base64Encode(hash.sha256.convert(content).bytes)) {
          throw const FormatException();
        }
        return content;
      }
      final cipher = GCMBlockCipher(AESEngine())
        ..init(
            false,
            AEADParameters(KeyParameter(_key), 128, file.sublist(20, 32),
                Uint8List.fromList([...header, ...utf8.encode(name)])));
      return cipher.process(Uint8List.sublistView(file, 32));
    } catch (_) {
      throw StateError('独立口令不正确或同步内容损坏，未覆盖数据');
    }
  }
}

/// The base URL is an existing DAV collection. All writes stay in its
/// KisakiGals subdirectory. Redirects must never forward credentials.
class DavClient implements SyncRemoteClient {
  @override
  final DavConfig config;
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  DavClient(this.config);
  @override
  void close() => _http.close(force: true);
  @override
  int requests = 0;
  @override
  int bytesUploaded = 0;
  @override
  int bytesDownloaded = 0;
  final Stopwatch _window = Stopwatch()..start();
  Future<Uint8List?> _request(String method, String name,
      {List<int>? body,
      String? destination,
      bool mayMiss = false,
      bool mkdir = false}) async {
    if (!RegExp(r'^[a-zA-Z0-9_.-]*$').hasMatch(name) || name == '..' || name == '.') {
      throw StateError('同步文件名不合法');
    }
    final url = config.base.resolve(name);
    if (url.host == 'dav.jianguoyun.com' && requests++ >= 90) {
      // Pace bulk uploads after a short initial burst. Never hold a
      // publication lock for minutes while waiting for a quota window.
      if (_window.elapsed < const Duration(minutes: 1)) {
        await Future<void>.delayed(const Duration(minutes: 1) - _window.elapsed);
      }
      await Future<void>.delayed(const Duration(milliseconds: 3700));
    }
    final req = await _http.openUrl(method, url).timeout(const Duration(seconds: 16));
    req.followRedirects = false;
    req.headers.set('Authorization',
        'Basic ${base64Encode(utf8.encode('${config.user}:${config.password}'))}');
    req.headers.set('User-Agent', 'KisakiGals/1 WebDAV');
    if (destination != null) {
      req.headers.set('Destination', config.base.resolve(destination).toString());
      req.headers.set('Overwrite', 'T');
    }
    if (body != null) {
      req.headers.set('Content-Type', 'application/octet-stream');
      req.contentLength = body.length;
      bytesUploaded += body.length;
      req.add(body);
    }
    final res = await req.close().timeout(const Duration(seconds: 55));
    final code = res.statusCode;
    if (code < 200 || code >= 300 || code == 207) {
      await res.drain<void>().timeout(const Duration(seconds: 12));
      if (code == 404 && mayMiss) return null;
      if (mkdir && code == 405) return null;
      final hint = switch (code) {
        401 || 403 => '请检查账号、应用密码与目录读写权限',
        404 || 409 => '请确认地址是已存在的 WebDAV 目录',
        405 => '同步目录正在写入或服务器不支持此操作',
        413 || 507 => '文件过大或云端空间不足',
        429 => '服务商限流，请稍后重试',
        >= 300 && < 400 => '请填写重定向后的完整 WebDAV 地址',
        _ => '请检查服务器状态和 WebDAV 支持'
      };
      throw StateError('WebDAV $method · HTTP $code，$hint');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final block in res.timeout(const Duration(seconds: 35))) {
      if (bytes.length + block.length > 100 * 1024 * 1024) {
        throw StateError('单个同步文件超过 100 MB');
      }
      bytes.add(block);
    }
    final result = bytes.takeBytes();
    bytesDownloaded += result.length;
    return result;
  }

  @override
  Future<void> prepare() async {
    await _request('MKCOL', '', mkdir: true);
  }

  @override
  Future<Uint8List?> get(String name) => _request('GET', name, mayMiss: true);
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
      if (digest(await get(name) ?? []) != digest(value)) throw StateError('服务器读回校验失败');
    } finally {
      await _delete(name);
    }
  }

  @override
  Future<void> publish(String name, Uint8List data) async {
    final tmp = 'upload-${randomId()}.part';
    try {
      await _request('PUT', tmp, body: data);
      await _request('MOVE', tmp, destination: name);
    } catch (_) {
      try {
        await _delete(tmp);
      } catch (_) {}
      rethrow;
    }
  }

  static const manifest = 'library.kgs';
  @override
  Future<void> commit(Uint8List? previous, Uint8List next) async {
    // MKCOL is exclusive, including on servers that ignore If-Match.
    final tmp = 'upload-${randomId()}.part';
    var locked = false;
    try {
      await _request('PUT', tmp, body: next);
      await _request('MKCOL', 'writing');
      locked = true;
      final now = await get(manifest);
      if ((now == null) != (previous == null) ||
          digest(now ?? []) != digest(previous ?? [])) {
        throw StateError('其他设备刚刚更新了同步库，请重新同步');
      }
      await _request('MOVE', tmp, destination: manifest);
    } catch (_) {
      try {
        await _delete(tmp);
      } catch (_) {}
      rethrow;
    } finally {
      if (locked) await _delete('writing');
    }
  }
}
