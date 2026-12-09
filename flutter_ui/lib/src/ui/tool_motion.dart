import 'package:material_ui/material_ui.dart';
import '../theme/dsh_tokens.dart';

/// A block cursor that blinks while a command runs. Reduced motion keeps it
/// steady and fully visible.
class BlinkingCursor extends StatefulWidget {
  const BlinkingCursor({super.key, required this.color});

  final Color color;

  static final period = DshTokens.standard.motion.caretBlink;

  @override
  State<BlinkingCursor> createState() => _BlinkingCursorState();
}

class _BlinkingCursorState extends State<BlinkingCursor>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: BlinkingCursor.period,
    value: 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller
        ..stop()
        ..value = 1;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _controller,
    child: SizedBox(
      width: 6,
      height: 12,
      child: ColoredBox(color: widget.color),
    ),
  );
}

/// A number that rolls up from zero once, such as the lines an edit added,
/// and rolls on from where it stands when the value changes. With [animate]
/// false it starts settled, for content that was already there. Reduced
/// motion shows every value at once.
class CountUpText extends StatelessWidget {
  const CountUpText({
    super.key,
    required this.value,
    this.prefix = '',
    this.style,
    this.animate = true,
  });

  final int value;
  final bool animate;
  final String prefix;
  final TextStyle? style;

  static final duration = DshTokens.standard.motion.slow;

  @override
  Widget build(BuildContext context) {
    final calm = MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(
        begin: animate ? 0 : value.toDouble(),
        end: value.toDouble(),
      ),
      duration: calm ? Duration.zero : duration,
      curve: DshTokens.of(context).motion.enter,
      builder: (context, v, _) => Text('$prefix${v.round()}', style: style),
    );
  }
}

/// A label with a soft light sweeping across it while [active]. The text
/// stays readable throughout: the sweep only dims the parts it is not on.
/// Once settled, or under reduced motion, it is plain text.
class ShimmerLabel extends StatefulWidget {
  const ShimmerLabel({
    super.key,
    required this.text,
    required this.active,
    this.style,
    this.maxLines,
    this.overflow,
  });

  final String text;
  final bool active;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  static final period = DshTokens.standard.motion.shimmer;

  @override
  State<ShimmerLabel> createState() => _ShimmerLabelState();
}

class _ShimmerLabelState extends State<ShimmerLabel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: ShimmerLabel.period,
  );

  bool get _running =>
      widget.active && !MediaQuery.disableAnimationsOf(context);

  void _sync() {
    if (_running) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant ShimmerLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Text(
      widget.text,
      style: widget.style,
      maxLines: widget.maxLines,
      overflow: widget.overflow,
    );
    if (!_running) return text;
    final base =
        DefaultTextStyle.of(context).style.merge(widget.style).color ??
        Colors.black;
    final dim = base.withValues(alpha: base.a * .5);
    return AnimatedBuilder(
      animation: _controller,
      child: text,
      builder: (context, child) {
        final shift = 4 * _controller.value;
        return ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            colors: [dim, base, dim],
            begin: Alignment(-3 + shift, 0),
            end: Alignment(-1 + shift, 0),
          ).createShader(bounds),
          child: child,
        );
      },
    );
  }
}

/// A status mark that pops into place when its step completes: it grows from
/// a little smaller and overshoots slightly. A mark first built completed, at
/// rest, or under reduced motion sits at full size.
class CompletionPop extends StatefulWidget {
  const CompletionPop({
    super.key,
    required this.completed,
    required this.child,
  });

  final bool completed;
  final Widget child;

  static final duration = DshTokens.standard.motion.base;

  @override
  State<CompletionPop> createState() => _CompletionPopState();
}

class _CompletionPopState extends State<CompletionPop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: CompletionPop.duration,
    value: 1,
  );
  late final Animation<double> _scale = _controller.drive(
    Tween<double>(
      begin: .6,
      end: 1,
    ).chain(CurveTween(curve: DshTokens.of(context).motion.settle)),
  );

  @override
  void didUpdateWidget(covariant CompletionPop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.completed || !widget.completed) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ScaleTransition(scale: _scale, child: widget.child);
}
