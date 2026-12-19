import 'package:material_ui/material_ui.dart';

import '../../model/settings_model.dart';
import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';
import 'settings_scope.dart';
import 'settings_home.dart';
import 'settings_ui.dart';

/// The account row at the foot of the conversation list. Kept compact: it is
/// a way into settings, not a profile card (avatar 28, name 14, status 12;
/// the tappable row stays above the 48dp touch floor).
class AccountFooter extends StatelessWidget {
  const AccountFooter({super.key, required this.onOpenSettings});
  final VoidCallback onOpenSettings;
  @override
  Widget build(BuildContext context) {
    final controller = SettingsScope.maybeOf(context);
    if (controller == null) return const SizedBox.shrink();
    final profile = controller.profile;
    final colors = DshPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Material(
        color: colors.surface,
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.md),
        child: PopupMenuButton<String>(
          key: const ValueKey('account-menu'),
          tooltip: profile == null ? '账号与设置' : '账号菜单',
          enabled: !controller.busy,
          onSelected: (value) {
            if (value == 'settings') {
              onOpenSettings();
            }
            if (value == 'login') startAccountSignIn(context, controller);
            if (value == 'logout') confirmAccountSignOut(context, controller);
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: 'settings',
              child: ListTile(
                leading: Icon(Icons.settings_outlined),
                title: Text('设置'),
                contentPadding: EdgeInsets.zero,
              ),
            ),
            if (profile == null)
              PopupMenuItem(
                value: 'login',
                child: ListTile(
                  leading: const Icon(Icons.login_rounded),
                  title: Text(controller.isDemo ? '查看账号演示' : '登录 DeepSeek'),
                  contentPadding: EdgeInsets.zero,
                ),
              )
            else
              const PopupMenuItem(
                value: 'logout',
                child: ListTile(
                  leading: Icon(Icons.logout_rounded),
                  title: Text('退出登录'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                AccountAvatar(profile: profile, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        profile?.displayName ?? 'DeepSeek 账号',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.ink,
                          fontSize: SettingsType.label,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        controller.busy
                            ? '正在处理账号…'
                            : profile == null
                            ? (controller.isDemo ? '未登录 · 本地预览' : '登录与设置')
                            : (controller.isDemo ? '演示资料' : '个人账号'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.inkSoft,
                          fontSize: SettingsType.caption,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Icons.more_horiz_rounded, size: 20, color: colors.inkSoft),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class AccountAvatar extends StatelessWidget {
  const AccountAvatar({super.key, required this.profile, this.size = 40});
  final AccountProfile? profile;
  final double size;
  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final uri = profile?.avatarUrl;
    final fallback = Icon(
      Icons.person_outline_rounded,
      color: colors.inkSoft,
      size: size * .55,
    );
    return ClipOval(
      child: Container(
        width: size,
        height: size,
        color: colors.userWash,
        child:
            uri != null &&
                ['http', 'https'].contains(uri.scheme) &&
                uri.host.isNotEmpty &&
                uri.userInfo.isEmpty
            ? Image.network(
                uri.toString(),
                fit: BoxFit.cover,
                cacheWidth: (size * MediaQuery.devicePixelRatioOf(context))
                    .ceil(),
                errorBuilder: (_, _, _) => fallback,
              )
            : fallback,
      ),
    );
  }
}
