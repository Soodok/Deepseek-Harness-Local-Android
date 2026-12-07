import 'package:dsh_native_chat/src/bridge/host_bridge.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:dsh_native_chat/src/ui/header_popups.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _anchor = Rect.fromLTWH(12, 30, 376, 52);

List<HeaderCard> _catalog(List<HeaderPrompt> prompts) => headerCardCatalog(
  host: HostInfo.preview,
  prompts: prompts,
  canStartNew: true,
  canOpenWeb: true,
);

Future<BuildContext> _host(WidgetTester tester, {bool calm = false}) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  late BuildContext captured;
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(
          disableAnimations: calm,
          size: const Size(400, 900),
        ),
        child: Scaffold(
          body: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    ),
  );
  return captured;
}

/// Opens the editor on [layout] and records every layout it reports.
Future<List<HeaderLayout>> _editor(
  WidgetTester tester,
  HeaderLayout layout,
) async {
  final context = await _host(tester);
  final changes = <HeaderLayout>[];
  showHeaderCardEditor(
    context,
    layout: layout,
    catalog: _catalog,
    onChanged: changes.add,
  );
  await tester.pumpAndSettle();
  return changes;
}

Finder _key(String key) => find.byKey(ValueKey(key));

/// Brings an editor row into view: the editor list builds rows lazily, so
/// scroll to its top, then down until [finder] is built.
Future<void> _reveal(WidgetTester tester, Finder finder) async {
  final list = find
      .descendant(of: _key('header-editor'), matching: find.byType(Scrollable))
      .first;
  await tester.drag(list, const Offset(0, 3000));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(finder, 200, scrollable: list);
}

void main() {
  testWidgets('the list shows every card, then the editor entry', (
    tester,
  ) async {
    final context = await _host(tester);
    final cards = _catalog(const []).take(3).toList();
    final result = showHeaderCardList(context, cards: cards, anchor: _anchor);
    await tester.pumpAndSettle();
    for (final id in ['search', 'runtime', 'new']) {
      expect(_key('header-row-$id'), findsOneWidget);
    }
    expect(
      tester.getTopLeft(_key('header-edit')).dy,
      greaterThan(tester.getTopLeft(_key('header-row-new')).dy),
    );
    final top = tester.getTopLeft(_key('header-card-list')).dy;
    expect(top, closeTo(_anchor.bottom + 6, 1));
    await tester.tap(_key('header-row-runtime'));
    await tester.pumpAndSettle();
    expect(await result, 'runtime');
  });

  testWidgets('the editor row answers with the editor choice', (tester) async {
    final context = await _host(tester);
    final result = showHeaderCardList(
      context,
      cards: _catalog(const []).take(1).toList(),
      anchor: _anchor,
    );
    await tester.pumpAndSettle();
    await tester.tap(_key('header-edit'));
    await tester.pumpAndSettle();
    expect(await result, headerEditChoice);
  });

  testWidgets('tapping outside closes the list without a choice', (
    tester,
  ) async {
    final context = await _host(tester);
    final result = showHeaderCardList(
      context,
      cards: _catalog(const []).take(1).toList(),
      anchor: _anchor,
    );
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(200, 600));
    await tester.pumpAndSettle();
    expect(_key('header-card-list'), findsNothing);
    expect(await result, isNull);
  });

  testWidgets('reduced motion shows the list settled on the first frame', (
    tester,
  ) async {
    final context = await _host(tester, calm: true);
    showHeaderCardList(
      context,
      cards: _catalog(const []).take(1).toList(),
      anchor: _anchor,
    );
    await tester.pump();
    await tester.pump();
    final fade = tester.widget<FadeTransition>(
      find
          .ancestor(
            of: _key('header-card-list'),
            matching: find.byType(FadeTransition),
          )
          .first,
    );
    expect(fade.opacity.value, 1);
  });

  testWidgets('the editor adds a settings page card', (tester) async {
    final changes = await _editor(tester, HeaderLayout.defaults);
    final add = _key('header-edit-add-page:models');
    await _reveal(tester, add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(changes.last.ids, ['search', 'runtime', 'new', 'page:models']);
    await _reveal(tester, _key('header-edit-remove-page:models'));
    expect(_key('header-edit-remove-page:models'), findsOneWidget);
  });

  testWidgets('the editor removes cards but never the last one', (
    tester,
  ) async {
    final changes = await _editor(
      tester,
      const HeaderLayout(ids: ['search', 'runtime']),
    );
    await tester.tap(_key('header-edit-remove-search'));
    await tester.pumpAndSettle();
    expect(changes.last.ids, ['runtime']);
    expect(_key('header-edit-add-search'), findsOneWidget);
    final last = tester.widget<IconButton>(_key('header-edit-remove-runtime'));
    expect(last.onPressed, isNull);
  });

  testWidgets('the editor reorders cards by dragging', (tester) async {
    final changes = await _editor(
      tester,
      const HeaderLayout(ids: ['search', 'runtime', 'new']),
    );
    final handle = _key('header-edit-drag-search');
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 12; i++) {
      await gesture.moveBy(const Offset(0, 12));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(changes.last.ids.first, isNot('search'));
    expect(changes.last.ids.toSet(), {'search', 'runtime', 'new'});
  });

  testWidgets('a new prompt card is written, shown, edited and deleted', (
    tester,
  ) async {
    final changes = await _editor(tester, HeaderLayout.defaults);
    final create = _key('header-edit-new-prompt');
    await _reveal(tester, create);
    await tester.tap(create);
    await tester.pumpAndSettle();
    final save = _key('header-prompt-save');
    expect(tester.widget<TextButton>(save).onPressed, isNull);
    await tester.enterText(_key('header-prompt-title'), '总结');
    await tester.pump();
    // A name alone is not a prompt.
    expect(tester.widget<TextButton>(save).onPressed, isNull);
    await tester.enterText(_key('header-prompt-text'), '总结这段对话的要点');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();
    final added = changes.last;
    expect(added.prompts, hasLength(1));
    final prompt = added.prompts.single;
    expect(prompt.title, '总结');
    expect(prompt.text, '总结这段对话的要点');
    expect(added.ids.last, 'prompt:${prompt.id}');

    await _reveal(tester, _key('header-edit-prompt-${prompt.id}'));
    await tester.tap(_key('header-edit-prompt-${prompt.id}'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('header-prompt-title'), '要点');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(changes.last.prompts.single.title, '要点');

    await _reveal(tester, _key('header-edit-prompt-${prompt.id}'));
    await tester.tap(_key('header-edit-prompt-${prompt.id}'));
    await tester.pumpAndSettle();
    await tester.tap(_key('header-prompt-delete'));
    await tester.pumpAndSettle();
    expect(changes.last.prompts, isEmpty);
    expect(changes.last.ids, HeaderLayout.defaultIds);
  });
}
