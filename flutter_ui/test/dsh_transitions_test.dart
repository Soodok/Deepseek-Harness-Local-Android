import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_transitions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

double _opacityOf(WidgetTester tester, String text) => tester
    .widget<Opacity>(
      find.ancestor(of: find.text(text), matching: find.byType(Opacity)).first,
    )
    .opacity;

double _dyOf(WidgetTester tester, String text) => tester
    .widget<Transform>(
      find
          .ancestor(of: find.text(text), matching: find.byType(Transform))
          .first,
    )
    .transform
    .getTranslation()
    .y;

void main() {
  const m = DshMotion();

  group('DshEnter', () {
    testWidgets('rises 6 dp and fades in over base with the enter curve', (
      tester,
    ) async {
      await tester.pumpWidget(designHost(const DshEnter(child: Text('a'))));
      expect(_opacityOf(tester, 'a'), 0);
      expect(_dyOf(tester, 'a'), m.rise);
      await tester.pump(m.base ~/ 2);
      expect(_opacityOf(tester, 'a'), closeTo(m.enter.transform(.5), .02));
      await tester.pump(m.base ~/ 2);
      expect(_opacityOf(tester, 'a'), 1);
      expect(_dyOf(tester, 'a'), 0);
    });

    testWidgets('a row still fading in is already readable', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        designHost(const DshEnter(child: Text('fresh card'))),
      );
      expect(_opacityOf(tester, 'fresh card'), 0);
      expect(find.bySemanticsLabel('fresh card'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('a settled row does not move', (tester) async {
      // Negative control for the test above.
      await tester.pumpWidget(
        designHost(const DshEnter(animate: false, child: Text('a'))),
      );
      expect(_opacityOf(tester, 'a'), 1);
      expect(_dyOf(tester, 'a'), 0);
    });

    testWidgets('reads its duration from the theme', (tester) async {
      await tester.pumpWidget(
        designHost(
          const DshEnter(child: Text('a')),
          tokens: const DshTokens(
            motion: DshMotion(base: Duration(milliseconds: 1000)),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 240));
      expect(_opacityOf(tester, 'a'), lessThan(1));
      await tester.pumpAndSettle();
    });

    testWidgets('reduce motion shows it at once', (tester) async {
      await tester.pumpWidget(
        designHost(const DshEnter(child: Text('a')), reduceMotion: true),
      );
      await tester.pump();
      expect(_opacityOf(tester, 'a'), 1);
    });

    testWidgets('only paint moves: the layout slot is final at once', (
      tester,
    ) async {
      await tester.pumpWidget(
        designHost(
          const Column(
            children: [
              DshEnter(child: SizedBox(height: 40, child: Text('a'))),
              Text('below'),
            ],
          ),
        ),
      );
      final settledTop = tester.getTopLeft(find.text('below')).dy;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('below')).dy, settledTop);
    });
  });

  testWidgets('dshStaggered: 40 ms apart, rows past the sixth come together', (
    tester,
  ) async {
    // Small steps: a delayed row's ticker starts on the first frame after
    // its timer fires, so one long pump would hide every delayed row.
    Future<void> advance(int ms) async {
      for (var i = 0; i < ms ~/ 10; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
    }

    await tester.pumpWidget(
      designHost(
        Builder(
          builder: (context) => Column(
            children: dshStaggered(context, [
              for (var i = 0; i < 8; i++) Text('r$i'),
            ]),
          ),
        ),
      ),
    );
    await advance(100);
    expect(_opacityOf(tester, 'r0'), greaterThan(0));
    expect(_opacityOf(tester, 'r2'), greaterThan(0));
    expect(_opacityOf(tester, 'r3'), 0);
    await advance(120);
    expect(_opacityOf(tester, 'r5'), greaterThan(0));
    expect(_opacityOf(tester, 'r7'), _opacityOf(tester, 'r5'));
    await tester.pumpAndSettle();
    expect(_opacityOf(tester, 'r7'), 1);
  });

  group('DshSwap', () {
    testWidgets('cross-fades a new key and eases the height', (tester) async {
      Widget at(String text, double height) => designHost(
        Align(
          alignment: Alignment.topLeft,
          child: DshSwap(
            swapKey: text,
            child: SizedBox(height: height, child: Text(text)),
          ),
        ),
      );
      await tester.pumpWidget(at('running', 20));
      await tester.pumpWidget(at('done', 60));
      await tester.pump(m.base ~/ 2);
      expect(find.text('running'), findsOneWidget);
      expect(find.text('done'), findsOneWidget);
      final mid = tester.getSize(find.byType(DshSwap)).height;
      expect(mid, inExclusiveRange(20, 60));
      await tester.pumpAndSettle();
      expect(find.text('running'), findsNothing);
      expect(tester.getSize(find.byType(DshSwap)).height, 60);
    });

    testWidgets('the same key updates in place', (tester) async {
      // Negative control: no cross-fade without a new key.
      Widget at(String text) =>
          designHost(DshSwap(swapKey: 'k', child: Text(text)));
      await tester.pumpWidget(at('one'));
      await tester.pumpWidget(at('two'));
      await tester.pump(m.base ~/ 2);
      expect(find.text('one'), findsNothing);
      expect(find.text('two'), findsOneWidget);
    });
  });

  group('DshReorderItem', () {
    testWidgets('a new item opens in; a removed one folds away, then reports', (
      tester,
    ) async {
      var hidden = 0;
      Widget at(bool visible) => designHost(
        Column(
          children: [
            DshReorderItem(
              visible: visible,
              animateIn: true,
              onHidden: () => hidden++,
              child: const SizedBox(height: 40, child: Text('item')),
            ),
          ],
        ),
      );
      await tester.pumpWidget(at(true));
      expect(tester.getSize(find.byType(DshReorderItem)).height, 0);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(DshReorderItem)).height, 40);
      await tester.pumpWidget(at(false));
      await tester.pump(m.exitOf(m.base) ~/ 2);
      expect(
        tester.getSize(find.byType(DshReorderItem)).height,
        inExclusiveRange(0, 40),
      );
      expect(hidden, 0);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(DshReorderItem)).height, 0);
      expect(hidden, 1);
    });

    testWidgets('an item already there starts open', (tester) async {
      // Negative control for the opening above.
      await tester.pumpWidget(
        designHost(
          const Column(
            children: [
              DshReorderItem(
                visible: true,
                child: SizedBox(height: 40, child: Text('item')),
              ),
            ],
          ),
        ),
      );
      expect(tester.getSize(find.byType(DshReorderItem)).height, 40);
    });
  });

  testWidgets('dshReorderProxy lifts the dragged row to 103 %', (tester) async {
    final lift = AnimationController(vsync: const TestVSync(), value: 0);
    addTearDown(lift.dispose);
    await tester.pumpWidget(
      designHost(
        Builder(
          builder: (context) => dshReorderProxy(const Text('row'), 0, lift),
        ),
      ),
    );
    double scale() => tester
        .widget<Transform>(
          find
              .ancestor(of: find.text('row'), matching: find.byType(Transform))
              .first,
        )
        .transform
        .getMaxScaleOnAxis();
    // Negative control: at rest the proxy is not scaled.
    expect(scale(), 1);
    lift.value = 1;
    await tester.pump();
    expect(scale(), closeTo(m.liftScale, 1e-6));
  });
}
