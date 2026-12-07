import 'package:dsh_native_chat/src/model/engine_session.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/row_entrance.dart';
import 'package:dsh_native_chat/src/ui/session_drawer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final _now = DateTime(2026, 12, 6, 15);
int _at(DateTime t) => t.millisecondsSinceEpoch;

Future<void> _pumpDrawer(
  WidgetTester tester, {
  required List<EngineSession> sessions,
  String? currentSessionId,
  bool settle = true,
  bool calm = false,
}) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(
          disableAnimations: calm,
          size: const Size(400, 900),
        ),
        child: Scaffold(
          body: SessionDrawer(
            now: () => _now,
            sessions: sessions,
            currentSessionId: currentSessionId,
          ),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pump(const Duration(seconds: 1));
  }
}

Finder _key(String key) => find.byKey(ValueKey(key));

double _opacity(WidgetTester tester, Finder of) => tester
    .widget<FadeTransition>(
      find.descendant(of: of, matching: find.byType(FadeTransition)).first,
    )
    .opacity
    .value;

void main() {
  testWidgets('each row shows when it last moved', (tester) async {
    await _pumpDrawer(
      tester,
      sessions: [
        EngineSession(
          id: 's1',
          title: '构建流程',
          updatedAt: _at(_now.subtract(const Duration(minutes: 3))),
        ),
        const EngineSession(id: 's2', title: '旧会话', updatedAt: 0),
      ],
    );
    expect(
      find.descendant(of: _key('session-row-s1'), matching: find.text('3 分钟前')),
      findsOneWidget,
    );
    expect(_key('session-time-s2'), findsNothing);
  });

  testWidgets('a running row breathes and says so', (tester) async {
    await _pumpDrawer(
      tester,
      sessions: [
        EngineSession(
          id: 's1',
          title: '构建流程',
          updatedAt: _at(_now),
          running: true,
        ),
      ],
    );
    final row = _key('session-row-s1');
    expect(
      find.descendant(of: row, matching: find.text('运行中')),
      findsOneWidget,
    );
    final dot = _key('session-running-s1');
    final a = _opacity(tester, dot);
    await tester.pump(const Duration(milliseconds: 500));
    final b = _opacity(tester, dot);
    expect(a, isNot(b), reason: 'the dot pulses while running');
  });

  testWidgets('reduced motion keeps the running dot still', (tester) async {
    await _pumpDrawer(
      tester,
      calm: true,
      sessions: [
        EngineSession(
          id: 's1',
          title: '构建流程',
          updatedAt: _at(_now),
          running: true,
        ),
      ],
    );
    final dot = _key('session-running-s1');
    final a = _opacity(tester, dot);
    await tester.pump(const Duration(milliseconds: 500));
    expect(_opacity(tester, dot), a);
    expect(a, 1);
  });

  testWidgets('ungrouped sessions are split by day', (tester) async {
    await _pumpDrawer(
      tester,
      sessions: [
        EngineSession(
          id: 'a',
          title: '今天的',
          updatedAt: _at(DateTime(2026, 12, 6, 9)),
        ),
        EngineSession(
          id: 'b',
          title: '昨天的',
          updatedAt: _at(DateTime(2026, 12, 5, 9)),
        ),
        EngineSession(
          id: 'c',
          title: '上周的',
          updatedAt: _at(DateTime(2026, 11, 2, 9)),
        ),
      ],
    );
    for (final age in ['today', 'yesterday', 'older']) {
      expect(_key('session-age-$age'), findsOneWidget, reason: age);
    }
    expect(
      _key('session-age-week'),
      findsNothing,
      reason: 'empty sections are not drawn',
    );
    double y(String k) => tester.getTopLeft(_key(k)).dy;
    expect(y('session-age-today'), lessThan(y('session-row-a')));
    expect(y('session-row-a'), lessThan(y('session-age-yesterday')));
    expect(y('session-age-yesterday'), lessThan(y('session-row-b')));
    expect(y('session-age-older'), lessThan(y('session-row-c')));
  });

  testWidgets('the open session carries an accent bar', (tester) async {
    await _pumpDrawer(
      tester,
      currentSessionId: 's2',
      sessions: [
        EngineSession(id: 's1', title: '甲', updatedAt: _at(_now)),
        EngineSession(id: 's2', title: '乙', updatedAt: _at(_now)),
      ],
    );
    double barOpacity(String id) => tester
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: _key('session-current-bar-$id'),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;
    expect(barOpacity('s2'), 1);
    expect(barOpacity('s1'), 0);
  });

  testWidgets('rows rise in one after another when the drawer opens', (
    tester,
  ) async {
    await _pumpDrawer(
      tester,
      settle: false,
      sessions: [
        for (var i = 0; i < 4; i++)
          EngineSession(id: 's$i', title: '会话 $i', updatedAt: _at(_now) - i),
      ],
    );
    // Row 1 waits 24ms, row 4 waits 96ms; a started entrance counts from the
    // frame after it starts.
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pump(const Duration(milliseconds: 40));
    double op(String id) => _opacity(tester, _key('entrance-session-$id'));
    expect(op('s0'), greaterThan(op('s3')));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 300));
    expect(op('s3'), 1);
  });

  testWidgets('a delayed entrance waits before rising', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: RowEntrance(
          animate: true,
          delay: Duration(milliseconds: 100),
          child: Text('x'),
        ),
      ),
    );
    final fade = find
        .descendant(
          of: find.byType(RowEntrance),
          matching: find.byType(FadeTransition),
        )
        .first;
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.widget<FadeTransition>(fade).opacity.value, 0);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
  });
}
