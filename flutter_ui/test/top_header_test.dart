import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'header_test_helpers.dart';

Future<ChatController> _pump(
  WidgetTester tester, {
  Future<bool> Function()? onNewSession,
}) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final controller = ChatController(FixtureTransport());
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: ChatShell(controller: controller, onNewSession: onNewSession),
    ),
  );
  await tester.pump();
  return controller;
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('the bar is menu, title, deck and more', (tester) async {
    await _pump(tester);
    final header = _key('floating-header');
    for (final key in [
      'session-menu',
      'conversation-title',
      'header-deck',
      'header-more',
    ]) {
      expect(
        find.descendant(of: header, matching: _key(key)),
        findsOneWidget,
        reason: key,
      );
    }
    for (final key in [
      'conversation-search-open',
      'runtime-selector',
      'subagent-selector',
      'conversation-status-line',
      'conversation-status-dot',
    ]) {
      expect(_key(key), findsNothing, reason: '$key is retired');
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the default deck is search, runtime and new chat', (
    tester,
  ) async {
    await _pump(tester, onNewSession: () async => true);
    for (final id in ['search', 'runtime', 'new']) {
      expect(_key('header-card-$id'), findsOneWidget, reason: id);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the search card opens the transcript search', (tester) async {
    await _pump(tester);
    await tester.tap(_key('header-deck'));
    await _settle(tester);
    expect(_key('conversation-search-input'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the runtime card opens the runtime panel', (tester) async {
    await _pump(tester);
    await openHeaderCard(tester, 'runtime');
    expect(_key('runtime-web-fallback'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the new chat card starts a new conversation', (tester) async {
    var started = 0;
    await _pump(
      tester,
      onNewSession: () async {
        started++;
        return true;
      },
    );
    await openHeaderCard(tester, 'new');
    expect(started, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a card added in the editor joins the deck and works', (
    tester,
  ) async {
    await _pump(tester);
    await tester.tap(_key('header-more'));
    await _settle(tester);
    await tester.tap(_key('header-edit'));
    await _settle(tester);
    final add = _key('header-edit-add-sessions');
    await tester.scrollUntilVisible(
      add,
      200,
      scrollable: find
          .descendant(
            of: _key('header-editor'),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(add);
    await _settle(tester);
    Navigator.of(tester.element(_key('header-editor'))).pop();
    await _settle(tester);
    expect(_key('header-card-sessions'), findsOneWidget);
    await openHeaderCard(tester, 'sessions');
    expect(find.byType(Drawer), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a prompt card fills the composer without sending', (
    tester,
  ) async {
    final controller = await _pump(tester);
    final before = controller.state.messages.length;
    await tester.tap(_key('header-more'));
    await _settle(tester);
    await tester.tap(_key('header-edit'));
    await _settle(tester);
    final create = _key('header-edit-new-prompt');
    await tester.scrollUntilVisible(
      create,
      200,
      scrollable: find
          .descendant(
            of: _key('header-editor'),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    // The editor opens at half height: built is not the same as on screen.
    await tester.ensureVisible(create);
    await _settle(tester);
    await tester.tap(create);
    await _settle(tester);
    await tester.enterText(_key('header-prompt-title'), '总结');
    await tester.enterText(_key('header-prompt-text'), '总结这段对话的要点');
    await tester.pump();
    await tester.tap(_key('header-prompt-save'));
    await _settle(tester);
    Navigator.of(tester.element(_key('header-editor'))).pop();
    await _settle(tester);
    final row = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('header-row-prompt:'),
    );
    await tester.tap(_key('header-more'));
    await _settle(tester);
    await tester.tap(row);
    await _settle(tester);
    final input = tester.widget<TextField>(_key('composer-input'));
    expect(input.controller!.text, '总结这段对话的要点');
    expect(controller.state.messages.length, before);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('without a host the symbol choice still works for this run', (
    tester,
  ) async {
    await _pump(tester);
    await tester.longPress(_key('header-deck'));
    await _settle(tester);
    expect(_key('header-symbol-search'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
