// Display contract: a user message is a chat bubble on the right, not a
// numbered chapter title. The bubble is tinted with `userWash`, rounded with
// the card radius (`md`) and a small tail corner (`xs`) at the bottom right,
// and is at most 80% of the reading width. There are no 「回合 N」 labels and
// no dividers between turns; the turn number stays in the semantics for
// screen readers, and a running turn still shows its live marker. Copy and
// retract sit under the bubble, right-aligned, and tapping the bubble edits.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/state/message_actions.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/conversation_flow.dart';

ChatMessage _user(String id, String text, {int? seq}) =>
    ChatMessage(id: id, role: ChatRole.user, text: text, seq: seq);

ChatMessage _answer(String id, String text, {bool streaming = false}) =>
    ChatMessage(
      id: id,
      role: ChatRole.assistant,
      text: text,
      isStreaming: streaming,
      isFinalAnswer: !streaming,
    );

Finder _key(String value) => find.byKey(ValueKey(value));

final _edited = <String>[];

MessageActionBindings _bindings() => MessageActionBindings(
  copy: (_) {},
  retract: (_) {},
  edit: (m) => _edited.add(m.id),
  like: (_) {},
  dislike: (_) {},
  regenerate: null,
  share: (_) {},
  ratingOf: (_) => null,
  isBusy: (_) => false,
  wasCopied: (_) => false,
);

Future<void> _pump(
  WidgetTester tester,
  List<ChatMessage> messages, {
  MessageActionBindings? actions,
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: Scaffold(
        body: ConversationFlow(
          conversationIdentity: 'bubbles',
          messages: messages,
          actions: actions,
        ),
      ),
    ),
  );
  settle ? await tester.pumpAndSettle() : await tester.pump();
}

void main() {
  setUp(_edited.clear);

  testWidgets('a user message is a tinted bubble on the right', (tester) async {
    await _pump(tester, [_user('u1', '你好'), _answer('a1', '你好呀，有什么可以帮你？')]);
    final bubble = tester.getRect(_key('message-bubble-u1'));
    final answer = tester.getRect(find.text('你好呀，有什么可以帮你？'));
    // The answer starts on the reading line; the short ask hugs the right.
    expect(bubble.left, greaterThan(answer.left + 100));
    final row = tester.getRect(_key('message-u1'));
    expect(bubble.right, lessThanOrEqualTo(row.right));
    expect(row.right - bubble.right, lessThan(row.width * .1));

    final context = tester.element(_key('message-bubble-u1'));
    final palette = DshPalette.of(context);
    final tokens = DshTokens.of(context);
    final box = tester.widget<Container>(_key('message-bubble-u1'));
    final decoration = box.decoration! as BoxDecoration;
    expect(decoration.color, palette.userWash);
    expect(
      decoration.borderRadius,
      BorderRadius.only(
        topLeft: Radius.circular(tokens.radius.md),
        topRight: Radius.circular(tokens.radius.md),
        bottomLeft: Radius.circular(tokens.radius.md),
        bottomRight: Radius.circular(tokens.radius.xs),
      ),
    );
    final style = tester.widget<Text>(find.text('你好')).style!;
    expect(style.fontSize, tokens.text.body);
    expect(style.fontWeight, anyOf(isNull, FontWeight.w400));
  });

  testWidgets('a long message wraps inside 80% of the row', (tester) async {
    await _pump(tester, [
      _user('u1', List.filled(40, '很长的一句话').join()),
      _answer('a1', '收到'),
    ]);
    final bubble = tester.getRect(_key('message-bubble-u1'));
    final row = tester.getRect(_key('message-u1'));
    expect(bubble.width, lessThanOrEqualTo(row.width * .8 + .5));
    expect(bubble.width, greaterThan(row.width * .7));
    expect(bubble.height, greaterThan(60));
  });

  testWidgets('turns are not chapters: no numbers and no dividers', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, [
      _user('u1', '第一个问题'),
      _answer('a1', '回答一'),
      _user('u2', '第二个问题'),
      _answer('a2', '回答二'),
    ]);
    expect(find.textContaining('回合'), findsNothing);
    expect(_key('turn-divider-u2'), findsNothing);
    expect(_key('turn-meta-u1'), findsNothing);
    // Screen readers still hear where a turn starts.
    expect(find.bySemanticsLabel(RegExp('回合 2')), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a running turn keeps its live marker beside the bubble', (
    tester,
  ) async {
    await _pump(tester, [
      _user('u1', '旧问题'),
      _answer('a1', '旧回答'),
      _user('u2', '新问题'),
      _answer('a2', '回答中', streaming: true),
    ], settle: false);
    expect(_key('turn-live-u2'), findsOneWidget);
    expect(find.textContaining('进行中'), findsOneWidget);
    // Beside the bubble on its line, so it never changes the row's height.
    final marker = tester.getRect(_key('turn-meta-u2'));
    final bubble = tester.getRect(_key('message-bubble-u2'));
    expect(marker.right, lessThanOrEqualTo(bubble.left));
    expect(marker.top, greaterThanOrEqualTo(bubble.top));
    expect(marker.bottom, lessThanOrEqualTo(bubble.bottom));
  });

  testWidgets('copy and retract sit under the bubble, right-aligned', (
    tester,
  ) async {
    await _pump(tester, [
      _user('u1', '可以撤回的话', seq: 7),
      _answer('a1', '好的'),
    ], actions: _bindings());
    final bubble = tester.getRect(_key('message-bubble-u1'));
    final copy = tester.getRect(_key('message-copy-u1'));
    final retract = tester.getRect(_key('message-retract-u1'));
    expect(copy.top, greaterThanOrEqualTo(bubble.bottom));
    expect(retract.right, closeTo(bubble.right, 12));
    expect(copy.left, greaterThan(tester.getRect(find.text('好的')).left));

    await tester.tap(_key('message-bubble-u1'));
    await tester.pump();
    expect(_edited, ['u1']);
  });

  testWidgets('tapping beside a short bubble does not edit it', (tester) async {
    await _pump(tester, [
      _user('u1', '短', seq: 7),
      _answer('a1', '好的'),
    ], actions: _bindings());
    final row = tester.getRect(_key('message-u1'));
    final bubble = tester.getRect(_key('message-bubble-u1'));
    await tester.tapAt(Offset(row.left + 10, bubble.center.dy));
    await tester.pump();
    expect(_edited, isEmpty);
  });

  testWidgets('a pasted wall of text folds to a preview with 展开全文', (
    tester,
  ) async {
    final long = List.generate(40, (i) => '日志第 ${i + 1} 行').join('\n');
    await _pump(
      tester,
      [_user('u1', long, seq: 1), _answer('a1', '收到')],
      actions: _bindings(),
    );
    final folded = tester.getRect(_key('message-bubble-u1'));
    expect(folded.height, lessThan(400), reason: 'about a dozen lines');
    final more = _key('message-bubble-more-u1');
    expect(find.descendant(of: more, matching: find.text('展开全文')), findsOne);

    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(_edited, isEmpty, reason: 'the toggle does not open the editor');
    final open = tester.getRect(_key('message-bubble-u1'));
    expect(open.height, greaterThan(folded.height * 2));
    expect(find.descendant(of: more, matching: find.text('收起')), findsOne);

    // Open, the bubble runs past the screen; bring 收起 into view first.
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(tester.getRect(_key('message-bubble-u1')).height, folded.height);
  });

  testWidgets('a message that fits has no fold toggle', (tester) async {
    final eleven = List.generate(11, (i) => '第 ${i + 1} 行').join('\n');
    await _pump(tester, [_user('u1', eleven), _answer('a1', '好')]);
    expect(_key('message-bubble-more-u1'), findsNothing);
    expect(find.text(eleven), findsOne);
  });

  testWidgets('without actions the bubble text can be selected and copied', (
    tester,
  ) async {
    // A sub-agent's transcript has no copy or retract buttons; a long press
    // still selects the text, as it does on the answers.
    await _pump(tester, [_user('u1', '查一下时间标签'), _answer('a1', '好')]);
    expect(
      find.descendant(
        of: _key('message-bubble-u1'),
        matching: find.byType(SelectionArea),
      ),
      findsOne,
    );
  });

  testWidgets('with actions a tap edits, so the text is not selectable', (
    tester,
  ) async {
    await _pump(tester, [
      _user('u1', '查一下时间标签', seq: 1),
      _answer('a1', '好'),
    ], actions: _bindings());
    expect(
      find.descendant(
        of: _key('message-bubble-u1'),
        matching: find.byType(SelectionArea),
      ),
      findsNothing,
    );
  });
}
