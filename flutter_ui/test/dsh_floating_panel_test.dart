import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_floating_panel.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_popup_route.dart';
import 'package:dsh_native_chat/src/ui/glass_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

const _anchor = Rect.fromLTWH(20, 100, 300, 48);

Widget _opener(
  void Function(BuildContext context) open, {
  bool reduceMotion = false,
}) => designHost(
  Builder(
    builder: (context) => Align(
      alignment: Alignment.bottomCenter,
      child: TextButton(
        onPressed: () => open(context),
        child: const Text('open'),
      ),
    ),
  ),
  reduceMotion: reduceMotion,
);

void _openBelow(BuildContext context, [String body = 'panel']) =>
    showDshFloatingPanel<void>(
      context,
      anchor: _anchor,
      builder: (_) => SizedBox(height: 80, child: Text(body)),
    );

void main() {
  const m = DshMotion();

  testWidgets('sits 8 dp under its anchor, as wide as it', (tester) async {
    await tester.pumpWidget(_opener(_openBelow));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byType(GlassPanel));
    expect(rect.topLeft, Offset(_anchor.left, _anchor.bottom + m.travel));
    expect(rect.width, _anchor.width);
  });

  testWidgets('above its anchor when asked', (tester) async {
    // Negative control for the placement above.
    await tester.pumpWidget(
      _opener(
        (context) => showDshFloatingPanel<void>(
          context,
          anchor: _anchor.shift(const Offset(0, 300)),
          side: DshPanelSide.above,
          builder: (_) => const SizedBox(height: 80, child: Text('panel')),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byType(GlassPanel)).bottom,
      _anchor.top + 300 - m.travel,
    );
  });

  testWidgets('comes in over slow with the settle overshoot, leaves faster', (
    tester,
  ) async {
    await tester.pumpWidget(_opener(_openBelow));
    await tester.tap(find.text('open'));
    await tester.pump();
    final route = ModalRoute.of(tester.element(find.text('panel')))!;
    expect(route, isA<DshPopupRoute<void>>());
    expect(route.transitionDuration, m.slow);
    expect(route.reverseTransitionDuration, m.exitOf(m.slow));
    expect(
      tester.getRect(find.byType(GlassPanel)).width,
      lessThan(_anchor.width),
    );
    // At ~64 % of the time the settle curve is at its ~4 % peak: the panel
    // is a hair wider than it ends.
    await tester.pump(m.slow * .64);
    expect(
      tester.getRect(find.byType(GlassPanel)).width,
      greaterThan(_anchor.width),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(GlassPanel)).width, _anchor.width);
  });

  testWidgets('reduce motion: in place on the first frame, no overshoot', (
    tester,
  ) async {
    // Negative control for the motion test above.
    await tester.pumpWidget(_opener(_openBelow, reduceMotion: true));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump();
    expect(tester.getRect(find.byType(GlassPanel)).width, _anchor.width);
  });

  testWidgets('an outside tap closes it', (tester) async {
    await tester.pumpWidget(_opener(_openBelow));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('panel'), findsNothing);
  });

  testWidgets('back closes it', (tester) async {
    await tester.pumpWidget(_opener(_openBelow));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('panel'), findsNothing);
  });

  testWidgets('opening a second panel closes the first', (tester) async {
    late BuildContext host;
    await tester.pumpWidget(
      _opener((context) {
        host = context;
        _openBelow(context, 'A');
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    _openBelow(host, 'B');
    await tester.pumpAndSettle();
    expect(find.text('A'), findsNothing);
    expect(find.text('B'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('A'), findsNothing);
    expect(find.text('B'), findsNothing);
  });

  testWidgets('two raw popup routes do stack', (tester) async {
    // Negative control: the probe above can see a panel left underneath.
    late BuildContext host;
    await tester.pumpWidget(_opener((context) => host = context));
    await tester.tap(find.text('open'));
    DshPopupRoute<void> raw(String text) => DshPopupRoute<void>(
      motion: m,
      pageBuilder: (_) => Center(child: Text(text)),
      transition: (_, _, child) => child,
    );
    Navigator.of(host).push(raw('A'));
    Navigator.of(host).push(raw('B'));
    await tester.pumpAndSettle();
    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
  });

  testWidgets('a narrow anchor still gets a readable panel, on screen', (
    tester,
  ) async {
    Future<Rect> openAt(Rect anchor) async {
      await tester.pumpWidget(
        _opener(
          (context) => showDshFloatingPanel<void>(
            context,
            anchor: anchor,
            builder: (_) => const SizedBox(height: 80, child: Text('panel')),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byType(GlassPanel));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      return rect;
    }

    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    const inset = 16.0;
    // A small button in the middle: the panel widens around its left edge.
    var rect = await openAt(const Rect.fromLTWH(200, 100, 80, 40));
    expect(rect.width, DshFloatingPanel.minWidth);
    expect(rect.left, 200);
    // A small button at the right edge: the panel shifts left to stay inside.
    rect = await openAt(Rect.fromLTWH(screen.width - 50, 100, 30, 40));
    expect(rect.width, DshFloatingPanel.minWidth);
    expect(rect.right, screen.width - inset);
    // Negative control: a wide anchor keeps its own width and left edge.
    rect = await openAt(_anchor);
    expect(rect.width, _anchor.width);
    expect(rect.left, _anchor.left);
    // A header closer to the edges than the panel margin keeps its panel
    // exactly as wide as itself.
    final header = Rect.fromLTWH(8, 100, screen.width - 16, 48);
    rect = await openAt(header);
    expect(rect.left, header.left);
    expect(rect.width, header.width);
  });

  testWidgets('row ink lands inside the glass, above its fill', (tester) async {
    await tester.pumpWidget(_opener(_openBelow));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // The nearest Material above the content is the one splashes paint on;
    // outside the glass, the glass fill would cover them.
    final material = find
        .ancestor(of: find.text('panel'), matching: find.byType(Material))
        .first;
    expect(
      find.descendant(of: find.byType(GlassPanel), matching: material),
      findsOneWidget,
    );
  });
}
