import 'package:material_ui/material_ui.dart';

/// Corner radii. Every rounded shape in the conversation UI picks one.
@immutable
class DshRadii {
  const DshRadii({this.xs = 6, this.sm = 10, this.md = 16, this.lg = 28});

  /// Small tags: exit codes, effort labels, status labels.
  final double xs;

  /// Inset blocks: terminal output, diffs, code blocks.
  final double sm;

  /// Cards: notices, approvals, questions, tools, files.
  final double md;

  /// Glass panels, sheet top corners, confirm boxes.
  final double lg;

  /// Fully round: capsules, buttons, fields, the header.
  double get pill => 999;
}

/// The only gaps the conversation UI uses.
@immutable
class DshSpacing {
  const DshSpacing();

  double get s4 => 4;
  double get s8 => 8;
  double get s12 => 12;
  double get s16 => 16;
  double get s20 => 20;
  double get s24 => 24;

  double get cardPadding => s16;
  double get cardPaddingCompact => s12;
  double get rowGap => s8;
  double get sectionGap => s20;
}

/// Font sizes (logical px; the display-size factor scales the whole canvas).
@immutable
class DshTypeScale {
  const DshTypeScale({
    this.display = 28,
    this.panelTitle = 20,
    this.cardTitle = 16,
    this.body = 15,
    this.label = 13,
    this.meta = 12,
    this.mono = 13,
    this.caption = 11,
  });

  /// The one large line on an empty screen, such as the new-chat greeting.
  final double display;
  final double panelTitle;
  final double cardTitle;
  final double body;
  final double label;
  final double meta;
  final double mono;

  /// The quiet time beside a list title, such as a drawer row's 1 小时前.
  final double caption;

  FontWeight get regular => FontWeight.w400;
  FontWeight get strong => FontWeight.w600;
}

/// Durations, curves and the few motion distances, "moderately springy".
@immutable
class DshMotion {
  /// Shared settings page transitions and the popup dissolve timing. UI code
  /// reads these tokens instead of writing durations or curves of its own.
  static const pageEnter = Duration(milliseconds: 300);
  static const pageExit = Duration(milliseconds: 210);
  static const dissolveDuration = Duration(milliseconds: 200);

  const DshMotion({
    this.fast = const Duration(milliseconds: 150),
    this.base = const Duration(milliseconds: 240),
    this.slow = const Duration(milliseconds: 360),
    this.exitFactor = 0.7,
    this.enter = Curves.easeOutCubic,
    this.settle = const Cubic(0.34, 1.36, 0.64, 1),
    this.exit = Curves.easeInCubic,
    this.stagger = const Duration(milliseconds: 40),
    this.staggerMax = 6,
    this.caretBlink = const Duration(milliseconds: 530),
    this.shimmer = const Duration(milliseconds: 1400),
    this.breathe = const Duration(milliseconds: 1200),
    this.popFrom = 0.92,
    this.pressScale = 0.975,
    this.liftScale = 1.03,
    this.rise = 6,
    this.travel = 8,
    this.loops = true,
  });

  /// Press, colour and icon changes.
  final Duration fast;

  /// Row entrance, expand and collapse, content swaps.
  final Duration base;

  /// Panels and sheets coming in, cards changing places.
  final Duration slow;

  /// Every exit takes this share of its entrance.
  final double exitFactor;

  /// Entrances and expansion.
  final Curve enter;

  /// A slight overshoot (~4 %): panels and confirm boxes landing, done
  /// marks, capsules appearing. Nothing else.
  final Curve settle;

  /// Exits, which never bounce: they start slow and speed away.
  final Curve exit;

  /// Each staggered row waits this much longer than the one before...
  final Duration stagger;

  /// ...up to this many rows; later rows come with the last of them.
  final int staggerMax;

  /// Loop periods, kept as they are.
  final Duration caretBlink;
  final Duration shimmer;
  final Duration breathe;

  /// Scale a panel or confirm box grows from.
  final double popFrom;

  /// Scale of a pressed surface.
  final double pressScale;

  /// Scale of a row being dragged.
  final double liftScale;

  /// How far an entering element rises.
  final double rise;

  /// How far a panel travels from its source.
  final double travel;

  /// False when the system asks for reduced motion: loops stand still.
  final bool loops;

  Duration exitOf(Duration entrance) => entrance * exitFactor;

  Duration staggerDelay(int index) => stagger * index.clamp(0, staggerMax - 1);

  /// [exit] for APIs whose reverse curve reads the value as it runs 1 → 0
  /// (CurvedAnimation.reverseCurve, AnimationStyle.reverseCurve,
  /// AnimatedSwitcher.switchOutCurve).
  Curve get exitReverse => FlippedCurve(exit);

  /// How far along [animation] looks: [curve] on the way in, [exit] on the
  /// way out.
  double shown(Animation<double> animation, Curve curve) =>
      animation.status == AnimationStatus.reverse
      ? 1 - exit.transform(1 - animation.value)
      : curve.transform(animation.value);

  /// The same motion with every transition at zero and loops stopped.
  DshMotion get reduced => DshMotion(
    fast: Duration.zero,
    base: Duration.zero,
    slow: Duration.zero,
    exitFactor: exitFactor,
    enter: enter,
    settle: settle,
    exit: exit,
    stagger: Duration.zero,
    staggerMax: staggerMax,
    caretBlink: caretBlink,
    shimmer: shimmer,
    breathe: breathe,
    popFrom: popFrom,
    pressScale: pressScale,
    liftScale: liftScale,
    rise: rise,
    travel: travel,
    loops: false,
  );
}

/// Waits that are not motion: how long a confirmation stays, how long to
/// wait before acting. They do not change with reduced motion.
abstract final class DshWaits {
  /// A transient confirmation such as "copied" before it reverts.
  static const notice = Duration(milliseconds: 1600);

  /// A frame that has not arrived after this long counts as stalled.
  static const stalledFrame = Duration(milliseconds: 500);

  /// A long title rests this long before it starts to pan.
  static const marqueePause = Duration(milliseconds: 1500);

  /// Re-reading a host status that is still changing, such as a service
  /// starting or a backup in progress.
  static const hostPoll = Duration(milliseconds: 500);

  /// Typing pauses this long before a search goes out.
  static const searchDebounce = Duration(milliseconds: 300);
}

/// The design tokens of the native conversation UI, registered on the theme
/// beside the colour extension. Read them with [DshTokens.of].
@immutable
class DshTokens extends ThemeExtension<DshTokens> {
  const DshTokens({
    this.radius = const DshRadii(),
    this.space = const DshSpacing(),
    this.text = const DshTypeScale(),
    this.motion = const DshMotion(),
  });

  static const standard = DshTokens();

  final DshRadii radius;
  final DshSpacing space;

  // Not `type`: ThemeExtension.type is the key the theme files it under.
  final DshTypeScale text;
  final DshMotion motion;

  /// The tokens in force at [context]; motion is zeroed when the system asks
  /// for reduced motion.
  static DshTokens of(BuildContext context) {
    final tokens = Theme.of(context).extension<DshTokens>() ?? standard;
    final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return calm ? tokens.copyWith(motion: tokens.motion.reduced) : tokens;
  }

  @override
  DshTokens copyWith({
    DshRadii? radius,
    DshSpacing? space,
    DshTypeScale? text,
    DshMotion? motion,
  }) => DshTokens(
    radius: radius ?? this.radius,
    space: space ?? this.space,
    text: text ?? this.text,
    motion: motion ?? this.motion,
  );

  @override
  DshTokens lerp(ThemeExtension<DshTokens>? other, double t) =>
      other is DshTokens && t >= .5 ? other : this;
}
