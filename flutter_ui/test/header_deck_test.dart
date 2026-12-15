import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:dsh_native_chat/src/ui/header_deck.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _search = HeaderCard(
  id: 'search',
  kind: HeaderCardKind.search,
  label: '搜索对话',
  icon: Icons.search_rounded,
);
const _runtime = HeaderCard(
  id: 'runtime',
  kind: HeaderCardKind.runtime,
  label: 'Bionic Node',
  icon: Icons.terminal_rounded,
);
const _new = HeaderCard(
  id: 'new',
  kind: HeaderCardKind.newChat,
  label: '新对话',
  icon: Icons.add_comment_outlined,
);
const _settings = HeaderCard(
  id: 'settings',
  kind: HeaderCardKind.settings,
  label: '设置',
  icon: Icons.settings_outlined,
);
const _agents = HeaderCard(
  id: 'subagents',
  kind: HeaderCardKind.subagents,
  label: '1 个子代理',
  icon: Icons.people_alt_outlined,
);

class _Harness extends StatefulWidget {
  const _Harness({
    required this.cards,
    required this.activated,
    this.symbols = false,
  });
  final List<HeaderCard> cards;
  final List<String> activated;
  final bool symbols;
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late bool symbols = widget.symbols;
  @override
  Widget build(BuildContext context) => Center(
    child: HeaderDeck(
      cards: widget.cards,
      symbols: symbols,
      onSymbolsChanged: (value) => setState(() => symbols = value),
      onActivate: (card) => widget.activated.add(card.id),
    ),
  );
}

Widget _app(
  List<HeaderCard> cards,
  List<String> activated, {
  bool calm = false,
  bool symbols = false,
}) => MaterialApp(
  theme: DshTheme.light(),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: calm),
    child: Scaffold(
      body: _Harness(cards: cards, activated: activated, symbols: symbols),
    ),
  ),
);

Future<List<String>> _pump(
  WidgetTester tester,
  List<HeaderCard> cards, {
  bool calm = false,
  bool symbols = false,
}) async {
  final activated = <String>[];
  await tester.pumpWidget(_app(cards, activated, calm: calm, symbols: symbols));
  return activated;
}

final _deck = find.byKey(const ValueKey('header-deck'));
Finder _symbol(String id) => find.byKey(ValueKey('header-symbol-$id'));

/// Centre x of a symbol on the wheel.
double _x(WidgetTester tester, String id) => tester.getCenter(_symbol(id)).dx;

/// The scale of the nearest [Transform] above [finder]'s widget.
double _scaleOf(WidgetTester tester, Finder finder) {
  double? scale;
  tester.element(finder).visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is! Transform) return true;
    scale = widget.transform.entry(0, 0);
    return false;
  });
  return scale!;
}

void main() {
  testWidgets('a tap activates the front card', (tester) async {
    final activated = await _pump(tester, const [_search, _runtime, _new]);
    await tester.tap(_deck);
    expect(activated, ['search']);
  });

  testWidgets('swiping up brings the next card forward', (tester) async {
    final activated = await _pump(tester, const [_search, _runtime, _new]);
    await tester.drag(_deck, const Offset(0, -30));
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    expect(activated, ['runtime']);
  });

  testWidgets('swiping down brings the last card forward', (tester) async {
    final activated = await _pump(tester, const [_search, _runtime, _new]);
    await tester.drag(_deck, const Offset(0, 30));
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    expect(activated, ['new']);
  });

  testWidgets('one swipe moves one card however far it goes', (tester) async {
    final activated = await _pump(tester, const [_search, _runtime, _new]);
    await tester.drag(_deck, const Offset(0, -120));
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    expect(activated, ['runtime']);
  });

  testWidgets('cards glide instead of jumping', (tester) async {
    await _pump(tester, const [_search, _runtime, _new]);
    final card = find.byKey(const ValueKey('header-card-search'));
    final before = tester.getRect(card);
    await tester.drag(_deck, const Offset(0, -30));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final mid = tester.getRect(card);
    await tester.pumpAndSettle();
    final after = tester.getRect(card);
    expect(after, isNot(before));
    expect(mid, isNot(before));
    expect(mid, isNot(after));
  });

  testWidgets('reduced motion moves at once', (tester) async {
    await _pump(tester, const [_search, _runtime, _new], calm: true);
    final card = find.byKey(const ValueKey('header-card-search'));
    await tester.drag(_deck, const Offset(0, -30));
    await tester.pump();
    final first = tester.getRect(card);
    await tester.pumpAndSettle();
    expect(tester.getRect(card), first);
  });

  testWidgets('a long press shows three symbols; a symbol tap activates it', (
    tester,
  ) async {
    final activated = await _pump(tester, const [
      _search,
      _runtime,
      _new,
      _settings,
    ]);
    await tester.longPress(_deck);
    await tester.pumpAndSettle();
    // A wheel: the front card in the middle, the next one to its right and
    // the last one (the wheel loops) to its left. The rest is out of sight.
    for (final id in ['settings', 'search', 'runtime']) {
      expect(_symbol(id), findsOneWidget, reason: id);
    }
    expect(_symbol('new'), findsNothing);
    expect(_x(tester, 'settings'), lessThan(_x(tester, 'search')));
    expect(_x(tester, 'search'), lessThan(_x(tester, 'runtime')));
    expect(_x(tester, 'search'), closeTo(tester.getCenter(_deck).dx, .5));
    // The front symbol faces the reader; its neighbours turn away.
    expect(_scaleOf(tester, _symbol('search')), closeTo(1, .001));
    expect(_scaleOf(tester, _symbol('runtime')), lessThan(1));
    await tester.tap(_symbol('runtime'));
    expect(activated, ['runtime']);
  });

  testWidgets('a long press on a symbol brings the cards back', (tester) async {
    await _pump(tester, const [_search, _runtime]);
    await tester.longPress(_deck);
    await tester.pumpAndSettle();
    await tester.longPress(_symbol('runtime'));
    await tester.pumpAndSettle();
    expect(_symbol('runtime'), findsNothing);
    expect(find.byKey(const ValueKey('header-card-runtime')), findsOneWidget);
  });

  testWidgets('swiping symbols sideways moves the row one card each way', (
    tester,
  ) async {
    final cards = const [_search, _runtime, _new, _settings];
    await _pump(tester, cards, symbols: true);
    final middle = tester.getCenter(_deck).dx;
    await tester.drag(_deck, const Offset(-40, 0));
    await tester.pumpAndSettle();
    for (final id in ['search', 'runtime', 'new']) {
      expect(_symbol(id), findsOneWidget, reason: id);
    }
    expect(_symbol('settings'), findsNothing);
    expect(_x(tester, 'runtime'), closeTo(middle, .5));
    await tester.drag(_deck, const Offset(40, 0));
    await tester.pumpAndSettle();
    for (final id in ['settings', 'search', 'runtime']) {
      expect(_symbol(id), findsOneWidget, reason: id);
    }
    expect(_symbol('new'), findsNothing);
    expect(_x(tester, 'search'), closeTo(middle, .5));
    // A sideways swipe on the cards does nothing.
    await tester.longPress(_symbol('search'));
    await tester.pumpAndSettle();
    final activated = <String>[];
    await tester.pumpWidget(_app(cards, activated));
    await tester.drag(_deck, const Offset(-40, 0));
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    expect(activated, ['search']);
  });

  testWidgets('the wheel turns with the finger and settles on a card', (
    tester,
  ) async {
    await _pump(tester, const [
      _search,
      _runtime,
      _new,
      _settings,
    ], symbols: true);
    final middle = tester.getCenter(_deck).dx;
    final runtimeAtRest = _x(tester, 'runtime');
    final sideScale = _scaleOf(tester, _symbol('runtime'));
    final gesture = await tester.startGesture(tester.getCenter(_deck));
    // Half a card (the drag counts from touch-down): the symbols are caught
    // between places, not swapped.
    await gesture.moveBy(const Offset(-10, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(-10, 0));
    await tester.pump();
    final caught = _x(tester, 'runtime');
    expect(caught, lessThan(runtimeAtRest));
    expect(caught, greaterThan(middle));
    final scale = _scaleOf(tester, _symbol('runtime'));
    expect(scale, greaterThan(sideScale));
    expect(scale, lessThan(1));
    await gesture.up();
    // Settling is a short glide, not a jump.
    await tester.pump(const Duration(milliseconds: 40));
    expect(_x(tester, 'runtime'), isNot(closeTo(middle, .5)));
    await tester.pumpAndSettle();
    expect(_x(tester, 'runtime'), closeTo(middle, .5));
    expect(_scaleOf(tester, _symbol('runtime')), closeTo(1, .001));
  });

  testWidgets('a card turns into a drop that buds into the wheel, and back', (
    tester,
  ) async {
    await _pump(tester, const [_search, _runtime, _new]);
    await tester.longPress(_deck);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    // Mid-morph: neither the cards nor the symbols, and nothing to tap.
    expect(find.byKey(const ValueKey('header-card-search')), findsNothing);
    expect(_symbol('search'), findsNothing);
    expect(
      find.descendant(of: _deck, matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    expect(_symbol('search'), findsOneWidget);
    await tester.longPress(_symbol('search'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(_symbol('search'), findsNothing);
    expect(find.byKey(const ValueKey('header-card-search')), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('header-card-search')), findsOneWidget);
  });

  testWidgets('reduced motion swaps symbols at once', (tester) async {
    await _pump(
      tester,
      const [_search, _runtime, _new, _settings],
      calm: true,
      symbols: true,
    );
    final middle = tester.getCenter(_deck).dx;
    await tester.drag(_deck, const Offset(-40, 0));
    await tester.pump();
    expect(find.byType(ImageFiltered), findsNothing);
    expect(_x(tester, 'runtime'), closeTo(middle, .5));
    expect(_symbol('new'), findsOneWidget);
    expect(_symbol('settings'), findsNothing);
  });

  testWidgets('reduced motion folds into symbols at once', (tester) async {
    await _pump(tester, const [_search, _runtime], calm: true);
    await tester.longPress(_deck);
    await tester.pump();
    expect(_symbol('search'), findsOneWidget);
  });

  testWidgets('a newly observed subagent card comes to the front', (
    tester,
  ) async {
    final activated = <String>[];
    await tester.pumpWidget(_app(const [_search, _runtime], activated));
    await tester.pumpWidget(
      _app(const [_search, _runtime, _agents], activated),
    );
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    expect(activated, ['subagents']);
  });

  testWidgets('an edited layout takes effect, keeping the front card', (
    tester,
  ) async {
    final activated = <String>[];
    await tester.pumpWidget(_app(const [_search, _runtime, _new], activated));
    await tester.drag(_deck, const Offset(0, -30));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(const [_settings, _new, _runtime], activated));
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    await tester.drag(_deck, const Offset(0, -30));
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    expect(activated, ['runtime', 'settings']);
  });

  testWidgets('screen readers get next, previous and symbol actions', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, const [_search, _runtime]);
    final data = tester.getSemantics(_deck).getSemanticsData();
    expect(data.label, contains('搜索'));
    final labels = [
      for (final id in data.customSemanticsActionIds ?? const <int>[])
        CustomSemanticsAction.getAction(id)!.label,
    ];
    expect(labels, containsAll(['下一张', '上一张', '切换为符号']));
    handle.dispose();
  });
}
