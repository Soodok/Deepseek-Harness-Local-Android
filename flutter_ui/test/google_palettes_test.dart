import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  tearDown(() => DshPalette.systemSeed = null);

  test('Google moods follow the Material 3 tonal scheme of their seed', () {
    for (final (mood, seed) in [
      (DshMood.gblue, const Color(0xFF1A73E8)),
      (DshMood.ggreen, const Color(0xFF1E8E3E)),
    ]) {
      for (final b in Brightness.values) {
        final scheme = ColorScheme.fromSeed(seedColor: seed, brightness: b);
        final c = DshPalette.colorsFor(mood, b);
        expect(c.paper, scheme.surface, reason: '$mood $b paper');
        expect(c.ice, scheme.primary, reason: '$mood $b accent');
        expect(c.ink, scheme.onSurface, reason: '$mood $b ink');
      }
    }
    final neutral = ColorScheme.fromSeed(
      seedColor: const Color(0xFF1A73E8),
      dynamicSchemeVariant: DynamicSchemeVariant.neutral,
    );
    expect(
      DshPalette.colorsFor(DshMood.gneutral, Brightness.light).paper,
      neutral.surface,
    );
  });

  test('minimal mood carries no hue except the error colour', () {
    for (final b in Brightness.values) {
      final c = DshPalette.colorsFor(DshMood.mono, b);
      for (final color in [
        c.ink, c.inkSoft, c.inkFaint, c.paper, c.paperDeep, c.surface,
        c.surfaceRaised, c.line, c.ice, c.sendBlue, c.sendBlueMuted,
        c.iceDeep, c.userWash, c.good, c.warn, c.thought, c.terminal, c.edit,
      ]) {
        expect(color.r, closeTo(color.g, .001), reason: '$b $color');
        expect(color.g, closeTo(color.b, .001), reason: '$b $color');
      }
      expect(c.bad.r, greaterThan(c.bad.g), reason: 'errors stay red');
    }
  });

  test('wallpaper mood uses the system seed, else the default palette', () {
    for (final b in Brightness.values) {
      expect(
        DshPalette.colorsFor(DshMood.system, b).paper,
        DshPalette.colorsFor(DshMood.mist, b).paper,
      );
    }
    DshPalette.systemSeed = const Color(0xFFB3261E);
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFFB3261E));
    final c = DshPalette.colorsFor(DshMood.system, Brightness.light);
    expect(c.paper, scheme.surface);
    expect(c.ice, scheme.primary);
  });

  test('wallpaper seed is parsed from the host colour string', () {
    expect(DshPalette.parseSeed('#1A73E8'), const Color(0xFF1A73E8));
    expect(DshPalette.parseSeed('nope'), isNull);
    expect(DshPalette.parseSeed(null), isNull);
  });
}
