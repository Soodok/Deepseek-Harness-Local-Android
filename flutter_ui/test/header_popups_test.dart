import 'package:dsh_native_chat/src/bridge/host_bridge.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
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
/// scroll to its top, then down until [finder] is built and fully shown.
Future<void> _reveal(WidgetTester tester, Finder finder) async {
  final list = find
      .descendant(of: _key('header-editor'), matching: find.byType(Scrollable))
      .first;
  // Back to the top without a drag: dragging down at the top of a sheet's
  // list pulls the sheet itself closed.
  tester.widget<Scrollable>(list).controller!.jumpTo(0);
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(finder, 200, scrollable: list);
  // Built is not the same as on screen: a row can stop just past the
  // bottom edge, where a tap would miss it.
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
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
    expect(top, closeTo(_anchor.bottom + DshTokens.standard.motion.travel, 1));
    await tester.tap(_key('header-row-runtime'));
    await tester.pumpAndSettle();
    expect(await result, 'runtime');
  });

  group('a card is named the same way in the list and the editor', () {
    Finder inRow(String row, String text) =>
        find.descendant(of: _key(row), matching: find.text(text));

    testWidgets('the one-column list does not repeat the name', (tester) async {
      final context = await _host(tester);
      showHeaderCardList(
        context,
        cards: _catalog(const []).take(3).toList(),
        anchor: _anchor,
      );
      await tester.pumpAndSettle();
      expect(inRow('header-row-new', '新对话'), findsOneWidget);
      expect(inRow('header-row-search', '搜索'), findsOneWidget);
      expect(inRow('header-row-search', '搜索对话'), findsOneWidget);
    });

    testWidgets('the editor shows the kind, then the card text', (
      tester,
    ) async {
      await _editor(tester, HeaderLayout.defaults);
      expect(inRow('header-edit-shown-search', '搜索'), findsOneWidget);
      expect(inRow('header-edit-shown-search', '搜索对话'), findsOneWidget);
      expect(inRow('header-edit-shown-runtime', '运行环境'), findsOneWidget);
      expect(inRow('header-edit-shown-new', '新对话'), findsOneWidget);
      final kind = tester.getTopLeft(inRow('header-edit-shown-search', '搜索'));
      final face = tester.getTopLeft(inRow('header-edit-shown-search', '搜索对话'));
      expect(face.dx, kind.dx);
      expect(face.dy, greaterThan(kind.dy));
      expect(tester.takeException(), isNull);
    });
  });

  group('a long deck', () {
    List<HeaderCard> many(int n) => _catalog(const [
      HeaderPrompt(id: 'p1', title: '审查', text: 'a'),
      HeaderPrompt(id: 'p2', title: '测试', text: 'b'),
    ]).take(n).toList();

    testWidgets('up to six cards stay in one column', (tester) async {
      final context = await _host(tester);
      final cards = many(headerListSingleColumnMax);
      showHeaderCardList(context, cards: cards, anchor: _anchor);
      await tester.pumpAndSettle();
      final left = tester.getTopLeft(_key('header-row-${cards[0].id}')).dx;
      for (final card in cards) {
        expect(tester.getTopLeft(_key('header-row-${card.id}')).dx, left);
      }
    });

    testWidgets('more than six cards are laid out in two columns', (
      tester,
    ) async {
      final context = await _host(tester);
      final cards = many(9);
      final result = showHeaderCardList(context, cards: cards, anchor: _anchor);
      await tester.pumpAndSettle();
      Rect at(HeaderCard card) => tester.getRect(_key('header-row-${card.id}'));
      for (var i = 0; i < cards.length; i += 2) {
        if (i + 1 >= cards.length) break;
        expect(at(cards[i + 1]).top, at(cards[i]).top, reason: '$i');
        expect(at(cards[i + 1]).left, greaterThan(at(cards[i]).right));
      }
      // Nine cards take five lines, not nine.
      expect(at(cards[8]).top, at(cards[0]).top + 4 * at(cards[0]).height);
      expect(
        tester.getTopLeft(_key('header-edit')).dy,
        greaterThanOrEqualTo(at(cards[8]).bottom),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(_key('header-row-${cards[3].id}'));
      await tester.pumpAndSettle();
      expect(await result, cards[3].id);
    });

    testWidgets('a sheet too narrow for two columns keeps one', (tester) async {
      final context = await _host(tester);
      final cards = many(9);
      showHeaderCardList(
        context,
        cards: cards,
        anchor: const Rect.fromLTWH(12, 30, 280, 52),
      );
      await tester.pumpAndSettle();
      final left = tester.getTopLeft(_key('header-row-${cards[0].id}')).dx;
      expect(tester.getTopLeft(_key('header-row-${cards[1].id}')).dx, left);
      expect(tester.takeException(), isNull);
    });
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
    // Settled on the first frame — and no Opacity layer above the panel, which
    // would break its BackdropFilter for the whole transition.
    expect(
      find.ancestor(
        of: _key('header-card-list'),
        matching: find.byType(Opacity),
      ),
      findsNothing,
    );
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

  testWidgets('the open editor follows a rejected host write', (tester) async {
    final layout = ValueNotifier(HeaderLayout.defaults);
    addTearDown(layout.dispose);
    late BuildContext opener;
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        builder: (context, child) => ValueListenableBuilder(
          valueListenable: layout,
          builder: (context, value, _) => HeaderCardsScope(
            symbols: false,
            onChanged: (_) {},
            layout: value,
            onLayoutChanged: (next) => layout.value = next,
            child: child!,
          ),
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              opener = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    showHeaderCardEditor(
      opener,
      layout: layout.value,
      catalog: _catalog,
      onChanged: (next) => layout.value = next,
    );
    await tester.pumpAndSettle();
    await tester.tap(_key('header-edit-remove-search'));
    await tester.pumpAndSettle();
    expect(_key('header-edit-remove-search'), findsNothing);
    layout.value = HeaderLayout.defaults;
    await tester.pumpAndSettle();
    expect(_key('header-edit-remove-search'), findsOneWidget);
    await tester.tap(_key('header-edit-remove-runtime'));
    await tester.pumpAndSettle();
    expect(layout.value.ids, ['search', 'new']);
  });

  testWidgets('an oversized layout keeps its prior value and shows an error', (
    tester,
  ) async {
    final changes = await _editor(
      tester,
      HeaderLayout(
        ids: const ['prompt:p0', 'search'],
        prompts: [
          HeaderPrompt(id: 'p0', title: '目标', text: 'short'),
          for (var i = 1; i < 16; i++)
            HeaderPrompt(id: 'p$i', title: '标题', text: 'a' * 4000),
        ],
      ),
    );
    final original = HeaderLayout(
      ids: const ['prompt:p0', 'search'],
      prompts: [
        const HeaderPrompt(id: 'p0', title: '目标', text: 'short'),
        for (var i = 1; i < 16; i++)
          HeaderPrompt(id: 'p$i', title: '标题', text: 'a' * 4000),
      ],
    );
    expect(original.fitsStorage, isTrue);
    await tester.tap(_key('header-edit-prompt-p0'));
    await tester.pumpAndSettle();
    final field = _key('header-prompt-text');
    final save = _key('header-prompt-save');
    await tester.enterText(field, '"' * 4000);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    expect(_key('header-edit-save-error'), findsOneWidget);
    expect(find.text('目标'), findsOneWidget);
    expect(tester.takeException(), isNull);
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
    expect(tester.widget<ButtonStyleButton>(save).onPressed, isNull);
    await tester.enterText(_key('header-prompt-title'), '总结');
    await tester.pump();
    // A name alone is not a prompt.
    expect(tester.widget<ButtonStyleButton>(save).onPressed, isNull);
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
