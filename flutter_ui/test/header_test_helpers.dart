import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Opens one header card the way a person reaches any card: through "more".
Future<void> openHeaderCard(WidgetTester tester, String id) async {
  await tester.tap(find.byKey(const ValueKey('header-more')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.byKey(ValueKey('header-row-$id')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

