import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/assistant_rich_text.dart';

const _fence = '\x60\x60\x60';

void main() {
  Future<void> pump(WidgetTester tester, String source) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: AssistantRichText(markdown: source),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  List<String> captureClipboard(WidgetTester tester) {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    return copied;
  }

  testWidgets('a fenced block shows its language and code, not the fences', (
    tester,
  ) async {
    await pump(
      tester,
      '先看这个：\n${_fence}dart\nfinal a = 1;\nprint(a);\n$_fence\n然后运行。',
    );

    final block = find.byKey(const ValueKey('assistant-code-block'));
    expect(block, findsOneWidget);
    expect(
      find.descendant(of: block, matching: find.text('dart')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: block,
        matching: find.text('final a = 1;\nprint(a);'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining(_fence, findRichText: true), findsNothing);
    expect(find.text('先看这个：'), findsOneWidget);
    expect(find.text('然后运行。'), findsOneWidget);
  });

  testWidgets('copy puts exactly the code on the clipboard and says so', (
    tester,
  ) async {
    final copied = captureClipboard(tester);
    await pump(tester, '${_fence}sh\n  ls -la\n\necho done\n$_fence');

    await tester.tap(find.byKey(const ValueKey('assistant-code-copy')));
    await tester.pump();

    expect(copied, ['  ls -la\n\necho done']);
    expect(find.text('已复制'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('已复制'), findsNothing);
    expect(find.text('复制'), findsOneWidget);
  });

  testWidgets('a block without a language is still labelled as code', (
    tester,
  ) async {
    await pump(tester, '$_fence\nplain\n$_fence');
    final block = find.byKey(const ValueKey('assistant-code-block'));
    expect(
      find.descendant(of: block, matching: find.text('代码')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: block, matching: find.text('plain')),
      findsOneWidget,
    );
  });

  testWidgets('an unclosed fence while streaming already renders as code', (
    tester,
  ) async {
    await pump(tester, '说明\n${_fence}python\ndef f():\n    return 1');
    final block = find.byKey(const ValueKey('assistant-code-block'));
    expect(block, findsOneWidget);
    expect(
      find.descendant(of: block, matching: find.text('def f():\n    return 1')),
      findsOneWidget,
    );
    expect(find.text('说明'), findsOneWidget);
  });

  testWidgets('long lines scroll sideways instead of wrapping or overflowing', (
    tester,
  ) async {
    await pump(tester, '$_fence\n${'x' * 400}\n$_fence');
    expect(tester.takeException(), isNull);
    final scroll = find.descendant(
      of: find.byKey(const ValueKey('assistant-code-block')),
      matching: find.byType(SingleChildScrollView),
    );
    expect(scroll, findsOneWidget);
    expect(
      tester.widget<SingleChildScrollView>(scroll).scrollDirection,
      Axis.horizontal,
    );
  });
}
