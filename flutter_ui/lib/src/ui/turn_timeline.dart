import 'package:material_ui/material_ui.dart';

import '../model/chat_model.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';
import '../theme/dsh_tokens.dart';

/// The state a timeline node reports for one execution row.
enum TimelineNode {
  done,
  running,
  failed,
  cancelled,
  thought;

  static TimelineNode forStatus(ToolStatus status) => switch (status) {
    ToolStatus.running => TimelineNode.running,
    ToolStatus.complete => TimelineNode.done,
    ToolStatus.failed => TimelineNode.failed,
    ToolStatus.cancelled => TimelineNode.cancelled,
  };
}

/// Hangs one execution row on the turn's left rail: a continuous line in the
/// gutter and a status node at the centre of the row's first line. The child
/// keeps its own height, so stacked rows stay as dense as before.
///
/// When a running row settles, its node swells once and eases back while its
/// colour moves to the new state. Only the rail repaints; the row's layout
/// never sees the motion.
class TimelineRail extends StatefulWidget {
  const TimelineRail({super.key, required this.node, required this.child});

  /// Horizontal room the rail takes before the row content begins.
  static const double gutter = 18;
  static const double _lineX = 6;
  static const double _nodeSize = 6;

  /// How long a settling node takes to swell and come back.
  static final settle = DshTokens.standard.motion.slow;

  final TimelineNode node;
  final Widget child;

  static Color nodeColor(DshColors palette, TimelineNode node) =>
      switch (node) {
        TimelineNode.done => palette.good,
        TimelineNode.running => palette.sendBlue,
        TimelineNode.failed => palette.bad,
        TimelineNode.cancelled => palette.inkFaint,
        TimelineNode.thought => palette.thought,
      };

  /// The node's current scale inside the rail built at [element]; 1 at rest.
  @visibleForTesting
  static double debugNodeScale(BuildContext element) {
    final state = (element as StatefulElement).state;
    return state is _TimelineRailState ? state._scale.value : 1;
  }

  @override
  State<TimelineRail> createState() => _TimelineRailState();
}

class _TimelineRailState extends State<TimelineRail>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: TimelineRail.settle,
    value: 1,
  );
  late final Animation<double> _scale = _controller.drive(
    TweenSequence([
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1,
          end: 1.45,
        ).chain(CurveTween(curve: DshTokens.of(context).motion.enter)),
        weight: 40,
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.45,
          end: 1,
        ).chain(CurveTween(curve: DshTokens.of(context).motion.exit)),
        weight: 60,
      ),
    ]),
  );

  /// The state the node is moving away from while it settles.
  TimelineNode? _from;

  @override
  void didUpdateWidget(covariant TimelineRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    final settled =
        oldWidget.node == TimelineNode.running &&
        widget.node != TimelineNode.running;
    if (!settled) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
      return;
    }
    _from = oldWidget.node;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final to = TimelineRail.nodeColor(palette, widget.node);
    final from = _from == null ? to : TimelineRail.nodeColor(palette, _from!);
    return CustomPaint(
      painter: _RailPainter(
        line: palette.line,
        from: from,
        node: to,
        nodeCenterY: DshDisplayScope.executionRowHeightOf(context) / 2,
        halo: widget.node == TimelineNode.running,
        progress: _controller,
        scale: _scale,
      ),
      child: Padding(
        padding: const EdgeInsets.only(left: TimelineRail.gutter),
        child: widget.child,
      ),
    );
  }
}

class _RailPainter extends CustomPainter {
  _RailPainter({
    required this.line,
    required this.from,
    required this.node,
    required this.nodeCenterY,
    required this.halo,
    required this.progress,
    required this.scale,
  }) : super(repaint: progress);
  final Color line, from, node;
  final double nodeCenterY;
  final bool halo;

  /// Drives the settle: colour moves from [from] to [node] while [scale]
  /// swells and returns to 1.
  final Animation<double> progress, scale;

  @override
  void paint(Canvas canvas, Size size) {
    const x = TimelineRail._lineX;
    canvas.drawRect(
      Rect.fromLTWH(x - 1, 0, 2, size.height),
      Paint()..color = line,
    );
    final center = Offset(x, nodeCenterY.clamp(0, size.height));
    final color = Color.lerp(from, node, progress.value)!;
    if (halo) {
      canvas.drawCircle(
        center,
        6,
        Paint()..color = color.withValues(alpha: .2),
      );
    }
    canvas.drawCircle(
      center,
      TimelineRail._nodeSize / 2 * scale.value,
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_RailPainter old) =>
      old.line != line ||
      old.from != from ||
      old.node != node ||
      old.nodeCenterY != nodeCenterY ||
      old.halo != halo ||
      old.progress != progress;
}

/// A turn's live marker while it runs, optionally after 「回合 N」. The chat
/// layout shows the marker alone ([number] null) beside the user's bubble.
class TurnTitleMeta extends StatelessWidget {
  const TurnTitleMeta({
    super.key,
    required this.messageId,
    required this.number,
    required this.live,
  });
  final String messageId;
  final int? number;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final style = TextStyle(
      color: palette.inkFaint,
      fontSize: DshTokens.of(context).text.meta,
      height: 1.3,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Row(
      key: ValueKey('turn-meta-' + messageId),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (live) ...[
          Container(
            key: ValueKey('turn-live-' + messageId),
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: palette.sendBlue,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: palette.sendBlue.withValues(alpha: .28),
                  spreadRadius: 2.5,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
        ],
        if (number != null) Text('回合 $number', style: style),
        if (live)
          Text(
            number == null ? '进行中' : ' · 进行中',
            style: style.copyWith(
              color: palette.sendBlue,
              fontWeight: FontWeight.w600,
            ),
          ),
      ],
    );
  }
}
