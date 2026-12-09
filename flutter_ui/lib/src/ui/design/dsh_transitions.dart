import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';

/// Brings an element in the first time it shows: it rises a few dp and
/// fades in. Only paint moves; its layout slot is final from the first
/// frame.
class DshEnter extends StatefulWidget {
  const DshEnter({
    super.key,
    this.animate = true,
    this.delay = Duration.zero,
    required this.child,
  });

  /// False for elements that were already there; they appear settled.
  final bool animate;

  /// How long it waits, still hidden, before rising.
  final Duration delay;
  final Widget child;

  @override
  State<DshEnter> createState() => _DshEnterState();
}

class _DshEnterState extends State<DshEnter>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.animate ? 0 : 1,
  );
  CurvedAnimation? _curve;
  double _rise = 0;
  Timer? _wait;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_curve != null) return;
    final motion = DshTokens.of(context).motion;
    _rise = motion.rise;
    _controller.duration = motion.base;
    _curve = CurvedAnimation(parent: _controller, curve: motion.enter);
    if (_controller.value == 1) return;
    if (motion.base == Duration.zero) {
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
    _curve?.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = _curve!;
    return AnimatedBuilder(
      animation: curve,
      builder: (context, child) => Opacity(
        opacity: curve.value,
        // A card that is still fading in is already there for a screen
        // reader; without this the first 240 ms would hide it.
        alwaysIncludeSemantics: true,
        child: Transform.translate(
          offset: Offset(0, _rise * (1 - curve.value)),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}

/// Wraps [rows] so they enter one after another: each waits one stagger
/// step longer, up to the token's limit.
List<Widget> dshStaggered(
  BuildContext context,
  List<Widget> rows, {
  bool animate = true,
}) {
  final motion = DshTokens.of(context).motion;
  return [
    for (var i = 0; i < rows.length; i++)
      DshEnter(
        key: rows[i].key == null ? null : ObjectKey(rows[i].key),
        animate: animate,
        delay: motion.staggerDelay(i),
        child: rows[i],
      ),
  ];
}

/// Replaces content in place: a new [swapKey] cross-fades, and the height
/// eases to the new content.
class DshSwap extends StatelessWidget {
  const DshSwap({
    super.key,
    required this.swapKey,
    required this.child,
    this.alignment = Alignment.topLeft,
  });

  final Object swapKey;
  final Widget child;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final motion = DshTokens.of(context).motion;
    return AnimatedSize(
      duration: motion.base,
      curve: motion.enter,
      alignment: alignment,
      child: AnimatedSwitcher(
        duration: motion.base,
        reverseDuration: motion.exitOf(motion.base),
        switchInCurve: motion.enter,
        switchOutCurve: motion.exitReverse,
        layoutBuilder: (current, previous) =>
            Stack(alignment: alignment, children: [...previous, ?current]),
        child: KeyedSubtree(key: ValueKey(swapKey), child: child),
      ),
    );
  }
}

/// A list item that opens in when it joins and folds away when it leaves.
/// Set [visible] false to remove it; [onHidden] fires once it has folded,
/// and the caller then drops it from the list.
class DshReorderItem extends StatefulWidget {
  const DshReorderItem({
    super.key,
    required this.visible,
    this.animateIn = false,
    this.onHidden,
    required this.child,
  });

  final bool visible;

  /// True for an item that has just been added.
  final bool animateIn;
  final VoidCallback? onHidden;
  final Widget child;

  @override
  State<DshReorderItem> createState() => _DshReorderItemState();
}

class _DshReorderItemState extends State<DshReorderItem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.visible && !widget.animateIn ? 1 : 0,
  );
  CurvedAnimation? _curve;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final motion = DshTokens.of(context).motion;
    _controller.duration = motion.base;
    _controller.reverseDuration = motion.exitOf(motion.base);
    _curve ??= CurvedAnimation(
      parent: _controller,
      curve: motion.enter,
      reverseCurve: motion.exitReverse,
    );
    if (_started) return;
    _started = true;
    if (widget.visible && _controller.value < 1) _show(motion);
  }

  void _show(DshMotion motion) {
    if (motion.base == Duration.zero) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(covariant DshReorderItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    final motion = DshTokens.of(context).motion;
    if (widget.visible) {
      _show(motion);
    } else if (motion.base == Duration.zero) {
      _controller.value = 0;
      widget.onHidden?.call();
    } else {
      _controller.reverse().then((_) {
        if (mounted && !widget.visible) widget.onHidden?.call();
      });
    }
  }

  @override
  void dispose() {
    _curve?.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = _curve!;
    return SizeTransition(
      sizeFactor: curve,
      alignment: Alignment.topCenter,
      child: FadeTransition(opacity: curve, child: widget.child),
    );
  }
}

/// The `proxyDecorator` for reorderable lists: the dragged row grows to the
/// lift scale and casts a soft shadow. The other rows make room with the
/// list's own sliding.
Widget dshReorderProxy(Widget child, int index, Animation<double> animation) {
  return AnimatedBuilder(
    animation: animation,
    child: child,
    builder: (context, child) {
      final t = DshTokens.of(context);
      final v = t.motion.enter.transform(animation.value);
      return Transform.scale(
        scale: 1 + (t.motion.liftScale - 1) * v,
        child: Material(
          type: MaterialType.transparency,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(t.radius.md),
              boxShadow: [
                BoxShadow(
                  color: DshPalette.of(context).ink.withValues(alpha: .25 * v),
                  blurRadius: t.space.s16 * v,
                  offset: Offset(0, t.space.s4 * v),
                ),
              ],
            ),
            child: child,
          ),
        ),
      );
    },
  );
}
