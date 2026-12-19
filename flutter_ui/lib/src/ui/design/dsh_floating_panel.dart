import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_tokens.dart';
import '../glass_panel.dart';
import 'dsh_popup_route.dart';

enum DshPanelSide { below, above }

abstract final class DshFloatingPanel {
  /// A panel is never narrower than this, whatever its anchor: rows stay on
  /// one line under a small button.
  static const minWidth = 280.0;
}

/// The panel on screen, if any: only one floats at a time.
DshPopupRoute<Object?>? _openPanel;

/// Closes the panel on screen before another opens. On top it dissolves
/// (same null result as before); covered by something else it goes at once.
/// It used to be removed in one frame, so the old panel blinked out under
/// the new one.
void _closePrevious() {
  final previous = _openPanel;
  if (previous == null || !previous.isActive) return;
  final navigator = previous.navigator;
  if (navigator == null) return;
  if (previous.isCurrent) {
    navigator.pop();
  } else {
    navigator.removeRoute(previous);
  }
}

/// Floats a glass panel for a quick choice or a glance, as wide as [anchor]
/// (at least [DshFloatingPanel.minWidth], kept inside the screen) and
/// [DshMotion.travel] from it on [side]. An outside tap or back closes
/// it; opening another closes this one first. Lay rows out with
/// `dshStaggered` so they enter one after another.
Future<T?> showDshFloatingPanel<T>(
  BuildContext context, {
  required Rect anchor,
  DshPanelSide side = DshPanelSide.below,
  required WidgetBuilder builder,
}) {
  final navigator = Navigator.of(context);
  final motion = DshTokens.of(context).motion;
  _closePrevious();
  final below = side == DshPanelSide.below;
  final route = DshPopupRoute<T>(
    motion: motion,
    pageBuilder: (context) =>
        _PanelPlacement(anchor: anchor, side: side, builder: builder),
    transition: (context, animation, child) => DshPopIn(
      animation: animation,
      travel: Offset(0, below ? -motion.travel : motion.travel),
      alignment: below ? Alignment.topCenter : Alignment.bottomCenter,
      child: child,
    ),
  );
  _openPanel = route;
  return navigator.push(route);
}

/// A glass panel resting at the bottom of the screen, for menus opened from
/// the composer or another bottom control (attachments, model, permission,
/// runtime, subagents). Same motion and rules as [showDshFloatingPanel]: it
/// rises [DshMotion.travel] and grows in, an outside tap or back closes it,
/// and only one panel floats at a time. [builder] returns the whole panel,
/// usually a `FloatingSheetInsets` around a `GlassPanel`.
Future<T?> showDshBottomPanel<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) {
  final navigator = Navigator.of(context);
  final motion = DshTokens.of(context).motion;
  _closePrevious();
  final route = DshPopupRoute<T>(
    motion: motion,
    pageBuilder: (context) => SafeArea(
      bottom: false,
      child: Padding(
        // A field in the panel keeps it above the keyboard.
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: FloatingSheetInsets.constraints,
            child: Material(
              type: MaterialType.transparency,
              child: builder(context),
            ),
          ),
        ),
      ),
    ),
    transition: (context, animation, child) => DshPopIn(
      animation: animation,
      travel: Offset(0, motion.travel),
      alignment: Alignment.bottomCenter,
      child: child,
    ),
  );
  _openPanel = route;
  return navigator.push(route);
}

class _PanelPlacement extends StatelessWidget {
  const _PanelPlacement({
    required this.anchor,
    required this.side,
    required this.builder,
  });

  final Rect anchor;
  final DshPanelSide side;
  final WidgetBuilder builder;

  /// A panel squeezed by the screen edge still shows this much.
  static const minHeight = 120.0;

  @override
  Widget build(BuildContext context) {
    final t = DshTokens.of(context);
    final screen = MediaQuery.sizeOf(context);
    final gap = t.motion.travel;
    final below = side == DshPanelSide.below;
    final room = below
        ? screen.height - anchor.bottom - gap - t.space.s24
        : anchor.top - gap - t.space.s24;
    // The panel keeps a screen margin, but never a wider one than its anchor
    // already has: a full-width header keeps its panel exactly as wide.
    final edgeLeft = math.max(0.0, math.min(t.space.s16, anchor.left));
    final edgeRight = math.max(
      0.0,
      math.min(t.space.s16, screen.width - anchor.right),
    );
    final width = math.min(
      math.max(anchor.width, DshFloatingPanel.minWidth),
      screen.width - edgeLeft - edgeRight,
    );
    final left = anchor.left.clamp(edgeLeft, screen.width - edgeRight - width);
    return Stack(
      children: [
        Positioned(
          left: left,
          width: width,
          top: below ? anchor.bottom + gap : null,
          bottom: below ? null : screen.height - anchor.top + gap,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: math.max(room, minHeight)),
            // The shadow may spread to the sides and away from the anchor, but
            // never back over it: a panel under the top bar used to cast its
            // shadow up across the bar.
            child: ClipRect(
              clipper: _AwayFromAnchor(below: below),
              // Ink lands on a Material inside the glass, above its fill.
              child: GlassPanel(
                radius: t.radius.lg,
                child: Material(
                  type: MaterialType.transparency,
                  child: builder(context),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Clips at the edge facing the anchor only; elsewhere leaves room for the
/// glass shadow.
class _AwayFromAnchor extends CustomClipper<Rect> {
  const _AwayFromAnchor({required this.below});
  final bool below;
  static const _room = 48.0;

  @override
  Rect getClip(Size size) => below
      ? Rect.fromLTRB(-_room, 0, size.width + _room, size.height + _room)
      : Rect.fromLTRB(-_room, -_room, size.width + _room, size.height);

  @override
  bool shouldReclip(_AwayFromAnchor old) => old.below != below;
}
