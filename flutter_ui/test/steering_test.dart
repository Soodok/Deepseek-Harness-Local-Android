import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/composer_model.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/state/session_prompt_queue.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/dsh_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A Host transport whose turns run until finished; [steering] says whether it
/// declares Chat steering support.
class _Transport implements DshTransport, ComposerTransport {
  _Transport({this.snapshot = const []});

  final List<ChatMessage> snapshot;
  final _events = EventStreamController();
  int _sequence = 0;
  final sent = <PromptSubmission>[];

  @override
  Stream<ChatEvent> get events => _events.stream;
  @override
  bool get isFixture => false;
  @override
  List<ComposerModel> get models => const [ComposerModel('m-one', '模型一', '演示')];

  @override
  Future<void> connect() async {
    _events.add(
      ChatEvent.snapshot(generation: 1, sequence: 0, messages: snapshot),
    );
    _sequence = 1;
  }

  void startTurn(String text) {
    _events.add(
      ChatEvent.delta(
        generation: 1,
        sequence: _sequence++,
        messageId: 'user-' + _sequence.toString(),
        role: ChatRole.user,
        text: text,
        done: true,
      ),
    );
    _events.add(
      ChatEvent.delta(
        generation: 1,
        sequence: _sequence++,
        messageId: 'assistant-' + _sequence.toString(),
        role: ChatRole.assistant,
        text: '正在回答',
        done: false,
      ),
    );
  }

  @override
  Future<void> sendPrompt(String text) async {}
  @override
  Future<void> sendSubmission(PromptSubmission submission) async {
    sent.add(submission);
    if (!submission.steer) startTurn(submission.text);
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> reconnect() async {}
  @override
  Future<void> approve(String requestId) async {}
  @override
  Future<void> answer(String requestId, String answer) async {}
  @override
  Future<void> close() => _events.close();
}

class _SteeringTransport extends _Transport implements SteeringTransport {
  _SteeringTransport();

  Object? failure;

  @override
  Future<void> sendSubmission(PromptSubmission submission) async {
    if (failure case final error?) {
      sent.add(submission);
      throw error;
    }
    await super.sendSubmission(submission);
  }

  void endTurn() =>
      _events.add(ChatEvent.turnComplete(generation: 1, sequence: _sequence++));
}

Future<ChatController> _running(
  _Transport transport, {
  SessionPromptQueue? queue,
}) async {
  final controller = ChatController(transport, queue: queue);
  await controller.start();
  await Future<void>.delayed(Duration.zero);
  await controller.sendPrompt('opening ask');
  await Future<void>.delayed(Duration.zero);
  expect(controller.isBusy, isTrue);
  return controller;
}

Finder get _input => find.byKey(const ValueKey('composer-input'));
Finder get _send => find.byKey(const ValueKey('composer-send'));

Future<void> _pump(WidgetTester tester, ChatController controller) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: ChatShell(controller: controller),
    ),
  );
  await tester.pump();
  await tester.pump();
}

/// Running turns animate forever, so wait a fixed time for sheets instead.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

void main() {
  test('a steered message goes to the Host now instead of the queue', () async {
    final transport = _SteeringTransport();
    final controller = await _running(transport);
    expect(controller.canSteer, isTrue);

    expect(
      await controller.sendPrompt('also check tests', steer: true),
      isTrue,
    );
    expect(transport.sent.last.text, 'also check tests');
    expect(transport.sent.last.steer, isTrue);
    expect(controller.queuedSubmissions, isEmpty);

    // A plain send during the same turn still waits for the next one.
    await controller.sendPrompt('later');
    expect(transport.sent.map((s) => s.text), isNot(contains('later')));
    expect(controller.queuedSubmissions.single.text, 'later');
    controller.dispose();
  });

  test('a Host without steering keeps a steer request in the queue', () async {
    final transport = _Transport();
    final controller = await _running(transport);
    expect(controller.canSteer, isFalse);

    await controller.sendPrompt('also check tests', steer: true);
    expect(transport.sent.map((s) => s.text), ['opening ask']);
    expect(controller.queuedSubmissions.single.steer, isFalse);
    controller.dispose();
  });

  test('the queue head can be moved into the running turn', () async {
    final transport = _SteeringTransport();
    final controller = await _running(transport);
    await controller.sendPrompt('queued one');
    expect(controller.queuedSubmissions, hasLength(1));

    await controller.steerNextQueued();
    expect(transport.sent.last.text, 'queued one');
    expect(transport.sent.last.steer, isTrue);
    expect(controller.queuedSubmissions, isEmpty);
    controller.dispose();
  });

  test('a lost steer receipt survives reopening and a normal retry', () async {
    final queue = SessionPromptQueue();
    final first = _SteeringTransport();
    final old = await _running(first, queue: queue);
    await old.sendPrompt('follow up');
    first.failure = const PromptOutcomeUnknown();
    await old.steerNextQueued();
    final attempt = first.sent.last;
    expect(attempt.steer, isTrue);
    expect(old.queueNotice, PromptOutcomeUnknown.notice);
    old.dispose();

    final peer = _SteeringTransport();
    final reopened = await _running(peer, queue: queue);
    addTearDown(reopened.dispose);
    peer.failure = const PromptOutcomeUnknown();
    await reopened.steerNextQueued();
    expect(peer.sent.last, same(attempt));
    peer.endTurn();
    await Future<void>.delayed(Duration.zero);
    peer.failure = null;
    await reopened.sendNextQueued();
    expect(peer.sent, hasLength(3));
    expect(peer.sent.last, same(attempt));
    expect(reopened.queuedSubmissions, isEmpty);
    expect(reopened.queueNotice, isNull);
  });

  test('a rejected steer can still start a normal turn', () async {
    final peer = _SteeringTransport();
    final controller = await _running(peer);
    addTearDown(controller.dispose);
    await controller.sendPrompt('follow up');
    final original = controller.queuedSubmissions.single;
    peer.failure = const TransportException('rejected');
    await controller.steerNextQueued();
    peer.endTurn();
    await Future<void>.delayed(Duration.zero);
    peer.failure = null;
    await controller.sendNextQueued();
    expect(peer.sent.last, same(original));
    expect(peer.sent.last.steer, isFalse);
    expect(controller.queuedSubmissions, isEmpty);
  });

  test('removing an unconfirmed head releases its receipt only', () async {
    final peer = _SteeringTransport();
    final controller = await _running(peer);
    addTearDown(controller.dispose);
    await controller.sendPrompt('same');
    await controller.sendPrompt('same');
    peer.failure = const PromptOutcomeUnknown();
    await controller.steerNextQueued();
    final attempt = peer.sent.last;
    controller.removeQueued(controller.queuedSubmissions.first);
    expect(controller.queueNotice, isNull);
    peer.failure = null;
    await controller.steerNextQueued();
    expect(peer.sent.last, isNot(same(attempt)));
    expect(controller.queuedSubmissions, isEmpty);
  });

  testWidgets('long-pressing send while running offers 插话 and steers', (
    tester,
  ) async {
    final transport = _SteeringTransport();
    final controller = (await tester.runAsync(() => _running(transport)))!;
    await _pump(tester, controller);
    await tester.enterText(_input, '换个思路');
    await tester.pump();

    final haptics = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add(call.arguments as String);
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
    await tester.longPress(_send);
    await _settle(tester);
    expect(find.byKey(const ValueKey('send-mode-queue')), findsOneWidget);
    // Opening the choice is confirmed with one firmer tick.
    expect(haptics, ['HapticFeedbackType.mediumImpact']);
    await tester.tap(find.byKey(const ValueKey('send-mode-steer')));
    await _settle(tester);

    expect(transport.sent.last.text, '换个思路');
    expect(transport.sent.last.steer, isTrue);
    expect(controller.queuedSubmissions, isEmpty);
    controller.dispose();
  });

  testWidgets('long-press offers nothing when the Host cannot steer', (
    tester,
  ) async {
    final controller = (await tester.runAsync(() => _running(_Transport())))!;
    await _pump(tester, controller);
    await tester.enterText(_input, '换个思路');
    await tester.pump();

    await tester.longPress(_send);
    await _settle(tester);
    expect(find.byKey(const ValueKey('send-mode-steer')), findsNothing);
    controller.dispose();
  });

  testWidgets('the queue tray offers 插话 only while steering is possible', (
    tester,
  ) async {
    final transport = _SteeringTransport();
    final controller = (await tester.runAsync(() => _running(transport)))!;
    await tester.runAsync(() => controller.sendPrompt('queued one'));
    await _pump(tester, controller);

    await tester.tap(find.byKey(const ValueKey('queue-steer')));
    await _settle(tester);
    expect(transport.sent.last.steer, isTrue);
    expect(transport.sent.last.text, 'queued one');
    controller.dispose();

    final plain = (await tester.runAsync(() => _running(_Transport())))!;
    await tester.runAsync(() => plain.sendPrompt('queued one'));
    await _pump(tester, plain);
    expect(find.byKey(const ValueKey('queue-steer')), findsNothing);
    plain.dispose();
  });

  testWidgets('a steering message sits inside its turn, not as a new turn', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final controller = ChatController(
      _Transport(
        snapshot: const [
          ChatMessage(id: 'ask', role: ChatRole.user, text: '开场提问'),
          ChatMessage(id: 'mid', role: ChatRole.steering, text: '顺便看测试'),
          ChatMessage(id: 'answer', role: ChatRole.assistant, text: '好的'),
        ],
      ),
    );
    await tester.runAsync(controller.start);
    await _pump(tester, controller);

    expect(find.byKey(const ValueKey('steering-mid')), findsOneWidget);
    expect(find.text('顺便看测试'), findsOneWidget);
    // Turns are announced to screen readers rather than labelled on screen:
    // the ask opens turn 1 and the steering message opens none.
    expect(find.bySemanticsLabel(RegExp('回合 1')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('回合 2')), findsNothing);
    semantics.dispose();
    controller.dispose();
  });
}
