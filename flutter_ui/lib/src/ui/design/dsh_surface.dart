import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';

enum DshSurfaceKind {
  /// Notices, approvals, questions, files, tool shells.
  card,

  /// Execution groups, change capsules, retry notes.
  capsule,

  /// Terminal output, diffs, code blocks.
  inset,
}

/// A state colours a surface's border and icons, never its fill.
enum DshTone { neutral, good, warn, bad }

/// The one surface every card, capsule and inset block is drawn on.
class DshSurface extends StatefulWidget {
  const DshSurface({
    super.key,
    this.kind = DshSurfaceKind.card,
    this.tone = DshTone.neutral,
    this.compact = false,
    this.padding,
    this.height,
    this.onTap,
    required this.child,
  });

  /// A capsule row: icon, label and a trailing arrow (or [trailing]).
  DshSurface.capsule({
    super.key,
    required IconData icon,
    required String label,
    Widget? trailing,
    this.tone = DshTone.neutral,
    this.onTap,
  }) : kind = DshSurfaceKind.capsule,
       compact = false,
       padding = null,
       height = null,
       child = _CapsuleRow(icon: icon, label: label, trailing: trailing);

  static const capsuleHeight = 36.0;
  static const capsuleIcon = 16.0;

  /// The font plain text in an inset block (terminal, diff, code) uses.
  static const monoFamily = 'monospace';

  final DshSurfaceKind kind;
  final DshTone tone;

  /// Cards only: 12 padding instead of 16.
  final bool compact;

  /// Replaces the padding the kind would give, for a card whose first row
  /// carries its own spacing (a header with a trailing action).
  final EdgeInsetsGeometry? padding;

  /// Capsules only: a row that sits in a denser rhythm than the 36 default
  /// (the transcript's execution rows) passes its own height.
  final double? height;
  final VoidCallback? onTap;
  final Widget child;

  @override
  State<DshSurface> createState() => _DshSurfaceState();
}

class _DshSurfaceState extends State<DshSurface> {
  bool _pressed = false;

  void _press(bool down) {
    if (_pressed != down) setState(() => _pressed = down);
  }

  @override
  Widget build(BuildContext context) {
    final t = DshTokens.of(context);
    final p = DshPalette.of(context);
    final toneColor = switch (widget.tone) {
      DshTone.neutral => null,
      DshTone.good => p.good,
      DshTone.warn => p.warn,
      DshTone.bad => p.bad,
    };
    final inset = widget.kind == DshSurfaceKind.inset;
    final radius = switch (widget.kind) {
      DshSurfaceKind.card => t.radius.md,
      DshSurfaceKind.capsule => t.radius.pill,
      DshSurfaceKind.inset => t.radius.sm,
    };
    final padding =
        widget.padding ??
        switch (widget.kind) {
          DshSurfaceKind.card => EdgeInsets.all(
            widget.compact ? t.space.cardPaddingCompact : t.space.cardPadding,
          ),
          DshSurfaceKind.capsule => EdgeInsets.symmetric(
            horizontal: t.space.s12,
          ),
          DshSurfaceKind.inset => EdgeInsets.all(t.space.s12),
        };
    Widget surface = DecoratedBox(
      decoration: BoxDecoration(
        color: inset ? p.paperDeep : p.surface,
        borderRadius: BorderRadius.circular(radius),
        border: inset ? null : Border.all(color: toneColor ?? p.line),
      ),
      child: Padding(
        padding: padding,
        child: DefaultTextStyle.merge(
          // Plain text reads as body text, or as code in an inset block, so
          // callers do not repeat sizes.
          style: inset
              ? TextStyle(
                  fontFamily: DshSurface.monoFamily,
                  fontSize: t.text.mono,
                  color: p.ink,
                )
              : TextStyle(
                  fontSize: t.text.body,
                  fontWeight: t.text.regular,
                  color: p.ink,
                ),
          child: IconTheme.merge(
            data: IconThemeData(color: toneColor ?? p.inkSoft),
            child: widget.child,
          ),
        ),
      ),
    );
    if (widget.kind == DshSurfaceKind.capsule) {
      surface = SizedBox(
        height: widget.height ?? DshSurface.capsuleHeight,
        child: surface,
      );
    }
    final onTap = widget.onTap;
    if (onTap == null) return surface;
    // One button for the reader, named by everything written inside it.
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _press(true),
          onTapUp: (_) => _press(false),
          onTapCancel: () => _press(false),
          onTap: onTap,
          child: AnimatedScale(
            scale: _pressed ? t.motion.pressScale : 1,
            duration: t.motion.fast,
            curve: t.motion.enter,
            child: surface,
          ),
        ),
      ),
    );
  }
}

class _CapsuleRow extends StatelessWidget {
  const _CapsuleRow({required this.icon, required this.label, this.trailing});

  final IconData icon;
  final String label;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = DshTokens.of(context);
    final p = DshPalette.of(context);
    return Center(
      widthFactor: 1,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: DshSurface.capsuleIcon),
          SizedBox(width: t.space.s8),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: t.text.label,
                fontWeight: t.text.regular,
                color: p.ink,
              ),
            ),
          ),
          SizedBox(width: t.space.s4),
          trailing ??
              const Icon(Icons.chevron_right, size: DshSurface.capsuleIcon),
        ],
      ),
    );
  }
}
