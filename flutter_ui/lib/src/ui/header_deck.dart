import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import '../theme/dsh_theme.dart';
import 'header_cards.dart';
import '../theme/dsh_tokens.dart';

/// The stacked cards beside the title. Swipe vertically to change the front
/// card, tap to open it, long press to fold the deck into symbols; in symbol
/// mode swipe sideways to move the row and long press a symbol to unfold it.
/// The deck never changes cards on its own, except that a card it adds by
/// itself (a plan the AI wrote, a newly observed subagent) is put in front
/// once; a plan goes before subagents.
class HeaderDeck extends StatefulWidget {
  const HeaderDeck({
    super.key,
    required this.cards,
    required this.onActivate,
    required this.symbols,
    required this.onSymbolsChanged,
    this.width = 112,
  });

  final List<HeaderCard> cards;
  final ValueChanged<HeaderCard> onActivate;
  final bool symbols;
  final ValueChanged<bool> onSymbolsChanged;
  final double width;

  @override
  State<HeaderDeck> createState() => _HeaderDeckState();
}

class _HeaderDeckState extends State<HeaderDeck> {
  // A plan present when the deck opens is the most current thing to show.
  late List<String> _order = [
    for (final c in widget.cards)
      if (c.id == 'plan') c.id,
    for (final c in widget.cards)
      if (c.id != 'plan') c.id,
  ];
  double _drag = 0;
  bool _shifted = false;

  @override
  void didUpdateWidget(covariant HeaderDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ids = [for (final c in widget.cards) c.id];
    final oldIds = [for (final c in oldWidget.cards) c.id];
    if (listEquals(ids, oldIds)) return;
    List<String> placed(List<String> list) => [
      for (final id in list)
        if (!headerLiveCardIds.contains(id)) id,
    ];
    var next = <String>[];
    if (listEquals(placed(ids), placed(oldIds))) {
      // Only a live card came or went: keep the person's rotation.
      next = [
        for (final id in _order)
          if (ids.contains(id)) id,
      ];
    } else {
      // The layout was edited: take its order, still showing the same front
      // card when it remains.
      next = placed(ids);
      final front = _order.firstOrNull;
      final at = front == null ? -1 : next.indexOf(front);
      if (at > 0) next = [...next.sublist(at), ...next.sublist(0, at)];
      for (final id in headerLiveCardIds) {
        if (ids.contains(id) && oldIds.contains(id)) next.add(id);
      }
    }
    // Inserted lowest priority first, so the highest ends up in front.
    for (final id in headerLiveCardIds.reversed) {
      if (ids.contains(id) && !oldIds.contains(id)) next.insert(0, id);
    }
    _order = next;
  }

  HeaderCard _card(String id) => widget.cards.firstWhere((c) => c.id == id);

  void _shift(int direction) {
    if (_order.length < 2) return;
    setState(() {
      if (direction > 0) {
        _order.add(_order.removeAt(0));
      } else {
        _order.insert(0, _order.removeLast());
      }
    });
  }

  void _dragStart(DragStartDetails _) {
    _drag = 0;
    _shifted = false;
  }

  /// One shift per gesture, in the direction the finger first went far
  /// enough: up or left is "next".
  void _dragUpdate(double delta) {
    if (_shifted) return;
    _drag += delta;
    if (_drag.abs() > 14) {
      _shifted = true;
      _shift(_drag < 0 ? 1 : -1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final calm = MediaQuery.disableAnimationsOf(context);
    if (_order.isEmpty) return SizedBox(width: widget.width);
    final front = _card(_order.first);
    return Semantics(
      container: true,
      button: true,
      label: '会话卡片：${front.title} ${front.label}',
      onTap: widget.symbols ? null : () => widget.onActivate(front),
      customSemanticsActions: {
        const CustomSemanticsAction(label: '下一张'): () => _shift(1),
        const CustomSemanticsAction(label: '上一张'): () => _shift(-1),
        CustomSemanticsAction(label: widget.symbols ? '切换为卡片' : '切换为符号'): () =>
            widget.onSymbolsChanged(!widget.symbols),
      },
      child: SizedBox(
        key: const ValueKey('header-deck'),
        width: widget.width,
        // 48dp: the same touch target height as every other header control.
        height: 48,
        child: AnimatedSwitcher(
          duration: calm ? Duration.zero : DshTokens.of(context).motion.base,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: ScaleTransition(
              scale: Tween(begin: .85, end: 1.0).animate(animation),
              child: child,
            ),
          ),
          child: widget.symbols
              ? _symbols(palette, calm)
              : _deck(
                  palette,
                  calm ? Duration.zero : DshTokens.of(context).motion.slow,
                ),
        ),
      ),
    );
  }

  Widget _deck(DshColors palette, Duration duration) => GestureDetector(
    key: const ValueKey('header-deck-cards'),
    behavior: HitTestBehavior.opaque,
    onTap: () => widget.onActivate(_card(_order.first)),
    onLongPress: () => widget.onSymbolsChanged(true),
    // Count movement from touch-down, so a swipe shifts as soon as the
    // framework accepts it as a drag (its touch slop, 18dp, exceeds 14).
    dragStartBehavior: DragStartBehavior.down,
    onVerticalDragStart: _dragStart,
    onVerticalDragUpdate: (details) => _dragUpdate(details.delta.dy),
    child: ExcludeSemantics(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Painted back to front so the front card is on top.
          for (var i = _order.length - 1; i >= 0; i--)
            _layer(palette, _card(_order[i]), i, duration),
        ],
      ),
    ),
  );

  Widget _layer(
    DshColors palette,
    HeaderCard card,
    int depth,
    Duration duration,
  ) {
    final d = depth.clamp(0, 2);
    return Positioned(
      key: ValueKey('header-layer-${card.id}'),
      right: 0,
      bottom: 10,
      width: widget.width,
      height: 28,
      child: AnimatedSlide(
        duration: duration,
        curve: DshTokens.of(context).motion.enter,
        offset: Offset(0, -4 * d / 28),
        child: AnimatedScale(
          duration: duration,
          curve: DshTokens.of(context).motion.enter,
          alignment: Alignment.bottomCenter,
          scale: 1 - .06 * d,
          child: AnimatedOpacity(
            duration: duration,
            curve: DshTokens.of(context).motion.enter,
            opacity: depth < 3 ? 1 - .3 * depth : 0,
            child: _face(palette, card, showText: depth == 0),
          ),
        ),
      ),
    );
  }

  Widget _face(DshColors palette, HeaderCard card, {required bool showText}) =>
      Container(
        key: ValueKey('header-card-${card.id}'),
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: BoxDecoration(
          color: palette.paperDeep,
          borderRadius: BorderRadius.circular(DshTokens.of(context).radius.md),
          border: Border.all(color: palette.line, width: .6),
        ),
        child: Row(
          children: [
            Icon(card.icon, size: 15, color: palette.inkSoft),
            const SizedBox(width: 5),
            Expanded(
              child: Opacity(
                opacity: showText ? 1 : 0,
                child: Text(
                  card.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: DshTokens.of(context).text.meta, color: palette.inkSoft),
                ),
              ),
            ),
          ],
        ),
      );

  Widget _symbols(DshColors palette, bool calm) {
    final count = headerSymbolCount(widget.width);
    final ids = _order.take(count).toList();
    return GestureDetector(
      key: const ValueKey('header-deck-symbols'),
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: _dragStart,
      onHorizontalDragUpdate: (details) => _dragUpdate(details.delta.dx),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          for (var i = 0; i < ids.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            _SymbolSlot(
              id: ids[i],
              index: i,
              calm: calm,
              dot: palette.inkSoft,
              child: _symbol(palette, _card(ids[i])),
            ),
          ],
        ],
      ),
    );
  }

  Widget _symbol(DshColors palette, HeaderCard card) => Semantics(
    button: true,
    label: '${card.title} ${card.label}',
    child: GestureDetector(
      key: ValueKey('header-symbol-${card.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onActivate(card),
      onLongPress: () => widget.onSymbolsChanged(false),
      child: Container(
        width: 32,
        height: 28,
        decoration: BoxDecoration(
          color: palette.paperDeep,
          borderRadius: BorderRadius.circular(DshTokens.of(context).radius.md),
          border: Border.all(color: palette.line, width: .6),
        ),
        child: Icon(card.icon, size: 15, color: palette.inkSoft),
      ),
    ),
  );
}

/// One symbol position. When the card it shows changes, the old symbol
/// shrinks into a dot that dissolves, then a new dot appears and opens into
/// the new symbol. Neighbouring slots start 60ms apart.
class _SymbolSlot extends StatefulWidget {
  const _SymbolSlot({
    required this.id,
    required this.index,
    required this.calm,
    required this.dot,
    required this.child,
  });

  final String id;
  final int index;
  final bool calm;
  final Color dot;
  final Widget child;

  static const morph = 560;
  static const stagger = 60;

  @override
  State<_SymbolSlot> createState() => _SymbolSlotState();
}

class _SymbolSlotState extends State<_SymbolSlot>
    with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(vsync: this, value: 1);
  Widget? _old;

  int get _delay => widget.index * _SymbolSlot.stagger;

  @override
  void didUpdateWidget(covariant _SymbolSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id == widget.id) return;
    if (widget.calm) {
      _clock.value = 1;
      _old = null;
      return;
    }
    // A slot already mid-morph keeps dissolving what is on screen now.
    _old = _clock.isAnimating && _phaseMs < 280 ? _old : oldWidget.child;
    _clock.duration = Duration(milliseconds: _SymbolSlot.morph + _delay);
    _clock.forward(from: 0);
  }

  double get _phaseMs => _clock.value * (_SymbolSlot.morph + _delay) - _delay;

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  Widget _dot(double opacity, double scale, double blur) => Opacity(
    opacity: opacity.clamp(0, 1),
    child: Transform.scale(
      scale: scale,
      child: ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          key: const ValueKey('header-symbol-dot'),
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: widget.dot, shape: BoxShape.circle),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 32,
    height: 28,
    child: AnimatedBuilder(
      animation: _clock,
      builder: (context, _) {
        if (!_clock.isAnimating || _old == null) {
          return Transform.scale(scale: 1, child: widget.child);
        }
        final t = _phaseMs;
        if (t < 200) {
          // The old symbol folds into a dot.
          final p = DshTokens.of(context).motion.enter.transform((t / 200).clamp(0.0, 1.0));
          return Stack(
            alignment: Alignment.center,
            children: [
              Opacity(
                opacity: 1 - p,
                child: Transform.scale(
                  scale: lerpDouble(1, .2, p)!,
                  child: _old,
                ),
              ),
              _dot(p, 1, 0),
            ],
          );
        }
        if (t < 280) {
          // The dot swells, blurs and fades: it dissolves.
          final q = (t - 200) / 80;
          return Center(child: _dot(1 - q, 1 + 1.4 * q, 3 * q));
        }
        if (t < 340) {
          // A fresh dot appears.
          final q = DshTokens.of(context).motion.enter.transform((t - 280) / 60);
          return Center(child: _dot(q, lerpDouble(.4, 1, q)!, 0));
        }
        // The dot opens into the new symbol, with a slight overshoot.
        final p = ((t - 340) / 220).clamp(0.0, 1.0);
        final grow = DshTokens.of(context).motion.settle.transform(p);
        return Stack(
          alignment: Alignment.center,
          children: [
            Opacity(
              opacity: math.min(1, p * 1.6),
              child: Transform.scale(
                scale: lerpDouble(.2, 1, grow)!,
                child: widget.child,
              ),
            ),
            if (p < .5) _dot(1 - p * 2, 1, 0),
          ],
        );
      },
    ),
  );
}
