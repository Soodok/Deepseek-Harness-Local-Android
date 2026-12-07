import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/glass_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets('backdrop is the plain page colour (dark: $dark)', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? DshTheme.dark() : DshTheme.light(),
          home: const DshBackdrop(child: SizedBox.expand()),
        ),
      );
      final palette = DshPalette.of(tester.element(find.byType(DshBackdrop)));
      // No ambient highlights: neither glow blobs nor a tinted gradient.
      expect(find.byKey(const ValueKey('backdrop-glow-top')), findsNothing);
      expect(find.byKey(const ValueKey('backdrop-glow-bottom')), findsNothing);
      final box = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(DshBackdrop),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final decoration = box.decoration as BoxDecoration;
      expect(decoration.gradient, isNull);
      expect(decoration.color, palette.paper);
    });
  }
}
