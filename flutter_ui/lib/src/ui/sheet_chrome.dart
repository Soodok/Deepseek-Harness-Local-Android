import 'package:material_ui/material_ui.dart';

import '../theme/dsh_theme.dart';

/// The top of every picker sheet: a grab handle, a title with an optional
/// one-line explanation under it, and a close button.
class SheetHeader extends StatelessWidget {
  const SheetHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.onClose,
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 34,
            height: 4,
            margin: const EdgeInsets.only(top: 4, bottom: 10),
            decoration: BoxDecoration(
              color: palette.inkFaint.withValues(alpha: .6),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: palette.ink,
                        fontSize: 19,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                    if (subtitle case final String text) ...[
                      const SizedBox(height: 3),
                      Text(
                        text,
                        style: TextStyle(
                          color: palette.inkSoft,
                          fontSize: 12.5,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (onClose != null)
                IconButton(
                  tooltip: '关闭',
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A small rounded label for a state, such as 运行中 or 已完成.
class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  /// A change of state tints the pill over and cross-fades the words, so a
  /// card turning from 运行中 to 已完成 reads as one event.
  @override
  Widget build(BuildContext context) {
    final calm = MediaQuery.disableAnimationsOf(context);
    return AnimatedContainer(
      duration: calm ? Duration.zero : const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: AnimatedSize(
        duration: calm ? Duration.zero : const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        child: AnimatedSwitcher(
          duration: calm ? Duration.zero : const Duration(milliseconds: 200),
          child: Text(
            label,
            key: ValueKey(label),
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
        ),
      ),
    );
  }
}
