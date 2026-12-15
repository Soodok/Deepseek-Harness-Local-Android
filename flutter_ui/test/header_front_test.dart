import 'dart:convert';

import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:dsh_native_chat/src/ui/header_deck.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// Device report: the person swiped the deck to 网页版, reopened the app, and
// found 搜索 in front again. The front card now travels with the saved layout.

const _cards = [
  HeaderCard(
    id: 'search',
    kind: HeaderCardKind.search,
    label: '搜索对话',
    icon: Icons.search_rounded,
  ),
  HeaderCard(
    id: 'web',
    kind: HeaderCardKind.web,
    label: '网页版',
    icon: Icons.public_rounded,
  ),
  HeaderCard(
    id: 'new',
    kind: HeaderCardKind.newChat,
    label: '新对话',
    icon: Icons.add_comment_outlined,
  ),
];

const _plan = HeaderCard(
  id: 'plan',
  kind: HeaderCardKind.plan,
  label: '计划',
  icon: Icons.checklist_rounded,
);

String _deckLabel(WidgetTester tester) =>
    tester.getSemantics(find.byKey(const ValueKey('header-deck'))).label;

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Widget _deck({
  List<HeaderCard> cards = _cards,
  String? front,
  ValueChanged<String>? onFront,
}) => MaterialApp(
  theme: DshTheme.light(),
  home: Scaffold(
    body: Center(
      child: HeaderDeck(
        cards: cards,
        symbols: false,
        onSymbolsChanged: (_) {},
        onActivate: (_) {},
        front: front,
        onFrontChanged: onFront,
      ),
    ),
  ),
);

void main() {
  group('saved layout', () {
    test('keeps the front card through encode and parse', () {
      const layout = HeaderLayout(ids: ['search', 'web', 'new'], front: 'web');
      final back = HeaderLayout.parse(layout.encode());
      expect(back, layout);
      expect(back.front, 'web');
    });

    test('a layout without a front encodes as before', () {
      final json = jsonDecode(const HeaderLayout().encode()) as Map;
      expect(json.containsKey('front'), isFalse);
    });

    test('a front that is not placed is dropped', () {
      final layout = HeaderLayout.parse(
        jsonEncode({
          'ids': ['search', 'new'],
          'front': 'web',
        }),
      );
      expect(layout.front, isNull);
    });

    test('editing the cards keeps the front', () {
      const layout = HeaderLayout(ids: ['search', 'web'], front: 'web');
      expect(layout.copyWith(ids: ['web', 'search']).front, 'web');
    });
  });

  group('deck', () {
    testWidgets('opens on the saved front card', (tester) async {
      await tester.pumpWidget(_deck(front: 'web'));
      await _settle(tester);
      expect(_deckLabel(tester), contains('网页版'));
    });

    testWidgets('a swipe reports the new front card', (tester) async {
      final fronts = <String>[];
      await tester.pumpWidget(_deck(onFront: fronts.add));
      await _settle(tester);
      expect(_deckLabel(tester), contains('搜索对话'));
      await tester.drag(
        find.byKey(const ValueKey('header-deck')),
        const Offset(0, -30),
      );
      await _settle(tester);
      expect(_deckLabel(tester), contains('网页版'));
      expect(fronts, ['web']);
    });

    testWidgets('turning the symbol wheel saves the new front too', (
      tester,
    ) async {
      final fronts = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.light(),
          home: Scaffold(
            body: Center(
              child: HeaderDeck(
                cards: _cards,
                symbols: true,
                onSymbolsChanged: (_) {},
                onActivate: (_) {},
                onFrontChanged: fronts.add,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const ValueKey('header-deck')),
        const Offset(-40, 0),
      );
      await tester.pumpAndSettle();
      expect(fronts, ['web']);
    });

    testWidgets('a saved front read late still takes the front', (
      tester,
    ) async {
      await tester.pumpWidget(_deck());
      await _settle(tester);
      await tester.pumpWidget(_deck(front: 'new'));
      await _settle(tester);
      expect(_deckLabel(tester), contains('新对话'));
    });

    testWidgets('a plan still opens in front of the saved card', (
      tester,
    ) async {
      final fronts = <String>[];
      await tester.pumpWidget(
        _deck(cards: [..._cards, _plan], front: 'web', onFront: fronts.add),
      );
      await _settle(tester);
      expect(_deckLabel(tester), contains('计划'));
      // Swiping on from the plan reaches the saved card next.
      await tester.drag(
        find.byKey(const ValueKey('header-deck')),
        const Offset(0, -30),
      );
      await _settle(tester);
      expect(_deckLabel(tester), contains('网页版'));
      expect(fronts, ['web']);
    });
  });

  testWidgets('swipe, reopen: the shell opens on the same card', (
    tester,
  ) async {
    var saved = const HeaderLayout(ids: ['search', 'web', 'new']);
    Widget app() {
      final controller = ChatController(FixtureTransport());
      addTearDown(controller.dispose);
      return MaterialApp(
        key: UniqueKey(),
        theme: DshTheme.light(),
        home: StatefulBuilder(
          builder: (context, setState) => HeaderCardsScope(
            symbols: false,
            onChanged: (_) {},
            layout: saved,
            onLayoutChanged: (layout) => setState(() => saved = layout),
            onFrontChanged: (id) =>
                setState(() => saved = saved.copyWith(front: id)),
            child: ChatShell(controller: controller, onOpenWebFallback: () {}),
          ),
        ),
      );
    }

    await tester.pumpWidget(app());
    await _settle(tester);
    expect(_deckLabel(tester), contains('搜索对话'));
    await tester.drag(
      find.byKey(const ValueKey('header-deck')),
      const Offset(0, -30),
    );
    await _settle(tester);
    expect(_deckLabel(tester), contains('网页版'));
    expect(saved.front, 'web');

    // A fresh tree is what a restart sees: only the saved layout survives.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app());
    await _settle(tester);
    expect(_deckLabel(tester), contains('网页版'));
  });
}
