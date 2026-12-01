import 'dart:typed_data';

import 'package:dsh_native_chat/src/bridge/shared_draft_inbox.dart';
import 'package:dsh_native_chat/src/model/composer_model.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/state/composer_draft.dart';
import 'package:dsh_native_chat/src/state/session_prompt_queue.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/composer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('sharing into an occupied composer preserves text and only appends files', (tester) async {
    final transport = FixtureTransport();
    final controller = ChatController(transport);
    final draft = ComposerDraft();
    addTearDown(controller.dispose);
    addTearDown(draft.dispose);
    controller.addAttachments([PromptAttachment(id: 'old', name: 'notes.txt', bytes: Uint8List(1))]);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Composer(
      controller: controller, draft: draft, sharedSessionId: 'session-a',
    ))));
    await tester.enterText(find.byType(EditableText), 'keep my text');
    await importSharedDraft(
      controller: controller, current: () => true,
      rows: [SharedDraftFile('batch/1', 'image.png', '/image', 1, false)],
      read: (_) async => Uint8List(1), confirm: (_) async {},
    );
    await tester.pump();
    expect(tester.widget<EditableText>(find.byType(EditableText)).controller.text, 'keep my text');
    expect(draft.text, 'keep my text');
    expect(controller.attachments.map((a) => a.id), ['old', 'shared:batch/1']);
    expect(transport.submissions, isEmpty);
  });

  test('a stale inbox list cannot move queued files back into a reopened draft', () async {
    final queue = SessionPromptQueue();
    final transport = FixtureTransport();
    final first = ChatController(transport, queue: queue);
    await first.start();
    await transport.sendPrompt('busy');
    await Future<void>.delayed(Duration.zero);
    final row = SharedDraftFile('batch/0', 'photo', '/photo', 1, true);
    Future<void> refresh(ChatController controller) => importSharedDraft(
      controller: controller, current: () => true, rows: [row],
      read: (_) async => Uint8List.fromList([7]), confirm: (_) async {},
    );
    await refresh(first);
    expect(await first.sendPrompt('my draft'), isTrue);
    expect(first.attachments, isEmpty);
    expect(queue.items.single.text, 'my draft');
    first.dispose();
    final reopened = ChatController(FixtureTransport(), queue: queue);
    addTearDown(reopened.dispose);
    await refresh(reopened);
    expect(reopened.attachments, isEmpty);
    expect(queue.items.single.attachments.single.bytes, [7]);
    expect(transport.submissions, isEmpty);
  });

  test('multiple shares append once; a lost confirmation can be retried', () async {
    final transport = FixtureTransport();
    final controller = ChatController(transport);
    addTearDown(controller.dispose);
    controller.addAttachments([
      PromptAttachment(id: 'existing', name: 'old', bytes: Uint8List(1)),
    ]);
    final seen = <String>[];
    var refused = true;
    Future<void> receive() => importSharedDraft(
      controller: controller,
      current: () => true,
      rows: [
        for (final id in ['a', 'b'])
          SharedDraftFile(id, 'same.txt', '/$id', 1, false),
      ],
      read: (_) async => Uint8List(1),
      confirm: (id) async {
        expect(controller.attachments.any((f) => f.id == 'shared:$id'), isTrue);
        if (refused) throw StateError('lost receipt');
        seen.add(id);
      },
    );
    await expectLater(receive(), throwsStateError);
    refused = false;
    await receive();
    expect(controller.attachments.map((f) => f.id), ['existing', 'shared:a', 'shared:b']);
    expect(seen, ['a', 'b']);
    expect(transport.submissions, isEmpty);
  });

  test('switching chat during a read neither appends nor confirms', () async {
    final controller = ChatController(FixtureTransport());
    addTearDown(controller.dispose);
    var current = true;
    await importSharedDraft(
      controller: controller,
      current: () => current,
      rows: [SharedDraftFile('id', 'a', '/a', 1, false)],
      read: (_) async { current = false; return Uint8List(1); },
      confirm: (_) async => fail('confirmed for the wrong chat'),
    );
    expect(controller.attachments, isEmpty);
  });
}
