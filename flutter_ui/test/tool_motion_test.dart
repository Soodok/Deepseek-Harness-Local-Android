import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/tool_content.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/state/chat_state.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/dsh_transport.dart';
import 'package:dsh_native_chat/src/ui/composer_dock.dart';
import 'package:dsh_native_chat/src/ui/tool_content_view.dart';
import 'package:dsh_native_chat/src/ui/tool_motion.dart';
import 'package:dsh_native_chat/src/ui/tool_process_card.dart';
import 'package:dsh_native_chat/src/ui/turn_timeline.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide StepState;

Widget _rail(TimelineNode node, {bool calm = false}) => MaterialApp(
  theme: DshTheme.light(),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: calm),
    child: Scaffold(
      body: TimelineRail(node: node, child: const SizedBox(height: 32)),
    ),
  ),
);

Widget _card(ToolRun tool, {bool compact = true}) => MaterialApp(
  theme: DshTheme.light(),
  home: Scaffold(
    body: ToolProcessCard(tool: tool, compact: compact),
  ),
);

const _diff = '--- a/x\n+++ b/x\n@@ -1,2 +1,3 @@\n-old\n+new\n+more\n context';

ToolRun _edit(ToolStatus status) => ToolRun(
  id: 'e',
  name: 'edit',
  messageId: 'm',
  status: status,
  content: ToolContent(
    title: 'edit',
    edits: const [CodeEdit(path: 'x', unifiedDiff: _diff)],
  ),
);

Widget _content(ToolContent content) => MaterialApp(
  theme: DshTheme.light(),
  home: Scaffold(
    body: SingleChildScrollView(
      child: ToolContentView(content: content, showPlan: true),
    ),
  ),
);

ToolContent _plan(List<StepState> states) => ToolContent(
  title: '',
  steps: [
    for (var i = 0; i < states.length; i++)
      PlanStep(id: 's$i', title: '第 $i 步', status: states[i]),
  ],
);

double _stepScale(WidgetTester tester, String id) => tester
    .widget<ScaleTransition>(
      find.descendant(
        of: find.byKey(ValueKey('plan-step-$id')),
        matching: find.byType(ScaleTransition),
      ),
    )
    .scale
    .value;

double _entranceOpacity(WidgetTester tester, String key) => tester
    .widget<FadeTransition>(
      find
          .descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(FadeTransition),
          )
          .first,
    )
    .opacity
    .value;

OutputResource _file(String id) => OutputResource(
  id: id,
  title: '$id.txt',
  uri: 'https://example.com/$id.txt',
  kind: ResourceKind.file,
);

class _IdleTransport implements DshTransport {
  @override
  Stream<ChatEvent> get events => const Stream.empty();
  @override
  bool get isFixture => true;
  @override
  Future<void> connect() async {}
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
  Future<void> close() async {}
}

/// A controller whose only state is one plan, which the test moves along.
class _DockPlan extends ChatController {
  _DockPlan(List<StepState> states) : super(_IdleTransport()) {
    _view = _plan(states);
  }
  late ChatState _view;
  @override
  ChatState get state => _view;

  void set(List<StepState> states) {
    _view = _plan(states);
    notifyListeners();
  }

  static ChatState _plan(List<StepState> states) => ChatState.empty().copyWith(
    generation: 1,
    status: ChatStatus.ready,
    tools: [
      ToolRun(
        id: 'plan',
        name: 'todo_write',
        content: ToolContent(
          title: '计划',
          steps: [
            for (var i = 0; i < states.length; i++)
              PlanStep(id: 's$i', title: '步骤$i', status: states[i]),
          ],
        ),
      ),
    ],
  );
}

Future<void> _pumpDock(WidgetTester tester, ChatController controller) async {
  tester.view.physicalSize = const Size(420, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: Scaffold(
        body: Column(
          children: [
            const Expanded(child: SizedBox()),
            ComposerDock(controller: controller, availableHeight: 800),
          ],
        ),
      ),
    ),
  );
  await tester.pump();
}

double _dockStepScale(WidgetTester tester, String id) => tester
    .widget<ScaleTransition>(
      find.descendant(
        of: find.byKey(ValueKey('dock-plan-step-$id')),
        matching: find.byType(ScaleTransition),
      ),
    )
    .scale
    .value;

double _dockMeter(WidgetTester tester) => tester
    .widget<FractionallySizedBox>(
      find.descendant(
        of: find.byKey(const ValueKey('dock-plan-progress')),
        matching: find.byType(FractionallySizedBox),
      ),
    )
    .widthFactor!;

double _nodeScale(WidgetTester tester) =>
    TimelineRail.debugNodeScale(tester.element(find.byType(TimelineRail)));

void main() {
  testWidgets('a step settling pops its node once', (tester) async {
    await tester.pumpWidget(_rail(TimelineNode.running));
    await tester.pump();
    expect(_nodeScale(tester), 1);
    await tester.pumpWidget(_rail(TimelineNode.done));
    await tester.pump(const Duration(milliseconds: 90));
    expect(_nodeScale(tester), greaterThan(1.05));
    await tester.pump(const Duration(milliseconds: 400));
    expect(_nodeScale(tester), 1);
  });

  testWidgets('a step that was never running does not pop', (tester) async {
    await tester.pumpWidget(_rail(TimelineNode.done));
    await tester.pumpWidget(_rail(TimelineNode.failed));
    await tester.pump(const Duration(milliseconds: 90));
    expect(_nodeScale(tester), 1);
  });

  testWidgets('reduced motion settles without a pop', (tester) async {
    await tester.pumpWidget(_rail(TimelineNode.running, calm: true));
    await tester.pumpWidget(_rail(TimelineNode.done, calm: true));
    await tester.pump(const Duration(milliseconds: 90));
    expect(_nodeScale(tester), 1);
  });

  testWidgets('the cursor blinks while shown', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: BlinkingCursor(color: Colors.black)),
      ),
    );
    double op() => tester
        .widget<FadeTransition>(
          find.descendant(
            of: find.byType(BlinkingCursor),
            matching: find.byType(FadeTransition),
          ),
        )
        .opacity
        .value;
    await tester.pump();
    final a = op();
    await tester.pump(const Duration(milliseconds: 400));
    expect(op(), isNot(a));
  });

  testWidgets('reduced motion shows a steady cursor', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: BlinkingCursor(color: Colors.black)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final fade = tester.widget<FadeTransition>(
      find.descendant(
        of: find.byType(BlinkingCursor),
        matching: find.byType(FadeTransition),
      ),
    );
    expect(fade.opacity.value, 1);
  });

  testWidgets('counts roll up to the final value', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: CountUpText(value: 12, prefix: '+')),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final mid = tester.widget<Text>(find.byType(Text)).data!;
    expect(mid, isNot('+12'));
    await tester.pumpAndSettle();
    expect(find.text('+12'), findsOneWidget);
  });

  testWidgets('reduced motion shows the count at once', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: CountUpText(value: 12, prefix: '+')),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('+12'), findsOneWidget);
  });

  testWidgets('a shimmer label keeps its text readable', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ShimmerLabel(text: '思考中', active: true)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('思考中'), findsOneWidget);
    expect(find.byType(ShaderMask), findsOneWidget);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ShimmerLabel(text: '思考', active: false)),
      ),
    );
    expect(
      find.byType(ShaderMask),
      findsNothing,
      reason: 'no shimmer once settled',
    );
  });

  testWidgets('reduced motion drops the shimmer', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: ShimmerLabel(text: '思考中', active: true)),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(ShaderMask), findsNothing);
    expect(find.text('思考中'), findsOneWidget);
  });

  testWidgets('a count that starts settled does not roll', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CountUpText(value: 12, prefix: '+', animate: false),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('+12'), findsOneWidget);
  });

  testWidgets('a running command shows a blinking cursor, a finished one '
      'does not', (tester) async {
    ToolRun command(ToolStatus status) => ToolRun(
      id: 't',
      name: 'bash',
      messageId: 'm',
      status: status,
      content: ToolContent(
        title: 'bash',
        command: const CommandResult(command: 'ls'),
      ),
    );
    for (final compact in [true, false]) {
      await tester.pumpWidget(
        _card(command(ToolStatus.running), compact: compact),
      );
      await tester.pump();
      final cursor = find.byKey(const ValueKey('command-cursor-t'));
      expect(cursor, findsOneWidget, reason: 'compact: $compact');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('process-command-t')),
          matching: cursor,
        ),
        findsOneWidget,
        reason: 'the cursor sits in the command header',
      );
      await tester.pumpWidget(
        _card(command(ToolStatus.complete), compact: compact),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(cursor, findsNothing, reason: 'compact: $compact');
    }
  });

  testWidgets('an edit seen running rolls its line counts up', (tester) async {
    await tester.pumpWidget(_card(_edit(ToolStatus.running)));
    await tester.pump();
    final stat = find.byKey(const ValueKey('edit-stat-e-0'));
    expect(stat, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      find.descendant(of: stat, matching: find.text('+2')),
      findsNothing,
      reason: 'still rolling',
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: stat, matching: find.text('+2')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: stat, matching: find.text('-1')),
      findsOneWidget,
    );
  });

  testWidgets('an edit from history shows its counts at once', (tester) async {
    await tester.pumpWidget(_card(_edit(ToolStatus.complete)));
    await tester.pump(const Duration(milliseconds: 60));
    final stat = find.byKey(const ValueKey('edit-stat-e-0'));
    expect(
      find.descendant(of: stat, matching: find.text('+2')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: stat, matching: find.text('-1')),
      findsOneWidget,
    );
  });

  testWidgets('running reasoning shimmers its label until it settles', (
    tester,
  ) async {
    ToolRun think(ToolStatus status) => ToolRun(
      id: 'r',
      name: 'think',
      messageId: 'm',
      status: status,
      content: ToolContent(title: 'think', reasoning: '分析中'),
    );
    final shimmer = find.descendant(
      of: find.byKey(const ValueKey('process-reasoning-r')),
      matching: find.byType(ShaderMask),
    );
    await tester.pumpWidget(_card(think(ToolStatus.running), compact: false));
    await tester.pump();
    expect(shimmer, findsOneWidget);
    await tester.pumpWidget(_card(think(ToolStatus.complete), compact: false));
    await tester.pump();
    expect(shimmer, findsNothing);
  });

  testWidgets('a step finishing pops its check mark', (tester) async {
    await tester.pumpWidget(_content(_plan([StepState.running])));
    await tester.tap(find.byKey(const ValueKey('tool-plan')));
    await tester.pumpAndSettle();
    expect(_stepScale(tester, 's0'), 1);
    await tester.pumpWidget(_content(_plan([StepState.completed])));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(_stepScale(tester, 's0'), lessThan(1));
    await tester.pumpAndSettle();
    expect(_stepScale(tester, 's0'), 1);
  });

  testWidgets('a step that fails does not pop', (tester) async {
    await tester.pumpWidget(_content(_plan([StepState.running])));
    await tester.tap(find.byKey(const ValueKey('tool-plan')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_content(_plan([StepState.failed])));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(_stepScale(tester, 's0'), 1);
  });

  testWidgets('the plan progress bar follows completed steps', (tester) async {
    await tester.pumpWidget(
      _content(_plan([StepState.completed, StepState.running])),
    );
    await tester.pumpAndSettle();
    LinearProgressIndicator bar() => tester.widget<LinearProgressIndicator>(
      find.byKey(const ValueKey('tool-plan-progress')),
    );
    expect(bar().value, .5);
    await tester.pumpWidget(
      _content(_plan([StepState.completed, StepState.completed])),
    );
    await tester.pump(const Duration(milliseconds: 60));
    expect(bar().value, allOf(greaterThan(.5), lessThan(1)));
    await tester.pumpAndSettle();
    expect(bar().value, 1);
  });

  testWidgets('files that arrive later rise in one after another; earlier '
      'ones stay put', (tester) async {
    await tester.pumpWidget(
      _content(ToolContent(title: '', resources: [_file('f')])),
    );
    await tester.pump();
    expect(_entranceOpacity(tester, 'entrance-resource-f'), 1);
    await tester.pumpWidget(
      _content(
        ToolContent(title: '', resources: [_file('f'), _file('g'), _file('h')]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(_entranceOpacity(tester, 'entrance-resource-f'), 1);
    expect(
      _entranceOpacity(tester, 'entrance-resource-g'),
      inExclusiveRange(0, 1),
    );
    expect(
      _entranceOpacity(tester, 'entrance-resource-h'),
      0,
      reason: 'the second arrival waits its turn',
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_entranceOpacity(tester, 'entrance-resource-g'), 1);
    expect(_entranceOpacity(tester, 'entrance-resource-h'), 1);
  });

  testWidgets('the dock pops a step that completes and glides its meter', (
    tester,
  ) async {
    final controller = _DockPlan([StepState.running, StepState.pending]);
    addTearDown(controller.dispose);
    await _pumpDock(tester, controller);
    expect(_dockStepScale(tester, 's0'), 1);
    expect(_dockMeter(tester), 0);
    controller.set([StepState.completed, StepState.running]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(_dockStepScale(tester, 's0'), lessThan(1));
    expect(_dockStepScale(tester, 's1'), 1, reason: 'only the finished step');
    expect(_dockMeter(tester), inExclusiveRange(0, .5));
    await tester.pumpAndSettle();
    expect(_dockStepScale(tester, 's0'), 1);
    expect(_dockMeter(tester), .5);
  });

  testWidgets('a dock opened on a finished plan shows it settled', (
    tester,
  ) async {
    final controller = _DockPlan([StepState.completed, StepState.running]);
    addTearDown(controller.dispose);
    await _pumpDock(tester, controller);
    expect(_dockStepScale(tester, 's0'), 1);
    expect(_dockMeter(tester), .5);
  });
}
