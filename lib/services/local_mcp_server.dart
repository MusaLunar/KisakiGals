/// 可选本机只读 MCP（Model Context Protocol）JSON-RPC 2.0 服务（KG-19）。
///
/// 安全边界：
/// - 默认关闭，仅由用户在设置中主动开启；
/// - 严格绑定 `127.0.0.1` 回环地址，绝不监听公网/局域网接口；
/// - 强制要求随机 Bearer 鉴权令牌（未携带或不匹配一律返回 401）；
/// - 严格只读：仅开放 `list_games`、`get_game`、`search_games`、`library_stats`，
///   绝不暴露写入操作、账号凭据、WebDAV 密码或本机路径。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/constants.dart';
import '../data/game_repository.dart';
import '../data/models.dart';

class LocalReadOnlyMcpServer {
  static const kEnabled = 'mcp.readonly.enabled';
  static const kPort = 'mcp.readonly.port';
  static const kToken = 'mcp.readonly.token';
  static const int kDefaultPort = 23415;

  final GameRepository repo;
  HttpServer? _server;
  String _token = '';
  int _port = 0;

  LocalReadOnlyMcpServer({required this.repo});

  bool get isRunning => _server != null;
  int get port => _port;
  String get token => _token;
  String get endpoint => isRunning ? 'http://127.0.0.1:$_port/mcp' : '';

  static String generateToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  /// 仅在 `127.0.0.1` 启动只读 MCP HTTP 服务。
  Future<void> start({
    int port = kDefaultPort,
    required String token,
  }) async {
    await stop();
    if (token.trim().length < 16) {
      throw ArgumentError('MCP 鉴权令牌长度不得少于 16 位');
    }
    _token = token.trim();
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _port = _server!.port;
    _server!.listen(_handleRequest);
  }

  Future<void> stop() async {
    final srv = _server;
    _server = null;
    _port = 0;
    if (srv != null) {
      await srv.close(force: true);
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    req.response.headers.contentType = ContentType.json;
    final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (auth != 'Bearer $_token') {
      req.response.statusCode = HttpStatus.unauthorized;
      req.response.write(jsonEncode({'error': 'Unauthorized'}));
      await req.response.close();
      return;
    }

    if (req.method != 'POST' || req.uri.path != '/mcp') {
      req.response.statusCode = HttpStatus.notFound;
      req.response.write(jsonEncode({'error': 'Not Found'}));
      await req.response.close();
      return;
    }

    try {
      final raw = await utf8.decoder.bind(req).join();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        req.response.statusCode = HttpStatus.badRequest;
        req.response.write(jsonEncode(_rpcError(null, -32600, 'Invalid Request')));
        await req.response.close();
        return;
      }
      final body = Map<String, dynamic>.from(decoded);
      final id = body['id'];
      final method = (body['method'] ?? '').toString();
      final params = body['params'] is Map
          ? Map<String, dynamic>.from(body['params'] as Map)
          : const <String, dynamic>{};

      final response = await _dispatch(id, method, params);
      req.response.statusCode = HttpStatus.ok;
      req.response.write(jsonEncode(response));
    } catch (e) {
      req.response.statusCode = HttpStatus.badRequest;
      req.response.write(jsonEncode(_rpcError(null, -32700, 'Parse error: $e')));
    } finally {
      await req.response.close();
    }
  }

  Future<Map<String, dynamic>> _dispatch(
    dynamic id,
    String method,
    Map<String, dynamic> params,
  ) async {
    switch (method) {
      case 'initialize':
        return _rpcResult(id, {
          'protocolVersion': '2024-11-05',
          'serverInfo': {
            'name': 'kisakigals-readonly-mcp',
            'version': AppInfo.version,
          },
          'capabilities': {
            'tools': {'listChanged': false},
          },
        });
      case 'tools/list':
        return _rpcResult(id, {
          'tools': [
            {
              'name': 'list_games',
              'description': '只读列出游戏库作品摘要（不含本机路径与凭据）',
              'inputSchema': {
                'type': 'object',
                'properties': {
                  'limit': {'type': 'integer', 'minimum': 1, 'maximum': 200},
                },
              },
            },
            {
              'name': 'get_game',
              'description': '只读查询单部作品详情（不含本机路径）',
              'inputSchema': {
                'type': 'object',
                'required': ['id'],
                'properties': {
                  'id': {'type': 'integer'},
                },
              },
            },
            {
              'name': 'search_games',
              'description': '按关键词只读检索本地游戏库',
              'inputSchema': {
                'type': 'object',
                'required': ['query'],
                'properties': {
                  'query': {'type': 'string'},
                },
              },
            },
            {
              'name': 'library_stats',
              'description': '只读返回游戏库总体游玩统计摘要',
              'inputSchema': {'type': 'object', 'properties': {}},
            },
          ],
        });
      case 'tools/call':
        final name = (params['name'] ?? '').toString();
        final args = params['arguments'] is Map
            ? Map<String, dynamic>.from(params['arguments'] as Map)
            : const <String, dynamic>{};
        return _callTool(id, name, args);
      default:
        return _rpcError(id, -32601, 'Method not allowed (read-only server)');
    }
  }

  Future<Map<String, dynamic>> _callTool(
    dynamic id,
    String name,
    Map<String, dynamic> args,
  ) async {
    switch (name) {
      case 'list_games':
        final limit = ((args['limit'] as num?)?.toInt() ?? 50).clamp(1, 200);
        final games = await repo.listGames();
        return _toolText(
          id,
          jsonEncode([for (final g in games.take(limit)) _safeGameMap(g)]),
        );
      case 'get_game':
        final gid = (args['id'] as num?)?.toInt();
        if (gid == null || gid <= 0) {
          return _rpcError(id, -32602, 'Invalid game id');
        }
        final g = await repo.getGame(gid);
        if (g == null) {
          return _rpcError(id, -32004, 'Game not found');
        }
        final tags = await repo.tagsOf(gid);
        final map = _safeGameMap(g)
          ..['tags'] = [for (final t in tags) t.name]
          ..['summary'] = g.summary;
        return _toolText(id, jsonEncode(map));
      case 'search_games':
        final q = (args['query'] ?? '').toString().trim();
        final games = await repo.listGames(query: q);
        return _toolText(
          id,
          jsonEncode([for (final g in games.take(50)) _safeGameMap(g)]),
        );
      case 'library_stats':
        final s = await repo.stats(period: StatsPeriod.all);
        final count = await repo.gameCount();
        return _toolText(
          id,
          jsonEncode({
            'gameCount': count,
            'totalSeconds': s.totalSeconds,
            'sessionCount': s.sessionCount,
            'activeDays': s.activeDays,
            'topGames': [
              for (final t in s.topGames)
                {'gameId': t.gameId, 'name': t.name, 'seconds': t.seconds},
            ],
          }),
        );
      default:
        return _rpcError(id, -32601, 'Unknown or write tool rejected: $name');
    }
  }

  static Map<String, dynamic> _safeGameMap(Game g) => {
        'id': g.id,
        'name': g.name,
        'nameCn': g.nameCn,
        'developer': g.developer,
        'releaseDate': g.releaseDate,
        'series': g.series,
        'playStatus': g.playStatus.name,
        'userRating': g.userRating,
        'subRatings': g.subRatings,
        'userReview': g.userReview,
        'isFavorite': g.isFavorite,
        'nsfw': g.nsfw,
        'totalSeconds': g.totalSeconds,
      };

  static Map<String, dynamic> _toolText(dynamic id, String text) =>
      _rpcResult(id, {
        'content': [
          {'type': 'text', 'text': text},
        ],
      });

  static Map<String, dynamic> _rpcResult(
    dynamic id,
    Map<String, dynamic> result,
  ) =>
      {'jsonrpc': '2.0', 'id': id, 'result': result};

  static Map<String, dynamic> _rpcError(dynamic id, int code, String message) =>
      {
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': code, 'message': message},
      };
}
