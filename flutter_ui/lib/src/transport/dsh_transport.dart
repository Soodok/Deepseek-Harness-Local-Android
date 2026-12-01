import 'dart:async';

import '../model/chat_model.dart';
import 'dsh_rpc_connection.dart';

abstract interface class DshTransport {
  Stream<ChatEvent> get events;
  bool get isFixture;

  Future<void> connect();
  Future<void> reconnect();
  Future<void> sendPrompt(String text);
  Future<void> stop();
  Future<void> approve(String requestId);
  Future<void> answer(String requestId, String answer);
  Future<void> close();
}

abstract interface class ApprovalRejectionTransport {
  Future<void> rejectApproval(String requestId);
}

abstract interface class StructuredQuestionTransport {
  Future<void> answerQuestion(String requestId, QuestionAnswer answer);
}

class TransportException implements Exception {
  const TransportException(this.message);

  final String message;

  @override
  String toString() => 'TransportException: ' + message;
}

class PromptOutcomeUnknown extends DshRpcException {
  const PromptOutcomeUnknown() : super('session/prompt-outcome-unknown', notice);

  static const notice = '尚未确认消息是否送达。可检查会话，或重新发送原消息。';
}

class EventStreamController {
  EventStreamController() : _controller = StreamController<ChatEvent>();

  final StreamController<ChatEvent> _controller;

  Stream<ChatEvent> get stream => _controller.stream;

  void add(ChatEvent event) => _controller.add(event);

  Future<void> close() {
    unawaited(_controller.close());
    return Future<void>.value();
  }
}
