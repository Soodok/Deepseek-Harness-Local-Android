import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import '../theme/dsh_theme.dart';
import 'header_cards.dart';
import 'interaction_haptics.dart';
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
    this.front,
    this.onFrontChanged,
    this.width = 112,
  });

  final List<HeaderCard> cards;

  /// The saved front card; the deck opens on it when it is placed.
  final String? front;

  /// A swipe brought another placed card to the front (live cards are not
  /// reported: they come and go by themselves).
  final ValueChanged<String>? onFrontChanged;
  final ValueChanged<HeaderCard> onActivate;
  final bool symbols;
  final ValueChanged<bool> onSymbolsChanged;
  final double width;

  @override
  State<HeaderDeck> createState() => _HeaderDeckState();
}

class _HeaderDeckState extends State<HeaderDeck> with TickerProviderStateMixin {
  // A plan present when the deck opens is the most current thing to show;
  // otherwise the deck opens on the saved front card.
  late List<String> _order = [
    for (final c in widget.cards)
      if (c.id == 'plan') c.id,
    ..._rotatedTo(widget.front, [
      for (final c in widget.cards)
        if (c.id != 'plan') c.id,
    ]),
  ];

  static List<String> _rotatedTo(String? id, List<String> ids) {
    final at = id == null ? -1 : ids.indexOf(id);
    return at <= 0 ? ids : [...ids.sublist(at), ...ids.sublist(0, at)];
  }

  double _drag = 0;

  /// 0 shows the cards, 1 the symbol wheel; in between, the drop morph.
  late final AnimationController _mode = AnimationController(
    vsync: this,
    value: widget.symbols ? 1 : 0,
  );

  /// How far the wheel has turned off the front card, in cards.
  late final AnimationController _turn = AnimationController.unbounded(
    vsync: this,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _mode.duration = DshTokens.of(context).motion.slow;
  }

  @override
  void dispose() {
    _mode.dispose();
    _turn.dispose();
    super.dispose();
  }

  bool _shifted = false;

  @override
  void didUpdateWidget(covariant HeaderDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.symbols != oldWidget.symbols) {
      final target = widget.symbols ? 1.0 : 0.0;
      if (_mode.duration == Duration.zero) {
        _mode.value = target;
      } else {
        // Linear: the morph shapes its own phases.
        _mode.animateTo(target);
      }
      _turn.value = 0;
    }
    final ids = [for (final c in widget.cards) c.id];
    final oldIds = [for (final c in oldWidget.cards) c.id];
    // The saved front arrived late (the host answered after the first frame).
    final front = widget.front;
    if (front != oldWidget.front &&
        front != null &&
        listEquals(ids, oldIds) &&
        _order.firstOrNull != front &&
        !headerLiveCardIds.contains(_order.firstOrNull)) {
      _order = _rotatedTo(front, _order);
    }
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
    InteractionHaptics.deckStepped();
    setState(() {
      if (direction > 0) {
        _order.add(_order.removeAt(0));
      } else {
        _order.insert(0, _order.removeLast());
      }
    });
    final front = _order.first;
    if (!headerLiveCardIds.contains(front)) widget.onFrontChanged?.call(front);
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
        child: _body(palette, calm),
      ),
    );
  }

  Widget _deck(DshColors palette, Duration duration) => GestureDetector(
    key: const ValueKey('header-deck-cards'),
    behavior: HitTestBehavior.opaque,
    onTap: () => widget.onActivate(_card(_order.first)),
    onLongPress: () {
      InteractionHaptics.deckFolded();
      widget.onSymbolsChanged(true);
    },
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
                  style: TextStyle(
                    fontSize: DshTokens.of(context).text.meta,
                    color: palette.inkSoft,
                  ),
                ),
              ),
            ),
          ],
        ),
      );

  /// The symbol row is a wheel: the front card sits in the middle, its
  /// neighbours to either side, smaller as they turn away, and a card turning
  /// out of sight shrinks to a drop before it goes.
  // 34: an 8dp gap between the front symbol and its neighbours (40 left a
  // loose 14dp gap that read as three separate buttons, not one wheel).
  static const _wheelStep = 34.0;
  static const _wheelAngle = .9;
  static const _symbolSize = 28.0;

  /// Where (left edge 0) and how large a symbol [d] cards off the front sits.
  ({double x, double scale, double icon, double fill})? _wheelSlot(double d) {
    final angle = d * _wheelAngle;
    if (angle.abs() >= math.pi / 2) return null;
    final reach = _wheelStep / math.sin(_wheelAngle);
    final facing = math.cos(angle);
    return (
      x: widget.width / 2 + reach * math.sin(angle),
      scale: .2 + .8 * math.sqrt(facing),
      icon: ((facing - .1) / .5).clamp(0.0, 1.0),
      fill: (facing * 3).clamp(0.0, 1.0),
    );
  }

  /// [d] folded onto the wheel, so the order loops round.
  static double _wrap(double d, int n) {
    if (n <= 1) return 0;
    final r = d % n;
    return r >= n / 2 ? r - n : r;
  }

  void _settleTurn() {
    final target = _turn.value.roundToDouble();
    final motion = DshTokens.of(context).motion;
    if (motion.base == Duration.zero) {
      _commitTurn(target.toInt());
      return;
    }
    _turn
        .animateTo(target, duration: motion.base, curve: motion.settle)
        .whenComplete(() {
          if (mounted) _commitTurn(target.toInt());
        });
  }

  /// The wheel came to rest [steps] cards on: those cards move to the back
  /// of the order, which leaves the picture as it is.
  void _commitTurn(int steps) {
    final n = _order.length;
    final k = n == 0 ? 0 : steps % n;
    setState(() {
      if (k != 0) _order = [..._order.sublist(k), ..._order.sublist(0, k)];
      _turn.value = 0;
    });
    final front = _order.firstOrNull;
    if (k != 0 && front != null && !headerLiveCardIds.contains(front)) {
      widget.onFrontChanged?.call(front);
    }
  }

  Widget _body(DshColors palette, bool calm) => AnimatedBuilder(
    animation: _mode,
    builder: (context, _) {
      final t = _mode.value;
      if (t <= 0) {
        return _deck(
          palette,
          calm ? Duration.zero : DshTokens.of(context).motion.slow,
        );
      }
      if (t >= 1) return _wheel(palette);
      return IgnorePointer(child: _morph(palette, t));
    },
  );

  /// The notch the wheel last ticked on while being dragged.
  int _notch = 0;

  void _wheelDragStart(DragStartDetails _) {
    _turn.stop();
    _notch = _turn.value.round();
  }

  /// Turns the wheel under the finger, with one tick per notch crossed.
  void _wheelDragUpdate(DragUpdateDetails details) {
    _turn.value -= details.delta.dx / _wheelStep;
    final notch = _turn.value.round();
    if (notch != _notch && _order.length > 1) {
      _notch = notch;
      InteractionHaptics.deckStepped();
    }
  }

  Widget _wheel(DshColors palette) => GestureDetector(
    key: const ValueKey('header-deck-symbols'),
    behavior: HitTestBehavior.opaque,
    dragStartBehavior: DragStartBehavior.down,
    onHorizontalDragStart: _wheelDragStart,
    onHorizontalDragUpdate: _wheelDragUpdate,
    onHorizontalDragEnd: (_) => _settleTurn(),
    onHorizontalDragCancel: _settleTurn,
    child: AnimatedBuilder(
      animation: _turn,
      builder: (context, _) {
        final n = _order.length;
        final placed = [
          for (var i = 0; i < n; i++)
            if (_wheelSlot(_wrap(i - _turn.value, n)) case final slot?)
              (id: _order[i], slot: slot),
        ]..sort((a, b) => a.slot.scale.compareTo(b.slot.scale));
        return Stack(
          clipBehavior: Clip.none,
          children: [
            // Back to front: the most facing symbol is painted last.
            for (final p in placed)
              Positioned(
                key: ValueKey('header-wheel-${p.id}'),
                left: p.slot.x - _symbolSize / 2,
                top: 10,
                width: _symbolSize,
                height: _symbolSize,
                child: Transform.scale(
                  scale: p.slot.scale,
                  child: _symbol(palette, _card(p.id), p.slot),
                ),
              ),
          ],
        );
      },
    ),
  );

  Widget _symbol(
    DshColors palette,
    HeaderCard card,
    ({double x, double scale, double icon, double fill}) slot,
  ) => Semantics(
    button: true,
    label: '${card.title} ${card.label}',
    child: GestureDetector(
      key: ValueKey('header-symbol-${card.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onActivate(card),
      onLongPress: () {
        InteractionHaptics.deckFolded();
        widget.onSymbolsChanged(false);
      },
      child: Opacity(
        opacity: slot.fill,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.paperDeep,
            shape: BoxShape.circle,
            border: Border.all(color: palette.line, width: .6),
          ),
          child: Center(
            child: Opacity(
              opacity: slot.icon,
              child: Icon(card.icon, size: 15, color: palette.inkSoft),
            ),
          ),
        ),
      ),
    ),
  );

  /// Between the cards (t 0) and the wheel (t 1). The front card draws in to
  /// a drop; its neighbours bud off it and roll out to their places. Going
  /// back the buds roll in and merge, and the drop stretches into the card.
  /// The drops are drawn blurred and cut at half their alpha, so two that
  /// touch flow into one shape with a neck between them, like water.
  Widget _morph(DshColors palette, double t) {
    final motion = DshTokens.of(context).motion;
    final draw = motion.enter.transform(Interval(0, .55).transform(t));
    final bud = Interval(.35, 1).transform(t);
    // A bud swells inside the drop first and only then pulls away, so the
    // two stay joined by a neck for a moment, like water parting.
    final swell = motion.enter.transform(Interval(0, .45).transform(bud));
    final roll = motion.settle.transform(Interval(.2, 1).transform(bud));
    // Drawing in, the drop bulges a little, as water does when it gathers.
    final bulge = 1 + .14 * math.sin(math.pi * draw);
    final cx = widget.width / 2;
    final width = lerpDouble(widget.width, _symbolSize, draw)!;
    final front = _card(_order.first);
    final n = _order.length;
    final neighbours = [
      if (n > 1) (id: _order[1], d: 1.0),
      if (n > 2) (id: _order[n - 1], d: -1.0),
    ];
    final blobs = <RRect>[
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(cx, 24),
          width: width,
          height: _symbolSize * bulge,
        ),
        const Radius.circular(_symbolSize / 2),
      ),
    ];
    final icons = <Widget>[];
    for (final (:id, :d) in neighbours) {
      final rest = _wheelSlot(d)!;
      final x = lerpDouble(cx, rest.x, roll)!;
      final r = lerpDouble(4, _symbolSize / 2 * rest.scale, swell)!;
      if (bud > 0) {
        blobs.add(
          RRect.fromRectAndRadius(
            Rect.fromCircle(center: Offset(x, 24), radius: r),
            Radius.circular(r),
          ),
        );
      }
      icons.add(
        Positioned(
          left: x - 7.5,
          top: 24 - 7.5,
          child: Opacity(
            opacity: (Interval(.7, 1).transform(t) * rest.icon).clamp(0, 1),
            child: Icon(_card(id).icon, size: 15, color: palette.inkSoft),
          ),
        ),
      );
    }
    final left = cx - width / 2;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        // The cards behind the front one fade as it draws in.
        for (var i = math.min(2, n - 1); i >= 1; i--)
          Positioned(
            right: 0,
            bottom: 10 + 4.0 * i,
            width: widget.width,
            height: 28,
            child: Opacity(
              opacity: ((1 - .3 * i) * (1 - draw * 2)).clamp(0, 1),
              child: Transform.scale(
                scale: 1 - .06 * i,
                alignment: Alignment.bottomCenter,
                child: _face(palette, _card(_order[i]), showText: false),
              ),
            ),
          ),
        Positioned.fill(
          child: ColorFiltered(
            // Alpha below one half is cut, above is solid: blurred drops that
            // touch read as one body of water.
            colorFilter: const ColorFilter.matrix([
              1, 0, 0, 0, 0, //
              0, 1, 0, 0, 0, //
              0, 0, 1, 0, 0, //
              0, 0, 0, 24, -12 * 255, //
            ]),
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 4, sigmaY: 4),
              child: CustomPaint(
                painter: _DropsPainter(blobs, palette.paperDeep),
              ),
            ),
          ),
        ),
        Positioned(
          left: left + lerpDouble(16.5, _symbolSize / 2, draw)! - 7.5,
          top: 24 - 7.5,
          child: Icon(front.icon, size: 15, color: palette.inkSoft),
        ),
        Positioned(
          left: left + 29,
          top: 24 - 9,
          width: math.max(0, width - 38),
          child: Opacity(
            opacity: (1 - draw * 3).clamp(0, 1),
            child: Text(
              front.label,
              maxLines: 1,
              overflow: TextOverflow.clip,
              softWrap: false,
              style: TextStyle(
                fontSize: DshTokens.of(context).text.meta,
                color: palette.inkSoft,
              ),
            ),
          ),
        ),
        ...icons,
      ],
    );
  }
}

class _DropsPainter extends CustomPainter {
  const _DropsPainter(this.drops, this.color);

  final List<RRect> drops;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (final drop in drops) {
      canvas.drawRRect(drop, paint);
    }
  }

  @override
  bool shouldRepaint(_DropsPainter old) =>
      old.color != color || !listEquals(old.drops, drops);
}
