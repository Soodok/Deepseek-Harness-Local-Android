import 'dart:async';

import 'package:dsh_native_chat/src/bridge/host_bridge.dart';
import 'package:dsh_native_chat/src/model/session_tools.dart';
import 'package:dsh_native_chat/src/model/tool_content.dart';
import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/theme/display_scale.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/dsh_transport.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:dsh_native_chat/src/ui/header_card_panels.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:dsh_native_chat/src/ui/header_deck.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide StepState;

/// A session that can compact and list jobs, with every call recorded.
class _ToolsFixture extends FixtureTransport
    implements ContextCompactionTransport, BackgroundJobTransport {
  int compactions = 0;
  CompactionResult reply = const CompactionResult(
    ok: true,
    message: '已压缩 3 条历史，约 900 tokens。',
  );
  StreamController<List<BackgroundJob>>? rows;
  bool rowsCancelled = false;
  final follows = <(String, int)>[];
  StreamController<String>? output;
  final stops = <String>[];

  @override
  Future<CompactionResult> compactContext() async {
    compactions++;
    return reply;
  }

  @override
  Stream<List<BackgroundJob>> watchJobs() {
    rows = StreamController<List<BackgroundJob>>(
      onCancel: () => rowsCancelled = true,
    );
    return rows!.stream;
  }

  @override
  Stream<String> followJobOutput(String jobId, {int from = 0}) {
    follows.add((jobId, from));
    output = StreamController<String>();
    return output!.stream;
  }

  @override
  Future<JobStopOutcome> stopJob(String jobId) async {
    stops.add(jobId);
    return JobStopOutcome.requested;
  }
}

/// A session whose plan is written and advanced by tool events alone, with
/// no change of status or messages in between, as a live engine does.
class _PlanLater implements DshTransport {
  final _events = EventStreamController();
  var _seq = 0;

  @override
  Stream<ChatEvent> get events => _events.stream;
  @override
  bool get isFixture => false;
  @override
  Future<void> connect() async {
    _events
      ..add(
        ChatEvent.snapshot(
          generation: 1,
          sequence: _seq++,
          messages: const [
            ChatMessage(id: 'u', role: ChatRole.user, text: '开始'),
          ],
        ),
      )
      ..add(
        ChatEvent.toolStarted(
          generation: 1,
          sequence: _seq++,
          toolId: 'read',
          name: 'read',
        ),
      );
  }

  void write(List<PlanStep> steps, {bool first = false}) => _events.add(
    first
        ? ChatEvent.toolStarted(
            generation: 1,
            sequence: _seq++,
            toolId: 'todos',
            name: '任务计划',
            content: ToolContent(title: '任务计划', steps: steps),
          )
        : ChatEvent.toolUpdated(
            generation: 1,
            sequence: _seq++,
            toolId: 'todos',
            content: ToolContent(title: '任务计划', steps: steps),
          ),
  );

  @override
  Future<void> sendPrompt(String text) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> reconnect() async {}
  @override
  Future<void> approve(String requestId) async {}
  @override
  Future<void> answer(String requestId, String answer) async {}
  @override
  Future<void> close() => _events.close();
}

final _now = DateTime.now();

BackgroundJob _job(
  String id,
  String label,
  BackgroundJobStatus status, {
  int total = 0,
  int earliest = 0,
}) => BackgroundJob(
  id: id,
  label: label,
  status: status,
  startedAt: _now.subtract(const Duration(minutes: 3)),
  finishedAt: status == BackgroundJobStatus.running ? null : _now,
  outputTotal: total,
  outputEarliest: earliest,
);

class _Appearance {
  final modes = <ThemeMode>[];
  final moods = <DshMood>[];
  final sizes = <DshDisplaySize>[];
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<ChatController> _mount(
  WidgetTester tester,
  FixtureTransport transport, {
  _Appearance? appearance,
  ThemeMode mode = ThemeMode.light,
  List<String> ids = const ['compact', 'jobs', 'style', 'theme'],
}) async {
  final controller = ChatController(transport);
  final record = appearance ?? _Appearance();
  await tester.pumpWidget(
    DshDisplayScope(
      size: DshDisplaySize.standard,
      onChanged: record.sizes.add,
      child: DshAppearance(
        mode: mode,
        onChanged: record.modes.add,
        onMoodChanged: record.moods.add,
        child: MaterialApp(
          theme: DshTheme.light(),
          darkTheme: DshTheme.dark(),
          themeMode: mode,
          home: HeaderCardsScope(
            symbols: false,
            onChanged: (_) {},
            layout: HeaderLayout(ids: ids),
            onLayoutChanged: (_) {},
            child: ChatShell(controller: controller),
          ),
        ),
      ),
    ),
  );
  await _frames(tester);
  return controller;
}

/// Opens a card through the "more" list, the way a person reaches any card.
Future<void> _openCard(WidgetTester tester, String id) async {
  await tester.tap(find.byKey(const ValueKey('header-more')));
  await _frames(tester);
  await tester.tap(find.byKey(ValueKey('header-row-$id')));
  await _frames(tester);
}

Future<void> _close(WidgetTester tester, ChatController controller) async {
  await tester.pumpWidget(const SizedBox.shrink());
  controller.dispose();
}

void main() {
  group('wire and wording', () {
    test('a job row is read from the engine view', () {
      final job = BackgroundJob.fromWire({
        'id': 'j1',
        'kind': 'bash',
        'label': 'npm run dev',
        'status': 'running',
        'progress': 'compiling',
        'startedAt': 1700000000000,
        'output': {'total': 9000, 'earliest': 1000},
      })!;
      expect(job.label, 'npm run dev');
      expect(job.status, BackgroundJobStatus.running);
      expect(job.active, isTrue);
      expect(job.progress, 'compiling');
      expect(job.startedAt, DateTime.fromMillisecondsSinceEpoch(1700000000000));
      expect(job.outputTotal, 9000);
      expect(job.outputEarliest, 1000);
      // An unknown status is kept as unknown, not dropped or guessed.
      expect(
        BackgroundJob.fromWire({'id': 'j2', 'status': 'paused'})!.status,
        BackgroundJobStatus.unknown,
      );
      expect(BackgroundJob.fromWire({'label': 'x'}), isNull);
    });

    test("the engine's /compact answers read in Chinese", () {
      expect(
        describeCompaction(
          success: true,
          text: 'Compacted 12 history items (~3400 tokens).',
        ).message,
        '已压缩 12 条历史，约 3400 tokens。',
      );
      expect(
        describeCompaction(
          success: true,
          text: 'No compactable history yet.',
        ).message,
        '暂时没有可压缩的历史。',
      );
      final busy = describeCompaction(
        success: false,
        text:
            'Compaction is unavailable because this process has an active '
            'compaction, or the agent is not idle.',
      );
      expect(busy.ok, isFalse);
      expect(busy.message, contains('空闲'));
      // Anything unrecognised is shown as the engine said it.
      expect(
        describeCompaction(success: false, text: 'Disk full').message,
        'Disk full',
      );
    });
  });

  group('deck', () {
    const steps = [
      PlanStep(id: '0', title: 'a', status: StepState.completed),
      PlanStep(id: '1', title: 'b', status: StepState.running),
      PlanStep(id: '2', title: 'c'),
    ];

    test('a plan joins the deck before subagents, with its count', () {
      final cards = buildHeaderCards(
        layout: HeaderLayout.defaults,
        host: HostInfo.preview,
        canStartNew: true,
        canOpenWeb: true,
        subagents: 2,
        plan: steps,
      );
      expect(
        [for (final c in cards) c.id],
        ['search', 'runtime', 'new', 'plan', 'subagents'],
      );
      expect(cards[3].label, '计划 1/3');
      final none = buildHeaderCards(
        layout: HeaderLayout.defaults,
        host: HostInfo.preview,
        canStartNew: true,
        canOpenWeb: true,
        subagents: 0,
      );
      expect([for (final c in none) c.id], ['search', 'runtime', 'new']);
    });

    test('compact and jobs are offered only where the session can do them', () {
      List<String> ids({required bool compact, required bool jobs}) => [
        for (final c in headerCardCatalog(
          host: HostInfo.preview,
          prompts: const [],
          canStartNew: true,
          canOpenWeb: true,
          canCompact: compact,
          canWatchJobs: jobs,
        ))
          c.id,
      ];
      expect(ids(compact: false, jobs: false), isNot(contains('compact')));
      expect(ids(compact: false, jobs: false), isNot(contains('jobs')));
      expect(ids(compact: true, jobs: true), containsAll(['compact', 'jobs']));
      // The style cards need nothing from the session.
      expect(ids(compact: false, jobs: false), containsAll(['style', 'theme']));
    });

    test('the light/dark card names the mode a tap leads to', () {
      HeaderCard theme(Brightness b) => headerCardCatalog(
        host: HostInfo.preview,
        prompts: const [],
        canStartNew: false,
        canOpenWeb: false,
        brightness: b,
      ).firstWhere((c) => c.id == 'theme');
      expect(theme(Brightness.light).label, '切换深色');
      expect(theme(Brightness.dark).label, '切换浅色');
    });

    const search = HeaderCard(
      id: 'search',
      kind: HeaderCardKind.search,
      label: '搜索对话',
      icon: Icons.search_rounded,
    );
    const plan = HeaderCard(
      id: 'plan',
      kind: HeaderCardKind.plan,
      label: '计划 0/2',
      icon: Icons.checklist_rounded,
    );
    const agents = HeaderCard(
      id: 'subagents',
      kind: HeaderCardKind.subagents,
      label: '1 个子代理',
      icon: Icons.people_alt_outlined,
    );
    Widget deck(List<HeaderCard> cards, List<String> activated) => MaterialApp(
      theme: DshTheme.light(),
      home: Scaffold(
        body: Center(
          child: HeaderDeck(
            cards: cards,
            symbols: false,
            onSymbolsChanged: (_) {},
            onActivate: (card) => activated.add(card.id),
          ),
        ),
      ),
    );
    final front = find.byKey(const ValueKey('header-deck'));

    testWidgets('a plan arriving with a subagent takes the front', (
      tester,
    ) async {
      final activated = <String>[];
      await tester.pumpWidget(deck(const [search], activated));
      await tester.pumpWidget(deck(const [search, plan, agents], activated));
      await tester.pumpAndSettle();
      await tester.tap(front);
      expect(activated, ['plan']);
      // The subagent card came in too, right behind it.
      await tester.drag(front, const Offset(0, -30));
      await tester.pumpAndSettle();
      await tester.tap(front);
      expect(activated, ['plan', 'subagents']);
    });

    testWidgets('a plan already there when the deck opens is in front', (
      tester,
    ) async {
      final activated = <String>[];
      await tester.pumpWidget(deck(const [search, plan], activated));
      await tester.pumpAndSettle();
      await tester.tap(front);
      expect(activated, ['plan']);
    });
  });

  group('plan panel', () {
    testWidgets('it counts the steps and shows each one\'s state', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: const Scaffold(
            body: PlanPanel(
              steps: [
                PlanStep(id: '0', title: '读代码', status: StepState.completed),
                PlanStep(id: '1', title: '改实现', status: StepState.running),
                PlanStep(id: '2', title: '跑测试'),
                PlanStep(id: '3', title: '写说明'),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('共 4 步 · 已完成 1 步'), findsOneWidget);
      for (var i = 1; i <= 4; i++) {
        expect(find.byKey(ValueKey('plan-step-$i')), findsOneWidget);
      }
      expect(find.text('进行中'), findsOneWidget);
      expect(find.text('待办'), findsNWidgets(2));
      final bar = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('plan-progress')),
      );
      expect(bar.value, closeTo(.25, 1e-9));
    });

    testWidgets('the plan card leads the deck and opens the plan', (
      tester,
    ) async {
      final transport = _ToolsFixture();
      final controller = await _mount(tester, transport);
      expect(currentPlan(controller), isEmpty);
      // The showcase writes a finished three-step plan and two subagents at
      // once: the plan still comes to the front.
      transport.emitShowcase();
      await _frames(tester);
      expect(currentPlan(controller), hasLength(3));
      await tester.tap(find.byKey(const ValueKey('header-deck')));
      await _frames(tester);
      expect(find.byKey(const ValueKey('plan-panel')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('plan-count')),
          matching: find.text('全部完成'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('plan-step-3')), findsOneWidget);
      await _close(tester, controller);
    });
  });

  testWidgets('the deck follows the plan even when nothing else changes', (
    tester,
  ) async {
    final transport = _PlanLater();
    final controller = ChatController(transport);
    await tester.runAsync(controller.start);
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: ChatShell(controller: controller),
      ),
    );
    await _frames(tester);
    List<HeaderCard> deck() =>
        tester.widget<HeaderDeck>(find.byType(HeaderDeck)).cards;
    expect(deck().where((c) => c.id == 'plan'), isEmpty);

    transport.write(first: true, const [
      PlanStep(id: '0', title: 'a', status: StepState.running),
      PlanStep(id: '1', title: 'b'),
    ]);
    await _frames(tester);
    expect(deck().singleWhere((c) => c.id == 'plan').label, '计划 0/2');
    await tester.tap(find.byKey(const ValueKey('header-deck')));
    await _frames(tester);
    expect(find.byKey(const ValueKey('plan-panel')), findsOneWidget);
    await tester.tapAt(const Offset(4, 590));
    await _frames(tester);

    transport.write(const [
      PlanStep(id: '0', title: 'a', status: StepState.completed),
      PlanStep(id: '1', title: 'b', status: StepState.running),
    ]);
    await _frames(tester);
    expect(deck().singleWhere((c) => c.id == 'plan').label, '计划 1/2');
    await _close(tester, controller);
  });

  group('compaction', () {
    testWidgets('one tap runs /compact once and reports the outcome', (
      tester,
    ) async {
      final transport = _ToolsFixture();
      final controller = await _mount(tester, transport);
      await _openCard(tester, 'compact');
      expect(find.byKey(const ValueKey('compact-panel')), findsOneWidget);
      expect(transport.compactions, 0);
      await tester.tap(find.byKey(const ValueKey('compact-run')));
      await _frames(tester);
      expect(transport.compactions, 1);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('compact-message'))).data,
        '已压缩 3 条历史，约 900 tokens。',
      );
      expect(find.byKey(const ValueKey('compact-result-true')), findsOneWidget);

      transport.reply = const CompactionResult(ok: false, message: '压缩已取消。');
      await tester.tap(find.byKey(const ValueKey('compact-run')));
      await _frames(tester);
      expect(transport.compactions, 2);
      expect(
        find.byKey(const ValueKey('compact-result-false')),
        findsOneWidget,
      );
      await _close(tester, controller);
    });

    testWidgets('a plain session offers no compact or jobs card', (
      tester,
    ) async {
      final controller = await _mount(tester, FixtureTransport());
      await tester.tap(find.byKey(const ValueKey('header-more')));
      await _frames(tester);
      expect(find.byKey(const ValueKey('header-row-compact')), findsNothing);
      expect(find.byKey(const ValueKey('header-row-jobs')), findsNothing);
      expect(find.byKey(const ValueKey('header-row-style')), findsOneWidget);
      await _close(tester, controller);
    });
  });

  group('background commands', () {
    testWidgets('a lost roster stops showing stale activity and can recover', (
      tester,
    ) async {
      final transport = _ToolsFixture();
      final controller = await _mount(tester, transport);
      await _openCard(tester, 'jobs');
      final rows = transport.rows!;
      final active = [_job('dev', 'npm run dev', BackgroundJobStatus.running)];
      rows.add(active);
      await _frames(tester);
      expect(find.text('1 个运行中'), findsOneWidget);
      rows.addError(StateError('disconnected'));
      await _frames(tester);
      expect(find.byKey(const ValueKey('jobs-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('jobs-count')), findsNothing);
      expect(find.byKey(const ValueKey('job-dev')), findsNothing);
      rows.add(active);
      await _frames(tester);
      expect(find.text('1 个运行中'), findsOneWidget);
      expect(find.byKey(const ValueKey('jobs-error')), findsNothing);
      await rows.close();
      await _frames(tester);
      expect(find.byKey(const ValueKey('jobs-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('jobs-count')), findsNothing);
      expect(find.byKey(const ValueKey('job-dev')), findsNothing);
      await _close(tester, controller);
    });

    testWidgets('running jobs come first and the count says how many run', (
      tester,
    ) async {
      final transport = _ToolsFixture();
      final controller = await _mount(tester, transport);
      await _openCard(tester, 'jobs');
      expect(find.byKey(const ValueKey('jobs-loading')), findsOneWidget);
      transport.rows!.add([
        _job('done', 'npm test', BackgroundJobStatus.completed),
        _job('dev', 'npm run dev', BackgroundJobStatus.running),
      ]);
      await _frames(tester);
      expect(find.text('1 个运行中'), findsOneWidget);
      final dev = tester.getTopLeft(find.byKey(const ValueKey('job-dev')));
      final done = tester.getTopLeft(find.byKey(const ValueKey('job-done')));
      expect(dev.dy, lessThan(done.dy));
      expect(find.textContaining('已运行 3 分钟'), findsOneWidget);
      expect(find.textContaining('用时 3 分钟'), findsOneWidget);

      // A new roster replaces the old one.
      transport.rows!.add(const []);
      await _frames(tester);
      expect(find.byKey(const ValueKey('jobs-empty')), findsOneWidget);
      expect(find.text('无运行中'), findsOneWidget);
      await _close(tester, controller);
    });

    testWidgets('opening a job reads the tail of its output', (tester) async {
      final transport = _ToolsFixture();
      final controller = await _mount(tester, transport);
      await _openCard(tester, 'jobs');
      transport.rows!.add([
        _job(
          'dev',
          'npm run dev',
          BackgroundJobStatus.running,
          total: 20000,
          earliest: 4000,
        ),
        _job('short', 'ls', BackgroundJobStatus.completed, total: 300),
      ]);
      await _frames(tester);
      expect(transport.follows, isEmpty);
      await tester.tap(find.byKey(const ValueKey('job-toggle-dev')));
      await _frames(tester);
      // The last 6000 bytes, not the whole history.
      expect(transport.follows, [('dev', 14000)]);
      expect(find.text('等待输出…'), findsOneWidget);
      transport.output!
        ..add('ready on :3000\n')
        ..add('GET / 200\n');
      await _frames(tester);
      expect(find.text('ready on :3000\nGET / 200\n'), findsOneWidget);

      // A short history is read from where it starts.
      await tester.tap(find.byKey(const ValueKey('job-toggle-short')));
      await _frames(tester);
      expect(transport.follows.last, ('short', 0));
      await _close(tester, controller);
    });

    testWidgets('stopping takes a second tap, then asks the engine once', (
      tester,
    ) async {
      final transport = _ToolsFixture();
      final controller = await _mount(tester, transport);
      await _openCard(tester, 'jobs');
      transport.rows!.add([
        _job('dev', 'npm run dev', BackgroundJobStatus.running),
      ]);
      await _frames(tester);
      await tester.tap(find.byKey(const ValueKey('job-toggle-dev')));
      await _frames(tester);
      final stop = find.byKey(const ValueKey('job-stop-dev'));
      await tester.tap(stop);
      await _frames(tester);
      expect(transport.stops, isEmpty);
      expect(find.text('再点一次停止'), findsOneWidget);
      await tester.tap(stop);
      await _frames(tester);
      expect(transport.stops, ['dev']);

      // Left armed too long, the first tap lapses again.
      await tester.tap(stop);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('停止'), findsOneWidget);
      await tester.tap(stop);
      await _frames(tester);
      expect(transport.stops, ['dev']);
      await _close(tester, controller);
    });

    testWidgets('closing the panel stops watching', (tester) async {
      final transport = _ToolsFixture();
      final controller = await _mount(tester, transport);
      await _openCard(tester, 'jobs');
      expect(transport.rowsCancelled, isFalse);
      await tester.tapAt(const Offset(4, 590));
      await _frames(tester);
      expect(find.byKey(const ValueKey('jobs-panel')), findsNothing);
      expect(transport.rowsCancelled, isTrue);
      await _close(tester, controller);
    });
  });

  group('appearance', () {
    testWidgets('the panel applies mode, palette and size as they are tapped', (
      tester,
    ) async {
      final record = _Appearance();
      final controller = await _mount(
        tester,
        FixtureTransport(),
        appearance: record,
      );
      await _openCard(tester, 'style');
      expect(find.byKey(const ValueKey('style-panel')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('style-mode-dark')));
      await tester.tap(find.byKey(const ValueKey('style-size-relaxed')));
      await tester.tap(find.byKey(const ValueKey('style-mood-sage')));
      await _frames(tester);
      expect(record.modes, [ThemeMode.dark]);
      expect(record.sizes, [DshDisplaySize.relaxed]);
      expect(record.moods, [DshMood.sage]);
      // The current choice is not re-applied.
      await tester.tap(find.byKey(const ValueKey('style-mode-light')));
      await tester.tap(find.byKey(const ValueKey('style-size-standard')));
      await _frames(tester);
      expect(record.modes, [ThemeMode.dark]);
      expect(record.sizes, [DshDisplaySize.relaxed]);
      await _close(tester, controller);
    });

    testWidgets('the light/dark card flips the shown mode with one tick', (
      tester,
    ) async {
      final haptics = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            haptics.add(call.arguments as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final light = _Appearance();
      var controller = await _mount(
        tester,
        FixtureTransport(),
        appearance: light,
      );
      await _openCard(tester, 'theme');
      expect(light.modes, [ThemeMode.dark]);
      expect(haptics, ['HapticFeedbackType.selectionClick']);
      await _close(tester, controller);

      final dark = _Appearance();
      controller = await _mount(
        tester,
        FixtureTransport(),
        appearance: dark,
        mode: ThemeMode.dark,
      );
      await tester.tap(find.byKey(const ValueKey('header-more')));
      await _frames(tester);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('header-row-theme')),
          matching: find.text('切换浅色'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('header-row-theme')));
      await _frames(tester);
      expect(dark.modes, [ThemeMode.light]);
      await _close(tester, controller);
    });
  });
}
