import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_confirm.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_floating_panel.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_sheet.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_surface.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_transitions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

void main() {
  testWidgets('dark: a surface takes the dark palette', (tester) async {
    await tester.pumpWidget(
      designHost(const DshSurface(child: Text('c')), dark: true),
    );
    final d =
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
    final dark = DshPalette.of(tester.element(find.text('c')));
    expect(d.color, dark.surface);
    // Negative control: the dark surface differs from the light one.
    expect(
      d.color,
      isNot(DshPalette.colorsFor(DshMood.mist, Brightness.light).surface),
    );
  });

  testWidgets('reduce motion: every component lands on its first frame', (
    tester,
  ) async {
    late BuildContext host;
    await tester.pumpWidget(
      designHost(
        Builder(
          builder: (context) {
            host = context;
            return const DshEnter(child: Text('enter'));
          },
        ),
        reduceMotion: true,
      ),
    );
    await tester.pump();
    expect(
      tester
          .widget<Opacity>(
            find
                .ancestor(
                  of: find.text('enter'),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity,
      1,
    );

    showDshFloatingPanel<void>(
      host,
      anchor: const Rect.fromLTWH(0, 0, 200, 40),
      builder: (_) => const Text('panel'),
    );
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump();

    showDshConfirm(host, title: 't', confirmLabel: 'ok');
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    await tester.tap(find.text('ok'));
    await tester.pump();
    await tester.pump();

    showDshSheet<void>(
      host,
      title: 's',
      builder: (_, c) => ListView(controller: c),
    );
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    expect(find.byType(DshSheet), findsOneWidget);
  });
}
