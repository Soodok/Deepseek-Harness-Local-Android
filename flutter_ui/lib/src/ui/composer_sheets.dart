import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../model/composer_model.dart';
import 'settings/settings_home.dart' show showModelConfiguration;
import '../state/chat_controller.dart';
import '../theme/dsh_theme.dart';
import 'glass_panel.dart';
import 'permission_icon.dart';
import 'staggered_reveal.dart';

Future<void> showAttachmentActions(
  BuildContext context, {
  required Future<void> Function() onPick,
  required Future<void> Function() onPickImages,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  constraints: FloatingSheetInsets.constraints,
  builder: (sheetContext) => FloatingSheetInsets(
    child: GlassPanel(
      key: const ValueKey('composer-attachment-sheet'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 34,
                height: 4,
                margin: const EdgeInsets.only(top: 4, bottom: 8),
                decoration: BoxDecoration(
                  color: DshPalette.of(sheetContext).inkFaint,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            Row(
              children: [
                const Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(left: 12),
                    child: Text(
                      '添加内容',
                      style: TextStyle(
                        fontSize: 20,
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
                        borderRadius: BorderRadius.circular(8),
                        child: InkWell(
                          key: ValueKey(action.key),
                          borderRadius: BorderRadius.circular(8),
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
  ChatController controller,
) => _show(context, controller, true);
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
}) async {
  String? expandedModelId;
  final modelLoad = models ? controller.loadModelCatalog() : null;
  Widget content(
    BuildContext sheetContext,
    bool loadingModels,
  ) => FloatingSheetInsets(
    child: GlassPanel(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * .75,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 34,
                    height: 4,
                    margin: const EdgeInsets.only(top: 4, bottom: 8),
                    decoration: BoxDecoration(
                      color: DshPalette.of(context).inkFaint,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: Text(
                          models ? '选择模型' : '工具权限',
                          style: const TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                if (!models)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                    child: Text(
                      controller.transport.isFixture
                          ? '仅影响当前对话的演示工具，不修改手机系统权限。'
                          : persist
                          ? '立即写入当前会话，选择后即生效，不会发送消息。'
                          : '使用引擎提供的可用选项。',
                      style: TextStyle(
                        color: DshPalette.of(context).inkSoft,
                        fontSize: 13,
                        height: 1.6,
                      ),
                    ),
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
                else if (models && controller.models.isEmpty) ...[
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('还没有可用模型，请先配置模型提供商或登录账号。'),
                  ),
                  TextButton.icon(
                    key: const ValueKey('model-configure'),
                    icon: const Icon(Icons.settings_outlined),
                    label: const Text('配置模型'),
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      showModelConfiguration(context, controller);
                    },
                  ),
                  TextButton.icon(
                    key: const ValueKey('model-refresh'),
                    icon: const Icon(Icons.refresh),
                    label: const Text('重新读取可用模型'),
                    onPressed: () async {
                      Navigator.of(sheetContext).pop();
                      if (context.mounted)
                        await showModelSelector(context, controller);
                    },
                  ),
                ] else if (models)
                  StatefulBuilder(
                    builder: (context, setState) => StaggeredReveal(
                      children: controller.models.map((model) {
                        final selected = controller.selectedModelId == model.id;
                        final selectedEffort = selected
                            ? controller.selectedReasoningEffort
                            : null;
                        final expanded = expandedModelId == model.id;
                        return Column(
                          key: ValueKey('model-row-${model.id}'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _Choice(
                              key: ValueKey('model-option-${model.id}'),
                              title: model.label,
                              selected: selected,
                              trailing: model.efforts.isEmpty
                                  ? null
                                  : Icon(
                                      expanded
                                          ? Icons.expand_less_rounded
                                          : Icons.expand_more_rounded,
                                    ),
                              onTap: () {
                                if (model.efforts.isEmpty) {
                                  controller.selectModel(model.id);
                                  Navigator.of(sheetContext).pop();
                                } else {
                                  setState(() {
                                    expandedModelId = expanded
                                        ? null
                                        : model.id;
                                  });
                                }
                              },
                            ),
                            if (expanded && model.efforts.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  0,
                                  14,
                                  8,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('推理强度'),
                                    Wrap(
                                      spacing: 8,
                                      children: [
                                        for (final effort in model.efforts)
                                          ChoiceChip(
                                            label: Text(effort.label),
                                            selected:
                                                selectedEffort == effort.id,
                                            onSelected: (_) {
                                              controller.selectModel(
                                                model.id,
                                                reasoningEffort: effort.id,
                                              );
                                              Navigator.of(sheetContext).pop();
                                            },
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        );
                      }).toList(),
                    ),
                  )
                else
                  AnimatedBuilder(
                    animation: controller,
                    builder: (context, _) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        StaggeredReveal(
                          children: ComposerPermission.values
                              .map(
                                (mode) => _Choice(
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
                                  detail: controller.supportsPermission(mode)
                                      ? mode.description
                                      : '当前引擎未提供此模式，请使用 Web 版查看。',
                                  // A settings write names the value the Host
                                  // actually holds; the composer sheet shows
                                  // the draft that the next send applies.
                                  selected:
                                      controller.permissionKnown &&
                                      (persist
                                          ? controller.sessionPermission == mode
                                          : controller.permission == mode),
                                  onTap:
                                      !controller.supportsPermission(mode) ||
                                          (persist &&
                                              !controller
                                                  .canApplySessionPermission)
                                      ? null
                                      : () {
                                          if (!persist) {
                                            controller.selectPermission(mode);
                                            Navigator.of(sheetContext).pop();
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
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: FloatingSheetInsets.constraints,
    builder: (sheetContext) => modelLoad == null
        ? content(sheetContext, false)
        : FutureBuilder<void>(
            future: modelLoad,
            builder: (context, snapshot) => content(
              context,
              snapshot.connectionState == ConnectionState.waiting &&
                  controller.models.isEmpty,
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
          fontSize: 13,
          height: 1.5,
        ),
      ),
    ),
  );
}

class _Choice extends StatelessWidget {
  const _Choice({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
    this.detail,
    this.leading,
    this.trailing,
  });
  final String title;
  final String? detail;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? leading, trailing;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Material(
      color: selected
          ? DshPalette.of(context).ink.withValues(alpha: .08)
          : Colors.transparent,
      shape: DshPanelShape.row,
      child: ListTile(
        selected: selected,
        enabled: onTap != null,
        leading: leading,
        selectedColor: DshPalette.of(context).ink,
        onTap: onTap,
        shape: DshPanelShape.row,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        title: Text(
          title,
          style: TextStyle(fontSize: 17, color: DshPalette.of(context).ink),
        ),
        subtitle: detail == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  detail!,
                  style: TextStyle(
                    color: DshPalette.of(context).inkSoft,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
              ),
        trailing:
            trailing ??
            Icon(
              selected ? Icons.check_rounded : Icons.circle_outlined,
              size: selected ? 22 : 17,
              color: selected
                  ? DshPalette.of(context).ink
                  : DshPalette.of(context).inkFaint,
            ),
      ),
    ),
  );
}
