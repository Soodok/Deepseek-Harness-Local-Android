import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';

/// Opens a sheet for longer reading: half the screen at first, draggable to
/// full, closed by dragging down, the close button or back. [builder] gets
/// the sheet's scroll controller so a list at its top drags the sheet on.
Future<T?> showDshSheet<T>(
  BuildContext context, {
  required String title,
  String? subtitle,
  double initialSize = DshSheet.half,
  required Widget Function(BuildContext context, ScrollController controller)
  builder,
}) {
  final m = DshTokens.of(context).motion;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    sheetAnimationStyle: m.slow == Duration.zero
        ? AnimationStyle.noAnimation
        : AnimationStyle(
            duration: m.slow,
            reverseDuration: m.exitOf(m.slow),
            curve: m.enter,
            reverseCurve: m.exitReverse,
          ),
    builder: (context) => _DshSheetFrame(
      title: title,
      subtitle: subtitle,
      initialSize: initialSize,
      builder: builder,
    ),
  );
}

class _DshSheetFrame extends StatefulWidget {
  const _DshSheetFrame({
    required this.title,
    required this.subtitle,
    required this.initialSize,
    required this.builder,
  });

  final String title;
  final String? subtitle;
  final double initialSize;
  final Widget Function(BuildContext, ScrollController) builder;

  @override
  State<_DshSheetFrame> createState() => _DshSheetFrameState();
}

class _DshSheetFrameState extends State<_DshSheetFrame> {
  final _size = DraggableScrollableController();

  @override
  void dispose() {
    _size.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DraggableScrollableSheet(
    controller: _size,
    expand: false,
    initialChildSize: widget.initialSize,
    minChildSize: DshSheet.closeAt,
    maxChildSize: 1,
    snap: true,
    snapSizes: {DshSheet.half, widget.initialSize}.toList()..sort(),
    builder: (context, scroll) => DshSheet(
      title: widget.title,
      subtitle: widget.subtitle,
      size: _size,
      child: widget.builder(context, scroll),
    ),
  );
}

/// The sheet's chrome: top corners, grab handle, title (20) with an
/// optional subtitle (13), and a close button. The header drags the sheet.
class DshSheet extends StatelessWidget {
  const DshSheet({
    super.key,
    required this.title,
    this.subtitle,
    this.size,
    required this.child,
  });

  /// Where a sheet opens and rests, as a share of the screen.
  static const half = 0.5;

  /// Dragged down to this share, the sheet closes.
  static const closeAt = 0.3;

  static const handleWidth = 34.0;
  static const handleHeight = 4.0;

  final String title;
  final String? subtitle;

  /// Moves the sheet when the header is dragged; null keeps it still.
  final DraggableScrollableController? size;
  final Widget child;

  void _drag(BuildContext context, DragUpdateDetails details) {
    final size = this.size;
    if (size == null || !size.isAttached) return;
    final height = MediaQuery.sizeOf(context).height;
    size.jumpTo(
      (size.size - details.primaryDelta! / height).clamp(closeAt, 1.0),
    );
  }

  void _release(BuildContext context) {
    final size = this.size;
    if (size == null || !size.isAttached) return;
    final now = size.size;
    final target = now > (half + 1) / 2
        ? 1.0
        : now < (closeAt + half) / 2
        ? closeAt
        : half;
    final m = DshTokens.of(context).motion;
    if (m.base == Duration.zero) {
      size.jumpTo(target);
    } else {
      size.animateTo(target, duration: m.base, curve: m.enter);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DshTokens.of(context);
    final p = DshPalette.of(context);
    final subtitle = this.subtitle;
    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(t.radius.lg)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate: (d) => _drag(context, d),
            onVerticalDragEnd: (_) => _release(context),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                t.space.s20,
                t.space.s8,
                t.space.s8,
                t.space.s12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: handleWidth,
                      height: handleHeight,
                      decoration: BoxDecoration(
                        color: p.inkFaint.withValues(alpha: .6),
                        borderRadius: BorderRadius.circular(t.radius.pill),
                      ),
                    ),
                  ),
                  SizedBox(height: t.space.s8),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: TextStyle(
                                fontSize: t.text.panelTitle,
                                fontWeight: t.text.strong,
                                color: p.ink,
                              ),
                            ),
                            if (subtitle != null)
                              Text(
                                subtitle,
                                style: TextStyle(
                                  fontSize: t.text.label,
                                  fontWeight: t.text.regular,
                                  color: p.inkSoft,
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// Pages inside a sheet (file list → one file's diff): a pushed page slides
/// in from the right while the old one fades; going back runs the other
/// way. Back pops a page before it closes the sheet. Pages do not get the
/// sheet's scroll controller (two pages share the screen mid-turn); the
/// header still drags the sheet.
class DshSheetPager extends StatefulWidget {
  const DshSheetPager({super.key, required this.root});

  final Widget root;

  static DshSheetPagerState of(BuildContext context) =>
      context.findAncestorStateOfType<DshSheetPagerState>()!;

  @override
  State<DshSheetPager> createState() => DshSheetPagerState();
}

class DshSheetPagerState extends State<DshSheetPager>
    with SingleTickerProviderStateMixin {
  /// Pages above the root, bottom to top. Each keeps one id for its life, so
  /// a page under another stays mounted with its state (scroll, input).
  final _pages = <({int id, Widget page})>[];
  late final AnimationController _turn = AnimationController(
    vsync: this,
    value: 1,
  );
  CurvedAnimation? _curve;
  ({int id, Widget page})? _leaving;
  bool _forward = true;
  int _nextId = 1;

  void push(Widget page) =>
      _go(() => _pages.add((id: _nextId++, page: page)), forward: true);

  /// Returns false when already on the first page.
  bool pop() {
    if (_pages.isEmpty) return false;
    _go(() => _leaving = _pages.removeLast(), forward: false);
    return true;
  }

  void _go(VoidCallback change, {required bool forward}) {
    final m = DshTokens.of(context).motion;
    setState(() {
      _leaving = null;
      change();
      _forward = forward;
    });
    _turn.duration = m.base;
    if (m.base == Duration.zero) {
      _turn.value = 1;
      setState(() => _leaving = null);
    } else {
      _turn.forward(from: 0).then((_) {
        if (mounted) setState(() => _leaving = null);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _curve ??= CurvedAnimation(
      parent: _turn,
      curve: DshTokens.of(context).motion.enter,
    );
  }

  @override
  void dispose() {
    _curve?.dispose();
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = _curve!;
    final turning = _turn.value < 1;
    final all = [(id: 0, page: widget.root), ..._pages];
    final top = all.last.id;
    // The page that is fading out: the one pushed over, or the one popped.
    final fading =
        _leaving?.id ??
        (turning && _forward && all.length > 1 ? all[all.length - 2].id : null);
    final leaving = _leaving;
    final entries = [...all, ?leaving];
    // Paint order: hidden pages, then the fading one, then the top page.
    entries.sort((a, b) => _rank(a.id, top, fading) - _rank(b.id, top, fading));
    final slide = Tween(
      begin: Offset(_forward ? 1 : -1, 0),
      end: Offset.zero,
    ).animate(curve);
    return PopScope(
      canPop: _pages.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) pop();
      },
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            for (final entry in entries)
              _PagerSlot(
                key: ValueKey(entry.id),
                hidden: entry.id != top && !(turning && entry.id == fading),
                interactive: entry.id == top,
                opacity: entry.id == fading && turning
                    ? ReverseAnimation(curve)
                    : kAlwaysCompleteAnimation,
                position: entry.id == top && turning
                    ? slide
                    : const AlwaysStoppedAnimation(Offset.zero),
                child: entry.page,
              ),
          ],
        ),
      ),
    );
  }

  static int _rank(int id, int top, int? fading) =>
      id == top ? 2 : (id == fading ? 1 : 0);
}

/// One page in the pager. The wrapper chain is the same in every role, so
/// moving a page between top, fading and hidden never rebuilds it.
class _PagerSlot extends StatelessWidget {
  const _PagerSlot({
    super.key,
    required this.hidden,
    required this.interactive,
    required this.opacity,
    required this.position,
    required this.child,
  });

  final bool hidden;
  final bool interactive;
  final Animation<double> opacity;
  final Animation<Offset> position;
  final Widget child;

  @override
  Widget build(BuildContext context) => Offstage(
    offstage: hidden,
    child: TickerMode(
      enabled: !hidden,
      child: IgnorePointer(
        ignoring: !interactive,
        child: FadeTransition(
          opacity: opacity,
          child: SlideTransition(position: position, child: child),
        ),
      ),
    ),
  );
}
