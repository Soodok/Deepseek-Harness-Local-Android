import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

Future<void> _open(
  WidgetTester tester, {
  DshTokens? tokens,
  Widget Function(BuildContext, ScrollController)? builder,
}) async {
  await tester.pumpWidget(
    designHost(
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showDshSheet<void>(
            context,
            title: '改动',
            subtitle: '共 1 个文件',
            builder:
                builder ??
                (context, controller) => ListView(
                  controller: controller,
                  children: [for (var i = 0; i < 40; i++) Text('line $i')],
                ),
          ),
          child: const Text('open'),
        ),
      ),
      tokens: tokens,
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

double _sheetHeight(WidgetTester tester) =>
    tester.getSize(find.byType(DshSheet)).height;

double _screen(WidgetTester tester) =>
    tester.view.physicalSize.height / tester.view.devicePixelRatio;

void main() {
  const t = DshTokens.standard;

  testWidgets('opens at half the screen with a 20 title and a 13 subtitle', (
    tester,
  ) async {
    await _open(tester);
    expect(_sheetHeight(tester), closeTo(_screen(tester) * DshSheet.half, 1));
    expect(
      tester.widget<Text>(find.text('改动')).style!.fontSize,
      t.text.panelTitle,
    );
    expect(
      tester.widget<Text>(find.text('共 1 个文件')).style!.fontSize,
      t.text.label,
    );
  });

  testWidgets('a long-reading sheet opens taller, and still drags to full', (
    tester,
  ) async {
    await tester.pumpWidget(
      designHost(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showDshSheet<void>(
              context,
              title: '改动',
              initialSize: .75,
              builder: (context, c) => ListView(controller: c),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(_sheetHeight(tester), closeTo(_screen(tester) * .75, 1));
    await tester.drag(find.text('改动'), Offset(0, -_screen(tester) * .3));
    await tester.pumpAndSettle();
    expect(_sheetHeight(tester), closeTo(_screen(tester), 1));
    // Negative control: the default opens at half, shorter than .75.
    expect(DshSheet.half, lessThan(.75));
  });

  testWidgets('the title size comes from the theme', (tester) async {
    // Negative control for the size assertion above.
    await _open(
      tester,
      tokens: const DshTokens(text: DshTypeScale(panelTitle: 22)),
    );
    expect(tester.widget<Text>(find.text('改动')).style!.fontSize, 22);
  });

  testWidgets('slides in over slow with the enter curve, out faster', (
    tester,
  ) async {
    await _open(tester);
    final route =
        ModalRoute.of(tester.element(find.byType(DshSheet)))!
            as ModalBottomSheetRoute<void>;
    final style = route.sheetAnimationStyle!;
    expect(style.duration, t.motion.slow);
    expect(style.reverseDuration, t.motion.exitOf(t.motion.slow));
    expect(style.curve, same(t.motion.enter));
    expect((style.reverseCurve! as FlippedCurve).curve, same(t.motion.exit));
  });

  testWidgets('the close button closes it', (tester) async {
    await _open(tester);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byType(DshSheet), findsNothing);
  });

  testWidgets('dragging the header up opens it to full height', (tester) async {
    await _open(tester);
    await tester.drag(find.text('改动'), Offset(0, -_screen(tester) * .45));
    await tester.pumpAndSettle();
    expect(_sheetHeight(tester), closeTo(_screen(tester), 1));
  });

  testWidgets('dragging the header down closes it', (tester) async {
    await _open(tester);
    await tester.drag(find.text('改动'), Offset(0, _screen(tester) * .3));
    await tester.pumpAndSettle();
    expect(find.byType(DshSheet), findsNothing);
  });

  testWidgets('a small header drag snaps back to half', (tester) async {
    // Negative control for the two drags above.
    await _open(tester);
    await tester.drag(find.text('改动'), Offset(0, -_screen(tester) * .05));
    await tester.pumpAndSettle();
    expect(_sheetHeight(tester), closeTo(_screen(tester) * DshSheet.half, 1));
  });

  group('DshSheetPager', () {
    testWidgets('a page under another keeps its state, out of sight', (
      tester,
    ) async {
      await _open(
        tester,
        builder: (context, _) => DshSheetPager(
          root: _Counter(
            onOpen: (context) =>
                DshSheetPager.of(context)
                    .push(const Center(child: Text('diff of b.txt'))),
          ),
        ),
      );
      await tester.tap(find.text('count 0'));
      await tester.pump();
      await tester.tap(find.text('count 1'));
      await tester.pump();
      await tester.tap(find.text('open page'));
      await tester.pumpAndSettle();
      // Still mounted (state kept) but offstage: not seen, not tappable.
      expect(find.text('count 2'), findsNothing);
      expect(find.text('count 2', skipOffstage: false), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('count 2'), findsOneWidget);
    });

    Future<void> openPager(WidgetTester tester) => _open(
      tester,
      builder: (context, _) => DshSheetPager(
        root: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                DshSheetPager.of(context)
                    .push(const Center(child: Text('diff of b.txt'))),
            child: const Text('b.txt'),
          ),
        ),
      ),
    );

    double incomingDx(WidgetTester tester, String text) => tester
        .widget<SlideTransition>(
          find
              .ancestor(
                of: find.text(text),
                matching: find.byType(SlideTransition),
              )
              .first,
        )
        .position
        .value
        .dx;

    testWidgets('a page slides in from the right while the old one fades', (
      tester,
    ) async {
      await openPager(tester);
      await tester.tap(find.text('b.txt'));
      await tester.pump();
      await tester.pump(t.motion.base ~/ 2);
      expect(find.text('b.txt'), findsOneWidget);
      expect(incomingDx(tester, 'diff of b.txt'), greaterThan(0));
      await tester.pumpAndSettle();
      expect(find.text('b.txt'), findsNothing);
    });

    testWidgets('back returns a page, from the left, and keeps the sheet', (
      tester,
    ) async {
      await openPager(tester);
      await tester.tap(find.text('b.txt'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(t.motion.base ~/ 2);
      expect(incomingDx(tester, 'b.txt'), lessThan(0));
      await tester.pumpAndSettle();
      expect(find.text('b.txt'), findsOneWidget);
      expect(find.byType(DshSheet), findsOneWidget);
      // Negative control: on the first page back closes the sheet.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(DshSheet), findsNothing);
    });
  });
}

class _Counter extends StatefulWidget {
  const _Counter({required this.onOpen});

  final void Function(BuildContext context) onOpen;

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int _count = 0;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      TextButton(
        onPressed: () => setState(() => _count++),
        child: Text('count $_count'),
      ),
      TextButton(
        onPressed: () => widget.onOpen(context),
        child: const Text('open page'),
      ),
    ],
  );
}
