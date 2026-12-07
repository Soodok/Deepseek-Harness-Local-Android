import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/tool_content.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/state/chat_state.dart';
import 'package:dsh_native_chat/src/transport/dsh_transport.dart';
import 'package:dsh_native_chat/src/ui/composer_dock.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/conversation_flow.dart';
import 'package:dsh_native_chat/src/ui/conversation_search.dart';
import 'package:dsh_native_chat/src/ui/execution_group.dart';
import 'package:dsh_native_chat/src/ui/row_entrance.dart';
import 'package:dsh_native_chat/src/ui/tool_run_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

ToolRun _tool(String id, ToolStatus status) => ToolRun(
  id: id,
  name: 'bash',
  messageId: 'm',
  status: status,
  content: ToolContent(
    title: 'bash',
    command: const CommandResult(command: 'pwd', stdout: 'x', exitCode: 0),
  ),
);

Widget _header(ToolStatus status, {bool calm = false}) => MaterialApp(
  theme: DshTheme.light(),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: calm),
    child: Scaffold(
      body: ExecutionGroupHeader(
        groupId: 'g',
        tools: [_tool('a', ToolStatus.complete), _tool('b', status)],
        expanded: false,
        onToggle: () {},
      ),
    ),
  ),
);

class _Idle implements DshTransport {
  @override
  Stream<ChatEvent> get events => const Stream.empty();
  @override
  bool get isFixture => true;
  @override
  Future<void> connect() async {}
  @override
  Future<void> reconnect() async {}
  @override
  Future<void> sendPrompt(String text) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> approve(String requestId) async {}
  @override
  Future<void> answer(String requestId, String answer) async {}
  @override
  Future<void> close() async {}
}

class _Dock extends ChatController {
  _Dock() : super(_Idle());
  ChatState _view = ChatState.empty().copyWith(
    generation: 1,
    status: ChatStatus.ready,
  );
  @override
  ChatState get state => _view;
  void publish(ChatState next) {
    _view = next;
    notifyListeners();
  }
}

Widget _dock(_Dock controller, {bool calm = false}) => MaterialApp(
  theme: DshTheme.light(),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: calm),
    child: Scaffold(
      body: Column(
        children: [
          const Expanded(child: SizedBox()),
          ComposerDock(controller: controller, availableHeight: 600),
        ],
      ),
    ),
  ),
);

double _dockOpacity(WidgetTester tester, String toggle) => tester
    .widget<FadeTransition>(
      find
          .ancestor(
            of: find.byKey(ValueKey(toggle)),
            matching: find.descendant(
              of: find.byType(RowEntrance),
              matching: find.byType(FadeTransition),
            ),
          )
          .first,
    )
    .opacity
    .value;

void main() {
  testWidgets('finishing a trace cross-fades its status mark', (tester) async {
    await tester.pumpWidget(_header(ToolStatus.running));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pumpWidget(_header(ToolStatus.complete));
    await tester.pump(const Duration(milliseconds: 60));
    // Mid-transition both marks are painted, the spinner on its way out.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  });

  testWidgets('reduced motion swaps the status mark at once', (tester) async {
    await tester.pumpWidget(_header(ToolStatus.running, calm: true));
    await tester.pump();
    await tester.pumpWidget(_header(ToolStatus.complete, calm: true));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  // A command row renders through the process card, a bare row through the
  // expansion tile; both paths carry the status mark.
  Widget card(ToolStatus status, {bool calm = false, bool bare = false}) =>
      MaterialApp(
        theme: DshTheme.light(),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: calm),
          child: Scaffold(
            body: ToolRunCard(
              tool: bare
                  ? ToolRun(
                      id: 't',
                      name: 'bash',
                      messageId: 'm',
                      status: status,
                    )
                  : _tool('t', status),
              compact: true,
            ),
          ),
        ),
      );

  for (final bare in [false, true]) {
    // A command that exited shows its exit code where the tick would be.
    final done = bare ? find.byIcon(Icons.check_rounded) : find.text('退出码 0');
    testWidgets(
      'a finishing tool row cross-fades its status icon (bare: $bare)',
      (tester) async {
        await tester.pumpWidget(card(ToolStatus.running, bare: bare));
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        await tester.pumpWidget(card(ToolStatus.complete, bare: bare));
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(done, findsOneWidget);
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(done, findsOneWidget);
      },
    );

    testWidgets(
      'reduced motion swaps the tool row icon at once (bare: $bare)',
      (tester) async {
        await tester.pumpWidget(
          card(ToolStatus.running, calm: true, bare: bare),
        );
        await tester.pump();
        await tester.pumpWidget(
          card(ToolStatus.complete, calm: true, bare: bare),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(done, findsOneWidget);
      },
    );
  }

  testWidgets('the way-down button rises in when it appears', (tester) async {
    final history = [
      for (var i = 0; i < 30; i++)
        ChatMessage(
          id: 'm$i',
          role: ChatRole.assistant,
          text: '历史 $i\n第二行\n第三行',
          isFinalAnswer: true,
        ),
    ];
    Widget app(List<ChatMessage> messages) => MaterialApp(
      theme: DshTheme.light(),
      home: Scaffold(
        body: ConversationFlow(conversationIdentity: 'l', messages: messages),
      ),
    );
    await tester.pumpWidget(app(history));
    await tester.pumpAndSettle();
    final list = tester
        .widget<ListView>(find.byKey(const ValueKey('conversation-list')))
        .controller!;
    // Read at the live end, and let any opening hint expire.
    for (var i = 0; i < 3; i++) {
      list.jumpTo(list.position.maxScrollExtent);
      await tester.pumpAndSettle();
    }
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byType(ConversationLatestButton), findsNothing);
    // Leaving the live end is what calls the button up.
    list.jumpTo(list.offset - 300);
    // One frame notices the move, the next builds the button.
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    final button = find.byType(ConversationLatestButton);
    expect(button, findsOneWidget);
    final entrance = find.ancestor(
      of: button,
      matching: find.byType(RowEntrance),
    );
    expect(entrance, findsOneWidget);
    final fade = tester.widget<FadeTransition>(
      find
          .descendant(of: entrance, matching: find.byType(FadeTransition))
          .first,
    );
    expect(fade.opacity.value, lessThan(1));
    await tester.pump(const Duration(milliseconds: 400));
    expect(fade.opacity.value, 1);
  });

  for (final kind in ['question', 'approval']) {
    final toggle = 'dock-$kind-toggle';
    const request = ActionRequest(
      requestId: 'r1',
      title: '继续吗？',
      detail: '',
      choices: ['是', '否'],
    );
    ChatState withRequest(ChatState s) => kind == 'question'
        ? s.copyWith(question: request, status: ChatStatus.waitingAction)
        : s.copyWith(approval: request, status: ChatStatus.waitingAction);

    testWidgets('a $kind arriving in the dock rises in', (tester) async {
      final c = _Dock();
      await tester.pumpWidget(_dock(c));
      c.publish(withRequest(c.state));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(_dockOpacity(tester, toggle), lessThan(1));
      await tester.pump(const Duration(milliseconds: 400));
      expect(_dockOpacity(tester, toggle), 1);
    });

    testWidgets('reduced motion shows the $kind settled', (tester) async {
      final c = _Dock();
      await tester.pumpWidget(_dock(c, calm: true));
      c.publish(withRequest(c.state));
      await tester.pump();
      expect(_dockOpacity(tester, toggle), 1);
    });
  }
}
