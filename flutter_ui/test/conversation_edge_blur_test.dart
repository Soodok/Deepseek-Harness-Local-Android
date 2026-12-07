import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:dsh_native_chat/src/ui/conversation_edge_blur.dart';
import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/state/chat_state.dart';
import 'package:dsh_native_chat/src/model/tool_content.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:dsh_native_chat/src/ui/conversation_flow.dart';
import 'package:dsh_native_chat/src/ui/message_list.dart';
import 'package:dsh_native_chat/src/ui/subagent_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Finder _edgeViewport() => find.byType(ConversationEdgeBlur);

bool _blurs(WidgetTester tester, String edge) => tester
    .widgetList<BackdropFilter>(
      find.descendant(
        of: find.byKey(ValueKey('conversation-edge-$edge')),
        matching: find.byType(BackdropFilter),
      ),
    )
    .any((filter) => filter.enabled);

class _PreviewController extends ChatController {
  _PreviewController() : super(FixtureTransport());

  @override
  ChatState get state => ChatState.empty().copyWith(
    status: ChatStatus.ready,
    messages: [
      const ChatMessage(
        id: 'prompt',
        role: ChatRole.user,
        text: 'How do the new conversation edges work?',
      ),
      for (var i = 0; i < 12; i++)
        ChatMessage(
          id: 'reply-$i',
          role: ChatRole.assistant,
          text:
              'Keep the conversation in focus.\n\n'
              'Messages soften gently near the floating controls. '
              'Scroll to the beginning or the end to read every line clearly.\n\n'
              'The input stays sharp and your draft stays here.',
        ),
    ],
  );
}

class _Stripes extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    for (var x = 0.0; x < size.width; x += 12) {
      canvas.drawRect(
        Rect.fromLTWH(x, 0, 12, size.height),
        Paint()..color = (x ~/ 12).isEven ? Colors.black : Colors.white,
      );
    }
  }

  @override
  bool shouldRepaint(_Stripes oldDelegate) => false;
}

Widget _harness({
  required ScrollController scroll,
  required TextEditingController draft,
  required FocusNode focus,
  required VoidCallback onTap,
  MediaQueryData media = const MediaQueryData(),
  Key? captureKey,
  EdgeInsets contentInsets = EdgeInsets.zero,
  bool effectEnabled = true,
  Color? solid,
}) {
  Widget list = ListView.builder(
    controller: scroll,
    padding: EdgeInsets.zero,
    itemExtent: 48,
    itemCount: 40,
    itemBuilder: (_, index) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Semantics(
        label: 'row $index',
        child: solid == null
            ? CustomPaint(painter: _Stripes())
            : ColoredBox(color: solid),
      ),
    ),
  );
  if (effectEnabled) {
    list = ConversationEdgeBlur(contentInsets: contentInsets, child: list);
  }
  return MaterialApp(
    theme: media.platformBrightness == Brightness.dark
        ? DshTheme.dark()
        : DshTheme.light(),
    home: MediaQuery(
      data: media,
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        body: Column(
          children: [
            SizedBox(
              width: 320,
              height: 240,
              child: RepaintBoundary(key: captureKey, child: list),
            ),
            TextField(controller: draft, focusNode: focus),
          ],
        ),
      ),
    ),
  );
}

Future<Uint8List> _pixels(WidgetTester tester, Key key) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return data!.buffer.asUint8List();
  }))!;
}

void main() {
  testWidgets('edge blur does not tint a solid background in dark mode', (
    tester,
  ) async {
    const capture = ValueKey('solid-edge-capture');
    final scroll = ScrollController(initialScrollOffset: 480);
    final draft = TextEditingController();
    final focus = FocusNode();
    Widget build(bool enabled) => _harness(
      scroll: scroll,
      draft: draft,
      focus: focus,
      onTap: () {},
      captureKey: capture,
      effectEnabled: enabled,
      media: const MediaQueryData(platformBrightness: Brightness.dark),
      solid: const Color(0xff526486),
    );
    await tester.pumpWidget(build(true));
    await tester.pump();
    expect(_blurs(tester, 'top'), isTrue);
    expect(_blurs(tester, 'bottom'), isTrue);
    final blurred = await _pixels(tester, capture);
    await tester.pumpWidget(build(false));
    await tester.pump();
    final sharp = await _pixels(tester, capture);
    for (final y in [8, 40, 120, 200, 232]) {
      final offset = (y * 320 + 160) * 4;
      for (var c = 0; c < 4; c++) {
        expect(blurred[offset + c], closeTo(sharp[offset + c], 1));
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    scroll.dispose();
    draft.dispose();
    focus.dispose();
  });

  testWidgets(
    'composer footprint stays softened through its side and bottom gaps',
    (tester) async {
      const capture = ValueKey('composer-footprint-capture');
      const insets = EdgeInsets.only(top: 44, bottom: 120);
      final scroll = ScrollController(initialScrollOffset: 480);
      final draft = TextEditingController();
      final focus = FocusNode();
      Future<Uint8List> captureMode(bool calm) async {
        await tester.pumpWidget(
          _harness(
            scroll: scroll,
            draft: draft,
            focus: focus,
            onTap: () {},
            media: MediaQueryData(highContrast: calm),
            captureKey: capture,
            contentInsets: insets,
          ),
        );
        await tester.pump();
        return _pixels(tester, capture);
      }

      final normal = await captureMode(false);
      final calm = await captureMode(true);
      int difference(int x, int y) =>
          (normal[(y * 320 + x) * 4] - calm[(y * 320 + x) * 4]).abs();
      // At H=240 the measured composer footprint starts at y=120. Its 8dp
      // top padding precedes the glass; side gutters and the bottom 12dp are
      // transparent. The old band stops at y=136, leaving these exposed.
      for (final point in [
        const Offset(10, 144),
        const Offset(10, 180),
        const Offset(10, 234),
      ]) {
        expect(
          difference(point.dx.toInt(), point.dy.toInt()),
          greaterThan(8),
          reason: 'composer gap at $point must not expose sharp transcript',
        );
      }
      for (final y in [144, 180, 234]) {
        final values = [
          for (var x = 28; x <= 44; x++) normal[(y * 320 + x) * 4],
        ];
        final lo = values.reduce(math.min);
        final hi = values.reduce(math.max);
        final ramp = values
            .where((v) => v > lo + (hi - lo) * .2 && v < hi - (hi - lo) * .2)
            .length;
        expect(
          ramp,
          greaterThanOrEqualTo(2),
          reason: 'gap at y=$y must blur, not just tint',
        );
      }
      await tester.pumpWidget(const SizedBox());
      scroll.dispose();
      draft.dispose();
      focus.dispose();
    },
  );

  testWidgets('top panel side gaps are softened inside its full footprint', (
    tester,
  ) async {
    const capture = ValueKey('header-footprint-capture');
    const insets = EdgeInsets.only(top: 76);
    final scroll = ScrollController(initialScrollOffset: 480);
    final draft = TextEditingController();
    final focus = FocusNode();
    Future<Uint8List> render({bool calm = false}) async {
      await tester.pumpWidget(
        _harness(
          scroll: scroll,
          draft: draft,
          focus: focus,
          onTap: () {},
          media: MediaQueryData(highContrast: calm),
          contentInsets: insets,
          captureKey: capture,
        ),
      );
      await tester.pump();
      return _pixels(tester, capture);
    }

    final normal = await render();
    final sharp = await render(calm: true);
    int red(Uint8List capture, int x, int y) => capture[(320 * y + x) * 4];
    for (final y in [8, 38, 68, 83]) {
      expect((red(normal, 10, y) - red(sharp, 10, y)).abs(), greaterThan(8));
      final strip = [for (var x = 28; x <= 44; x++) red(normal, x, y)];
      final low = strip.reduce(math.min);
      final range = strip.reduce(math.max) - low;
      expect(
        strip
            .where(
              (value) => value > low + .2 * range && value < low + .8 * range,
            )
            .length,
        greaterThanOrEqualTo(2),
        reason: 'header side gap at y=$y needs actual blur',
      );
    }
    for (var y = 76; y < 124; y++) {
      expect(
        (red(normal, 34, y) - red(normal, 34, y + 1)).abs(),
        lessThanOrEqualTo(20),
        reason: 'top feather has a hard transition at y=$y',
      );
    }
    expect(red(normal, 34, 125), red(sharp, 34, 125));
    await tester.pumpWidget(const SizedBox());
    scroll.dispose();
    draft.dispose();
    focus.dispose();
  });

  testWidgets('visible chrome gaps feather continuously into sharp body', (
    tester,
  ) async {
    const capture = ValueKey('visible-gap-capture');
    const insets = EdgeInsets.only(top: 44, bottom: 44);
    final scroll = ScrollController(initialScrollOffset: 480);
    final draft = TextEditingController();
    final focus = FocusNode();
    Future<void> pump(bool calm) async {
      await tester.pumpWidget(
        _harness(
          scroll: scroll,
          draft: draft,
          focus: focus,
          onTap: () {},
          media: MediaQueryData(highContrast: calm),
          captureKey: capture,
          contentInsets: insets,
        ),
      );
      await tester.pump();
    }

    await pump(false);
    final blurred = await _pixels(tester, capture);
    await pump(true);
    final sharp = await _pixels(tester, capture);
    await tester.pumpWidget(
      _harness(
        scroll: scroll,
        draft: draft,
        focus: focus,
        onTap: () {},
        captureKey: capture,
        contentInsets: insets,
        effectEnabled: false,
      ),
    );
    await tester.pump();
    final disabled = await _pixels(tester, capture);
    int red(Uint8List pixels, int x, int y) => pixels[(y * 320 + x) * 4];
    // Each band includes 28dp of chrome and 64dp of transition.
    expect(ConversationEdgeBlur.topExtent, 64);
    expect(ConversationEdgeBlur.bottomExtent, 64);
    int effect(int y) => (red(blurred, 34, y) - red(sharp, 34, y)).abs();
    final top = [
      for (final y in [32, 38, 44, 50, 56, 62, 68, 74]) effect(y),
    ];
    final bottom = [
      for (final y in [207, 201, 195, 189, 183, 177, 171, 165]) effect(y),
    ];
    expect(
      top.reduce(math.max),
      greaterThan(0),
      reason: 'the top visible gap must be feathered',
    );
    expect(
      bottom.reduce(math.max),
      greaterThan(0),
      reason: 'the composer gap must be feathered',
    );
    for (final samples in [top, bottom]) {
      final peak = samples.reduce(math.max);
      expect(
        samples.where((value) => value > peak / 4).length,
        greaterThanOrEqualTo(6),
        reason: 'the fade must span most of the band, not one or two rows',
      );
      for (var i = 1; i < samples.length; i++) {
        expect(samples[i], lessThanOrEqualTo(samples[i - 1]));
      }
    }
    expect(effect(91), lessThanOrEqualTo(8), reason: 'top band ends calm');
    expect(effect(148), lessThanOrEqualTo(8), reason: 'bottom band ends calm');
    for (var y = 28; y < 212; y++) {
      expect(
        (effect(y + 1) - effect(y)).abs(),
        lessThanOrEqualTo(20),
        reason: 'visible blur step at y=$y',
      );
    }
    // The rows between the bands are untouched: identical to the calm capture.
    for (var y = 92; y < 148; y++) {
      for (var x = 0; x < 320; x++) {
        for (var c = 0; c < 4; c++) {
          expect(
            blurred[(y * 320 + x) * 4 + c],
            sharp[(y * 320 + x) * 4 + c],
            reason: 'band-outside pixel changed at x=$x y=$y channel=$c',
          );
        }
      }
    }
    // Disabling the filters must remove the difference.
    expect(
      blurred,
      isNot(equals(disabled)),
      reason: 'the rendered edge must differ from the disabled A/B',
    );
    draft.dispose();
    focus.dispose();
  });

  testWidgets(
    'real shell keeps draft and viewport when accessibility changes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final controller = _PreviewController();
      const capture = ValueKey('shell-edge-capture');
      Future<void> pump({bool calm = false, bool dark = false}) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? DshTheme.dark() : DshTheme.light(),
            themeAnimationDuration: Duration.zero,
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: calm),
              child: RepaintBoundary(
                key: capture,
                child: ChatShell(controller: controller),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          Theme.of(tester.element(find.byType(ChatShell))).brightness,
          dark ? Brightness.dark : Brightness.light,
        );
      }

      await pump();
      final measuredInset = tester
          .widget<ConversationEdgeBlur>(_edgeViewport())
          .contentInsets
          .bottom;
      final measuredComposer = tester
          .getSize(find.byKey(const ValueKey('floating-composer-extent')))
          .height;
      expect(measuredInset, closeTo(measuredComposer, .5));
      expect(measuredInset, greaterThan(16));
      final list = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      final state = tester.state<ScrollableState>(list);
      state.position.jumpTo(480);
      await tester.pump();
      final filters = find.descendant(
        of: _edgeViewport(),
        matching: find.byWidgetPredicate(
          (w) => w is BackdropFilter && w.enabled,
        ),
      );
      // 上下边缘各一组羽化层，层数由 _Edge 的 _sigmas 长度决定。
      // 这里断言的是「两侧都在羽化、且是多层叠加」，而不是死盯某个具体数字：
      // 层数是纯实现参数（2026-12-05 性能收尾把每组从 4 层减到 3 层、
      // 首屏 6 层、滚动 8 层降到 6 层），写成固定值会逼着以后每次调整都改测试，
      // 也掩盖不了「只剩一层」这种真实退化。
      expect(tester.widgetList(filters).length, greaterThanOrEqualTo(4));
      expect(tester.widgetList(filters).length.isEven, isTrue);
      if (const bool.fromEnvironment('EDGE_BLUR_SCREENSHOTS')) {
        for (final dark in [false, true]) {
          await pump(dark: dark);
          await tester.runAsync(() async {
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(capture),
            );
            final image = await boundary.toImage(pixelRatio: 2);
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            final theme = dark ? 'dark' : 'light';
            final target = File(
              '../docs/reports/assets/2026-11-18-edge-blur-shell-$theme.png',
            );
            await target.parent.create(recursive: true);
            await target.writeAsBytes(png!.buffer.asUint8List());
            image.dispose();
          });
        }
      }
      await tester.enterText(
        find.byKey(const ValueKey('composer-input')),
        'unsent draft',
      );
      await tester.pump();
      final input = tester.widget<TextField>(
        find.byKey(const ValueKey('composer-input')),
      );
      final before = state.position.pixels;
      await pump(calm: true);
      expect(tester.state<ScrollableState>(list), same(state));
      expect(state.position.pixels, before);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('composer-input')))
            .controller,
        same(input.controller),
      );
      expect(input.controller!.text, 'unsent draft');
      expect(_blurs(tester, 'top'), isFalse);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  testWidgets('main transcript uses the shared edge viewport', (tester) async {
    final controller = ChatController(FixtureTransport());
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: ChatShell(controller: controller),
      ),
    );
    await tester.pump();
    expect(
      find.descendant(of: find.byType(MessageList), matching: _edgeViewport()),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _edgeViewport(), matching: find.byType(ListView)),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('child transcript uses the same edge viewport', (tester) async {
    final service = FixtureTransport();
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: SubagentChatPage(
          agent: const AgentTask(
            id: 'edge-fixture',
            name: '局部预览',
            task: '边缘过渡',
            status: AgentState.completed,
          ),
          service: service,
        ),
      ),
    );
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(ConversationFlow),
        matching: _edgeViewport(),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _edgeViewport(), matching: find.byType(ListView)),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    await service.close();
  });

  testWidgets('latest prompt is painted above the transcript edge blur', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const capture = ValueKey('latest-prompt-capture');
    final controller = _PreviewController();

    Future<Uint8List> render({required bool calm}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(highContrast: calm),
            child: child!,
          ),
          home: RepaintBoundary(
            key: capture,
            child: ChatShell(controller: controller),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      return _pixels(tester, capture);
    }

    await render(calm: false);
    final list = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const ValueKey('conversation-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    list.position.jumpTo(1);
    await tester.pump();
    await tester.pump();

    final prompt = find.byKey(const ValueKey('conversation-scroll-bottom'));
    expect(prompt, findsOneWidget);
    expect(
      find.ancestor(of: prompt, matching: _edgeViewport()),
      findsNothing,
      reason: 'the floating prompt must not be a backdrop-filter descendant',
    );
    // The prompt rises in when it appears; compare its settled pixels.
    await tester.pump(const Duration(milliseconds: 300));
    final normal = await _pixels(tester, capture);

    await render(calm: true);
    final calm = await _pixels(tester, capture);
    final label = tester.getRect(find.text('回到底部'));
    final captureRect = tester.getRect(find.byKey(capture));
    for (var y = label.top.floor(); y < label.bottom.ceil(); y++) {
      for (var x = label.left.floor(); x < label.right.ceil(); x++) {
        final localX = x - captureRect.left.floor();
        final localY = y - captureRect.top.floor();
        final index = (localY * 390 + localX) * 4;
        expect(
          normal.sublist(index, index + 4),
          calm.sublist(index, index + 4),
          reason: 'latest prompt text pixel changed under the edge effect',
        );
      }
    }

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets(
    'edge decorations allow taps and drags and release first/last text',
    (tester) async {
      final scroll = ScrollController();
      final draft = TextEditingController();
      final focus = FocusNode();
      var taps = 0;
      await tester.pumpWidget(
        _harness(
          scroll: scroll,
          draft: draft,
          focus: focus,
          onTap: () => taps++,
        ),
      );
      await tester.pump();
      expect(_blurs(tester, 'top'), isFalse);
      expect(_blurs(tester, 'bottom'), isTrue);
      scroll.jumpTo(480);
      await tester.pump();
      expect(_blurs(tester, 'top'), isTrue);
      final bounds = tester.getRect(_edgeViewport());
      await tester.tapAt(bounds.topCenter + const Offset(0, 4));
      await tester.tapAt(bounds.bottomCenter - const Offset(0, 4));
      expect(taps, 2);
      await tester.dragFrom(
        bounds.topCenter + const Offset(0, 12),
        const Offset(0, -80),
      );
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(480));
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      expect(_blurs(tester, 'bottom'), isFalse);
      scroll.jumpTo(0);
      await tester.pump();
      expect(_blurs(tester, 'top'), isFalse);
      await tester.pumpWidget(const SizedBox());
      scroll.dispose();
      draft.dispose();
      focus.dispose();
    },
  );

  testWidgets('calm modes keep the same scroll state draft and focus', (
    tester,
  ) async {
    final scroll = ScrollController(initialScrollOffset: 480);
    final draft = TextEditingController(text: '未发送的草稿');
    final focus = FocusNode();
    Future<void> pump(MediaQueryData media) async {
      await tester.pumpWidget(
        _harness(
          scroll: scroll,
          draft: draft,
          focus: focus,
          media: media,
          onTap: () {},
        ),
      );
      await tester.pump();
    }

    await pump(const MediaQueryData());
    focus.requestFocus();
    await tester.pump();
    final finder = find.descendant(
      of: _edgeViewport(),
      matching: find.byType(Scrollable),
    );
    final state = tester.state<ScrollableState>(finder);
    for (final media in [
      const MediaQueryData(highContrast: true),
      const MediaQueryData(disableAnimations: true),
      const MediaQueryData(accessibleNavigation: true),
      const MediaQueryData(),
    ]) {
      await pump(media);
      expect(tester.state<ScrollableState>(finder), same(state));
      expect(scroll.offset, 480);
      expect(draft.text, '未发送的草稿');
      expect(focus.hasFocus, isTrue);
      expect(
        _blurs(tester, 'top'),
        !media.highContrast &&
            !media.disableAnimations &&
            !media.accessibleNavigation,
      );
      expect(finder, findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
    scroll.dispose();
    draft.dispose();
    focus.dispose();
  });

  testWidgets('rendered edge softens a solid stripe while center stays sharp', (
    tester,
  ) async {
    const capture = ValueKey('edge-pixel-capture');
    final scroll = ScrollController(initialScrollOffset: 480);
    final draft = TextEditingController();
    final focus = FocusNode();
    Future<void> pump(MediaQueryData media) async {
      await tester.pumpWidget(
        _harness(
          scroll: scroll,
          draft: draft,
          focus: focus,
          media: media,
          captureKey: capture,
          onTap: () {},
        ),
      );
      await tester.pump();
    }

    await pump(const MediaQueryData());
    final blurred = await _pixels(tester, capture);
    int grey(Uint8List pixels, int x, int y) => pixels[(y * 320 + x) * 4];

    /// How many pixels sit strictly between the darkest and the lightest value
    /// on a row crossing one black/white boundary. A colour veil only rescales
    /// both ends, so the step stays one pixel wide; a real blur smears it
    /// across several pixels. That is the signal separating frosted glass from
    /// a plain tint.
    int rampWidthOf(Uint8List pixels, int y) {
      final values = <int>[
        for (var x = 28; x <= 44; x++) pixels[(y * 320 + x) * 4],
      ];
      final lo = values.reduce((a, b) => a < b ? a : b);
      final hi = values.reduce((a, b) => a > b ? a : b);
      final span = hi - lo;
      if (span < 40) return 0;
      return values
          .where((v) => v > lo + span * .2 && v < hi - span * .2)
          .length;
    }

    // Compare the same stripe edge with its filters switched off.
    await pump(const MediaQueryData(highContrast: true));
    await tester.pump(const Duration(milliseconds: 32));
    final sharp = await _pixels(tester, capture);

    // Inside the visible gap the stripe edge is smeared over several pixels and
    // the smearing decays row by row toward the body. With the effect off every
    // sampled row is a clean one-pixel step, so this cannot pass on a tint.

    expect(rampWidthOf(sharp, 8), 0);
    expect(rampWidthOf(blurred, 8), greaterThanOrEqualTo(2));
    expect(rampWidthOf(blurred, 16), greaterThanOrEqualTo(2));
    expect(rampWidthOf(blurred, 28), greaterThanOrEqualTo(2));
    expect(rampWidthOf(blurred, 70), 0);
    // Deep inside the body nothing is smeared: identical pixels either way.
    for (var x = 28; x <= 44; x++) {
      expect(grey(blurred, x, 100), grey(sharp, x, 100));
    }

    if (const bool.fromEnvironment('EDGE_BLUR_SCREENSHOTS')) {
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(capture),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        final target = File(
          '../docs/reports/assets/2026-11-18-edge-blur-render.png',
        );
        await target.parent.create(recursive: true);
        await target.writeAsBytes(png!.buffer.asUint8List());
        image.dispose();
      });
    }
    await tester.pumpWidget(const SizedBox());
    scroll.dispose();
    draft.dispose();
    focus.dispose();
  });
}
