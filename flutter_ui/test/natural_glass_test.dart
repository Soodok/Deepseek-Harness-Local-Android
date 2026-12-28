import 'dart:ui' show ImageFilter;

import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_native_chat/main.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/glass_panel.dart';
import 'package:dsh_native_chat/src/ui/composer_surface.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return (x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05));
}

class _GlassProbe extends StatefulWidget {
  const _GlassProbe();
  @override
  State<_GlassProbe> createState() => _GlassProbeState();
}

class _GlassProbeState extends State<_GlassProbe> {
  final text = TextEditingController();
  final scroll = ScrollController();
  @override
  void dispose() {
    text.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 160,
    child: ListView(
      controller: scroll,
      children: [
        TextField(controller: text),
        const SizedBox(height: 800),
      ],
    ),
  );
}

void main() {
  testWidgets('shared disabled send icon stays visible in every palette', (
    tester,
  ) async {
    for (final mood in DshMood.values) {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            themeAnimationDuration: Duration.zero,
            theme: brightness == Brightness.light
                ? DshTheme.light(mood: mood)
                : DshTheme.dark(mood: mood),
            home: const Scaffold(
              body: ComposerSendButton(
                buttonKey: ValueKey('contrast-send'),
                tooltip: '发送',
                onPressed: null,
              ),
            ),
          ),
        );
        await tester.pump();
        final button = tester.widget<IconButton>(
          find.byKey(const ValueKey('contrast-send')),
        );
        final fg = button.style!.foregroundColor!.resolve({
          WidgetState.disabled,
        })!;
        final bg = button.style!.backgroundColor!.resolve({
          WidgetState.disabled,
        })!;
        expect(
          contrast(fg, bg),
          greaterThanOrEqualTo(3),
          reason: '$mood $brightness disabled send',
        );
      }
    }
  });

  testWidgets(
    'accessibility changes preserve editable and scrollable glass children',
    (tester) async {
      Widget app(bool calm) => MaterialApp(
        theme: DshTheme.light(),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: calm, highContrast: calm),
          child: const Scaffold(body: GlassPanel(child: _GlassProbe())),
        ),
      );
      await tester.pumpWidget(app(false));
      await tester.pump();
      final state = tester.state<_GlassProbeState>(find.byType(_GlassProbe));
      state.text.text = 'KEEP DRAFT';
      state.scroll.jumpTo(120);
      await tester.pump();
      await tester.pumpWidget(app(true));
      await tester.pump();
      expect(tester.state(find.byType(_GlassProbe)), same(state));
      expect(state.text.text, 'KEEP DRAFT');
      expect(state.scroll.offset, 120);
      await tester.pumpWidget(app(false));
      await tester.pump();
      expect(tester.state(find.byType(_GlassProbe)), same(state));
    },
  );

  testWidgets(
    'palette menu repaints all moods while preserving the shell and draft',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 860);
      addTearDown(tester.view.reset);
      Future<void> frame() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
      }

      // 自然配色只剩「设置 · 个性化主题」一个入口：抽屉里那个下拉选择器已经
      // 拆除，用例因此每次都要真的走进设置页选一次配色，再回到对话页检查
      // 对话本身有没有重绘、草稿有没有留下。
      Future<void> openAppearance() async {
        await tester.tap(find.byTooltip('打开会话抽屉'));
        await frame();
        await tester.tap(find.byKey(const ValueKey('account-menu')));
        await frame();
        await tester.tap(find.text('设置'));
        await frame();
        final entry = find.byKey(
          const ValueKey('settings-destination-appearance'),
        );
        await tester.ensureVisible(entry);
        await frame();
        await tester.tap(entry);
        await frame();
      }

      Future<void> pickMood(DshMood mood) async {
        final card = find.byKey(ValueKey('settings-mood-' + mood.name));
        // The personalization page grew a display-size section, so the mood
        // grid can sit below the lazily built viewport on a small test screen.
        await tester.scrollUntilVisible(
          card,
          240,
          scrollable: find
              .descendant(
                of: find.byType(ListView).last,
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await frame();
        await tester.tap(card);
        await frame();
      }

      Future<void> backToChat() async {
        await tester.pageBack();
        await frame();
        final back = find.byKey(const ValueKey('settings-back'));
        await tester.ensureVisible(back);
        await frame();
        await tester.tap(back);
        await frame();
      }

      await tester.pumpWidget(const DshApp(preview: true));
      await frame();
      final shell = tester.state(find.byType(ChatShell));
      await tester.enterText(
        find.byKey(const ValueKey('composer-input')),
        '保留我的草稿',
      );
      for (final mood in DshMood.values) {
        await openAppearance();
        await pickMood(mood);
        await backToChat();
        expect(
          DshPalette.of(
            tester.element(find.byKey(const ValueKey('floating-header'))),
          ).paper,
          DshPalette.colorsFor(mood, Brightness.dark).paper,
        );
        expect(tester.state(find.byType(ChatShell)), same(shell));
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('composer-input')))
              .controller!
              .text,
          '保留我的草稿',
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'every mood has distinct light and dark surfaces with readable text',
    () {
      for (final brightness in Brightness.values) {
        final papers = <Color>{};
        for (final mood in DshMood.values) {
          final theme = brightness == Brightness.light
              ? DshTheme.light(mood: mood)
              : DshTheme.dark(mood: mood);
          final c = theme.extension<DshColorTheme>()!.colors;
          papers.add(c.paper);
          expect(theme.scaffoldBackgroundColor, c.paper);
          for (final surface in [
            c.paper,
            c.surface,
            c.surfaceRaised,
            c.userWash,
          ]) {
            expect(
              contrast(c.ink, surface),
              greaterThanOrEqualTo(7),
              reason: '$mood $brightness ink',
            );
            expect(
              contrast(c.inkFaint, surface),
              greaterThanOrEqualTo(4.5),
              reason: '$mood $brightness secondary',
            );
          }
        }
        // 「跟随壁纸」在没有壁纸色时就是默认配色，其余每套底色都各不相同。
        expect(papers.length, DshMood.values.length - 1);
      }
    },
  );
  testWidgets('glass uses a real backdrop blur and a solid fallback', (
    tester,
  ) async {
    Widget app(bool calm) => MaterialApp(
      theme: DshTheme.light(mood: DshMood.sand),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: calm, highContrast: calm),
        child: const Scaffold(body: GlassPanel(child: Text('readable glass'))),
      ),
    );
    await tester.pumpWidget(app(false));
    await tester.pump();
    final blur = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
    expect(blur.enabled, isTrue);
    expect(blur.filter, isA<ImageFilter>());
    // The calm fallback keeps the same subtree so editors and scroll offsets
    // survive; only the blur is switched off.
    await tester.pumpWidget(app(true));
    await tester.pump();
    expect(find.text('readable glass'), findsOneWidget);
    expect(
      tester.widget<BackdropFilter>(find.byType(BackdropFilter)).enabled,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('glass keeps its continuous outline in high contrast', (
    tester,
  ) async {
    Widget app({required bool highContrast}) => MaterialApp(
      theme: DshTheme.dark(),
      home: MediaQuery(
        data: MediaQueryData(highContrast: highContrast),
        child: const Scaffold(
          body: GlassPanel(radius: 26, child: Text('glass content')),
        ),
      ),
    );

    await tester.pumpWidget(app(highContrast: false));
    final clip = find.byType(ClipRSuperellipse);
    expect(
      tester.widget<ClipRSuperellipse>(clip).borderRadius,
      const BorderRadius.all(Radius.circular(26)),
    );
    final clipElement = tester.element(clip);
    await tester.pumpWidget(app(highContrast: true));
    expect(tester.element(clip), same(clipElement));
    expect(
      tester.widget<BackdropFilter>(find.byType(BackdropFilter)).enabled,
      isFalse,
    );
    final fill = tester.widget<ColoredBox>(
      find.descendant(of: clip, matching: find.byType(ColoredBox)),
    );
    expect(fill.color.a, 1);
  });

  testWidgets('reduced motion alone still gets an opaque glass fill', (
    tester,
  ) async {
    // Without blur, a see-through fill lets the text behind ghost through
    // the panel's own rows (seen on the emulator at 97 %).
    Widget app({required bool calm, required bool dark}) => MaterialApp(
      theme: dark ? DshTheme.dark() : DshTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: calm),
        child: const Scaffold(body: GlassPanel(child: Text('panel rows'))),
      ),
    );
    Color fill() => tester
        .widget<ColoredBox>(
          find.descendant(
            of: find.byType(BackdropFilter),
            matching: find.byType(ColoredBox),
          ),
        )
        .color;
    for (final dark in [false, true]) {
      await tester.pumpWidget(app(calm: true, dark: dark));
      await tester.pumpAndSettle();
      expect(fill().a, 1, reason: dark ? 'dark' : 'light');
      // Negative control: with blur on, the fill is see-through by design.
      await tester.pumpWidget(app(calm: false, dark: dark));
      await tester.pumpAndSettle();
      expect(fill().a, lessThan(1), reason: dark ? 'dark' : 'light');
    }
  });
}
