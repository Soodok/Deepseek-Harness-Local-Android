import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_native_chat/main.dart';
import 'package:dsh_native_chat/src/model/engine_session.dart';
import 'package:dsh_native_chat/src/model/engine_workspace.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:dsh_native_chat/src/ui/session_drawer.dart';

final _sidebar = find.byKey(const ValueKey('session-sidebar'));
final _menu = find.byKey(const ValueKey('session-menu'));
final _input = find.byKey(const ValueKey('composer-input'));

void _size(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
}

void main() {
  testWidgets('a wide portrait window keeps session actions beside the chat', (
    tester,
  ) async {
    _size(tester, const Size(840, 1100));
    addTearDown(tester.view.reset);
    final controller = ChatController(FixtureTransport());
    addTearDown(controller.dispose);
    const session = EngineSession(id: 'sample', updatedAt: 1, title: 'Sample');
    final opened = <String>[];
    final created = <String?>[];
    final catalog = EngineWorkspaceCatalog()
      ..accept({
        'type': 'baseline',
        'value': {
          'archivedSessionIds': <String>[],
          'pinnedSessionIds': <String>[],
          'items': [
            {
              'workspaceId': 'project',
              'title': 'Project',
              'path': '/project',
              'sessionIds': ['sample'],
            },
          ],
        },
      });
    await tester.pumpWidget(
      MaterialApp(
        home: SessionWorkspaceScope(
          catalog: catalog,
          online: true,
          error: null,
          onCreate: (workspace) => created.add(workspace?.id),
          child: ChatShell(
            controller: controller,
            sessions: const [session],
            onOpenSession: (row) => opened.add(row.id),
            onNewSession: () async {
              created.add(null);
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_sidebar, findsOneWidget);
    expect(find.byType(Drawer), findsNothing);
    expect(
      tester.getRect(_sidebar).right,
      lessThan(tester.getRect(_input).left),
    );
    await tester.tap(find.byKey(const ValueKey('session-row-sample')));
    await tester.tap(
      find.byKey(const ValueKey('new-session-workspace-project')),
    );
    await tester.tap(find.text('新建会话'));
    await tester.pumpAndSettle();
    expect(opened, ['sample']);
    expect(created, ['project', null]);
    expect(_sidebar, findsOneWidget);
  });

  testWidgets(
    'resizing keeps the editor and switches between sidebar and drawer',
    (tester) async {
      _size(tester, const Size(1280, 800));
      addTearDown(tester.view.reset);
      final controller = ChatController(FixtureTransport());
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(home: ChatShell(controller: controller)),
      );
      await tester.pumpAndSettle();
      expect(_sidebar, findsOneWidget);
      await tester.enterText(_input, 'unsent draft');
      final editable = find.descendant(
        of: _input,
        matching: find.byType(EditableText),
      );
      final editor = tester.state<EditableTextState>(editable);
      final focus = tester.widget<EditableText>(editable).focusNode;
      expect(focus.hasFocus, isTrue);

      _size(tester, const Size(839, 600));
      await tester.pumpAndSettle();
      expect(_sidebar, findsNothing);
      expect(tester.state(editable), same(editor));
      expect(focus.hasFocus, isTrue);
      expect(
        tester.widget<EditableText>(editable).controller.text,
        'unsent draft',
      );
      await tester.tap(_menu);
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsOneWidget);

      _size(tester, const Size(1280, 800));
      await tester.pumpAndSettle();
      expect(_sidebar, findsOneWidget);
      expect(find.byType(Drawer), findsNothing);
      expect(tester.state(editable), same(editor));
      expect(
        tester.widget<EditableText>(editable).controller.text,
        'unsent draft',
      );
    },
  );

  testWidgets(
    'sidebar preference survives restart and settings returns to chat',
    (tester) async {
      _size(tester, const Size(1280, 800));
      addTearDown(tester.view.reset);
      const channel = MethodChannel('app.dsh.mobile/native_chat');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      bool? saved;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'readAppearance':
            return {
              'mode': 'light',
              if (saved != null) 'sessionSidebarOpen': '$saved',
            };
          case 'writeSessionSidebar':
            saved = call.arguments['open'] as bool;
            return true;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(const DshApp(preview: true));
      await tester.pumpAndSettle();
      expect(_sidebar, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('account-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-back')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('settings-back')));
      await tester.pumpAndSettle();
      expect(_sidebar, findsOneWidget);

      await tester.tap(_menu);
      await tester.pumpAndSettle();
      expect(_sidebar, findsNothing);
      expect(saved, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        const DshApp(
          preview: true,
          initialAppearance: {'sessionSidebarOpen': 'false'},
        ),
      );
      expect(_sidebar, findsNothing);
      await tester.pumpAndSettle();
      expect(_sidebar, findsNothing);
      await tester.tap(_menu);
      await tester.pumpAndSettle();
      expect(_sidebar, findsOneWidget);
      expect(saved, isTrue);
    },
  );

  testWidgets('sidebar preference rolls back when host persistence fails', (
    tester,
  ) async {
    _size(tester, const Size(1280, 800));
    addTearDown(tester.view.reset);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('app.dsh.mobile/native_chat');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'readAppearance') {
        return {'mode': 'light', 'sessionSidebarOpen': true};
      }
      if (call.method == 'writeSessionSidebar') return false;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(const DshApp(preview: true));
    await tester.pumpAndSettle();
    expect(_sidebar, findsOneWidget);
    await tester.tap(_menu);
    await tester.pumpAndSettle();

    expect(_sidebar, findsOneWidget);
    expect(find.text('侧栏状态未能保存，已恢复原设置。'), findsOneWidget);
  });
}
