import 'package:material_ui/material_ui.dart';

import '../theme/dsh_tokens.dart';

/// Brings [children] in one after another, by the design tokens: each
/// waits one stagger step longer, up to the stagger limit, then rises over
/// the base duration. Paint only; layout is final from the first frame.
class StaggeredReveal extends StatefulWidget {
  const StaggeredReveal({
    super.key,
    required this.children,
    this.duration,
    this.interval,
    this.offset,
    this.maxDelay,
  });

  final List<Widget> children;

  /// Each child's own rise; the token base duration when null.
  final Duration? duration;

  /// The step between children; the token stagger when null.
  final Duration? interval;

  /// How far a child rises; the token rise when null.
  final double? offset;

  /// The longest wait; the token stagger limit when null.
  final Duration? maxDelay;

  @override
  State<StaggeredReveal> createState() => _StaggeredRevealState();
}

class _StaggeredRevealState extends State<StaggeredReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  int _childSignature = 0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this);
    _childSignature = _signature(widget.children);
  }

  bool _started = false;
  DshMotion _motion = DshTokens.standard.motion;

  Duration get _duration => widget.duration ?? _motion.base;
  Duration get _interval => widget.interval ?? _motion.stagger;
  double get _offset => widget.offset ?? _motion.rise;
  Duration get _maxDelay =>
      widget.maxDelay ?? _motion.staggerDelay(_motion.staggerMax);

  /// The whole group never takes longer than the token stagger limit plus
  /// one base rise, however it is configured.
  Duration get _groupLimit =>
      _motion.staggerDelay(_motion.staggerMax) + _motion.base;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Durations come from the theme's tokens, not reduced ones: reduced
    // motion is handled below by settling at once.
    _motion =
        (Theme.of(context).extension<DshTokens>() ?? DshTokens.standard).motion;
    _controller.duration = _totalDuration;
    if (!_started) {
      _started = true;
      _startIfAllowed();
    } else if (_reduceMotion) {
      _controller.value = 1;
    }
  }

  Duration get _totalDuration {
    final requested = _maxDelay + _duration;
    return requested > _groupLimit ? _groupLimit : requested;
  }

  @override
  void didUpdateWidget(covariant StaggeredReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    final signature = _signature(widget.children);
    final timingChanged =
        oldWidget.duration != widget.duration ||
        oldWidget.interval != widget.interval ||
        oldWidget.maxDelay != widget.maxDelay;
    if (signature != _childSignature || timingChanged) {
      _childSignature = signature;
      final settled = _controller.isCompleted;
      _controller.duration = _totalDuration;
      if (settled) _controller.value = 1;
    }
  }

  int _signature(List<Widget> children) =>
      Object.hashAll(children.map((child) => child.key ?? child.runtimeType));

  bool get _reduceMotion =>
      MediaQuery.accessibleNavigationOf(context) ||
      MediaQuery.maybeOf(context)?.disableAnimations == true;

  void _startIfAllowed() {
    if (_reduceMotion) {
      _controller.value = 1;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_reduceMotion) _controller.forward();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_reduceMotion) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: widget.children,
      );
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => Column(
        children: [
          for (var index = 0; index < widget.children.length; index++)
            _buildChild(index),
        ],
      ),
    );
  }

  Widget _buildChild(int index) {
    final delay = Duration(
      milliseconds: (_interval.inMilliseconds * index).clamp(
        0,
        _maxDelay.inMilliseconds,
      ),
    );
    final start = delay.inMicroseconds / _totalDuration.inMicroseconds;
    final end =
        (delay + _duration).inMicroseconds / _totalDuration.inMicroseconds;
    final span = (end - start).clamp(0.000001, 1.0);
    final raw = _controller.isCompleted
        ? 1.0
        : ((_controller.value - start) / span).clamp(0.0, 1.0);
    final progress = raw == 0 || raw == 1 ? raw : _motion.enter.transform(raw);
    return Opacity(
      key: ValueKey('staggered-reveal-opacity-$index'),
      opacity: progress,
      child: ExcludeFocus(
        excluding: progress == 0,
        child: IgnorePointer(
          ignoring: progress == 0,
          child: Transform.translate(
            offset: Offset(0, _offset * (1 - progress)),
            child: widget.children[index],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}
