import 'package:dsh_native_chat/src/model/engine_session.dart';
import 'package:dsh_native_chat/src/model/engine_workspace.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/overflow_title.dart';
import 'package:dsh_native_chat/src/ui/session_drawer.dart';
import 'package:dsh_native_chat/src/ui/session_time.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// The drawer's rows line up on one left edge, say "running" in one place,
// and do not repeat what their day heading already says.

final _now = DateTime(2026, 12, 14, 21, 30);
int _at(int daysAgo, int hour, int minute) =>
    DateTime(2026, 12, 14 - daysAgo, hour, minute).millisecondsSinceEpoch;

final _sessions = [
  EngineSession(
    id: 'run',
    updatedAt: _at(0, 21, 20),
    title: '统一工具卡片',
    running: true,
  ),
  EngineSession(id: 'cur', updatedAt: _at(0, 20, 5), title: '气泡对话改版'),
  EngineSession(id: 'pin', updatedAt: _at(3, 10, 0), title: '项目说明'),
  EngineSession(id: 'y1', updatedAt: _at(1, 23, 40), title: '东京天气查询'),
  EngineSession(id: 'w1', updatedAt: _at(4, 15, 0), title: 'issue 401 排查'),
];

Future<void> _pump(
  WidgetTester tester, {
  List<String> archived = const [],
  List<Map<String, Object>> workspaces = const [],
}) async {
  tester.view.physicalSize = const Size(380, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final catalog = EngineWorkspaceCatalog()
    ..accept({
      'type': 'baseline',
      'value': {
        'items': workspaces,
        'archivedSessionIds': archived,
        'pinnedSessionIds': ['pin'],
      },
    });
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: MediaQuery(
        data: const MediaQueryData(
          disableAnimations: true,
          size: Size(380, 800),
        ),
        child: SessionWorkspaceScope(
          catalog: catalog,
          online: true,
          error: null,
          onCreate: null,
          onSetArchived: (_, _) async {},
          child: Scaffold(
            body: SessionDrawer(
              sessions: _sessions,
              currentSessionId: 'cur',
              now: () => _now,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
}

Finder _key(String key) => find.byKey(ValueKey(key));

Rect _title(WidgetTester tester, String id) => tester.getRect(
  find.descendant(
    of: _key('session-row-$id'),
    matching: find.byType(OverflowTitle),
  ),
);

void main() {
  testWidgets('compact drawer: 新建会话 row, search opens in the list line', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var created = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.dark(),
        home: Scaffold(
          body: SessionDrawer(
            sessions: _sessions,
            now: () => _now,
            onNewSession: () async {
              created++;
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final create = _key('drawer-new-session');
    final bounds = tester.getRect(create);
    // A full-width row above the list's own line.
    expect(bounds.height, 48);
    expect(bounds.width, greaterThan(240));
    expect(
      bounds.bottom,
      lessThan(tester.getTopLeft(_key('sessions-heading')).dy),
    );
    // Search waits behind an icon until asked for.
    expect(_key('sessions-search'), findsNothing);
    await tester.tap(_key('sessions-search-open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    final field = _key('sessions-search');
    expect(tester.getSize(field).height, 48);
    expect(tester.getSize(_key('sessions-search-surface')).height, 38);
    expect(tester.testTextInput.isVisible, isTrue, reason: 'opens focused');
    expect(_key('sessions-heading'), findsNothing);
    tester.testTextInput.enterText('东京');
    await tester.pump();
    expect(_key('session-row-y1'), findsOneWidget);
    expect(_key('session-row-cur'), findsNothing);
    // The match is marked in the title.
    expect(_key('session-match-y1'), findsOneWidget);
    await tester.tap(_key('sessions-search-clear'));
    await tester.pump();
    expect(_key('session-row-cur'), findsOneWidget);
    // 取消 puts the heading back and drops the query.
    tester.testTextInput.enterText('东京');
    await tester.pump();
    await tester.tap(_key('sessions-search-close'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(_key('sessions-search'), findsNothing);
    expect(_key('sessions-heading'), findsOneWidget);
    expect(_key('session-row-cur'), findsOneWidget);
    await tester.tapAt(Offset(bounds.center.dx, bounds.bottom - 2));
    await tester.pump();
    expect(created, 1);
  });

  testWidgets('adjacent sessions with menus keep a 40dp title pitch', (
    tester,
  ) async {
    await _pump(tester);
    expect(_key('session-archive-menu-cur'), findsOneWidget);
    final pitch =
        _title(tester, 'cur').center.dy - _title(tester, 'run').center.dy;
    expect(pitch, closeTo(40, .1));
    await tester.longPress(_key('session-row-cur'));
    await tester.pumpAndSettle();
    expect(_key('session-action-archive'), findsOneWidget);
  });

  testWidgets('every title starts on the section headings\' left edge', (
    tester,
  ) async {
    await _pump(tester);
    final edge = tester.getTopLeft(find.text('今天')).dx;
    for (final id in ['run', 'cur', 'pin', 'y1', 'w1']) {
      expect(_title(tester, id).left, closeTo(edge, 1), reason: id);
    }
  });

  testWidgets('the open row keeps its accent bar left of the title', (
    tester,
  ) async {
    await _pump(tester);
    final bar = tester.getRect(_key('session-current-bar-cur'));
    expect(bar.right, lessThanOrEqualTo(_title(tester, 'cur').left));
    final card = tester.getRect(_key('session-row-cur'));
    expect(bar.left, greaterThanOrEqualTo(card.left));
  });

  testWidgets('a running row shows its dot beside 运行中, after the title', (
    tester,
  ) async {
    await _pump(tester);
    final dot = tester.getRect(_key('session-running-run'));
    final label = tester.getRect(
      find.descendant(of: _key('session-row-run'), matching: find.text('运行中')),
    );
    expect(dot.left, greaterThan(_title(tester, 'run').right));
    expect(dot.right, lessThanOrEqualTo(label.left));
    expect(label.left - dot.right, lessThan(12));
    expect((dot.center.dy - label.center.dy).abs(), lessThan(1));
  });

  testWidgets('under 昨天 a row gives the clock, not the day again', (
    tester,
  ) async {
    await _pump(tester);
    String time(String id) =>
        tester.widget<Text>(_key('session-time-$id')).data!;
    expect(time('y1'), '23:40');
    // Headings that do not name the day keep it on the row.
    expect(time('w1'), '周四');
    expect(time('pin'), '周五');
  });

  testWidgets('the archive entry drops a zero count', (tester) async {
    await _pump(tester);
    final toggle = _key('sessions-archived-toggle');
    expect(
      find.descendant(of: toggle, matching: find.text('归档')),
      findsOneWidget,
    );
    expect(find.textContaining('归档 0'), findsNothing);
  });

  testWidgets('新建会话 is a soft grey row with its own pencil', (tester) async {
    await _pump(tester);
    final button = find.widgetWithText(TextButton, '新建会话');
    final material = tester.widget<Material>(
      find.descendant(of: button, matching: find.byType(Material)).first,
    );
    final fill = material.color!;
    expect(fill.a, inInclusiveRange(.04, .15), reason: 'a soft tint');
    final ink = DshPalette.of(tester.element(button)).ink;
    expect(
      fill.withValues(alpha: 1),
      ink.withValues(alpha: 1),
      reason: 'grey from the ink colour, not blue',
    );
    final shape = material.shape;
    expect(shape, isA<RoundedRectangleBorder>());
    expect(
      (shape! as RoundedRectangleBorder).side,
      BorderSide.none,
      reason: 'the fill replaces the outline',
    );
    final rect = tester.getRect(button);
    expect(rect.height, greaterThanOrEqualTo(48));
    // The hand-drawn pencil, not a font icon, on the list's title edge.
    expect(
      find.descendant(of: button, matching: find.byType(Icon)),
      findsNothing,
    );
    final icon = tester.getRect(
      find.descendant(
        of: button,
        matching: find.byKey(const ValueKey('new-session-icon')),
      ),
    );
    expect(icon.size, const Size(22, 22));
    expect(icon.left, closeTo(tester.getTopLeft(find.text('今天')).dx, 1));
    expect(icon.center.dy, closeTo(rect.center.dy, 1));
  });

  testWidgets('the device picker is a small capsule with a full target', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: SessionDeviceScope(
          remoteName: 'Studio Mac mini with a long name',
          open: () => opened++,
          child: Scaffold(
            body: SessionDrawer(sessions: _sessions, now: () => _now),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final capsule = _key('session-device');
    final material = tester.widget<Material>(
      find.descendant(of: capsule, matching: find.byType(Material)).first,
    );
    expect(material.shape, isA<StadiumBorder>());
    expect(material.color?.a, greaterThan(0), reason: 'a painted pill');
    expect(
      tester
          .getSize(
            find.descendant(of: capsule, matching: find.byType(Material)).first,
          )
          .height,
      lessThanOrEqualTo(36),
    );
    expect(tester.getSize(capsule).height, greaterThanOrEqualTo(48));
    // A long name is cut and the close action keeps its place.
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('关闭会话抽屉'), findsOneWidget);
    await tester.tap(capsule);
    expect(opened, 1);
  });

  test('a known day leaves only the clock for yesterday', () {
    final yesterday = _at(1, 9, 5);
    expect(sessionTimeLabel(yesterday, _now), '昨天');
    expect(sessionTimeLabel(yesterday, _now, dayKnown: true), '09:05');
    expect(
      sessionTimeLabel(yesterday, _now, dayKnown: true, withClock: true),
      '09:05',
    );
    // Today keeps its relative label either way.
    expect(sessionTimeLabel(_at(0, 20, 5), _now, dayKnown: true), '1 小时前');
  });

  testWidgets(
    'rows in a workspace sit under its name, its folder on the edge',
    (tester) async {
      await _pump(
        tester,
        workspaces: [
          {
            'workspaceId': 'w',
            'title': 'toolcard',
            'path': '/w',
            'sessionIds': ['cur', 'run'],
          },
        ],
      );
      final edge = tester.getTopLeft(find.text('置顶')).dx;
      // The pinned row is not in a group and stays on the edge.
      expect(_title(tester, 'pin').left, closeTo(edge, 1));
      final folder = tester.getRect(
        find
            .descendant(
              of: _key('workspace-collapse-w'),
              matching: find.byType(Icon),
            )
            .first,
      );
      expect(folder.left, closeTo(edge, 1));
      final name = tester.getTopLeft(_key('workspace-title-w')).dx;
      for (final id in ['cur', 'run']) {
        expect(_title(tester, id).left, closeTo(name, 1), reason: id);
      }
      // 未分组 groups its rows the same way, day headings included.
      expect(tester.getTopLeft(find.text('昨天')).dx, closeTo(name, 1));
      expect(_title(tester, 'y1').left, closeTo(name, 1));
    },
  );
}
