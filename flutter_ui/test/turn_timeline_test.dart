import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/tool_content.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/conversation_flow.dart';
import 'package:dsh_native_chat/src/ui/execution_group.dart';
import 'package:dsh_native_chat/src/ui/tool_run_card.dart';
import 'package:dsh_native_chat/src/ui/turn_timeline.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide StepState;

ChatMessage _user(String id, String text) =>
    ChatMessage(id: id, role: ChatRole.user, text: text);

ChatMessage _answer(String id, String text, {bool streaming = false}) =>
    ChatMessage(
      id: id,
      role: ChatRole.assistant,
      text: text,
      isStreaming: streaming,
      isFinalAnswer: !streaming,
    );

ToolRun _tool(
  String id,
  String messageId, {
  ToolStatus status = ToolStatus.complete,
  int? elapsedMs,
}) => ToolRun(
  id: id,
  name: 'bash',
  messageId: messageId,
  status: status,
  elapsedMs: elapsedMs,
  content: ToolContent(
    title: 'bash',
    command: const CommandResult(command: 'pwd', stdout: 'OUT', exitCode: 0),
  ),
);

Widget _app(Widget child, {bool dark = false}) => MaterialApp(
  theme: dark ? DshTheme.dark() : DshTheme.light(),
  home: Scaffold(body: child),
);

void main() {
  testWidgets('each user message opens a numbered turn in a bubble', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _app(
        ConversationFlow(
          conversationIdentity: 't',
          messages: [
            _user('u1', '第一个问题'),
            _answer('a1', '回答一'),
            _user('u2', '第二个问题'),
            _answer('a2', '回答二'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Each ask still opens a numbered turn; the number is announced to
    // screen readers instead of drawn as a chapter label.
    expect(find.bySemanticsLabel(RegExp('回合 1')), findsOne);
    expect(find.bySemanticsLabel(RegExp('回合 2')), findsOne);
    expect(find.textContaining('回合'), findsNothing);
    // The ask is a chat bubble pushed right, not a title on the reading line.
    final bubble = tester.getRect(
      find.byKey(const ValueKey('message-bubble-u1')),
    );
    final answer = tester.getRect(find.text('回答一'));
    expect(bubble.left, greaterThan(answer.left));
    final style = tester.widget<Text>(find.text('第一个问题')).style!;
    expect(style.fontWeight, anyOf(isNull, FontWeight.w400));
    // Bubbles separate turns on their own; no divider is drawn.
    expect(find.byKey(const ValueKey('turn-divider-u1')), findsNothing);
    expect(find.byKey(const ValueKey('turn-divider-u2')), findsNothing);
    semantics.dispose();
  });

  testWidgets('turn numbers count the whole history, not the visible page', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _app(
        ConversationFlow(
          conversationIdentity: 't',
          historyPageSize: 2,
          messages: [
            for (var i = 1; i <= 5; i++) ...[
              _user('u$i', '问题 $i'),
              _answer('a$i', '回答 $i'),
            ],
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('回合 5')), findsOne);
    semantics.dispose();
  });

  testWidgets('only the running last turn is marked live', (tester) async {
    Widget flow({required bool streaming, List<ToolRun> tools = const []}) =>
        _app(
          ConversationFlow(
            conversationIdentity: 't',
            messages: [
              _user('u1', '旧问题'),
              _answer('a1', '旧回答'),
              _user('u2', '新问题'),
              _answer('a2', '回答中', streaming: streaming),
            ],
            tools: tools,
          ),
        );
    await tester.pumpWidget(flow(streaming: true));
    await tester.pump();
    expect(find.byKey(const ValueKey('turn-live-u2')), findsOne);
    expect(find.byKey(const ValueKey('turn-live-u1')), findsNothing);
    expect(find.textContaining('进行中'), findsOne);

    await tester.pumpWidget(
      flow(
        streaming: false,
        tools: [_tool('t1', 'a2', status: ToolStatus.running)],
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('turn-live-u2')), findsOne);

    await tester.pumpWidget(flow(streaming: false));
    await tester.pump();
    expect(find.byKey(const ValueKey('turn-live-u2')), findsNothing);
    expect(find.textContaining('进行中'), findsNothing);
  });

  testWidgets('execution rows hang on the timeline rail', (tester) async {
    await tester.pumpWidget(
      _app(
        ConversationFlow(
          conversationIdentity: 't',
          messages: [_user('u1', '问题'), _answer('a1', '回答')],
          tools: [_tool('one', 'u1'), _tool('two', 'u1')],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('execution-toggle-message-u1')));
    await tester.pumpAndSettle();
    for (final id in ['one', 'two']) {
      final rail = find.byKey(ValueKey('timeline-rail-row-tool-$id'));
      expect(rail, findsOne);
      final card = find.descendant(
        of: rail,
        matching: find.byType(ToolRunCard),
      );
      expect(card, findsOne);
      // The card is indented past the rail so the line stays visible.
      expect(
        tester.getRect(card).left - tester.getRect(rail).left,
        greaterThanOrEqualTo(TimelineRail.gutter),
      );
    }
    // Prose answers stay on the reading line, outside the rail.
    expect(
      find.ancestor(of: find.text('回答'), matching: find.byType(TimelineRail)),
      findsNothing,
    );
  });

  testWidgets('rail nodes take the tool status colour', (tester) async {
    await tester.pumpWidget(
      _app(
        Column(
          children: [
            for (final s in ToolStatus.values)
              TimelineRail(
                key: ValueKey(s),
                node: TimelineNode.forStatus(s),
                child: const SizedBox(height: 32),
              ),
          ],
        ),
      ),
    );
    final palette = DshPalette.of(tester.element(find.byType(Column)));
    Color colorOf(ToolStatus s) =>
        TimelineRail.nodeColor(palette, TimelineNode.forStatus(s));
    expect(colorOf(ToolStatus.complete), palette.good);
    expect(colorOf(ToolStatus.running), palette.sendBlue);
    expect(colorOf(ToolStatus.failed), palette.bad);
    expect(colorOf(ToolStatus.cancelled), palette.inkFaint);
  });

  testWidgets('summary capsule adds step count and total time', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        ExecutionGroupHeader(
          groupId: 'g',
          tools: [
            _tool('a', 'm', elapsedMs: 1200),
            _tool('b', 'm', elapsedMs: 300),
            _tool('c', 'm'),
          ],
          expanded: false,
          onToggle: () {},
        ),
      ),
    );
    final steps = find.byKey(const ValueKey('execution-steps-g'));
    expect(tester.widget<Text>(steps).data, '3 步 · 1.5 秒');
    // The established summary wording is untouched.
    expect(find.text('已调用工具，已运行命令'), findsOne);
    expect(
      tester.getSize(find.byKey(const ValueKey('execution-toggle-g'))).height,
      32,
    );
  });

  testWidgets('summary without timing shows the step count alone', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        ExecutionGroupHeader(
          groupId: 'g',
          tools: [_tool('a', 'm'), _tool('b', 'm')],
          expanded: false,
          onToggle: () {},
        ),
      ),
    );
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('execution-steps-g'))).data,
      '2 步',
    );
  });

  testWidgets('zero reported time is not shown as a duration', (tester) async {
    await tester.pumpWidget(
      _app(
        ExecutionGroupHeader(
          groupId: 'g',
          tools: [_tool('a', 'm', elapsedMs: 0), _tool('b', 'm', elapsedMs: 0)],
          expanded: false,
          onToggle: () {},
        ),
      ),
    );
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('execution-steps-g'))).data,
      '2 步',
    );
  });

  for (final dark in [false, true]) {
    testWidgets('summary capsule uses palette surfaces (dark: $dark)', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          ExecutionGroupHeader(
            groupId: 'g',
            tools: [_tool('a', 'm'), _tool('b', 'm')],
            expanded: false,
            onToggle: () {},
          ),
          dark: dark,
        ),
      );
      final palette = DshPalette.of(tester.element(find.byType(Scaffold)));
      // The capsule is a DshSurface now; its painted box sits inside it.
      final capsule = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byKey(const ValueKey('execution-capsule-g')),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final decoration = capsule.decoration as BoxDecoration;
      expect(decoration.color, palette.surface);
      expect((decoration.border! as Border).top.color, palette.line);
    });
  }
}
