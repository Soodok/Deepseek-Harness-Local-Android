import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';
import '../glass_panel.dart';
import 'dsh_popup_route.dart';

/// Asks a yes/no question on glass, centred over a dimmed screen. Answers
/// true only for the action; cancel, an outside tap and back answer false.
Future<bool> showDshConfirm(
  BuildContext context, {
  required String title,
  String? message,
  Widget? body,
  required String confirmLabel,
  String cancelLabel = '取消',
  bool destructive = false,
}) async {
  final motion = DshTokens.of(context).motion;
  final answer = await Navigator.of(context).push(
    DshPopupRoute<bool>(
      motion: motion,
      scrim: DshConfirm.scrimOf(context),
      pageBuilder: (context) => DshConfirm(
        title: title,
        message: message,
        body: body,
        confirmLabel: confirmLabel,
        cancelLabel: cancelLabel,
        destructive: destructive,
      ),
      transition: (context, animation, child) =>
          DshPopIn(animation: animation, child: child),
    ),
  );
  return answer ?? false;
}

class DshConfirm extends StatelessWidget {
  const DshConfirm({
    super.key,
    required this.title,
    this.message,
    this.body,
    required this.confirmLabel,
    this.cancelLabel = '取消',
    this.destructive = false,
  });

  static const maxWidth = 360.0;

  /// Dims what is behind. Always a dark veil: the palette's ink is light in
  /// the dark theme and would brighten the screen instead.
  static Color scrimOf(BuildContext context) {
    final theme = Theme.of(context);
    final light = theme.brightness == Brightness.light;
    return theme.colorScheme.scrim.withValues(alpha: light ? .28 : .5);
  }

  final String title;
  final String? message;

  /// Extra content under the message, e.g. the files a retraction removes.
  final Widget? body;
  final String confirmLabel;
  final String cancelLabel;

  /// Paints the action in the bad colour.
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final t = DshTokens.of(context);
    final p = DshPalette.of(context);
    final message = this.message;
    final body = this.body;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: Padding(
          padding: EdgeInsets.all(t.space.s24),
          child: Material(
            type: MaterialType.transparency,
            child: GlassPanel(
              radius: t.radius.lg,
              child: Padding(
                padding: EdgeInsets.all(t.space.s20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: t.text.panelTitle,
                        fontWeight: t.text.strong,
                        color: p.ink,
                      ),
                    ),
                    if (message != null) ...[
                      SizedBox(height: t.space.s8),
                      Text(
                        message,
                        style: TextStyle(
                          fontSize: t.text.body,
                          fontWeight: t.text.regular,
                          color: p.inkSoft,
                        ),
                      ),
                    ],
                    if (body != null) ...[SizedBox(height: t.space.s12), body],
                    SizedBox(height: t.space.s20),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(false),
                          child: Text(cancelLabel),
                        ),
                        SizedBox(width: t.space.s8),
                        FilledButton(
                          style: destructive
                              ? FilledButton.styleFrom(
                                  backgroundColor: p.bad,
                                  foregroundColor: p.paper,
                                )
                              : null,
                          onPressed: () => Navigator.of(context).pop(true),
                          child: Text(confirmLabel),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
