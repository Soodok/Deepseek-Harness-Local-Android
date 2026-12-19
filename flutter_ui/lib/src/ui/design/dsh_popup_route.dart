import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_tokens.dart';
import 'dsh_dissolve.dart';

/// The route behind every floating panel and confirm box: the tokens time
/// the entrance, the exit is a short dissolve ([DshDissolve]), and an
/// outside tap or the back button closes it.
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
/// with the settle overshoot. It leaves by dissolving where it stands
/// ([DshDissolve]): the scale and travel hold at the frame the exit begins,
/// so the panel never shrinks back, and it fades out.
///
/// A glass pane inside fades itself (see [DshPanelPresence]); anything else
/// is faded here as a whole.
class DshPopIn extends StatefulWidget {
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
  State<DshPopIn> createState() => _DshPopInState();
}

class _DshPopInState extends State<DshPopIn> {
  late DshExitTracker _exit = DshExitTracker(widget.animation);
  final _claim = DshGlassClaim();

  @override
  void didUpdateWidget(DshPopIn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _exit.dispose();
      _exit = DshExitTracker(widget.animation);
    }
  }

  @override
  void dispose() {
    _exit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = DshTokens.of(context).motion;
    return AnimatedBuilder(
      animation: widget.animation,
      child: DshPanelPresence(
        presence: _exit.presence,
        claim: _claim,
        child: widget.child,
      ),
      builder: (context, child) {
        final shown = _exit.exiting
            ? m.settle.transform(_exit.held)
            : m.shown(widget.animation, m.settle);
        // No Opacity over glass. A faded layer above the panel would force a
        // saveLayer and the panel's own BackdropFilter would then sample that
        // empty layer instead of the page behind it: the glass reads as a flat
        // translucent fill, and the blur pops back when the fade lands
        // (reported 2026-12-12 as "半透明…动画结束后立刻变不透明并加模糊").
        // A glass pane fades itself; DshFadeBox paints straight through at 1.
        return Transform.translate(
          offset: widget.travel * (1 - shown),
          child: Transform.scale(
            scale: m.popFrom + (1 - m.popFrom) * shown,
            alignment: widget.alignment,
            child: DshFadeBox(
              opacity: _claim.glass ? 1 : _exit.left,
              child: child,
            ),
          ),
        );
      },
    );
  }
}
