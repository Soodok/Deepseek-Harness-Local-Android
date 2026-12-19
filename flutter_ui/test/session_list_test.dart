import 'package:dsh_native_chat/src/model/engine_session.dart';
import 'package:dsh_native_chat/src/model/engine_workspace.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/session_drawer.dart';
import 'package:dsh_native_chat/src/ui/session_list.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final _now = DateTime(2026, 12, 6, 12);
num _at(DateTime t) => t.millisecondsSinceEpoch;

final _sessions = [
  EngineSession(
    id: 'a',
    title: '发布脚本',
    updatedAt: _at(DateTime(2026, 12, 6, 11)),
  ),
  EngineSession(
    id: 'b',
    title: '测试整理',
    updatedAt: _at(DateTime(2026, 12, 6, 9)),
  ),
  EngineSession(
    id: 'c',
    title: '旧的发布记录',
    updatedAt: _at(DateTime(2026, 12, 5, 9)),
  ),
  EngineSession(id: 'd', title: '归档的讨论', updatedAt: _at(DateTime(2026, 11, 1))),
];

const _alpha = EngineWorkspace(
  id: 'w',
  title: 'Alpha',
  path: '/alpha',
  sessionIds: ['b', 'a', 'd'],
);

/// One line per entry, easy to compare.
List<String> _lines(List<SessionListEntry> entries) => [
  for (final entry in entries)
    switch (entry) {
      SessionSectionEntry(:final label) => '# $label',
      SessionWorkspaceEntry(:final workspace, :final count, :final collapsed) =>
        '[${workspace?.title ?? '未分组'} $count${collapsed ? ' folded' : ''}]',
      SessionRowEntry(:final session, :final pinned) =>
        '${session.id}${pinned ? '*' : ''}',
    },
];

void main() {
  group('sessionListEntries', () {
    test('pinned first, then groups in host order, then the rest by day', () {
      expect(
        _lines(
          sessionListEntries(
            sessions: _sessions,
            workspaces: const [_alpha],
            archived: const {'d'},
            pinned: const ['a'],
            now: _now,
          ),
        ),
        // Alpha counts its pinned member a, not its archived member d.
        ['# 置顶', 'a*', '[Alpha 2]', 'b', '[未分组 1]', '# 昨天', 'c'],
      );
    });

    test('a pin on an archived session is not shown among live ones', () {
      expect(
        _lines(
          sessionListEntries(
            sessions: _sessions,
            archived: const {'d'},
            pinned: const ['d', 'b'],
            now: _now,
          ),
        ),
        ['# 置顶', 'b*', '# 今天', 'a', '# 昨天', 'c'],
      );
    });

    test('a pinned member still counts toward its group', () {
      // Pinning lifts a row above the groups; it does not leave its
      // workspace, so the group must not read as empty.
      const docs = EngineWorkspace(
        id: 'docs',
        title: 'Documents',
        path: '/docs',
        sessionIds: ['c'],
      );
      expect(
        _lines(
          sessionListEntries(
            sessions: _sessions,
            workspaces: const [docs],
            archived: const {'d'},
            pinned: const ['c'],
            now: _now,
          ),
        ),
        ['# 置顶', 'c*', '[Documents 1]', '[未分组 2]', '# 今天', 'a', 'b'],
      );
    });

    test('a folded group keeps its count but hides its rows', () {
      expect(
        _lines(
          sessionListEntries(
            sessions: _sessions,
            workspaces: const [_alpha],
            collapsed: const {'w'},
            now: _now,
          ),
        ),
        ['[Alpha 3 folded]', '[未分组 1]', '# 昨天', 'c'],
      );
    });

    test('the archive view lists archived sessions only, flat', () {
      expect(
        _lines(
          sessionListEntries(
            sessions: _sessions,
            workspaces: const [_alpha],
            archived: const {'d', 'c'},
            pinned: const ['c'],
            showArchived: true,
            now: _now,
          ),
        ),
        ['c', 'd'],
      );
    });

    test('a search matches titles in the current view, ignoring case', () {
      final sessions = [
        ..._sessions,
        EngineSession(id: 'e', title: 'Release NOTES', updatedAt: 1),
      ];
      List<String> find(String query, {bool archive = false}) => _lines(
        sessionListEntries(
          sessions: sessions,
          workspaces: const [_alpha],
          archived: const {'d'},
          pinned: const ['a'],
          showArchived: archive,
          query: query,
          now: _now,
        ),
      );
      expect(find('发布'), ['# 搜索结果 · 2', 'a*', 'c']);
      expect(find('notes'), ['# 搜索结果 · 1', 'e']);
      expect(find('讨论'), ['# 搜索结果 · 0']);
      expect(find('讨论', archive: true), ['# 搜索结果 · 1', 'd']);
      // Blank input is no search.
      expect(find('  ').first, '# 置顶');
    });
  });

  group('drawer', () {
    Future<void> pump(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: SessionDrawer(sessions: _sessions, now: () => _now),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder row(String id) => find.byKey(ValueKey('session-row-$id'));

    testWidgets('a failed refresh keeps the rows and offers retry', (
      tester,
    ) async {
      var retries = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: SessionDrawer(
              sessions: _sessions,
              now: () => _now,
              sessionsError: '刷新失败',
              onRefreshSessions: () => retries++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('刷新失败'), findsOneWidget);
      expect(row('a'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('sessions-retry')));
      expect(retries, 1);
    });

    testWidgets('typing filters the rows and clearing brings them back', (
      tester,
    ) async {
      await pump(tester);
      expect(find.text('4'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('sessions-search-open')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('sessions-search')),
        '发布',
      );
      await tester.pump();
      expect(row('a'), findsOneWidget);
      expect(row('c'), findsOneWidget);
      expect(row('b'), findsNothing);
      expect(find.text('搜索结果 · 2'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('sessions-search')),
        '没有这个',
      );
      await tester.pump();
      expect(find.text('没有匹配的会话'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('sessions-search-clear')));
      await tester.pump();
      for (final id in ['a', 'b', 'c', 'd']) {
        expect(row(id), findsOneWidget, reason: id);
      }
      expect(find.byKey(const ValueKey('sessions-search-clear')), findsNothing);
    });

    testWidgets('rows with the same name show the time of day', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: SessionDrawer(
              sessions: [
                EngineSession(
                  id: 'x',
                  title: 'QA 审批',
                  updatedAt: _at(DateTime(2026, 11, 23, 14, 31)),
                ),
                EngineSession(
                  id: 'y',
                  title: 'QA 审批',
                  updatedAt: _at(DateTime(2026, 11, 23, 14, 30)),
                ),
                EngineSession(
                  id: 'z',
                  title: '别的',
                  updatedAt: _at(DateTime(2026, 11, 23, 9)),
                ),
              ],
              now: () => _now,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      String time(String id) =>
          tester.widget<Text>(find.byKey(ValueKey('session-time-$id'))).data!;
      expect(time('x'), '11月23日 14:31');
      expect(time('y'), '11月23日 14:30');
      // A name that is unique keeps the short label.
      expect(time('z'), '11月23日');
    });

    testWidgets('without host actions a row has no menu', (tester) async {
      await pump(tester);
      expect(
        find.byKey(const ValueKey('session-archive-menu-a')),
        findsNothing,
      );
      await tester.longPress(row('a'));
      await tester.pumpAndSettle();
      expect(find.text('置顶会话'), findsNothing);
    });

    testWidgets('the menu offers pin and archive, and reports the choice', (
      tester,
    ) async {
      final catalog = EngineWorkspaceCatalog()
        ..accept({
          'type': 'baseline',
          'value': {
            'items': [],
            'archivedSessionIds': ['d'],
            'pinnedSessionIds': ['b'],
          },
        });
      final pins = <(String, bool)>[];
      final archives = <(String, bool)>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: SessionWorkspaceScope(
            catalog: catalog,
            online: true,
            error: null,
            onCreate: null,
            onSetPinned: (row, pinned) async => pins.add((row.id, pinned)),
            onSetArchived: (row, archived) async =>
                archives.add((row.id, archived)),
            child: Scaffold(
              body: SessionDrawer(sessions: _sessions, now: () => _now),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('归档 1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('session-archive-menu-a')));
      await tester.pumpAndSettle();
      expect(find.text('置顶会话'), findsOneWidget);
      expect(find.text('归档会话'), findsOneWidget);
      await tester.tap(find.text('置顶会话'));
      await tester.pumpAndSettle();
      expect(pins, [('a', true)]);

      // The pinned row offers the way back.
      await tester.longPress(row('b'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消置顶'));
      await tester.pumpAndSettle();
      expect(pins, [('a', true), ('b', false)]);

      // An archived row can be restored but not pinned.
      await tester.tap(find.byKey(const ValueKey('sessions-archived-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('session-archive-menu-d')));
      await tester.pumpAndSettle();
      expect(find.text('置顶会话'), findsNothing);
      await tester.tap(find.text('取消归档'));
      await tester.pumpAndSettle();
      expect(archives, [('d', false)]);
    });

    testWidgets('while an action runs, rows open no menu', (tester) async {
      final catalog = EngineWorkspaceCatalog()
        ..accept({
          'type': 'baseline',
          'value': {
            'items': [],
            'archivedSessionIds': [],
            'pinnedSessionIds': [],
          },
        });
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: SessionWorkspaceScope(
            catalog: catalog,
            online: true,
            error: null,
            onCreate: null,
            archivePending: true,
            onSetPinned: (_, _) async {},
            child: Scaffold(
              body: SessionDrawer(sessions: _sessions, now: () => _now),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.longPress(row('a'));
      await tester.pumpAndSettle();
      expect(find.text('置顶会话'), findsNothing);
    });
    Future<void> pumpCatalog(
      WidgetTester tester,
      EngineWorkspaceCatalog catalog, {
      double width = 392,
    }) async {
      tester.view.physicalSize = Size(width * 3, 800 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: SessionWorkspaceScope(
            catalog: catalog,
            online: true,
            error: null,
            onCreate: (_) async => true,
            onSetPinned: (_, _) async {},
            onSetArchived: (_, _) async {},
            child: Scaffold(
              body: SessionDrawer(
                sessions: _sessions,
                now: () => _now,
                onRefreshSessions: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'on a narrow phone the archive heading gives way, not the row',
      (tester) async {
        final catalog = EngineWorkspaceCatalog()
          ..accept({
            'type': 'baseline',
            'value': {
              'items': [],
              'archivedSessionIds': ['d'],
              'pinnedSessionIds': [],
            },
          });
        await pumpCatalog(tester, catalog, width: 320);
        await tester.tap(
          find.byKey(const ValueKey('sessions-archived-toggle')),
        );
        await tester.pumpAndSettle();
        expect(find.text('返回会话'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('folding every workspace does not report an empty list', (
      tester,
    ) async {
      final catalog = EngineWorkspaceCatalog()
        ..accept({
          'type': 'baseline',
          'value': {
            'items': [
              {
                'workspaceId': 'all',
                'title': 'All',
                'path': '/all',
                'sessionIds': ['a', 'b', 'c', 'd'],
              },
            ],
            'archivedSessionIds': [],
            'pinnedSessionIds': [],
          },
        });
      await pumpCatalog(tester, catalog);
      expect(row('a'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('workspace-collapse-all')));
      await tester.pumpAndSettle();
      expect(row('a'), findsNothing);
      expect(find.byKey(const ValueKey('sessions-empty')), findsNothing);
    });

    testWidgets('group names stay on one line and their buttons line up', (
      tester,
    ) async {
      final catalog = EngineWorkspaceCatalog()
        ..accept({
          'type': 'baseline',
          'value': {
            'items': [
              {
                'workspaceId': 'long',
                'title': 'a-rather-long-workspace-name-for-android',
                'path': '/long',
                'sessionIds': ['a'],
              },
              {
                'workspaceId': 'short',
                'title': 'docs',
                'path': '/docs',
                'sessionIds': ['b'],
              },
            ],
            'archivedSessionIds': [],
            'pinnedSessionIds': [],
          },
        });
      await pumpCatalog(tester, catalog, width: 340);
      Rect at(String key) => tester.getRect(find.byKey(ValueKey(key)));
      expect(
        at('workspace-title-long').height,
        at('workspace-title-short').height,
      );
      final right = at('new-session-workspace-long').right;
      expect(at('new-session-workspace-short').right, right);
      expect(at('new-session-workspace-ungrouped').right, right);
    });
  });
}
