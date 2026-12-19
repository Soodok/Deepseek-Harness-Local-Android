import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_confirm.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_dissolve.dart';
import 'package:dsh_native_chat/src/ui/glass_panel.dart';
import 'package:dsh_native_chat/src/ui/settings/settings_ui.dart';

// Panels leave by dissolving where they stand: no shrinking back, a fade that
// only goes down, and no jump when closed before the entrance has landed.

Future<BuildContext> _host(WidgetTester tester) async {
  late BuildContext host;
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: Builder(
        builder: (context) {
          host = context;
          return const Scaffold(body: SizedBox.expand());
        },
      ),
    ),
  );
  return host;
}

double _scaleOf(WidgetTester tester, Finder panel) {
  final transform = tester.widget<Transform>(
    find.ancestor(of: panel, matching: find.byType(Transform)).first,
  );
  return transform.transform.getMaxScaleOnAxis();
}

double _fadeOf(WidgetTester tester, Finder panel) {
  final box = tester.widget<DshFadeBox>(
    find.ancestor(of: panel, matching: find.byType(DshFadeBox)).first,
  );
  return box.opacity;
}

void main() {
  testWidgets('a glass dialog dissolves in place instead of shrinking', (
    tester,
  ) async {
    final host = await _host(tester);
    showDshDialog<void>(
      host,
      builder: (context) => const Center(
        child: GlassPanel(child: SizedBox(width: 200, height: 120)),
      ),
    );
    await tester.pumpAndSettle();
    final content = find.byType(SizedBox).last;
    final scaleIn = _scaleOf(tester, find.byType(GlassPanel));
    expect(_fadeOf(tester, content), 1);

    Navigator.of(host).pop();
    await tester.pump();
    var last = 1.0;
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (find.byType(GlassPanel).evaluate().isEmpty) break;
      expect(_scaleOf(tester, find.byType(GlassPanel)), closeTo(scaleIn, 1e-9));
      final fade = _fadeOf(tester, content);
      expect(fade, lessThanOrEqualTo(last));
      last = fade;
    }
    // Front-loaded: well under half left two thirds of the way through.
    expect(last, lessThan(.2));
    await tester.pumpAndSettle();
    expect(find.byType(GlassPanel), findsNothing);
  });

  testWidgets('the popup wrapper never fades over glass', (tester) async {
    final host = await _host(tester);
    showDshDialog<void>(
      host,
      builder: (context) => const Center(
        child: GlassPanel(child: SizedBox(width: 200, height: 120)),
      ),
    );
    await tester.pumpAndSettle();
    Navigator.of(host).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final outer = tester.widget<DshFadeBox>(
      find
          .ancestor(
            of: find.byType(GlassPanel),
            matching: find.byType(DshFadeBox),
          )
          .first,
    );
    expect(outer.opacity, 1, reason: 'a fade layer over BackdropFilter');
    await tester.pumpAndSettle();
  });

  testWidgets('a settings dialog closed mid-entrance does not jump', (
    tester,
  ) async {
    final host = await _host(tester);
    showSettingsDialog<void>(
      context: host,
      builder: (context) => const Center(
        child: SizedBox(key: ValueKey('panel'), width: 200, height: 120),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final panel = find.byKey(const ValueKey('panel'));
    final before = _fadeOf(tester, panel);
    final scale = _scaleOf(tester, panel);
    expect(before, greaterThan(0));

    Navigator.of(host).pop();
    await tester.pump();
    expect(_fadeOf(tester, panel), closeTo(before, .02));
    var last = before;
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (panel.evaluate().isEmpty) break;
      expect(_scaleOf(tester, panel), closeTo(scale, 1e-9));
      final fade = _fadeOf(tester, panel);
      expect(fade, lessThanOrEqualTo(last + 1e-9));
      last = fade;
    }
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
  });

  testWidgets('full opacity paints without a layer', (tester) async {
    for (final opacity in [1.0, .5, 1.0]) {
      await tester.pumpWidget(DshFadeBox(opacity: opacity, child: const SizedBox()));
      final render = tester.renderObject<RenderProxyBox>(find.byType(DshFadeBox));
      expect(render.needsCompositing, opacity < 1);
    }
  });
}
