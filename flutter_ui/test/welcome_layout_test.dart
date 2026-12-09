import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/model/engine_agent_preset.dart';
import 'package:dsh_native_chat/src/model/engine_workspace.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:dsh_native_chat/src/ui/message_list.dart';
import 'package:dsh_native_chat/src/ui/chat_strings.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';

class _EmptyWelcomeFixture extends FixtureTransport {
  int sent = 0;

  @override
  Stream<ChatEvent> get events => Stream.value(
    const ChatEvent.snapshot(generation: 1, sequence: 0, messages: []),
  );

  @override
  Future<void> sendPrompt(String text) async => sent++;
}

const _presets = [
  EngineAgentPreset(id: 'standard', isDefault: true, name: 'standard'),
  EngineAgentPreset(id: 'ptc', isDefault: false, name: 'ptc'),
  EngineAgentPreset(id: 'minimal', isDefault: false, name: 'minimal'),
  EngineAgentPreset(id: 'cordis', isDefault: false, name: 'cordis'),
];

void _recordSelectionHaptics(WidgetTester tester, List<String> calls) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'HapticFeedback.vibrate') {
        calls.add(
          (call.arguments as String).replaceFirst('HapticFeedbackType.', ''),
        );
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
}

Future<void> _pumpWelcome(
  WidgetTester tester, {
  required Size logicalSize,
  required ChatController controller,
  double textScale = 1,
  String languageCode = 'zh',
}) async {
  tester.view.physicalSize = logicalSize;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      builder: (context, child) => DshChatLocale(
        languageCode: languageCode,
        child: MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
      home: ChatShell(
        controller: controller,
        agentPresets: _presets,
        selectedAgentPresetId: 'standard',
        agentPresetLocked: false,
        onSelectAgentPreset: (id) async => true,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'welcome keeps the intro and uses a floating more menu for extras',
    (tester) async {
      final fixture = _EmptyWelcomeFixture();
      final controller = ChatController(fixture);
      final selected = <String>[];
      final haptics = <String>[];
      _recordSelectionHaptics(tester, haptics);
      final presets = [
        ..._presets,
        const EngineAgentPreset(
          id: 'team-review',
          isDefault: false,
          name: 'Review mode',
        ),
        const EngineAgentPreset(
          id: 'research',
          isDefault: false,
          name: 'Research mode',
        ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: MessageList(
              controller: controller,
              onStarter: (_) {},
              agentPresets: presets,
              selectedAgentPresetId: 'standard',
              onSelectAgentPreset: (id) async {
                selected.add(id);
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('welcome-greeting')), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith(
                'welcome-suggestion-',
              ),
        ),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('welcome-agent-option-more')),
        findsOneWidget,
      );
      expect(find.text('Review mode'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('welcome-agent-option-more')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('welcome-agent-more-sheet')),
        findsOneWidget,
      );
      expect(find.text('Review mode'), findsOneWidget);
      expect(find.text('Research mode'), findsOneWidget);

      final reviewToggle = find.byKey(
        const ValueKey('welcome-agent-more-enabled-team-review'),
      );
      expect(tester.widget<Checkbox>(reviewToggle).value, isTrue);
      await tester.tap(reviewToggle);
      await tester.pump();
      expect(tester.widget<Checkbox>(reviewToggle).value, isFalse);
      await tester.tap(reviewToggle);
      await tester.pump();
      expect(tester.widget<Checkbox>(reviewToggle).value, isTrue);

      await tester.tap(find.text('Review mode'));
      await tester.pumpAndSettle();
      expect(selected, ['team-review']);
      expect(haptics, contains('selectionClick'));

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets('a two-line greeting keeps the welcome controls reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 230);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = ChatController(_EmptyWelcomeFixture());
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: Scaffold(
          body: MessageList(
            controller: controller,
            onStarter: (_) {},
            agentPresets: _presets,
            selectedAgentPresetId: 'standard',
            now: () => DateTime(2026, 11, 25, 19),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final greeting = find.byKey(const ValueKey('welcome-greeting'));
    expect(find.text('想把今天的点子整理一下吗？'), findsOneWidget);
    expect(tester.getSize(greeting).height, greaterThan(30));
    final viewport = find.byKey(const ValueKey('welcome-scroll-viewport'));
    final mode = find.byKey(const ValueKey('welcome-agent-capsule'));
    final scroll = find.descendant(
      of: viewport,
      matching: find.byType(Scrollable),
    );
    expect(
      tester.state<ScrollableState>(scroll).position.maxScrollExtent,
      greaterThanOrEqualTo(0),
    );
    await tester.ensureVisible(mode);
    await tester.pump();
    expect(
      tester.getRect(mode).bottom,
      lessThanOrEqualTo(tester.getRect(viewport).bottom + .01),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('welcome content fits 393x851 above the real composer chrome', (
    tester,
  ) async {
    final fixture = _EmptyWelcomeFixture();
    final controller = ChatController(fixture);
    await _pumpWelcome(
      tester,
      logicalSize: const Size(393, 851),
      controller: controller,
    );

    final brand = find.byKey(const ValueKey('welcome-brand'));
    final greeting = find.byKey(const ValueKey('welcome-greeting'));
    final cards = find.byWidgetPredicate(
      (widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'welcome-suggestion-',
          ),
    );
    final mode = find.byKey(const ValueKey('welcome-agent-capsule'));
    final composer = find.byKey(const ValueKey('composer-input'));
    final composerExtent = find.byKey(
      const ValueKey('floating-composer-extent'),
    );

    expect(brand, findsOneWidget);
    expect(greeting, findsOneWidget);
    expect(cards, findsNothing);
    expect(mode, findsOneWidget);
    expect(composer, findsOneWidget);
    expect(composerExtent, findsOneWidget);
    expect(
      tester
          .getRect(find.byKey(const ValueKey('welcome-scroll-viewport')))
          .bottom,
      lessThanOrEqualTo(tester.getRect(composerExtent).top + .01),
    );
    final scroll = find
        .descendant(
          of: find.byKey(const ValueKey('welcome-scroll-viewport')),
          matching: find.byType(Scrollable),
        )
        .first;
    expect(
      tester.state<ScrollableState>(scroll).position.maxScrollExtent,
      closeTo(0, .01),
    );
    final viewport = tester.getRect(
      find.byKey(const ValueKey('welcome-scroll-viewport')),
    );
    final header = tester.getRect(
      find.byKey(const ValueKey('floating-header-extent')),
    );
    expect(viewport.top, greaterThanOrEqualTo(header.bottom - .01));
    expect(
      find.descendant(of: brand, matching: find.byType(CustomPaint)),
      findsOneWidget,
    );
    // The whale is a small mark sitting 12 px above the greeting, in the
    // launcher icon's own proportions.
    final whale = tester.getRect(brand);
    final intro = tester.getRect(greeting);
    expect(whale.width, closeTo(56, .01));
    expect(whale.width / whale.height, closeTo(56.2 / 41.36, .01));
    expect(intro.top - whale.bottom, closeTo(12, .01));
    expect(viewport.contains(whale.topLeft), isTrue);
    expect(viewport.contains(whale.bottomRight), isTrue);
    expect(tester.getRect(brand).center.dx, closeTo(viewport.center.dx, .01));
    final segments = tester.getRect(mode);
    expect(
      intro.top - viewport.top,
      closeTo(10 + (851 - viewport.top) * .31 - 12, 1),
    );
    expect(segments.top - intro.bottom, inInclusiveRange(16, 28));
    expect(segments.center.dx, closeTo(viewport.center.dx, .01));
    expect(segments.width, lessThan(viewport.width - 72));
    expect(
      tester.getRect(composerExtent).top - segments.bottom,
      greaterThan(64),
    );
    expect(
      find.descendant(of: brand, matching: find.text('deepseek')),
      findsNothing,
    );

    expect(find.byKey(const ValueKey('welcome-agent-glass')), findsNothing);
    expect(find.text('标准'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('welcome-agent-option-ptc')));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('native header uses its original spacing and touch target', (
    tester,
  ) async {
    final controller = ChatController(_EmptyWelcomeFixture());
    await _pumpWelcome(
      tester,
      logicalSize: const Size(393, 851),
      controller: controller,
    );

    final header = tester.getRect(
      find.byKey(const ValueKey('floating-header')),
    );
    expect(header.top, closeTo(5, .01));
    expect(header.height, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets(
    'built-in modes follow app language while custom names stay intact',
    (tester) async {
      final fixture = _EmptyWelcomeFixture();
      final controller = ChatController(fixture);
      final selected = <String>[];
      final presets = [
        ..._presets,
        const EngineAgentPreset(
          id: 'team-review',
          isDefault: false,
          name: 'My Review Mode',
        ),
      ];
      tester.view.physicalSize = const Size(393, 851);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Builder(
            builder: (context) => DshChatLocale(
              languageCode: 'en',
              child: Scaffold(
                body: MessageList(
                  controller: controller,
                  onStarter: (_) {},
                  agentPresets: presets,
                  selectedAgentPresetId: 'standard',
                  onSelectAgentPreset: (id) async {
                    selected.add(id);
                    return true;
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('welcome-agent-option-standard')),
          matching: find.text('Standard'),
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('Select chat mode'), findsOneWidget);
      expect(find.text('PTC'), findsOneWidget);
      expect(find.text('Minimal'), findsOneWidget);
      expect(find.text('Creator'), findsOneWidget);
      expect(find.text('My Review Mode'), findsNothing);
      await tester.tap(find.text('Creator'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('welcome-agent-option-more')));
      await tester.pumpAndSettle();
      expect(find.text('My Review Mode'), findsOneWidget);
      await tester.tap(find.text('My Review Mode'));
      await tester.pumpAndSettle();
      expect(selected, ['cordis', 'team-review']);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets('unselected mode and selection failure use the app language', (
    tester,
  ) async {
    final controller = ChatController(_EmptyWelcomeFixture());
    await tester.pumpWidget(
      MaterialApp(
        home: DshChatLocale(
          languageCode: 'en',
          child: Scaffold(
            body: MessageList(
              controller: controller,
              agentPresets: _presets,
              onSelectAgentPreset: (_) async => false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Standard'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    await tester.tap(find.text('Minimal'));
    await tester.pumpAndSettle();
    expect(find.text('Could not switch chat mode'), findsOneWidget);
    expect(find.text('Standard'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('keyboard inset keeps the intro and mode picker reachable', (
    tester,
  ) async {
    final fixture = _EmptyWelcomeFixture();
    final controller = ChatController(fixture);
    await _pumpWelcome(
      tester,
      logicalSize: const Size(360, 640),
      controller: controller,
    );
    final greetingTopBefore = tester
        .getRect(find.byKey(const ValueKey('welcome-greeting')))
        .top;
    final mode = find.byKey(const ValueKey('welcome-agent-capsule'));
    final modeTopBefore = tester.getTopLeft(mode).dy;
    expect(find.byKey(const ValueKey('conversation-edge-top')), findsNothing);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();

    final viewport = find.byKey(const ValueKey('welcome-scroll-viewport'));
    final composer = find.byKey(const ValueKey('floating-composer-extent'));
    final surface = find.byKey(const ValueKey('composer-viewport-content'));
    final greetingTopAfter = tester
        .getRect(find.byKey(const ValueKey('welcome-greeting')))
        .top;
    expect(tester.getRect(composer).bottom, closeTo(360, .1));
    expect(
      tester.widget<Padding>(surface).padding,
      const EdgeInsets.fromLTRB(12, 8, 12, 8),
    );
    expect(greetingTopAfter, closeTo(greetingTopBefore, .1));
    expect(tester.getTopLeft(mode).dy, closeTo(modeTopBefore, .1));
    expect(find.byKey(const ValueKey('conversation-edge-top')), findsNothing);
    expect(
      find.byKey(const ValueKey('conversation-edge-bottom')),
      findsOneWidget,
    );
    expect(
      tester.getRect(viewport).bottom,
      lessThanOrEqualTo(tester.getRect(composer).top + .01),
    );
    expect(find.byKey(const ValueKey('welcome-agent-capsule')), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'welcome-suggestion-',
            ),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('320dp phone keeps the four built-in modes in the first screen', (
    tester,
  ) async {
    final fixture = _EmptyWelcomeFixture();
    final controller = ChatController(fixture);
    await _pumpWelcome(
      tester,
      logicalSize: const Size(320, 700),
      controller: controller,
    );
    final viewport = tester.getRect(
      find.byKey(const ValueKey('welcome-scroll-viewport')),
    );
    final mode = tester.getRect(
      find.byKey(const ValueKey('welcome-agent-capsule')),
    );
    expect(mode.left, greaterThanOrEqualTo(viewport.left));
    expect(mode.right, lessThanOrEqualTo(viewport.right));
    for (final id in ['standard', 'ptc', 'minimal', 'cordis']) {
      expect(find.byKey(ValueKey('welcome-agent-option-$id')), findsOneWidget);
    }
    expect(
      find.byKey(const ValueKey('welcome-agent-option-more')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets(
    'welcome content remains reachable at 360x640 without starter cards',
    (tester) async {
      final fixture = _EmptyWelcomeFixture();
      final controller = ChatController(fixture);
      await _pumpWelcome(
        tester,
        logicalSize: const Size(360, 640),
        controller: controller,
      );

      final list = find.byKey(const ValueKey('welcome-scroll-viewport'));
      final scrollable = find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first;
      final viewport = tester.getRect(list);
      final composerExtent = tester.getRect(
        find.byKey(const ValueKey('floating-composer-extent')),
      );
      expect(viewport.bottom, lessThanOrEqualTo(composerExtent.top + .01));
      for (final key in ['welcome-greeting', 'welcome-agent-capsule']) {
        final rect = tester.getRect(find.byKey(ValueKey(key)));
        expect(rect.top, greaterThanOrEqualTo(viewport.top - .01));
        expect(rect.bottom, lessThanOrEqualTo(viewport.bottom + .01));
      }
      expect(
        tester.state<ScrollableState>(scrollable).position.maxScrollExtent,
        closeTo(0, .01),
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith(
                'welcome-suggestion-',
              ),
        ),
        findsNothing,
      );
      expect(fixture.sent, 0);
      expect(fixture.submissions, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets('large text keeps all welcome actions reachable', (tester) async {
    final fixture = _EmptyWelcomeFixture();
    final controller = ChatController(fixture);
    await _pumpWelcome(
      tester,
      logicalSize: const Size(360, 640),
      controller: controller,
      textScale: 2,
    );
    final list = find.byKey(const ValueKey('welcome-scroll-viewport'));
    final scrollable = find
        .descendant(of: list, matching: find.byType(Scrollable))
        .first;
    expect(
      tester.state<ScrollableState>(scrollable).position.maxScrollExtent,
      greaterThanOrEqualTo(0),
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('welcome-agent-capsule')),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('welcome-agent-capsule')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
  testWidgets(
    'welcome exposes Home and Host workspaces beside the mode picker',
    (tester) async {
      final controller = ChatController(_EmptyWelcomeFixture());
      String? selected;
      final workspaces = [
        const EngineWorkspace(
          id: 'alpha',
          title: 'Alpha',
          path: '/alpha',
          sessionIds: [],
        ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: MessageList(
              controller: controller,
              onStarter: (_) {},
              agentPresets: _presets,
              selectedAgentPresetId: 'standard',
              onSelectAgentPreset: (_) async => true,
              workspaceOptions: workspaces,
              selectedWorkspaceId: null,
              onSelectWorkspace: (id) async {
                selected = id;
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('welcome-workspace-capsule')),
        findsOneWidget,
      );
      expect(find.text('工作区：Home'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('welcome-workspace-capsule')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('welcome-workspace-glass')),
        findsOneWidget,
      );
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Alpha'), findsOneWidget);
      await tester.tap(find.text('Alpha'));
      await tester.pumpAndSettle();
      expect(selected, 'alpha');
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets('long workspace name keeps both selectors in the first screen', (
    tester,
  ) async {
    final controller = ChatController(_EmptyWelcomeFixture());
    final selections = <String?>[];
    const longTitle = 'dsh-qa-beta98-alpha-with-a-long-workspace-name';
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 393,
              height: 570,
              child: MessageList(
                controller: controller,
                onStarter: (_) {},
                agentPresets: _presets,
                selectedAgentPresetId: 'standard',
                onSelectAgentPreset: (_) async => true,
                workspaceOptions: const [
                  EngineWorkspace(
                    id: 'alpha',
                    title: longTitle,
                    path: '/alpha',
                    sessionIds: [],
                  ),
                ],
                selectedWorkspaceId: 'alpha',
                onSelectWorkspace: (id) async {
                  selections.add(id);
                  return true;
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final mode = find.byKey(const ValueKey('welcome-agent-capsule'));
    final workspace = find.byKey(const ValueKey('welcome-workspace-capsule'));
    final viewport = find.byKey(const ValueKey('welcome-scroll-viewport'));
    expect(tester.getRect(workspace).top - tester.getRect(mode).bottom, 12);
    final workspaceDecoration =
        tester.widget<Container>(workspace).decoration! as BoxDecoration;
    expect(workspaceDecoration.border, isNull);
    expect(workspaceDecoration.borderRadius, BorderRadius.circular(32));
    expect(
      tester.getRect(workspace).center.dx,
      closeTo(tester.getRect(mode).center.dx, .01),
    );
    final chevron = find.descendant(
      of: workspace,
      matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
    );
    expect(
      tester.getRect(workspace).right - tester.getRect(chevron).right,
      lessThanOrEqualTo(16),
    );
    expect(
      tester.getRect(workspace).bottom,
      lessThanOrEqualTo(tester.getRect(viewport).bottom),
    );
    expect(workspace.hitTestable(), findsOneWidget);
    await tester.tap(workspace);
    await tester.pumpAndSettle();
    expect(find.text(longTitle), findsOneWidget);
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(selections, [null]);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets(
    'welcome pairs a quiet mode capsule with the intro above the workspace',
    (tester) async {
      final controller = ChatController(_EmptyWelcomeFixture());
      final selected = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.dark(),
          home: Scaffold(
            body: MessageList(
              controller: controller,
              onStarter: (_) {},
              agentPresets: _presets,
              selectedAgentPresetId: 'standard',
              onSelectAgentPreset: (id) async {
                selected.add(id);
                return true;
              },
              workspaceOptions: const [
                EngineWorkspace(
                  id: 'alpha',
                  title: 'Alpha',
                  path: '/alpha',
                  sessionIds: [],
                ),
              ],
              selectedWorkspaceId: null,
              onSelectWorkspace: (_) async => true,
              workspaceConfirmed: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith(
                'welcome-suggestion-',
              ),
        ),
        findsNothing,
      );

      final mode = find.byKey(const ValueKey('welcome-agent-capsule'));
      final workspace = find.byKey(const ValueKey('welcome-workspace-capsule'));
      final greeting = find.byKey(const ValueKey('welcome-greeting'));
      expect(mode, findsOneWidget);
      expect(workspace, findsOneWidget);
      final track = tester.widget<Container>(mode).decoration! as BoxDecoration;
      final indicator =
          tester
                  .widget<DecoratedBox>(
                    find.descendant(
                      of: find.byKey(const ValueKey('welcome-agent-indicator')),
                      matching: find.byType(DecoratedBox),
                    ),
                  )
                  .decoration
              as BoxDecoration;
      expect(track.border, isNull);
      expect((track.borderRadius! as BorderRadius).topLeft.x, greaterThan(24));
      expect(indicator.border, isNull);
      expect(indicator.boxShadow, isNull);
      expect(tester.getRect(mode).top - tester.getRect(greeting).bottom, 24);
      expect(tester.getRect(workspace).top - tester.getRect(mode).bottom, 12);
      expect(
        find.byKey(const ValueKey('welcome-agent-option-standard')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('welcome-agent-option-ptc')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('welcome-agent-option-ptc')));
      await tester.pumpAndSettle();
      expect(selected, ['ptc']);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets('one mode highlight slides after the Host confirms selection', (
    tester,
  ) async {
    final controller = ChatController(_EmptyWelcomeFixture());
    final acknowledgement = Completer<void>();
    final selected = ValueNotifier('standard');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: selected,
            builder: (context, id, _) => MessageList(
              controller: controller,
              agentPresets: _presets,
              selectedAgentPresetId: id,
              onSelectAgentPreset: (next) async {
                await acknowledgement.future;
                selected.value = next;
                return true;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final indicator = find.byKey(const ValueKey('welcome-agent-indicator'));
    final target = find.byKey(const ValueKey('welcome-agent-option-ptc'));
    final x = tester.getCenter(indicator).dx;
    final nextX = tester.getCenter(target).dx;
    await tester.tap(target);
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.getCenter(indicator).dx, x);
    acknowledgement.complete();
    await tester.idle();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(indicator, findsOneWidget);
    expect(
      tester.getCenter(indicator).dx,
      allOf(greaterThan(x), lessThan(nextX)),
    );
    await tester.pumpAndSettle();
    expect(tester.getCenter(indicator).dx, closeTo(nextX, .01));
    await tester.pumpWidget(const SizedBox.shrink());
    selected.dispose();
    controller.dispose();
  });
}
