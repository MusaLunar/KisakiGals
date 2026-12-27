/// 严格校验的 kisakigals:// 协议与轻量 CLI 解析器（KG-14）。
///
/// 安全约束：
/// - 仅接收明确白名单动作（`launch` / `open`）与严格正整数作品 ID；
/// - 绝不接受路径、命令参数或任意脚本字符串；非法请求直接忽略且不创建进程。
library;

enum DeepLinkAction {
  launchGame,
  openGame,
}

class DeepLinkCommand {
  final DeepLinkAction action;
  final int gameId;
  const DeepLinkCommand(this.action, this.gameId);

  @override
  bool operator ==(Object other) =>
      other is DeepLinkCommand &&
      other.action == action &&
      other.gameId == gameId;

  @override
  int get hashCode => Object.hash(action, gameId);

  @override
  String toString() => '${action.name}:$gameId';
}

class DeepLinkService {
  static final _strictId = RegExp(r'^[1-9]\d{0,9}$');

  /// 解析并严格校验单个协议 URI 或命令行参数列表。
  static DeepLinkCommand? parseArgs(List<String> args) {
    for (var i = 0; i < args.length; i++) {
      final raw = args[i].trim();
      if (raw.isEmpty) continue;
      if (raw.toLowerCase().startsWith('kisakigals://')) {
        return parseUri(raw);
      }
      if (raw.startsWith('--launch-game=')) {
        return _build(DeepLinkAction.launchGame, raw.substring('--launch-game='.length));
      }
      if (raw == '--launch-game' && i + 1 < args.length) {
        return _build(DeepLinkAction.launchGame, args[i + 1]);
      }
      if (raw.startsWith('--open-game=')) {
        return _build(DeepLinkAction.openGame, raw.substring('--open-game='.length));
      }
      if (raw == '--open-game' && i + 1 < args.length) {
        return _build(DeepLinkAction.openGame, args[i + 1]);
      }
    }
    return null;
  }

  /// 仅接受 `kisakigals://launch/<id>` 或 `kisakigals://open/<id>`。
  static DeepLinkCommand? parseUri(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'kisakigals') return null;
    if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) return null;
    final host = uri.host.toLowerCase();
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length != 1) return null;
    final action = switch (host) {
      'launch' => DeepLinkAction.launchGame,
      'open' => DeepLinkAction.openGame,
      _ => null,
    };
    if (action == null) return null;
    return _build(action, segments.single);
  }

  static DeepLinkCommand? _build(DeepLinkAction action, String rawId) {
    final clean = rawId.trim();
    if (!_strictId.hasMatch(clean)) return null;
    final id = int.tryParse(clean);
    if (id == null || id <= 0) return null;
    return DeepLinkCommand(action, id);
  }
}
