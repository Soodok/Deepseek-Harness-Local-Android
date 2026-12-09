import 'dart:async';

import 'package:material_ui/material_ui.dart';
import '../theme/dsh_tokens.dart';

/// Brings a transcript row in: it fades up from a few pixels below. Only paint
/// moves; the row's layout slot is final from the first frame, so scrolling,
/// anchoring and measurement never see the motion.
class RowEntrance extends StatefulWidget {
  const RowEntrance({
    super.key,
    required this.animate,
    this.delay = Duration.zero,
    required this.child,
  });

  /// False for rows that were already there; they appear settled.
  final bool animate;

  /// How long the row waits, still hidden, before rising: a list can bring
  /// its rows in one after another.
  final Duration delay;
  final Widget child;

  static final duration = DshTokens.standard.motion.base;
  static const rise = 6.0;

  @override
  State<RowEntrance> createState() => _RowEntranceState();
}

class _RowEntranceState extends State<RowEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: RowEntrance.duration,
    value: widget.animate ? 0 : 1,
  );
  late final Animation<double> _curve = CurvedAnimation(
    parent: _controller,
    curve: DshTokens.of(context).motion.enter,
  );
  bool _started = false;
  Timer? _wait;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (_controller.value == 1) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else if (widget.delay == Duration.zero) {
      _controller.forward();
    } else {
      _wait = Timer(widget.delay, () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _curve,
    child: AnimatedBuilder(
      animation: _curve,
      child: widget.child,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, (1 - _curve.value) * RowEntrance.rise),
        child: child,
      ),
    ),
  );
}
