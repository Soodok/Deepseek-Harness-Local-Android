import 'package:material_ui/material_ui.dart';

import '../theme/dsh_theme.dart';
import '../transport/native_file_delivery_service.dart';
import '../theme/dsh_tokens.dart';
import 'design/dsh_sheet.dart';

Future<void> showFilePreviewSheet(
  BuildContext context,
  FilePreviewData data, {
  required VoidCallback onOpen,
  required VoidCallback onShare,
  VoidCallback? onEdit,
}) {
  // Long reading: a tall sheet with the file name as its title. The file's
  // own actions sit in a row at the top of the content.
  return showDshSheet<void>(
    context,
    title: data.displayName,
    subtitle: data.truncated ? 'DSH 预览 · 已截取安全范围' : 'DSH 预览',
    initialSize: .75,
    builder: (sheetContext, _) {
      final palette = DshPalette.of(sheetContext);
      final t = DshTokens.of(sheetContext);
      return Padding(
        padding: EdgeInsets.fromLTRB(t.space.s20, 0, t.space.s20, t.space.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  key: const ValueKey('file-preview-open'),
                  tooltip: '用其他应用打开',
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    onOpen();
                  },
                  icon: const Icon(Icons.open_in_new_rounded),
                ),
                if (onEdit != null && data.isText)
                  IconButton(
                    key: const ValueKey('file-preview-edit'),
                    tooltip: '编辑文件',
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      onEdit();
                    },
                    icon: const Icon(Icons.edit_outlined),
                  ),
                IconButton(
                  key: const ValueKey('file-preview-share'),
                  tooltip: '分享文件',
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    onShare();
                  },
                  icon: const Icon(Icons.ios_share_rounded),
                ),
              ],
            ),
            SizedBox(height: t.space.s12),
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.terminal.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(
                    DshTokens.of(context).radius.md,
                  ),
                  border: Border.all(color: palette.line),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(
                    DshTokens.of(context).radius.md,
                  ),
                  child: data.isImage
                      ? InteractiveViewer(
                          minScale: .8,
                          maxScale: 4,
                          child: Image.memory(
                            data.bytes!,
                            key: const ValueKey('file-preview-image'),
                            fit: BoxFit.contain,
                            width: double.infinity,
                            errorBuilder: (_, _, _) =>
                                const Center(child: Text('图片无法解码')),
                          ),
                        )
                      : SingleChildScrollView(
                          padding: const EdgeInsets.all(14),
                          child: SelectionArea(
                            child: Text.rich(
                              _highlight(data.text ?? '', palette),
                              key: const ValueKey('file-preview-text'),
                              style: TextStyle(
                                color: palette.ink,
                                fontFamily: 'monospace',
                                fontSize: DshTokens.of(context).text.mono,
                                height: 1.55,
                              ),
                            ),
                          ),
                        ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

TextSpan _highlight(String source, DshColors palette) {
  final tokens = RegExp(
    r'''("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|//[^\n]*|#[^\n]*|\b(?:true|false|null|class|final|const|return|import|if|else|for|while)\b|\b\d+(?:\.\d+)?\b)''',
  );
  final children = <TextSpan>[];
  var cursor = 0;
  for (final match in tokens.allMatches(source)) {
    if (match.start > cursor)
      children.add(TextSpan(text: source.substring(cursor, match.start)));
    final token = match.group(0)!;
    final color = token.startsWith('//') || token.startsWith('#')
        ? palette.good
        : token.startsWith('"') || token.startsWith("'")
        ? palette.warn
        : palette.ice;
    children.add(
      TextSpan(
        text: token,
        style: TextStyle(color: color),
      ),
    );
    cursor = match.end;
  }
  if (cursor < source.length)
    children.add(TextSpan(text: source.substring(cursor)));
  return TextSpan(children: children);
}
