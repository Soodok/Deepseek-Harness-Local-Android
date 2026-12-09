import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_surface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

BoxDecoration _decoration(WidgetTester tester) =>
    tester
            .widget<DecoratedBox>(
              find
                  .descendant(
                    of: find.byType(DshSurface),
                    matching: find.byType(DecoratedBox),
                  )
                  .first,
            )
            .decoration
        as BoxDecoration;

DshColors _palette(WidgetTester tester) =>
    DshPalette.of(tester.element(find.byType(DshSurface)));

void main() {
  const t = DshTokens.standard;

  testWidgets('card: md corners, surface fill, line border, 16 padding', (
    tester,
  ) async {
    await tester.pumpWidget(
      designHost(const Align(child: DshSurface(child: Text('c')))),
    );
    final d = _decoration(tester);
    expect(d.borderRadius, BorderRadius.circular(t.radius.md));
    expect(d.color, _palette(tester).surface);
    expect((d.border! as Border).top.color, _palette(tester).line);
    // The border only paints; the text sits the padding in from the edge.
    expect(
      tester.getTopLeft(find.text('c')) -
          tester.getTopLeft(find.byType(DshSurface)),
      Offset(t.space.cardPadding, t.space.cardPadding),
    );
  });

  testWidgets('the corners come from the theme, not a literal', (tester) async {
    // Negative control for the radius assertion above.
    await tester.pumpWidget(
      designHost(
        const DshSurface(child: Text('c')),
        tokens: const DshTokens(radius: DshRadii(md: 3)),
      ),
    );
    expect(_decoration(tester).borderRadius, BorderRadius.circular(3));
  });

  testWidgets('compact card pads 12', (tester) async {
    await tester.pumpWidget(
      designHost(
        const Align(child: DshSurface(compact: true, child: Text('c'))),
      ),
    );
    expect(
      tester.getTopLeft(find.text('c')).dx -
          tester.getTopLeft(find.byType(DshSurface)).dx,
      t.space.cardPaddingCompact,
    );
  });

  testWidgets('capsule: 36 high, fully round, 13 label', (tester) async {
    await tester.pumpWidget(
      designHost(
        Center(
          child: DshSurface.capsule(icon: Icons.terminal, label: '执行 3 条命令'),
        ),
      ),
    );
    expect(
      tester.getSize(find.byType(DshSurface)).height,
      DshSurface.capsuleHeight,
    );
    expect(
      _decoration(tester).borderRadius,
      BorderRadius.circular(t.radius.pill),
    );
    expect(
      tester.widget<Text>(find.text('执行 3 条命令')).style!.fontSize,
      t.text.label,
    );
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
  });

  testWidgets('inset: sm corners, deep paper, no border', (tester) async {
    await tester.pumpWidget(
      designHost(
        const DshSurface(kind: DshSurfaceKind.inset, child: Text('i')),
      ),
    );
    final d = _decoration(tester);
    expect(d.borderRadius, BorderRadius.circular(t.radius.sm));
    expect(d.color, _palette(tester).paperDeep);
    expect(d.border, isNull);
  });

  testWidgets('a state tints border and icon, never the fill', (tester) async {
    await tester.pumpWidget(
      designHost(
        const DshSurface(tone: DshTone.bad, child: Icon(Icons.error_outline)),
      ),
    );
    final p = _palette(tester);
    final d = _decoration(tester);
    expect((d.border! as Border).top.color, p.bad);
    expect(d.color, p.surface);
    expect(
      IconTheme.of(tester.element(find.byIcon(Icons.error_outline))).color,
      p.bad,
    );
    // Negative control: the neutral tone keeps the line colour.
    await tester.pumpWidget(
      designHost(const DshSurface(child: Icon(Icons.error_outline))),
    );
    expect((_decoration(tester).border! as Border).top.color, p.line);
  });

  testWidgets('a tappable surface sinks to 97.5 % while pressed', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      designHost(
        Center(
          child: DshSurface(onTap: () => taps++, child: const Text('tap')),
        ),
      ),
    );
    double scale() =>
        tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;
    expect(scale(), 1);
    final press = await tester.startGesture(tester.getCenter(find.text('tap')));
    await tester.pump();
    expect(scale(), t.motion.pressScale);
    expect(
      tester.widget<AnimatedScale>(find.byType(AnimatedScale)).duration,
      t.motion.fast,
    );
    await press.up();
    await tester.pumpAndSettle();
    expect(scale(), 1);
    expect(taps, 1);
  });

  testWidgets('a surface without onTap does not react to presses', (
    tester,
  ) async {
    // Negative control for the press test above.
    await tester.pumpWidget(
      designHost(const Center(child: DshSurface(child: Text('still')))),
    );
    expect(find.byType(AnimatedScale), findsNothing);
    expect(
      tester.getSemantics(find.text('still')),
      isNot(isSemantics(isButton: true)),
    );
  });

  testWidgets('a tappable surface is announced as a button', (tester) async {
    await tester.pumpWidget(
      designHost(
        Center(
          child: DshSurface(onTap: () {}, child: const Text('tap')),
        ),
      ),
    );
    expect(
      tester.getSemantics(find.text('tap')),
      isSemantics(isButton: true, hasTapAction: true),
    );
  });

  testWidgets('a tappable surface is named by what it says', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      designHost(
        Center(
          child: DshSurface(
            onTap: () {},
            child: const Column(
              mainAxisSize: MainAxisSize.min,
              children: [Text('report.pdf'), Text('打开选项')],
            ),
          ),
        ),
      ),
    );
    final label = tester.getSemantics(find.byType(DshSurface)).label;
    expect(label, contains('report.pdf'));
    expect(label, contains('打开选项'));
    semantics.dispose();
  });

  testWidgets('plain text in a card reads as body text in ink', (tester) async {
    await tester.pumpWidget(designHost(const DshSurface(child: Text('c'))));
    final style = DefaultTextStyle.of(tester.element(find.text('c'))).style;
    expect(style.fontSize, t.text.body);
    expect(style.color, _palette(tester).ink);
  });

  testWidgets('plain text in an inset reads as monospace', (tester) async {
    await tester.pumpWidget(
      designHost(
        const DshSurface(kind: DshSurfaceKind.inset, child: Text('\$ ls')),
      ),
    );
    final style = DefaultTextStyle.of(tester.element(find.text('\$ ls'))).style;
    expect(style.fontSize, t.text.mono);
    expect(style.fontFamily, DshSurface.monoFamily);
    // Negative control: a card does not switch to monospace.
    await tester.pumpWidget(designHost(const DshSurface(child: Text('c'))));
    expect(
      DefaultTextStyle.of(tester.element(find.text('c'))).style.fontFamily,
      isNot(DshSurface.monoFamily),
    );
  });

  testWidgets('a capsule in a denser rhythm takes its own height', (
    tester,
  ) async {
    await tester.pumpWidget(
      designHost(
        const Center(
          child: DshSurface(
            kind: DshSurfaceKind.capsule,
            height: 32,
            child: Text('row'),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(DshSurface)).height, 32);
    // Negative control: without it a capsule is the 36 default.
    await tester.pumpWidget(
      designHost(
        const Center(
          child: DshSurface(kind: DshSurfaceKind.capsule, child: Text('row')),
        ),
      ),
    );
    expect(
      tester.getSize(find.byType(DshSurface)).height,
      DshSurface.capsuleHeight,
    );
  });
}
