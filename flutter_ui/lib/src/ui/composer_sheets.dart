import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../model/composer_model.dart';
import 'session_drawer.dart';
import 'settings/settings_home.dart' show showModelConfiguration;
import '../state/chat_controller.dart';
import '../theme/dsh_theme.dart';
import 'glass_panel.dart';
import 'model_picker.dart';
import 'permission_icon.dart';
import 'sheet_chrome.dart';
import 'staggered_reveal.dart';
import 'design/dsh_floating_panel.dart';
import '../theme/dsh_tokens.dart';

Future<void> showAttachmentActions(
  BuildContext context, {
  required Future<void> Function() onPick,
  required Future<void> Function() onPickImages,
}) => showDshBottomPanel<void>(
  context,
  builder: (sheetContext) => FloatingSheetInsets(
    child: GlassPanel(
      key: const ValueKey('composer-attachment-sheet'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(left: 12),
                    child: Text(
                      '添加内容',
                      style: TextStyle(
                        fontSize: DshTokens.of(context).text.panelTitle,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('composer-attachment-cancel'),
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            Row(
              children: [
                for (final action in [
                  (
                    key: 'composer-attachment-images',
                    icon: Icons.photo_library_outlined,
                    label: '照片',
                    callback: onPickImages,
                  ),
                  (
                    key: 'composer-attachment-pick',
                    icon: Icons.attach_file_rounded,
                    label: '选择文件',
                    callback: onPick,
                  ),
                ])
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Material(
                        color: DshPalette.of(sheetContext).inkFaint
                            .withValues(alpha: .08),
                        borderRadius: BorderRadius.circular(
                          DshTokens.of(context).radius.sm,
                        ),
                        child: InkWell(
                          key: ValueKey(action.key),
                          borderRadius: BorderRadius.circular(
                            DshTokens.of(context).radius.sm,
                          ),
                          onTap: () async {
                            Navigator.of(sheetContext).pop();
                            await action.callback();
                          },
                          child: SizedBox(
                            height: 100,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(action.icon, size: 28),
                                const SizedBox(height: 10),
                                Text(action.label),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    ),
  ),
);

Future<void> showModelSelector(
  BuildContext context,
  ChatController controller, {
  bool allowConfiguration = true,
  OfficialModelSource? source,
}) => _show(context, controller, true,
    allowConfiguration: allowConfiguration, source: source);
Future<void> showPermissionSelector(
  BuildContext context,
  ChatController controller,
) => _show(context, controller, false);

/// The settings variant: the tap is the whole action, so it writes the bound
/// session's permission right away instead of staging it for the next send.
Future<void> showSessionPermissionSelector(
  BuildContext context,
  ChatController controller,
) {
  controller.clearPermissionWriteError();
  return _show(context, controller, false, persist: true);
}

Future<void> _show(
  BuildContext context,
  ChatController controller,
  bool models, {
  bool persist = false,
  bool allowConfiguration = true,
  OfficialModelSource? source,
}) async {
  final modelLoad = models ? controller.loadModelCatalog() : null;
  final remote =
      models && SessionDeviceScope.maybeOf(context)?.remoteName != null;
  final configure = models && allowConfiguration && !remote && source == null;
  final title = source?.label ?? '选择模型';
  Widget configureButton(BuildContext sheetContext) =>
      TextButton.icon(
        key: const ValueKey('model-configure'),
        icon: const Icon(Icons.tune_rounded),
        label: const Text('配置模型'),
        onPressed: () {
          Navigator.of(sheetContext).pop();
          showModelConfiguration(context, controller);
        },
      );
  Widget catalog(BuildContext sheetContext) => ModelGroupList(
    controller: controller,
    source: source,
    header: SheetHeader(
      title: title,
      onClose: () => Navigator.of(sheetContext).pop(),
    ),
    footer: configure ? configureButton(sheetContext) : null,
    onPick: (model) {
      controller.selectModel(model.id);
      Navigator.of(sheetContext).pop();
      if (model.efforts.isNotEmpty && context.mounted) {
        unawaited(
          showEffortSheet(
            context,
            controller,
            model,
            onModels: () => unawaited(
              showModelSelector(
                context,
                controller,
                allowConfiguration: allowConfiguration,
                source: source,
              ),
            ),
          ),
        );
      }
    },
  );
  Widget content(
    BuildContext sheetContext,
    bool loadingModels,
  ) => FloatingSheetInsets(
    child: GlassPanel(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * .75,
        ),
        child: models && controller.models.any(
          (m) => source == null || m.providerId == source.id,
        )
            ? Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: catalog(sheetContext),
              )
            : SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SheetHeader(
                        title: models ? title : '工具权限',
                        subtitle: models
                            ? null
                            : controller.transport.isFixture
                            ? '仅影响当前对话的演示工具，不修改手机系统权限。'
                            : persist
                            ? '立即写入当前会话，选择后即生效，不会发送消息。'
                            : '使用引擎提供的可用选项。',
                        onClose: () => Navigator.of(sheetContext).pop(),
                      ),
                      if (!controller.supportsComposerOptions)
                        const Padding(
                          padding: EdgeInsets.all(12),
                          child: Text('当前引擎尚未接入此能力，请使用 Web 版。'),
                        )
                      else if (loadingModels)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      else if (models) ...[
                        Padding(
                          padding: EdgeInsets.all(12),
                          child: Text(
                            source != null
                                ? '暂未读取到该渠道的官方模型。'
                                : remote
                                ? '远端暂无可用模型，请在连接的设备上配置服务商。'
                                : '还没有可用模型，请先配置模型提供商或登录账号。',
                          ),
                        ),
                        if (configure) configureButton(sheetContext),
                        TextButton.icon(
                          key: const ValueKey('model-refresh'),
                          icon: const Icon(Icons.refresh),
                          label: const Text('重新读取可用模型'),
                          onPressed: () async {
                            Navigator.of(sheetContext).pop();
                            if (context.mounted)
                              await showModelSelector(
                                context,
                                controller,
                                allowConfiguration: allowConfiguration,
                                source: source,
                              );
                          },
                        ),
                      ] else
                        AnimatedBuilder(
                          animation: controller,
                          builder: (context, _) => Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              StaggeredReveal(
                                children: ComposerPermission.values
                                    .map(
                                      (mode) => SheetChoice(
                                        key: ValueKey(
                                          'permission-option-' + mode.name,
                                        ),
                                        leading: DshPermissionIcon(
                                          glyph: switch (mode) {
                                            ComposerPermission.readOnly =>
                                              DshPermissionGlyph.readOnly,
                                            ComposerPermission.workspaceWrite =>
                                              DshPermissionGlyph.workspaceWrite,
                                            ComposerPermission.fullAccess =>
                                              DshPermissionGlyph.fullAccess,
                                          },
                                          size: 20,
                                        ),
                                        title: mode.label,
                                        detail:
                                            controller.supportsPermission(mode)
                                            ? mode.description
                                            : '当前引擎未提供此模式，请使用 Web 版查看。',
                                        // A settings write names the value the Host
                                        // actually holds; the composer sheet shows
                                        // the draft that the next send applies.
                                        selected:
                                            controller.permissionKnown &&
                                            (persist
                                                ? controller
                                                          .sessionPermission ==
                                                      mode
                                                : controller.permission ==
                                                      mode),
                                        onTap:
                                            !controller.supportsPermission(
                                                  mode,
                                                ) ||
                                                (persist &&
                                                    !controller
                                                        .canApplySessionPermission)
                                            ? null
                                            : () {
                                                if (!persist) {
                                                  controller.selectPermission(
                                                    mode,
                                                  );
                                                  Navigator.of(sheetContext)
                                                      .pop();
                                                  return;
                                                }
                                                unawaited(
                                                  _persist(
                                                    sheetContext,
                                                    controller,
                                                    mode,
                                                  ),
                                                );
                                              },
                                      ),
                                    )
                                    .toList(),
                              ),
                              if (persist) _writeStatus(context, controller),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
      ),
    ),
  );
  await showDshBottomPanel<void>(
    context,
    builder: (sheetContext) => modelLoad == null
        ? content(sheetContext, false)
        : FutureBuilder<void>(
            future: modelLoad,
            builder: (context, snapshot) => content(
              context,
              snapshot.connectionState == ConnectionState.waiting &&
                  (source != null || controller.models.isEmpty),
            ),
          ),
  );
}

/// One settings write. A success closes the sheet; a failure keeps it open so
/// the reader can see which value the Host kept and pick again.
Future<void> _persist(
  BuildContext context,
  ChatController controller,
  ComposerPermission mode,
) async {
  final applied = await controller.applySessionPermission(mode);
  if (applied && context.mounted) Navigator.of(context).pop();
}

Widget _writeStatus(BuildContext context, ChatController controller) {
  final writing = controller.permissionWriteInFlight;
  final error = controller.permissionWriteError;
  if (!writing && error == null) return const SizedBox.shrink();
  final colors = DshPalette.of(context);
  return Padding(
    padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
    child: Semantics(
      key: const ValueKey('session-permission-status'),
      container: true,
      liveRegion: true,
      child: Text(
        writing ? '正在写入当前会话…' : error!,
        style: TextStyle(
          color: writing ? colors.inkSoft : colors.bad,
          fontSize: DshTokens.of(context).text.label,
          height: 1.5,
        ),
      ),
    ),
  );
}
