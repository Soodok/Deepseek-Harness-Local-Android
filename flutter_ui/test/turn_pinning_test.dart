import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/conversation_flow.dart';
import 'package:dsh_native_chat/src/ui/conversation_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _top = 60.0;

Widget _app(
  List<ChatMessage> messages, {
  int? pageSize,
  (int, String)? approval,
}) => MaterialApp(
  theme: DshTheme.light(),
  home: Scaffold(
    body: ConversationFlow(
      conversationIdentity: 'pin',
      messages: messages,
      historyPageSize: pageSize,
      pendingApproval: approval,
      padding: const EdgeInsets.only(top: _top, bottom: 80),
    ),
  ),
);

List<ChatMessage> _history(int turns) => [
  for (var i = 0; i < turns; i++) ...[
    ChatMessage(id: 'u$i', role: ChatRole.user, text: '问题 $i'),
    ChatMessage(
      id: 'a$i',
      role: ChatRole.assistant,
      text: List.filled(6, '历史回答 $i 的一行内容。').join('\n'),
      isFinalAnswer: true,
    ),
  ],
];

ChatMessage _answer(int lines, {bool streaming = true}) => ChatMessage(
  id: 'live',
  role: ChatRole.assistant,
  text: List.generate(lines, (i) => '流式第 $i 行').join('\n'),
  isStreaming: streaming,
  isFinalAnswer: !streaming,
);

const _ask = ChatMessage(id: 'ask', role: ChatRole.user, text: '新的问题');

Finder get _title => find.byKey(const ValueKey('message-bubble-ask'));

ScrollPosition _position(WidgetTester tester) => tester
    .widget<ListView>(find.byKey(const ValueKey('conversation-list')))
    .controller!
    .position;

Future<void> _toEnd(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    final p = _position(tester);
    p.jumpTo(p.maxScrollExtent);
    await tester.pumpAndSettle();
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

/// The ask's turn row starts just below the floating header (list gap 8).
void _expectPinned(WidgetTester tester) {
  final row = find.byKey(const ValueKey('message-ask'));
  expect(row, findsOneWidget);
  expect(tester.getTopLeft(row).dy, closeTo(_top + 8, 1));
}

void main() {
  testWidgets('a new turn scrolls its title to the top of the screen', (
    tester,
  ) async {
    final history = _history(8);
    await tester.pumpWidget(_app(history));
    await tester.pumpAndSettle();
    await _toEnd(tester);
    await tester.pumpWidget(_app([...history, _ask]));
    await tester.pumpAndSettle();
    _expectPinned(tester);
  });

  testWidgets('streaming output does not move the pinned turn', (tester) async {
    final history = _history(8);
    await tester.pumpWidget(_app(history));
    await tester.pumpAndSettle();
    await _toEnd(tester);
    await tester.pumpWidget(_app([...history, _ask]));
    await tester.pumpAndSettle();
    final pinned = tester.getTopLeft(_title).dy;
    // Grow well past one screen, one chunk per frame as a fast model would.
    for (var lines = 4; lines <= 80; lines += 4) {
      await tester.pumpWidget(_app([...history, _ask, _answer(lines)]));
      await tester.pump();
      expect(tester.getTopLeft(_title).dy, closeTo(pinned, .5));
    }
    // A streaming answer spins its mark forever, so settle by time instead.
    await _settle(tester);
    expect(tester.getTopLeft(_title).dy, closeTo(pinned, .5));
    // Content now continues below the screen, so the way down is offered
    // and says there is more to read.
    expect(find.byType(ConversationLatestButton), findsOneWidget);
    expect(find.text('有新消息'), findsOneWidget);
  });

  testWidgets('room below a short turn shrinks to nothing as it grows', (
    tester,
  ) async {
    final history = _history(8);
    await tester.pumpWidget(_app(history));
    await tester.pumpAndSettle();
    await _toEnd(tester);
    await tester.pumpWidget(_app([...history, _ask]));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app([...history, _ask, _answer(2)]));
    await _settle(tester);
    final spacer = find.byKey(const ValueKey('turn-spacer'));
    expect(tester.getSize(spacer).height, greaterThan(200));
    await tester.pumpWidget(
      _app([...history, _ask, _answer(120, streaming: false)]),
    );
    await tester.pumpAndSettle();
    // A finished long answer leaves no blank screen below it.
    await _toEnd(tester);
    expect(tester.getSize(spacer).height, 0);
  });

  testWidgets('a turn sent from the tail-anchored view is pinned too', (
    tester,
  ) async {
    final history = _history(8);
    await tester.pumpWidget(_app(history, approval: (1, 'r')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ListView>(find.byKey(const ValueKey('conversation-list')))
          .reverse,
      isTrue,
      reason: 'precondition: the approval opened the tail-anchored list',
    );
    await tester.pumpWidget(_app([...history, _ask]));
    await tester.pumpAndSettle();
    _expectPinned(tester);
    for (var lines = 10; lines <= 60; lines += 10) {
      final before = tester.getTopLeft(_title).dy;
      await tester.pumpWidget(_app([...history, _ask, _answer(lines)]));
      await tester.pump();
      expect(tester.getTopLeft(_title).dy, closeTo(before, .5));
    }
  });

  testWidgets('sending from a frozen older page opens the live turn', (
    tester,
  ) async {
    final history = _history(6);
    await tester.pumpWidget(_app(history, pageSize: 4));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('history-older')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('history-newer')), findsOneWidget);
    await tester.pumpWidget(_app([...history, _ask], pageSize: 4));
    await tester.pumpAndSettle();
    _expectPinned(tester);
    await tester.pumpWidget(_app([...history, _ask, _answer(2)], pageSize: 4));
    await _settle(tester);
    _expectPinned(tester);
    expect(find.byKey(const ValueKey('message-live')), findsOneWidget);
    _position(tester).jumpTo(0);
    await _settle(tester);
    expect(find.byKey(const ValueKey('history-newer')), findsNothing);
    expect(find.byKey(const ValueKey('message-u4')), findsOneWidget);
  });

  testWidgets('a pinned live turn keeps its page instead of sliding', (
    tester,
  ) async {
    final history = _history(4);
    await tester.pumpWidget(_app(history, pageSize: 8));
    await tester.pumpAndSettle();
    await _toEnd(tester);
    await tester.pumpWidget(_app([...history, _ask], pageSize: 8));
    await tester.pumpAndSettle();
    final pinned = tester.getTopLeft(_title).dy;
    // Many step messages arrive in the live turn; none may push the title.
    final steps = <ChatMessage>[
      for (var i = 0; i < 12; i++)
        ChatMessage(
          id: 'step$i',
          role: ChatRole.assistant,
          text: '步骤 $i',
          isFinalAnswer: true,
        ),
    ];
    for (var n = 1; n <= steps.length; n++) {
      await tester.pumpWidget(
        _app([...history, _ask, ...steps.take(n)], pageSize: 8),
      );
      await tester.pump();
      expect(tester.getTopLeft(_title).dy, closeTo(pinned, .5));
    }
  });

  testWidgets('a drag before the pin moves the list cancels the pin', (
    tester,
  ) async {
    final history = _history(8);
    await tester.pumpWidget(_app(history));
    await tester.pumpAndSettle();
    await _toEnd(tester);
    await tester.pumpWidget(_app([...history, _ask]));
    // The reader grabs the list in the very frame the turn appears.
    await tester.drag(
      find.byKey(const ValueKey('conversation-list')),
      const Offset(0, 300),
    );
    final afterDrag = _position(tester).pixels;
    await tester.pumpAndSettle();
    expect(_position(tester).pixels, closeTo(afterDrag, 1));
  });
}
