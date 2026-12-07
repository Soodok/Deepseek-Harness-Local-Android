import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_confirm.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_popup_route.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

Future<Future<bool>> _open(
  WidgetTester tester, {
  bool destructive = false,
  bool dark = false,
}) async {
  late Future<bool> result;
  await tester.pumpWidget(
    designHost(
      Builder(
        builder: (context) => TextButton(
          onPressed: () => result = showDshConfirm(
            context,
            title: '撤回这一轮？',
            message: '将删除 c.txt',
            confirmLabel: '撤回',
            destructive: destructive,
          ),
          child: const Text('open'),
        ),
      ),
      dark: dark,
    ),
  );
  // Let a theme switch finish before the confirm reads its colours.
  await tester.pumpAndSettle();
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  const t = DshTokens.standard;

  testWidgets('title 20, message 15, cancel left of the action', (
    tester,
  ) async {
    await _open(tester);
    expect(
      tester.widget<Text>(find.text('撤回这一轮？')).style!.fontSize,
      t.text.panelTitle,
    );
    expect(
      tester.widget<Text>(find.text('将删除 c.txt')).style!.fontSize,
      t.text.body,
    );
    expect(
      tester.getCenter(find.text('取消')).dx,
      lessThan(tester.getCenter(find.text('撤回')).dx),
    );
  });

  testWidgets('the action answers true', (tester) async {
    final result = await _open(tester);
    await tester.tap(find.text('撤回'));
    await tester.pumpAndSettle();
    expect(await result, isTrue);
    expect(find.byType(DshConfirm), findsNothing);
  });

  testWidgets('cancel, an outside tap and back all answer false', (
    tester,
  ) async {
    var result = await _open(tester);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await result, isFalse);

    result = await _open(tester);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(await result, isFalse);

    result = await _open(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await result, isFalse);
  });

  testWidgets('a destructive action is filled with the bad colour', (
    tester,
  ) async {
    await _open(tester, destructive: true);
    final bad = DshPalette.of(tester.element(find.text('撤回'))).bad;
    Color? fill() => tester
        .widget<FilledButton>(
          find.ancestor(
            of: find.text('撤回'),
            matching: find.byType(FilledButton),
          ),
        )
        .style
        ?.backgroundColor
        ?.resolve(const <WidgetState>{});
    expect(fill(), bad);
    // Negative control: an ordinary action is not.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _open(tester);
    expect(fill(), isNot(bad));
  });

  testWidgets('dims what is behind, pops in over slow, leaves faster', (
    tester,
  ) async {
    await _open(tester);
    final route = ModalRoute.of(tester.element(find.byType(DshConfirm)))!;
    expect(route, isA<DshPopupRoute<bool>>());
    expect(route.barrierColor!.a, greaterThan(0));
    expect(route.transitionDuration, t.motion.slow);
    expect(route.reverseTransitionDuration, t.motion.exitOf(t.motion.slow));
  });

  testWidgets('the scrim darkens the screen in both themes', (tester) async {
    double scrimLuminance() =>
        ModalRoute.of(tester.element(find.byType(DshConfirm)))!.barrierColor!
            .withValues(alpha: 1)
            .computeLuminance();
    await _open(tester);
    expect(scrimLuminance(), lessThan(.05));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _open(tester, dark: true);
    expect(scrimLuminance(), lessThan(.05));
    // Negative control: the dark theme's ink, the old scrim colour, is light
    // and would brighten the screen; the probe tells it apart.
    final ink = DshPalette.of(tester.element(find.byType(DshConfirm))).ink;
    expect(ink.computeLuminance(), greaterThan(.5));
  });
}
