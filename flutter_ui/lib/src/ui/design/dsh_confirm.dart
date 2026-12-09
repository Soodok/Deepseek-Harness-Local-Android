import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';
import '../glass_panel.dart';
import 'dsh_popup_route.dart';

/// Opens a glass dialog, centred over a dimmed screen, built by [builder]
/// (usually a [DshDialog]). An outside tap and back close it with null.
Future<T?> showDshDialog<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) => Navigator.of(context).push(
  DshPopupRoute<T>(
    motion: DshTokens.of(context).motion,
    scrim: DshDialog.scrimOf(context),
    pageBuilder: builder,
    transition: (context, animation, child) =>
        DshPopIn(animation: animation, child: child),
  ),
);

/// Asks a yes/no question on glass. Answers true only for the action;
/// cancel, an outside tap and back answer false.
Future<bool> showDshConfirm(
  BuildContext context, {
  required String title,
  String? message,
  Widget? body,
  required String confirmLabel,
  Key? confirmKey,
  String cancelLabel = '取消',
  bool destructive = false,
}) async {
  final answer = await showDshDialog<bool>(
    context,
    builder: (context) => DshConfirm(
      title: title,
      message: message,
      body: body,
      confirmLabel: confirmLabel,
      confirmKey: confirmKey,
      cancelLabel: cancelLabel,
      destructive: destructive,
    ),
  );
  return answer ?? false;
}

/// The glass dialog frame: a title (20), an optional message (15) and body,
/// and a row of [actions] on the right, the main one last.
class DshDialog extends StatelessWidget {
  const DshDialog({
    super.key,
    required this.title,
    this.message,
    this.body,
    required this.actions,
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

  /// Extra content under the message, e.g. the files a retraction removes,
  /// or the fields of a small form.
  final Widget? body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = DshTokens.of(context);
    final p = DshPalette.of(context);
    final message = this.message;
    final body = this.body;
    return Padding(
      // A form's keyboard pushes the dialog up instead of covering it.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: maxWidth),
          child: Padding(
            padding: EdgeInsets.all(t.space.s24),
            // Ink lands on a Material inside the glass, above its fill;
            // outside, the fill would hide every splash.
            child: GlassPanel(
              radius: t.radius.lg,
              child: Material(
                type: MaterialType.transparency,
                child: SingleChildScrollView(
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
                      if (body != null) ...[
                        SizedBox(height: t.space.s12),
                        body,
                      ],
                      SizedBox(height: t.space.s20),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: t.space.s8,
                        runSpacing: t.space.s8,
                        children: actions,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A yes/no [DshDialog]: cancel on the left, the action on the right, the
/// action in the bad colour when it destroys something.
class DshConfirm extends StatelessWidget {
  const DshConfirm({
    super.key,
    required this.title,
    this.message,
    this.body,
    required this.confirmLabel,
    this.confirmKey,
    this.cancelLabel = '取消',
    this.destructive = false,
  });

  static const maxWidth = DshDialog.maxWidth;
  static Color scrimOf(BuildContext context) => DshDialog.scrimOf(context);

  final String title;
  final String? message;
  final Widget? body;
  final String confirmLabel;

  /// Finds the action in tests and automation.
  final Key? confirmKey;
  final String cancelLabel;

  /// Paints the action in the bad colour.
  final bool destructive;

  @override
  Widget build(BuildContext context) => DshDialog(
    title: title,
    message: message,
    body: body,
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(false),
        child: Text(cancelLabel),
      ),
      dshDialogAction(
        context,
        key: confirmKey,
        label: confirmLabel,
        destructive: destructive,
        onPressed: () => Navigator.of(context).pop(true),
      ),
    ],
  );
}

/// The main button of a [DshDialog]; [destructive] paints it in the bad
/// colour. A null [onPressed] disables it.
Widget dshDialogAction(
  BuildContext context, {
  Key? key,
  required String label,
  bool destructive = false,
  required VoidCallback? onPressed,
}) {
  final p = DshPalette.of(context);
  return FilledButton(
    key: key,
    style: destructive
        ? FilledButton.styleFrom(
            backgroundColor: p.bad,
            foregroundColor: p.paper,
          )
        : null,
    onPressed: onPressed,
    child: Text(label),
  );
}
