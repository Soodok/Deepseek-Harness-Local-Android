import 'package:material_ui/material_ui.dart';

import 'dsh_tokens.dart';

class DshColors {
  const DshColors({
    required this.ink,
    required this.inkSoft,
    required this.inkFaint,
    required this.paper,
    required this.paperDeep,
    required this.surface,
    required this.surfaceRaised,
    required this.line,
    required this.ice,
    required this.sendBlue,
    required this.sendBlueMuted,
    required this.iceDeep,
    required this.userWash,
    required this.good,
    required this.warn,
    required this.bad,
    required this.thought,
    required this.terminal,
    required this.edit,
  });
  final Color ink;
  final Color inkSoft;
  final Color inkFaint;
  final Color paper;
  final Color paperDeep;
  final Color surface;
  final Color surfaceRaised;
  final Color line;
  final Color ice;
  final Color sendBlue;
  final Color sendBlueMuted;
  final Color iceDeep;
  final Color userWash;
  final Color good;
  final Color warn;
  final Color bad;
  final Color thought;
  final Color terminal;
  final Color edit;
}

enum DshMood {
  mist('雾灰'),
  sand('暖砂'),
  sage('鼠尾草'),
  plum('暮紫'),
  system('跟随壁纸'),
  gblue('谷歌蓝'),
  ggreen('谷歌绿'),
  gneutral('中性灰'),
  mono('极简');

  const DshMood(this.label);
  final String label;
}

class DshColorTheme extends ThemeExtension<DshColorTheme> {
  const DshColorTheme(this.colors);
  final DshColors colors;
  @override
  DshColorTheme copyWith({DshColors? colors}) =>
      DshColorTheme(colors ?? this.colors);
  @override
  DshColorTheme lerp(covariant DshColorTheme? other, double t) {
    if (other == null) return this;
    return DshColorTheme(
      DshColors(
        ink: Color.lerp(colors.ink, other.colors.ink, t)!,
        inkSoft: Color.lerp(colors.inkSoft, other.colors.inkSoft, t)!,
        inkFaint: Color.lerp(colors.inkFaint, other.colors.inkFaint, t)!,
        paper: Color.lerp(colors.paper, other.colors.paper, t)!,
        paperDeep: Color.lerp(colors.paperDeep, other.colors.paperDeep, t)!,
        surface: Color.lerp(colors.surface, other.colors.surface, t)!,
        surfaceRaised: Color.lerp(
          colors.surfaceRaised,
          other.colors.surfaceRaised,
          t,
        )!,
        line: Color.lerp(colors.line, other.colors.line, t)!,
        ice: Color.lerp(colors.ice, other.colors.ice, t)!,
        sendBlue: Color.lerp(colors.sendBlue, other.colors.sendBlue, t)!,
        sendBlueMuted: Color.lerp(
          colors.sendBlueMuted,
          other.colors.sendBlueMuted,
          t,
        )!,
        iceDeep: Color.lerp(colors.iceDeep, other.colors.iceDeep, t)!,
        userWash: Color.lerp(colors.userWash, other.colors.userWash, t)!,
        good: Color.lerp(colors.good, other.colors.good, t)!,
        warn: Color.lerp(colors.warn, other.colors.warn, t)!,
        bad: Color.lerp(colors.bad, other.colors.bad, t)!,
        thought: Color.lerp(colors.thought, other.colors.thought, t)!,
        terminal: Color.lerp(colors.terminal, other.colors.terminal, t)!,
        edit: Color.lerp(colors.edit, other.colors.edit, t)!,
      ),
    );
  }
}

class DshPalette {
  const DshPalette._();
  // Default mood: a low-saturation cool grey-blue. Neutral text sits on a
  // faintly blue page so the glass reads as frosted rather than tinted, and
  // the accent stays a quiet slate blue: colour is reserved for send,
  // selection, progress and links. Contrast is held to ink >= 7:1 and
  // secondary text >= 4.5:1 on every surface (natural_glass_test).
  static const light = DshColors(
    ink: Color(0xFF1E232E),
    inkSoft: Color(0xFF4A5160),
    inkFaint: Color(0xFF566072),
    paper: Color(0xFFF3F5FA),
    paperDeep: Color(0xFFE8ECF5),
    surface: Color(0xFFFDFDFF),
    surfaceRaised: Color(0xFFE8ECF4),
    line: Color(0xFFD3D9E4),
    ice: Color(0xFF3A5A8F),
    sendBlue: Color(0xFF2563D9),
    sendBlueMuted: Color(0xFFB8C7E0),
    iceDeep: Color(0xFF3A5A8F),
    userWash: Color(0xFFE3E8F2),
    good: Color(0xFF216B4A),
    warn: Color(0xFF875800),
    bad: Color(0xFFAE313F),
    thought: Color(0xFF6250A6),
    terminal: Color(0xFF285D9B),
    edit: Color(0xFF286B50),
  );
  static const dark = DshColors(
    ink: Color(0xFFE6E9F0),
    inkSoft: Color(0xFFB9C0CE),
    inkFaint: Color(0xFF9DA6B7),
    paper: Color(0xFF1B1E26),
    paperDeep: Color(0xFF15171E),
    surface: Color(0xFF242833),
    surfaceRaised: Color(0xFF2E3340),
    line: Color(0xFF3B4252),
    ice: Color(0xFFA9BEE6),
    sendBlue: Color(0xFF3B82F6),
    sendBlueMuted: Color(0xFF2B3F60),
    iceDeep: Color(0xFFA9BEE6),
    userWash: Color(0xFF2D3547),
    good: Color(0xFF6FD3A0),
    warn: Color(0xFFF0BE62),
    bad: Color(0xFFFF978F),
    thought: Color(0xFFC7AEE3),
    terminal: Color(0xFF9ABDEB),
    edit: Color(0xFF95C9B1),
  );
  static const sandLight = DshColors(
    ink: Color(0xFF332D26),
    inkSoft: Color(0xFF685A49),
    inkFaint: Color(0xFF715D47),
    paper: Color(0xFFF8F5EF),
    paperDeep: Color(0xFFF0EBE2),
    surface: Color(0xFFFFFCF5),
    surfaceRaised: Color(0xFFF0E9DE),
    line: Color(0xFFD6CBBB),
    ice: Color(0xFF8B5B31),
    sendBlue: Color(0xFF2563D9),
    sendBlueMuted: Color(0xFFC7C9CC),
    iceDeep: Color(0xFF8B5B31),
    userWash: Color(0xFFEBE2D5),
    good: Color(0xFF216B4A),
    warn: Color(0xFF875800),
    bad: Color(0xFFAE313F),
    thought: Color(0xFF6250A6),
    terminal: Color(0xFF285D9B),
    edit: Color(0xFF286B50),
  );
  static const sandDark = DshColors(
    ink: Color(0xFFF2E9DC),
    inkSoft: Color(0xFFD0BEA6),
    inkFaint: Color(0xFFBAA58A),
    paper: Color(0xFF1D1A17),
    paperDeep: Color(0xFF161310),
    surface: Color(0xFF29241F),
    surfaceRaised: Color(0xFF363028),
    line: Color(0xFF4C4135),
    ice: Color(0xFFE1B27C),
    sendBlue: Color(0xFF3B82F6),
    sendBlueMuted: Color(0xFF344653),
    iceDeep: Color(0xFFE1B27C),
    userWash: Color(0xFF3D3127),
    good: Color(0xFF6FD3A0),
    warn: Color(0xFFF0BE62),
    bad: Color(0xFFFF978F),
    thought: Color(0xFFC7AEE3),
    terminal: Color(0xFF9ABDEB),
    edit: Color(0xFF95C9B1),
  );
  static const sageLight = DshColors(
    ink: Color(0xFF233329),
    inkSoft: Color(0xFF4C604E),
    inkFaint: Color(0xFF50674E),
    paper: Color(0xFFF1F5EF),
    paperDeep: Color(0xFFE6EDE2),
    surface: Color(0xFFFAFDF7),
    surfaceRaised: Color(0xFFE3ECDF),
    line: Color(0xFFC3D1BC),
    ice: Color(0xFF346344),
    sendBlue: Color(0xFF2563D9),
    sendBlueMuted: Color(0xFFB9CDCF),
    iceDeep: Color(0xFF346344),
    userWash: Color(0xFFDDE8D8),
    good: Color(0xFF216B4A),
    warn: Color(0xFF875800),
    bad: Color(0xFFAE313F),
    thought: Color(0xFF6250A6),
    terminal: Color(0xFF285D9B),
    edit: Color(0xFF286B50),
  );
  static const sageDark = DshColors(
    ink: Color(0xFFE5EFE3),
    inkSoft: Color(0xFFB6CBB2),
    inkFaint: Color(0xFFA0B69B),
    paper: Color(0xFF151D18),
    paperDeep: Color(0xFF101612),
    surface: Color(0xFF202C24),
    surfaceRaised: Color(0xFF2C3B30),
    line: Color(0xFF3D5140),
    ice: Color(0xFF9ACB91),
    sendBlue: Color(0xFF3B82F6),
    sendBlueMuted: Color(0xFF2B4C5B),
    iceDeep: Color(0xFF9ACB91),
    userWash: Color(0xFF2D4031),
    good: Color(0xFF6FD3A0),
    warn: Color(0xFFF0BE62),
    bad: Color(0xFFFF978F),
    thought: Color(0xFFC7AEE3),
    terminal: Color(0xFF9ABDEB),
    edit: Color(0xFF95C9B1),
  );
  static const plumLight = DshColors(
    ink: Color(0xFF352A39),
    inkSoft: Color(0xFF645269),
    inkFaint: Color(0xFF705775),
    paper: Color(0xFFF6F2F7),
    paperDeep: Color(0xFFEEE6F0),
    surface: Color(0xFFFFFAFF),
    surfaceRaised: Color(0xFFEDE3EF),
    line: Color(0xFFD4C2D8),
    ice: Color(0xFF795086),
    sendBlue: Color(0xFF2563D9),
    sendBlueMuted: Color(0xFFC3C5E0),
    iceDeep: Color(0xFF795086),
    userWash: Color(0xFFE8DCEC),
    good: Color(0xFF216B4A),
    warn: Color(0xFF875800),
    bad: Color(0xFFAE313F),
    thought: Color(0xFF6250A6),
    terminal: Color(0xFF285D9B),
    edit: Color(0xFF286B50),
  );
  static const plumDark = DshColors(
    ink: Color(0xFFF0E6F3),
    inkSoft: Color(0xFFCDB7D4),
    inkFaint: Color(0xFFB7A0BF),
    paper: Color(0xFF1C1820),
    paperDeep: Color(0xFF141017),
    surface: Color(0xFF29222F),
    surfaceRaised: Color(0xFF372D3F),
    line: Color(0xFF514058),
    ice: Color(0xFFCFA8DE),
    sendBlue: Color(0xFF3B82F6),
    sendBlueMuted: Color(0xFF394562),
    iceDeep: Color(0xFFCFA8DE),
    userWash: Color(0xFF3E2F46),
    good: Color(0xFF6FD3A0),
    warn: Color(0xFFF0BE62),
    bad: Color(0xFFFF978F),
    thought: Color(0xFFC7AEE3),
    terminal: Color(0xFF9ABDEB),
    edit: Color(0xFF95C9B1),
  );
  static DshColors colorsFor(DshMood mood, Brightness brightness) {
    final lightMode = brightness == Brightness.light;
    return switch (mood) {
      DshMood.mist => lightMode ? light : dark,
      DshMood.sand => lightMode ? sandLight : sandDark,
      DshMood.sage => lightMode ? sageLight : sageDark,
      DshMood.plum => lightMode ? plumLight : plumDark,
      DshMood.system =>
        systemSeed == null
            ? (lightMode ? light : dark)
            : _tonal(systemSeed!, DynamicSchemeVariant.tonalSpot, brightness),
      DshMood.gblue => _tonal(
        _googleBlue,
        DynamicSchemeVariant.tonalSpot,
        brightness,
      ),
      DshMood.ggreen => _tonal(
        const Color(0xFF1E8E3E),
        DynamicSchemeVariant.tonalSpot,
        brightness,
      ),
      DshMood.gneutral => _tonal(
        _googleBlue,
        DynamicSchemeVariant.neutral,
        brightness,
      ),
      DshMood.mono => lightMode ? monoLight : monoDark,
    };
  }

  static const _googleBlue = Color(0xFF1A73E8);

  /// Android 12+ wallpaper accent reported by the host; null where the system
  /// has none (older Android, tests), which makes 「跟随壁纸」 the default look.
  static Color? get systemSeed => _systemSeed;
  static set systemSeed(Color? seed) {
    if (seed == _systemSeed) return;
    _systemSeed = seed;
    _tonalCache.clear();
  }

  static Color? _systemSeed;

  /// Parses the host's `#RRGGBB` accent string.
  static Color? parseSeed(Object? raw) {
    if (raw is! String) return null;
    final match = RegExp(r'^#([0-9a-fA-F]{6})$').firstMatch(raw.trim());
    if (match == null) return null;
    return Color(0xFF000000 | int.parse(match.group(1)!, radix: 16));
  }

  static final _tonalCache =
      <(Color, DynamicSchemeVariant, Brightness), DshColors>{};

  /// Material 3 dynamic colour, as Android derives it from one seed: lightly
  /// tinted surfaces, a tonal accent, and on-colours with guaranteed contrast.
  static DshColors _tonal(
    Color seed,
    DynamicSchemeVariant variant,
    Brightness brightness,
  ) => _tonalCache.putIfAbsent((seed, variant, brightness), () {
    final dark = brightness == Brightness.dark;
    final s = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: variant,
    );
    final base = dark ? DshPalette.dark : DshPalette.light;
    return DshColors(
      ink: s.onSurface,
      inkSoft: s.onSurfaceVariant,
      inkFaint: s.onSurfaceVariant,
      paper: s.surface,
      paperDeep: s.surfaceContainer,
      surface: dark ? s.surfaceContainerHigh : s.surfaceContainerLowest,
      surfaceRaised: dark ? s.surfaceContainerHighest : s.surfaceContainerHigh,
      line: s.outlineVariant,
      ice: s.primary,
      // White send glyph: the pale dark-mode primary would swallow it.
      sendBlue: dark ? s.primaryContainer : s.primary,
      sendBlueMuted: s.surfaceContainerHighest,
      iceDeep: s.tertiary,
      userWash: s.secondaryContainer,
      good: base.good,
      warn: base.warn,
      bad: s.error,
      thought: base.thought,
      terminal: base.terminal,
      edit: base.edit,
    );
  });

  /// Black, white and grey only; red is kept so failures still stand out.
  static const monoLight = DshColors(
    ink: Color(0xFF111111),
    inkSoft: Color(0xFF444444),
    inkFaint: Color(0xFF5E5E5E),
    paper: Color(0xFFFFFFFF),
    paperDeep: Color(0xFFF4F4F4),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFF2F2F2),
    line: Color(0xFFE3E3E3),
    ice: Color(0xFF111111),
    sendBlue: Color(0xFF111111),
    sendBlueMuted: Color(0xFFD4D4D4),
    iceDeep: Color(0xFF111111),
    userWash: Color(0xFFF0F0F0),
    good: Color(0xFF3D3D3D),
    warn: Color(0xFF5A5A5A),
    bad: Color(0xFFB3261E),
    thought: Color(0xFF555555),
    terminal: Color(0xFF333333),
    edit: Color(0xFF333333),
  );
  static const monoDark = DshColors(
    ink: Color(0xFFEDEDED),
    inkSoft: Color(0xFFBDBDBD),
    inkFaint: Color(0xFF9E9E9E),
    paper: Color(0xFF0D0D0D),
    paperDeep: Color(0xFF000000),
    surface: Color(0xFF171717),
    surfaceRaised: Color(0xFF222222),
    line: Color(0xFF2E2E2E),
    ice: Color(0xFFEDEDED),
    sendBlue: Color(0xFF3A3A3A),
    sendBlueMuted: Color(0xFF2A2A2A),
    iceDeep: Color(0xFFEDEDED),
    userWash: Color(0xFF222222),
    good: Color(0xFFCFCFCF),
    warn: Color(0xFFB0B0B0),
    bad: Color(0xFFFF8A80),
    thought: Color(0xFFBDBDBD),
    terminal: Color(0xFFD0D0D0),
    edit: Color(0xFFD0D0D0),
  );

  static DshColors of(BuildContext context) =>
      Theme.of(context).extension<DshColorTheme>()?.colors ??
      (Theme.of(context).brightness == Brightness.light ? light : dark);
}

class DshTheme {
  const DshTheme._();

  /// [displayFactor] is the in-app display size dividing this theme's logical
  /// units. Minimum button sizes are expressed against it so a control still
  /// paints a real 48dp touch target when the canvas is scaled down; the
  /// default 1 keeps the plain design values for isolated tests.
  static ThemeData light({
    DshMood mood = DshMood.mist,
    double displayFactor = 1,
  }) => _build(
    DshPalette.colorsFor(mood, Brightness.light),
    Brightness.light,
    displayFactor,
  );
  static ThemeData dark({
    DshMood mood = DshMood.mist,
    double displayFactor = 1,
  }) => _build(
    DshPalette.colorsFor(mood, Brightness.dark),
    Brightness.dark,
    displayFactor,
  );
  static ThemeData _build(
    DshColors colors,
    Brightness brightness,
    double displayFactor,
  ) {
    final ink = colors.ink;
    final paper = colors.paper;
    // Real device dp, converted into the logical units this theme lays out in.
    double touch(double dp) => dp / displayFactor;
    final minSquare = Size(touch(48), touch(48));
    final minWide = Size(touch(64), touch(48));
    const radii = DshRadii();
    const fieldRadius = 14.0;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: colors.ice,
          brightness: brightness,
        ).copyWith(
          primary: colors.ice,
          onPrimary: colors.paperDeep,
          surface: paper,
          onSurface: ink,
        );
    return ThemeData(
      useMaterial3: true,
      extensions: [DshColorTheme(colors), DshTokens.standard],
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: paper,
      splashFactory: InkRipple.splashFactory,
      highlightColor: Colors.transparent,
      dividerColor: colors.line,
      textTheme: TextTheme(
        bodyLarge: TextStyle(
          color: ink,
          fontSize: 16.5,
          height: 1.62,
          letterSpacing: 0.1,
        ),
        bodyMedium: TextStyle(color: ink, fontSize: 14.5, height: 1.55),
        titleMedium: TextStyle(
          color: ink,
          fontSize: 16,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.1,
        ),
        labelMedium: TextStyle(
          color: colors.inkSoft,
          fontSize: 12.5,
          letterSpacing: 0.1,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: colors.line,
        thickness: 0.6,
        space: 0.6,
      ),
      // Rows may be as dense as the design wants, but never below a real 48dp
      // target once the display canvas has scaled them down.
      listTileTheme: ListTileThemeData(minTileHeight: touch(48)),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: ink,
          minimumSize: minSquare,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: colors.ice,
          foregroundColor: colors.paperDeep,
          minimumSize: minWide,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          textStyle: const TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
          ),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(12)),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: ink,
          minimumSize: minWide,
          // The plain line colour vanishes on glass panels; the faint ink
          // still reads as an outline there.
          side: BorderSide(color: colors.inkFaint.withValues(alpha: .55)),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          textStyle: const TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w500,
          ),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(12)),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: colors.ice,
          minimumSize: minWide,
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: colors.surfaceRaised,
        contentTextStyle: TextStyle(color: colors.ink, fontSize: 14),
        behavior: SnackBarBehavior.floating,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        // Light fields sit in a faint well; in dark mode a well reads as a
        // black hole on a card, so the field lifts one step instead.
        fillColor: brightness == Brightness.dark
            ? colors.surfaceRaised
            : colors.paperDeep,
        // Filled fields with the label inside the fill. An outlined border
        // lifts a floating label into a notch in its top edge, which on a
        // filled field reads as a bump above the box.
        border: UnderlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(fieldRadius)),
          borderSide: BorderSide.none,
        ),
        enabledBorder: UnderlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(fieldRadius)),
          borderSide: BorderSide.none,
        ),
        focusedBorder: UnderlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(fieldRadius)),
          borderSide: BorderSide(color: colors.ice, width: 1.6),
        ),
        // Dense, so a field with its label inside stays near the height the
        // outlined field had.
        isDense: true,
        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
      // Menus are cards: rounded, on the surface, with the hairline cards use.
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shadowColor: Colors.black.withValues(alpha: .12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(radii.md)),
          side: BorderSide(color: colors.line.withValues(alpha: .6)),
        ),
      ),
    );
  }
}

/// Simplified blue identity mark drawn in geometry, no external asset.
class DshMark extends StatelessWidget {
  const DshMark({super.key, this.size = 22, this.dim = false});

  final double size;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _DshMarkPainter(dim: dim, colors: DshPalette.of(context)),
    );
  }
}

class _DshMarkPainter extends CustomPainter {
  const _DshMarkPainter({required this.dim, required this.colors});

  final bool dim;
  final DshColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final body = Paint()
      ..color = (dim ? colors.inkFaint : colors.ice).withValues(
        alpha: dim ? 0.7 : 1,
      )
      ..style = PaintingStyle.fill;
    final fin = Paint()
      ..color = colors.iceDeep.withValues(alpha: dim ? 0.45 : 0.9)
      ..style = PaintingStyle.fill;

    final spine = Path()
      ..moveTo(s * 0.10, s * 0.56)
      ..quadraticBezierTo(s * 0.30, s * 0.30, s * 0.62, s * 0.34)
      ..quadraticBezierTo(s * 0.90, s * 0.37, s * 0.84, s * 0.52)
      ..quadraticBezierTo(s * 0.74, s * 0.74, s * 0.34, s * 0.72)
      ..quadraticBezierTo(s * 0.12, s * 0.70, s * 0.10, s * 0.56)
      ..close();
    canvas.drawPath(spine, body);

    final tail = Path()
      ..moveTo(s * 0.16, s * 0.50)
      ..lineTo(s * 0.02, s * 0.34)
      ..lineTo(s * 0.05, s * 0.66)
      ..close();
    canvas.drawPath(tail, fin);

    canvas.drawCircle(
      Offset(s * 0.66, s * 0.45),
      s * 0.035,
      Paint()..color = colors.paperDeep,
    );
  }

  @override
  bool shouldRepaint(covariant _DshMarkPainter oldDelegate) =>
      oldDelegate.dim != dim || oldDelegate.colors != colors;
}

class DshAppearance extends InheritedWidget {
  const DshAppearance({
    super.key,
    required this.mode,
    required this.onChanged,
    this.mood = DshMood.mist,
    this.onMoodChanged,
    required super.child,
  });
  final ThemeMode mode;
  final DshMood mood;
  final ValueChanged<DshMood>? onMoodChanged;
  final ValueChanged<ThemeMode> onChanged;
  static DshAppearance? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DshAppearance>();
  @override
  bool updateShouldNotify(DshAppearance oldWidget) =>
      mode != oldWidget.mode || mood != oldWidget.mood;
}
