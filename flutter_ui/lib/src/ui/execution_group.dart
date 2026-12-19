import 'package:material_ui/material_ui.dart';

import '../model/chat_model.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';
import 'design/dsh_surface.dart';
import '../theme/dsh_tokens.dart';

/// One disclosure for a contiguous set of tool records belonging to a message.
/// Rows are inserted into the parent ListView so long traces remain lazy.
/// How a group of tool calls reads at a glance.
///
/// A long run of tool calls normally has a few failures - retries, a path that
/// did not exist, a command that had to be reworded. Marking the whole group
/// red for any single failure made ordinary work look broken, so the mark
/// follows the share of finished steps that succeeded:
///   at least 65%  -> normal (green tick)
///   25% .. 65%    -> warn (amber)
///   below 25%     -> bad (red)
/// Running and cancelled steps are not outcomes and are left out; a group with
/// no finished step reads as normal.
enum ExecutionTone { done, warn, bad }

const double executionToneGoodShare = .65;
const double executionToneWarnShare = .25;

ExecutionTone executionToneOf(List<ToolRun> tools) {
  var ok = 0;
  var failed = 0;
  for (final tool in tools) {
    if (tool.status == ToolStatus.complete) ok++;
    if (tool.status == ToolStatus.failed) failed++;
  }
  final finished = ok + failed;
  if (finished == 0) return ExecutionTone.done;
  final share = ok / finished;
  if (share >= executionToneGoodShare) return ExecutionTone.done;
  if (share >= executionToneWarnShare) return ExecutionTone.warn;
  return ExecutionTone.bad;
}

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
    // One call reads by its own name, in the same capsule as a group.
    if (tools.length == 1) {
      final tool = tools.single;
      return [
        if (failed > 0) '失败',
        if (cancelled > 0) '已取消',
        tool.name,
      ].join(' · ');
    }
    final parts = <String>[running ? '正在调用工具' : '已调用工具'];
    if (hasCommand) parts.add('已运行命令');
    if (hasEdits) parts.add('已修改文件');
    // The count stays factual in every tier: the colour says how the run reads,
    // the text says exactly what happened.
    return [
      if (failed > 0) '$failed项失败',
      if (cancelled > 0) '$cancelled项取消',
      parts.join('，'),
    ].join(' · ');
  }

  /// 「N 步」 plus the summed run time when any tool reported one.
  String get _steps {
    var total = 0;
    for (final tool in tools) {
      total += tool.elapsedMs ?? 0;
    }
    if (tools.length == 1) return total > 0 ? formatRunTime(total) : '';
    final count = '${tools.length} 步';
    // A zero total means no tool reported real time, not an instant run.
    return total > 0 ? '$count · ${formatRunTime(total)}' : count;
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final running = tools.any((tool) => tool.status == ToolStatus.running);
    final cancelled = tools.length == 1 && tools.single.status == ToolStatus.cancelled;
    final steps = _steps;
    final tier = executionToneOf(tools);
    final tone = switch (tier) {
      ExecutionTone.done => palette.inkSoft,
      ExecutionTone.warn => palette.warn,
      ExecutionTone.bad => palette.bad,
    };
    final Widget status = running
        ? SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(
              strokeWidth: 1.5,
              color: palette.sendBlue,
            ),
          )
        : cancelled
        ? Icon(Icons.stop_rounded, size: 15, color: palette.inkFaint)
        : Icon(
            switch (tier) {
              ExecutionTone.done => Icons.check_rounded,
              ExecutionTone.warn => Icons.warning_amber_rounded,
              ExecutionTone.bad => Icons.error_outline_rounded,
            },
            size: 15,
            color: switch (tier) {
              ExecutionTone.done => palette.good,
              ExecutionTone.warn => palette.warn,
              ExecutionTone.bad => palette.bad,
            },
          );
    return Semantics(
      expanded: expanded,
      child: Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          key: ValueKey('execution-toggle-' + groupId),
          onPressed: onToggle,
          style: TextButton.styleFrom(
            alignment: Alignment.centerLeft,
            padding: EdgeInsets.zero,
            minimumSize: Size(0, DshDisplayScope.executionRowHeightOf(context)),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.standard,
            foregroundColor: palette.inkSoft,
            shape: const StadiumBorder(),
          ),
          // The capsule surface: full round, a failed group tints the border.
          child: DshSurface(
            key: ValueKey('execution-capsule-' + groupId),
            kind: DshSurfaceKind.capsule,
            height: DshDisplayScope.executionRowHeightOf(context),
            tone: switch (tier) {
              ExecutionTone.done => DshTone.neutral,
              ExecutionTone.warn => DshTone.warn,
              ExecutionTone.bad => DshTone.bad,
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedSwitcher(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : DshTokens.of(context).motion.base,
                  child: KeyedSubtree(
                    key: ValueKey(
                      running ? 'running' : cancelled ? 'cancelled' : tier.name,
                    ),
                    child: status,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    _summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: DshTokens.of(context).text.meta,
                      fontWeight: FontWeight.w400,
                      color: tone,
                    ),
                  ),
                ),
                if (steps.isNotEmpty) Text(
                  ' · ',
                  style: TextStyle(
                    fontSize: DshTokens.of(context).text.meta,
                    color: palette.inkFaint,
                  ),
                ),
                if (steps.isNotEmpty) Text(
                  steps,
                  key: ValueKey('execution-steps-' + groupId),
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: DshTokens.of(context).text.meta,
                    color: palette.inkFaint,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 2),
                AnimatedRotation(
                  turns: expanded ? .25 : 0,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : DshTokens.of(context).motion.fast,
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: palette.inkFaint,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Run time for a summary: milliseconds below a second, then one decimal
/// second up to a minute, then whole minutes and seconds.
String formatRunTime(int ms) {
  if (ms < 1000) return '$ms 毫秒';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)} 秒';
  final seconds = ms ~/ 1000;
  return '${seconds ~/ 60} 分 ${seconds % 60} 秒';
}
