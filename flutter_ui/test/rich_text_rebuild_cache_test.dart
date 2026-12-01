import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/assistant_rich_text.dart';
import 'package:dsh_native_chat/src/ui/conversation_flow.dart';

final String sep = String.fromCharCode(10);

List<ChatMessage> buildMessages(String prefix, {String? body}) => [
  for (var i = 0; i < 400; i++)
    ChatMessage(
      id: prefix + i.toString(),
      role: i.isEven ? ChatRole.user : ChatRole.assistant,
      text:
          body ??
          [
            for (var l = 0; l < 30; l++)
              'line ' +
                  l.toString() +
                  ' of message ' +
                  i.toString() +
                  ' with filler text that wraps',
          ].join(sep),
    ),
];

void main() {
  Future<Widget> flow(
    WidgetTester tester,
    List<ChatMessage> messages,
    String id,
  ) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    return MaterialApp(
      theme: DshTheme.light(),
      home: Scaffold(
        body: ConversationFlow(
          conversationIdentity: id,
          messages: messages,
          historyPageSize: 48,
        ),
      ),
    );
  }

  testWidgets('a scroll rebuild keeps the transcript laid out census stable', (
    tester,
  ) async {
    await tester.pumpWidget(
      await flow(tester, buildMessages('r'), 'probe-scroll'),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    final list = find.byKey(const ValueKey('conversation-list'));
    for (var i = 0; i < 20; i++) {
      await tester.drag(list, const Offset(0, 160));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final settled = await tester.pumpAndSettle(
      const Duration(milliseconds: 50),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 10),
    );
    expect(settled, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('unchanged markdown hands back the same rich text instances', (
    tester,
  ) async {
    final md = List.generate(
      40,
      (l) => '**bold** `code` https://example.com/' + l.toString(),
    ).join(sep);
    final holder = ValueNotifier<int>(0);
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: holder,
            builder: (context, value, _) =>
                SingleChildScrollView(child: AssistantRichText(markdown: md)),
          ),
        ),
      ),
    );
    // The decisive signal is widget identity: an unchanged body must return the
    // very same child widget objects, because only that skips re-laying out the
    // paragraph. Rebuilt-but-equivalent spans would also hash the same, so a
    // span-level comparison cannot fail when the cache is removed.
    List<Object> instances() => [
      for (final widget in tester.widgetList<SelectableText>(
        find.byType(SelectableText),
      ))
        identityHashCode(widget),
    ];
    final before = instances();
    holder.value = 1;
    await tester.pump();
    final after = instances();
    expect(
      after,
      before,
      reason:
          'an unchanged body must reuse its laid-out spans, not rebuild them',
    );
  });
}
