import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../bridge/host_bridge.dart';
import '../theme/dsh_theme.dart';
import '../theme/dsh_tokens.dart';
import 'design/dsh_sheet.dart';

/// Shows what would leave the app before anything does.
///
/// Nothing is uploaded and no chooser opens by itself: the person reads the
/// exact text here, then copies it, saves it through the platform file picker,
/// or hands it to the system share sheet.
/// @param context - build context.
/// @param text - the transcript text to preview.
/// @param title - subject line offered to the share sheet and file name hint.
Future<void> showSharePreview(
  BuildContext context, {
  required String text,
  String title = '对话内容',
}) {
  return showDshSheet<void>(
    context,
    title: title,
    subtitle: '分享前先看一眼将要发出的内容',
    initialSize: .75,
    builder: (context, _) => _SharePreview(text: text, title: title),
  );
}

class _SharePreview extends StatelessWidget {
  const _SharePreview({required this.text, required this.title});

  final String text;
  final String title;

  Future<void> _share(BuildContext context) async {
    final ok = await HostBridge.shareText(text, subject: title);
    if (!context.mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('没有打开分享面板，可以先复制或保存到文件')));
    }
  }

  Future<void> _save(BuildContext context) async {
    final ok = await HostBridge.saveText(
      text,
      suggestedName: title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_') + '.txt',
    );
    if (!context.mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('没有打开保存位置选择器')));
    }
  }

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已复制')));
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return SafeArea(
      top: false,
      child: Column(
        children: [
          Expanded(
            child: Container(
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: palette.paperDeep,
                borderRadius: BorderRadius.circular(
                  DshTokens.of(context).radius.md,
                ),
                border: Border.all(color: palette.line),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  text,
                  key: const ValueKey('share-body'),
                  style: TextStyle(
                    color: palette.ink,
                    fontSize: DshTokens.of(context).text.body,
                    height: 1.55,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    key: const ValueKey('share-copy'),
                    onPressed: () => _copy(context),
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('复制'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextButton.icon(
                    key: const ValueKey('share-save'),
                    onPressed: () => _save(context),
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('保存'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    key: const ValueKey('share-system'),
                    onPressed: () => _share(context),
                    icon: const Icon(Icons.ios_share_rounded, size: 18),
                    label: const Text('分享'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
