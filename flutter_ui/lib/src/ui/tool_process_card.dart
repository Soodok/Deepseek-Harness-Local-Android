import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../bridge/host_bridge.dart';
import '../model/chat_model.dart';
import '../model/tool_content.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';
import 'terminal_text.dart';
import 'tool_content_view.dart';
import 'tool_motion.dart';
import '../theme/dsh_tokens.dart';

Duration _motionFor(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : DshTokens.of(context).motion.base;

TextStyle _bodyStyle(BuildContext context) => TextStyle(
  color: DshPalette.of(context).inkSoft,
  fontSize: DshTokens.of(context).text.label,
  height: 1.55,
);
TextStyle _codeStyle(BuildContext context) => TextStyle(
  color: DshPalette.of(context).ink,
  fontFamily: 'monospace',
  fontSize: DshTokens.of(context).text.mono,
  height: 1.55,
);

/// Compact presentation of every tool step: explicit reasoning, command
/// results, code edits, and the plain output of any other tool.
/// Tool status and the command's exit code are independent observations.
///
/// A step with no command, no edits and no reasoning is an "output step": it
/// renders one section labelled with the tool's name (compact) or `输出`, whose
/// body is [ToolRun.detail] plus any plan or resources the content carries.
/// Its disclosure header keeps the `tool-card-<id>` key.
class ToolProcessCard extends StatefulWidget {
  const ToolProcessCard({
    super.key,
    required this.tool,
    this.compact = false,
    this.showPlan = true,
    this.executionReasoning,
  });

  final ToolRun tool;
  final bool compact;

  /// Whether an output step lists its plan steps inside its body.
  final bool showPlan;
  final String? executionReasoning;

  @override
  State<ToolProcessCard> createState() => _ToolProcessCardState();
}

class _ToolProcessCardState extends State<ToolProcessCard> {
  final Set<String> _expanded = {};

  /// Whether this card has seen its tool running. Only then do its numbers
  /// roll up; a finished tool from history shows them settled.
  late bool _live = widget.tool.status == ToolStatus.running;

  @override
  void didUpdateWidget(covariant ToolProcessCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tool.id != widget.tool.id) {
      _live = widget.tool.status == ToolStatus.running;
    } else if (widget.tool.status == ToolStatus.running) {
      _live = true;
    }
    if (oldWidget.tool.id != widget.tool.id) _expanded.clear();
  }

  ToolRun? _source;
  ToolRun? _shown;

  /// The tool as the card shows it: output text without terminal control
  /// sequences. Everything below (rows, copies, full pages) reads this, so
  /// none of them can show a raw colour code. Kept until the tool changes.
  ToolRun _displayed(ToolRun tool) {
    if (identical(tool, _source)) return _shown!;
    _source = tool;
    return _shown = _withoutTerminalCodes(tool);
  }

  void _toggle(String section) => setState(() {
    if (!_expanded.remove(section)) _expanded.add(section);
  });

  @override
  Widget build(BuildContext context) {
    final tool = _displayed(widget.tool);
    final content = tool.content;
    final command = content?.command;
    final executionReasoning = widget.executionReasoning ?? '';
    final running = tool.status == ToolStatus.running;
    final statusColor = switch (tool.status) {
      ToolStatus.running => DshPalette.of(context).inkSoft,
      ToolStatus.complete => DshPalette.of(context).good,
      ToolStatus.failed => DshPalette.of(context).bad,
      ToolStatus.cancelled => DshPalette.of(context).inkFaint,
    };
    final statusLabel = switch (tool.status) {
      ToolStatus.running => '执行中',
      ToolStatus.complete => '已完成',
      ToolStatus.failed => '失败',
      ToolStatus.cancelled => '已取消',
    };
    final edits = content?.edits ?? const <CodeEdit>[];
    final generatedDetail = _isGeneratedToolDetail(content?.reasoning ?? '');
    final generatedCommandDetail = command != null && generatedDetail;
    final compactStandaloneDetail =
        widget.compact && command == null && edits.isEmpty;
    // Nothing structured to show: the step's output gets the single section.
    final outputStep =
        command == null &&
        edits.isEmpty &&
        (content?.reasoning.isEmpty ?? true);
    final statusTip =
        statusLabel +
        (tool.elapsedMs == null
            ? ''
            : ' · ' +
                  (tool.elapsedMs!.clamp(0, 1 << 53) / 1000).toStringAsFixed(
                    1,
                  ) +
                  ' 秒');
    // Once a command has exited, its code is the result: a green tick beside
    // a red code would contradict it, so a finished command shows the code in
    // the tick's place. A failed or cancelled call keeps its own mark.
    final exitInMark =
        widget.compact &&
        tool.status == ToolStatus.complete &&
        command?.exitCode != null;
    Widget? statusMark({bool showExit = false}) => !widget.compact
        ? null
        : Tooltip(
            message: statusTip,
            // The mark cross-fades when the step finishes instead of popping.
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : DshTokens.of(context).motion.base,
              child: KeyedSubtree(
                key: ValueKey((tool.status, showExit)),
                child: running
                    ? Semantics(
                        label: statusLabel,
                        child: _RunningMark(color: statusColor),
                      )
                    : showExit
                    ? Semantics(
                        label:
                            statusLabel +
                            '，退出码 ' +
                            command!.exitCode.toString(),
                        excludeSemantics: true,
                        child: _ExitCodeBadge(code: command.exitCode!),
                      )
                    : Icon(
                        switch (tool.status) {
                          ToolStatus.running => Icons.sync_rounded,
                          ToolStatus.complete => Icons.check_rounded,
                          ToolStatus.failed => Icons.close_rounded,
                          ToolStatus.cancelled => Icons.stop_rounded,
                        },
                        size: 15,
                        color: statusColor,
                        semanticLabel: statusLabel,
                      ),
              ),
            ),
          );
    final compactStatus = statusMark();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.compact)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tool.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: DshPalette.of(context).ink,
                      fontSize: DshTokens.of(context).text.meta,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                if (running) ...[
                  _RunningMark(color: statusColor),
                  const SizedBox(width: 6),
                ],
                AnimatedSwitcher(
                  duration: _motionFor(context),
                  child: Text(
                    statusLabel,
                    key: ValueKey(tool.status),
                    style: TextStyle(
                      color: statusColor,
                      fontSize: DshTokens.of(context).text.meta,
                    ),
                  ),
                ),
                if (tool.elapsedMs != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    (tool.elapsedMs!.clamp(0, 1 << 53) / 1000).toStringAsFixed(
                          1,
                        ) +
                        ' 秒',
                    style: TextStyle(
                      color: DshPalette.of(context).inkFaint,
                      fontSize: DshTokens.of(context).text.meta,
                    ),
                  ),
                ],
              ],
            ),
          ),
        if (outputStep)
          _ProcessSection(
            key: ValueKey('output-' + tool.id),
            headerKey: ValueKey('tool-card-' + tool.id),
            // Compact rows name the step itself, as command rows do; the full
            // card already shows the name in its title row, so the section
            // names its role, like `命令`.
            label: widget.compact ? tool.name : '输出',
            compact: widget.compact,
            icon: Icons.build_outlined,
            accent: DshPalette.of(context).terminal,
            shimmer: running,
            expanded: _expanded.contains('output'),
            // A step that did not finish says so in words beside its mark, so
            // the outcome never rests on the icon's colour alone.
            trailing: widget.compact
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (tool.status == ToolStatus.failed ||
                          tool.status == ToolStatus.cancelled) ...[
                        Text(
                          tool.status == ToolStatus.failed ? '失败' : '已停止',
                          style: TextStyle(
                            color: statusColor,
                            fontSize: DshTokens.of(context).text.meta,
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      ?compactStatus,
                    ],
                  )
                : running
                ? _RunningMark(color: DshPalette.of(context).terminal)
                : null,
            menu: widget.compact
                ? ToolRunDetailsMenu(
                    tool: tool,
                    executionReasoning: executionReasoning,
                  )
                : null,
            onToggle: () => _toggle('output'),
            body: () => _OutputFields(
              tool: tool,
              compact: widget.compact,
              showPlan: widget.showPlan,
              executionReasoning: executionReasoning,
            ),
          ),
        if (!outputStep &&
            content != null &&
            (content.reasoning.isNotEmpty || executionReasoning.isNotEmpty) &&
            !(widget.compact && command != null) &&
            !generatedCommandDetail)
          _ProcessSection(
            key: ValueKey('thought-' + tool.id),
            headerKey: ValueKey('process-reasoning-' + tool.id),
            label:
                widget.compact && (generatedDetail || compactStandaloneDetail)
                ? tool.name
                : '思考',
            compact: widget.compact,
            summary: widget.compact || _expanded.contains('reasoning')
                ? ''
                : _summary(content.reasoning),
            icon: widget.compact && generatedDetail
                ? Icons.build_outlined
                : Icons.auto_awesome_outlined,
            accent: widget.compact && generatedDetail
                ? DshPalette.of(context).terminal
                : DshPalette.of(context).thought,
            shimmer: running,
            expanded: _expanded.contains('reasoning'),
            trailing: widget.compact
                ? compactStatus
                : running
                ? _RunningMark(color: DshPalette.of(context).thought)
                : null,
            menu: widget.compact
                ? _ProcessMenu(
                    id: tool.id + '-reasoning',
                    label: '参数与结果操作',
                    entries: [
                      if (content.reasoning.isNotEmpty)
                        _ProcessMenuEntry(
                          value: 'copy-reasoning',
                          label: '复制参数与结果',
                          onSelected: () =>
                              _copyText(context, content.reasoning),
                        ),
                      ..._executionReasoningActions(
                        context,
                        tool.id,
                        executionReasoning,
                      ),
                      if (_previewTruncated(content.reasoning, lines: 12))
                        _ProcessMenuEntry(
                          value: 'full-reasoning',
                          label: '查看完整内容',
                          onSelected: () => _openFullOutput(
                            context,
                            id: tool.id + '-reasoning',
                            label: compactStandaloneDetail ? '参数与结果' : '思考过程',
                            text: content.reasoning,
                            monospace: false,
                          ),
                        ),
                    ],
                  )
                : null,
            onToggle: () => _toggle('reasoning'),
            body: () => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.compact && generatedDetail)
                  _ProjectedToolFields(tool: tool, source: content.reasoning)
                else if (content.reasoning.isNotEmpty)
                  _TextOutput(
                    id: tool.id + '-reasoning',
                    label: compactStandaloneDetail
                        ? '参数与结果'
                        : widget.compact
                        ? '思考内容'
                        : '思考过程',
                    compact: widget.compact,
                    inline: compactStandaloneDetail,
                    showCopy: !widget.compact,
                    text: content.reasoning,
                    accent: widget.compact
                        ? DshPalette.of(context).terminal
                        : DshPalette.of(context).thought,
                    monospace: false,
                  ),
                if (executionReasoning.isNotEmpty)
                  ToolExecutionReasoningDetail(
                    id: tool.id + '-execution-reasoning',
                    text: executionReasoning,
                    compact: widget.compact,
                  ),
              ],
            ),
          ),
        if (command != null)
          _ProcessSection(
            key: ValueKey('command-' + tool.id),
            headerKey: ValueKey('process-command-' + tool.id),
            label: widget.compact ? tool.name : '命令',
            compact: widget.compact,
            summary: _summary(command.command),
            afterSummary: running
                ? Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: BlinkingCursor(
                      key: ValueKey('command-cursor-' + tool.id),
                      color: DshPalette.of(context).terminal,
                    ),
                  )
                : null,
            icon: Icons.terminal_rounded,
            accent: DshPalette.of(context).terminal,
            expanded: _expanded.contains('command'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ?statusMark(showExit: exitInMark),
                if (command.exitCode != null && !exitInMark) ...[
                  if (compactStatus != null) const SizedBox(width: 6),
                  _ExitCodeBadge(code: command.exitCode!),
                ] else if (!widget.compact && running)
                  _RunningMark(color: DshPalette.of(context).terminal),
              ],
            ),
            menu: widget.compact
                ? _ProcessMenu(
                    id: tool.id + '-command',
                    label: '命令操作',
                    entries: [
                      _ProcessMenuEntry(
                        value: 'copy-command',
                        label: '复制命令',
                        onSelected: () => _copyText(context, command.command),
                      ),
                      if (content?.reasoning.isNotEmpty == true &&
                          !generatedCommandDetail)
                        _ProcessMenuEntry(
                          value: 'copy-reasoning',
                          label: '复制思考内容',
                          onSelected: () =>
                              _copyText(context, content!.reasoning),
                        ),
                      ..._executionReasoningActions(
                        context,
                        tool.id,
                        executionReasoning,
                      ),
                      if (content?.reasoning.isNotEmpty == true &&
                          !generatedCommandDetail &&
                          _previewTruncated(
                            content!.reasoning,
                            lines: 1,
                            maxCharacters: 280,
                          ))
                        _ProcessMenuEntry(
                          value: 'full-reasoning',
                          label: '查看完整思考内容',
                          onSelected: () => _openFullOutput(
                            context,
                            id: tool.id + '-reasoning',
                            label: '思考过程',
                            text: content.reasoning,
                            monospace: false,
                          ),
                        ),
                      if (command.cwd.isNotEmpty)
                        _ProcessMenuEntry(
                          value: 'copy-cwd',
                          label: '复制 cwd',
                          onSelected: () => _copyText(context, command.cwd),
                        ),
                      if (command.stdout.isNotEmpty)
                        _ProcessMenuEntry(
                          value: 'copy-stdout',
                          label: '复制输出',
                          onSelected: () => _copyText(context, command.stdout),
                        ),
                      if (command.stderr.isNotEmpty)
                        _ProcessMenuEntry(
                          value: 'copy-stderr',
                          label: '复制错误',
                          onSelected: () => _copyText(context, command.stderr),
                        ),
                      _ProcessMenuEntry(
                        value: 'copy-all',
                        label: '复制全部',
                        onSelected: () => _copyText(
                          context,
                          _commandDigest(
                                command,
                                extraDetail: content?.reasoning ?? '',
                              ) +
                              _extraCommandResult(tool, command) +
                              (executionReasoning.isEmpty
                                  ? ''
                                  : '\n\n[思考过程]\n' + executionReasoning),
                        ),
                      ),
                      if (_previewTruncated(
                            command.stdout,
                            lines: 2,
                            maxCharacters: 240,
                          ) ||
                          _previewTruncated(
                            command.stderr,
                            lines: 2,
                            accentLines: 1,
                            maxCharacters: 240,
                          ) ||
                          _previewTruncated(
                            command.command,
                            lines: 1,
                            maxCharacters: 120,
                          ) ||
                          _previewTruncated(
                            command.cwd,
                            lines: 1,
                            maxCharacters: 120,
                          ) ||
                          _previewTruncated(tool.detail) ||
                          _previewTruncated(
                            content?.reasoning ?? '',
                            lines: 4,
                            maxCharacters: 240,
                          ))
                        _ProcessMenuEntry(
                          value: 'full',
                          label: '查看完整输出',
                          onSelected: () => _openCommandFullOutput(
                            context,
                            tool: tool,
                            command: command,
                            executionReasoning: executionReasoning,
                          ),
                        ),
                    ],
                  )
                : null,
            onToggle: () => _toggle('command'),
            body: () => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.compact)
                  _CompactCommandFields(
                    tool: tool,
                    command: command,
                    reasoning: generatedCommandDetail
                        ? null
                        : content?.reasoning,
                    executionReasoning: executionReasoning,
                    structuredDetail: generatedCommandDetail
                        ? content?.reasoning
                        : null,
                  )
                else ...[
                  if (executionReasoning.isNotEmpty)
                    ToolExecutionReasoningDetail(
                      id: tool.id + '-execution-reasoning',
                      text: executionReasoning,
                    ),
                  _TextOutput(
                    id: tool.id + '-command',
                    label: 'command',
                    compact: false,
                    text: command.command,
                    accent: DshPalette.of(context).terminal,
                  ),
                  if (command.cwd.isNotEmpty)
                    _TextOutput(
                      id: tool.id + '-cwd',
                      label: 'cwd',
                      compact: false,
                      text: command.cwd,
                      accent: DshPalette.of(context).terminal,
                    ),
                  if (command.stderr.isNotEmpty)
                    _TextOutput(
                      id: tool.id + '-stderr',
                      label: 'stderr',
                      compact: false,
                      text: command.stderr,
                      accent: DshPalette.of(context).bad,
                    ),
                  if (command.stdout.isNotEmpty)
                    _TextOutput(
                      key: ValueKey(
                        'process-output-section-' + tool.id + '-stdout',
                      ),
                      id: tool.id + '-stdout',
                      label: 'stdout',
                      compact: false,
                      text: command.stdout,
                      accent: DshPalette.of(context).terminal,
                    ),
                  if (command.stdout.isEmpty &&
                      command.stderr.isEmpty &&
                      !generatedCommandDetail)
                    if (!widget.compact)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text('暂无输出', style: _bodyStyle(context)),
                      ),
                ],
              ],
            ),
          ),
        for (final entry in _editEntries(edits))
          _EditSection(
            // Keep disclosure and parsed diffs with their path when earlier
            // files are inserted; repeated paths get separate ordinals.
            key: ValueKey(tool.id + '-edit-' + entry.stableId),
            id: tool.id + '-' + entry.index.toString(),
            headerKey: ValueKey(
              'process-diff-' + tool.id + '-' + entry.index.toString(),
            ),
            edit: entry.edit,
            live: _live,
            compact: widget.compact,
            expanded: _expanded.contains('edit-' + entry.stableId),
            onToggle: () => _toggle('edit-' + entry.stableId),
          ),
      ],
    );
  }
}

ToolRun _withoutTerminalCodes(ToolRun tool) {
  final detail = withoutTerminalCodes(tool.detail);
  final content = tool.content;
  final command = content?.command;
  final stdout = withoutTerminalCodes(command?.stdout ?? '');
  final stderr = withoutTerminalCodes(command?.stderr ?? '');
  final commandChanged =
      command != null &&
      (!identical(stdout, command.stdout) ||
          !identical(stderr, command.stderr));
  if (identical(detail, tool.detail) && !commandChanged) return tool;
  return ToolRun(
    id: tool.id,
    name: tool.name,
    status: tool.status,
    detail: detail,
    elapsedMs: tool.elapsedMs,
    messageId: tool.messageId,
    content: !commandChanged
        ? content
        : ToolContent(
            title: content!.title,
            reasoning: content.reasoning,
            command: CommandResult(
              command: command.command,
              cwd: command.cwd,
              stdout: stdout,
              stderr: stderr,
              exitCode: command.exitCode,
            ),
            edits: content.edits,
            steps: content.steps,
            agents: content.agents,
            resources: content.resources,
          ),
  );
}

String _summary(String text) {
  final end = text.length < 160 ? text.length : 160;
  return text.substring(0, _safeEnd(text, end)).split('\n').first.trim();
}

bool _isGeneratedToolDetail(String text) {
  return _projectedFieldHeading.matchAsPrefix(text) != null;
}

final _projectedFieldHeading = RegExp(r'(?:^|\r?\n\r?\n)(参数|结果|错误|元数据)\r?\n');

typedef _EditEntry = ({CodeEdit edit, int index, String stableId});

List<_EditEntry> _editEntries(List<CodeEdit> edits) {
  final occurrences = <String, int>{};
  return [
    for (var index = 0; index < edits.length; index++)
      (
        edit: edits[index],
        index: index,
        stableId:
            edits[index].path +
            '-' +
            (occurrences.update(
              edits[index].path,
              (value) => value + 1,
              ifAbsent: () => 0,
            )).toString(),
      ),
  ];
}

class _RunningMark extends StatelessWidget {
  const _RunningMark({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 12,
    height: 12,
    child: CircularProgressIndicator(strokeWidth: 1.4, color: color),
  );
}

class _ProcessSection extends StatelessWidget {
  const _ProcessSection({
    super.key,
    required this.headerKey,
    required this.label,
    this.summary = '',
    required this.icon,
    required this.accent,
    required this.expanded,
    required this.onToggle,
    required this.body,
    this.trailing,
    this.menu,
    this.compact = false,
    this.shimmer = false,
    this.afterSummary,
  });

  final Key headerKey;
  final String label;
  final String summary;

  /// A light sweeps across the label while the section's work runs.
  final bool shimmer;

  /// Sits right after the summary, such as a running command's cursor.
  final Widget? afterSummary;
  final IconData icon;
  final Color accent;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget Function() body;
  final Widget? trailing;

  /// Compact trailing actions (the per-field copy menu). It sits beside the
  /// header, not inside it, so one tap cannot both expand and open the menu.
  final Widget? menu;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final labelStyle = TextStyle(
      color: DshPalette.of(context).inkSoft,
      fontSize: DshTokens.of(context).text.meta,
      fontWeight: FontWeight.w500,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Semantics(
                button: true,
                expanded: expanded,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    key: headerKey,
                    onTap: onToggle,
                    borderRadius: BorderRadius.circular(
                      DshTokens.of(context).radius.sm,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: compact
                            ? DshDisplayScope.executionRowHeightOf(context)
                            : DshDisplayScope.minTargetOf(context),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 0 : 10,
                          vertical: compact ? 4 : 8,
                        ),
                        child: Row(
                          children: [
                            Icon(icon, size: 17, color: accent),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Row(
                                children: [
                                  Flexible(
                                    fit: FlexFit.loose,
                                    child: shimmer
                                        ? ShimmerLabel(
                                            text: label,
                                            active: true,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: labelStyle,
                                          )
                                        : Text(
                                            label,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: labelStyle,
                                          ),
                                  ),
                                  if (summary.isNotEmpty) ...[
                                    const SizedBox(width: 8),
                                    Flexible(
                                      fit: afterSummary == null
                                          ? FlexFit.tight
                                          : FlexFit.loose,
                                      child: Text(
                                        summary,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: DshPalette.of(context)
                                              .inkFaint,
                                          fontFamily: 'monospace',
                                          fontSize: DshTokens.of(context)
                                              .text
                                              .mono,
                                        ),
                                      ),
                                    ),
                                  ],
                                  ?afterSummary,
                                ],
                              ),
                            ),
                            if (trailing != null) ...[
                              const SizedBox(width: 8),
                              trailing!,
                            ],
                            const SizedBox(width: 6),
                            AnimatedRotation(
                              turns: expanded ? .25 : 0,
                              duration: _motionFor(context),
                              child: Icon(
                                Icons.chevron_right_rounded,
                                size: 17,
                                color: DshPalette.of(context).inkFaint,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // The menu is a sibling of the disclosure, never a descendant: one
            // tap can never both expand the section and open its actions.
            // Compact rows keep the menu's slot even without a menu, so every
            // chevron in a run of steps ends on the same vertical line.
            if (menu != null)
              menu!
            else if (compact)
              SizedBox(width: DshDisplayScope.minTargetOf(context)),
          ],
        ),
        AnimatedSize(
          duration: _motionFor(context),
          curve: DshTokens.of(context).motion.enter,
          alignment: Alignment.topLeft,
          child: !expanded
              ? const SizedBox.shrink()
              : compact
              ? body()
              : Padding(
                  padding: const EdgeInsets.fromLTRB(34, 0, 10, 12),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(color: accent.withValues(alpha: .24)),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 12),
                      child: body(),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

/// One labelled output field of a tool card.
///
/// Streaming rebuilds every visible card many times per second while its
/// output stays the same, and the field subtree (selectable text, sliced
/// inline scroller, selection containers) is several hundred elements. The
/// state therefore keeps the subtree it built and hands back the identical
/// widget until an input or an inherited dependency (theme, palette, text
/// scale) changes, which lets the framework skip the whole subtree.
class _TextOutput extends StatefulWidget {
  const _TextOutput({
    super.key,
    required this.id,
    required this.label,
    required this.text,
    required this.accent,
    this.monospace = true,
    this.compact = false,
    this.showCopy = true,
    this.compactMaxLines,
    this.inline = false,
    this.fullAction = true,
  });
  final String id;
  final String label;
  final String text;
  final Color accent;
  final bool monospace;
  final bool compact;

  /// Whether a truncated preview offers its own `查看完整内容` button. Off when
  /// the caller already places a full-output action below the field.
  final bool fullAction;

  /// Compact rows move every per-field action into one header menu, so the
  /// field itself renders text only.
  final bool showCopy;
  final int? compactMaxLines;
  final bool inline;

  bool _sameAs(_TextOutput other) =>
      id == other.id &&
      label == other.label &&
      accent == other.accent &&
      monospace == other.monospace &&
      compact == other.compact &&
      showCopy == other.showCopy &&
      compactMaxLines == other.compactMaxLines &&
      inline == other.inline &&
      fullAction == other.fullAction &&
      text == other.text;

  @override
  State<_TextOutput> createState() => _TextOutputState();
}

class _TextOutputState extends State<_TextOutput> {
  Widget? _built;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _built = null;
  }

  @override
  void didUpdateWidget(covariant _TextOutput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget._sameAs(oldWidget)) _built = null;
  }

  @override
  Widget build(BuildContext context) => _built ??= _buildField(context);

  Widget _buildField(BuildContext context) {
    final _TextOutput(
      :id,
      :label,
      :text,
      :accent,
      :monospace,
      :compact,
      :showCopy,
      :compactMaxLines,
      :inline,
      :fullAction,
    ) = widget;
    final source = compact && !monospace && !inline
        ? text.replaceAll(RegExp(r'\n{2,}'), '\n')
        : text;
    final preview = inline
        ? text
        : toolOutputPreview(
            source,
            maxLines: compact ? (compactMaxLines ?? (monospace ? 2 : 4)) : 60,
            maxCharacters: compact ? (monospace ? 240 : 280) : 1600,
          );
    final heading = Text(
      label,
      style: TextStyle(
        color: accent,
        fontSize: DshTokens.of(context).text.meta,
      ),
    );
    final body = RepaintBoundary(
      key: ValueKey('process-preview-boundary-' + id),
      child: inline
          ? ToolInlineOutput(id: id, text: text, monospace: monospace)
          : compact
          ? Text(
              preview,
              key: ValueKey('process-output-' + id),
              maxLines: compactMaxLines ?? (monospace ? 1 : 4),
              overflow: TextOverflow.ellipsis,
              style: (monospace ? _codeStyle(context) : _bodyStyle(context))
                  .copyWith(
                    fontSize: DshTokens.of(context).text.meta,
                    height: 1.3,
                  ),
            )
          : SelectableText(
              preview,
              key: ValueKey('process-output-' + id),
              style: (monospace ? _codeStyle(context) : _bodyStyle(context))
                  .copyWith(
                    fontSize: DshTokens.of(context).text.label,
                    height: null,
                  ),
            ),
    );
    final copy = showCopy
        ? _CopyAction(id: id, text: text, compact: compact)
        : null;
    return Padding(
      padding: EdgeInsets.only(bottom: compact ? 0 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (compact)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                heading,
                const SizedBox(width: 6),
                Expanded(child: body),
                ?copy,
              ],
            )
          else ...[
            Row(
              children: [
                Expanded(child: heading),
                ?copy,
              ],
            ),
            body,
          ],
          if (!compact && preview.length < text.length) ...[
            Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('预览已截断 · 完整内容仍可查看或复制', style: _bodyStyle(context)),
            ),
            // Truncation is the one case where the field keeps an inline
            // action: a reader who reached the cut needs the rest immediately,
            // not two taps into a menu.
            if (fullAction)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: ValueKey('process-full-' + id),
                  style: _actionStyle(context),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ToolFullOutputPage(
                        id: id,
                        title: '完整输出',
                        label: label,
                        text: text,
                        monospace: monospace,
                      ),
                    ),
                  ),
                  child: const Text('查看完整内容'),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class ToolInlineOutput extends StatefulWidget {
  const ToolInlineOutput({
    super.key,
    required this.id,
    required this.text,
    this.monospace = true,
    this.style,
  });

  final String id;
  final String text;
  final bool monospace;

  /// Merged over the default 12 pt text, e.g. to tint error output.
  final TextStyle? style;

  @override
  State<ToolInlineOutput> createState() => _ToolInlineOutputState();
}

class _ToolInlineOutputState extends State<ToolInlineOutput> {
  final _scroll = ScrollController(keepScrollOffset: false);
  late _TextSlices? _slices;

  _TextSlices? _index(String text) =>
      toolOutputPreview(text, maxLines: 12).length < text.length
      ? _TextSlices(text)
      : null;

  @override
  void initState() {
    super.initState();
    _slices = _index(widget.text);
  }

  @override
  void didUpdateWidget(covariant ToolInlineOutput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) _slices = _index(widget.text);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final slices = _slices;
    final style = (widget.monospace ? _codeStyle(context) : _bodyStyle(context))
        .copyWith(fontSize: DshTokens.of(context).text.meta, height: 1.3)
        .merge(widget.style);
    return ConstrainedBox(
      key: ValueKey('process-inline-scroll-' + widget.id),
      constraints: const BoxConstraints(maxHeight: 160),
      child: Scrollbar(
        controller: _scroll,
        child: SelectionArea(
          child: slices == null
              ? SingleChildScrollView(
                  controller: _scroll,
                  child: Text(
                    widget.text,
                    key: ValueKey('process-output-' + widget.id),
                    style: style,
                  ),
                )
              : ListView.builder(
                  controller: _scroll,
                  padding: EdgeInsets.zero,
                  itemCount: slices.ranges.length,
                  itemBuilder: (context, index) =>
                      Text(slices.at(index), style: style),
                ),
        ),
      ),
    );
  }
}

ButtonStyle _actionStyle(BuildContext context) => TextButton.styleFrom(
  minimumSize: DshDisplayScope.targetSize(context),
  padding: const EdgeInsets.symmetric(horizontal: 8),
  foregroundColor: DshPalette.of(context).inkSoft,
  textStyle: TextStyle(fontSize: DshTokens.of(context).text.meta),
);

/// Compact fields stay text-only; their actions live in the section header
/// menu. These helpers keep the menu entries one line each.
class _ProcessMenuEntry {
  const _ProcessMenuEntry({
    required this.value,
    required this.label,
    required this.onSelected,
  });

  final String value;
  final String label;
  final VoidCallback onSelected;
}

/// One row-aligned target carrying every per-field action of a compact section.
///
/// It sits beside the disclosure header, never inside it, so one tap can never
/// expand the section and open its menu at the same time.
class _ProcessMenu extends StatelessWidget {
  const _ProcessMenu({
    required this.id,
    required this.label,
    required this.entries,
  });

  final String id;
  final String label;
  final List<_ProcessMenuEntry> entries;

  @override
  Widget build(BuildContext context) {
    final size = DshDisplayScope.minTargetOf(context);
    // Nothing to offer still holds the slot, so the row's chevron stays in
    // line with its neighbours.
    if (entries.isEmpty) return SizedBox(width: size);
    return SizedBox(
      width: size,
      height: DshDisplayScope.executionRowHeightOf(context),
      child: PopupMenuButton<String>(
        key: ValueKey('process-menu-' + id),
        tooltip: label,
        padding: EdgeInsets.zero,
        position: PopupMenuPosition.under,
        color: DshPalette.of(context).surface,
        onSelected: (value) {
          for (final entry in entries) {
            if (entry.value == value) {
              entry.onSelected();
              return;
            }
          }
        },
        itemBuilder: (_) => [
          for (final entry in entries)
            PopupMenuItem<String>(
              value: entry.value,
              height: size,
              child: Text(
                entry.label,
                style: TextStyle(fontSize: DshTokens.of(context).text.label),
              ),
            ),
        ],
        icon: const Icon(Icons.more_horiz_rounded, size: 18),
      ),
    );
  }
}

Future<void> _copyText(BuildContext context, String text) async {
  var success = false;
  try {
    await Clipboard.setData(ClipboardData(text: text));
    success = true;
  } catch (_) {
    success = false;
  }
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.hideCurrentSnackBar();
  messenger?.showSnackBar(
    SnackBar(
      duration: const Duration(seconds: 1),
      content: Text(success ? '已复制' : '复制失败，请重试'),
    ),
  );
}

/// Everything a compact command can carry in one copy: the invocation, its
/// environment, the exit code and both streams.
String _commandDigest(CommandResult command, {String extraDetail = ''}) {
  final buffer = StringBuffer(r'$ ' + command.command);
  if (command.cwd.isNotEmpty) buffer.write('\ncwd: ' + command.cwd);
  if (command.exitCode != null) {
    buffer.write('\nexit: ' + command.exitCode.toString());
  }
  if (command.stdout.isNotEmpty) buffer.write('\n\n' + command.stdout);
  if (command.stderr.isNotEmpty)
    buffer.write('\n\n[stderr]\n' + command.stderr);
  if (extraDetail.isNotEmpty) buffer.write('\n\n[details]\n' + extraDetail);
  return buffer.toString();
}

/// Whether the compact preview hides part of [text], so the menu only offers
/// "full content" when there is something left to read.
bool _previewTruncated(
  String text, {
  int lines = 3,
  int accentLines = 0,
  int maxCharacters = 480,
}) {
  if (text.isEmpty) return false;
  final limit = lines + accentLines;
  var seen = 1;
  for (var i = 0; i < text.length; i++) {
    if (i >= maxCharacters) return true;
    if (text.codeUnitAt(i) == 10 && ++seen > limit) return true;
  }
  return false;
}

List<_ProcessMenuEntry> _executionReasoningActions(
  BuildContext context,
  String toolId,
  String text,
) => [
  if (text.isNotEmpty) ...[
    _ProcessMenuEntry(
      value: 'copy-execution-reasoning',
      label: '复制思考过程',
      onSelected: () => _copyText(context, text),
    ),
    _ProcessMenuEntry(
      value: 'full-execution-reasoning',
      label: '查看完整思考过程',
      onSelected: () => _openFullOutput(
        context,
        id: toolId + '-execution-reasoning',
        label: '思考过程',
        text: text,
        monospace: false,
      ),
    ),
  ],
];

class ToolRunDetailsMenu extends StatelessWidget {
  const ToolRunDetailsMenu({
    super.key,
    required this.tool,
    required this.executionReasoning,
  });

  final ToolRun tool;
  final String executionReasoning;

  @override
  Widget build(BuildContext context) => _ProcessMenu(
    id: tool.id + '-details',
    label: '工具详情操作',
    entries: [
      if (tool.detail.isNotEmpty) ...[
        _ProcessMenuEntry(
          value: 'copy-output',
          label: '复制输出',
          onSelected: () => _copyText(context, tool.detail),
        ),
        _ProcessMenuEntry(
          value: 'full-output',
          label: '查看完整输出',
          onSelected: () => _openFullOutput(
            context,
            id: 'detail-' + tool.id,
            label: tool.name,
            text: tool.detail,
            monospace: false,
          ),
        ),
      ],
      ..._executionReasoningActions(context, tool.id, executionReasoning),
    ],
  );
}

/// Body of an output step: the content's plan and resources, then the output,
/// then the turn's reasoning for this step. Compact rows keep the output in a
/// bounded inline scroller and put its actions in the header menu; the full
/// card shows a preview with a `查看完整输出` action under it.
class _OutputFields extends StatelessWidget {
  const _OutputFields({
    required this.tool,
    required this.compact,
    required this.showPlan,
    required this.executionReasoning,
  });

  final ToolRun tool;
  final bool compact;
  final bool showPlan;
  final String executionReasoning;

  @override
  Widget build(BuildContext context) {
    final content = tool.content;
    final detail = tool.detail;
    // Structured data and logs read like a terminal; a one-line answer
    // (a forecast, an error sentence) keeps the reading font.
    final machine = readsAsMachineOutput(detail);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (content != null)
          ToolContentView(
            content: content,
            showPlan: showPlan,
            showAgents: false,
            onOpenResource: HostBridge.openResource,
          ),
        if (detail.isNotEmpty && compact)
          ToolInlineOutput(
            id: tool.id + '-detail',
            text: detail,
            monospace: machine,
          )
        else if (detail.isNotEmpty) ...[
          _TextOutput(
            id: tool.id + '-detail',
            label: 'output',
            text: detail,
            accent: DshPalette.of(context).terminal,
            monospace: machine,
            fullAction: false,
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: ValueKey('process-full-' + tool.id + '-detail'),
              style: _actionStyle(context),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ToolFullOutputPage(
                    id: 'detail-' + tool.id,
                    title: tool.name,
                    text: detail,
                    monospace: machine,
                  ),
                ),
              ),
              child: const Text('查看完整输出'),
            ),
          ),
        ],
        if (executionReasoning.isNotEmpty)
          ToolExecutionReasoningDetail(
            id: tool.id + '-execution-reasoning',
            text: executionReasoning,
            compact: compact,
          ),
        if (detail.isEmpty && content == null && executionReasoning.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: compact ? 4 : 8),
            child: Text(
              tool.status == ToolStatus.running ? '等待结果…' : '没有附加输出',
              style: _bodyStyle(context),
            ),
          ),
      ],
    );
  }
}

class ToolExecutionReasoningDetail extends StatelessWidget {
  const ToolExecutionReasoningDetail({
    super.key,
    required this.id,
    required this.text,
    this.compact = false,
  });

  final String id;
  final String text;
  final bool compact;

  @override
  Widget build(BuildContext context) => _TextOutput(
    id: id,
    label: '思考过程',
    text: text,
    accent: DshPalette.of(context).thought,
    monospace: false,
    compact: compact,
    compactMaxLines: 3,
    showCopy: !compact,
  );
}

class _ProjectedToolFields extends StatelessWidget {
  const _ProjectedToolFields({
    required this.tool,
    required this.source,
    this.command,
  });

  final ToolRun tool;
  final String source;
  final CommandResult? command;

  @override
  Widget build(BuildContext context) {
    final fields = _projectedFields(source, tool.detail, command);
    final detail = tool.detail;
    if (detail.isNotEmpty &&
        !fields.any((field) => field.label == '结果' || field.label == '错误') &&
        !(command != null && _shownInConsole(detail, command!))) {
      fields.add((label: '结果', text: detail));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, field) in fields.indexed)
          _TextOutput(
            id: '${tool.id}-projected-$index',
            label: field.label,
            text: field.text,
            accent: field.label == '错误'
                ? DshPalette.of(context).bad
                : DshPalette.of(context).terminal,
            monospace: field.label == '参数' || field.label == '元数据',
            compact: true,
            inline: true,
            showCopy: false,
          ),
      ],
    );
  }
}

typedef _ProjectedField = ({String label, String text});

List<_ProjectedField> _projectedFields(
  String source,
  String resultText,
  CommandResult? command,
) {
  final headings = <RegExpMatch>[];
  var resultEnd = 0;
  for (final heading in _projectedFieldHeading.allMatches(source)) {
    if (heading.start < resultEnd) continue;
    headings.add(heading);
    // Journal results can themselves contain a line that looks like a heading.
    if (heading.group(1) == '结果' &&
        resultText.isNotEmpty &&
        source.startsWith(resultText, heading.end)) {
      resultEnd = heading.end + resultText.length;
    }
  }
  final fields = <_ProjectedField>[];
  for (var index = 0; index < headings.length; index++) {
    final match = headings[index];
    final label = match.group(1)!;
    final end = index + 1 < headings.length
        ? headings[index + 1].start
        : source.length;
    var text = source.substring(match.end, end);
    if (command != null) {
      if (label == '结果' && _shownInConsole(text, command)) continue;
      if (label == '参数' || label == '元数据') {
        text = _withoutRepeatedCommandFields(text, label, command);
      }
      if (label == '参数') {
        // The model's note on what the command is for reads as words.
        final (description, rest) = _takeDescription(text);
        if (description.isNotEmpty) {
          fields.add((label: '说明', text: description));
        }
        text = rest;
      }
    }
    if (text.isNotEmpty) fields.add((label: label, text: text));
  }
  return fields;
}

/// Whether a result text is what the console already shows: the output
/// itself, or the rendered Chat text the console's fields were read from.
bool _shownInConsole(String text, CommandResult command) {
  if (text == command.stdout || text == command.stderr) return true;
  final read = CommandResult.fromDsh(command: '', text: text);
  return read.stdout == command.stdout &&
      read.stderr == command.stderr &&
      read.exitCode == command.exitCode;
}

/// Splits a text `description` out of JSON arguments: the description and the
/// arguments left without it (empty when nothing is left). Anything that is
/// not a JSON object with a text description comes back unchanged.
(String, String) _takeDescription(String text) {
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    return ('', text);
  }
  if (decoded is! Map<String, dynamic>) return ('', text);
  final description = decoded['description'];
  if (description is! String || description.trim().isEmpty) return ('', text);
  final rest = Map.of(decoded)..remove('description');
  return (description.trim(), rest.isEmpty ? '' : jsonEncode(rest));
}

String _withoutRepeatedCommandFields(
  String text,
  String label,
  CommandResult command,
) {
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    return text;
  }
  if (decoded is! Map<String, dynamic>) return text;
  final repeated = label == '参数'
      ? {
          'command': command.command,
          if (command.cwd.isNotEmpty) ...{
            'cwd': command.cwd,
            'workdir': command.cwd,
          },
        }
      : {
          'stdout': command.stdout,
          'stderr': command.stderr,
          'exitCode': command.exitCode,
          if (command.cwd.isNotEmpty) 'cwd': command.cwd,
        };
  final arguments = Map.of(decoded)
    ..removeWhere(
      (key, value) => repeated.containsKey(key) && repeated[key] == value,
    );
  if (arguments.length == decoded.length) return text;
  return arguments.isEmpty ? '' : jsonEncode(arguments);
}

void _openFullOutput(
  BuildContext context, {
  required String id,
  required String label,
  required String text,
  bool monospace = true,
  bool compact = true,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => ToolFullOutputPage(
      id: id,
      title: '完整输出',
      label: label,
      text: text,
      monospace: monospace,
      compact: compact,
    ),
  ),
);

void _openCommandFullOutput(
  BuildContext context, {
  required ToolRun tool,
  required CommandResult command,
  String executionReasoning = '',
}) {
  final reasoning = tool.content?.reasoning ?? '';
  final digest = _commandDigest(command);
  final fullText = [
    digest,
    if (reasoning.isNotEmpty) '\n\n[参数与结果]\n' + reasoning,
    _extraCommandResult(tool, command),
    if (executionReasoning.isNotEmpty) '\n\n[思考过程]\n' + executionReasoning,
  ].join();
  _openFullOutput(
    context,
    id: tool.id + '-command-full',
    label: tool.name,
    text: fullText,
  );
}

String _extraCommandResult(ToolRun tool, CommandResult command) {
  final detail = tool.detail;
  if (detail.isEmpty ||
      detail == command.stdout ||
      detail == command.stderr ||
      (tool.content?.reasoning.contains(detail) ?? false)) {
    return '';
  }
  return '\n\n[结果]\n' + detail;
}

/// Compact command body: every field is a "label + value" pair read in place.
///
/// The header menu shares one touch target for copy and full-content actions.
class _CompactCommandFields extends StatelessWidget {
  const _CompactCommandFields({
    required this.tool,
    required this.command,
    this.reasoning,
    this.executionReasoning = '',
    this.structuredDetail,
  });

  final ToolRun tool;
  final CommandResult command;
  final String? reasoning;
  final String executionReasoning;
  final String? structuredDetail;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Why the command ran reads before what it printed.
        if (executionReasoning.isNotEmpty) ...[
          ToolExecutionReasoningDetail(
            id: tool.id + '-execution-reasoning',
            text: executionReasoning,
            compact: true,
          ),
          const SizedBox(height: 4),
        ],
        if (reasoning?.isNotEmpty == true) ...[
          _TextOutput(
            id: tool.id + '-reasoning',
            label: '思考',
            compact: true,
            compactMaxLines: 1,
            text: reasoning!,
            accent: palette.thought,
            monospace: false,
            showCopy: false,
          ),
          const SizedBox(height: 4),
        ],
        _CommandConsole(tool: tool, command: command),
        if (structuredDetail != null || tool.detail.isNotEmpty)
          _ProjectedToolFields(
            tool: tool,
            source: structuredDetail ?? '',
            command: command,
          ),
      ],
    );
  }
}

/// A command shown the way a terminal shows it: where it ran, the prompt and
/// the invocation, then what it printed, with error output marked apart.
class _CommandConsole extends StatelessWidget {
  const _CommandConsole({required this.tool, required this.command});

  final ToolRun tool;
  final CommandResult command;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final hasOutput = command.stdout.isNotEmpty || command.stderr.isNotEmpty;
    final mono = TextStyle(
      fontFamily: 'monospace',
      fontSize: DshTokens.of(context).text.mono,
      height: 1.3,
    );
    return DecoratedBox(
      key: ValueKey('command-console-' + tool.id),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          palette.ink.withValues(alpha: .035),
          palette.surface,
        ),
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
        border: Border.all(color: palette.line.withValues(alpha: .7)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (command.cwd.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Row(
                  children: [
                    Icon(
                      Icons.folder_outlined,
                      size: 12,
                      color: palette.inkFaint,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: _TailText(
                        command.cwd,
                        textKey: ValueKey('process-output-' + tool.id + '-cwd'),
                        style: mono.copyWith(color: palette.inkFaint),
                      ),
                    ),
                  ],
                ),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  r'$',
                  style: mono.copyWith(
                    color: palette.terminal,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: RepaintBoundary(
                    key: ValueKey(
                      'process-preview-boundary-' + tool.id + '-command',
                    ),
                    child: ToolInlineOutput(
                      id: tool.id + '-command',
                      text: command.command,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ],
            ),
            if (hasOutput)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Container(
                  height: 1,
                  color: palette.line.withValues(alpha: .6),
                ),
              ),
            if (command.stdout.isNotEmpty)
              KeyedSubtree(
                key: ValueKey('process-output-section-' + tool.id + '-stdout'),
                child: RepaintBoundary(
                  key: ValueKey(
                    'process-preview-boundary-' + tool.id + '-stdout',
                  ),
                  child: ToolInlineOutput(
                    id: tool.id + '-stdout',
                    text: command.stdout,
                    style: TextStyle(color: palette.inkSoft),
                  ),
                ),
              ),
            if (command.stderr.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(
                  top: command.stdout.isNotEmpty ? 6 : 0,
                ),
                child: DecoratedBox(
                  key: ValueKey(
                    'process-output-section-' + tool.id + '-stderr',
                  ),
                  decoration: BoxDecoration(
                    color: palette.bad.withValues(alpha: .07),
                    border: Border(
                      left: BorderSide(color: palette.bad, width: 2),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 3, 4, 3),
                    child: RepaintBoundary(
                      key: ValueKey(
                        'process-preview-boundary-' + tool.id + '-stderr',
                      ),
                      child: ToolInlineOutput(
                        id: tool.id + '-stderr',
                        text: command.stderr,
                        style: TextStyle(color: palette.bad),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One line that gives way at the start: a path keeps its last folders, which
/// name the workspace, and drops the head behind "…". Screen readers get the
/// whole text.
class _TailText extends StatelessWidget {
  const _TailText(this.text, {required this.textKey, required this.style});

  final String text;
  final Key textKey;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scaler = MediaQuery.textScalerOf(context);
      final direction = Directionality.of(context);
      // Measure with what the line is drawn with: the inherited text style
      // and the system bold setting, not [style] alone.
      var drawn = DefaultTextStyle.of(context).style.merge(style);
      if (MediaQuery.boldTextOf(context)) {
        drawn = drawn.merge(const TextStyle(fontWeight: FontWeight.bold));
      }
      bool fits(String value) {
        final painter = TextPainter(
          text: TextSpan(text: value, style: drawn),
          textDirection: direction,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final width = painter.width;
        painter.dispose();
        return width <= constraints.maxWidth;
      }

      var shown = text;
      if (constraints.hasBoundedWidth && !fits(text)) {
        // The longest tail that still fits after the ellipsis.
        var low = 0;
        var high = text.length;
        while (low < high) {
          final keep = (low + high + 1) ~/ 2;
          if (fits('…' + text.substring(text.length - keep))) {
            low = keep;
          } else {
            high = keep - 1;
          }
        }
        shown = '…' + text.substring(text.length - low);
      }
      return Semantics(
        label: text,
        excludeSemantics: true,
        child: Text(
          shown,
          key: textKey,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.clip,
          style: style,
        ),
      );
    },
  );
}

/// The exit code as a small tinted mark: green for 0, red otherwise.
class _ExitCodeBadge extends StatelessWidget {
  const _ExitCodeBadge({required this.code});

  final int code;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final tone = code == 0 ? palette.good : palette.bad;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tone.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.xs),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        child: Text(
          '退出码 ' + code.toString(),
          style: TextStyle(
            color: tone,
            fontSize: DshTokens.of(context).text.meta,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _CopyAction extends StatefulWidget {
  const _CopyAction({
    required this.id,
    required this.text,
    this.label = '复制全部',
    this.compact = false,
  });
  final String id;
  final String text;
  final String label;
  final bool compact;

  @override
  State<_CopyAction> createState() => _CopyActionState();
}

class _CopyActionState extends State<_CopyAction> {
  bool _busy = false;
  int _generation = 0;

  @override
  void didUpdateWidget(covariant _CopyAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.text != widget.text) {
      _generation++;
      _busy = false;
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  Future<void> _copy() async {
    final generation = ++_generation;
    setState(() => _busy = true);
    var success = false;
    try {
      await Clipboard.setData(ClipboardData(text: widget.text));
      success = true;
    } catch (_) {
      success = false;
    }
    if (!mounted || generation != _generation) return;
    setState(() => _busy = false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 1),
        content: Text(success ? '已复制完整内容' : '复制失败，请重试'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.compact) {
      return IconButton(
        key: ValueKey('process-copy-' + widget.id),
        tooltip: widget.label,
        constraints: BoxConstraints.tight(DshDisplayScope.targetSize(context)),
        visualDensity: VisualDensity.standard,
        padding: EdgeInsets.zero,
        onPressed: _busy ? null : _copy,
        icon: const Icon(Icons.copy_outlined, size: 16),
      );
    }
    return TextButton.icon(
      key: ValueKey('process-copy-' + widget.id),
      style: _actionStyle(context),
      onPressed: _busy ? null : _copy,
      icon: const Icon(Icons.copy_outlined, size: 15),
      label: Text(widget.label),
    );
  }
}

/// Limits layout work only; callers retain the untouched source for full access.
String toolOutputPreview(
  String text, {
  int maxLines = 60,
  int maxCharacters = 1600,
}) {
  var end = text.length < maxCharacters ? text.length : maxCharacters;
  var lines = 1;
  for (var i = 0; i < end; i++) {
    if (text.codeUnitAt(i) == 10 && ++lines > maxLines) {
      end = i;
      break;
    }
  }
  return text.substring(0, _safeEnd(text, end));
}

int _safeEnd(String text, int end) {
  if (end > 0 && end < text.length) {
    final unit = text.codeUnitAt(end - 1);
    if (unit >= 0xD800 && unit <= 0xDBFF) return end - 1;
  }
  return end;
}

/// Indexes logical lines and bounds a single very long line to small widgets.
class _TextSlices {
  _TextSlices(this.text) {
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 10 || i - start + 1 >= 1200) {
        final newline = text.codeUnitAt(i) == 10;
        final end = newline ? i : _safeEnd(text, i + 1);
        ranges.add((start, end));
        start = newline ? i + 1 : end;
        i = start - 1;
      }
    }
    if (start < text.length) ranges.add((start, text.length));
  }
  final String text;
  final List<(int, int)> ranges = [];
  String at(int index) => text.substring(ranges[index].$1, ranges[index].$2);
}

class ToolFullOutputPage extends StatefulWidget {
  const ToolFullOutputPage({
    super.key,
    required this.id,
    required this.title,
    required this.text,
    this.label = '',
    this.monospace = true,
    this.compact = false,
  });
  final String id;
  final String title;
  final String label;
  final String text;
  final bool monospace;
  final bool compact;

  @override
  State<ToolFullOutputPage> createState() => _ToolFullOutputPageState();
}

class _ToolFullOutputPageState extends State<ToolFullOutputPage> {
  late final _slices = _TextSlices(widget.text);
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.title,
        style: TextStyle(fontSize: DshTokens.of(context).text.cardTitle),
      ),
      actions: [_CopyAction(id: 'full-' + widget.id, text: widget.text)],
    ),
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.label.isNotEmpty)
          Padding(
            padding: widget.compact
                ? const EdgeInsets.fromLTRB(12, 4, 12, 4)
                : const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Text(widget.label, style: _bodyStyle(context)),
          ),
        Expanded(
          child: Scrollbar(
            controller: _scroll,
            child: SelectionArea(
              child: ListView.builder(
                key: ValueKey('process-full-list-' + widget.id),
                controller: _scroll,
                padding: widget.compact
                    ? const EdgeInsets.fromLTRB(12, 4, 12, 12)
                    : const EdgeInsets.fromLTRB(16, 0, 16, 24),
                itemCount: _slices.ranges.length,
                itemBuilder: (context, index) => Text(
                  _slices.at(index),
                  key: ValueKey(
                    'process-full-line-' + widget.id + '-' + index.toString(),
                  ),
                  style:
                      (widget.monospace
                              ? _codeStyle(context)
                              : _bodyStyle(context))
                          .copyWith(
                            fontSize: widget.compact ? 12 : null,
                            height: widget.compact ? 1.3 : null,
                          ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class _EditSection extends StatefulWidget {
  const _EditSection({
    super.key,
    required this.id,
    required this.headerKey,
    required this.edit,
    required this.expanded,
    required this.onToggle,
    this.compact = false,
    this.live = false,
  });
  final String id;
  final Key headerKey;
  final CodeEdit edit;
  final bool expanded;
  final VoidCallback onToggle;
  final bool compact;

  /// Whether the edit arrived while its tool ran; only then do the line
  /// counts roll up.
  final bool live;

  @override
  State<_EditSection> createState() => _EditSectionState();
}

class _EditSectionState extends State<_EditSection> {
  _DiffDocument? _document;

  @override
  void didUpdateWidget(covariant _EditSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.edit;
    final current = widget.edit;
    if (previous.before != current.before ||
        previous.after != current.after ||
        previous.unifiedDiff != current.unifiedDiff) {
      _document = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final edit = widget.edit;
    final hasSource =
        edit.unifiedDiff.isNotEmpty ||
        edit.before.isNotEmpty ||
        edit.after.isNotEmpty;
    final document = hasSource ? (_document ??= _DiffDocument(edit)) : null;
    return _ProcessSection(
      headerKey: widget.headerKey,
      label: edit.path,
      compact: widget.compact,
      icon: Icons.code_rounded,
      accent: DshPalette.of(context).edit,
      expanded: widget.expanded,
      onToggle: widget.onToggle,
      trailing: document == null
          ? null
          : Row(
              key: ValueKey('edit-stat-' + widget.id),
              mainAxisSize: MainAxisSize.min,
              children: [
                CountUpText(
                  value: document.added,
                  prefix: '+',
                  animate: widget.live,
                  style: TextStyle(
                    color: DshPalette.of(context).good,
                    fontSize: DshTokens.of(context).text.meta,
                  ),
                ),
                const SizedBox(width: 6),
                CountUpText(
                  value: document.removed,
                  prefix: '-',
                  animate: widget.live,
                  style: TextStyle(
                    color: DshPalette.of(context).bad,
                    fontSize: DshTokens.of(context).text.meta,
                  ),
                ),
              ],
            ),
      body: () {
        if (document == null) return Text('尚无改动内容', style: _bodyStyle(context));
        final preview = document.preview;
        final truncated =
            preview.length < document.lines.length ||
            (preview.isNotEmpty &&
                preview.last.text != document.lines[preview.length - 1].text);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (edit.language.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(edit.language, style: _bodyStyle(context)),
              ),
            RepaintBoundary(
              key: ValueKey('process-diff-preview-boundary-' + widget.id),
              child: SelectionArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final line in preview)
                      _DiffRow(line: line, compact: widget.compact),
                  ],
                ),
              ),
            ),
            if (truncated) ...[
              Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  '差异预览已截断 · 完整改动仍可查看或复制',
                  style: _bodyStyle(context),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: ValueKey('process-full-diff-' + widget.id),
                  style: _actionStyle(context),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => _FullDiffPage(
                        id: widget.id,
                        edit: edit,
                        document: document,
                      ),
                    ),
                  ),
                  child: const Text('查看完整改动'),
                ),
              ),
            ],
            Wrap(
              spacing: 4,
              children: [
                if (edit.unifiedDiff.isNotEmpty)
                  _CopyAction(
                    id: widget.id + '-diff',
                    text: edit.unifiedDiff,
                    label: '复制 Diff',
                  ),
                if (edit.before.isNotEmpty || edit.after.isNotEmpty) ...[
                  _CopyAction(
                    id: widget.id + '-before',
                    text: edit.before,
                    label: '复制修改前',
                  ),
                  _CopyAction(
                    id: widget.id + '-after',
                    text: edit.after,
                    label: '复制修改后',
                  ),
                ],
              ],
            ),
          ],
        );
      },
    );
  }
}

class _DiffLine {
  const _DiffLine(this.text, this.kind, {this.oldLine, this.newLine});
  final String text;
  // -1 removal, 1 addition, 0 context, 2 metadata.
  final int kind;
  final int? oldLine;
  final int? newLine;
}

class _DiffDocument {
  _DiffDocument(CodeEdit edit) {
    if (edit.unifiedDiff.isNotEmpty) {
      var oldLine = 1;
      var newLine = 1;
      var inHunk = false;
      final hunk = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');
      for (final raw in _sourceLines(edit.unifiedDiff)) {
        final match = hunk.firstMatch(raw);
        if (match != null) {
          oldLine = int.parse(match.group(1)!);
          newLine = int.parse(match.group(2)!);
          inHunk = true;
          _append(raw, 2);
        } else if (raw.startsWith('diff ') ||
            raw.startsWith('index ') ||
            raw.startsWith('new file ') ||
            raw.startsWith('deleted file ') ||
            raw.startsWith('rename ') ||
            raw.startsWith('similarity ')) {
          inHunk = false;
          _append(raw, 2);
        } else if (!inHunk &&
            (raw.startsWith('--- ') || raw.startsWith('+++ '))) {
          _append(raw, 2);
        } else if (raw.startsWith('+')) {
          added++;
          _append(raw.substring(1), 1, newLine: newLine++);
        } else if (raw.startsWith('-')) {
          removed++;
          _append(raw.substring(1), -1, oldLine: oldLine++);
        } else if (raw.startsWith(' ')) {
          _append(raw.substring(1), 0, oldLine: oldLine++, newLine: newLine++);
        } else {
          _append(raw, 2);
        }
      }
    } else {
      final before = _sourceLines(edit.before);
      final after = _sourceLines(edit.after);
      var prefix = 0;
      while (prefix < before.length &&
          prefix < after.length &&
          before[prefix] == after[prefix]) {
        prefix++;
      }
      var oldEnd = before.length;
      var newEnd = after.length;
      while (oldEnd > prefix &&
          newEnd > prefix &&
          before[oldEnd - 1] == after[newEnd - 1]) {
        oldEnd--;
        newEnd--;
      }
      for (var i = 0; i < prefix; i++)
        _append(before[i], 0, oldLine: i + 1, newLine: i + 1);
      for (var i = prefix; i < oldEnd; i++) {
        removed++;
        _append(before[i], -1, oldLine: i + 1);
      }
      for (var i = prefix; i < newEnd; i++) {
        added++;
        _append(after[i], 1, newLine: i + 1);
      }
      for (var i = oldEnd; i < before.length; i++) {
        _append(before[i], 0, oldLine: i + 1, newLine: newEnd + i - oldEnd + 1);
      }
      if (edit.before != edit.after && added == 0 && removed == 0) {
        _append('行结束符已变更；复制可保留原始内容', 2);
      }
    }
  }

  final List<_DiffLine> lines = [];
  var added = 0;
  var removed = 0;

  void _append(String text, int kind, {int? oldLine, int? newLine}) {
    if (text.isEmpty) {
      lines.add(_DiffLine('', kind, oldLine: oldLine, newLine: newLine));
      return;
    }
    final slices = _TextSlices(text);
    for (var i = 0; i < slices.ranges.length; i++) {
      lines.add(
        _DiffLine(
          slices.at(i),
          kind,
          oldLine: i == 0 ? oldLine : null,
          newLine: i == 0 ? newLine : null,
        ),
      );
    }
  }

  List<_DiffLine> get preview {
    final result = <_DiffLine>[];
    var length = 0;
    for (final line in lines) {
      if (result.length >= 60 || length >= 1600) break;
      final available = 1600 - length;
      if (line.text.length > available) {
        result.add(
          _DiffLine(
            line.text.substring(0, _safeEnd(line.text, available)),
            line.kind,
            oldLine: line.oldLine,
            newLine: line.newLine,
          ),
        );
        break;
      }
      result.add(line);
      length += line.text.length + 1;
    }
    return result;
  }
}

List<String> _sourceLines(String text) {
  if (text.isEmpty) return const [];
  final lines = text.split('\n');
  if (lines.last.isEmpty) lines.removeLast();
  return [
    for (final line in lines)
      line.endsWith('\r') ? line.substring(0, line.length - 1) : line,
  ];
}

class _DiffRow extends StatelessWidget {
  const _DiffRow({super.key, required this.line, this.compact = false});
  final _DiffLine line;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final color = line.kind == 1
        ? DshPalette.of(context).good
        : line.kind == -1
        ? DshPalette.of(context).bad
        : line.kind == 2
        ? DshPalette.of(context).terminal
        : DshPalette.of(context).inkSoft;
    return ColoredBox(
      color: line.kind == 1 || line.kind == -1
          ? color.withValues(alpha: .065)
          : Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 34,
              child: Text(
                line.oldLine?.toString() ?? '',
                textAlign: TextAlign.right,
                style: _codeStyle(context).copyWith(
                  color: DshPalette.of(context).inkFaint,
                  fontSize: compact ? 12 : 12.5,
                ),
              ),
            ),
            const SizedBox(width: 4),
            SizedBox(
              width: 34,
              child: Text(
                line.newLine?.toString() ?? '',
                textAlign: TextAlign.right,
                style: _codeStyle(context).copyWith(
                  color: DshPalette.of(context).inkFaint,
                  fontSize: compact ? 12 : 12.5,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                (line.kind == 1
                        ? '+ '
                        : line.kind == -1
                        ? '- '
                        : '') +
                    line.text,
                style: _codeStyle(context)
                    .copyWith(color: color, fontSize: compact ? 12 : null),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FullDiffPage extends StatefulWidget {
  const _FullDiffPage({
    required this.id,
    required this.edit,
    required this.document,
  });
  final String id;
  final CodeEdit edit;
  final _DiffDocument document;

  @override
  State<_FullDiffPage> createState() => _FullDiffPageState();
}

class _FullDiffPageState extends State<_FullDiffPage> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        '完整改动',
        style: TextStyle(fontSize: DshTokens.of(context).text.cardTitle),
      ),
    ),
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: SelectableText(widget.edit.path, style: _bodyStyle(context)),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Wrap(
            children: [
              if (widget.edit.unifiedDiff.isNotEmpty)
                _CopyAction(
                  id: 'full-' + widget.id + '-diff',
                  text: widget.edit.unifiedDiff,
                  label: '复制 Diff',
                ),
              if (widget.edit.before.isNotEmpty ||
                  widget.edit.after.isNotEmpty) ...[
                _CopyAction(
                  id: 'full-' + widget.id + '-before',
                  text: widget.edit.before,
                  label: '复制修改前',
                ),
                _CopyAction(
                  id: 'full-' + widget.id + '-after',
                  text: widget.edit.after,
                  label: '复制修改后',
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: Scrollbar(
            controller: _scroll,
            child: SelectionArea(
              child: ListView.builder(
                key: ValueKey('process-full-diff-list-' + widget.id),
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                itemCount: widget.document.lines.length,
                itemBuilder: (context, index) => _DiffRow(
                  key: ValueKey(
                    'process-full-diff-line-' +
                        widget.id +
                        '-' +
                        index.toString(),
                  ),
                  line: widget.document.lines[index],
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
