import 'package:dsh_native_chat/src/model/composer_model.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:dsh_native_chat/src/ui/composer_surface.dart';
import 'package:dsh_native_chat/src/ui/model_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _efforts = [
  ComposerModelEffort('low', '低'),
  ComposerModelEffort('medium', '中'),
  ComposerModelEffort('high', '高'),
  ComposerModelEffort('max', '极高'),
];

/// Two providers, like the engine's grouped catalog.
class _GroupedFixture extends FixtureTransport {
  @override
  List<ComposerModel> get models => const [
    ComposerModel(
      'a-pro',
      'Alpha Pro',
      'd',
      group: 'Alpha',
      efforts: _efforts,
      defaultEffort: 'medium',
    ),
    ComposerModel('a-mini', 'Alpha Mini', 'd', group: 'Alpha'),
    ComposerModel('b-one', 'Beta One', 'd', group: 'Beta', efforts: _efforts),
  ];
}

/// Haptic types the platform received, in order.
List<String> _recordHaptics(WidgetTester tester) {
  final calls = <String>[];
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
  return calls;
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<ChatController> _open(WidgetTester tester, {String? draft}) async {
  final controller = ChatController(_GroupedFixture());
  controller.selectModel('b-one');
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: ChatShell(controller: controller),
    ),
  );
  await _frames(tester);
  if (draft != null) {
    await tester.enterText(find.byKey(const ValueKey('composer-input')), draft);
    await _frames(tester);
  }
  await tester.tap(find.byKey(const ValueKey('composer-model')));
  await _frames(tester);
  return controller;
}

void main() {
  testWidgets('models are grouped by provider; the chosen group is open', (
    tester,
  ) async {
    final controller = await _open(tester);
    expect(find.byKey(const ValueKey('model-group-Alpha')), findsOneWidget);
    expect(find.byKey(const ValueKey('model-group-Beta')), findsOneWidget);
    // Beta holds the current model, so only its models show.
    expect(find.byKey(const ValueKey('model-option-b-one')), findsOneWidget);
    expect(find.byKey(const ValueKey('model-option-a-pro')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('model-group-Alpha')));
    await _frames(tester);
    expect(find.byKey(const ValueKey('model-option-a-pro')), findsOneWidget);
    expect(find.byKey(const ValueKey('model-option-a-mini')), findsOneWidget);
    // Alpha's rows come after Alpha's header and before Beta's.
    final alpha = tester.getTopLeft(
      find.byKey(const ValueKey('model-group-Alpha')),
    );
    final beta = tester.getTopLeft(
      find.byKey(const ValueKey('model-group-Beta')),
    );
    final row = tester.getTopLeft(
      find.byKey(const ValueKey('model-option-a-pro')),
    );
    expect(row.dy, greaterThan(alpha.dy));
    expect(row.dy, lessThan(beta.dy));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('a model without efforts is chosen without an effort sheet', (
    tester,
  ) async {
    final controller = await _open(tester);
    await tester.tap(find.byKey(const ValueKey('model-group-Alpha')));
    await _frames(tester);
    await tester.tap(find.byKey(const ValueKey('model-option-a-mini')));
    await _frames(tester);
    expect(controller.selectedModelId, 'a-mini');
    expect(find.byKey(const ValueKey('effort-sheet')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('the effort slider starts at the engine default and commits', (
    tester,
  ) async {
    final controller = await _open(tester);
    await tester.tap(find.byKey(const ValueKey('model-group-Alpha')));
    await _frames(tester);
    await tester.tap(find.byKey(const ValueKey('model-option-a-pro')));
    await _frames(tester);
    expect(controller.selectedModelId, 'a-pro');
    expect(find.byKey(const ValueKey('effort-sheet')), findsOneWidget);
    // Nothing chosen yet: the slider sits on the engine default.
    expect(controller.selectedReasoningEffort, isNull);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('effort-current'))).data,
      '中',
    );
    expect(find.text('引擎默认'), findsOneWidget);
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('effort-slider')),
    );
    expect(slider.value, 1);
    expect(slider.divisions, 3);

    // Dragging to the far right picks the strongest level.
    await tester.drag(
      find.byKey(const ValueKey('effort-slider')),
      const Offset(600, 0),
    );
    await _frames(tester);
    expect(controller.selectedReasoningEffort, 'max');
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('effort-current'))).data,
      '极高',
    );
    expect(find.text('引擎默认'), findsNothing);
    // The filled part of the track takes the level's colour.
    final theme = tester
        .widget<SliderTheme>(
          find
              .ancestor(
                of: find.byKey(const ValueKey('effort-slider')),
                matching: find.byType(SliderTheme),
              )
              .first,
        )
        .data;
    final palette = DshPalette.of(
      tester.element(find.byKey(const ValueKey('effort-slider'))),
    );
    expect(
      theme.activeTrackColor,
      effortColor(palette, controller.models.first, 'max'),
    );

    // Tapping the left end of the track jumps to the lightest level.
    final track = tester.getRect(find.byKey(const ValueKey('effort-slider')));
    await tester.tapAt(Offset(track.left + 26, track.center.dy));
    await _frames(tester);
    expect(controller.selectedReasoningEffort, 'low');
    expect(controller.selectedModelId, 'a-pro');
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('the effort card floats just above the composer', (tester) async {
    // A tall draft lifts the composer, and the card must follow it.
    final controller = await _open(tester, draft: '一\n二\n三\n四\n五');
    await tester.tap(find.byKey(const ValueKey('model-option-b-one')));
    await _frames(tester);
    final card = tester.getRect(find.byKey(const ValueKey('effort-sheet')));
    // Sits right on top of the composer's glass, the way the composer's
    // own popovers do.
    final composer = tester.getRect(find.byType(ComposerSurface).first);
    expect(card.bottom, lessThanOrEqualTo(composer.top));
    expect(composer.top - card.bottom, lessThan(30));
    // No title bar or confirm button: just the model, its level and the track.
    expect(find.text('推理强度'), findsNothing);
    expect(find.text('完成'), findsNothing);

    // The model line leads back to the model list.
    await tester.tap(find.byKey(const ValueKey('effort-models')));
    await _frames(tester);
    expect(find.byKey(const ValueKey('effort-sheet')), findsNothing);
    expect(find.text('选择模型'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('each level has its own colour, lightest to strongest', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(theme: DshTheme.light(), home: const SizedBox()),
    );
    final palette = DshPalette.of(tester.element(find.byType(SizedBox)));
    const model = ComposerModel('m', 'm', 'd', efforts: _efforts);
    final colors = [
      for (final e in _efforts) effortColor(palette, model, e.id),
    ];
    expect(colors.toSet(), hasLength(_efforts.length));
    expect(colors.first, palette.good);
    expect(colors.last, palette.warn);
    expect(effortHint(model, 'low'), contains('最快'));
    expect(effortHint(model, 'max'), contains('最充分'));
    expect(effortHint(model, 'medium'), contains('均衡'));
    expect(effortHint(model, 'high'), contains('更深入'));
  });

  testWidgets(
    'a tick per model pick and per level crossed, none for browsing',
    (tester) async {
      final haptics = _recordHaptics(tester);
      final controller = await _open(tester);
      expect(haptics, isEmpty);

      // Opening a provider group is browsing, not an outcome: no tick.
      await tester.tap(find.byKey(const ValueKey('model-group-Alpha')));
      await _frames(tester);
      expect(haptics, isEmpty);

      await tester.tap(find.byKey(const ValueKey('model-option-a-pro')));
      await _frames(tester);
      expect(haptics, ['selectionClick']);
      haptics.clear();

      // From the default 中 to 极高 crosses two levels: two ticks, however many
      // drag updates the slider reports on the way.
      final slider = find.byKey(const ValueKey('effort-slider'));
      final gesture = await tester.startGesture(tester.getCenter(slider));
      for (var i = 0; i < 30; i++) {
        await gesture.moveBy(const Offset(12, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await _frames(tester);
      expect(controller.selectedReasoningEffort, 'max');
      expect(haptics, ['selectionClick', 'selectionClick']);

      // Re-landing on the level already shown is silent.
      final track = tester.getRect(slider);
      await tester.tapAt(Offset(track.right - 26, track.center.dy));
      await _frames(tester);
      expect(haptics, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets('with reduced motion the effort card appears at once', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final controller = await _open(tester);
    await tester.tap(find.byKey(const ValueKey('model-option-b-one')));
    await tester.pump();
    await tester.pump();
    // Appears at once — and, importantly, with no Opacity layer above it: that
    // layer would break the glass panel's BackdropFilter for the whole
    // transition (translucent fill that snaps to blurred on the last frame).
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('effort-sheet')),
        matching: find.byType(Opacity),
      ),
      findsNothing,
    );
    final scale = tester.widget<Transform>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('effort-sheet')),
            matching: find.byType(Transform),
          )
          .first,
    );
    expect(scale.transform.getMaxScaleOnAxis(), closeTo(1, .001));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}
