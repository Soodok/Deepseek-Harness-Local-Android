import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The app theme around [home], with optional token overrides and the
/// system reduce-motion switch, for the design component tests.
Widget designHost(
  Widget home, {
  DshTokens? tokens,
  bool reduceMotion = false,
  bool dark = false,
}) {
  final base = dark ? DshTheme.dark() : DshTheme.light();
  final theme = tokens == null
      ? base
      : base.copyWith(
          extensions: [
            for (final e in base.extensions.values)
              if (e is! DshTokens) e,
            tokens,
          ],
        );
  return MaterialApp(
    theme: theme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
      child: child!,
    ),
    home: Scaffold(body: home),
  );
}

/// Reads the tokens in force where [finder] sits.
DshTokens tokensAt(WidgetTester tester, Finder finder) =>
    DshTokens.of(tester.element(finder));
