import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide StepState;

import '../model/session_tools.dart';
import '../model/tool_content.dart';
import '../state/chat_controller.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';
import 'design/dsh_transitions.dart';
import 'header_popups.dart';
import 'sheet_chrome.dart';
import '../theme/dsh_tokens.dart';

/// The plan the AI is following now: the steps of its latest `todo/write`.
/// Empty when it has written none this turn.
List<PlanStep> currentPlan(ChatController controller) {
  for (final tool in controller.state.tools.reversed) {
    final steps = tool.content?.steps ?? const <PlanStep>[];
    if (steps.isNotEmpty) return steps;
  }
  return const [];
}

/// "2/5": finished steps over all steps.
String planProgress(List<PlanStep> steps) =>
    '${steps.where((s) => s.status == StepState.completed).length}/${steps.length}';

/// The card face for a plan.
String planCardLabel(List<PlanStep> steps) {
  final done = steps.every((s) => s.status == StepState.completed);
  return done ? '计划完成 ${planProgress(steps)}' : '计划 ${planProgress(steps)}';
}

/// The content of every header card panel: a panel title over the body. The
/// glass itself comes from the floating panel it opens in.
class _PanelBox extends StatelessWidget {
  const _PanelBox({
    required super.key,
    required this.title,
    this.trailing,
    required this.child,
  });

  final String title;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = DshTokens.of(context);
    final palette = DshPalette.of(context);
    return SingleChildScrollView(
      padding: EdgeInsets.all(t.space.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: t.text.panelTitle,
                    fontWeight: t.text.strong,
                    color: palette.ink,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          SizedBox(height: t.space.s12),
          child,
        ],
      ),
    );
  }
}

/// Brings a row in on the token stagger, each later row a little later, so a
/// list reads top to bottom as it opens. Paint only.
class _RiseIn extends StatelessWidget {
  const _RiseIn({required this.order, required this.child});

  final int order;
  final Widget child;

  @override
  Widget build(BuildContext context) => DshEnter(
    delay: DshTokens.of(context).motion.staggerDelay(order),
    child: child,
  );
}

// ───────────────────────────── Plan ─────────────────────────────

/// The AI's current plan: how many steps, how many are done, and each step's
/// state. Follows the conversation live while open.
Future<void> showPlanPanel(
  BuildContext context, {
  required Rect anchor,
  required ChatController controller,
}) => showUnderHeader<void>(
  context,
  anchor: anchor,
  builder: (context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => PlanPanel(steps: currentPlan(controller)),
  ),
);

class PlanPanel extends StatelessWidget {
  const PlanPanel({super.key, required this.steps});

  final List<PlanStep> steps;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final done = steps.where((s) => s.status == StepState.completed).length;
    final total = steps.length;
    final finished = total > 0 && done == total;
    final color = finished ? palette.good : palette.sendBlue;
    return _PanelBox(
      key: const ValueKey('plan-panel'),
      title: '任务计划',
      trailing: total == 0
          ? null
          : StatusPill(
              key: const ValueKey('plan-count'),
              label: finished ? '全部完成' : '共 $total 步 · 已完成 $done 步',
              color: color,
            ),
      child: total == 0
          ? Text(
              'AI 当前没有制定计划。',
              style: TextStyle(
                fontSize: DshTokens.of(context).text.label,
                color: palette.inkSoft,
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(
                    DshTokens.of(context).radius.pill,
                  ),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: done / total),
                    duration: DshTokens.of(context).motion.slow,
                    curve: DshTokens.of(context).motion.enter,
                    builder: (context, value, _) => LinearProgressIndicator(
                      key: const ValueKey('plan-progress'),
                      value: value,
                      minHeight: 6,
                      color: color,
                      backgroundColor: palette.line,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                for (final (i, step) in steps.indexed)
                  _RiseIn(
                    order: i,
                    child: _PlanRow(index: i + 1, step: step),
                  ),
              ],
            ),
    );
  }
}

class _PlanRow extends StatelessWidget {
  const _PlanRow({required this.index, required this.step});

  final int index;
  final PlanStep step;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final (label, color) = switch (step.status) {
      StepState.completed => ('已完成', palette.good),
      StepState.running => ('进行中', palette.sendBlue),
      StepState.failed => ('失败', palette.bad),
      StepState.cancelled => ('已取消', palette.inkFaint),
      StepState.pending => ('待办', palette.inkFaint),
    };
    final settled = step.status == StepState.completed;
    return Padding(
      key: ValueKey('plan-step-$index'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 22,
            child: Text(
              '$index',
              style: TextStyle(
                fontSize: DshTokens.of(context).text.label,
                color: palette.inkFaint,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          Expanded(
            child: Text(
              step.title,
              style: TextStyle(
                fontSize: DshTokens.of(context).text.label,
                height: 1.4,
                color: settled ? palette.inkSoft : palette.ink,
              ),
            ),
          ),
          const SizedBox(width: 8),
          StatusPill(label: label, color: color),
        ],
      ),
    );
  }
}

// ────────────────────────── Compaction ──────────────────────────

/// Asks the engine to fold older history into a summary now (`/compact`).
Future<void> showCompactPanel(
  BuildContext context, {
  required Rect anchor,
  required ChatController controller,
  required ContextCompactionTransport transport,
}) => showUnderHeader<void>(
  context,
  anchor: anchor,
  builder: (context) =>
      CompactPanel(controller: controller, transport: transport),
);

class CompactPanel extends StatefulWidget {
  const CompactPanel({
    super.key,
    required this.controller,
    required this.transport,
  });

  final ChatController controller;
  final ContextCompactionTransport transport;

  @override
  State<CompactPanel> createState() => _CompactPanelState();
}

class _CompactPanelState extends State<CompactPanel> {
  bool _running = false;
  CompactionResult? _result;

  Future<void> _compact() async {
    setState(() {
      _running = true;
      _result = null;
    });
    CompactionResult result;
    try {
      result = await widget.transport.compactContext();
    } on Object catch (error) {
      result = CompactionResult(ok: false, message: '压缩请求没有完成：$error');
    }
    if (!mounted) return;
    setState(() {
      _running = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final busy = widget.controller.isBusy;
        final result = _result;
        final Widget status;
        if (_running) {
          status = Row(
            key: const ValueKey('compact-running'),
            children: [
              SizedBox.square(
                dimension: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.sendBlue,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '正在整理较早的对话…',
                style: TextStyle(
                  fontSize: DshTokens.of(context).text.label,
                  color: palette.inkSoft,
                ),
              ),
            ],
          );
        } else if (result != null) {
          status = Row(
            key: ValueKey('compact-result-${result.ok}'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                result.ok
                    ? Icons.check_circle_rounded
                    : Icons.error_outline_rounded,
                size: 16,
                color: result.ok ? palette.good : palette.warn,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  result.message,
                  key: const ValueKey('compact-message'),
                  style: TextStyle(
                    fontSize: DshTokens.of(context).text.label,
                    color: palette.ink,
                  ),
                ),
              ),
            ],
          );
        } else if (busy) {
          status = Text(
            'AI 正在运行，结束后才能压缩。',
            key: const ValueKey('compact-busy'),
            style: TextStyle(
              fontSize: DshTokens.of(context).text.label,
              color: palette.warn,
            ),
          );
        } else {
          status = const SizedBox(key: ValueKey('compact-idle'));
        }
        return _PanelBox(
          key: const ValueKey('compact-panel'),
          title: '压缩上下文',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '把较早的对话整理成一段摘要，为后续对话腾出上下文空间；最近的内容保持原样。',
                style: TextStyle(
                  fontSize: DshTokens.of(context).text.label,
                  height: 1.5,
                  color: palette.inkSoft,
                ),
              ),
              DshSwap(
                swapKey: status.key!,
                child: Padding(
                  padding: EdgeInsets.only(
                    top: status is SizedBox
                        ? 0
                        : DshTokens.of(context).space.s12,
                  ),
                  child: status,
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  key: const ValueKey('compact-run'),
                  onPressed: busy || _running ? null : _compact,
                  child: Text(result == null ? '立即压缩' : '再次压缩'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ──────────────────────── Background jobs ────────────────────────

/// The commands the AI left running in the background, live, with their
/// recent output and a way to stop one.
Future<void> showJobsPanel(
  BuildContext context, {
  required Rect anchor,
  required BackgroundJobTransport transport,
}) => showUnderHeader<void>(
  context,
  anchor: anchor,
  builder: (context) => JobsPanel(transport: transport),
);

class JobsPanel extends StatefulWidget {
  const JobsPanel({super.key, required this.transport});

  final BackgroundJobTransport transport;

  @override
  State<JobsPanel> createState() => _JobsPanelState();
}

class _JobsPanelState extends State<JobsPanel> {
  StreamSubscription<List<BackgroundJob>>? _rows;
  List<BackgroundJob>? _jobs;
  Object? _error;
  String? _open;
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _rows = widget.transport.watchJobs().listen(
      (jobs) {
        if (!mounted) return;
        setState(() {
          _jobs = jobs;
          _error = null;
        });
        _syncClock();
      },
      onError: (Object error) {
        if (mounted) {
          setState(() {
            _jobs = null;
            _error = error;
          });
          _syncClock();
        }
      },
      onDone: () {
        if (!mounted) return;
        setState(() {
          _jobs = null;
          _error ??= StateError('连接已断开');
        });
        _syncClock();
      },
    );
  }

  /// Ticks only while something runs, so elapsed times stay current.
  void _syncClock() {
    final running = _jobs?.any((j) => j.active) ?? false;
    if (running && _clock == null) {
      _clock = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running) {
      _clock?.cancel();
      _clock = null;
    }
  }

  @override
  void dispose() {
    unawaited(_rows?.cancel());
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final jobs = [...?_jobs]
      ..sort((a, b) {
        if (a.active != b.active) return a.active ? -1 : 1;
        final at = (b.finishedAt ?? b.startedAt) ?? DateTime(0);
        return at.compareTo((a.finishedAt ?? a.startedAt) ?? DateTime(0));
      });
    final running = jobs.where((j) => j.active).length;
    final Widget body;
    if (_error != null && _jobs == null) {
      body = Text(
        '无法读取后台命令：$_error',
        key: const ValueKey('jobs-error'),
        style: TextStyle(
          fontSize: DshTokens.of(context).text.label,
          color: palette.warn,
        ),
      );
    } else if (_jobs == null) {
      body = Row(
        key: const ValueKey('jobs-loading'),
        children: [
          SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: palette.inkFaint,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '正在读取…',
            style: TextStyle(
              fontSize: DshTokens.of(context).text.label,
              color: palette.inkSoft,
            ),
          ),
        ],
      );
    } else if (jobs.isEmpty) {
      body = Text(
        '当前没有后台命令。AI 让命令在后台运行时，会出现在这里。',
        key: const ValueKey('jobs-empty'),
        style: TextStyle(
          fontSize: DshTokens.of(context).text.label,
          height: 1.5,
          color: palette.inkSoft,
        ),
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, job) in jobs.indexed)
            _RiseIn(
              order: i,
              child: _JobRow(
                key: ValueKey('job-${job.id}'),
                job: job,
                open: _open == job.id,
                transport: widget.transport,
                onToggle: () =>
                    setState(() => _open = _open == job.id ? null : job.id),
              ),
            ),
        ],
      );
    }
    return _PanelBox(
      key: const ValueKey('jobs-panel'),
      title: '后台命令',
      trailing: _jobs == null
          ? null
          : StatusPill(
              key: const ValueKey('jobs-count'),
              label: running > 0 ? '$running 个运行中' : '无运行中',
              color: running > 0 ? palette.sendBlue : palette.inkFaint,
            ),
      child: body,
    );
  }
}

String _elapsed(Duration d) {
  if (d.inSeconds < 60) return '${math.max(0, d.inSeconds)} 秒';
  if (d.inMinutes < 60) return '${d.inMinutes} 分钟';
  final minutes = d.inMinutes % 60;
  return minutes == 0 ? '${d.inHours} 小时' : '${d.inHours} 小时 $minutes 分';
}

(String, Color) _jobStatus(DshColors palette, BackgroundJobStatus status) =>
    switch (status) {
      BackgroundJobStatus.running => ('运行中', palette.sendBlue),
      BackgroundJobStatus.stopping => ('正在停止', palette.warn),
      BackgroundJobStatus.completed => ('已完成', palette.good),
      BackgroundJobStatus.failed => ('失败', palette.bad),
      BackgroundJobStatus.killed => ('已停止', palette.inkFaint),
      BackgroundJobStatus.unknown => ('未知', palette.inkFaint),
    };

class _JobRow extends StatefulWidget {
  const _JobRow({
    super.key,
    required this.job,
    required this.open,
    required this.transport,
    required this.onToggle,
  });

  final BackgroundJob job;
  final bool open;
  final BackgroundJobTransport transport;
  final VoidCallback onToggle;

  @override
  State<_JobRow> createState() => _JobRowState();
}

class _JobRowState extends State<_JobRow> {
  /// The first tap on 停止 only arms it; a second within a few seconds stops.
  Timer? _armed;
  bool _stopping = false;
  String? _stopNote;

  @override
  void dispose() {
    _armed?.cancel();
    super.dispose();
  }

  Future<void> _stop() async {
    if (_armed == null) {
      setState(() {
        _armed = Timer(const Duration(seconds: 3), () {
          if (mounted) setState(() => _armed = null);
        });
      });
      return;
    }
    _armed?.cancel();
    setState(() {
      _armed = null;
      _stopping = true;
      _stopNote = null;
    });
    String? note;
    try {
      final outcome = await widget.transport.stopJob(widget.job.id);
      if (outcome == JobStopOutcome.alreadyFinished) note = '命令已经结束。';
    } on Object catch (error) {
      note = '没能停止：$error';
    }
    if (!mounted) return;
    setState(() {
      _stopping = false;
      _stopNote = note;
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final job = widget.job;
    final (label, color) = _jobStatus(palette, job.status);
    final started = job.startedAt;
    final end = job.finishedAt ?? DateTime.now();
    final time = started == null
        ? ''
        : job.active
        ? '已运行 ${_elapsed(end.difference(started))}'
        : '用时 ${_elapsed(end.difference(started))}';
    final line = job.active ? job.progress : job.detail;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: palette.paper.withValues(alpha: .5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(
            Radius.circular(DshTokens.of(context).radius.sm),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              key: ValueKey('job-toggle-${job.id}'),
              onTap: widget.onToggle,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 9, 6, 9),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            job.label,
                            maxLines: widget.open ? 4 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: DshTokens.of(context).text.mono,
                              color: palette.ink,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              StatusPill(label: label, color: color),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  [
                                    time,
                                    ?line,
                                  ].where((s) => s.isNotEmpty).join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: DshTokens.of(context).text.meta,
                                    color: palette.inkFaint,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    AnimatedRotation(
                      turns: widget.open ? .5 : 0,
                      duration: DshTokens.of(context).motion.base,
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        color: palette.inkFaint,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            AnimatedSize(
              duration: DshTokens.of(context).motion.base,
              curve: DshTokens.of(context).motion.enter,
              alignment: Alignment.topCenter,
              child: !widget.open
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _JobOutput(job: job, transport: widget.transport),
                          if (_stopNote case final note?)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                note,
                                style: TextStyle(
                                  fontSize: DshTokens.of(context).text.meta,
                                  color: palette.warn,
                                ),
                              ),
                            ),
                          if (job.status == BackgroundJobStatus.running)
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                key: ValueKey('job-stop-${job.id}'),
                                style: TextButton.styleFrom(
                                  foregroundColor: palette.bad,
                                ),
                                onPressed: _stopping ? null : _stop,
                                child: Text(
                                  _stopping
                                      ? '正在停止…'
                                      : _armed != null
                                      ? '再点一次停止'
                                      : '停止',
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The tail of one job's output, following while it still writes.
class _JobOutput extends StatefulWidget {
  const _JobOutput({required this.job, required this.transport});

  final BackgroundJob job;
  final BackgroundJobTransport transport;

  /// Bytes of history to read back when the view opens.
  static const backlog = 6000;

  /// Characters kept on screen.
  static const keep = 8000;

  @override
  State<_JobOutput> createState() => _JobOutputState();
}

class _JobOutputState extends State<_JobOutput> {
  StreamSubscription<String>? _output;
  final _text = StringBuffer();
  bool _ended = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    final job = widget.job;
    final from = math.max(
      job.outputEarliest,
      job.outputTotal - _JobOutput.backlog,
    );
    _output = widget.transport
        .followJobOutput(job.id, from: from)
        .listen(
          (chunk) {
            if (!mounted || chunk.isEmpty) return;
            setState(() {
              _text.write(chunk);
              if (_text.length > _JobOutput.keep * 2) {
                final tail = _text.toString();
                _text
                  ..clear()
                  ..write(tail.substring(tail.length - _JobOutput.keep));
              }
            });
          },
          onError: (Object error) {
            if (mounted) setState(() => _error = error);
          },
          onDone: () {
            if (mounted) setState(() => _ended = true);
          },
        );
  }

  @override
  void dispose() {
    unawaited(_output?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final raw = _text.toString();
    final text = raw.length > _JobOutput.keep
        ? raw.substring(raw.length - _JobOutput.keep)
        : raw;
    final empty = text.trim().isEmpty;
    return Container(
      key: ValueKey('job-output-${widget.job.id}'),
      constraints: const BoxConstraints(maxHeight: 180),
      decoration: BoxDecoration(
        color: palette.paperDeep,
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
      ),
      child: SingleChildScrollView(
        reverse: true,
        padding: const EdgeInsets.all(10),
        child: Text(
          _error != null
              ? '无法读取输出：$_error'
              : empty
              ? (_ended ? '没有输出。' : '等待输出…')
              : text,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: DshTokens.of(context).text.mono,
            height: 1.45,
            color: empty || _error != null ? palette.inkFaint : palette.ink,
          ),
        ),
      ),
    );
  }
}

// ────────────────────────── Appearance ──────────────────────────

/// Light/dark, colour scheme and display size, applied as they are tapped.
Future<void> showStylePanel(BuildContext context, {required Rect anchor}) =>
    showUnderHeader<void>(
      context,
      anchor: anchor,
      builder: (context) => const StylePanel(),
    );

class StylePanel extends StatelessWidget {
  const StylePanel({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final appearance = DshAppearance.maybeOf(context);
    final size = DshDisplayScope.sizeOf(context);
    final onSize = DshDisplayScope.onChangedOf(context);
    final brightness = Theme.of(context).brightness;
    Widget caption(String text) => Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: DshTokens.of(context).text.meta,
          color: palette.inkSoft,
        ),
      ),
    );
    return _PanelBox(
      key: const ValueKey('style-panel'),
      title: '外观',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          caption('外观模式'),
          _Segments<ThemeMode>(
            keyPrefix: 'style-mode',
            values: ThemeMode.values,
            selected: appearance?.mode,
            label: (mode) => switch (mode) {
              ThemeMode.system => '跟随系统',
              ThemeMode.light => '浅色',
              ThemeMode.dark => '深色',
            },
            onTap: appearance?.onChanged,
          ),
          const SizedBox(height: 10),
          caption('配色'),
          SizedBox(
            height: 64,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final mood in DshMood.values)
                  _MoodSwatch(
                    mood: mood,
                    brightness: brightness,
                    selected: appearance?.mood == mood,
                    onTap: appearance?.onMoodChanged == null
                        ? null
                        : () => appearance!.onMoodChanged!(mood),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          caption('显示大小'),
          _Segments<DshDisplaySize>(
            keyPrefix: 'style-size',
            values: DshDisplaySize.values,
            selected: size,
            label: (size) => size.label,
            onTap: onSize,
          ),
          if (appearance == null || onSize == null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '当前环境不支持在这里更改外观。',
                style: TextStyle(
                  fontSize: DshTokens.of(context).text.meta,
                  color: palette.inkFaint,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A row of equal choices; the chosen one is filled.
class _Segments<T> extends StatelessWidget {
  const _Segments({
    required this.keyPrefix,
    required this.values,
    required this.selected,
    required this.label,
    required this.onTap,
  });

  final String keyPrefix;
  final List<T> values;
  final T? selected;
  final String Function(T) label;
  final ValueChanged<T>? onTap;

  String _name(T value) => value is Enum ? value.name : '$value';

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: palette.ink.withValues(alpha: .06),
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
      ),
      child: Row(
        children: [
          for (final value in values)
            Expanded(
              child: GestureDetector(
                key: ValueKey('$keyPrefix-${_name(value)}'),
                behavior: HitTestBehavior.opaque,
                onTap: onTap == null || value == selected
                    ? null
                    : () => onTap!(value),
                child: AnimatedContainer(
                  duration: DshTokens.of(context).motion.base,
                  curve: DshTokens.of(context).motion.enter,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: value == selected
                        ? palette.surfaceRaised
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(
                      DshTokens.of(context).radius.sm,
                    ),
                    border: Border.all(
                      color: value == selected
                          ? palette.line
                          : Colors.transparent,
                    ),
                  ),
                  child: Text(
                    label(value),
                    style: TextStyle(
                      fontSize: DshTokens.of(context).text.label,
                      fontWeight: value == selected
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: value == selected ? palette.ink : palette.inkSoft,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MoodSwatch extends StatelessWidget {
  const _MoodSwatch({
    required this.mood,
    required this.brightness,
    required this.selected,
    required this.onTap,
  });

  final DshMood mood;
  final Brightness brightness;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final colors = DshPalette.colorsFor(mood, brightness);
    return GestureDetector(
      key: ValueKey('style-mood-${mood.name}'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      // Narrow enough that a part-shown last swatch says the row scrolls.
      child: SizedBox(
        width: 52,
        child: Column(
          children: [
            AnimatedContainer(
              duration: DshTokens.of(context).motion.base,
              width: 36,
              height: 36,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  width: 2,
                  color: selected ? palette.sendBlue : Colors.transparent,
                ),
              ),
              // The scheme's light page, its dark page, and its accent.
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: palette.line),
                ),
                child: ClipOval(
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Positioned.fill(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: ColoredBox(
                                color: DshPalette.colorsFor(
                                  mood,
                                  Brightness.light,
                                ).paper,
                              ),
                            ),
                            Expanded(
                              child: ColoredBox(
                                color: DshPalette.colorsFor(
                                  mood,
                                  Brightness.dark,
                                ).surface,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: colors.ice,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              mood.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: DshTokens.of(context).text.meta,
                color: selected ? palette.ink : palette.inkSoft,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
