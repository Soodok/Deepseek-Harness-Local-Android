part of 'connection_settings_pages.dart';

Future<void> openRemoteHubHostGuide(BuildContext context) =>
    Navigator.of(context).push<void>(
      SettingsPageRoute<void>(
        builder: (_) => const SettingsDetailPage(
          title: '让其他设备连接本机',
          children: [RemoteHubSettingsSection._hostGuide()],
        ),
      ),
    );

const _tunnelDocs =
    'https://developers.cloudflare.com/cloudflare-one/networks/connectors/'
    'cloudflare-tunnel/get-started/create-remote-tunnel/';

class _HostInstructions extends StatelessWidget {
  const _HostInstructions({required this.status});

  final _RemoteHubStatus? status;

  Future<void> _openDocs(BuildContext context) async {
    final opened = await HostBridge.openResource(
      OutputResource(
        id: 'remote-hub-tunnel',
        title: 'Cloudflare 官方教程',
        uri: _tunnelDocs,
        kind: ResourceKind.link,
      ),
    );
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法打开浏览器，请稍后重试。')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final hub = status;
    final port = hub != null && hub.ready && hub.port > 0 ? hub.port : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: SettingsGroup.gapOf(context)),
        const SettingsSectionTitle('首次使用'),
        const SettingsGroup(
          children: [
            ListTile(
              title: Text('先设置本机账号'),
              subtitle: Text(
                '开启 Remote Hub，等到显示「运行中」。在「设置指南」查看初始密码，'
                '再到「账号与信任」用 admin 登录，修改密码并绑定双重验证。',
              ),
            ),
          ],
        ),
        SizedBox(height: SettingsGroup.gapOf(context)),
        const SettingsSectionTitle('选择连接方式'),
        SettingsGroup(
          children: [
            ExpansionTile(
              title: const Text('局域网直连'),
              subtitle: const Text('两台设备在同一个可信网络中'),
              children: [
                const ListTile(
                  title: Text('1. 修改网络模式'),
                  subtitle: Text(
                    '默认仅本机可访问。在「设备管理 → 本机配置」把「网络模式」改为「局域网」，'
                    '点「保存修改」，再重启本机引擎。',
                  ),
                ),
                ListTile(
                  title: const Text('2. 在另一台设备上连接'),
                  subtitle: Text(
                    '重启后回到「设备管理 → 本机 · 被控端」，复制对应 Wi-Fi 的局域网地址。'
                    '在另一台 DSH 填入完整地址，用本机账号和动态码登录。'
                    '${port == null ? '' : '当前守卫端口：$port。'}',
                  ),
                ),
              ],
            ),
            ExpansionTile(
              title: const Text('Cloudflare Tunnel'),
              subtitle: const Text('通过自己的域名跨网连接'),
              children: [
                const ListTile(
                  title: Text('1. 准备域名和连接器'),
                  subtitle: Text(
                    'Android 版未内置 cloudflared，不会自动发布到公网。'
                    '把域名接入 Cloudflare，在控制台 Networking → Tunnels 选择 Create a tunnel。'
                    '在同一局域网的常开电脑上按提示安装并运行 cloudflared，等待连接成功。',
                  ),
                ),
                const ListTile(
                  title: Text('2. 允许该域名'),
                  subtitle: Text(
                    '在「设备管理 → 本机配置」启用局域网，把自己的子域名填入「公网域名」，如 hub.example.com。'
                    '多个域名用英文逗号分隔，不填协议、路径或通配符。保存修改并重启引擎。',
                  ),
                ),
                ListTile(
                  title: const Text('3. 添加应用路由'),
                  subtitle: Text(
                    '在隧道的 Routes → Add route → Published application 选择同一子域名，路径留空。'
                    '服务选 HTTP，地址填手机的局域网 IP 和实际守卫端口，不能指向 WebUI。'
                    '${port == null ? '启动后在「设备管理」查看地址。' : '当前端口为 $port。'}'
                    '${port == null ? '' : '\n只有连接器也运行在本机时，才可保持「仅本机」并指向 http://127.0.0.1:$port。'}',
                  ),
                ),
                const ListTile(
                  title: Text('4. 验证连接'),
                  subtitle: Text(
                    '在另一台设备用自己的地址（如 https://hub.example.com）登录。'
                    '出现 403 时核对公网域名和重启状态；502 时检查连接器能否访问手机守卫地址。',
                  ),
                ),
                ListTile(
                  title: const Text('Cloudflare 官方教程'),
                  trailing: const Icon(Icons.open_in_new_rounded),
                  onTap: () => _openDocs(context),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}
