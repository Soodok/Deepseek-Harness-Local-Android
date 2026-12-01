import 'package:material_ui/material_ui.dart';

import '../model/chat_model.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';

/// One disclosure for a contiguous set of tool records belonging to a message.
/// Rows are inserted into the parent ListView so long traces remain lazy.
class ExecutionGroupHeader extends StatelessWidget {
  const ExecutionGroupHeader({
    super.key,
    required this.groupId,
    required this.tools,
    required this.expanded,
    required this.onToggle,
  });
  final String groupId;
  final List<ToolRun> tools;
  final bool expanded;
  final VoidCallback onToggle;
  String get _summary {
    var running = false;
    var failed = 0;
    var cancelled = 0;
    var hasCommand = false;
    var hasEdits = false;
    for (final tool in tools) {
      running = running || tool.status == ToolStatus.running;
      if (tool.status == ToolStatus.failed) failed++;
      if (tool.status == ToolStatus.cancelled) cancelled++;
      hasCommand = hasCommand || tool.content?.command != null;
      hasEdits = hasEdits || (tool.content?.edits.isNotEmpty ?? false);
    }
    final parts = <String>[running ? '正在调用工具' : '已调用工具'];
    if (hasCommand) parts.add('已运行命令');
    if (hasEdits) parts.add('已修改文件');
    return [
      if (failed > 0) '$failed项失败',
      if (cancelled > 0) '$cancelled项取消',
      parts.join('，'),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final failed = tools.any((tool) => tool.status == ToolStatus.failed);
    return Semantics(
      expanded: expanded,
      child: TextButton(
        key: ValueKey('execution-toggle-' + groupId),
        onPressed: onToggle,
        style: TextButton.styleFrom(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(vertical: 4),
          minimumSize: Size(0, DshDisplayScope.executionRowHeightOf(context)),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.standard,
          foregroundColor: DshPalette.of(context).inkSoft,
        ),
        child: Row(
          children: [
            AnimatedRotation(
              turns: expanded ? .25 : 0,
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              child: const Icon(Icons.chevron_right_rounded, size: 17),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w400,
                  color: failed
                      ? DshPalette.of(context).bad
                      : DshPalette.of(context).inkSoft,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
