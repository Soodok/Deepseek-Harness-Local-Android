import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../theme/dsh_theme.dart';

/// Resolved glass material for one brightness. Values follow the same physical
/// model as the reference (blurred backdrop → translucent fill → hairline +
/// top rim highlight → shadow drawn only outside the shape), but the painting
/// is written here against Flutter's public [BackdropFilter]/[ImageFilter] API.
@immutable
class DshGlassStyle {
  const DshGlassStyle({
    required this.fill,
    required this.fallbackFill,
    required this.hairline,
    required this.rim,
    required this.blurSigma,
    required this.saturation,
    required this.shadows,
  });

  /// Fill used while the backdrop is visible through the blur.
  final Color fill;

  /// Near-opaque fill used when blur is off (reduce motion / high contrast).
  final Color fallbackFill;

  /// 0.5–1dp edge stroke that defines the pane on any background.
  final Color hairline;
  final Color rim;

  /// Gaussian blur radius in logical pixels; 0 disables the backdrop filter.
  final double blurSigma;
  final double saturation;
  final List<BoxShadow> shadows;

  bool get blurs => blurSigma > 0;

  /// One deliberate tier: floating chrome (top bar, composer, sheets).
  static DshGlassStyle resolve(
    BuildContext context, {
    double scale = 1,
    bool composer = false,
  }) {
    final palette = DshPalette.of(context);
    final light = Theme.of(context).brightness == Brightness.light;
    // Shadows carry a cool blue-black rather than neutral black: a neutral
    // drop shadow on a cool page reads as dirt, a tinted one as depth. Dark
    // mode keeps it lighter and closer, since a heavy halo on a dark page
    // turns the floating bar into a smudge instead of lifting it.
    final ink = light ? const Color(0xFF0B152D) : const Color(0xFF03060D);
    if (composer) {
      // The composer floats over the transcript rather than sitting in its own
      // band, so it needs the lift that separation used to give it: one soft
      // shadow, no second hairline ring.
      return DshGlassStyle(
        fill: palette.surface.withValues(alpha: .34),
        fallbackFill: palette.surface.withValues(alpha: .97),
        hairline: Colors.transparent,
        rim: Colors.white.withValues(alpha: light ? .55 : .16),
        blurSigma: 8 * scale,
        saturation: 1,
        shadows: [
          BoxShadow(
            color: ink.withValues(alpha: light ? .09 : .30),
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      );
    }
    return light
        ? DshGlassStyle(
            fill: palette.surface.withValues(alpha: .62),
            fallbackFill: palette.surface.withValues(alpha: .97),
            hairline: ink.withValues(alpha: .10),
            rim: Colors.white.withValues(alpha: .82),
            blurSigma: 16 * scale,
            saturation: 1.12,
            shadows: [
              BoxShadow(
                color: ink.withValues(alpha: .08),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
              BoxShadow(
                color: ink.withValues(alpha: .05),
                blurRadius: 2,
                offset: const Offset(0, 1),
              ),
            ],
          )
        : DshGlassStyle(
            fill: palette.surface.withValues(alpha: .58),
            fallbackFill: palette.surface.withValues(alpha: .97),
            hairline: Colors.white.withValues(alpha: .12),
            rim: Colors.white.withValues(alpha: .16),
            blurSigma: 16 * scale,
            saturation: 1.06,
            shadows: [
              BoxShadow(
                color: ink.withValues(alpha: .26),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
              BoxShadow(
                color: ink.withValues(alpha: .16),
                blurRadius: 2,
                offset: const Offset(0, 1),
              ),
            ],
          );
  }
}

abstract final class DshPanelShape {
  static const row = RoundedSuperellipseBorder(
    borderRadius: BorderRadius.all(Radius.circular(16)),
  );
}

/// Route bounds and system-bar clearance for detached glass sheets.
class FloatingSheetInsets extends StatelessWidget {
  const FloatingSheetInsets({super.key, required this.child});

  static const constraints = BoxConstraints(maxWidth: 560);
  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    left: false,
    right: false,
    minimum: const EdgeInsets.fromLTRB(12, 8, 12, 14),
    child: child,
  );
}

/// A bounded floating pane over scrolling content.
///
/// The subtree keeps its element and State when the material changes: editors,
/// focus and scroll offsets survive a reduce-motion or theme switch.
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.radius = 28,
    this.blurScale = 1,
    this.composerGlass = false,
    this.showShadow = true,
  });

  final Widget child;
  final double radius;
  final double blurScale;
  final bool composerGlass;
  final bool showShadow;

  @override
  Widget build(BuildContext context) {
    final style = DshGlassStyle.resolve(
      context,
      scale: blurScale,
      composer: composerGlass,
    );
    final highContrast = MediaQuery.highContrastOf(context);
    final calm = MediaQuery.disableAnimationsOf(context) || highContrast;
    final useBlur = !calm && style.blurs;
    final borderRadius = BorderRadius.circular(radius);
    final fill = highContrast
        ? DshPalette.of(context).surface
        : useBlur
        ? style.fill
        : style.fallbackFill;

    // The widget structure is identical for both materials so switching to the
    // calm fallback keeps every descendant's element, State, focus and scroll
    // offset.
    final pane = ClipRSuperellipse(
      borderRadius: borderRadius,
      child: BackdropFilter(
        enabled: useBlur,
        filter: ui.ImageFilter.compose(
          outer: ui.ColorFilter.matrix(_saturate(style.saturation)),
          inner: ui.ImageFilter.blur(
            sigmaX: style.blurSigma,
            sigmaY: style.blurSigma,
          ),
        ),
        child: CustomPaint(
          foregroundPainter: _GlassEdgePainter(
            borderRadius: borderRadius,
            hairline: highContrast
                ? DshPalette.of(context).ink.withValues(alpha: .55)
                : style.hairline,
            rim: highContrast ? Colors.transparent : style.rim,
          ),
          child: ColoredBox(color: fill, child: child),
        ),
      ),
    );
    return CustomPaint(
      key: const ValueKey('glass-panel'),
      painter: _GlassShadowPainter(
        borderRadius: borderRadius,
        shadows: showShadow ? style.shadows : const [],
      ),
      child: pane,
    );
  }

  /// Luminance-preserving saturation matrix (Rec. 709 weights).
  static List<double> _saturate(double s) {
    final r = 0.2126 * (1 - s);
    final g = 0.7152 * (1 - s);
    final b = 0.0722 * (1 - s);
    return <double>[
      r + s, g, b, 0, 0, //
      r, g + s, b, 0, 0, //
      r, g, b + s, 0, 0, //
      0, 0, 0, 1, 0, //
    ];
  }
}

/// Hairline with a brighter top rim and a softer reflection on the bottom.
class _GlassEdgePainter extends CustomPainter {
  const _GlassEdgePainter({
    required this.borderRadius,
    required this.hairline,
    required this.rim,
  });

  final BorderRadius borderRadius;
  final Color hairline;
  final Color rim;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    const width = .8;
    final outline = borderRadius.toRSuperellipse(rect).deflate(width / 2);
    if (hairline.a > 0) {
      canvas.drawRSuperellipse(
        outline,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = hairline,
      );
    }
    if (rim.a > 0) {
      final clear = rim.withValues(alpha: 0);
      canvas.drawRSuperellipse(
        outline,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              rim,
              clear,
              clear,
              rim.withValues(alpha: rim.a * .35),
            ],
            stops: const [0, .38, .72, 1],
          ).createShader(rect),
      );
    }
  }

  @override
  bool shouldRepaint(_GlassEdgePainter old) =>
      old.borderRadius != borderRadius ||
      old.hairline != hairline ||
      old.rim != rim;
}

/// Shadows are clipped to the shape's exterior: a shadow painted underneath a
/// translucent pane would show through the glass and be blurred into grey.
class _GlassShadowPainter extends CustomPainter {
  const _GlassShadowPainter({
    required this.borderRadius,
    required this.shadows,
  });

  final BorderRadius borderRadius;
  final List<BoxShadow> shadows;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || shadows.isEmpty) return;
    final rect = Offset.zero & size;
    var extent = 0.0;
    for (final s in shadows) {
      extent = math.max(
        extent,
        s.blurRadius * 2 + s.spreadRadius.abs() + s.offset.distance,
      );
    }
    final outline = borderRadius.toRSuperellipse(rect);
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(rect.inflate(extent + 2))
      ..addRSuperellipse(outline);
    canvas.save();
    canvas.clipPath(outside);
    for (final s in shadows) {
      canvas.drawRSuperellipse(
        outline.shift(s.offset).inflate(s.spreadRadius),
        s.toPaint(),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlassShadowPainter old) =>
      old.borderRadius != borderRadius || old.shadows != shadows;
}

/// Page backdrop the glass panes sample: a vertical wash plus two soft glows,
/// so the blur has real content behind it instead of a flat color.
class DshBackdrop extends StatelessWidget {
  const DshBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final light = Theme.of(context).brightness == Brightness.light;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(
              palette.ice.withValues(alpha: light ? .10 : .14),
              palette.paper,
            ),
            palette.paper,
            Color.alphaBlend(
              palette.iceDeep.withValues(alpha: light ? .07 : .10),
              palette.paper,
            ),
          ],
          stops: const [0, .55, 1],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            key: const ValueKey('backdrop-glow-top'),
            top: -120,
            right: -80,
            child: _Glow(
              color: palette.ice.withValues(alpha: light ? .16 : .22),
              size: 340,
            ),
          ),
          Positioned(
            key: const ValueKey('backdrop-glow-bottom'),
            bottom: -140,
            left: -100,
            child: _Glow(
              color: palette.iceDeep.withValues(alpha: light ? .12 : .18),
              size: 380,
            ),
          ),
          Positioned.fill(child: child),
        ],
      ),
    );
  }
}

class _Glow extends StatelessWidget {
  const _Glow({required this.color, required this.size});
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
      ),
    ),
  );
}
