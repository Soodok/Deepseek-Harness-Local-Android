import 'dart:async';

import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/state/composer_draft.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/dsh_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:flutter/widgets.dart' as widgets;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A link whose every event the test emits by hand.
class _ScriptedTransport implements DshTransport {
  final _events = EventStreamController();
  int _sequence = 0;

  @override
  Stream<ChatEvent> get events => _events.stream;

  @override
  bool get isFixture => false;

  @override
  Future<void> connect() async {
    _events.add(
      ChatEvent.snapshot(
        generation: 1,
        sequence: 0,
        messages: const [
          ChatMessage(id: 'u0', role: ChatRole.user, text: '整理本周的发布计划'),
        ],
      ),
    );
    _sequence = 1;
  }

  void token(String text, {bool done = false}) => _events.add(
    ChatEvent.delta(
      generation: 1,
      sequence: _sequence++,
      messageId: 'live',
      role: ChatRole.assistant,
      text: text,
      done: done,
    ),
  );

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
  Future<void> close() => _events.close();
}

/// Counts rebuilds of the shell's top bar, which stands for the chrome: it is
/// built by the same builder as the backdrop, composer frame and banners.
class _ChromeRebuilds {
  int topBar = 0;

  void call(widgets.Element element, bool builtOnce) {
    if (element.widget.runtimeType.toString() == '_TopBar') topBar++;
  }
}

Future<(_ScriptedTransport, ComposerDraft)> _pumpShell(
  WidgetTester tester,
) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final transport = _ScriptedTransport();
  final controller = ChatController(transport);
  final draft = ComposerDraft();
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      themeAnimationDuration: Duration.zero,
      home: ChatShell(controller: controller, draft: draft),
    ),
  );
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 600));
  return (transport, draft);
}

_ChromeRebuilds _countChrome() {
  final counter = _ChromeRebuilds();
  widgets.debugOnRebuildDirtyWidget = counter.call;
  addTearDown(() => widgets.debugOnRebuildDirtyWidget = null);
  return counter;
}

void main() {
  testWidgets('streamed tokens update the transcript without rebuilding the '
      'shell chrome', (tester) async {
    final (transport, _) = await _pumpShell(tester);
    transport.token('第一段');
    await tester.pump(const Duration(milliseconds: 16));

    final chrome = _countChrome();
    for (var i = 0; i < 10; i++) {
      transport.token(' 片段$i');
      await tester.pump(const Duration(milliseconds: 16));
    }
    widgets.debugOnRebuildDirtyWidget = null;

    // The transcript must still follow every token: narrowing the chrome is
    // only correct if the text keeps arriving.
    expect(find.textContaining('片段9', findRichText: true), findsOneWidget);
    expect(chrome.topBar, 0);
  });

  testWidgets('typing rebuilds the chrome only when the draft turns '
      'non-empty', (tester) async {
    final (_, draft) = await _pumpShell(tester);

    final chrome = _countChrome();
    for (var i = 1; i <= 10; i++) {
      draft.record('草稿' * i);
      await tester.pump(const Duration(milliseconds: 16));
    }
    widgets.debugOnRebuildDirtyWidget = null;

    // One rebuild for the blank -> non-blank edge (the recovered-draft strip
    // reads it), none for the nine keystrokes after it.
    expect(chrome.topBar, 1);
  });

  testWidgets('a status change still reaches the chrome', (tester) async {
    final (transport, _) = await _pumpShell(tester);
    final chrome = _countChrome();

    transport.token('开始');
    await tester.pump(const Duration(milliseconds: 16));
    final afterStart = chrome.topBar;
    transport.token('结束', done: true);
    await tester.pump(const Duration(milliseconds: 16));
    widgets.debugOnRebuildDirtyWidget = null;

    // ready -> streaming and streaming -> ready each move the status label.
    expect(afterStart, 1);
    expect(chrome.topBar, 2);
  });
}
