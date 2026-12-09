import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

void main() {
  const t = DshTokens.standard;

  test('radii, spacing and type follow the spec tables', () {
    expect(
      [t.radius.xs, t.radius.sm, t.radius.md, t.radius.lg],
      [6, 10, 16, 28],
    );
    expect(t.radius.pill, greaterThanOrEqualTo(500));
    expect(
      [
        t.space.s4,
        t.space.s8,
        t.space.s12,
        t.space.s16,
        t.space.s20,
        t.space.s24,
      ],
      [4, 8, 12, 16, 20, 24],
    );
    expect(
      [
        t.space.cardPadding,
        t.space.cardPaddingCompact,
        t.space.rowGap,
        t.space.sectionGap,
      ],
      [16, 12, 8, 20],
    );
    expect(
      [
        t.text.panelTitle,
        t.text.cardTitle,
        t.text.body,
        t.text.label,
        t.text.meta,
        t.text.mono,
      ],
      [20, 16, 15, 13, 12, 13],
    );
    expect([t.text.regular, t.text.strong], [FontWeight.w400, FontWeight.w600]);
  });

  test('durations, exit time and stagger follow the spec', () {
    final m = t.motion;
    expect(
      [m.fast, m.base, m.slow],
      const [
        Duration(milliseconds: 150),
        Duration(milliseconds: 240),
        Duration(milliseconds: 360),
      ],
    );
    expect(m.exitOf(m.slow), const Duration(milliseconds: 252));
    expect(m.exitOf(m.base), const Duration(milliseconds: 168));
    expect(
      [
        for (final i in [0, 1, 5, 6, 9]) m.staggerDelay(i).inMilliseconds,
      ],
      [0, 40, 200, 200, 200],
    );
    expect(m.caretBlink, const Duration(milliseconds: 530));
    expect(m.shimmer, const Duration(milliseconds: 1400));
    expect(m.breathe, const Duration(milliseconds: 1200));
    expect(
      [DshWaits.notice, DshWaits.stalledFrame, DshWaits.marqueePause],
      const [
        Duration(milliseconds: 1600),
        Duration(milliseconds: 500),
        Duration(milliseconds: 1500),
      ],
    );
    expect(
      [m.popFrom, m.pressScale, m.liftScale, m.rise, m.travel],
      [0.92, 0.975, 1.03, 6, 8],
    );
  });

  test('settle overshoots about 4 % and lands; enter and exit never overshoot', () {
    final m = t.motion;
    double peak(Curve c) =>
        [for (var i = 0; i <= 1000; i++) c.transform(i / 1000)]
            .reduce((a, b) => a > b ? a : b);
    expect(peak(m.settle), inInclusiveRange(1.03, 1.05));
    expect(m.settle.transform(1), 1);
    // Negative control: the same probe reads no overshoot on the plain curves.
    expect(peak(m.enter), 1);
    expect(peak(m.exit), 1);
  });

  test(
    'shown() runs the given curve in and accelerates away on the way out',
    () {
      final m = t.motion;
      final c = AnimationController(
        vsync: const TestVSync(),
        duration: const Duration(seconds: 1),
        value: .5,
      );
      addTearDown(c.dispose);
      c.forward();
      expect(m.shown(c, m.settle), closeTo(m.settle.transform(.5), 1e-9));
      c.reverse();
      // Halfway through the exit the panel is still mostly there: the exit
      // starts slow and speeds up. (easeInCubic is a cubic Bézier, not t^3.)
      expect(m.shown(c, m.settle), closeTo(1 - m.exit.transform(.5), 1e-9));
      expect(m.shown(c, m.settle), greaterThan(.8));
      expect((m.exitReverse as FlippedCurve).curve, same(m.exit));
    },
  );

  test('the app themes carry the tokens; a bare theme does not', () {
    expect(DshTheme.light().extension<DshTokens>(), same(DshTokens.standard));
    expect(DshTheme.dark().extension<DshTokens>(), same(DshTokens.standard));
    // Negative control: the probe can tell a theme without them.
    expect(ThemeData().extension<DshTokens>(), isNull);
  });

  testWidgets('of() falls back to the standard tokens without the extension', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(theme: ThemeData(), home: const Text('x')),
    );
    expect(
      tokensAt(tester, find.text('x')).motion.base,
      const Duration(milliseconds: 240),
    );
  });

  testWidgets('of() reads an overriding theme', (tester) async {
    await tester.pumpWidget(
      designHost(
        const Text('x'),
        tokens: const DshTokens(
          motion: DshMotion(base: Duration(milliseconds: 999)),
        ),
      ),
    );
    expect(
      tokensAt(tester, find.text('x')).motion.base,
      const Duration(milliseconds: 999),
    );
  });

  testWidgets('reduce motion zeroes every transition and stops loops', (
    tester,
  ) async {
    await tester.pumpWidget(designHost(const Text('x'), reduceMotion: true));
    final m = tokensAt(tester, find.text('x')).motion;
    expect([
      m.fast,
      m.base,
      m.slow,
      m.stagger,
      m.exitOf(m.slow),
    ], everyElement(Duration.zero));
    expect(m.loops, isFalse);
    // Negative control: the same host without the switch keeps them.
    await tester.pumpWidget(designHost(const Text('x')));
    final n = tokensAt(tester, find.text('x')).motion;
    expect(n.base, const Duration(milliseconds: 240));
    expect(n.loops, isTrue);
  });
}
