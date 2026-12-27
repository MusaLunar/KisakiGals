import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart' hide FluentIcons;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/utils.dart';
import '../../services/s3_sync_client.dart';
import '../../services/webdav_client.dart';
import '../../services/webdav_merge.dart';
import '../../services/webdav_sync.dart';
import '../fluent/fluent_dialogs.dart';
import '../fluent/fluent_notices.dart';
import '../fluent/fluent_surfaces.dart';
import '../fluent/fluent_theme.dart';

const _nut = 'https://dav.jianguoyun.com/dav/';
const _routes = [
  '坚果云',
  'Nextcloud',
  'InfiniCLOUD',
  '自建 WebDAV',
  '自定义',
  'S3 兼容（可选）',
];
const _guide = [
  '个人免费版每月可上传 1 GB、下载 3 GB。WebDAV 每 30 分钟最多 600 次请求。建议先只同步文字和游玩记录。\n'
      '1. 注册并登录坚果云网页版。\n2. 打开「账户信息 → 安全选项 → 第三方应用管理」，添加应用密码，名称填 KisakiGals。\n3. 使用注册邮箱和生成的应用密码。请勿填写官网登录密码。',
  'Nextcloud 合作方提供免费账号，常见容量 2–5 GB。可用地区、额度和第三方访问权限由服务商决定。\n'
      '1. 选择允许 WebDAV 的服务商并注册。\n2. 在「文件 → 文件设置 → WebDAV」复制完整地址，保留末尾用户目录。\n3. 在「个人设置 → 安全」创建应用密码，使用界面显示的登录名和应用密码。',
  '免费版 20 GB，注册可能需要排队。请定期登录官网，连续两年未登录有清理风险，仅 WebDAV 访问不计入登录。\n'
      '1. 注册并登录 My Page。\n2. 开启 Apps Connection 并生成 Apps Password。\n3. 依次填入 WebDAV Connection URL、Connection ID 和 Apps Password。',
  '适合已有常开电脑或 NAS 的用户。rclone 免费，需自备磁盘、网络和受信任的 HTTPS 证书。\n'
      '1. 下载 rclone，解压并在其目录打开 PowerShell。新建独立空目录 D:\\GalDAV，证书和密码文件放在目录外。\n'
      '2. 用 Apache htpasswd 在空位置创建密码文件并按提示设置密码。把下面的示例内网 IP、证书及密钥文件名换成自己的。\n'
      '3. 启动服务，仅允许可信网络访问 8443 端口。请勿直接暴露到公网。客户端填写与证书匹配的地址，如 https://nas.example.org:8443/，用户名填 kisaki。\n'
      '4. 若 NAS 自带 WebDAV，可直接开启 HTTPS 服务，给专用账号分配单独共享目录的读写权限。把该目录的完整地址填到下方。',
  '填入现有 WebDAV 文件夹的 HTTPS 地址和专用账号或应用密码。请确认允许创建子目录、读取、写入、移动和删除文件。所有设备使用同一个地址。仅本机回环地址允许 HTTP。',
  '适用于 Cloudflare R2、MinIO、AWS S3 或兼容 S3 API 的对象存储。仅由你主动配置时启用，沿用相同的端到端加密与并发锁保护，不会接触其他路径。\n'
      '1. 准备独立 Bucket 与仅限该 Bucket 读写删除的专用 Access Key。\n2. 填写 HTTPS Endpoint、Bucket 名称与 Region（R2 可填 auto，MinIO 可填 us-east-1）。',
];
const _links = [
  {
    '注册坚果云': 'https://www.jianguoyun.com/d/signup',
    '生成应用密码': 'https://help.jianguoyun.com/?p=2064',
    '免费流量说明': 'https://help.jianguoyun.com/?p=29'
  },
  {
    '选择免费服务商': 'https://nextcloud.com/sign-up/',
    '查找 WebDAV 地址':
        'https://docs.nextcloud.com/server/stable/user_manual/en/files/access_webdav.html'
  },
  {
    '注册说明': 'https://infini-cloud.net/en/support_account_create-delete_waitlist.html',
    '查看连接信息': 'https://infini-cloud.net/en/support_account_mypagelogin.html',
    '账号保留规则': 'https://infini-cloud.net/en/support_account_nonactive.html'
  },
  {
    '下载 rclone': 'https://rclone.org/downloads/',
    '部署说明': 'https://rclone.org/commands/rclone_serve_webdav/',
    'htpasswd 用法': 'https://httpd.apache.org/docs/2.4/programs/htpasswd.html'
  },
  <String, String>{},
  <String, String>{},
];

String _fmtBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}

/// 集中式同步冲突预览与批量决策弹窗：支持一键全部选本机/云端，并可逐条覆写。
class DavConflictCenterDialog extends StatefulWidget {
  final List<DavConflict> conflicts;
  const DavConflictCenterDialog({super.key, required this.conflicts});

  @override
  State<DavConflictCenterDialog> createState() =>
      _DavConflictCenterDialogState();
}

class _DavConflictCenterDialogState extends State<DavConflictCenterDialog> {
  final Map<String, bool> _choices = {};

  @override
  void initState() {
    super.initState();
    for (final c in widget.conflicts) {
      _choices[c.id] = true; // 默认保留本机/分别保留
    }
  }

  void _applyAll(bool keepLocal) {
    setState(() {
      for (final c in widget.conflicts) {
        _choices[c.id] = keepLocal;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final accent = theme.accentInk;
    final maxH = math.min(680.0, MediaQuery.sizeOf(context).height - 42);
    return ContentDialog(
      constraints: BoxConstraints(maxWidth: 740, maxHeight: maxH),
      title: Text('集中处理同步冲突（共 ${widget.conflicts.length} 项）'),
      content: SizedBox(
        width: 680,
        height: math.max(220.0, maxH - 180),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('批量选择：', style: theme.typography.bodyStrong),
                Button(
                  key: const ValueKey('conflict_batch_local'),
                  onPressed: () => _applyAll(true),
                  child: const Text('全部保留本机 / 分别保留'),
                ),
                Button(
                  key: const ValueKey('conflict_batch_cloud'),
                  onPressed: () => _applyAll(false),
                  child: const Text('全部使用云端 / 合并作品'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '批量设置后仍可逐条覆写单条决定；提交复核时若云端或本机值已变化，不会沿用旧决定。',
              style: theme.typography.caption?.copyWith(
                color: theme.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            const Divider(),
            const SizedBox(height: 10),
            Expanded(
              child: ListView.separated(
                itemCount: widget.conflicts.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (ctx, i) {
                  final issue = widget.conflicts[i];
                  final pickLocal = _choices[issue.id] ?? true;
                  final leftLabel = issue.pairing ? '分别保留' : '保留本机';
                  final rightLabel = issue.pairing ? '合并同一作品' : '使用云端';
                  return FluentSurfaceCard(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${i + 1}. ${issue.title} · ${issue.field}',
                                style: theme.typography.bodyStrong,
                              ),
                            ),
                            if (issue.pairing)
                              FluentBadge(
                                text: '同名配对',
                                foreground: accent,
                                background: theme.accentTint,
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '本机',
                                    style: theme.typography.caption?.copyWith(
                                      color: theme.textSecondary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  SelectableText(
                                    issue.local.isEmpty ? '（空）' : issue.local,
                                    maxLines: 4,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '云端',
                                    style: theme.typography.caption?.copyWith(
                                      color: theme.textSecondary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  SelectableText(
                                    issue.cloud.isEmpty ? '（空）' : issue.cloud,
                                    maxLines: 4,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            ToggleButton(
                              key: ValueKey('conflict_local_$i'),
                              checked: pickLocal,
                              onChanged: (_) =>
                                  setState(() => _choices[issue.id] = true),
                              child: Text(leftLabel),
                            ),
                            const SizedBox(width: 8),
                            ToggleButton(
                              key: ValueKey('conflict_cloud_$i'),
                              checked: !pickLocal,
                              onChanged: (_) =>
                                  setState(() => _choices[issue.id] = false),
                              child: Text(rightLabel),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        Button(
          onPressed: () => Navigator.pop(context),
          child: const Text('稍后处理'),
        ),
        FilledButton(
          key: const ValueKey('conflict_apply_btn'),
          onPressed: () =>
              Navigator.pop(context, Map<String, bool>.from(_choices)),
          child: const Text('应用全部决策并同步'),
        ),
      ],
    );
  }
}

const _commands = r'''htpasswd -cB D:\dav-users kisaki
.\rclone.exe serve webdav D:\GalDAV --addr 192.168.1.20:8443 --htpasswd D:\dav-users --cert D:\tls\fullchain.pem --key D:\tls\key.pem''';

class WebDavSettings extends StatelessWidget {
  final DavSync service;
  const WebDavSettings(this.service, {super.key});
  Future<void> _resolve(BuildContext context) async {
    final conflicts = service.conflicts.toList();
    if (conflicts.isEmpty) return;
    final answers = await showDialog<Map<String, bool>>(
      context: context,
      builder: (_) => DavConflictCenterDialog(conflicts: conflicts),
    );
    if (answers == null) return;
    await service.sync(choices: answers);
  }

  Future<void> _showEstimate(BuildContext context) async {
    final est = await service.estimateTransfer();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 460),
        title: const Text('同步流量估算'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('清单体积（压缩后）：${_fmtBytes(est.manifestBytes)}'),
            Text('已启用附件总计：${_fmtBytes(est.pendingUploadBytes)}（${est.pendingFiles} 个文件）'),
            Text(
              '预估总传输上限：${_fmtBytes(est.totalEstimatedUploadBytes)}（云端已有相同内容会自动跳过上传）',
              style: FluentTheme.of(ctx).typography.bodyStrong,
            ),
            if (est.bytesByCategory.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Divider(),
              const SizedBox(height: 8),
              for (final e in est.bytesByCategory.entries)
                Text('${e.key}：${_fmtBytes(e.value)}'),
            ],
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _showHistory(BuildContext context) async {
    final items = await service.loadHistory();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 580),
        title: const Text('同步历史与流量记录（已脱敏）'),
        content: SizedBox(
          width: 580,
          height: 380,
          child: items.isEmpty
              ? const Center(child: Text('暂无同步历史记录'))
              : ListView.separated(
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (ctx, i) {
                    final h = items[i];
                    final theme = FluentTheme.of(ctx);
                    return FluentSurfaceCard(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              FluentBadge(
                                text: h.backend.toUpperCase(),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  h.summary,
                                  style: theme.typography.bodyStrong,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(
                                fmtDateTime(h.timestamp),
                                style: theme.typography.caption?.copyWith(
                                  color: theme.textSecondary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '端点：${h.endpointHost} · 上传 ${_fmtBytes(h.bytesUploaded)} · 下载 ${_fmtBytes(h.bytesDownloaded)} · ${h.requests} 次请求',
                            style: theme.typography.caption?.copyWith(
                              color: theme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
        actions: [
          if (items.isNotEmpty)
            Button(
              onPressed: () async {
                await service.clearHistory();
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('清空历史'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final cfg = service.config;
        final theme = FluentTheme.of(context);
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(cfg == null
              ? '跨电脑合并游戏、评分、游玩记录和笔记。已有存档、截图等可单独开启，支持 WebDAV 与可选 S3 兼容存储。'
              : '${cfg.isS3 ? "S3" : "WebDAV"} · ${cfg.displayEndpoint}  ·  ${cfg.auto ? "自动同步" : "手动同步"}  ·  ${cfg.phrase.isEmpty ? "未启用端到端加密" : "已端到端加密"}'),
          const SizedBox(height: 6),
          Text(service.status,
              style: theme.typography.caption?.copyWith(
                  color: service.failed ? theme.dangerFill : theme.textSecondary)),
          const SizedBox(height: 12),
          if (service.busy) const ProgressBar(),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (cfg != null)
              FilledButton(
                  onPressed: service.busy ? null : () => service.sync(),
                  child: const Text('立即同步')),
            if (service.conflicts.isNotEmpty)
              Button(
                  onPressed: service.busy ? null : () => _resolve(context),
                  child: Text('处理冲突（${service.conflicts.length}）')),
            if (cfg != null)
              Button(
                  onPressed: service.busy ? null : () => _showEstimate(context),
                  child: const Text('流量估算')),
            Button(
                onPressed: service.busy ? null : () => _showHistory(context),
                child: const Text('同步历史')),
            Button(
                onPressed: service.busy
                    ? null
                    : () => showDialog<void>(
                        context: context, builder: (_) => DavSetup(service)),
                child: Text(cfg == null ? '配置 WebDAV · 免费渠道' : '管理连接与同步内容')),
            if (cfg != null)
              Button(
                  onPressed: service.busy
                      ? null
                      : () async {
                          if (await showFluentConfirmDialog(context,
                              title: '断开云同步',
                              content: '停止自动同步并清除本机保存的连接凭据。云端文件与本机游戏保留。',
                              confirmLabel: '断开')) {
                            await service.configure(null);
                          }
                        },
                  child: const Text('断开连接')),
          ]),
        ]);
      });
}

class DavSetup extends StatefulWidget {
  final DavSync service;
  const DavSetup(this.service, {super.key});
  @override
  State<DavSetup> createState() => _Setup();
}

class _Setup extends State<DavSetup> {
  final address = TextEditingController(),
      user = TextEditingController(),
      password = TextEditingController(),
      phrase = TextEditingController(),
      bucket = TextEditingController(),
      region = TextEditingController(),
      prefix = TextEditingController();
  late int route;
  late bool automatic, encrypt, pathStyle;
  final extras = <String>{};
  bool busy = false;
  String message = '';
  bool get _isS3Route => route == 5;

  @override
  void initState() {
    super.initState();
    final cfg = widget.service.config;
    address.text = cfg?.address ?? _nut;
    route = cfg?.isS3 == true ? 5 : (address.text == _nut ? 0 : 4);
    user.text = cfg?.user ?? '';
    password.text = cfg?.password ?? '';
    phrase.text = cfg?.phrase ?? '';
    bucket.text = cfg?.bucket ?? '';
    region.text = cfg?.region ?? 'us-east-1';
    prefix.text = cfg?.prefix ?? 'KisakiGals/';
    pathStyle = cfg?.pathStyle ?? true;
    automatic = cfg?.auto ?? true;
    encrypt = phrase.text.isNotEmpty;
    extras.addAll(cfg?.extras ?? {});
  }

  @override
  void dispose() {
    for (final c in [address, user, password, phrase, bucket, region, prefix]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> run(bool save) async {
    final cfg = DavConfig(
      address.text.trim(),
      user.text.trim(),
      password.text,
      phrase: encrypt ? phrase.text : '',
      auto: automatic,
      extras: {...extras},
      backend: _isS3Route ? 's3' : 'webdav',
      bucket: _isS3Route ? bucket.text.trim() : '',
      region: _isS3Route && region.text.trim().isNotEmpty
          ? region.text.trim()
          : 'us-east-1',
      prefix: _isS3Route && prefix.text.trim().isNotEmpty
          ? prefix.text.trim()
          : 'KisakiGals/',
      pathStyle: pathStyle,
    );
    final client = createSyncRemoteClient(cfg);
    setState(() {
      busy = true;
      message = _isS3Route ? '正在验证 S3 读写与删除权限…' : '正在验证读写和移动权限…';
    });
    try {
      if (encrypt && phrase.text.trim().length < 8) throw StateError('独立口令至少需要 8 个字符');
      if (encrypt && phrase.text == password.text) throw StateError('请使用与应用密码不同的独立口令');
      await client.test();
      final raw = await client.get(DavClient.manifest);
      if (raw != null) {
        final codec = await DavCipher.create(cfg.phrase, raw);
        codec.unseal(DavClient.manifest, raw);
      }
      if (!mounted) return;
      if (save) {
        await widget.service.configure(cfg);
        if (mounted) Navigator.pop(context);
        showNotice(automatic ? '连接已保存，即将自动同步' : '连接已保存，可点击「立即同步」');
      } else {
        message = raw == null ? '读写测试通过，首次同步会创建同步库' : '读写测试通过，已找到同步库';
      }
    } catch (e) {
      message = e is StateError ? e.message : '连接失败，请检查 WebDAV 地址、网络和证书';
    } finally {
      client.close();
      if (mounted) setState(() => busy = false);
    }
  }

  void _clear() {
    password.clear();
    phrase.clear();
    message = '';
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final height = math.min(810.0, MediaQuery.sizeOf(context).height - 42);
    return PopScope(
        canPop: !busy,
        child: ContentDialog(
            constraints: BoxConstraints(maxWidth: 730, maxHeight: height),
            title: const Text('WebDAV 同步'),
            content: SizedBox(
                width: 670,
                height: math.max(180, height - 155),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(
                      child: SingleChildScrollView(
                          child: IgnorePointer(
                              ignoring: busy,
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Text('选择服务', style: theme.typography.bodyStrong),
                                    const SizedBox(height: 8),
                                    Wrap(spacing: 6, runSpacing: 6, children: [
                                      for (int i = 0; i < _routes.length; i++)
                                        ToggleButton(
                                            checked: route == i,
                                            onChanged: (_) => setState(() {
                                                  if (route == i) return;
                                                  route = i;
                                                  address.text = route == 0 ? _nut : '';
                                                  user.clear();
                                                  _clear();
                                                }),
                                            child: Text(_routes[i]))
                                    ]),
                                    const SizedBox(height: 12),
                                    Text(_guide[route]),
                                    if (route == 3) ...[
                                      const SizedBox(height: 8),
                                      const SelectableText(_commands),
                                      Align(
                                          alignment: Alignment.centerLeft,
                                          child: HyperlinkButton(
                                              onPressed: () async {
                                                await Clipboard.setData(
                                                    const ClipboardData(text: _commands));
                                                showNotice('已复制示例命令，请先修改路径和地址');
                                              },
                                              child: const Text('复制示例命令'))),
                                    ],
                                    Wrap(children: [
                                      for (final link in _links[route].entries)
                                        HyperlinkButton(
                                            onPressed: () async {
                                              if (!await launchUrl(Uri.parse(link.value),
                                                  mode: LaunchMode.externalApplication)) {
                                                showNotice('无法打开浏览器', error: true);
                                              }
                                            },
                                            child: Text(link.key))
                                    ]),
                                    const SizedBox(height: 10),
                                    InfoLabel(
                                        label: _isS3Route ? 'S3 Endpoint 地址' : 'WebDAV 地址',
                                        child: TextBox(
                                            controller: address,
                                            placeholder: _isS3Route
                                                ? 'https://s3.example.com'
                                                : 'https://…/',
                                            onChanged: (_) => _clear())),
                                    if (_isS3Route) ...[
                                      const SizedBox(height: 8),
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: InfoLabel(
                                              label: 'Bucket 名称',
                                              child: TextBox(
                                                controller: bucket,
                                                placeholder: 'my-galgame-sync',
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: InfoLabel(
                                              label: 'Region',
                                              child: TextBox(
                                                controller: region,
                                                placeholder: 'us-east-1 / auto',
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: InfoLabel(
                                              label: '对象前缀',
                                              child: TextBox(
                                                controller: prefix,
                                                placeholder: 'KisakiGals/',
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Checkbox(
                                        checked: pathStyle,
                                        onChanged: (v) => setState(
                                            () => pathStyle = v ?? true),
                                        content: const Text(
                                            '使用 Path-Style 路径（MinIO / R2 / 自建兼容推荐）'),
                                      ),
                                    ],
                                    const SizedBox(height: 8),
                                    Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                              child: InfoLabel(
                                                  label: _isS3Route
                                                      ? 'Access Key ID'
                                                      : '用户名',
                                                  child: TextBox(
                                                      controller: user,
                                                      onChanged: (_) => _clear()))),
                                          const SizedBox(width: 12),
                                          Expanded(
                                              child: InfoLabel(
                                                  label: _isS3Route
                                                      ? 'Secret Access Key'
                                                      : '应用密码',
                                                  child:
                                                      PasswordBox(controller: password))),
                                        ]),
                                    const SizedBox(height: 16),
                                    Text('游戏资料、评分、游玩记录、标签和笔记始终同步。仅上传选定的附件。',
                                        style: theme.typography.bodyStrong),
                                    const SizedBox(height: 10),
                                    Wrap(spacing: 16, runSpacing: 10, children: [
                                      for (final e in const {
                                        'cover': '封面',
                                        'background': '背景',
                                        'shots': '游玩截图',
                                        'saves': '存档备份',
                                        'prefs': '普通偏好'
                                      }.entries)
                                        Checkbox(
                                            checked: extras.contains(e.key),
                                            onChanged: (v) => setState(() {
                                                  if (v!) {
                                                    extras.add(e.key);
                                                  } else {
                                                    extras.remove(e.key);
                                                  }
                                                }),
                                            content: Text(e.value))
                                    ]),
                                    const SizedBox(height: 8),
                                    Text(
                                        '单个附件限 64 MB。存档须在目标电脑手动还原。外观、布局和计时偏好重启后生效。关闭选项不会删除已上传文件。',
                                        style: theme.typography.caption),
                                    const SizedBox(height: 14),
                                    Checkbox(
                                        checked: automatic,
                                        onChanged: (v) => setState(() => automatic = v!),
                                        content: const Text('启动、编辑和游戏结束后自动同步')),
                                    const SizedBox(height: 10),
                                    Checkbox(
                                        checked: encrypt,
                                        onChanged: (v) => setState(() => encrypt = v!),
                                        content: const Text('端到端加密')),
                                    if (encrypt) ...[
                                      const SizedBox(height: 8),
                                      PasswordBox(
                                          controller: phrase, placeholder: '独立口令，至少 8 个字符'),
                                      const SizedBox(height: 4),
                                      const Text('所有设备使用相同的独立口令。忘记后无法找回。已有同步库的加密方式不能直接切换。'),
                                    ] else
                                      const Text('未加密时，服务商能读取同步内容。'),
                                    const SizedBox(height: 10),
                                    Text(
                                        '凭据由本机 Windows 用户保护。测试会在 KisakiGals 子目录写入并删除随机测试文件，不会上传游戏资料。',
                                        style: theme.typography.caption),
                                  ])))),
                  if (busy) const ProgressBar(),
                  if (message.isNotEmpty)
                    Padding(padding: const EdgeInsets.only(top: 10), child: Text(message)),
                ])),
            actions: [
              Button(
                  onPressed: busy ? null : () => Navigator.pop(context),
                  child: const Text('取消')),
              Button(onPressed: busy ? null : () => run(false), child: const Text('测试读写')),
              FilledButton(
                  onPressed: busy ? null : () => run(true), child: const Text('验证并保存')),
            ]));
  }
}
