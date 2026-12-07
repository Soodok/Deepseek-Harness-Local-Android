import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_tokens.dart';

/// The route behind every floating panel and confirm box: the tokens time
/// it (slow in, the exit share of it out), and an outside tap or the back
/// button closes it.
class DshPopupRoute<T> extends PopupRoute<T> {
  DshPopupRoute({
    required this.motion,
    required this.pageBuilder,
    required this.transition,
    this.scrim,
    super.settings,
  });

  final DshMotion motion;
  final WidgetBuilder pageBuilder;
  final Widget Function(
    BuildContext context,
    Animation<double> animation,
    Widget child,
  )
  transition;

  /// Barrier colour; null leaves the content behind uncovered.
  final Color? scrim;

  @override
  Color? get barrierColor => scrim;

  @override
  bool get barrierDismissible => true;

  @override
  String get barrierLabel => '关闭';

  @override
  Duration get transitionDuration => motion.slow;

  @override
  Duration get reverseTransitionDuration => motion.exitOf(motion.slow);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => pageBuilder(context);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => transition(context, animation, child);
}

/// Pops [child] in: from [travel] away and the token's start scale, landing
/// with the settle overshoot; out the same way with the exit curve.
class DshPopIn extends StatelessWidget {
  const DshPopIn({
    super.key,
    required this.animation,
    this.travel = Offset.zero,
    this.alignment = Alignment.center,
    required this.child,
  });

  final Animation<double> animation;
  final Offset travel;
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final m = DshTokens.of(context).motion;
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final shown = m.shown(animation, m.settle);
        final fade = m.shown(animation, m.enter).clamp(0.0, 1.0);
        return Opacity(
          opacity: fade,
          child: Transform.translate(
            offset: travel * (1 - shown),
            child: Transform.scale(
              scale: m.popFrom + (1 - m.popFrom) * shown,
              alignment: alignment,
              child: child,
            ),
          ),
        );
      },
    );
  }
}
