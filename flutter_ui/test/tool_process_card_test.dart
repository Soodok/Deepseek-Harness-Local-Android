import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/tool_content.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/tool_process_card.dart';
import 'package:dsh_native_chat/src/ui/tool_run_card.dart';

ToolRun _run({
  String id = 'run-1',
  ToolStatus status = ToolStatus.complete,
  String reasoning = '',
  CommandResult? command,
  List<CodeEdit> edits = const [],
  int? elapsedMs = 2400,
}) => ToolRun(
  id: id,
  name: 'bash',
  status: status,
  elapsedMs: elapsedMs,
  content: ToolContent(
    title: 'test',
    reasoning: reasoning,
    command: command,
    edits: edits,
  ),
);

Future<void> _pump(
  WidgetTester tester,
  ToolRun tool, {
  double width = 390,
  bool compact = false,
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
          padding: const EdgeInsets.all(12),
          child: ToolProcessCard(tool: tool, compact: compact),
        ),
      ),
    ),
  );
  await tester.pump();
}

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _tap(WidgetTester tester, String key) async {
  final target = _key(key);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 240));
}

void main() {
  group('command console', () {
    Future<void> pumpCommand(WidgetTester tester, CommandResult command) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ToolProcessCard(
                compact: true,
                tool: _run(id: 't', command: command),
              ),
            ),
          ),
        ),
      );
      await _tap(tester, 'process-command-t');
    }

    testWidgets('prompt, output and error output sit in one panel', (
      tester,
    ) async {
      await pumpCommand(
        tester,
        const CommandResult(
          command: 'make',
          cwd: '/w',
          stdout: 'built',
          stderr: 'boom',
          exitCode: 2,
        ),
      );
      final console = _key('command-console-t');
      final palette = DshPalette.of(tester.element(console));
      Finder inside(Finder f) => find.descendant(of: console, matching: f);
      expect(inside(find.text(r'$')), findsOneWidget);
      expect(inside(_key('process-output-t-command')), findsOneWidget);
      expect(inside(_key('process-output-t-cwd')), findsOneWidget);
      expect(inside(_key('process-output-t-stdout')), findsOneWidget);
      expect(inside(_key('process-output-t-stderr')), findsOneWidget);
      // Error output is told apart by colour and a rule, not by a label.
      final stderr = tester.widget<Text>(_key('process-output-t-stderr'));
      final stdout = tester.widget<Text>(_key('process-output-t-stdout'));
      expect(stderr.style?.color, palette.bad);
      expect(stdout.style?.color, isNot(palette.bad));
      final rule = tester.widget<DecoratedBox>(
        _key('process-output-section-t-stderr'),
      );
      expect(
        ((rule.decoration as BoxDecoration).border as Border).left.color,
        palette.bad,
      );
      expect(find.text('stderr'), findsNothing);
      expect(
        tester.widget<Text>(find.text('退出码 2')).style?.color,
        palette.bad,
      );
    });

    testWidgets('a replayed DSH result is shown once, inside the panel', (
      tester,
    ) async {
      // What the projection builds from a real bash call: the rendered text
      // is both the tool detail and the 结果 field, and meta holds the cwd.
      const text = 'rejected: not approved.\n[exit code: 1]';
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ToolProcessCard(
                compact: true,
                tool: ToolRun(
                  id: 't',
                  name: 'bash',
                  status: ToolStatus.complete,
                  detail: text,
                  content: ToolContent(
                    title: 'bash',
                    reasoning:
                        '参数\n{"command":"ask","description":"Request a decision"}'
                        '\n\n结果\n' +
                        text +
                        '\n\n元数据\n{"cwd":"/w"}',
                    command: CommandResult.fromDsh(
                      command: 'ask',
                      meta: const {'cwd': '/w'},
                      text: text,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _tap(tester, 'process-command-t');
      final console = _key('command-console-t');
      expect(
        find.descendant(
          of: console,
          matching: find.text('rejected: not approved.'),
        ),
        findsOneWidget,
      );
      expect(find.text('退出码 1'), findsOneWidget);
      expect(find.text('结果'), findsNothing);
      expect(find.text('元数据'), findsNothing);
      expect(find.textContaining('[exit code: 1]'), findsNothing);
      // The description is not shown anywhere else, so it stays, as words
      // rather than as the JSON it came in.
      expect(find.text('说明'), findsOneWidget);
      expect(find.text('Request a decision'), findsOneWidget);
      expect(find.text('参数'), findsNothing);
      expect(find.textContaining('"description"'), findsNothing);
    });

    testWidgets('arguments other than the description stay as 参数', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ToolProcessCard(
                compact: true,
                tool: ToolRun(
                  id: 't',
                  name: 'bash',
                  status: ToolStatus.complete,
                  content: ToolContent(
                    title: 'bash',
                    reasoning:
                        '参数\n{"command":"make","description":"Build it",'
                        '"timeout":600}',
                    command: const CommandResult(command: 'make', exitCode: 0),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _tap(tester, 'process-command-t');
      expect(find.text('Build it'), findsOneWidget);
      expect(find.text('参数'), findsOneWidget);
      expect(find.text('{"timeout":600}'), findsOneWidget);
    });

    testWidgets('a clean exit is marked good and an empty run has no rule', (
      tester,
    ) async {
      await pumpCommand(
        tester,
        const CommandResult(command: 'true', exitCode: 0),
      );
      final console = _key('command-console-t');
      final palette = DshPalette.of(tester.element(console));
      expect(
        tester.widget<Text>(find.text('退出码 0')).style?.color,
        palette.good,
      );
      // Nothing printed: no separator under the prompt, no output rows.
      expect(
        find.descendant(
          of: console,
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.constraints?.maxHeight == 1,
          ),
        ),
        findsNothing,
      );
      expect(_key('process-output-t-stdout'), findsNothing);
    });

    testWidgets('a long working directory keeps its last folders', (
      tester,
    ) async {
      const cwd =
          '/data/user/0/app.dsh.mobile/files/dsh-home/workspaces/'
          'qa-b08b-03d3f1f7e8';
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpCommand(
        tester,
        const CommandResult(command: 'ls', cwd: cwd, exitCode: 0),
      );
      final shown = tester
          .widget<Text>(_key('process-output-t-cwd'))
          .data!;
      // The workspace name is the part worth reading; the head gives way.
      expect(shown, startsWith('…'));
      expect(shown, endsWith('/qa-b08b-03d3f1f7e8'));
      expect(shown.length, lessThan(cwd.length));
      expect(
        tester.getSize(_key('process-output-t-cwd')).height,
        lessThan(20),
      );
      // The whole path stays available to screen readers.
      expect(find.bySemanticsLabel(cwd), findsOneWidget);

      // A short path is left as it is.
      await tester.pumpWidget(const SizedBox());
      await pumpCommand(
        tester,
        const CommandResult(command: 'ls', cwd: '/w', exitCode: 0),
      );
      expect(tester.widget<Text>(_key('process-output-t-cwd')).data, '/w');
    });

    testWidgets('the shortened directory is measured as it is drawn', (
      tester,
    ) async {
      // The line inherits the surrounding text style; measuring without it
      // let the kept tail run past the edge on a device.
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: DefaultTextStyle.merge(
              // Any inherited spacing must be measured. The test font draws
              // every glyph 1 em wide, so at the 13 px mono size a 324 px
              // line holds '…/<last folder>' only with spacing 2, not 3.
              style: const TextStyle(letterSpacing: 2),
              child: SingleChildScrollView(
                child: ToolProcessCard(
                  compact: true,
                  tool: _run(
                    id: 't',
                    command: const CommandResult(
                      command: 'ls',
                      cwd: '/data/user/0/app.dsh.mobile/files/dsh-home/'
                          'dsh-qa-beta98-bravo',
                      exitCode: 0,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _tap(tester, 'process-command-t');
      final line = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: _key('process-output-t-cwd'),
          matching: find.byType(RichText),
        ).last,
      );
      expect(
        line.getMaxIntrinsicWidth(double.infinity),
        lessThanOrEqualTo(line.size.width + 0.5),
      );
      expect(
        tester.widget<Text>(_key('process-output-t-cwd')).data,
        endsWith('/dsh-qa-beta98-bravo'),
      );
    });

    testWidgets('the exit code replaces the done tick, not a failure mark', (
      tester,
    ) async {
      Finder mark(IconData icon) => find.descendant(
        of: _key('process-command-t'),
        matching: find.byIcon(icon),
      );
      Future<void> pump(ToolStatus status, int? exitCode) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: DshTheme.light(),
            home: Scaffold(
              body: ToolProcessCard(
                compact: true,
                tool: _run(
                  id: 't',
                  status: status,
                  command: CommandResult(command: 'x', exitCode: exitCode),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 240));
      }

      // A finished call whose command exited 1 must not also say "done".
      await pump(ToolStatus.complete, 1);
      expect(find.text('退出码 1'), findsOneWidget);
      expect(mark(Icons.check_rounded), findsNothing);
      // The time the tick carried moves to the badge.
      expect(find.byTooltip('已完成 · 2.4 秒'), findsOneWidget);

      await pump(ToolStatus.complete, null);
      expect(mark(Icons.check_rounded), findsOneWidget);

      await pump(ToolStatus.failed, 1);
      expect(mark(Icons.close_rounded), findsOneWidget);
      expect(find.text('退出码 1'), findsOneWidget);

      await pump(ToolStatus.cancelled, 130);
      expect(mark(Icons.stop_rounded), findsOneWidget);
    });
  });

  testWidgets(
    'compact ordinary tool title is 12sp and keeps its output action',
    (tester) async {
      const tool = ToolRun(
        id: 'ordinary-run',
        name: 'read_file',
        status: ToolStatus.complete,
        detail: 'ordinary tool output',
      );
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ToolRunCard(tool: tool, compact: true),
            ),
          ),
        ),
      );

      final title = find.text('read_file');
      expect(tester.widget<Text>(title).style?.fontSize, 12);
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(find.text('ordinary tool output'), findsOneWidget);
      expect(find.text('查看完整输出'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact structured tools combine reasoning and command in one disclosure',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ToolProcessCard(
                tool: _run(
                  reasoning: '{"description":"preview"}\nsecond reasoning line',
                  command: const CommandResult(
                    command: 'dsh-request-permission --capability qa-preview',
                    stdout: 'approved',
                    exitCode: 0,
                  ),
                ),
                compact: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final card = find.byType(ToolProcessCard);
      expect(_key('process-reasoning-run-1'), findsNothing);
      expect(find.text('思考'), findsNothing);
      expect(tester.getSize(card).height, 32);
      expect(tester.getSize(_key('process-command-run-1')).height, 32);
      expect(find.text('{"description":"preview"}'), findsNothing);
      expect(
        find.byKey(const ValueKey('process-copy-run-1-command')),
        findsNothing,
      );

      await _tap(tester, 'process-command-run-1');
      expect(find.text('{"description":"preview"}'), findsOneWidget);
      expect(find.text('approved'), findsOneWidget);
      expect(tester.getSize(card).height, lessThanOrEqualTo(112));
      expect(find.text('暂无输出'), findsNothing);
      expect(
        find.byKey(const ValueKey('process-copy-run-1-command')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('process-copy-run-1-stdout')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('process-menu-run-1-command')),
        findsOneWidget,
      );
      await tester.tap(_key('process-menu-run-1-command'));
      await tester.pumpAndSettle();
      expect(find.text('复制思考内容'), findsOneWidget);
      expect(find.text('查看完整思考内容'), findsOneWidget);
      expect(find.text('复制全部'), findsOneWidget);
    },
  );

  testWidgets(
    'compact command shows separate arguments and result even with stdout',
    (tester) async {
      await _pump(
        tester,
        _run(
          id: 'generated-detail',
          reasoning: [
            '参数',
            '{"command":"echo preview","description":"preview"}',
            '',
            '结果',
            'Additional result text',
          ].join('\n'),
          command: const CommandResult(
            command: 'echo preview',
            cwd: '/work',
            stdout: 'stdout text',
            exitCode: 1,
          ),
        ),
        compact: true,
      );
      await _tap(tester, 'process-command-generated-detail');

      // Only the description is left of the arguments; it reads as 说明.
      expect(find.text('说明'), findsOneWidget);
      expect(find.text('参数'), findsNothing);
      expect(find.text('结果'), findsOneWidget);
      expect(find.text('/work'), findsOneWidget);
      expect(find.text('stdout text'), findsOneWidget);
      expect(find.text('Additional result text'), findsOneWidget);
      expect(find.text('暂无输出'), findsNothing);
      expect(find.text('preview'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('说明')).dx,
        tester.getTopLeft(_key('process-command-generated-detail')).dx,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('compact stdout scrolls to the last line in the card', (
    tester,
  ) async {
    final output = List.generate(100, (i) => 'stdout line $i').join('\n');
    await _pump(
      tester,
      _run(
        command: CommandResult(command: 'echo sample', stdout: output),
      ),
      compact: true,
    );
    expect(_key('process-inline-scroll-run-1-stdout'), findsNothing);
    await _tap(tester, 'process-command-run-1');
    final inline = _key('process-inline-scroll-run-1-stdout');
    expect(tester.getSize(inline).height, lessThanOrEqualTo(160));
    expect(find.text('stdout line 99'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('stdout line 99'),
      120,
      scrollable: find.descendant(
        of: inline,
        matching: find.byType(Scrollable),
      ),
      maxScrolls: 30,
    );
    expect(find.text('stdout line 99'), findsOneWidget);
    expect(find.byType(ToolFullOutputPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('projected ordinary tool keeps arguments and result separate', (
    tester,
  ) async {
    await _pump(
      tester,
      _run(
        id: 'projected-read',
        reasoning: '参数\n{"path":"notes.txt"}\n\n结果\nFirst line\n\nLast line',
      ),
      compact: true,
    );
    await _tap(tester, 'process-reasoning-projected-read');
    expect(find.text('参数'), findsOneWidget);
    expect(find.text('{"path":"notes.txt"}'), findsOneWidget);
    expect(find.text('结果'), findsOneWidget);
    expect(find.text('First line\n\nLast line'), findsOneWidget);
    expect(find.text('思考'), findsNothing);
  });

  testWidgets('compact detail remains readable at large text scale', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
          child: Scaffold(
            body: SingleChildScrollView(
              child: ToolProcessCard(
                compact: true,
                tool: _run(
                  command: const CommandResult(
                    command: 'echo density',
                    stdout: 'DENSITY OUTPUT',
                    exitCode: 0,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await _tap(tester, 'process-command-run-1');
    final header = _key('process-command-run-1');
    final command = _key('process-output-run-1-command');
    final stdout = _key('process-output-run-1-stdout');
    expect(tester.getSize(header).height, greaterThanOrEqualTo(48));
    expect(tester.widget<Text>(command).data, 'echo density');
    expect(tester.widget<Text>(stdout).data, 'DENSITY OUTPUT');
    expect(
      tester.getRect(command).bottom,
      lessThan(tester.getRect(stdout).top),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact copy action keeps its real lower-edge hit target', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const output = 'DENSITY-COPY-OUTPUT';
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

    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ToolProcessCard(
              tool: _run(
                command: const CommandResult(
                  command: 'echo density',
                  stdout: output,
                ),
              ),
              compact: true,
            ),
          ),
        ),
      ),
    );
    await _tap(tester, 'process-command-run-1');

    final section = _key('process-output-section-run-1-stdout');
    final copy = _key('process-copy-run-1-stdout');
    expect(tester.getSize(section).height, lessThanOrEqualTo(56));
    expect(copy, findsNothing);
    expect(
      tester.getTopLeft(_key('process-output-run-1-stdout')).dy -
          tester.getBottomLeft(_key('process-output-run-1-command')).dy,
      lessThanOrEqualTo(30),
    );

    await tester.tap(_key('process-menu-run-1-command'));
    await tester.pumpAndSettle();
    expect(find.text('复制输出'), findsOneWidget);
    await tester.tap(
      find.ancestor(
        of: find.text('复制输出'),
        matching: find.byType(PopupMenuItem<String>),
      ),
    );
    await tester.pump();
    expect(copied, output);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reduced motion settles process disclosures without timed transitions',
    (tester) async {
      final tool = _run(
        reasoning: '可读过程内容',
        command: const CommandResult(
          command: 'pwd',
          stdout: '/project',
          exitCode: 0,
        ),
        edits: const [CodeEdit(path: 'a.dart', before: 'old', after: 'new')],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: SingleChildScrollView(child: ToolProcessCard(tool: tool)),
            ),
          ),
        ),
      );
      final card = find.byType(ToolProcessCard);
      for (final size in tester.widgetList<AnimatedSize>(
        find.descendant(of: card, matching: find.byType(AnimatedSize)),
      ))
        expect(size.duration, Duration.zero);
      for (final rotation in tester.widgetList<AnimatedRotation>(
        find.descendant(of: card, matching: find.byType(AnimatedRotation)),
      ))
        expect(rotation.duration, Duration.zero);
      for (final switcher in tester.widgetList<AnimatedSwitcher>(
        find.descendant(of: card, matching: find.byType(AnimatedSwitcher)),
      ))
        expect(switcher.duration, Duration.zero);
    },
  );

  testWidgets('reasoning, command and diff start collapsed', (tester) async {
    await _pump(
      tester,
      _run(
        reasoning: '先看失败断言再改实现\n最后一步核对尾部',
        command: const CommandResult(
          command: 'flutter test',
          cwd: 'flutter_ui',
          stdout: 'All tests passed',
          exitCode: 0,
        ),
        edits: const [
          CodeEdit(
            path: 'lib/main.dart',
            before: 'old',
            after: 'new',
            unifiedDiff: '@@ -1 +1 @@\n-old\n+new',
            language: 'dart',
          ),
        ],
      ),
    );

    expect(find.text('bash'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    expect(find.textContaining('2.4 秒'), findsOneWidget);

    // Section headers exist, but bodies stay out of the tree until expanded.
    expect(find.text('思考'), findsOneWidget);
    expect(find.text('命令'), findsOneWidget);
    expect(find.text('lib/main.dart'), findsOneWidget);
    expect(find.text('先看失败断言再改实现'), findsOneWidget);
    expect(find.textContaining('最后一步核对尾部'), findsNothing);
    expect(find.byType(SelectableText), findsNothing);
    expect(find.text('All tests passed'), findsNothing);
    expect(find.textContaining('-old'), findsNothing);

    final reasoningToggle = tester.getSize(_key('process-reasoning-run-1'));
    final commandToggle = tester.getSize(_key('process-command-run-1'));
    final diffToggle = tester.getSize(_key('process-diff-run-1-0'));
    expect(reasoningToggle.height, greaterThanOrEqualTo(48));
    expect(commandToggle.height, greaterThanOrEqualTo(48));
    expect(diffToggle.height, greaterThanOrEqualTo(48));

    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'failed status shows even when exit code is absent, and exit 7 keeps stderr',
    (tester) async {
      await _pump(
        tester,
        _run(
          status: ToolStatus.failed,
          command: const CommandResult(
            command: 'flutter test',
            stderr: 'expected 2',
            exitCode: 7,
          ),
        ),
      );

      // Status comes only from ToolRun.status, never inferred from exitCode.
      expect(find.text('失败'), findsOneWidget);
      expect(find.textContaining('退出码 7'), findsOneWidget);

      await _tap(tester, 'process-command-run-1');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));

      expect(find.text('expected 2'), findsOneWidget);
      expect(find.text('flutter test'), findsWidgets);
    },
  );

  testWidgets('failed run with no exit code still reads as failed', (
    tester,
  ) async {
    await _pump(
      tester,
      _run(
        status: ToolStatus.failed,
        command: const CommandResult(command: 'flutter test', stderr: 'killed'),
      ),
    );
    expect(find.text('失败'), findsOneWidget);
    expect(find.textContaining('退出码'), findsNothing);
    await _tap(tester, 'process-command-run-1');
    await tester.pump(const Duration(milliseconds: 240));
    expect(find.text('killed'), findsOneWidget);
  });

  testWidgets('same id keeps expansion across prop updates', (tester) async {
    await _pump(
      tester,
      _run(
        reasoning: '第一版思考',
        command: const CommandResult(command: 'echo a'),
      ),
    );
    await _tap(tester, 'process-reasoning-run-1');
    await tester.pump(const Duration(milliseconds: 240));
    expect(find.text('第一版思考'), findsOneWidget);

    await _pump(
      tester,
      _run(
        status: ToolStatus.running,
        reasoning: '第二版思考',
        command: const CommandResult(command: 'echo b', stdout: 'b'),
      ),
    );
    // Expansion keyed by tool id survives a rebuild with new props.
    expect(find.text('第二版思考'), findsOneWidget);
    expect(find.text('第一版思考'), findsNothing);
    expect(find.text('执行中'), findsOneWidget);
  });

  testWidgets('edit sections keep expansion when a prior path is inserted', (
    tester,
  ) async {
    const first = CodeEdit(path: 'a.dart', before: 'a old', after: 'a new');
    const second = CodeEdit(path: 'b.dart', before: 'b old', after: 'b new');
    await _pump(tester, _run(edits: const [first, second]));
    await _tap(tester, 'process-diff-run-1-1');
    expect(find.textContaining('b old'), findsOneWidget);

    await _pump(
      tester,
      _run(
        edits: const [
          CodeEdit(path: 'new.dart', before: 'new old', after: 'new new'),
          first,
          second,
        ],
      ),
    );
    expect(find.textContaining('b old'), findsOneWidget);
    expect(find.textContaining('a old'), findsNothing);
    expect(find.textContaining('new old'), findsNothing);

    await _pump(
      tester,
      _run(
        edits: const [
          first,
          CodeEdit(path: 'b.dart', before: 'updated old', after: 'updated new'),
        ],
      ),
    );
    expect(find.textContaining('updated old'), findsOneWidget);
    expect(find.textContaining('updated new'), findsOneWidget);
    expect(find.textContaining('b old'), findsNothing);
  });

  testWidgets('repeated edit paths keep independent disclosures', (
    tester,
  ) async {
    const first = CodeEdit(
      path: 'a.dart',
      before: 'first old',
      after: 'first new',
    );
    const second = CodeEdit(
      path: 'a.dart',
      before: 'second old',
      after: 'second new',
    );
    await _pump(tester, _run(edits: const [first, second]));
    await _tap(tester, 'process-diff-run-1-1');
    expect(find.textContaining('second old'), findsOneWidget);
    expect(find.textContaining('first old'), findsNothing);

    await _pump(
      tester,
      _run(
        edits: const [
          CodeEdit(path: 'prior.dart', before: 'prior old', after: 'prior new'),
          first,
          second,
        ],
      ),
    );
    expect(find.textContaining('second old'), findsOneWidget);
    expect(find.textContaining('first old'), findsNothing);
    expect(find.textContaining('prior old'), findsNothing);
    await _tap(tester, 'process-diff-run-1-1');
    expect(find.textContaining('first old'), findsOneWidget);
    expect(find.textContaining('second old'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('diff expands to added and removed lines', (tester) async {
    await _pump(
      tester,
      _run(
        edits: const [
          CodeEdit(
            path: 'lib/src/ui/tool_process_card.dart',
            unifiedDiff:
                '@@ -4,3 +4,4 @@\n context\n-old line\n+new line\n unchanged',
          ),
        ],
      ),
    );
    expect(find.text('old line'), findsNothing);
    await _tap(tester, 'process-diff-run-1-0');
    await tester.pump(const Duration(milliseconds: 240));
    expect(find.textContaining('old line'), findsOneWidget);
    expect(find.textContaining('new line'), findsOneWidget);
    expect(find.textContaining('unchanged'), findsOneWidget);
  });

  testWidgets('long output starts truncated and full text copies', (
    tester,
  ) async {
    final stdout =
        List.generate(200, (i) => 'stdout line ' + i.toString()).join('\n') +
        '\nTAIL-MARKER-END';
    expect(stdout.length, greaterThan(1600));
    await _pump(
      tester,
      _run(
        command: CommandResult(command: 'long', stdout: stdout),
      ),
    );
    await _tap(tester, 'process-command-run-1');
    await tester.pump(const Duration(milliseconds: 240));
    expect(
      find.byKey(const ValueKey('process-preview-boundary-run-1-stdout')),
      findsOneWidget,
    );

    final shown = tester.widget<SelectableText>(
      _key('process-output-run-1-stdout'),
    );
    expect((shown.data ?? '').length, lessThanOrEqualTo(1600));
    expect((shown.data ?? '').split('\n').length, lessThanOrEqualTo(60));
    expect(find.textContaining('TAIL-MARKER-END'), findsNothing);
    expect(find.textContaining('已截断'), findsOneWidget);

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

    await _tap(tester, 'process-copy-run-1-stdout');
    await tester.pump();
    expect(copied, stdout);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    await _tap(tester, 'process-full-run-1-stdout');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('完整输出'), findsOneWidget);
    // A unique tail proves content after the preview remains reachable.
    final fullList = _key('process-full-list-run-1-stdout');
    final scrollable = find.descendant(
      of: fullList,
      matching: find.byType(Scrollable),
    );
    expect(find.text('TAIL-MARKER-END'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('TAIL-MARKER-END'),
      600,
      scrollable: scrollable,
      maxScrolls: 50,
    );
    expect(find.text('TAIL-MARKER-END'), findsOneWidget);
    await _tap(tester, 'process-copy-full-run-1-stdout');
    await tester.pump();
    expect(copied, stdout);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 240));
  });

  testWidgets('status does not come from command output or exit code', (
    tester,
  ) async {
    await _pump(
      tester,
      _run(
        status: ToolStatus.complete,
        command: const CommandResult(
          command: 'check',
          stdout: 'FAILED error exit 9',
          exitCode: 7,
        ),
      ),
    );
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('失败'), findsNothing);
    expect(find.text('退出码 7'), findsOneWidget);
    await _pump(
      tester,
      _run(
        status: ToolStatus.failed,
        command: const CommandResult(
          command: 'check',
          stdout: 'All tests passed',
          exitCode: 0,
        ),
      ),
    );
    // Past the status swap: the token base duration plus one frame.
    await tester.pump(
      DshTokens.standard.motion.base + const Duration(milliseconds: 16),
    );
    expect(find.text('失败'), findsOneWidget);
    expect(find.text('已完成'), findsNothing);
    expect(find.text('退出码 0'), findsOneWidget);
  });

  testWidgets('changing tool id resets previously expanded sections', (
    tester,
  ) async {
    await _pump(tester, _run(reasoning: 'first\nfirst tail'));
    await _tap(tester, 'process-reasoning-run-1');
    expect(_key('process-output-run-1-reasoning'), findsOneWidget);
    await _pump(tester, _run(id: 'run-2', reasoning: 'second\nsecond tail'));
    await tester.pump(const Duration(milliseconds: 240));
    expect(_key('process-output-run-2-reasoning'), findsNothing);
    expect(find.textContaining('second tail'), findsNothing);
  });

  testWidgets('path-only edits do not fabricate change counts', (tester) async {
    await _pump(tester, _run(edits: const [CodeEdit(path: 'pending.dart')]));
    expect(find.text('pending.dart'), findsOneWidget);
    expect(find.text('+0'), findsNothing);
    expect(find.text('-0'), findsNothing);
    await _tap(tester, 'process-diff-run-1-0');
    expect(find.text('尚无改动内容'), findsOneWidget);
  });

  testWidgets('before and after show line numbers and copy original sources', (
    tester,
  ) async {
    const before = 'same\nold\nend\n';
    const after = 'same\nnew\nend\n';
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData')
          copied = (call.arguments as Map)['text'] as String;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _pump(
      tester,
      _run(
        edits: const [
          CodeEdit(path: 'file.dart', before: before, after: after),
        ],
      ),
    );
    expect(find.text('+1'), findsOneWidget);
    expect(find.text('-1'), findsOneWidget);
    await _tap(tester, 'process-diff-run-1-0');
    expect(find.text('- old'), findsOneWidget);
    expect(find.text('+ new'), findsOneWidget);
    expect(find.text('2'), findsNWidgets(2));
    await _tap(tester, 'process-copy-run-1-0-before');
    expect(copied, before);
    await _tap(tester, 'process-copy-run-1-0-after');
    expect(copied, after);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 240));
  });

  testWidgets('a partial final diff line still offers complete access', (
    tester,
  ) async {
    final diff =
        '@@ -0,0 +1 @@\n+' + List.filled(1900, 'x').join() + 'DIFF-TAIL';
    await _pump(
      tester,
      _run(
        edits: [CodeEdit(path: 'long.dart', unifiedDiff: diff)],
      ),
    );
    await _tap(tester, 'process-diff-run-1-0');
    expect(find.textContaining('DIFF-TAIL'), findsNothing);
    expect(_key('process-full-diff-run-1-0'), findsOneWidget);
    await _tap(tester, 'process-full-diff-run-1-0');
    final scrollable = find.descendant(
      of: _key('process-full-diff-list-run-1-0'),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.textContaining('DIFF-TAIL'),
      600,
      scrollable: scrollable,
      maxScrolls: 50,
    );
    expect(find.textContaining('DIFF-TAIL'), findsOneWidget);
  });

  testWidgets('copy failure has no success confirmation', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData')
          throw PlatformException(code: 'denied');
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _pump(
      tester,
      _run(
        command: const CommandResult(command: 'echo', stdout: 'text'),
      ),
    );
    await _tap(tester, 'process-command-run-1');
    await _tap(tester, 'process-copy-run-1-stdout');
    expect(find.text('复制失败，请重试'), findsOneWidget);
    expect(find.text('已复制完整内容'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 240));
  });

  testWidgets('a pending copy result is ignored after replacing the tool', (
    tester,
  ) async {
    final pending = Completer<void>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') await pending.future;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _pump(
      tester,
      _run(
        command: const CommandResult(command: 'echo', stdout: 'old'),
      ),
    );
    await _tap(tester, 'process-command-run-1');
    await _tap(tester, 'process-copy-run-1-stdout');
    await _pump(
      tester,
      _run(
        id: 'run-2',
        command: const CommandResult(command: 'echo', stdout: 'new'),
      ),
    );
    pending.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    expect(find.text('已复制完整内容'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final width in [360.0, 390.0, 432.0]) {
    testWidgets(
      'production theme fits ' + width.toString() + ' with expanded content',
      (tester) async {
        await _pump(
          tester,
          _run(
            reasoning: '核对结构字段\n读完完整内容',
            command: const CommandResult(
              command: 'run command --flag',
              stdout: 'line',
              exitCode: 7,
            ),
            edits: const [
              CodeEdit(
                path: 'lib/very_long_directory_name/long_file_name.dart',
                before: 'before',
                after: 'after',
              ),
            ],
          ),
          width: width,
        );
        for (final key in [
          'process-reasoning-run-1',
          'process-command-run-1',
          'process-diff-run-1-0',
        ]) {
          expect(tester.getSize(_key(key)).height, greaterThanOrEqualTo(48));
          await _tap(tester, key);
          expect(tester.takeException(), isNull);
        }
        for (final style
            in tester
                .widgetList<Text>(find.byType(Text))
                .map((text) => text.style)) {
          if (style?.fontSize != null)
            expect(style!.fontSize, greaterThanOrEqualTo(12));
        }
      },
    );
  }

  testWidgets('empty sections stay hidden and touch targets hold at 360dp', (
    tester,
  ) async {
    await _pump(tester, _run(elapsedMs: null), width: 360);
    expect(find.text('思考'), findsNothing);
    expect(find.text('命令'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MEASURE-BASELINE compact short command block', (tester) async {
    tester.view.physicalSize = const Size(393, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ToolProcessCard(
              compact: true,
              tool: _run(
                id: 'short-command',
                command: const CommandResult(
                  command: 'pwd',
                  cwd: 'flutter_ui',
                  stdout: '/project/flutter_ui',
                  exitCode: 0,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final card = find.byType(ToolProcessCard);
    await _tap(tester, 'process-command-short-command');
    final expanded = tester.getSize(card).height;
    final command = tester.getRect(
      _key('process-output-short-command-command'),
    );
    final stdout = tester.getRect(_key('process-output-short-command-stdout'));
    // The command sits in a console panel (frame, cwd line, separator), so
    // the block is taller than the old label-per-line layout's 96; the cap
    // still keeps a short command to a few lines.
    expect(expanded, lessThanOrEqualTo(108));
    expect(stdout.top - command.bottom, lessThanOrEqualTo(24));
  });
}
