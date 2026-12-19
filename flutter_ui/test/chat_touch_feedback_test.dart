import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dsh_native_chat/src/model/engine_session.dart';
import 'package:dsh_native_chat/src/model/engine_workspace.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/glass_panel.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:dsh_native_chat/src/ui/header_deck.dart';
import 'package:dsh_native_chat/src/ui/native_workspace_picker.dart';
import 'package:dsh_native_chat/src/ui/session_drawer.dart';

// Touch feedback in the chat chrome: a firm tick when the header cards fold
// into symbols and back, a selection tick per card a swipe brings forward and
// per notch the symbol wheel turns past, and a tick when a workspace opens or
// closes. Also: the workspace menu draws one outline (its glass), not two.

const _cards = [
  HeaderCard(id: 'search', kind: HeaderCardKind.search, label: '搜索', icon: Icons.search_rounded),
  HeaderCard(id: 'model', kind: HeaderCardKind.model, label: '模型', icon: Icons.auto_awesome_outlined),
  HeaderCard(id: 'runtime', kind: HeaderCardKind.runtime, label: '运行环境', icon: Icons.memory_rounded),
  HeaderCard(id: 'theme', kind: HeaderCardKind.theme, label: '深浅色', icon: Icons.dark_mode_outlined),
];

/// Haptic kinds the platform channel received, in order.
List<String> _recordHaptics(WidgetTester tester) {
  final seen = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') {
      seen.add('${call.arguments}'.replaceFirst('HapticFeedbackType.', ''));
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return seen;
}

class _Deck extends StatefulWidget {
  const _Deck({this.symbols = false});
  final bool symbols;
  @override
  State<_Deck> createState() => _DeckState();
}

class _DeckState extends State<_Deck> {
  late bool symbols = widget.symbols;
  @override
  Widget build(BuildContext context) => HeaderDeck(
    cards: _cards,
    symbols: symbols,
    onSymbolsChanged: (value) => setState(() => symbols = value),
    onActivate: (_) {},
  );
}

Future<void> _pumpDeck(WidgetTester tester, {bool symbols = false}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: Scaffold(body: Center(child: _Deck(symbols: symbols))),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a long press folds the cards into symbols with one firm tick, and back', (tester) async {
    final haptics = _recordHaptics(tester);
    await _pumpDeck(tester);
    await tester.longPress(find.byKey(const ValueKey('header-deck-cards')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('header-deck-symbols')), findsOneWidget);
    expect(haptics, ['mediumImpact']);

    await tester.longPress(find.byKey(const ValueKey('header-symbol-search')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('header-deck-cards')), findsOneWidget);
    expect(haptics, ['mediumImpact', 'mediumImpact']);
  });

  testWidgets('a swipe that brings another card forward ticks once', (tester) async {
    final haptics = _recordHaptics(tester);
    await _pumpDeck(tester);
    await tester.drag(find.byKey(const ValueKey('header-deck-cards')), const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(haptics, ['selectionClick']);
  });

  testWidgets('the symbol wheel ticks once per notch it turns past', (tester) async {
    final haptics = _recordHaptics(tester);
    await _pumpDeck(tester, symbols: true);
    final wheel = find.byKey(const ValueKey('header-deck-symbols'));

    // Less than half a notch: the wheel settles back, nothing to feel.
    await tester.drag(wheel, const Offset(-12, 0), touchSlopX: 0);
    await tester.pumpAndSettle();
    expect(haptics, isEmpty);

    // Two and a bit notches, moved the way a finger moves (small steps): one
    // tick per notch crossed.
    final gesture = await tester.startGesture(tester.getCenter(wheel));
    for (var i = 0; i < 15; i++) {
      await gesture.moveBy(const Offset(-5, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(haptics, ['selectionClick', 'selectionClick']);
  });

  testWidgets('the symbols sit close: neighbours 34 apart, an 8dp gap', (tester) async {
    await _pumpDeck(tester, symbols: true);
    final front = tester.getCenter(find.byKey(const ValueKey('header-wheel-search')));
    final next = tester.getCenter(find.byKey(const ValueKey('header-wheel-model')));
    expect((next.dx - front.dx).abs(), closeTo(34, .5));
  });

  testWidgets('folding and opening a workspace group ticks each time', (tester) async {
    final haptics = _recordHaptics(tester);
    tester.view.physicalSize = const Size(380, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final catalog = EngineWorkspaceCatalog()
      ..accept({
        'type': 'baseline',
        'value': {
          'items': [
            {'workspaceId': 'w', 'title': 'toolcard', 'path': '/w', 'sessionIds': ['a']},
          ],
          'archivedSessionIds': <String>[],
          'pinnedSessionIds': <String>[],
        },
      });
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: SessionWorkspaceScope(
          catalog: catalog,
          online: true,
          error: null,
          onCreate: null,
          child: Scaffold(
            body: SessionDrawer(
              sessions: [EngineSession(id: 'a', updatedAt: 1, title: '统一工具卡片')],
              now: () => DateTime(2026, 12, 14),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workspace-collapse-w')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workspace-collapse-w')));
    await tester.pumpAndSettle();
    expect(haptics, ['selectionClick', 'selectionClick']);
  });

  testWidgets('the workspace menu opens with a tick and one outline', (tester) async {
    final haptics = _recordHaptics(tester);
    var picked = '';
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.light(),
        home: Scaffold(
          body: Center(
            child: NativeWorkspacePicker(
              workspaces: const [
                EngineWorkspace(id: 'a', title: 'toolcard', path: '/a', sessionIds: []),
              ],
              selected: null,
              onSelect: (id) async {
                picked = id ?? 'home';
                return true;
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('welcome-workspace-capsule')));
    await tester.pumpAndSettle();
    expect(haptics, ['selectionClick']);

    // The menu's own surface draws no border and no padding around the glass:
    // the glass edge is the only outline.
    final glass = find.byKey(const ValueKey('welcome-workspace-glass'));
    expect(glass, findsOneWidget);
    final menu = tester.widget<Material>(
      find.ancestor(of: glass, matching: find.byType(Material)).first,
    );
    final shape = menu.shape;
    expect(shape, isA<OutlinedBorder>());
    expect((shape! as OutlinedBorder).side, BorderSide.none);
    final menuBox = tester.getRect(find.ancestor(of: glass, matching: find.byType(Material)).first);
    final glassBox = tester.getRect(find.byType(GlassPanel).last);
    expect(glassBox.top, closeTo(menuBox.top, .5));
    expect(glassBox.bottom, closeTo(menuBox.bottom, .5));

    await tester.tap(find.text('toolcard').last);
    await tester.pumpAndSettle();
    expect(picked, 'a');
    expect(haptics, ['selectionClick', 'selectionClick']);
  });
}
