import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide StepState;
import 'package:dsh_native_chat/src/bridge/host_bridge.dart';
import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/tool_content.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/state/chat_state.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/dsh_transport.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/action_cards.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:dsh_native_chat/src/ui/composer_dock.dart';
import 'package:dsh_native_chat/src/ui/composer_surface.dart';
import 'package:dsh_native_chat/src/ui/glass_panel.dart';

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

class _PlanController extends ChatController {
  _PlanController(List<StepState> states) : super(_IdleTransport()) {
    _view = ChatState.empty().copyWith(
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
  late ChatState _view;
  @override
  ChatState get state => _view;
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

FractionallySizedBox _meterFill(WidgetTester tester) =>
    tester.widget<FractionallySizedBox>(
      find.descendant(
        of: find.byKey(const ValueKey('dock-plan-progress')),
        matching: find.byType(FractionallySizedBox),
      ),
    );

Color _meterColor(WidgetTester tester) => tester
    .widget<ColoredBox>(
      find.descendant(
        of: find.byType(FractionallySizedBox),
        matching: find.byType(ColoredBox),
      ),
    )
    .color;

void main() {
  group('plan header', () {
    testWidgets('names the next step instead of repeating the count', (
      tester,
    ) async {
      final c = _PlanController([
        StepState.completed,
        StepState.pending,
        StepState.pending,
      ]);
      addTearDown(c.dispose);
      await _pumpDock(tester, c);

      expect(find.text('1/3 已完成'), findsOneWidget);
      expect(find.text('下一步 · 步骤1'), findsOneWidget);
      expect(find.textContaining('项待完成'), findsNothing);
      expect(_meterFill(tester).widthFactor, closeTo(1 / 3, 1e-9));
      expect(_meterColor(tester), DshPalette.light.ice);
    });

    testWidgets('a finished plan fills the meter in the success colour', (
      tester,
    ) async {
      final c = _PlanController([StepState.completed, StepState.completed]);
      addTearDown(c.dispose);
      await _pumpDock(tester, c);

      expect(find.text('全部完成'), findsOneWidget);
      expect(_meterFill(tester).widthFactor, 1);
      expect(_meterColor(tester), DshPalette.light.good);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    });
  });

  group('question card', () {
    const request = ActionRequest(
      requestId: 'q',
      title: '接下来检查哪些内容？',
      detail: '',
      choices: ['聊天', '工具权限'],
    );

    Future<void> pumpCard(
      WidgetTester tester, {
      ValueChanged<QuestionAnswer>? onStructuredSubmit,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: QuestionCard(
                request: request,
                onSubmit: (_) {},
                onStructuredSubmit: onStructuredSubmit,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('skip sits on the label row, above the question', (
      tester,
    ) async {
      final skipped = <QuestionAnswer>[];
      await pumpCard(tester, onStructuredSubmit: skipped.add);

      final skip = tester.getRect(find.byKey(const ValueKey('question-skip')));
      final label = tester.getRect(find.text('想确认一下'));
      final title = tester.getRect(find.text(request.title));
      final input = tester.getRect(
        find.byKey(const ValueKey('question-input')),
      );
      expect(skip.center.dy, closeTo(label.center.dy, 1));
      expect(skip.bottom, lessThanOrEqualTo(title.top + 1));
      expect(skip.height, greaterThanOrEqualTo(48));
      // Nothing is left below the answer row.
      final card = tester.getRect(find.byKey(const ValueKey('question-card')));
      expect(card.bottom - input.bottom, lessThanOrEqualTo(12.5));

      await tester.tap(find.byKey(const ValueKey('question-skip')));
      expect(skipped, hasLength(1));
      expect(skipped.single.plainText, isEmpty);
    });

    testWidgets('without structured answers there is no skip', (tester) async {
      await pumpCard(tester);
      expect(find.byKey(const ValueKey('question-skip')), findsNothing);
      expect(find.text('想确认一下'), findsOneWidget);
    });
  });

  group('composer viewport', () {
    Future<RenderTopFade> pumpViewport(
      WidgetTester tester, {
      required double childHeight,
      ScrollController? scroll,
    }) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ComposerViewport(
                availableHeight: 200,
                scrollKey: const ValueKey('viewport-scroll'),
                child: SizedBox(height: childHeight),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.renderObject<RenderTopFade>(
        find.byKey(const ValueKey('composer-viewport-fade')),
      );
    }

    testWidgets('fades the top edge only while content is hidden above', (
      tester,
    ) async {
      var fade = await pumpViewport(tester, childHeight: 400);
      expect(fade.extent, ComposerViewport.fadeExtent);
      expect(fade.debugLayer, isA<ShaderMaskLayer>());

      // Scrolled to the very top, nothing is hidden above any more.
      await tester.drag(
        find.byKey(const ValueKey('viewport-scroll')),
        const Offset(0, 1000),
      );
      await tester.pumpAndSettle();
      expect(fade.extent, 0);
      expect(fade.debugLayer, isNull);

      fade = await pumpViewport(tester, childHeight: 60);
      expect(fade.extent, 0);
      expect(fade.debugLayer, isNull);
    });
  });

  group('top bar', () {
    testWidgets('search and the runtime name live in the header deck, '
        'with no status line', (tester) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = ChatController(FixtureTransport());
      final host = HostInfo.fromMap({
        'runtimeMode': 'linux',
        'runtimeResolved': true,
        'distro': 'Alpine 3.22',
        'available': true,
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: ChatShell(controller: controller, hostInfo: host),
        ),
      );
      await tester.pump();

      final header = find.byKey(const ValueKey('floating-header'));
      final open = find.byKey(const ValueKey('header-card-search'));
      expect(open, findsOneWidget);
      expect(find.descendant(of: header, matching: open), findsOneWidget);

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('header-card-runtime')),
          matching: find.text('DSH Alpine'),
        ),
        findsOneWidget,
      );
      // The status line and its dot were removed by design; link trouble is
      // shown by the connection strip under the header.
      expect(
        find.byKey(const ValueKey('conversation-status-line')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('conversation-status-dot')),
        findsNothing,
      );

      expect(
        find.byKey(const ValueKey('conversation-search-input')),
        findsNothing,
      );
      await tester.tap(open);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(const ValueKey('conversation-search-input')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });
  });

  group('mist palette', () {
    testWidgets('glass shadows are cool-tinted and lighter in dark mode', (
      tester,
    ) async {
      final styles = <Brightness, DshGlassStyle>{};
      for (final b in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: b == Brightness.light ? DshTheme.light() : DshTheme.dark(),
            home: Builder(
              builder: (context) {
                styles[b] = DshGlassStyle.resolve(context);
                return const SizedBox();
              },
            ),
          ),
        );
      }
      for (final style in styles.values) {
        for (final s in style.shadows) {
          expect(s.color.b, greaterThan(s.color.r), reason: '$s');
        }
      }
      final dark = styles[Brightness.dark]!.shadows.first;
      expect(dark.color.a, lessThanOrEqualTo(.3));
      expect(dark.offset.dy, lessThanOrEqualTo(8));
    });

    test('the default mood is a cool grey-blue in both modes', () {
      for (final c in [DshPalette.light, DshPalette.dark]) {
        for (final color in [c.paper, c.surface, c.ink, c.ice]) {
          expect(color.b, greaterThan(color.r), reason: '$color');
        }
      }
    });
  });
}
