import 'package:dsh_native_chat/src/model/composer_model.dart';
import 'package:dsh_native_chat/src/model/engine_session.dart';
import 'package:dsh_native_chat/src/model/engine_workspace.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:dsh_native_chat/src/ui/overflow_title.dart';
import 'package:dsh_native_chat/src/ui/session_drawer.dart';
import 'package:dsh_native_chat/src/ui/session_list.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// Device feedback: groups fold with their rows instead of dropping them a
// frame early, 未分组 folds too, the drawer's titles read at body size,
// menus and fields match the cards, and the model sheet does not repeat the
// current model under its title.

final _now = DateTime(2026, 12, 14, 21, 30);
int _at(int daysAgo, int hour) =>
    DateTime(2026, 12, 14 - daysAgo, hour).millisecondsSinceEpoch;

final _sessions = [
  EngineSession(id: 'g1', updatedAt: _at(0, 20), title: '统一工具卡片'),
  EngineSession(id: 'g2', updatedAt: _at(0, 19), title: '气泡对话改版'),
  EngineSession(id: 'u1', updatedAt: _at(1, 9), title: '东京天气查询'),
];

const _group = EngineWorkspace(
  id: 'w',
  title: 'toolcard',
  path: '/w',
  sessionIds: ['g1', 'g2'],
);

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _drawer(WidgetTester tester, {bool calm = false}) async {
  tester.view.physicalSize = const Size(380, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final catalog = EngineWorkspaceCatalog()
    ..accept({
      'type': 'baseline',
      'value': {
        'items': [
          {
            'workspaceId': 'w',
            'title': 'toolcard',
            'path': '/w',
            'sessionIds': ['g1', 'g2'],
          },
        ],
        'archivedSessionIds': <String>[],
        'pinnedSessionIds': <String>[],
      },
    });
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(
          disableAnimations: calm,
          size: const Size(380, 800),
        ),
        child: SessionWorkspaceScope(
          catalog: catalog,
          online: true,
          error: null,
          onCreate: null,
          child: Scaffold(
            body: SessionDrawer(
              sessions: _sessions,
              currentSessionId: 'g1',
              now: () => _now,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('folding', () {
    test('未分组 folds like any group, hiding its day headings too', () {
      final entries = sessionListEntries(
        sessions: _sessions,
        workspaces: const [_group],
        collapsed: const {SessionWorkspaceEntry.ungroupedId},
        now: _now,
      );
      expect(entries.whereType<SessionRowEntry>().map((e) => e.session.id), [
        'g1',
        'g2',
      ]);
      expect(entries.whereType<SessionSectionEntry>(), isEmpty);
      final ungrouped = entries.whereType<SessionWorkspaceEntry>().last;
      expect(ungrouped.workspace, isNull);
      expect(ungrouped.collapsed, isTrue);
      expect(ungrouped.count, 1);
    });

    testWidgets('the 未分组 heading folds and opens its rows', (tester) async {
      await _drawer(tester);
      expect(_key('session-row-u1'), findsOneWidget);
      await tester.tap(_key('workspace-collapse-ungrouped'));
      await tester.pumpAndSettle();
      expect(_key('session-row-u1'), findsNothing);
      await tester.tap(_key('workspace-collapse-ungrouped'));
      await tester.pumpAndSettle();
      expect(_key('session-row-u1'), findsOneWidget);
    });

    testWidgets('folding rows shrink with the chevron, then leave', (
      tester,
    ) async {
      await _drawer(tester);
      final full = tester.getSize(_key('session-row-g2')).height;
      await tester.tap(_key('workspace-collapse-w'));
      await tester.pump();
      final motion = DshTokens.standard.motion;
      await tester.pump(motion.exitOf(motion.base) ~/ 2);
      // Halfway through the turn the row is still there, part way gone; the
      // old list dropped it on the first frame.
      final row = find.ancestor(
        of: _key('session-row-g2'),
        matching: find.byType(SizeTransition),
      );
      expect(row, findsOneWidget);
      final mid = tester.getSize(row).height;
      expect(mid, greaterThan(0));
      expect(mid, lessThan(full));
      await tester.pumpAndSettle();
      expect(_key('session-row-g2'), findsNothing);
    });

    testWidgets('opening rows grow in rather than appear at once', (
      tester,
    ) async {
      await _drawer(tester);
      await tester.tap(_key('workspace-collapse-w'));
      await tester.pumpAndSettle();
      await tester.tap(_key('workspace-collapse-w'));
      await tester.pump();
      await tester.pump(DshTokens.standard.motion.base ~/ 3);
      final row = find.ancestor(
        of: _key('session-row-g2'),
        matching: find.byType(SizeTransition),
      );
      final grown = tester.widget<SizeTransition>(row).sizeFactor.value;
      expect(grown, greaterThan(0));
      expect(grown, lessThan(1));
      await tester.pumpAndSettle();
      expect(tester.widget<SizeTransition>(row).sizeFactor.value, 1);
    });

    testWidgets('with reduced motion a fold is immediate', (tester) async {
      await _drawer(tester, calm: true);
      await tester.tap(_key('workspace-collapse-w'));
      await tester.pump();
      expect(_key('session-row-g2'), findsNothing);
    });
  });

  testWidgets('drawer titles read at body size', (tester) async {
    await _drawer(tester);
    final title = tester.widget<OverflowTitle>(
      find.descendant(
        of: _key('session-row-g2'),
        matching: find.byType(OverflowTitle),
      ),
    );
    expect(title.style?.fontSize, DshTokens.standard.text.body);
  });

  testWidgets('the row time is smaller and lighter than its title', (
    tester,
  ) async {
    await _drawer(tester);
    final row = _key('session-row-g2');
    final title = tester
        .widget<OverflowTitle>(
          find.descendant(of: row, matching: find.byType(OverflowTitle)),
        )
        .style!;
    final time = tester
        .widgetList<Text>(find.descendant(of: row, matching: find.byType(Text)))
        .firstWhere((t) => t.data != '气泡对话改版')
        .style!;
    expect(time.fontSize, DshTokens.standard.text.caption);
    expect(time.fontSize, lessThan(title.fontSize!));
    final colors = DshTheme.light().extension<DshColorTheme>()!.colors;
    expect(time.color!.a, lessThan(1), reason: 'a lighter grey than inkFaint');
    expect(time.color!.withValues(alpha: 1), colors.inkFaint);
  });

  group('drawer rhythm', () {
    Future<void> pumpList(WidgetTester tester) async {
      final catalog = EngineWorkspaceCatalog()
        ..accept({
          'type': 'baseline',
          'value': {
            'items': [
              {
                'workspaceId': 'w',
                'title': 'toolcard',
                'path': '/w',
                'sessionIds': ['g1', 'g2'],
              },
            ],
            'archivedSessionIds': <String>[],
            'pinnedSessionIds': <String>[],
          },
        });
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: SessionList(
                sessions: _sessions,
                currentSessionId: 'g1',
                currentTitle: '',
                loading: false,
                error: null,
                onOpen: (_) {},
                onRetry: null,
                catalog: catalog,
                online: true,
                onCreate: (_) {},
                onSetArchived: (_, _) async {},
                onSetPinned: (_, _) async {},
                actionPending: false,
                onNavigate: () {},
                showArchived: false,
                query: '',
                now: () => _now,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('rows with a … menu stand 40 apart, not 50', (tester) async {
      await pumpList(tester);
      expect(_key('session-archive-menu-g1'), findsOneWidget);
      final first = tester.getRect(_key('session-row-g1'));
      final second = tester.getRect(_key('session-row-g2'));
      expect(second.top - first.top, closeTo(drawerTarget, .5));
      final heading = tester.getRect(_key('session-workspace-w'));
      expect(heading.height, lessThanOrEqualTo(drawerTarget + 4 + .5));
    });

    testWidgets('the smaller … still opens the row menu', (tester) async {
      await pumpList(tester);
      await tester.tap(_key('session-archive-menu-g2'));
      await tester.pumpAndSettle();
      expect(_key('session-action-pin'), findsOneWidget);
    });
  });

  group('theme', () {
    for (final theme in [DshTheme.light(), DshTheme.dark()]) {
      final name = theme.brightness.name;

      test('$name menus are rounded cards', () {
        final shape = theme.popupMenuTheme.shape;
        expect(shape, isA<RoundedRectangleBorder>());
        final rounded = shape! as RoundedRectangleBorder;
        expect(
          rounded.borderRadius,
          BorderRadius.circular(DshTokens.standard.radius.md),
        );
        expect(rounded.side.style, BorderStyle.solid);
        expect(
          theme.popupMenuTheme.color,
          theme.extension<DshColorTheme>()!.colors.surface,
        );
      });

      test('$name field labels float inside the fill', () {
        // An outlined border cuts a notch for the floating label into its
        // top edge; on a filled field that reads as a bump above the box.
        final fields = theme.inputDecorationTheme;
        expect(fields.filled, isTrue);
        for (final border in [fields.border, fields.enabledBorder]) {
          expect(border, isNot(isA<OutlineInputBorder>()));
        }
      });

      test('$name outlined buttons show their outline', () {
        final colors = theme.extension<DshColorTheme>()!.colors;
        final side = theme.outlinedButtonTheme.style!.side!.resolve({})!;
        expect(side.color, isNot(colors.line));
        expect(side.color.a, greaterThan(.3));
      });
    }
  });

  testWidgets('the model sheet does not repeat the current model', (
    tester,
  ) async {
    final controller = ChatController(_Models());
    addTearDown(controller.dispose);
    controller.selectModel('a-pro');
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: ChatShell(controller: controller),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(_key('composer-model'));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('选择模型'), findsOneWidget);
    expect(find.textContaining('当前：'), findsNothing);
  });
}

class _Models extends FixtureTransport {
  @override
  List<ComposerModel> get models => const [
    ComposerModel('a-pro', 'Alpha Pro', 'd', group: 'Alpha'),
    ComposerModel('a-mini', 'Alpha Mini', 'd', group: 'Alpha'),
  ];
}
