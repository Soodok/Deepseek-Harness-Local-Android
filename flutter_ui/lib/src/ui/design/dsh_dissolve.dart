import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_tokens.dart';

/// How a dialog or floating panel leaves: it dissolves where it stands.
///
/// The old exit ran the entrance backwards: the panel shrank toward its
/// start scale with an accelerating curve, so it stayed almost opaque for
/// most of the exit and vanished in the last frame or two ("缩回去、最后一下
/// 突然没了"), and two panels shrinking and growing at once overlapped.
/// Now the entrance motion (scale, travel) is frozen at the frame the exit
/// begins, and the panel, its blur and the scrim fade out together, fast at
/// first and landing softly, so no frame is left for a snap.
abstract final class DshDissolve {
  static const duration = DshMotion.dissolveDuration;

  /// Share of the exit already faded, over the exit's time.
  static Curve get curve => const DshMotion().enter;

  /// The exit time for [motion]: zero when reduced motion is on.
  static Duration of(DshMotion motion) =>
      motion.slow == Duration.zero ? Duration.zero : duration;
}

/// Follows a route animation and remembers where it stood when its exit
/// began, so the exit starts from exactly what is on screen (closing in the
/// middle of the entrance does not jump) and can hold the entrance there.
class DshExitTracker {
  DshExitTracker(this.animation) {
    if (animation.status == AnimationStatus.reverse) _from = animation.value;
    animation.addStatusListener(_status);
  }

  final Animation<double> animation;
  double? _from;

  void _status(AnimationStatus status) {
    switch (status) {
      case AnimationStatus.reverse:
        // Fires in reverse() itself, before the first exit frame.
        _from ??= animation.value;
      case AnimationStatus.forward:
        _from = null;
      case AnimationStatus.completed:
      case AnimationStatus.dismissed:
        break;
    }
  }

  void dispose() => animation.removeStatusListener(_status);

  bool get exiting => _from != null;

  /// [animation]'s value, held where it was while the exit runs.
  double get held => _from ?? animation.value;

  /// 1 until the exit begins, then down to 0 along [DshDissolve.curve].
  double get left {
    final from = _from;
    if (from == null) return 1;
    if (from <= 0) return 0;
    final p = ((from - animation.value) / from).clamp(0.0, 1.0);
    return 1 - DshDissolve.curve.transform(p);
  }

  /// [left] as an animation, for widgets that listen.
  late final Animation<double> presence = _Presence(this);
}

class _Presence extends Animation<double>
    with AnimationWithParentMixin<double> {
  _Presence(this.tracker);

  final DshExitTracker tracker;

  @override
  Animation<double> get parent => tracker.animation;

  @override
  double get value => tracker.left;
}

/// Tells the glass pane of a popup how much of it is left during the exit.
///
/// Glass cannot sit under an [Opacity]: its BackdropFilter would sample the
/// empty fade layer instead of the page, and the blur would drop out in the
/// first exit frame. So the pane fades its own blur, fill and content (see
/// `GlassPanel`), and reports here that it did; a popup without glass is
/// faded as a whole by [DshPopIn]-style wrappers through [DshFadeBox].
class DshPanelPresence extends InheritedWidget {
  const DshPanelPresence({
    super.key,
    required this.presence,
    required this.claim,
    required super.child,
  });

  /// Covers a pane's own content, so a glass pane nested inside it does not
  /// fade a second time.
  const DshPanelPresence.consumed({super.key, required super.child})
    : presence = null,
      claim = null;

  final Animation<double>? presence;
  final DshGlassClaim? claim;

  /// The presence for the glass pane at [context], marking it as handled.
  /// Null outside a popup, or inside a pane that already fades.
  static Animation<double>? claimOf(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<DshPanelPresence>();
    scope?.claim?.glass = true;
    return scope?.presence;
  }

  @override
  bool updateShouldNotify(DshPanelPresence oldWidget) =>
      presence != oldWidget.presence || claim != oldWidget.claim;
}

/// Whether a glass pane inside a popup fades itself.
class DshGlassClaim {
  bool glass = false;
}

/// Opacity that paints its child directly at full opacity: no fade layer,
/// so a BackdropFilter below it keeps sampling the page. Below 1 it fades
/// like [Opacity]. The widget is in the tree at every value, so the subtree
/// keeps its State when a fade starts.
class DshFadeBox extends SingleChildRenderObjectWidget {
  const DshFadeBox({super.key, required this.opacity, super.child});

  final double opacity;

  @override
  DshRenderFadeBox createRenderObject(BuildContext context) =>
      DshRenderFadeBox(opacity);

  @override
  void updateRenderObject(BuildContext context, DshRenderFadeBox renderObject) {
    renderObject.opacity = opacity;
  }
}

class DshRenderFadeBox extends RenderProxyBox {
  DshRenderFadeBox(double opacity) : _alpha = _alphaOf(opacity);

  int _alpha;

  static int _alphaOf(double opacity) =>
      (opacity.clamp(0.0, 1.0) * 255).round();

  set opacity(double value) {
    final alpha = _alphaOf(value);
    if (alpha == _alpha) return;
    final composited = alwaysNeedsCompositing;
    final wasVisible = _alpha != 0;
    _alpha = alpha;
    if (composited != alwaysNeedsCompositing) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
    if (wasVisible != (_alpha != 0)) markNeedsSemanticsUpdate();
  }

  @override
  bool get alwaysNeedsCompositing =>
      child != null && _alpha > 0 && _alpha < 255;

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null || _alpha == 0) {
      layer = null;
      return;
    }
    if (_alpha == 255) {
      layer = null;
      context.paintChild(child, offset);
      return;
    }
    layer = context.pushOpacity(
      offset,
      _alpha,
      super.paint,
      oldLayer: layer as OpacityLayer?,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      _alpha != 0 && super.hitTestChildren(result, position: position);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (child != null && _alpha != 0) visitor(child!);
  }
}
