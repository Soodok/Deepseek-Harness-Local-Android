import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:dsh_native_chat/src/ui/execution_group.dart';
import 'package:dsh_native_chat/src/ui/message_list.dart';
import 'package:dsh_native_chat/src/ui/overflow_title.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';

import 'header_test_helpers.dart';

const _longPrompt = 'A precise description of the tasks for the session';

class _LongTitleFixture extends FixtureTransport {
  @override
  Stream<ChatEvent> get events => Stream.value(
    const ChatEvent.snapshot(
      generation: 1,
      sequence: 0,
      messages: [
        ChatMessage(id: 'first', role: ChatRole.user, text: _longPrompt),
      ],
    ),
  );
}

class _EmptyChatFixture extends FixtureTransport {
  int sent = 0;

  @override
  Stream<ChatEvent> get events => Stream.value(
    const ChatEvent.snapshot(generation: 1, sequence: 0, messages: []),
  );

  @override
  Future<void> sendPrompt(String text) async => sent++;
}

void main() {
  testWidgets('chat body right swipe opens the existing session menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = ChatController(_LongTitleFixture());
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: ChatShell(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    final bar = find.byKey(const ValueKey('floating-header'));
    expect(tester.getSize(bar).height, greaterThanOrEqualTo(48));
    const start = Offset(140, 340);
    await tester.dragFrom(start, const Offset(-110, 0));
    await tester.dragFrom(start, const Offset(22, 0));
    await tester.dragFrom(start, const Offset(12, 110));
    await tester.pumpAndSettle();
    expect(find.text('新建会话').hitTestable(), findsNothing);
    await tester.dragFrom(start, const Offset(142, 4));
    await tester.pumpAndSettle();
    expect(find.text('新建会话').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('an open welcome view updates every hour without remounting', (
    tester,
  ) async {
    var now = DateTime(2026, 11, 22, 23, 59, 59);
    final controller = ChatController(_EmptyChatFixture());
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageList(controller: controller, now: () => now),
        ),
      ),
    );
    final greeting = find.byKey(const ValueKey('welcome-greeting'));
    String text() => tester.widget<Text>(greeting).data!;
    expect(text(), '睡前有件事想弄明白吗？');
    final greetings = <String>{text()};
    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(text(), '夜深了，想聊点什么？');
    greetings.add(text());
    for (var hour = 1; hour < 23; hour++) {
      now = now.add(const Duration(hours: 1));
      await tester.pump(const Duration(hours: 1));
      expect(greetings.add(text()), isTrue, reason: 'hour $hour');
    }
    expect(greetings, hasLength(24));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  // The welcome starter cards were retired by the welcome redesign
  // (welcome_layout_test asserts `welcome-suggestion-*` finds nothing, and its
  // large-text case covers reachability). What remains true of a new chat is
  // kept here: the brand sits centred over the greeting, and a typed draft is
  // never sent by the welcome page itself.
  testWidgets('new chat welcome centres the brand and never sends a draft', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final transport = _EmptyChatFixture();
    final controller = ChatController(transport);
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: ChatShell(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('welcome-brand')), findsOneWidget);
    final brand = tester.getRect(find.byKey(const ValueKey('welcome-brand')));
    final greeting = tester.getRect(
      find.byKey(const ValueKey('welcome-greeting')),
    );
    expect(brand.center.dx, closeTo(greeting.center.dx, .01));
    expect(brand.bottom, lessThanOrEqualTo(greeting.top));
    final input = find.byKey(const ValueKey('composer-input'));
    await tester.enterText(input, '已有草稿');
    await tester.pump();
    final editable = find.descendant(
      of: input,
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(editable).controller.text, '已有草稿');
    expect(transport.sent, 0);
    expect(transport.submissions, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
  testWidgets(
    'header scrolls the whole first line before a Host title arrives',
    (tester) async {
      final controller = ChatController(_LongTitleFixture());
      await tester.pumpWidget(
        MaterialApp(home: ChatShell(controller: controller)),
      );
      await tester.pump();
      expect(
        tester
            .widget<OverflowTitle>(
              find.byKey(const ValueKey('conversation-title')),
            )
            .text,
        _longPrompt,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );
  testWidgets('renders the complete fixture lifecycle', (tester) async {
    final transport = FixtureTransport();
    final controller = ChatController(transport);
    var fallbackOpened = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: ChatShell(
          controller: controller,
          onOpenWebFallback: () => fallbackOpened++,
        ),
      ),
    );
    await tester.pump();

    // The header names the conversation, not the product: the fixture's first
    // prompt stands in until the Host reports a real session title.
    final title = tester.widget<OverflowTitle>(
      find.byKey(const ValueKey('conversation-title')),
    );
    expect(title.text, '帮我检查一下项目状态，并说明接下来该做什么。');
    expect(find.text('DSH', findRichText: true), findsNothing);
    expect(find.text('帮我检查一下项目状态，并说明接下来该做什么。'), findsOneWidget);
    expect(find.byKey(const ValueKey('composer-input')), findsOneWidget);
    expect(find.byTooltip('fixture 模式'), findsOneWidget);
    expect(find.byKey(const ValueKey('composer-send')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('composer-input')),
      '继续检查',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pump();
    // The new turn scrolls its title to the top; let that motion finish before
    // aiming at rows, as a person's finger would.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.ensureVisible(find.byKey(const ValueKey('approval-approve')));
    expect(find.text('允许继续读取吗？'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('approval-approve')),
        matching: find.byKey(const ValueKey('conversation-list')),
      ),
      findsOneWidget,
    );
    final tool = find.text('读取项目状态');
    await tester.scrollUntilVisible(
      tool,
      120,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('conversation-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(tool, findsOneWidget);
    expect(find.byType(ExecutionGroupHeader), findsOneWidget);
    expect(
      tester.widget<ExecutionGroupHeader>(find.byType(ExecutionGroupHeader)).expanded,
      isFalse,
    );
    expect(find.byKey(const ValueKey('approval-approve')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('approval-approve')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('approval-approve')));
    await tester.pump();
    expect(find.text('检查完成：当前可以继续做 Flutter 聊天页的协议接线。'), findsOneWidget);
    expect(find.byKey(const ValueKey('approval-approve')), findsNothing);

    transport.emitQuestion();
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('question-input')));
    expect(find.text('接下来想看什么？'), findsOneWidget);
    expect(find.byKey(const ValueKey('question-input')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('question-input')));
    await tester.enterText(find.byKey(const ValueKey('question-input')), '继续');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('question-submit')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('question-submit')));
    await tester.pump();
    expect(find.text('已记录你的回答：继续'), findsOneWidget);

    transport.emitDisconnect();
    await tester.pump();
    expect(find.text('连接已中断'), findsOneWidget);
    expect(find.byKey(const ValueKey('connection-retry')), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    // The header no longer carries a status line; recovery shows as the
    // failure strip going away with the controller back to ready.
    expect(find.text('连接已中断'), findsNothing);
    expect(controller.state.status, ChatStatus.ready);

    transport.emitGap();
    await tester.pump();
    await tester.pump();
    expect(controller.state.needsResync, isFalse);
    expect(controller.state.generation, 3);

    transport.emitError();
    await tester.pump();
    await tester.pump();
    expect(find.text('引擎连接失败'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.pump();
    expect(find.text('引擎连接失败'), findsNothing);
    expect(controller.state.status, ChatStatus.ready);

    await tester.pump();
    await openHeaderCard(tester, 'runtime');
    await tester.pumpAndSettle();
    final webFallback = find.byKey(const ValueKey('runtime-web-fallback'));
    await tester.ensureVisible(webFallback);
    await tester.tap(webFallback);
    await tester.pump();
    expect(fallbackOpened, 1);
    controller.dispose();
  });

  testWidgets('queues a prompt while a turn is waiting for action', (
    tester,
  ) async {
    final transport = FixtureTransport();
    final controller = ChatController(transport);
    await tester.pumpWidget(
      MaterialApp(home: ChatShell(controller: controller)),
    );
    await tester.pump();

    await tester.enterText(
      find.byKey(const ValueKey('composer-input')),
      '排到下一轮',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('composer-input')),
      '插话内容',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('queue-card')));
    await tester.pump();
    expect(find.text('排队中 1 条'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('composer-input')),
      '第二条排队',
    );
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('composer-send')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pump();
    expect(find.text('排队中 2 条'), findsOneWidget);
    final dispatch = find.widgetWithText(TextButton, '发送下一条');
    expect(tester.widget<TextButton>(dispatch).onPressed, isNull);
    expect(controller.state.queuedPrompts, ['插话内容', '第二条排队']);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-stop')));
    await tester.pump();
    expect(tester.widget<TextButton>(dispatch).onPressed, isNotNull);
    await tester.pump();
    await tester.tap(dispatch);
    await tester.pump();
    expect(controller.state.queuedPrompts, ['第二条排队']);
    expect(
      controller.state.messages.where((m) => m.text == '插话内容'),
      hasLength(1),
    );
    expect(find.text('排队中 1 条'), findsOneWidget);
    controller.dispose();
  });

  testWidgets('stops a waiting action', (tester) async {
    final transport = FixtureTransport();
    final controller = ChatController(transport);
    await tester.pumpWidget(
      MaterialApp(home: ChatShell(controller: controller)),
    );
    await tester.pump();

    await tester.enterText(
      find.byKey(const ValueKey('composer-input')),
      '停止测试',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pump();
    // Let the new turn's pin motion finish before aiming at its rows.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('approval-stop')),
      240,
      scrollable: find
          .descendant(
            of: find.byType(ListView).first,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('approval-stop')));
    await tester.pump();

    final stopped = find.text('已取消 · 读取项目状态');
    await tester.scrollUntilVisible(
      stopped,
      120,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('conversation-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(stopped, findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ExecutionGroupHeader),
        matching: find.byIcon(Icons.stop_rounded),
      ),
      findsOneWidget,
    );
    await tester.tap(stopped);
    await tester.pumpAndSettle();
    expect(find.text('已停止'), findsOneWidget);
    expect(find.byKey(const ValueKey('approval-card')), findsNothing);
    controller.dispose();
  });
}
