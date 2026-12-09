# 原生对话界面设计规范 · 批次 0（地基）实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 superpowers:subagent-driven-development（推荐）或 superpowers:executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** 建立设计令牌（圆角、间距、字号、动效）、五类共用组件与门禁测试，为批次 1–4 的迁移提供唯一取值来源；本批不改动任何现有界面组件。

**架构：** 令牌以 `ThemeExtension<DshTokens>` 注册在 `DshTheme._build`，组件通过 `DshTokens.of(context)` 读取，系统「减少动态效果」时由 `of` 统一把时长归零。共用组件放在新目录 `lib/src/ui/design/`，弹出类组件共用一个 `DshPopupRoute`。门禁测试按文件统计 `lib/src/ui/` 中写死的圆角、字号、时长与曲线，以基线文件约束只减不增，`design/` 目录必须为 0。

**技术栈：** Flutter 3.50（`package:material_ui` 1.11 代替 `flutter/material`）、`flutter_test`。

**规格：** `docs/superpowers/specs/2026-12-07-native-ui-design-system-design.md`

---

## 约定（执行前必读）

- 工作目录：`E:/tmp/wt-flutter-native-chat`，分支 `feat/flutter-native-chat`。下文命令均在 `flutter_ui/` 下执行，Flutter 为 `/e/tools/flutter/bin/flutter.bat`。
- **禁止**：`git stash`、`git checkout -- <目录>`、`git commit -a`、`git add -A`、`git reset`、`git clean`。提交只能按路径：`git add -- <文件>` 后 `git commit -- <同一批文件>`；动手前先 `git status`。
- **提交需用户同意。** 规格第 5 节要求「每批单独提交，提交前征得同意」，因此本计划不在每个任务后提交，只在任务 9 末尾征得同意后一次提交。
- **格式化**：`lib/src/theme/dsh_theme.dart` 在 HEAD 不是 `dart format` 干净的，只能手工改动行，不得整体格式化。本计划新建的文件可以 `dart format`。
- **不得放宽断言**。每条新断言都要做负对照（计划中已为每组断言给出对照）。
- 工作区里已有与本批无关的未提交改动（批次 1 改动胶囊、CONTENT_REFUSED 等），不要碰，也不要纳入本批提交。

## 范围说明

- 规格 4.5 提到 `RowEntrance` 与 `StaggeredReveal` 改为基于令牌实现。它们属于「回合标题与对话行」，按规格第 5 节放在批次 4，本批不动。
- 规格 3.4 的循环动画中，光标闪烁（530 ms，`tool_motion.dart` 的 `BlinkingCursor.period`）与扫光（1400 ms，`ShimmerLabel.period`）收为令牌；代码中未找到独立的「呼吸点」周期，本批不新增令牌，批次 3 迁移工具卡时如发现再补。
- 门禁扫描额外排除 `lib/src/ui/settings/`：Flutter 设置页属于规格第 2 节的非目标。
- 本批组件尚无调用方，应用内看不到变化；模拟器截图与录屏从批次 1（第一个调用方落地）开始。本批只以组件测试验收。

## 文件结构

| 路径 | 职责 |
| --- | --- |
| 创建 `flutter_ui/lib/src/theme/dsh_tokens.dart` | `DshRadii`、`DshSpacing`、`DshTypeScale`、`DshMotion`、`DshTokens`（主题扩展 + `of`） |
| 修改 `flutter_ui/lib/src/theme/dsh_theme.dart`（约第 465 行 `extensions:`） | 注册 `DshTokens.standard` |
| 创建 `flutter_ui/lib/src/ui/design/dsh_transitions.dart` | `DshEnter`、`dshStaggered`、`DshSwap`、`DshReorderItem`、`dshReorderProxy` |
| 创建 `flutter_ui/lib/src/ui/design/dsh_surface.dart` | `DshSurface`（card / capsule / inset）、`DshTone` |
| 创建 `flutter_ui/lib/src/ui/design/dsh_popup_route.dart` | `DshPopupRoute`、`DshPopIn`（浮层与确认框共用） |
| 创建 `flutter_ui/lib/src/ui/design/dsh_floating_panel.dart` | `showDshFloatingPanel`、`DshPanelSide` |
| 创建 `flutter_ui/lib/src/ui/design/dsh_confirm.dart` | `showDshConfirm`、`DshConfirm` |
| 创建 `flutter_ui/lib/src/ui/design/dsh_sheet.dart` | `showDshSheet`、`DshSheet`、`DshSheetPager` |
| 创建 `flutter_ui/test/design_test_host.dart` | 组件测试共用的宿主（主题、令牌覆盖、减少动态效果） |
| 创建 `flutter_ui/test/dsh_tokens_test.dart` 等 7 个测试文件 | 见各任务 |
| 创建 `flutter_ui/test/design_token_gate_test.dart`、`flutter_ui/test/design_token_baseline.json` | 门禁与基线 |
| 修改 `docs/native-chat/cards-and-motion.md` | 新增「设计令牌与共用组件」一节 |

---

### 任务 1：设计令牌

**文件：**
- 创建：`flutter_ui/lib/src/theme/dsh_tokens.dart`
- 修改：`flutter_ui/lib/src/theme/dsh_theme.dart`（`_build` 中 `extensions: [DshColorTheme(colors)],` 一行，约第 465 行）
- 创建：`flutter_ui/test/design_test_host.dart`
- 测试：`flutter_ui/test/dsh_tokens_test.dart`

- [ ] **步骤 1：先看现状**

运行：`cd /e/tmp/wt-flutter-native-chat && git status --short`
预期：与本计划「约定」中描述一致；记下已有的未提交文件，后续不得纳入本批。

- [ ] **步骤 2：写测试宿主**

创建 `flutter_ui/test/design_test_host.dart`：

```dart
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The app theme around [home], with optional token overrides and the
/// system reduce-motion switch, for the design component tests.
Widget designHost(
  Widget home, {
  DshTokens? tokens,
  bool reduceMotion = false,
  bool dark = false,
}) {
  final base = dark ? DshTheme.dark() : DshTheme.light();
  final theme = tokens == null
      ? base
      : base.copyWith(
          extensions: [
            for (final e in base.extensions.values)
              if (e is! DshTokens) e,
            tokens,
          ],
        );
  return MaterialApp(
    theme: theme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
      child: child!,
    ),
    home: Scaffold(body: home),
  );
}

/// Reads the tokens in force where [finder] sits.
DshTokens tokensAt(WidgetTester tester, Finder finder) =>
    DshTokens.of(tester.element(finder));
```

- [ ] **步骤 3：写失败的测试**

创建 `flutter_ui/test/dsh_tokens_test.dart`：

```dart
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

void main() {
  const t = DshTokens.standard;

  test('radii, spacing and type follow the spec tables', () {
    expect(
      [t.radius.xs, t.radius.sm, t.radius.md, t.radius.lg],
      [6, 10, 16, 28],
    );
    expect(t.radius.pill, greaterThanOrEqualTo(500));
    expect(
      [t.space.s4, t.space.s8, t.space.s12, t.space.s16, t.space.s20, t.space.s24],
      [4, 8, 12, 16, 20, 24],
    );
    expect(
      [t.space.cardPadding, t.space.cardPaddingCompact, t.space.rowGap, t.space.sectionGap],
      [16, 12, 8, 20],
    );
    expect(
      [t.text.panelTitle, t.text.cardTitle, t.text.body, t.text.label, t.text.meta, t.text.mono],
      [20, 16, 15, 13, 12, 13],
    );
    expect([t.text.regular, t.text.strong], [FontWeight.w400, FontWeight.w600]);
  });

  test('durations, exit time and stagger follow the spec', () {
    final m = t.motion;
    expect([m.fast, m.base, m.slow], const [
      Duration(milliseconds: 150),
      Duration(milliseconds: 240),
      Duration(milliseconds: 360),
    ]);
    expect(m.exitOf(m.slow), const Duration(milliseconds: 252));
    expect(m.exitOf(m.base), const Duration(milliseconds: 168));
    expect(
      [for (final i in [0, 1, 5, 6, 9]) m.staggerDelay(i).inMilliseconds],
      [0, 40, 200, 200, 200],
    );
    expect(m.caretBlink, const Duration(milliseconds: 530));
    expect(m.shimmer, const Duration(milliseconds: 1400));
    expect([m.popFrom, m.pressScale, m.liftScale, m.rise, m.travel],
        [0.96, 0.975, 1.03, 6, 8]);
  });

  test('settle overshoots about 4 % and lands; enter and exit never overshoot', () {
    final m = t.motion;
    double peak(Curve c) => [
          for (var i = 0; i <= 1000; i++) c.transform(i / 1000),
        ].reduce((a, b) => a > b ? a : b);
    expect(peak(m.settle), inInclusiveRange(1.03, 1.05));
    expect(m.settle.transform(1), 1);
    // Negative control: the same probe reads no overshoot on the plain curves.
    expect(peak(m.enter), 1);
    expect(peak(m.exit), 1);
  });

  test('shown() runs the given curve in and accelerates away on the way out', () {
    final m = t.motion;
    final c = AnimationController(vsync: const TestVSync(), value: .5);
    addTearDown(c.dispose);
    c.forward();
    expect(m.shown(c, m.settle), closeTo(m.settle.transform(.5), 1e-9));
    c.reverse();
    // Halfway through the exit the panel is still mostly there: the exit
    // starts slow and speeds up (1 - 0.5^3).
    expect(m.shown(c, m.settle), closeTo(.875, 1e-9));
    expect((m.exitReverse as FlippedCurve).curve, same(m.exit));
  });

  test('the app themes carry the tokens; a bare theme does not', () {
    expect(DshTheme.light().extension<DshTokens>(), same(DshTokens.standard));
    expect(DshTheme.dark().extension<DshTokens>(), same(DshTokens.standard));
    // Negative control: the probe can tell a theme without them.
    expect(ThemeData().extension<DshTokens>(), isNull);
  });

  testWidgets('of() falls back to the standard tokens without the extension',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(theme: ThemeData(), home: const Text('x')),
    );
    expect(tokensAt(tester, find.text('x')).motion.base,
        const Duration(milliseconds: 240));
  });

  testWidgets('of() reads an overriding theme', (tester) async {
    await tester.pumpWidget(designHost(
      const Text('x'),
      tokens: const DshTokens(
        motion: DshMotion(base: Duration(milliseconds: 999)),
      ),
    ));
    expect(tokensAt(tester, find.text('x')).motion.base,
        const Duration(milliseconds: 999));
  });

  testWidgets('reduce motion zeroes every transition and stops loops',
      (tester) async {
    await tester.pumpWidget(designHost(const Text('x'), reduceMotion: true));
    final m = tokensAt(tester, find.text('x')).motion;
    expect([m.fast, m.base, m.slow, m.stagger, m.exitOf(m.slow)],
        everyElement(Duration.zero));
    expect(m.loops, isFalse);
    // Negative control: the same host without the switch keeps them.
    await tester.pumpWidget(designHost(const Text('x')));
    final n = tokensAt(tester, find.text('x')).motion;
    expect(n.base, const Duration(milliseconds: 240));
    expect(n.loops, isTrue);
  });
}
```

- [ ] **步骤 4：运行测试验证失败**

运行：`cd flutter_ui && /e/tools/flutter/bin/flutter.bat test test/dsh_tokens_test.dart`
预期：编译失败，提示 `dsh_tokens.dart` 不存在 / `DshTokens` 未定义。

- [ ] **步骤 5：实现令牌**

创建 `flutter_ui/lib/src/theme/dsh_tokens.dart`：

```dart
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
    this.panelTitle = 20,
    this.cardTitle = 16,
    this.body = 15,
    this.label = 13,
    this.meta = 12,
    this.mono = 13,
  });

  final double panelTitle;
  final double cardTitle;
  final double body;
  final double label;
  final double meta;
  final double mono;

  FontWeight get regular => FontWeight.w400;
  FontWeight get strong => FontWeight.w600;
}

/// Durations, curves and the few motion distances, "moderately springy".
@immutable
class DshMotion {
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
    this.popFrom = 0.96,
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

  Duration staggerDelay(int index) =>
      stagger * index.clamp(0, staggerMax - 1);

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
        popFrom: popFrom,
        pressScale: pressScale,
        liftScale: liftScale,
        rise: rise,
        travel: travel,
        loops: false,
      );
}

/// The design tokens of the native conversation UI, registered on the theme
/// beside [DshColorTheme]. Read them with [DshTokens.of].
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
```

- [ ] **步骤 6：注册到主题（手工改一行，不要格式化整个文件）**

在 `flutter_ui/lib/src/theme/dsh_theme.dart` 头部 `import 'package:material_ui/material_ui.dart';` 之后加：

```dart
import 'dsh_tokens.dart';
```

把 `_build` 里的

```dart
      extensions: [DshColorTheme(colors)],
```

改为

```dart
      extensions: [DshColorTheme(colors), DshTokens.standard],
```

- [ ] **步骤 7：运行测试验证通过**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_tokens_test.dart`
预期：全部 PASS。

- [ ] **步骤 8：确认主题改动没有影响现有测试**

运行：`/e/tools/flutter/bin/flutter.bat test test/action_cards_test.dart test/chat_screen_test.dart`
预期：PASS（这两个文件以 `DshTheme.light()` 为主题）。

- [ ] **步骤 9：格式化新文件并静态检查**

运行：`/e/tools/flutter/bin/dart.bat format lib/src/theme/dsh_tokens.dart test/dsh_tokens_test.dart test/design_test_host.dart && /e/tools/flutter/bin/flutter.bat analyze lib/src/theme test/dsh_tokens_test.dart test/design_test_host.dart`
预期：`No issues found!`

---

### 任务 2：门禁测试与基线

**文件：**
- 创建：`flutter_ui/test/design_token_gate_test.dart`
- 创建（由测试生成）：`flutter_ui/test/design_token_baseline.json`

- [ ] **步骤 1：写门禁测试**

创建 `flutter_ui/test/design_token_gate_test.dart`：

```dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Hard-coded values the design tokens replace: radii, font sizes,
/// millisecond durations and named curves.
final _literal = RegExp(
  r'(?:BorderRadius|Radius)\.circular\(\s*[0-9.]+\s*\)'
  r'|fontSize:\s*[0-9.]+'
  r'|Duration\(\s*milliseconds:\s*[0-9]+\s*\)'
  r'|\bCurves\.\w+',
);

int countLiterals(String source) => _literal.allMatches(source).length;

const _root = 'lib/src/ui/';
const _baselinePath = 'test/design_token_baseline.json';

/// Literal counts per file under lib/src/ui, settings pages excluded (they
/// are outside the design-system round). Files with none are left out.
Map<String, int> scanLiterals() {
  final counts = <String, int>{};
  for (final entity in Directory(_root).listSync(recursive: true)) {
    if (entity is! File) continue;
    final path = entity.path.replaceAll('\\', '/');
    if (!path.endsWith('.dart')) continue;
    final relative = path.substring(path.indexOf(_root) + _root.length);
    if (relative.startsWith('settings/')) continue;
    final n = countLiterals(entity.readAsStringSync());
    if (n > 0) counts[relative] = n;
  }
  return counts;
}

Map<String, int> _readBaseline() =>
    (jsonDecode(File(_baselinePath).readAsStringSync()) as Map)
        .cast<String, int>();

void main() {
  test('the counter sees each kind of literal', () {
    expect(
      countLiterals(
        'BorderRadius.circular(12) Radius.circular(4) fontSize: 13.5, '
        'Duration(milliseconds: 220) Curves.easeOut',
      ),
      5,
    );
  });

  test('the counter ignores token reads', () {
    // Negative control for the test above.
    expect(
      countLiterals(
        'BorderRadius.circular(t.radius.md) fontSize: t.text.body '
        'Duration.zero motion.enter m.base Radius.circular(radius)',
      ),
      0,
    );
  });

  test('shared components read only tokens', () {
    final design = {
      for (final e in scanLiterals().entries)
        if (e.key.startsWith('design/')) e.key: e.value,
    };
    expect(design, isEmpty);
  });

  test('no file gains literals beyond its baseline', () {
    final baseline = _readBaseline();
    final grown = {
      for (final e in scanLiterals().entries)
        if (e.value > (baseline[e.key] ?? 0))
          e.key: '${baseline[e.key] ?? 0} -> ${e.value}',
    };
    expect(grown, isEmpty,
        reason: 'Use DshTokens instead of new literals.');
  });

  test('the baseline holds no count a file has already dropped below', () {
    final now = scanLiterals();
    final stale = {
      for (final e in _readBaseline().entries)
        if ((now[e.key] ?? 0) < e.value)
          e.key: '${e.value} -> ${now[e.key] ?? 0}',
    };
    expect(stale, isEmpty,
        reason: 'Lower these entries in $_baselinePath, '
            'or remove them once they reach 0.');
  });

  test('rewrite the baseline (UPDATE_DESIGN_BASELINE=1 only)', () {
    final now = scanLiterals();
    final file = File(_baselinePath);
    if (file.existsSync()) {
      final baseline = _readBaseline();
      final grown = now.keys.where((k) => now[k]! > (baseline[k] ?? 0));
      expect(grown, isEmpty, reason: 'The baseline may only go down.');
    }
    final sorted = {for (final k in now.keys.toList()..sort()) k: now[k]};
    file.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(sorted)}\n',
    );
  }, skip: Platform.environment['UPDATE_DESIGN_BASELINE'] != '1');
}
```

- [ ] **步骤 2：运行测试验证失败**

运行：`/e/tools/flutter/bin/flutter.bat test test/design_token_gate_test.dart`
预期：前三个 PASS；后两个 FAIL，报 `PathNotFoundException`（基线文件尚不存在）。

- [ ] **步骤 3：生成基线**

运行：`UPDATE_DESIGN_BASELINE=1 /e/tools/flutter/bin/flutter.bat test test/design_token_gate_test.dart --plain-name "rewrite the baseline"`
预期：PASS，并生成 `test/design_token_baseline.json`。核对：约 37 个文件，合计约 370 项；`header_card_panels.dart` 37、`model_picker.dart` 34、`tool_process_card.dart` 25 位列前三（以 2026-12-07 工作区为准，若数值不同，以实际扫描为准并在报告中注明）。若 `UPDATE_DESIGN_BASELINE` 未传进测试进程（测试显示 skipped），改用 PowerShell：`$env:UPDATE_DESIGN_BASELINE='1'; flutter test test/design_token_gate_test.dart --plain-name "rewrite the baseline"; Remove-Item Env:UPDATE_DESIGN_BASELINE`。

- [ ] **步骤 4：运行全部门禁测试验证通过**

运行：`/e/tools/flutter/bin/flutter.bat test test/design_token_gate_test.dart`
预期：5 个 PASS，1 个 skipped。

- [ ] **步骤 5：负对照——新增写死数值会被拦下**

创建临时文件 `lib/src/ui/zz_gate_probe.dart`，内容 `const probe = Duration(milliseconds: 5);`，再创建 `lib/src/ui/design/zz_gate_probe.dart`，内容 `const probe = Duration(milliseconds: 5);`。

运行：`/e/tools/flutter/bin/flutter.bat test test/design_token_gate_test.dart`
预期：「no file gains literals」FAIL 并列出 `zz_gate_probe.dart: 0 -> 1`；「shared components read only tokens」FAIL 并列出 `design/zz_gate_probe.dart`。

随后删除这两个临时文件（`rm lib/src/ui/zz_gate_probe.dart lib/src/ui/design/zz_gate_probe.dart`），再跑一次，预期回到 5 PASS 1 skipped。

- [ ] **步骤 6：格式化与静态检查**

运行：`/e/tools/flutter/bin/dart.bat format test/design_token_gate_test.dart && /e/tools/flutter/bin/flutter.bat analyze test/design_token_gate_test.dart`
预期：`No issues found!`

---

### 任务 3：过渡组件

**文件：**
- 创建：`flutter_ui/lib/src/ui/design/dsh_transitions.dart`
- 测试：`flutter_ui/test/dsh_transitions_test.dart`

- [ ] **步骤 1：写失败的测试**

创建 `flutter_ui/test/dsh_transitions_test.dart`：

```dart
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_transitions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

double _opacityOf(WidgetTester tester, String text) => tester
    .widget<Opacity>(
      find.ancestor(of: find.text(text), matching: find.byType(Opacity)).first,
    )
    .opacity;

double _dyOf(WidgetTester tester, String text) => tester
    .widget<Transform>(
      find.ancestor(of: find.text(text), matching: find.byType(Transform)).first,
    )
    .transform
    .getTranslation()
    .y;

void main() {
  const m = DshMotion();

  group('DshEnter', () {
    testWidgets('rises 6 dp and fades in over base with the enter curve',
        (tester) async {
      await tester.pumpWidget(designHost(const DshEnter(child: Text('a'))));
      expect(_opacityOf(tester, 'a'), 0);
      expect(_dyOf(tester, 'a'), m.rise);
      await tester.pump(m.base ~/ 2);
      expect(_opacityOf(tester, 'a'), closeTo(m.enter.transform(.5), .02));
      await tester.pump(m.base ~/ 2);
      expect(_opacityOf(tester, 'a'), 1);
      expect(_dyOf(tester, 'a'), 0);
    });

    testWidgets('a settled row does not move', (tester) async {
      // Negative control for the test above.
      await tester.pumpWidget(
        designHost(const DshEnter(animate: false, child: Text('a'))),
      );
      expect(_opacityOf(tester, 'a'), 1);
      expect(_dyOf(tester, 'a'), 0);
    });

    testWidgets('reads its duration from the theme', (tester) async {
      await tester.pumpWidget(designHost(
        const DshEnter(child: Text('a')),
        tokens: const DshTokens(
          motion: DshMotion(base: Duration(milliseconds: 1000)),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 240));
      expect(_opacityOf(tester, 'a'), lessThan(1));
      await tester.pumpAndSettle();
    });

    testWidgets('reduce motion shows it at once', (tester) async {
      await tester.pumpWidget(
        designHost(const DshEnter(child: Text('a')), reduceMotion: true),
      );
      await tester.pump();
      expect(_opacityOf(tester, 'a'), 1);
    });

    testWidgets('only paint moves: the layout slot is final at once',
        (tester) async {
      await tester.pumpWidget(designHost(const Column(children: [
        DshEnter(child: SizedBox(height: 40, child: Text('a'))),
        Text('below'),
      ])));
      final settledTop = tester.getTopLeft(find.text('below')).dy;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('below')).dy, settledTop);
    });
  });

  testWidgets('dshStaggered: 40 ms apart, rows past the sixth come together',
      (tester) async {
    // Small steps: a delayed row's ticker starts on the first frame after
    // its timer fires, so one long pump would hide every delayed row.
    Future<void> advance(int ms) async {
      for (var i = 0; i < ms ~/ 10; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
    }

    await tester.pumpWidget(designHost(Builder(
      builder: (context) => Column(
        children: dshStaggered(context, [
          for (var i = 0; i < 8; i++) Text('r$i'),
        ]),
      ),
    )));
    await advance(100);
    expect(_opacityOf(tester, 'r0'), greaterThan(0));
    expect(_opacityOf(tester, 'r2'), greaterThan(0));
    expect(_opacityOf(tester, 'r3'), 0);
    await advance(120);
    expect(_opacityOf(tester, 'r5'), greaterThan(0));
    expect(_opacityOf(tester, 'r7'), _opacityOf(tester, 'r5'));
    await tester.pumpAndSettle();
    expect(_opacityOf(tester, 'r7'), 1);
  });

  group('DshSwap', () {
    testWidgets('cross-fades a new key and eases the height', (tester) async {
      Widget at(String text, double height) => designHost(Align(
            alignment: Alignment.topLeft,
            child: DshSwap(
              swapKey: text,
              child: SizedBox(height: height, child: Text(text)),
            ),
          ));
      await tester.pumpWidget(at('running', 20));
      await tester.pumpWidget(at('done', 60));
      await tester.pump(m.base ~/ 2);
      expect(find.text('running'), findsOneWidget);
      expect(find.text('done'), findsOneWidget);
      final mid = tester.getSize(find.byType(DshSwap)).height;
      expect(mid, inExclusiveRange(20, 60));
      await tester.pumpAndSettle();
      expect(find.text('running'), findsNothing);
      expect(tester.getSize(find.byType(DshSwap)).height, 60);
    });

    testWidgets('the same key updates in place', (tester) async {
      // Negative control: no cross-fade without a new key.
      Widget at(String text) => designHost(
            DshSwap(swapKey: 'k', child: Text(text)),
          );
      await tester.pumpWidget(at('one'));
      await tester.pumpWidget(at('two'));
      await tester.pump(m.base ~/ 2);
      expect(find.text('one'), findsNothing);
      expect(find.text('two'), findsOneWidget);
    });
  });

  group('DshReorderItem', () {
    testWidgets('a new item opens in; a removed one folds away, then reports',
        (tester) async {
      var hidden = 0;
      Widget at(bool visible) => designHost(Column(children: [
            DshReorderItem(
              visible: visible,
              animateIn: true,
              onHidden: () => hidden++,
              child: const SizedBox(height: 40, child: Text('item')),
            ),
          ]));
      await tester.pumpWidget(at(true));
      expect(tester.getSize(find.byType(DshReorderItem)).height, 0);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(DshReorderItem)).height, 40);
      await tester.pumpWidget(at(false));
      await tester.pump(m.exitOf(m.base) ~/ 2);
      expect(tester.getSize(find.byType(DshReorderItem)).height,
          inExclusiveRange(0, 40));
      expect(hidden, 0);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(DshReorderItem)).height, 0);
      expect(hidden, 1);
    });

    testWidgets('an item already there starts open', (tester) async {
      // Negative control for the opening above.
      await tester.pumpWidget(designHost(const Column(children: [
        DshReorderItem(
          visible: true,
          child: SizedBox(height: 40, child: Text('item')),
        ),
      ])));
      expect(tester.getSize(find.byType(DshReorderItem)).height, 40);
    });
  });

  testWidgets('dshReorderProxy lifts the dragged row to 103 %', (tester) async {
    final lift = AnimationController(vsync: const TestVSync(), value: 0);
    addTearDown(lift.dispose);
    await tester.pumpWidget(designHost(Builder(
      builder: (context) => dshReorderProxy(const Text('row'), 0, lift),
    )));
    double scale() => tester
        .widget<Transform>(find
            .ancestor(of: find.text('row'), matching: find.byType(Transform))
            .first)
        .transform
        .getMaxScaleOnAxis();
    // Negative control: at rest the proxy is not scaled.
    expect(scale(), 1);
    lift.value = 1;
    await tester.pump();
    expect(scale(), closeTo(m.liftScale, 1e-6));
  });
}
```

- [ ] **步骤 2：运行测试验证失败**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_transitions_test.dart`
预期：编译失败，`dsh_transitions.dart` 不存在。

- [ ] **步骤 3：实现过渡组件**

创建 `flutter_ui/lib/src/ui/design/dsh_transitions.dart`：

```dart
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';

/// Brings an element in the first time it shows: it rises a few dp and
/// fades in. Only paint moves; its layout slot is final from the first
/// frame.
class DshEnter extends StatefulWidget {
  const DshEnter({
    super.key,
    this.animate = true,
    this.delay = Duration.zero,
    required this.child,
  });

  /// False for elements that were already there; they appear settled.
  final bool animate;

  /// How long it waits, still hidden, before rising.
  final Duration delay;
  final Widget child;

  @override
  State<DshEnter> createState() => _DshEnterState();
}

class _DshEnterState extends State<DshEnter>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.animate ? 0 : 1,
  );
  CurvedAnimation? _curve;
  double _rise = 0;
  Timer? _wait;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_curve != null) return;
    final motion = DshTokens.of(context).motion;
    _rise = motion.rise;
    _controller.duration = motion.base;
    _curve = CurvedAnimation(parent: _controller, curve: motion.enter);
    if (_controller.value == 1) return;
    if (motion.base == Duration.zero) {
      _controller.value = 1;
    } else if (widget.delay == Duration.zero) {
      _controller.forward();
    } else {
      _wait = Timer(widget.delay, () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _curve?.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = _curve!;
    return AnimatedBuilder(
      animation: curve,
      builder: (context, child) => Opacity(
        opacity: curve.value,
        child: Transform.translate(
          offset: Offset(0, _rise * (1 - curve.value)),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}

/// Wraps [rows] so they enter one after another: each waits one stagger
/// step longer, up to the token's limit.
List<Widget> dshStaggered(
  BuildContext context,
  List<Widget> rows, {
  bool animate = true,
}) {
  final motion = DshTokens.of(context).motion;
  return [
    for (var i = 0; i < rows.length; i++)
      DshEnter(
        key: rows[i].key == null ? null : ObjectKey(rows[i].key),
        animate: animate,
        delay: motion.staggerDelay(i),
        child: rows[i],
      ),
  ];
}

/// Replaces content in place: a new [swapKey] cross-fades, and the height
/// eases to the new content.
class DshSwap extends StatelessWidget {
  const DshSwap({
    super.key,
    required this.swapKey,
    required this.child,
    this.alignment = Alignment.topLeft,
  });

  final Object swapKey;
  final Widget child;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final motion = DshTokens.of(context).motion;
    return AnimatedSize(
      duration: motion.base,
      curve: motion.enter,
      alignment: alignment,
      child: AnimatedSwitcher(
        duration: motion.base,
        reverseDuration: motion.exitOf(motion.base),
        switchInCurve: motion.enter,
        switchOutCurve: motion.exitReverse,
        layoutBuilder: (current, previous) => Stack(
          alignment: alignment,
          children: [...previous, if (current != null) current],
        ),
        child: KeyedSubtree(key: ValueKey(swapKey), child: child),
      ),
    );
  }
}

/// A list item that opens in when it joins and folds away when it leaves.
/// Set [visible] false to remove it; [onHidden] fires once it has folded,
/// and the caller then drops it from the list.
class DshReorderItem extends StatefulWidget {
  const DshReorderItem({
    super.key,
    required this.visible,
    this.animateIn = false,
    this.onHidden,
    required this.child,
  });

  final bool visible;

  /// True for an item that has just been added.
  final bool animateIn;
  final VoidCallback? onHidden;
  final Widget child;

  @override
  State<DshReorderItem> createState() => _DshReorderItemState();
}

class _DshReorderItemState extends State<DshReorderItem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.visible && !widget.animateIn ? 1 : 0,
  );
  CurvedAnimation? _curve;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final motion = DshTokens.of(context).motion;
    _controller.duration = motion.base;
    _controller.reverseDuration = motion.exitOf(motion.base);
    _curve ??= CurvedAnimation(
      parent: _controller,
      curve: motion.enter,
      reverseCurve: motion.exitReverse,
    );
    if (_started) return;
    _started = true;
    if (widget.visible && _controller.value < 1) _show(motion);
  }

  void _show(DshMotion motion) {
    if (motion.base == Duration.zero) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(covariant DshReorderItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    final motion = DshTokens.of(context).motion;
    if (widget.visible) {
      _show(motion);
    } else if (motion.base == Duration.zero) {
      _controller.value = 0;
      widget.onHidden?.call();
    } else {
      _controller.reverse().then((_) {
        if (mounted && !widget.visible) widget.onHidden?.call();
      });
    }
  }

  @override
  void dispose() {
    _curve?.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = _curve!;
    return SizeTransition(
      sizeFactor: curve,
      axisAlignment: -1,
      child: FadeTransition(opacity: curve, child: widget.child),
    );
  }
}

/// The `proxyDecorator` for reorderable lists: the dragged row grows to the
/// lift scale and casts a soft shadow. The other rows make room with the
/// list's own sliding.
Widget dshReorderProxy(Widget child, int index, Animation<double> animation) {
  return AnimatedBuilder(
    animation: animation,
    child: child,
    builder: (context, child) {
      final t = DshTokens.of(context);
      final v = t.motion.enter.transform(animation.value);
      return Transform.scale(
        scale: 1 + (t.motion.liftScale - 1) * v,
        child: Material(
          type: MaterialType.transparency,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(t.radius.md),
              boxShadow: [
                BoxShadow(
                  color: DshPalette.of(context).ink.withValues(alpha: .25 * v),
                  blurRadius: t.space.s16 * v,
                  offset: Offset(0, t.space.s4 * v),
                ),
              ],
            ),
            child: child,
          ),
        ),
      );
    },
  );
}
```


- [ ] **步骤 4：运行测试验证通过**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_transitions_test.dart`
预期：全部 PASS。

- [ ] **步骤 5：门禁、格式化、静态检查**

运行：`/e/tools/flutter/bin/dart.bat format lib/src/ui/design/dsh_transitions.dart test/dsh_transitions_test.dart && /e/tools/flutter/bin/flutter.bat analyze lib/src/ui/design test/dsh_transitions_test.dart && /e/tools/flutter/bin/flutter.bat test test/design_token_gate_test.dart`
预期：`No issues found!`；门禁 5 PASS 1 skipped（`design/` 为 0）。

---

### 任务 4：卡片表面 `DshSurface`

**文件：**
- 创建：`flutter_ui/lib/src/ui/design/dsh_surface.dart`
- 测试：`flutter_ui/test/dsh_surface_test.dart`

- [ ] **步骤 1：写失败的测试**

创建 `flutter_ui/test/dsh_surface_test.dart`：

```dart
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_surface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

BoxDecoration _decoration(WidgetTester tester) => tester
    .widget<DecoratedBox>(find
        .descendant(
          of: find.byType(DshSurface),
          matching: find.byType(DecoratedBox),
        )
        .first)
    .decoration as BoxDecoration;

DshColors _palette(WidgetTester tester) =>
    DshPalette.of(tester.element(find.byType(DshSurface)));

void main() {
  const t = DshTokens.standard;

  testWidgets('card: md corners, surface fill, line border, 16 padding',
      (tester) async {
    await tester.pumpWidget(designHost(const DshSurface(child: Text('c'))));
    final d = _decoration(tester);
    expect(d.borderRadius, BorderRadius.circular(t.radius.md));
    expect(d.color, _palette(tester).surface);
    expect((d.border! as Border).top.color, _palette(tester).line);
    expect(
      tester.getTopLeft(find.text('c')) -
          tester.getTopLeft(find.byType(DshSurface)),
      Offset(t.space.cardPadding, t.space.cardPadding),
    );
  });

  testWidgets('the corners come from the theme, not a literal', (tester) async {
    // Negative control for the radius assertion above.
    await tester.pumpWidget(designHost(
      const DshSurface(child: Text('c')),
      tokens: const DshTokens(radius: DshRadii(md: 3)),
    ));
    expect(_decoration(tester).borderRadius, BorderRadius.circular(3));
  });

  testWidgets('compact card pads 12', (tester) async {
    await tester.pumpWidget(
      designHost(const DshSurface(compact: true, child: Text('c'))),
    );
    expect(
      tester.getTopLeft(find.text('c')).dx -
          tester.getTopLeft(find.byType(DshSurface)).dx,
      t.space.cardPaddingCompact,
    );
  });

  testWidgets('capsule: 36 high, fully round, 13 label', (tester) async {
    await tester.pumpWidget(designHost(Center(
      child: DshSurface.capsule(icon: Icons.terminal, label: '执行 3 条命令'),
    )));
    expect(tester.getSize(find.byType(DshSurface)).height,
        DshSurface.capsuleHeight);
    expect(_decoration(tester).borderRadius,
        BorderRadius.circular(t.radius.pill));
    expect(tester.widget<Text>(find.text('执行 3 条命令')).style!.fontSize,
        t.text.label);
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
  });

  testWidgets('inset: sm corners, deep paper, no border', (tester) async {
    await tester.pumpWidget(designHost(
      const DshSurface(kind: DshSurfaceKind.inset, child: Text('i')),
    ));
    final d = _decoration(tester);
    expect(d.borderRadius, BorderRadius.circular(t.radius.sm));
    expect(d.color, _palette(tester).paperDeep);
    expect(d.border, isNull);
  });

  testWidgets('a state tints border and icon, never the fill', (tester) async {
    await tester.pumpWidget(designHost(const DshSurface(
      tone: DshTone.bad,
      child: Icon(Icons.error_outline),
    )));
    final p = _palette(tester);
    final d = _decoration(tester);
    expect((d.border! as Border).top.color, p.bad);
    expect(d.color, p.surface);
    expect(
      IconTheme.of(tester.element(find.byIcon(Icons.error_outline))).color,
      p.bad,
    );
    // Negative control: the neutral tone keeps the line colour.
    await tester.pumpWidget(designHost(const DshSurface(
      child: Icon(Icons.error_outline),
    )));
    expect((_decoration(tester).border! as Border).top.color, p.line);
  });

  testWidgets('a tappable surface sinks to 97.5 % while pressed',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(designHost(Center(
      child: DshSurface(onTap: () => taps++, child: const Text('tap')),
    )));
    double scale() => tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;
    expect(scale(), 1);
    final press = await tester.startGesture(tester.getCenter(find.text('tap')));
    await tester.pump();
    expect(scale(), t.motion.pressScale);
    expect(
      tester.widget<AnimatedScale>(find.byType(AnimatedScale)).duration,
      t.motion.fast,
    );
    await press.up();
    await tester.pumpAndSettle();
    expect(scale(), 1);
    expect(taps, 1);
  });

  testWidgets('a surface without onTap does not react to presses',
      (tester) async {
    // Negative control for the press test above.
    await tester.pumpWidget(designHost(
      const Center(child: DshSurface(child: Text('still'))),
    ));
    expect(find.byType(AnimatedScale), findsNothing);
  });
}
```

（`DecoratedBox` 的描边只绘制、不占布局，所以文字相对外框的偏移等于内边距。）

- [ ] **步骤 2：运行测试验证失败**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_surface_test.dart`
预期：编译失败，`dsh_surface.dart` 不存在。

- [ ] **步骤 3：实现 `DshSurface`**

创建 `flutter_ui/lib/src/ui/design/dsh_surface.dart`：

```dart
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
       child = _CapsuleRow(icon: icon, label: label, trailing: trailing);

  static const capsuleHeight = 36.0;
  static const capsuleIcon = 16.0;

  final DshSurfaceKind kind;
  final DshTone tone;

  /// Cards only: 12 padding instead of 16.
  final bool compact;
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
    final padding = switch (widget.kind) {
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
        child: IconTheme.merge(
          data: IconThemeData(color: toneColor ?? p.inkSoft),
          child: widget.child,
        ),
      ),
    );
    if (widget.kind == DshSurfaceKind.capsule) {
      surface = SizedBox(height: DshSurface.capsuleHeight, child: surface);
    }
    final onTap = widget.onTap;
    if (onTap == null) return surface;
    return GestureDetector(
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
```

- [ ] **步骤 4：运行测试验证通过**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_surface_test.dart`
预期：全部 PASS（按步骤 1 末尾说明处理描边偏移）。

- [ ] **步骤 5：门禁、格式化、静态检查**

运行：`/e/tools/flutter/bin/dart.bat format lib/src/ui/design/dsh_surface.dart test/dsh_surface_test.dart && /e/tools/flutter/bin/flutter.bat analyze lib/src/ui/design test/dsh_surface_test.dart && /e/tools/flutter/bin/flutter.bat test test/design_token_gate_test.dart`
预期：`No issues found!`；门禁 5 PASS 1 skipped。

---

### 任务 5：共用弹出路由与玻璃浮层 `DshFloatingPanel`

**文件：**
- 创建：`flutter_ui/lib/src/ui/design/dsh_popup_route.dart`
- 创建：`flutter_ui/lib/src/ui/design/dsh_floating_panel.dart`
- 测试：`flutter_ui/test/dsh_floating_panel_test.dart`

- [ ] **步骤 1：写失败的测试**

创建 `flutter_ui/test/dsh_floating_panel_test.dart`：

```dart
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_floating_panel.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_popup_route.dart';
import 'package:dsh_native_chat/src/ui/glass_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

const _anchor = Rect.fromLTWH(20, 100, 300, 48);

Widget _opener(
  void Function(BuildContext context) open, {
  bool reduceMotion = false,
}) =>
    designHost(
      Builder(
        builder: (context) => Align(
          alignment: Alignment.bottomCenter,
          child: TextButton(
            onPressed: () => open(context),
            child: const Text('open'),
          ),
        ),
      ),
      reduceMotion: reduceMotion,
    );

void _openBelow(BuildContext context, [String body = 'panel']) =>
    showDshFloatingPanel<void>(
      context,
      anchor: _anchor,
      builder: (_) => SizedBox(height: 80, child: Text(body)),
    );

void main() {
  const m = DshMotion();

  testWidgets('sits 8 dp under its anchor, as wide as it', (tester) async {
    await tester.pumpWidget(_opener(_openBelow));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byType(GlassPanel));
    expect(rect.topLeft, Offset(_anchor.left, _anchor.bottom + m.travel));
    expect(rect.width, _anchor.width);
  });

  testWidgets('above its anchor when asked', (tester) async {
    // Negative control for the placement above.
    await tester.pumpWidget(_opener((context) => showDshFloatingPanel<void>(
          context,
          anchor: _anchor.shift(const Offset(0, 300)),
          side: DshPanelSide.above,
          builder: (_) => const SizedBox(height: 80, child: Text('panel')),
        )));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(GlassPanel)).bottom,
        _anchor.top + 300 - m.travel);
  });

  testWidgets('comes in over slow with the settle overshoot, leaves faster',
      (tester) async {
    await tester.pumpWidget(_opener(_openBelow));
    await tester.tap(find.text('open'));
    await tester.pump();
    final route = ModalRoute.of(tester.element(find.text('panel')))!;
    expect(route, isA<DshPopupRoute<void>>());
    expect(route.transitionDuration, m.slow);
    expect(route.reverseTransitionDuration, m.exitOf(m.slow));
    expect(tester.getRect(find.byType(GlassPanel)).width,
        lessThan(_anchor.width));
    // At ~64 % of the time the settle curve is at its ~4 % peak: the panel
    // is a hair wider than it ends.
    await tester.pump(m.slow * .64);
    expect(tester.getRect(find.byType(GlassPanel)).width,
        greaterThan(_anchor.width));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(GlassPanel)).width, _anchor.width);
  });

  testWidgets('reduce motion: in place on the first frame, no overshoot',
      (tester) async {
    // Negative control for the motion test above.
    await tester.pumpWidget(_opener(_openBelow, reduceMotion: true));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump();
    expect(tester.getRect(find.byType(GlassPanel)).width, _anchor.width);
  });

  testWidgets('an outside tap closes it', (tester) async {
    await tester.pumpWidget(_opener(_openBelow));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('panel'), findsNothing);
  });

  testWidgets('back closes it', (tester) async {
    await tester.pumpWidget(_opener(_openBelow));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('panel'), findsNothing);
  });

  testWidgets('opening a second panel closes the first', (tester) async {
    late BuildContext host;
    await tester.pumpWidget(_opener((context) {
      host = context;
      _openBelow(context, 'A');
    }));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    _openBelow(host, 'B');
    await tester.pumpAndSettle();
    expect(find.text('A'), findsNothing);
    expect(find.text('B'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('A'), findsNothing);
    expect(find.text('B'), findsNothing);
  });

  testWidgets('two raw popup routes do stack', (tester) async {
    // Negative control: the probe above can see a panel left underneath.
    late BuildContext host;
    await tester.pumpWidget(_opener((context) => host = context));
    await tester.tap(find.text('open'));
    DshPopupRoute<void> raw(String text) => DshPopupRoute<void>(
          motion: m,
          pageBuilder: (_) => Center(child: Text(text)),
          transition: (_, _, child) => child,
        );
    Navigator.of(host).push(raw('A'));
    Navigator.of(host).push(raw('B'));
    await tester.pumpAndSettle();
    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
  });
}
```

- [ ] **步骤 2：运行测试验证失败**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_floating_panel_test.dart`
预期：编译失败，`dsh_floating_panel.dart` / `dsh_popup_route.dart` 不存在。

- [ ] **步骤 3：实现共用弹出路由**

创建 `flutter_ui/lib/src/ui/design/dsh_popup_route.dart`：

```dart
import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_tokens.dart';

/// The route behind every floating panel and confirm box: the tokens time
/// it (slow in, the exit share of it out), and an outside tap or the back
/// button closes it.
class DshPopupRoute<T> extends PopupRoute<T> {
  DshPopupRoute({
    required this.motion,
    required this.pageBuilder,
    required this.transition,
    this.scrim,
    super.settings,
  });

  final DshMotion motion;
  final WidgetBuilder pageBuilder;
  final Widget Function(
    BuildContext context,
    Animation<double> animation,
    Widget child,
  )
  transition;

  /// Barrier colour; null leaves the content behind uncovered.
  final Color? scrim;

  @override
  Color? get barrierColor => scrim;

  @override
  bool get barrierDismissible => true;

  @override
  String get barrierLabel => '关闭';

  @override
  Duration get transitionDuration => motion.slow;

  @override
  Duration get reverseTransitionDuration => motion.exitOf(motion.slow);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => pageBuilder(context);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => transition(context, animation, child);
}

/// Pops [child] in: from [travel] away and the token's start scale, landing
/// with the settle overshoot; out the same way with the exit curve.
class DshPopIn extends StatelessWidget {
  const DshPopIn({
    super.key,
    required this.animation,
    this.travel = Offset.zero,
    this.alignment = Alignment.center,
    required this.child,
  });

  final Animation<double> animation;
  final Offset travel;
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final m = DshTokens.of(context).motion;
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final shown = m.shown(animation, m.settle);
        final fade = m.shown(animation, m.enter).clamp(0.0, 1.0);
        return Opacity(
          opacity: fade,
          child: Transform.translate(
            offset: travel * (1 - shown),
            child: Transform.scale(
              scale: m.popFrom + (1 - m.popFrom) * shown,
              alignment: alignment,
              child: child,
            ),
          ),
        );
      },
    );
  }
}
```

- [ ] **步骤 4：实现玻璃浮层**

创建 `flutter_ui/lib/src/ui/design/dsh_floating_panel.dart`：

```dart
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_tokens.dart';
import '../glass_panel.dart';
import 'dsh_popup_route.dart';

enum DshPanelSide { below, above }

/// The panel on screen, if any: only one floats at a time.
DshPopupRoute<Object?>? _openPanel;

/// Floats a glass panel for a quick choice or a glance, as wide as [anchor]
/// and [DshMotion.travel] from it on [side]. An outside tap or back closes
/// it; opening another closes this one first. Lay rows out with
/// `dshStaggered` so they enter one after another.
Future<T?> showDshFloatingPanel<T>(
  BuildContext context, {
  required Rect anchor,
  DshPanelSide side = DshPanelSide.below,
  required WidgetBuilder builder,
}) {
  final navigator = Navigator.of(context);
  final motion = DshTokens.of(context).motion;
  final previous = _openPanel;
  if (previous != null && previous.isActive) {
    previous.navigator?.removeRoute(previous);
  }
  final below = side == DshPanelSide.below;
  final route = DshPopupRoute<T>(
    motion: motion,
    pageBuilder: (context) =>
        _PanelPlacement(anchor: anchor, side: side, builder: builder),
    transition: (context, animation, child) => DshPopIn(
      animation: animation,
      travel: Offset(0, below ? -motion.travel : motion.travel),
      alignment: below ? Alignment.topCenter : Alignment.bottomCenter,
      child: child,
    ),
  );
  _openPanel = route;
  return navigator.push(route);
}

class _PanelPlacement extends StatelessWidget {
  const _PanelPlacement({
    required this.anchor,
    required this.side,
    required this.builder,
  });

  final Rect anchor;
  final DshPanelSide side;
  final WidgetBuilder builder;

  /// A panel squeezed by the screen edge still shows this much.
  static const minHeight = 120.0;

  @override
  Widget build(BuildContext context) {
    final t = DshTokens.of(context);
    final screen = MediaQuery.sizeOf(context);
    final gap = t.motion.travel;
    final below = side == DshPanelSide.below;
    final room = below
        ? screen.height - anchor.bottom - gap - t.space.s24
        : anchor.top - gap - t.space.s24;
    return Stack(
      children: [
        Positioned(
          left: anchor.left,
          width: anchor.width,
          top: below ? anchor.bottom + gap : null,
          bottom: below ? null : screen.height - anchor.top + gap,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: math.max(room, minHeight)),
            child: Material(
              type: MaterialType.transparency,
              child: GlassPanel(radius: t.radius.lg, child: builder(context)),
            ),
          ),
        ),
      ],
    );
  }
}
```

（浮层与来源之间的空隙取 `motion.travel`（8 dp），与规格 4.2「从来源方向 8 dp 外移入」一致：浮层最终离来源 8 dp，进场时从再远 8 dp 处移入。）

- [ ] **步骤 5：运行测试验证通过**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_floating_panel_test.dart`
预期：全部 PASS。若「opening a second panel closes the first」失败，先确认 `removeRoute` 在 Flutter 3.50 下对仍在进场动画中的路由的行为（查 `navigator.dart` 的 `removeRoute`），不要改动断言。

- [ ] **步骤 6：门禁、格式化、静态检查**

运行：`/e/tools/flutter/bin/dart.bat format lib/src/ui/design/dsh_popup_route.dart lib/src/ui/design/dsh_floating_panel.dart test/dsh_floating_panel_test.dart && /e/tools/flutter/bin/flutter.bat analyze lib/src/ui/design test/dsh_floating_panel_test.dart && /e/tools/flutter/bin/flutter.bat test test/design_token_gate_test.dart`
预期：`No issues found!`；门禁 5 PASS 1 skipped。

---

### 任务 6：玻璃确认框 `DshConfirm`

**文件：**
- 创建：`flutter_ui/lib/src/ui/design/dsh_confirm.dart`
- 测试：`flutter_ui/test/dsh_confirm_test.dart`

- [ ] **步骤 1：写失败的测试**

创建 `flutter_ui/test/dsh_confirm_test.dart`：

```dart
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_confirm.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_popup_route.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

Future<Future<bool>> _open(
  WidgetTester tester, {
  bool destructive = false,
}) async {
  late Future<bool> result;
  await tester.pumpWidget(designHost(Builder(
    builder: (context) => TextButton(
      onPressed: () => result = showDshConfirm(
        context,
        title: '撤回这一轮？',
        message: '将删除 c.txt',
        confirmLabel: '撤回',
        destructive: destructive,
      ),
      child: const Text('open'),
    ),
  )));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  const t = DshTokens.standard;

  testWidgets('title 20, message 15, cancel left of the action',
      (tester) async {
    await _open(tester);
    expect(tester.widget<Text>(find.text('撤回这一轮？')).style!.fontSize,
        t.text.panelTitle);
    expect(tester.widget<Text>(find.text('将删除 c.txt')).style!.fontSize,
        t.text.body);
    expect(tester.getCenter(find.text('取消')).dx,
        lessThan(tester.getCenter(find.text('撤回')).dx));
  });

  testWidgets('the action answers true', (tester) async {
    final result = await _open(tester);
    await tester.tap(find.text('撤回'));
    await tester.pumpAndSettle();
    expect(await result, isTrue);
    expect(find.byType(DshConfirm), findsNothing);
  });

  testWidgets('cancel, an outside tap and back all answer false',
      (tester) async {
    var result = await _open(tester);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await result, isFalse);

    result = await _open(tester);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(await result, isFalse);

    result = await _open(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await result, isFalse);
  });

  testWidgets('a destructive action is filled with the bad colour',
      (tester) async {
    await _open(tester, destructive: true);
    final bad = DshPalette.of(tester.element(find.text('撤回'))).bad;
    Color? fill() => tester
        .widget<FilledButton>(find.ancestor(
          of: find.text('撤回'),
          matching: find.byType(FilledButton),
        ))
        .style
        ?.backgroundColor
        ?.resolve(const <WidgetState>{});
    expect(fill(), bad);
    // Negative control: an ordinary action is not.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _open(tester);
    expect(fill(), isNot(bad));
  });

  testWidgets('dims what is behind, pops in over slow, leaves faster',
      (tester) async {
    await _open(tester);
    final route = ModalRoute.of(tester.element(find.byType(DshConfirm)))!;
    expect(route, isA<DshPopupRoute<bool>>());
    expect(route.barrierColor!.a, greaterThan(0));
    expect(route.transitionDuration, t.motion.slow);
    expect(route.reverseTransitionDuration, t.motion.exitOf(t.motion.slow));
  });
}
```

- [ ] **步骤 2：运行测试验证失败**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_confirm_test.dart`
预期：编译失败，`dsh_confirm.dart` 不存在。

- [ ] **步骤 3：实现确认框**

创建 `flutter_ui/lib/src/ui/design/dsh_confirm.dart`：

```dart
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
  final palette = DshPalette.of(context);
  final answer = await Navigator.of(context).push(
    DshPopupRoute<bool>(
      motion: motion,
      scrim: palette.ink.withValues(alpha: DshConfirm.scrimAlpha),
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

  static const scrimAlpha = .28;
  static const maxWidth = 360.0;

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
```

注意测试中 `fill()` 对非破坏性按钮读取 `style?.backgroundColor`：`style` 为 null 时返回 null，`isNot(bad)` 成立，这正是要证明的「未着 bad 色」。

- [ ] **步骤 4：运行测试验证通过**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_confirm_test.dart`
预期：全部 PASS。

- [ ] **步骤 5：门禁、格式化、静态检查**

运行：`/e/tools/flutter/bin/dart.bat format lib/src/ui/design/dsh_confirm.dart test/dsh_confirm_test.dart && /e/tools/flutter/bin/flutter.bat analyze lib/src/ui/design test/dsh_confirm_test.dart && /e/tools/flutter/bin/flutter.bat test test/design_token_gate_test.dart`
预期：`No issues found!`；门禁 5 PASS 1 skipped。

---

### 任务 7：底部面板 `DshSheet` 与面板内翻页 `DshSheetPager`

**文件：**
- 创建：`flutter_ui/lib/src/ui/design/dsh_sheet.dart`
- 测试：`flutter_ui/test/dsh_sheet_test.dart`

设计要点：

- `showDshSheet` 基于 `showModalBottomSheet` + `DraggableScrollableSheet`：初始半屏（0.5），可拖到全屏，拖到最小值（0.3）时由底部面板自身关闭（`shouldCloseOnMinExtent` 默认开启）。
- 简单面板把 `DraggableScrollableSheet` 的滚动控制器交给 `builder`，内容在顶端时继续下拉即可拉动面板。
- 标题区（把手 + 标题）自带拖动：通过 `DraggableScrollableController` 调整高度，松手吸附到 0.3（关闭）/ 0.5 / 1.0 中最近的一档。
- `DshSheetPager` 的页面**不**接收面板的滚动控制器（过渡期间新旧两页同时存在，一个控制器不能同时挂两个滚动视图）；翻页面板只能通过标题区改变高度。
- 进场 `slow` + `enter`，离场 `exitOf(slow)` + `exitReverse`，不回弹。

- [ ] **步骤 1：写失败的测试**

创建 `flutter_ui/test/dsh_sheet_test.dart`：

```dart
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

Future<void> _open(
  WidgetTester tester, {
  DshTokens? tokens,
  Widget Function(BuildContext, ScrollController)? builder,
}) async {
  await tester.pumpWidget(designHost(
    Builder(
      builder: (context) => TextButton(
        onPressed: () => showDshSheet<void>(
          context,
          title: '改动',
          subtitle: '共 1 个文件',
          builder: builder ??
              (context, controller) => ListView(
                    controller: controller,
                    children: [
                      for (var i = 0; i < 40; i++) Text('line $i'),
                    ],
                  ),
        ),
        child: const Text('open'),
      ),
    ),
    tokens: tokens,
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

double _sheetHeight(WidgetTester tester) =>
    tester.getSize(find.byType(DshSheet)).height;

void main() {
  const t = DshTokens.standard;

  testWidgets('opens at half the screen with a 20 title and a 13 subtitle',
      (tester) async {
    await _open(tester);
    final screen = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(_sheetHeight(tester), closeTo(screen * DshSheet.half, 1));
    expect(tester.widget<Text>(find.text('改动')).style!.fontSize,
        t.text.panelTitle);
    expect(tester.widget<Text>(find.text('共 1 个文件')).style!.fontSize,
        t.text.label);
  });

  testWidgets('the title size comes from the theme', (tester) async {
    // Negative control for the size assertion above.
    await _open(tester, tokens: const DshTokens(text: DshTypeScale(panelTitle: 22)));
    expect(tester.widget<Text>(find.text('改动')).style!.fontSize, 22);
  });

  testWidgets('slides in over slow with the enter curve, out faster',
      (tester) async {
    await _open(tester);
    final route = ModalRoute.of(tester.element(find.byType(DshSheet)))!
        as ModalBottomSheetRoute<void>;
    final style = route.sheetAnimationStyle!;
    expect(style.duration, t.motion.slow);
    expect(style.reverseDuration, t.motion.exitOf(t.motion.slow));
    expect(style.curve, same(t.motion.enter));
    expect((style.reverseCurve! as FlippedCurve).curve, same(t.motion.exit));
  });

  testWidgets('the close button closes it', (tester) async {
    await _open(tester);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byType(DshSheet), findsNothing);
  });

  testWidgets('dragging the header up opens it to full height',
      (tester) async {
    await _open(tester);
    final screen = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    await tester.drag(find.text('改动'), Offset(0, -screen * .45));
    await tester.pumpAndSettle();
    expect(_sheetHeight(tester), closeTo(screen, 1));
  });

  testWidgets('dragging the header down closes it', (tester) async {
    await _open(tester);
    final screen = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    await tester.drag(find.text('改动'), Offset(0, screen * .3));
    await tester.pumpAndSettle();
    expect(find.byType(DshSheet), findsNothing);
  });

  testWidgets('a small header drag snaps back to half', (tester) async {
    // Negative control for the two drags above.
    await _open(tester);
    final screen = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    await tester.drag(find.text('改动'), Offset(0, -screen * .05));
    await tester.pumpAndSettle();
    expect(_sheetHeight(tester), closeTo(screen * DshSheet.half, 1));
  });

  group('DshSheetPager', () {
    Future<void> openPager(WidgetTester tester) => _open(
          tester,
          builder: (context, _) => DshSheetPager(
            root: Builder(
              builder: (context) => TextButton(
                onPressed: () => DshSheetPager.of(context)
                    .push(const Center(child: Text('diff of b.txt'))),
                child: const Text('b.txt'),
              ),
            ),
          ),
        );

    double incomingDx(WidgetTester tester, String text) => tester
        .widget<SlideTransition>(find
            .ancestor(of: find.text(text), matching: find.byType(SlideTransition))
            .first)
        .position
        .value
        .dx;

    testWidgets('a page slides in from the right while the old one fades',
        (tester) async {
      await openPager(tester);
      await tester.tap(find.text('b.txt'));
      await tester.pump();
      await tester.pump(t.motion.base ~/ 2);
      expect(find.text('b.txt'), findsOneWidget);
      expect(incomingDx(tester, 'diff of b.txt'), greaterThan(0));
      await tester.pumpAndSettle();
      expect(find.text('b.txt'), findsNothing);
    });

    testWidgets('back returns a page, from the left, and keeps the sheet',
        (tester) async {
      await openPager(tester);
      await tester.tap(find.text('b.txt'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(t.motion.base ~/ 2);
      expect(incomingDx(tester, 'b.txt'), lessThan(0));
      await tester.pumpAndSettle();
      expect(find.text('b.txt'), findsOneWidget);
      expect(find.byType(DshSheet), findsOneWidget);
      // Negative control: on the first page back closes the sheet.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(DshSheet), findsNothing);
    });
  });
}
```

- [ ] **步骤 2：运行测试验证失败**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_sheet_test.dart`
预期：编译失败，`dsh_sheet.dart` 不存在。

- [ ] **步骤 3：实现底部面板**

创建 `flutter_ui/lib/src/ui/design/dsh_sheet.dart`：

```dart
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
    builder: (context) =>
        _DshSheetFrame(title: title, subtitle: subtitle, builder: builder),
  );
}

class _DshSheetFrame extends StatefulWidget {
  const _DshSheetFrame({
    required this.title,
    required this.subtitle,
    required this.builder,
  });

  final String title;
  final String? subtitle;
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
    initialChildSize: DshSheet.half,
    minChildSize: DshSheet.closeAt,
    maxChildSize: 1,
    snap: true,
    snapSizes: const [DshSheet.half],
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
/// way. Back pops a page before it closes the sheet.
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
  final _pages = <Widget>[];
  late final AnimationController _turn = AnimationController(
    vsync: this,
    value: 1,
  );
  CurvedAnimation? _curve;
  Widget? _leaving;
  bool _forward = true;

  Widget get _current => _pages.isEmpty ? widget.root : _pages.last;

  void push(Widget page) => _go(() => _pages.add(page), forward: true);

  /// Returns false when already on the first page.
  bool pop() {
    if (_pages.isEmpty) return false;
    _go(_pages.removeLast, forward: false);
    return true;
  }

  void _go(VoidCallback change, {required bool forward}) {
    final m = DshTokens.of(context).motion;
    setState(() {
      _leaving = _current;
      change();
      _forward = forward;
    });
    _turn.duration = m.base;
    if (m.base == Duration.zero) {
      _turn.value = 1;
    } else {
      _turn.forward(from: 0);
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
    final leaving = _leaving;
    return PopScope(
      canPop: _pages.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) pop();
      },
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _turn,
          builder: (context, _) => Stack(
            fit: StackFit.expand,
            children: [
              if (leaving != null && _turn.value < 1)
                IgnorePointer(
                  child: FadeTransition(
                    opacity: ReverseAnimation(curve),
                    child: leaving,
                  ),
                ),
              SlideTransition(
                position: Tween(
                  begin: Offset(_forward ? 1 : -1, 0),
                  end: Offset.zero,
                ).animate(curve),
                child: KeyedSubtree(
                  key: ValueKey(_pages.length),
                  child: _current,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
```


- [ ] **步骤 4：运行测试验证通过**

运行：`/e/tools/flutter/bin/flutter.bat test test/dsh_sheet_test.dart`
预期：全部 PASS。若「opens at half」的高度偏离，先打印 `tester.view` 尺寸与 `useSafeArea` 带来的上边距，确认半屏的基准是可用高度而不是整屏，再决定是修正实现还是在规格允许范围内修正断言的基准（后者须在提交信息中说明）。

- [ ] **步骤 5：门禁、格式化、静态检查**

运行：`/e/tools/flutter/bin/dart.bat format lib/src/ui/design/dsh_sheet.dart test/dsh_sheet_test.dart && /e/tools/flutter/bin/flutter.bat analyze lib/src/ui/design test/dsh_sheet_test.dart && /e/tools/flutter/bin/flutter.bat test test/design_token_gate_test.dart`
预期：`No issues found!`；门禁 5 PASS 1 skipped。

---

### 任务 8：深色主题与减少动态效果的组件冒烟测试

**文件：**
- 测试：`flutter_ui/test/design_components_modes_test.dart`

规格第 7 节要求浅色、深色、减少动态效果三套都验收。本批没有界面调用方，用一个测试把五类组件在深色与减少动态效果下各打开一次，确认不抛异常、颜色取自深色调色板、所有过渡一帧到位。

- [ ] **步骤 1：写测试**

创建 `flutter_ui/test/design_components_modes_test.dart`：

```dart
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_confirm.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_floating_panel.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_sheet.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_surface.dart';
import 'package:dsh_native_chat/src/ui/design/dsh_transitions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'design_test_host.dart';

void main() {
  testWidgets('dark: a surface takes the dark palette', (tester) async {
    await tester.pumpWidget(
      designHost(const DshSurface(child: Text('c')), dark: true),
    );
    final d = tester
        .widget<DecoratedBox>(find
            .descendant(
              of: find.byType(DshSurface),
              matching: find.byType(DecoratedBox),
            )
            .first)
        .decoration as BoxDecoration;
    final dark = DshPalette.of(tester.element(find.text('c')));
    expect(d.color, dark.surface);
    // Negative control: the dark surface differs from the light one.
    expect(d.color,
        isNot(DshPalette.colorsFor(DshMood.mist, Brightness.light).surface));
  });

  testWidgets('reduce motion: every component lands on its first frame',
      (tester) async {
    late BuildContext host;
    await tester.pumpWidget(designHost(
      Builder(builder: (context) {
        host = context;
        return const DshEnter(child: Text('enter'));
      }),
      reduceMotion: true,
    ));
    await tester.pump();
    expect(
      tester
          .widget<Opacity>(find
              .ancestor(of: find.text('enter'), matching: find.byType(Opacity))
              .first)
          .opacity,
      1,
    );

    showDshFloatingPanel<void>(host,
        anchor: const Rect.fromLTWH(0, 0, 200, 40),
        builder: (_) => const Text('panel'));
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump();

    showDshConfirm(host, title: 't', confirmLabel: 'ok');
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    await tester.tap(find.text('ok'));
    await tester.pump();
    await tester.pump();

    showDshSheet<void>(host,
        title: 's', builder: (_, c) => ListView(controller: c));
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    expect(find.byType(DshSheet), findsOneWidget);
  });
}
```

- [ ] **步骤 2：运行测试**

运行：`/e/tools/flutter/bin/flutter.bat test test/design_components_modes_test.dart`
预期：PASS。若 `hasRunningAnimations` 为 true，用 `tester.binding.transientCallbackCount` 打印仍在运行的动画来源，定位是哪个组件没有读取 `DshTokens.of` 的归零时长，修实现，不改断言。

负对照：把 `reduceMotion: true` 临时改成 `false` 跑一次，预期第一个 `hasRunningAnimations` 断言 FAIL；确认后改回。

- [ ] **步骤 3：格式化与静态检查**

运行：`/e/tools/flutter/bin/dart.bat format test/design_components_modes_test.dart && /e/tools/flutter/bin/flutter.bat analyze test/design_components_modes_test.dart`
预期：`No issues found!`

---

### 任务 9：文档同步、全量验证与提交

**文件：**
- 修改：`docs/native-chat/cards-and-motion.md`（第 1 节「通用约定」之后新增一节）

- [ ] **步骤 1：更新文档**

在 `docs/native-chat/cards-and-motion.md` 的「## 1. 通用约定」一节末尾（「## 2. 顶栏卡片组」之前）插入：

```markdown
### 1.1 设计令牌与共用组件

自 2026-12-07 起，对话界面的圆角、间距、字号与动效统一取自 `flutter_ui/lib/src/theme/dsh_tokens.dart`（`DshTokens.of(context)`），数值见设计规格 `docs/superpowers/specs/2026-12-07-native-ui-design-system-design.md` 第 3 节。系统开启「减少动态效果」时，`DshTokens.of` 返回的所有过渡时长为 0，循环动画停止。

共用组件位于 `flutter_ui/lib/src/ui/design/`：

| 组件 | 用途 |
| --- | --- |
| `DshSurface` | 卡片、胶囊、内嵌块三种表面；可点按时按压缩至 97.5%；状态只改描边与图标颜色 |
| `showDshFloatingPanel` | 玻璃浮层：快速选择或一眼查看；8 dp 外移入并由 96% 放大，落定微回弹；同一时刻只有一个 |
| `showDshSheet` / `DshSheetPager` | 底部面板：较长内容；半屏起，可拖至全屏，下拉关闭；面板内翻页右进左出 |
| `showDshConfirm` | 玻璃确认框：取代 Material 原生对话框 |
| `DshEnter` / `dshStaggered` / `DshSwap` / `DshReorderItem` / `dshReorderProxy` | 入场、依次入场、内容替换、列表增删与拖动 |

门禁测试 `flutter_ui/test/design_token_gate_test.dart` 统计 `lib/src/ui/`（设置页除外）中写死的圆角、字号、毫秒时长与 `Curves.*`：`design/` 必须为 0，其余文件不得超过 `test/design_token_baseline.json` 中的基线；迁移使某文件数量下降时，须在同一改动中下调基线。

下文各节描述的是迁移前的现状，随批次 1–4 逐节改写。
```


- [ ] **步骤 2：全量测试**

运行：`/e/tools/flutter/bin/flutter.bat test`（预计数分钟，后台运行）
预期：全部 PASS，门禁 1 个 skipped。与执行前的通过数相比，只多出本批新增的测试。

- [ ] **步骤 3：全量静态检查**

运行：`/e/tools/flutter/bin/flutter.bat analyze lib test`
预期：没有新增问题（与执行前相同的既有提示可保留，在报告中列出）。

- [ ] **步骤 4：核对改动范围**

运行：`cd /e/tmp/wt-flutter-native-chat && git status --short && git diff --stat -- flutter_ui/lib/src/theme/dsh_theme.dart`
预期：`dsh_theme.dart` 只有 2 行变化（import 与 extensions）；新增文件与「文件结构」表一致；没有触碰其他已改文件。

- [ ] **步骤 5：征得同意后提交**

向用户报告：已实测项（各测试文件结果、门禁负对照结果）与未验证项（无界面调用方，未做模拟器截图与录屏，留待批次 1）。用户同意后执行：

```bash
cd /e/tmp/wt-flutter-native-chat
paths=(
  flutter_ui/lib/src/theme/dsh_tokens.dart flutter_ui/lib/src/theme/dsh_theme.dart
  flutter_ui/lib/src/ui/design/dsh_transitions.dart flutter_ui/lib/src/ui/design/dsh_surface.dart
  flutter_ui/lib/src/ui/design/dsh_popup_route.dart flutter_ui/lib/src/ui/design/dsh_floating_panel.dart
  flutter_ui/lib/src/ui/design/dsh_confirm.dart flutter_ui/lib/src/ui/design/dsh_sheet.dart
  flutter_ui/test/design_test_host.dart flutter_ui/test/dsh_tokens_test.dart
  flutter_ui/test/design_token_gate_test.dart flutter_ui/test/design_token_baseline.json
  flutter_ui/test/dsh_transitions_test.dart flutter_ui/test/dsh_surface_test.dart
  flutter_ui/test/dsh_floating_panel_test.dart flutter_ui/test/dsh_confirm_test.dart
  flutter_ui/test/dsh_sheet_test.dart flutter_ui/test/design_components_modes_test.dart
  docs/native-chat/cards-and-motion.md
)
git add -- "${paths[@]}"
git commit -F - -- "${paths[@]}" <<'MSG'
feat(native-chat): 设计令牌、共用组件与门禁测试（设计规范批次 0）

新增 DshTokens 主题扩展（圆角、间距、字号、动效），系统减少动态效果时过渡时长统一归零；
新增 ui/design 下的卡片表面、玻璃浮层、底部面板、玻璃确认框与过渡组件；
新增门禁测试，以基线约束 lib/src/ui 中写死的圆角、字号、时长与曲线只减不增，design 目录须为零。
本批不改动现有界面组件。

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
MSG
```
