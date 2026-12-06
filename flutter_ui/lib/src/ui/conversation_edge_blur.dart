import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// Softens only the transcript edges; chrome and the single scroll tree stay put.
class ConversationEdgeBlur extends StatefulWidget {
  const ConversationEdgeBlur({
    super.key,
    required this.child,
    this.contentInsets = EdgeInsets.zero,
    this.showTop = true,
    this.showBottom = true,
  });

  final Widget child;

  /// Measured floating chrome footprints. The full-width effect covers their
  /// transparent gutters as well as feathering into the readable transcript.
  final EdgeInsets contentInsets;
  final bool showTop;
  final bool showBottom;
  static const double topExtent = 64;
  static const double bottomExtent = 64;

  /// The feather starts inside the chrome pane, not at its bottom edge: the
  /// pane's own padding leaves a strip of hard text right where the band would
  /// otherwise begin, which reads as the outline snapping back into focus.
  static const double overlap = 16;

  @override
  State<ConversationEdgeBlur> createState() => _ConversationEdgeBlurState();
}

class _ConversationEdgeBlurState extends State<ConversationEdgeBlur> {
  final _edges = ValueNotifier<(double, double)>((0, 0));
  BuildContext? _source;

  void _observe(ScrollMetrics metrics, BuildContext? source) {
    if (metrics.axis != Axis.vertical) return;
    _source = source;
    final reversed = metrics.axisDirection == AxisDirection.up;
    final before = reversed ? metrics.extentAfter : metrics.extentBefore;
    final after = reversed ? metrics.extentBefore : metrics.extentAfter;
    _edges.value = (
      (before / ConversationEdgeBlur.topExtent).clamp(0.0, 1.0),
      (after / ConversationEdgeBlur.bottomExtent).clamp(0.0, 1.0),
    );
  }

  @override
  void didUpdateWidget(ConversationEdgeBlur oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A transcript can become an empty, non-scrolling placeholder. Do not leave
    // the removed viewport's edge strengths on that placeholder.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _source?.mounted == false) _edges.value = (0, 0);
    });
  }

  @override
  void dispose() {
    _edges.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final calm =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.highContrastOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    final blurEnabled = !calm && MediaQuery.viewInsetsOf(context).bottom == 0;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) {
          _observe(notification.metrics, notification.context);
        }
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) {
            _observe(notification.metrics, notification.context);
          }
          return false;
        },
        child: ClipRect(
          child: LayoutBuilder(
            builder: (context, constraints) => Stack(
              fit: StackFit.expand,
              children: [
                widget.child,
                Positioned.fill(
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: ValueListenableBuilder<(double, double)>(
                        valueListenable: _edges,
                        builder: (context, edges, _) => Stack(
                          children: [
                            if (widget.showTop)
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                height:
                                    math.max(
                                      0,
                                      widget.contentInsets.top -
                                          ConversationEdgeBlur.overlap,
                                    ) +
                                    math.min(
                                      ConversationEdgeBlur.topExtent,
                                      widget.contentInsets.top +
                                          (constraints.maxHeight -
                                                  widget.contentInsets.top) /
                                              3,
                                    ),
                                child: _Edge(
                                  key: const ValueKey('conversation-edge-top'),
                                  top: true,
                                  extension: math.max(
                                    0,
                                    widget.contentInsets.top -
                                        ConversationEdgeBlur.overlap,
                                  ),
                                  strength: blurEnabled ? edges.$1 : 0,
                                ),
                              ),
                            if (widget.showBottom)
                              Positioned(
                                bottom: 0,
                                left: 0,
                                right: 0,
                                height:
                                    math.max(
                                      0,
                                      widget.contentInsets.bottom -
                                          ConversationEdgeBlur.overlap,
                                    ) +
                                    math.min(
                                      ConversationEdgeBlur.bottomExtent,
                                      widget.contentInsets.bottom +
                                          (constraints.maxHeight -
                                                  widget.contentInsets.bottom) /
                                              3,
                                    ),
                                child: _Edge(
                                  key: const ValueKey(
                                    'conversation-edge-bottom',
                                  ),
                                  top: false,
                                  extension: math.max(
                                    0,
                                    widget.contentInsets.bottom -
                                        ConversationEdgeBlur.overlap,
                                  ),
                                  strength: blurEnabled ? edges.$2 : 0,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Edge extends StatelessWidget {
  const _Edge({
    super.key,
    required this.top,
    required this.strength,
    this.extension = 0,
  });

  final bool top;
  final double strength;
  final double extension;

  // Overlapping light filters soften the transition without a colour veil.
  //
  // 两层而不是四层：每层 BackdropFilter 都是一次整条带区的离屏渲染 + 高斯采样，
  // 上下边缘各一组，首屏就叠 4 层（加上输入区玻璃共 6 层），滚动时 10 层。
  // 实测 30 次拖拽：四层 889 ms，两层与关掉模糊接近（见 2026-12-05 性能报告）。
  // 视觉上仍是连续渐变 —— 内外两组 sigma 与 span 保留原来的跨度与叠加顺序，
  // 只是省掉中间两档贡献很小的过渡层。
  static const _sigmas = [.52, .78, .94];
  static const _spans = [1.0, .70, .40];

  @override
  Widget build(BuildContext context) {
    if (strength == 0) return const SizedBox.expand();
    return LayoutBuilder(
      builder: (context, constraints) {
        final band = constraints.maxHeight - extension;
        return Stack(
          fit: StackFit.expand,
          children: [
            for (var i = 0; i < _sigmas.length; i++)
              Positioned(
                top: top ? 0 : null,
                bottom: top ? null : 0,
                left: 0,
                right: 0,
                height: extension + band * _spans[i],
                child: ClipRect(
                  child: BackdropFilter(
                    filter: ui.ImageFilter.blur(
                      sigmaX: _sigmas[i] * strength,
                      sigmaY: _sigmas[i] * strength,
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
