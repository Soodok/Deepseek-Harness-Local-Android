import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../bridge/host_bridge.dart';
import '../../model/settings_model.dart';
import '../../model/tool_content.dart';
import '../../state/chat_controller.dart';
import '../../state/settings_controller.dart';
import '../../theme/dsh_tokens.dart';
import 'settings_scope.dart';
import 'settings_page.dart';
import 'settings_detail_pages.dart';
import 'diagnostics_overview_page.dart';
import 'maintenance_settings_pages.dart';
import 'pet_settings_pages.dart';
import 'personal_workflow_pages.dart';
import 'store_settings_pages.dart';
import 'update_settings_page.dart';

Future<void> showSettingsHome(
  BuildContext context, [
  ChatController? chat,
]) async {
  if (SettingsScope.maybeOf(context) == null) {
    await Navigator.of(context).push<void>(
      SettingsPageRoute(builder: (_) => _StandaloneSettingsHome(chat: chat)),
    );
    return;
  }
  await Navigator.of(context)
      .push<void>(SettingsPageRoute(builder: (_) => _SettingsHome(chat: chat)));
}

Future<void> showSettingsDestination(
  BuildContext context,
  SettingsDestination destination, {
  ChatController? chat,
  String? initialSearch,
}) {
  final Widget page = switch (destination) {
    SettingsDestination.models =>
      Builder(builder: (context) => _modelPage(context, chat)),
    SettingsDestination.appearance => const PersonalizationPage(),
    SettingsDestination.instructions => const UserInstructionsPage(),
    SettingsDestination.connections => const ConnectionsPage(),
    SettingsDestination.containers => const LinuxSettingsPage(),
    SettingsDestination.language => const LanguageSettingsPage(),
    SettingsDestination.plugins => PluginSettingsPage(
      initialSearch: initialSearch ?? '',
    ),
    SettingsDestination.extensions => const ExtensionSettingsPage(),
    SettingsDestination.pet => const PetSettingsPage(),
    SettingsDestination.permissions => PermissionsSettingsPage(
      controller: chat,
    ),
    SettingsDestination.diagnostics => const DiagnosticsOverviewPage(),
    SettingsDestination.backup => const BackupSettingsPage(),
    SettingsDestination.update => const UpdateSettingsPage(),
    SettingsDestination.feedback => const FeedbackSettingsPage(),
    SettingsDestination.about => const AboutSettingsPage(),
  };
  return Navigator.of(context)
      .push<void>(SettingsPageRoute(builder: (_) => page));
}

class _SettingsHome extends StatelessWidget {
  const _SettingsHome({required this.chat});
  final ChatController? chat;
  @override
  Widget build(BuildContext context) {
    final c = SettingsScope.of(context);
    return SettingsPage(
      profile: c.profile,
      usage: c.usage,
      loading: c.loading,
      busy: c.busy,
      error: c.error,
      isDemo: c.isDemo,
      layout: SettingsScope.preferencesOf(context)!.indexLayout,
      onLogin: () => startAccountSignIn(context, c),
      onLogout: () => confirmAccountSignOut(context, c),
      onRefresh: c.refresh,
      onOpenUsage: () => openOfficialUsage(context, c),
      onOpen: (destination) =>
          showSettingsDestination(context, destination, chat: chat),
    );
  }
}

class _StandaloneSettingsHome extends StatefulWidget {
  const _StandaloneSettingsHome({this.chat});

  final ChatController? chat;

  @override
  State<_StandaloneSettingsHome> createState() =>
      _StandaloneSettingsHomeState();
}

class _StandaloneSettingsHomeState extends State<_StandaloneSettingsHome> {
  late final SettingsController _controller = SettingsController(
    EngineUnavailableSettingsService(),
  )..refresh();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SettingsScope(
    controller: _controller,
    child: _SettingsHome(chat: widget.chat),
  );
}

Future<void> showModelConfiguration(
  BuildContext context,
  ChatController chat,
) => showSettingsDestination(context, SettingsDestination.models, chat: chat);

Widget _modelPage(BuildContext context, ChatController? chat) {
  final service = SettingsScope.maybeOf(context)?.service;
  final providers = service is ModelProviderSettings
      ? service as ModelProviderSettings
      : null;
  return ModelConfigurationPage(controller: chat, providers: providers);
}

Future<void> openSettingsWeb(BuildContext context) async {
  final opened = await HostBridge.openWebFallback();
  if (!opened && context.mounted)
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('当前为 Flutter 预览。请在 Android 应用中打开完整 Web UI。'),
      ),
    );
}

Future<void> openOfficialUsage(
  BuildContext context,
  SettingsController controller,
) async {
  final service = controller.service;
  if (service is! AccountUsageLink) {
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前为演示记录。账号账单请在连接引擎后查看 DeepSeek 官方用量页。')),
      );
    return;
  }
  try {
    final uri = await (service as AccountUsageLink).usagePage();
    final opened = await HostBridge.openResource(
      OutputResource(
        id: 'official-usage',
        title: 'DeepSeek官方用量',
        uri: uri.toString(),
        kind: ResourceKind.link,
      ),
    );
    if (!opened) throw StateError('无法打开浏览器');
  } catch (_) {
    if (context.mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('暂时无法打开官方用量页，请稍后重试。')));
  }
}

Future<void> startAccountSignIn(
  BuildContext context,
  SettingsController controller,
) async {
  if (controller.busy) return;
  if (controller.isDemo) {
    final preview = await showSettingsDialog<bool>(
      context: context,
      builder: (dialog) => SettingsDialogSurface(
        title: '账号资料预览',
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: const Text('查看演示'),
          ),
        ],
        child: const Text('当前未连接手机引擎。这里仅展示头像和个人资料的界面效果，不会登录真实 DeepSeek 账号。'),
      ),
    );
    if (preview == true) await controller.signIn();
    return;
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final route = SettingsDialogRoute<void>(
    motion: DshTokens.of(context).motion,
    builder: (dialog) => themes.wrap(
      SettingsTheme(
        child: PopScope(
          onPopInvokedWithResult: (didPop, result) {
            if (didPop && controller.busy) {
              unawaited(controller.cancelSignIn());
            }
          },
          child: SettingsDialogSurface(
            title: '登录 DeepSeek',
            icon: Icons.open_in_browser_rounded,
            actions: [
              TextButton(
                onPressed: () => controller.cancelSignIn(),
                child: const Text('取消登录'),
              ),
            ],
            child: const Text(
              '请在系统浏览器中完成授权。账号凭据由本机引擎保管，完成后会自动显示个人资料。',
            ),
          ),
        ),
      ),
    ),
  );
  unawaited(navigator.push(route));
  await controller.signIn();
  if (navigator.mounted && route.isActive) navigator.removeRoute(route);
  if (controller.error != null && context.mounted)
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(controller.error!)));
}

Future<void> confirmAccountSignOut(
  BuildContext context,
  SettingsController controller,
) async {
  if (controller.busy || controller.profile == null) return;
  final confirmed = await showSettingsDialog<bool>(
    context: context,
    builder: (_) => SettingsConfirmDialog(
      title: '退出 DeepSeek 账号？',
      message: '使用此账号的运行中任务可能受到影响。API Key 配置会保留，退出不会删除对话记录。',
      confirmKey: const ValueKey('confirm-signout'),
      confirmLabel: '退出登录',
    ),
  );
  if (confirmed == true) await controller.signOut();
  if (controller.error != null && context.mounted)
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(controller.error!)));
}
