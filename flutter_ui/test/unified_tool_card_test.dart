// Display contract: every tool step renders through ToolProcessCard with one
// fold/unfold behaviour. A step that carries no command, no edits and no
// reasoning (an "output step") gets a single section labelled with the tool's
// name whose body is the output (ToolRun.detail). Its disclosure header keeps
// the `tool-card-<id>` key the legacy row used.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide StepState;
import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/tool_content.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/terminal_text.dart';
import 'package:dsh_native_chat/src/ui/tool_process_card.dart';
import 'package:dsh_native_chat/src/ui/tool_run_card.dart';

const _unknown = ToolRun(
  id: 'unknown',
  name: 'mcp__acme__lookup',
  status: ToolStatus.complete,
  detail: 'ACME-RESULT',
);

ToolRun _unknownWithContent() => ToolRun(
  id: 'unknown',
  name: 'mcp__acme__lookup',
  status: ToolStatus.complete,
  detail: 'ACME-RESULT',
  content: ToolContent(title: 'acme'),
);

ToolRun _command() => ToolRun(
  id: 'cmd',
  name: 'bash',
  status: ToolStatus.complete,
  content: ToolContent(
    title: 'bash',
    command: const CommandResult(command: 'ls', stdout: 'a', exitCode: 0),
  ),
);

const _plain = ToolRun(
  id: 'plain',
  name: 'read',
  status: ToolStatus.complete,
  detail: 'PLAIN-OUTPUT',
);

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _pump(
  WidgetTester tester,
  List<ToolRun> tools, {
  bool compact = true,
  double width = 360,
  bool settle = true,
}) async {
  tester.view.physicalSize = Size(width, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final tool in tools)
                ToolRunCard(
                  key: ValueKey('run-' + tool.id),
                  tool: tool,
                  compact: compact,
                ),
            ],
          ),
        ),
      ),
    ),
  );
  settle ? await tester.pumpAndSettle() : await tester.pump();
}

Future<void> _toggle(WidgetTester tester, String id) async {
  await tester.tap(_key('tool-card-' + id));
  await tester.pumpAndSettle();
}

void main() {
  for (final (label, tool) in [
    ('without content', _unknown),
    ('with empty content', _unknownWithContent()),
  ]) {
    group('unknown tool step $label', () {
      testWidgets('renders the styled card, collapsed by default', (
        tester,
      ) async {
        await _pump(tester, [tool]);
        expect(find.byType(ToolProcessCard), findsOneWidget);
        expect(find.byType(ExpansionTile), findsNothing);
        expect(_key('tool-card-unknown'), findsOneWidget);
        expect(find.text('mcp__acme__lookup'), findsOneWidget);
        expect(find.text('ACME-RESULT'), findsNothing);
      });

      testWidgets('tapping the header expands it, tapping again folds it', (
        tester,
      ) async {
        await _pump(tester, [tool]);
        await _toggle(tester, 'unknown');
        expect(find.text('ACME-RESULT'), findsOneWidget);
        await _toggle(tester, 'unknown');
        expect(find.text('ACME-RESULT'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    });
  }

  testWidgets('the output header carries the same chevron as a command', (
    tester,
  ) async {
    await _pump(tester, [_command(), _unknown]);
    Finder chevronIn(String key) => find.descendant(
      of: _key(key),
      matching: find.byIcon(Icons.chevron_right_rounded),
    );
    expect(chevronIn('process-command-cmd'), findsOneWidget);
    expect(chevronIn('tool-card-unknown'), findsOneWidget);
  });

  for (final compact in [true, false]) {
    testWidgets('collapsed command, plain and unknown steps share one height '
        '(compact: $compact)', (tester) async {
      await _pump(tester, [
        _command(),
        _plain,
        _unknownWithContent(),
      ], compact: compact);
      final heights = [
        for (final id in ['cmd', 'plain', 'unknown'])
          tester.getSize(_key('run-' + id)).height,
      ];
      expect(heights[1], heights[0]);
      expect(heights[2], heights[0]);
    });
  }

  testWidgets('a step with no output yet keeps a visible row and status', (
    tester,
  ) async {
    const running = ToolRun(
      id: 'empty',
      name: 'mcp__acme__wait',
      status: ToolStatus.running,
    );
    await _pump(tester, [running], settle: false);
    // A running indicator never settles, so this pumps one frame only.
    expect(_key('tool-card-empty'), findsOneWidget);
    expect(tester.getSize(_key('tool-card-empty')).height, greaterThan(0));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(_key('tool-card-empty'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('等待结果…'), findsOneWidget);
  });

  for (final (status, words) in [
    (ToolStatus.failed, '失败'),
    (ToolStatus.cancelled, '已停止'),
  ]) {
    testWidgets('a $status output step says so in words', (tester) async {
      await _pump(tester, [
        ToolRun(id: 'end', name: 'mcp__acme__lookup', status: status),
      ]);
      expect(
        find.descendant(of: _key('tool-card-end'), matching: find.text(words)),
        findsOneWidget,
      );
    });
  }

  testWidgets('a plan-only step folds its plan inside the same card', (
    tester,
  ) async {
    final plan = ToolRun(
      id: 'plan',
      name: '计划',
      status: ToolStatus.complete,
      content: ToolContent(
        title: '计划',
        steps: const [
          PlanStep(id: 's', title: 'PLAN-STEP', status: StepState.completed),
        ],
      ),
    );
    await _pump(tester, [plan]);
    expect(find.byType(ToolProcessCard), findsOneWidget);
    expect(_key('tool-plan'), findsNothing);
    await _toggle(tester, 'plan');
    expect(_key('tool-plan'), findsOneWidget);
  });

  testWidgets('structured steps keep their own sections', (tester) async {
    await _pump(tester, [
      _command(),
      ToolRun(
        id: 'edit',
        name: 'edit',
        status: ToolStatus.complete,
        content: ToolContent(
          title: 'edit',
          edits: const [CodeEdit(path: 'a.dart', before: 'a', after: 'b')],
        ),
      ),
      ToolRun(
        id: 'think',
        name: 'think',
        status: ToolStatus.complete,
        content: ToolContent(title: 'think', reasoning: 'REASON'),
      ),
    ], compact: false);
    expect(_key('process-command-cmd'), findsOneWidget);
    expect(_key('process-diff-edit-0'), findsOneWidget);
    expect(_key('process-reasoning-think'), findsOneWidget);
    for (final id in ['cmd', 'edit', 'think']) {
      expect(_key('tool-card-' + id), findsNothing);
    }
  });

  group('terminal colour codes', () {
    test('are removed and leave the words', () {
      expect(
        withoutTerminalCodes(
          '\x1b[32m✔ passed\x1b[0m and \x1b[1;33mwarn\x1b[m',
        ),
        '✔ passed and warn',
      );
      // Cursor moves, OSC titles / links and 8-bit CSI are codes too.
      expect(withoutTerminalCodes('a\x1b[2Kb\x1b]0;title\x07c'), 'abc');
      expect(
        withoutTerminalCodes('\x1b]8;;https://x.test\x1b\\link\x1b]8;;\x1b\\'),
        'link',
      );
      expect(withoutTerminalCodes('x\u009b31my'), 'xy');
    });

    test('plain text comes back as the same object', () {
      const plain = 'no codes here [32m is just text';
      expect(identical(withoutTerminalCodes(plain), plain), isTrue);
    });

    testWidgets('never reach the screen, the copy or the full page', (
      tester,
    ) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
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
      await _pump(tester, [
        const ToolRun(
          id: 'ci',
          name: 'mcp__ci__run',
          status: ToolStatus.complete,
          detail: '\x1b[32mbuild passed\x1b[0m',
        ),
        ToolRun(
          id: 'sh',
          name: 'bash',
          status: ToolStatus.complete,
          content: ToolContent(
            title: 'bash',
            command: const CommandResult(
              command: 'npm test',
              stdout: '\x1b[32mall green\x1b[0m',
              stderr: '\x1b[31mone warning\x1b[0m',
              exitCode: 0,
            ),
          ),
        ),
      ]);
      await _toggle(tester, 'ci');
      await tester.tap(_key('process-command-sh'));
      await tester.pumpAndSettle();
      expect(find.textContaining('build passed'), findsOneWidget);
      expect(find.textContaining('all green'), findsOneWidget);
      expect(find.textContaining('one warning'), findsOneWidget);
      expect(find.textContaining('\x1b'), findsNothing);
      expect(find.textContaining('[32m'), findsNothing);

      await tester.tap(_key('process-menu-ci-details'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制输出'));
      await tester.pumpAndSettle();
      expect(copied, 'build passed');
    });
  });

  testWidgets('every compact row ends its chevron on one vertical line', (
    tester,
  ) async {
    await _pump(tester, [
      _command(),
      _unknown,
      // No output and no reasoning: its action menu has nothing to offer.
      const ToolRun(
        id: 'bare',
        name: 'mcp__acme__ping',
        status: ToolStatus.complete,
      ),
      ToolRun(
        id: 'plan',
        name: '计划',
        status: ToolStatus.complete,
        content: ToolContent(
          title: '计划',
          steps: const [
            PlanStep(id: 's', title: 'step', status: StepState.completed),
          ],
        ),
      ),
      ToolRun(
        id: 'edit',
        name: 'edit',
        status: ToolStatus.complete,
        content: ToolContent(
          title: 'edit',
          edits: const [CodeEdit(path: 'a.dart', before: 'a', after: 'b')],
        ),
      ),
    ]);
    double chevronRight(String key) => tester
        .getRect(
          find.descendant(
            of: _key(key),
            matching: find.byIcon(Icons.chevron_right_rounded),
          ),
        )
        .right;
    final reference = chevronRight('process-command-cmd');
    for (final key in [
      'tool-card-unknown',
      'tool-card-bare',
      'tool-card-plan',
      'process-diff-edit-0',
    ]) {
      expect(chevronRight(key), reference, reason: key);
    }
  });
}
