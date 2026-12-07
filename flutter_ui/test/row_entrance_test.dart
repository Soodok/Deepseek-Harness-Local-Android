import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/conversation_flow.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _app(List<ChatMessage> messages, {bool calm = false}) => MaterialApp(
  theme: DshTheme.light(),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: calm, size: const Size(800, 600)),
    child: Scaffold(
      body: ConversationFlow(conversationIdentity: 'e', messages: messages),
    ),
  ),
);

const _u = ChatMessage(id: 'u', role: ChatRole.user, text: '问题');
const _a = ChatMessage(
  id: 'a',
  role: ChatRole.assistant,
  text: '回答',
  isFinalAnswer: true,
);
const _b = ChatMessage(
  id: 'b',
  role: ChatRole.assistant,
  text: '新回答',
  isFinalAnswer: true,
);

double _opacity(WidgetTester tester, String rowKey) => tester
    .widget<FadeTransition>(
      find
          .descendant(
            of: find.byKey(ValueKey('entrance-$rowKey')),
            matching: find.byType(FadeTransition),
          )
          .first,
    )
    .opacity
    .value;

void main() {
  testWidgets('rows already there when a conversation opens do not animate', (
    tester,
  ) async {
    await tester.pumpWidget(_app(const [_u, _a]));
    expect(_opacity(tester, 'message-u'), 1);
    expect(_opacity(tester, 'message-a'), 1);
  });

  testWidgets('a row that arrives later fades in', (tester) async {
    await tester.pumpWidget(_app(const [_u, _a]));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(const [_u, _a, _b]));
    await tester.pump(const Duration(milliseconds: 16));
    final early = _opacity(tester, 'message-b');
    expect(early, lessThan(1));
    expect(early, greaterThanOrEqualTo(0));
    // Existing rows are not replayed by the update.
    expect(_opacity(tester, 'message-a'), 1);
    await tester.pump(const Duration(milliseconds: 400));
    expect(_opacity(tester, 'message-b'), 1);
  });

  testWidgets('reduced motion shows arriving rows at once', (tester) async {
    await tester.pumpWidget(_app(const [_u, _a], calm: true));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(const [_u, _a, _b], calm: true));
    await tester.pump();
    expect(_opacity(tester, 'message-b'), 1);
  });

  testWidgets('entrance only shifts paint, never layout', (tester) async {
    await tester.pumpWidget(_app(const [_u, _a]));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(const [_u, _a, _b]));
    await tester.pump(const Duration(milliseconds: 16));
    final row = find.byKey(const ValueKey('message-b'));
    final moving = tester.getRect(row);
    await tester.pump(const Duration(milliseconds: 400));
    // The row slot (position and height) is final from the first frame; only
    // its paint rises in, so nothing below it is pushed while it enters.
    expect(tester.getRect(row), moving);
  });
}
