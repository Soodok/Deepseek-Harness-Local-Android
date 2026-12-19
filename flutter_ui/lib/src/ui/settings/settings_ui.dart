// 视觉规范：仓库根目录 VISUAL_SPEC.md。这里的令牌与组件是设置体系的唯一来源，
// 不要在页面里另写数字或另起弹窗；改完跑 test/visual_spec_guard_test.dart。
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';
import '../design/dsh_dissolve.dart';

/// The one type scale of every settings page, dialog and row.
///
/// Seven roles, no half sizes. Page titles and dialog titles share [title];
/// row titles and body copy share [body]; subtitles and explanations share
/// [supporting]; buttons use [label]; footnotes, counts and times use
/// [caption]. [section] is the quiet heading above a group.
abstract final class SettingsType {
  static const double display = 28;
  static const double title = 20;
  static const double section = 13;
  static const double body = 16;
  static const double supporting = 14;
  static const double label = 14;
  static const double caption = 12;

  /// Line height of every list and body line (the reading text of the chat
  /// keeps its own, looser rhythm).
  static const double lineHeight = 1.4;
}

/// The only gaps settings layouts use (4/8 grid).
abstract final class SettingsSpace {
  static const double xs = 4;
  static const double s = 8;
  static const double m = 12;
  static const double l = 16;
  static const double xl = 24;
  static const double xxl = 32;

  /// Page side margin on phones; wide windows get [xl].
  static const double page = 16;

  /// Widest a settings column grows.
  static const double maxWidth = 840;
}

/// The only corner radii settings surfaces use.
abstract final class SettingsRadius {
  static const double xs = 4;
  static const double s = 8;
  static const double m = 12;
  static const double l = 16;
  static const double xl = 28;
}

/// The theme every settings route runs under. It keeps the app's colours and
/// fonts and only replaces what differed from page to page: the type scale,
/// the button family, the dialog surface, list rows and the app bar title.
ThemeData settingsThemeData(ThemeData base, DshColors c) {
  final t = base.textTheme;
  final family = t.bodyLarge?.fontFamily;
  TextStyle role(
    TextStyle? from,
    double size,
    FontWeight weight,
    Color color, [
    double height = SettingsType.lineHeight,
  ]) => (from ?? const TextStyle()).copyWith(
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    letterSpacing: 0,
  );

  ButtonStyle? restyle(ButtonStyle? style, EdgeInsetsGeometry padding) {
    if (style == null) return null;
    final text = style.textStyle?.resolve(const <WidgetState>{});
    return style.copyWith(
      shape: const WidgetStatePropertyAll(StadiumBorder()),
      padding: WidgetStatePropertyAll(padding),
      textStyle: WidgetStatePropertyAll(
        (text ?? TextStyle(fontFamily: family)).copyWith(
          fontSize: SettingsType.label,
          fontWeight: FontWeight.w600,
          letterSpacing: 0,
        ),
      ),
    );
  }

  final dark = base.brightness == Brightness.dark;
  final fieldRadius = BorderRadius.circular(SettingsRadius.m);
  final input = base.inputDecorationTheme;
  return base.copyWith(
    colorScheme: base.colorScheme.copyWith(
      error: c.bad,
      onError: Colors.white,
      surfaceContainerHigh: c.surfaceRaised,
    ),
    textTheme: t.copyWith(
      displaySmall: role(t.displaySmall, SettingsType.display, FontWeight.w600, c.ink, 1.2),
      titleLarge: role(t.titleLarge, SettingsType.title, FontWeight.w600, c.ink, 1.3),
      titleMedium: role(t.titleMedium, SettingsType.body, FontWeight.w600, c.ink),
      titleSmall: role(t.titleSmall, SettingsType.supporting, FontWeight.w600, c.ink),
      bodyLarge: role(t.bodyLarge, SettingsType.body, FontWeight.w400, c.ink),
      bodyMedium: role(t.bodyMedium, SettingsType.supporting, FontWeight.w400, c.ink),
      bodySmall: role(t.bodySmall ?? t.bodyMedium, SettingsType.caption, FontWeight.w400, c.inkSoft),
      labelLarge: role(t.labelLarge ?? t.bodyMedium, SettingsType.label, FontWeight.w600, c.ink),
      labelMedium: role(t.labelMedium, SettingsType.caption, FontWeight.w500, c.inkSoft),
      labelSmall: role(t.labelSmall ?? t.labelMedium, SettingsType.caption, FontWeight.w500, c.inkSoft),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: c.paper,
      foregroundColor: c.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: role(t.titleLarge, SettingsType.title, FontWeight.w600, c.ink, 1.3),
    ),
    listTileTheme: base.listTileTheme.copyWith(
      titleTextStyle: role(t.bodyLarge, SettingsType.body, FontWeight.w400, c.ink),
      subtitleTextStyle: role(t.bodyMedium, SettingsType.supporting, FontWeight.w400, c.inkSoft),
      leadingAndTrailingTextStyle: role(t.bodyMedium, SettingsType.supporting, FontWeight.w400, c.inkSoft),
      contentPadding: const EdgeInsets.symmetric(horizontal: SettingsSpace.l),
      horizontalTitleGap: SettingsSpace.l,
      minLeadingWidth: 24,
      minVerticalPadding: SettingsSpace.m,
      iconColor: c.inkSoft,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: restyle(
        base.filledButtonTheme.style,
        const EdgeInsets.symmetric(horizontal: SettingsSpace.xl),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: restyle(
        base.outlinedButtonTheme.style,
        const EdgeInsets.symmetric(horizontal: SettingsSpace.xl),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: restyle(
        base.textButtonTheme.style,
        const EdgeInsets.symmetric(horizontal: SettingsSpace.m),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        textStyle: WidgetStatePropertyAll(
          role(t.labelLarge ?? t.bodyMedium, SettingsType.label, FontWeight.w600, c.ink),
        ),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surfaceRaised,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shadowColor: Colors.black.withValues(alpha: dark ? .5 : .18),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SettingsRadius.xl),
        side: BorderSide(color: c.line.withValues(alpha: dark ? .7 : .5)),
      ),
      titleTextStyle: role(t.titleLarge, SettingsType.title, FontWeight.w600, c.ink, 1.3),
      contentTextStyle: role(t.bodyMedium, SettingsType.supporting, FontWeight.w400, c.inkSoft, 1.45),
      insetPadding: const EdgeInsets.all(SettingsSpace.xl),
      actionsPadding: const EdgeInsets.fromLTRB(
        SettingsSpace.xl,
        0,
        SettingsSpace.xl,
        SettingsSpace.xl,
      ),
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 360),
    ),
    cardTheme: base.cardTheme.copyWith(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SettingsRadius.l),
      ),
    ),
    snackBarTheme: base.snackBarTheme.copyWith(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SettingsRadius.m),
      ),
    ),
    inputDecorationTheme: input.copyWith(
      border: UnderlineInputBorder(borderRadius: fieldRadius, borderSide: BorderSide.none),
      enabledBorder: UnderlineInputBorder(borderRadius: fieldRadius, borderSide: BorderSide.none),
      focusedBorder: UnderlineInputBorder(
        borderRadius: fieldRadius,
        borderSide: BorderSide(color: c.ice, width: 1.6),
      ),
      errorBorder: UnderlineInputBorder(
        borderRadius: fieldRadius,
        borderSide: BorderSide(color: c.bad, width: 1.2),
      ),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: SettingsSpace.l,
        vertical: SettingsSpace.m,
      ),
    ),
  );
}

/// Puts [child] under the settings theme ([settingsThemeData]).
class SettingsTheme extends StatelessWidget {
  const SettingsTheme({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Theme(
    data: settingsThemeData(Theme.of(context), DshPalette.of(context)),
    child: child,
  );
}

/// The page route of every settings page: settings theme, and one shared-axis
/// transition (the new page slides in 24 px while it fades in; the page below
/// slides back a little). Reduced motion swaps pages without movement.
class SettingsPageRoute<T> extends MaterialPageRoute<T> {
  SettingsPageRoute({
    required WidgetBuilder builder,
    super.settings,
    super.fullscreenDialog,
  }) : super(builder: (context) => SettingsTheme(child: Builder(builder: builder)));

  @override
  Duration get transitionDuration => DshMotion.pageEnter;

  @override
  Duration get reverseTransitionDuration => DshMotion.pageExit;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => _SharedAxisTransition(
    animation: animation,
    secondaryAnimation: secondaryAnimation,
    reducedMotion: MediaQuery.maybeDisableAnimationsOf(context) ?? false,
    child: child,
  );
}

/// The shared-axis wrapper as a stateful widget so the [CurvedAnimation]s are
/// created once per route and disposed with it. Creating them in the route's
/// buildTransitions leaked a listener on the route animation every rebuild.
class _SharedAxisTransition extends StatefulWidget {
  const _SharedAxisTransition({
    required this.animation,
    required this.secondaryAnimation,
    required this.reducedMotion,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final bool reducedMotion;
  final Widget child;

  @override
  State<_SharedAxisTransition> createState() => _SharedAxisTransitionState();
}

class _SharedAxisTransitionState extends State<_SharedAxisTransition> {
  CurvedAnimation? _enter;
  CurvedAnimation? _below;

  CurvedAnimation _curve(Animation<double> parent) => CurvedAnimation(
    parent: parent,
    curve: const DshMotion().enter,
    reverseCurve: const DshMotion().exit,
  );

  void _sync() {
    if (_enter?.parent != widget.animation) {
      _enter?.dispose();
      _enter = _curve(widget.animation);
    }
    if (_below?.parent != widget.secondaryAnimation) {
      _below?.dispose();
      _below = _curve(widget.secondaryAnimation);
    }
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_SharedAxisTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    _enter?.dispose();
    _below?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.reducedMotion) return widget.child;
    final enter = _enter!;
    final below = _below!;
    const travel = 24.0;
    return AnimatedBuilder(
      animation: Listenable.merge([enter, below]),
      child: widget.child,
      builder: (context, child) {
        final dx = travel * (1 - enter.value) - travel * .5 * below.value;
        final opacity = enter.value.clamp(0.0, 1.0);
        // Keep the tree shape fixed for the whole transition: swapping the
        // Opacity in and out would remount the page and rerun its initState.
        return Transform.translate(
          offset: Offset(dx, 0),
          child: Opacity(opacity: opacity, child: child),
        );
      },
    );
  }
}

/// Opens a settings dialog. Same arguments as [showDialog]; differences:
///
/// * the page behind blurs and dims *with* the entrance (σ 0 → 16 and the
///   scrim alpha follow the same curve), and back out with the exit, instead
///   of the blur appearing in one frame when the fade ends;
/// * the panel itself pops in (scale + fade); it carries no BackdropFilter of
///   its own, so fading it is safe;
/// * it leaves by dissolving where it stands ([DshDissolve]): the scale holds
///   at the frame the exit begins, and panel, blur and scrim fade together;
/// * the themes at [context] (the settings theme included) are carried over.
Future<T?> showSettingsDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  return navigator.push<T>(
    SettingsDialogRoute<T>(
      builder: (context) => themes.wrap(
        SettingsTheme(child: Builder(builder: builder)),
      ),
      dismissible: barrierDismissible,
      motion: DshTokens.of(context).motion,
      settings: routeSettings,
    ),
  );
}

class SettingsDialogRoute<T> extends PopupRoute<T> {
  SettingsDialogRoute({
    required this.builder,
    required this.motion,
    this.dismissible = true,
    super.settings,
  });

  final WidgetBuilder builder;
  final DshMotion motion;
  final bool dismissible;

  /// Blur radius and scrim strength once the dialog is fully in.
  static const double sigma = 16;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => dismissible;

  @override
  String get barrierLabel => '关闭';

  @override
  Duration get transitionDuration => motion.slow;

  @override
  Duration get reverseTransitionDuration => DshDissolve.of(motion);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => _DialogStage(
    animation: animation,
    motion: motion,
    child: Builder(builder: builder),
  );
}

/// Scrim, blur and panel of one settings dialog, on one exit state: the
/// exit starts from what is on screen and all three dissolve together.
class _DialogStage extends StatefulWidget {
  const _DialogStage({
    required this.animation,
    required this.motion,
    required this.child,
  });

  final Animation<double> animation;
  final DshMotion motion;
  final Widget child;

  @override
  State<_DialogStage> createState() => _DialogStageState();
}

class _DialogStageState extends State<_DialogStage> {
  late DshExitTracker _exit = DshExitTracker(widget.animation);

  @override
  void didUpdateWidget(_DialogStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _exit.dispose();
      _exit = DshExitTracker(widget.animation);
    }
  }

  @override
  void dispose() {
    _exit.dispose();
    super.dispose();
  }

  /// How far in the veil (scrim and blur) and the panel's fade are.
  double _faded() {
    final motion = widget.motion;
    if (_exit.exiting) {
      return motion.enter.transform(_exit.held).clamp(0.0, 1.0) * _exit.left;
    }
    return motion.shown(widget.animation, motion.enter).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final motion = widget.motion;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final media = MediaQuery.of(context);
    final solid = media.highContrast || media.disableAnimations;
    final scrimAlpha = dark ? .48 : .28;
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: widget.animation,
              builder: (context, _) {
                final v = _faded();
                final scrim = ColoredBox(
                  color: Colors.black.withValues(
                    alpha: (solid ? scrimAlpha + .14 : scrimAlpha) * v,
                  ),
                );
                final s = solid ? 0.0 : SettingsDialogRoute.sigma * v;
                return BackdropFilter(
                  enabled: s > 0,
                  filter: ui.ImageFilter.blur(
                    sigmaX: s,
                    sigmaY: s,
                    tileMode: TileMode.clamp,
                  ),
                  child: scrim,
                );
              },
            ),
          ),
        ),
        AnimatedBuilder(
          animation: widget.animation,
          child: widget.child,
          builder: (context, child) {
            // The entrance pops in with the settle overshoot; the exit holds
            // that scale where it was and only fades (no shrinking back).
            final shown = _exit.exiting
                ? motion.settle.transform(_exit.held)
                : motion.shown(widget.animation, motion.settle);
            // Same tree in every frame (DshFadeBox at 1 paints without a
            // layer); swapping it out would remount the dialog and its state.
            return DshFadeBox(
              opacity: _faded(),
              child: Transform.scale(
                scale: motion.popFrom + (1 - motion.popFrom) * shown,
                child: child,
              ),
            );
          },
        ),
      ],
    );
  }
}

/// The one dialog panel of settings: optional icon, title, content, actions.
/// Width min(screen − 48, 360), padding 24, radius 28, the dialog theme's
/// surface. Long content scrolls inside; the actions stay visible.
class SettingsDialogSurface extends StatelessWidget {
  const SettingsDialogSurface({
    super.key,
    required this.title,
    required this.child,
    this.actions = const [],
    this.icon,
    this.danger = false,
    this.scrollable = false,
  });

  final String title;
  final Widget child;
  final List<Widget> actions;
  final IconData? icon;

  /// Wraps [child] in a scroll view (text that may run long). Leave false
  /// when the child scrolls or flexes on its own.
  final bool scrollable;

  /// Tints the icon chip with the error colour.
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = DshPalette.of(context);
    final accent = danger ? c.bad : c.ice;
    return Dialog(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          SettingsSpace.xl,
          SettingsSpace.xl,
          SettingsSpace.xl,
          actions.isEmpty ? SettingsSpace.xl : SettingsSpace.l,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (icon != null) ...[
              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: .14),
                    borderRadius: BorderRadius.circular(SettingsRadius.m),
                  ),
                  child: Icon(icon, size: 24, color: accent),
                ),
              ),
              const SizedBox(height: SettingsSpace.l),
            ],
            Semantics(
              header: true,
              child: Text(title, style: theme.dialogTheme.titleTextStyle),
            ),
            const SizedBox(height: SettingsSpace.l),
            if (scrollable)
              Flexible(
                child: DefaultTextStyle.merge(
                  style: theme.dialogTheme.contentTextStyle,
                  child: SingleChildScrollView(child: child),
                ),
              )
            else
              // The child may be a Flexible of its own; it must stay the
              // direct flex child of this column.
              DefaultTextStyle.merge(
                style: theme.dialogTheme.contentTextStyle,
                child: child,
              ),
            if (actions.isNotEmpty) ...[
              const SizedBox(height: SettingsSpace.l),
              SettingsDialogActions(children: actions),
            ],
          ],
        ),
      ),
    );
  }
}

/// Dialog buttons: right-aligned, 8 apart, wrapping when they do not fit.
class SettingsDialogActions extends StatelessWidget {
  const SettingsDialogActions({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.end,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: SettingsSpace.s,
    runSpacing: SettingsSpace.xs,
    children: children,
  );
}

/// The filled button style of a destructive action (delete, uninstall,
/// clear, reset, revoke): error fill, white label.
ButtonStyle settingsDangerStyle(BuildContext context) {
  final c = DshPalette.of(context);
  return FilledButton.styleFrom(
    backgroundColor: c.bad,
    foregroundColor: Colors.white,
  );
}

/// A yes/no confirmation. The confirm button names the action (verb +
/// object); [danger] makes it the error-filled destructive variant.
class SettingsConfirmDialog extends StatelessWidget {
  const SettingsConfirmDialog({
    super.key,
    required this.title,
    required this.message,
    required this.confirmKey,
    required this.confirmLabel,
    this.cancelLabel = '取消',
    this.danger = false,
    this.icon,
  });

  final String title;
  final String message;
  final Key confirmKey;
  final String confirmLabel;
  final String cancelLabel;
  final bool danger;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => SettingsDialogSurface(
    title: title,
    icon: icon,
    danger: danger,
    scrollable: true,
    actions: [
      TextButton(
        autofocus: danger,
        onPressed: () => Navigator.of(context).pop(false),
        child: Text(cancelLabel),
      ),
      FilledButton(
        key: confirmKey,
        style: danger ? settingsDangerStyle(context) : null,
        onPressed: () => Navigator.of(context).pop(true),
        child: Text(confirmLabel),
      ),
    ],
    child: Text(message),
  );
}

/// Asks a yes/no question; null (dismissed) counts as no.
Future<bool> showSettingsConfirm(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  Key confirmKey = const ValueKey('settings-confirm'),
  String cancelLabel = '取消',
  bool danger = false,
  IconData? icon,
}) async =>
    await showSettingsDialog<bool>(
      context: context,
      builder: (_) => SettingsConfirmDialog(
        title: title,
        message: message,
        confirmKey: confirmKey,
        confirmLabel: confirmLabel,
        cancelLabel: cancelLabel,
        danger: danger,
        icon: icon,
      ),
    ) ??
    false;

/// One option of [showSettingsChoice].
class SettingsChoice<T> {
  const SettingsChoice(this.value, this.label, {this.subtitle, this.enabled = true});
  final T value;
  final String label;
  final String? subtitle;
  final bool enabled;
}

/// A single choice: rows with a leading radio mark, the current one tinted.
/// Tapping a row chooses it and closes the dialog; no confirm button.
Future<T?> showSettingsChoice<T>(
  BuildContext context, {
  required String title,
  required List<SettingsChoice<T>> choices,
  T? selected,
  String? message,
}) => showSettingsDialog<T>(
  context: context,
  builder: (context) => SettingsDialogSurface(
    title: title,
    scrollable: true,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (message != null) ...[
          Text(message),
          const SizedBox(height: SettingsSpace.m),
        ],
        for (final choice in choices)
          SettingsChoiceRow(
            label: choice.label,
            subtitle: choice.subtitle,
            selected: choice.value == selected,
            onTap: choice.enabled
                ? () => Navigator.of(context).pop(choice.value)
                : null,
          ),
      ],
    ),
  ),
);

/// A row of a single-choice list: radio mark, label, optional subtitle.
class SettingsChoiceRow extends StatelessWidget {
  const SettingsChoiceRow({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.subtitle,
  });

  final String label;
  final String? subtitle;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = DshPalette.of(context);
    final theme = Theme.of(context);
    final enabled = onTap != null;
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      button: true,
      child: Material(
        color: selected ? c.ice.withValues(alpha: .10) : Colors.transparent,
        borderRadius: BorderRadius.circular(SettingsRadius.m),
        child: InkWell(
          borderRadius: BorderRadius.circular(SettingsRadius.m),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SettingsSpace.m,
                vertical: SettingsSpace.s,
              ),
              child: Row(
                children: [
                  Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 24,
                    color: !enabled
                        ? c.inkFaint.withValues(alpha: .5)
                        : selected
                        ? c.ice
                        : c.inkSoft,
                  ),
                  const SizedBox(width: SettingsSpace.l),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: enabled ? c.ink : c.inkFaint,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: c.inkSoft,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A one-button notice ("知道了").
Future<void> showSettingsNotice(
  BuildContext context, {
  required String title,
  required String message,
  String actionLabel = '知道了',
  IconData? icon,
}) => showSettingsDialog<void>(
  context: context,
  builder: (context) => SettingsDialogSurface(
    title: title,
    icon: icon,
    scrollable: true,
    actions: [
      FilledButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(actionLabel),
      ),
    ],
    child: Text(message),
  ),
);
