import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_native_chat/src/bridge/web_panel_shortcuts.dart';
import 'package:dsh_native_chat/src/model/engine_session.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/chat_strings.dart';
import 'package:dsh_native_chat/src/ui/session_drawer.dart';
import 'package:material_ui/material_ui.dart';

/// Test-only stand-in for the host registry. It never leaves the test tree.
class PanelFixture implements WebPanelShortcutProvider {
  PanelFixture([List<WebPanelShortcut>? rows])
    : rows =
          rows ??
          [
            const WebPanelShortcut(id: 'plugins', label: '插件', order: 0),
            const WebPanelShortcut(id: 'schedules', label: '定时任务', order: 10),
            const WebPanelShortcut(
              id: 'board',
              label: 'Project board',
              order: 20,
            ),
          ];

  final opened = <String>[];
  List<WebPanelShortcut> rows;
  bool available = true;
  int listCalls = 0;
  Completer<List<WebPanelShortcut>>? nextList;
  Completer<bool>? nextOpen;
  WebPanelLayout layout = const WebPanelLayout();

  @override
  Future<WebPanelLayout> readLayout() async => layout;

  @override
  Future<void> saveLayout(WebPanelLayout value) async => layout = value;

  @override
  Future<List<WebPanelShortcut>> listShortcuts() async {
    listCalls++;
    final pending = nextList;
    if (pending != null) {
      nextList = null;
      return pending.future;
    }
    return List.of(rows);
  }

  @override
  Future<bool> openShortcut(String id) async {
    opened.add(id);
    final pending = nextOpen;
    if (pending != null) {
      nextOpen = null;
      return pending.future;
    }
    return available && rows.any((row) => row.id == id);
  }
}

class PanelCalls {
  int newSession = 0;
  final openedSessions = <String>[];
  int refreshed = 0;
}

Widget preview(
  WebPanelShortcutProvider? provider, {
  bool remote = false,
  bool dark = true,
  String? language,
  PanelCalls? calls,
  bool scoped = true,
}) {
  Widget drawer = Scaffold(
    body: SessionDrawer(
      currentSessionId: 'board',
      onNewSession: () async {
        calls?.newSession++;
        return true;
      },
      onOpenSession: (row) => calls?.openedSessions.add(row.id),
      onRefreshSessions: () => calls?.refreshed++,
      sessions: [
        EngineSession(id: 'board', title: 'Plan next release', updatedAt: 100),
        EngineSession(id: 'api', title: 'Review API changes', updatedAt: 90),
      ],
    ),
  );
  if (scoped) {
    // Production passes null for a remote device; the drawer must also hide
    // the row on its own if a provider is still in scope.
    drawer = WebPanelShortcutScope(provider: provider, child: drawer);
  }
  Widget app = SessionDeviceScope(
    remoteName: remote ? 'Studio' : null,
    open: () {},
    child: drawer,
  );
  if (language != null) {
    app = DshChatLocale(languageCode: language, child: app);
  }
  return MaterialApp(
    theme: dark ? DshTheme.dark() : DshTheme.light(),
    home: app,
  );
}

Finder _key(String key) => find.byKey(ValueKey(key));

void _phone(WidgetTester tester, [Size size = const Size(320, 710)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('large registries keep the list visible and remember collapsed and ordered panels', (tester) async {
    _phone(tester, const Size(320, 580));
    const channel = MethodChannel('app.dsh.mobile/native_chat');
    final messenger = tester.binding.defaultBinaryMessenger;
    Object? saved;
    final opened = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'listWebPanelShortcuts') {
        return [for (var i = 0; i < 20; i++) {'id': 'p$i', 'label': 'Panel $i', 'order': i}];
      }
      if (call.method == 'openWebPanelShortcut') {
        opened.add(call.arguments['id'] as String);
        return true;
      }
      if (call.method == 'readWebPanelLayout') return saved;
      if (call.method == 'writeWebPanelLayout') {
        saved = call.arguments;
        return true;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final fixture = NativeWebPanelShortcuts(isCurrent: () => true);
    await tester.pumpWidget(preview(fixture));
    await tester.pumpAndSettle();
    expect(_key('web-panel-p2'), findsOneWidget);
    expect(_key('web-panel-p3'), findsNothing);
    expect(_key('session-row-board').hitTestable(), findsOneWidget);
    await tester.tap(_key('web-panels-all'));
    await tester.pumpAndSettle();
    expect(_key('web-panel-drag-p3'), findsOneWidget);
    final handle = _key('web-panel-drag-p3');
    final start = tester.getCenter(handle);
    final end = tester.getCenter(_key('web-panel-drag-p0'));
    final drag = await tester.startGesture(start);
    await tester.pump();
    await drag.moveBy(const Offset(0, -24));
    await tester.pump(const Duration(milliseconds: 300));
    await drag.moveTo(end - const Offset(0, 8));
    await tester.pump(const Duration(milliseconds: 300));
    await drag.up();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_key('web-panel-p3'), findsOneWidget);
    expect(_key('web-panel-p2'), findsNothing);
    await tester.tap(_key('web-panels-toggle'));
    await tester.pumpAndSettle();
    expect(_key('web-panel-p3'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(preview(fixture));
    await tester.pumpAndSettle();
    expect(_key('web-panel-p0'), findsNothing);
    await tester.tap(_key('web-panels-toggle'));
    await tester.pumpAndSettle();
    expect(_key('web-panel-p3'), findsOneWidget);
    await tester.tap(_key('web-panel-p3'));
    await tester.pumpAndSettle();
    expect(opened, ['p3']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('drawer receives local provider, remote switch removes it', (
    tester,
  ) async {
    _phone(tester);
    final fixture = PanelFixture();
    for (final remote in [false, true]) {
      await tester.pumpWidget(
        preview(remote ? null : fixture, remote: remote, dark: !remote),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(SessionDrawer));
      expect(
        WebPanelShortcutScope.maybeOf(context),
        remote ? isNull : same(fixture),
      );
      expect(
        find.byKey(const ValueKey('sessions-search-open')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('session-row-board')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('no provider or an empty registry adds no section', (
    tester,
  ) async {
    _phone(tester);
    await tester.pumpWidget(preview(null, scoped: false));
    await tester.pumpAndSettle();
    expect(_key('web-panel-shortcuts'), findsNothing);

    final empty = PanelFixture(const []);
    await tester.pumpWidget(preview(empty));
    await tester.pumpAndSettle();
    expect(empty.listCalls, 1);
    expect(_key('web-panel-shortcuts'), findsNothing);
    expect(find.text('网页面板'), findsNothing);
    // Everything that was there before stays.
    for (final key in [
      'session-device',
      'sessions-search-open',
      'drawer-new-session',
      'sessions-refresh',
      'session-row-board',
      'session-row-api',
    ]) {
      expect(_key(key), findsOneWidget, reason: key);
    }
  });

  testWidgets('published panels list one per row in order, then by id', (
    tester,
  ) async {
    _phone(tester, const Size(420, 760));
    final fixture = PanelFixture([
      const WebPanelShortcut(
        id: 'workspace-tools',
        label: 'Workspace tools',
        order: 40,
      ),
      const WebPanelShortcut(id: 'work-queue', label: 'Work queue', order: 40),
      const WebPanelShortcut(id: 'calendar', label: 'Calendar', order: 20),
      const WebPanelShortcut(id: 'blank', label: '   ', order: 1),
      const WebPanelShortcut(id: 'calendar', label: 'Duplicate', order: 0),
    ]);
    await tester.pumpWidget(preview(fixture));
    await tester.pumpAndSettle();

    expect(_key('web-panel-shortcuts'), findsOneWidget);
    expect(find.text('Duplicate'), findsNothing);
    expect(_key('web-panel-blank'), findsNothing);
    final ids = ['calendar', 'work-queue', 'workspace-tools'];
    final tops = [
      for (final id in ids) tester.getTopLeft(_key('web-panel-$id')).dy,
    ];
    expect(tops, orderedEquals([...tops]..sort()));
    // One per row: they share a left edge.
    final lefts = {
      for (final id in ids) tester.getTopLeft(_key('web-panel-$id')).dx,
    };
    expect(lefts, hasLength(1));
    expect(
      find.descendant(
        of: _key('web-panel-work-queue'),
        matching: find.text('Work queue'),
      ),
      findsOneWidget,
    );
    // The panels sit under 新建会话 and above the list, apart from
    // conversation rows.
    expect(
      tester.getTopLeft(_key('web-panel-shortcuts')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(_key('drawer-new-session')).dy),
    );
    expect(
      tester.getBottomLeft(_key('web-panel-shortcuts')).dy,
      lessThanOrEqualTo(tester.getTopLeft(_key('session-rows')).dy),
    );
    // Shortcuts use the same compact pitch as conversation rows.
    expect(tester.getSize(_key('web-panel-calendar')).height, 40);
    expect(tester.getSize(_key('web-panels-all')).height, 40);
    expect(tester.getSize(_key('web-panel-shortcuts')).height, lessThanOrEqualTo(164));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap sends only the stable id and never starts a session', (
    tester,
  ) async {
    _phone(tester);
    final calls = PanelCalls();
    final fixture = PanelFixture();
    await tester.pumpWidget(preview(fixture, calls: calls));
    await tester.pumpAndSettle();

    await tester.tap(_key('web-panel-schedules'));
    await tester.pumpAndSettle();

    expect(fixture.opened, ['schedules']);
    expect(calls.newSession, 0);
    expect(calls.openedSessions, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
    // Still on the same conversation: the current row is unchanged.
    expect(_key('session-row-board'), findsOneWidget);
  });

  testWidgets('a second tap while one panel is opening is ignored', (
    tester,
  ) async {
    _phone(tester);
    final fixture = PanelFixture()..nextOpen = Completer<bool>();
    final pending = fixture.nextOpen!;
    await tester.pumpWidget(preview(fixture));
    await tester.pumpAndSettle();

    // The narrow drawer scrolls the line sideways to reach later panels.
    await tester.ensureVisible(_key('web-panel-board'));
    await tester.pumpAndSettle();
    await tester.tap(_key('web-panel-board'));
    await tester.pump();
    expect(
      tester.widget<TextButton>(_key('web-panel-plugins')).onPressed,
      isNull,
    );
    await tester.tap(_key('web-panel-plugins'), warnIfMissed: false);
    await tester.pump();
    expect(fixture.opened, ['board']);

    pending.complete(true);
    await tester.pumpAndSettle();
    await tester.ensureVisible(_key('web-panel-plugins'));
    await tester.pumpAndSettle();
    await tester.tap(_key('web-panel-plugins'));
    await tester.pumpAndSettle();
    expect(fixture.opened, ['board', 'plugins']);
  });

  testWidgets('a failed open keeps the drawer and reports it', (tester) async {
    _phone(tester);
    final calls = PanelCalls();
    final fixture = PanelFixture()..available = false;
    await tester.pumpWidget(preview(fixture, calls: calls));
    await tester.pumpAndSettle();
    expect(fixture.listCalls, 1);

    // The extension is withdrawn after the drawer was drawn.
    fixture.rows = fixture.rows.where((row) => row.id != 'board').toList();
    // The narrow drawer scrolls the line sideways to reach later panels.
    await tester.ensureVisible(_key('web-panel-board'));
    await tester.pumpAndSettle();
    await tester.tap(_key('web-panel-board'));
    await tester.pumpAndSettle();

    expect(fixture.opened, ['board']);
    expect(find.text('没能打开「Project board」，请稍后再试'), findsOneWidget);
    expect(find.byType(SessionDrawer), findsOneWidget);
    expect(calls.newSession, 0);
    expect(calls.openedSessions, isEmpty);
    // The withdrawn entry goes away after the failure refresh.
    expect(fixture.listCalls, 2);
    expect(_key('web-panel-board'), findsNothing);
    expect(_key('web-panel-plugins'), findsOneWidget);
  });

  testWidgets('labels stay text in any language; chrome follows the locale', (
    tester,
  ) async {
    _phone(tester);
    final handle = tester.ensureSemantics();
    final fixture = PanelFixture([
      const WebPanelShortcut(id: 'th', label: 'ปฏิทิน', order: 1),
      const WebPanelShortcut(id: 'markup', label: '<b>Notes</b>', order: 2),
      const WebPanelShortcut(
        id: 'long',
        label: 'A very long panel name that keeps going past the drawer edge',
        order: 3,
      ),
    ])..available = false;
    await tester.pumpWidget(preview(fixture, language: 'en'));
    await tester.pumpAndSettle();

    expect(find.text('ปฏิทิน'), findsOneWidget);
    expect(find.text('<b>Notes</b>'), findsOneWidget);
    expect(find.bySemanticsLabel('Web panels'), findsOneWidget);
    expect(find.bySemanticsLabel('Open web panel: ปฏิทิน'), findsOneWidget);
    // A long name is cut, not wrapped, and does not overflow its row.
    final long = tester.getRect(_key('web-panel-long'));
    expect(long.height, 40);
    expect(
      long.right,
      lessThanOrEqualTo(tester.getTopRight(find.byType(SessionDrawer)).dx),
    );
    expect(tester.takeException(), isNull);

    await tester.tap(_key('web-panel-markup'));
    await tester.pumpAndSettle();
    expect(
      find.text('Couldn’t open “<b>Notes</b>”. Try again later.'),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('a remote device shows no local panels and never asks', (
    tester,
  ) async {
    _phone(tester);
    final fixture = PanelFixture();
    // Even with a provider left in scope, a remote device hides the row.
    await tester.pumpWidget(preview(fixture, remote: true));
    await tester.pumpAndSettle();
    expect(fixture.listCalls, 0);
    expect(_key('web-panel-shortcuts'), findsNothing);
    expect(_key('session-device'), findsOneWidget);
    expect(find.text('Studio'), findsOneWidget);
  });

  testWidgets(
    'switching to a remote device drops local rows and late answers',
    (tester) async {
      _phone(tester);
      final fixture = PanelFixture();
      await tester.pumpWidget(preview(fixture));
      await tester.pumpAndSettle();
      expect(_key('web-panel-plugins'), findsOneWidget);

      // Ask again, switch devices before the host answers.
      fixture.nextList = Completer<List<WebPanelShortcut>>();
      final late = fixture.nextList!;
      await tester.tap(_key('sessions-refresh'));
      await tester.pump();
      expect(fixture.listCalls, 2);

      await tester.pumpWidget(preview(null, remote: true));
      await tester.pump();
      expect(_key('web-panel-shortcuts'), findsNothing);

      late.complete(fixture.rows);
      await tester.pumpAndSettle();
      expect(_key('web-panel-shortcuts'), findsNothing);
      expect(fixture.opened, isEmpty);

      // Back on this device, the drawer asks the host again.
      await tester.pumpWidget(preview(fixture));
      await tester.pumpAndSettle();
      expect(fixture.listCalls, 3);
      expect(_key('web-panel-plugins'), findsOneWidget);
    },
  );

  testWidgets('the refresh button also refreshes panels; nothing polls', (
    tester,
  ) async {
    _phone(tester);
    final calls = PanelCalls();
    final fixture = PanelFixture();
    await tester.pumpWidget(preview(fixture, calls: calls));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 5));
    expect(fixture.listCalls, 1);

    fixture.rows = [
      ...fixture.rows,
      const WebPanelShortcut(id: 'notes', label: 'Notes', order: 30),
    ];
    await tester.tap(_key('sessions-refresh'));
    await tester.pumpAndSettle();
    expect(calls.refreshed, 1);
    expect(fixture.listCalls, 2);
    expect(_key('web-panel-notes'), findsNothing);
    await tester.tap(_key('web-panels-all'));
    await tester.pumpAndSettle();
    await tester.tap(_key('web-panel-option-notes'));
    await tester.pumpAndSettle();
    expect(fixture.opened, ['notes']);
  });

  testWidgets('the modal drawer asks the host each time it opens', (
    tester,
  ) async {
    _phone(tester);
    final fixture = PanelFixture();
    final key = GlobalKey<ScaffoldState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: WebPanelShortcutScope(
          provider: fixture,
          child: Scaffold(
            key: key,
            drawer: const SessionDrawer(),
            body: const SizedBox.expand(),
          ),
        ),
      ),
    );
    expect(fixture.listCalls, 0);
    for (final expected in [1, 2]) {
      key.currentState!.openDrawer();
      await tester.pumpAndSettle();
      expect(fixture.listCalls, expected);
      expect(_key('web-panel-plugins'), findsOneWidget);
      key.currentState!.closeDrawer();
      await tester.pumpAndSettle();
    }

    // A successful open closes the drawer and nothing else.
    key.currentState!.openDrawer();
    await tester.pumpAndSettle();
    await tester.tap(_key('web-panel-plugins'));
    await tester.pumpAndSettle();
    expect(fixture.opened, ['plugins']);
    expect(key.currentState!.isDrawerOpen, isFalse);
  });
}
