# 顶栏叠卡、会话列表与工具动效 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 superpowers:subagent-driven-development（推荐）或 superpowers:executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** 顶栏改为「菜单 + 标题 + 叠卡 + 更多」（规格见 `docs/superpowers/specs/2026-12-06-header-card-deck-design.md`），优化抽屉中的会话列表显示，并为各类工具调用补齐状态动效。

**架构：** 卡片生成是纯函数（`header_cards.dart`），叠卡是自带手势与动画的独立组件（`header_deck.dart`），列表与详情是锚定在顶栏下方的弹出层（`header_popups.dart`）；`ChatShell` 只负责拼装数据和把卡片点按分派到既有入口（搜索栏、运行环境面板、子代理面板）。符号模式偏好沿用侧栏开合偏好的路径：Android `native_chat_ui` 偏好 → `readAppearance` / `writeHeaderSymbols` → `main.dart` 状态 → `HeaderCardsScope`。会话列表只改 `session_drawer.dart` 的行与分段呈现。工具动效全部为局部的 `StatefulWidget` / 隐式动画，不改数据模型。三部分（A 顶栏、B 会话列表、C 工具动效）互不依赖，可分别提交、分别验收。

**技术栈：** Flutter（`material_ui`）、`flutter_test`；Android 宿主（Kotlin）只在任务 A4 增加一个偏好读写。

---

## 0. 约束（执行前必读）

- 只按路径提交：`git add -- <具体文件>`，再 `git commit -- <同一批路径>`。禁止 `git stash`、`git checkout -- <目录>`、`git commit -a`、`git add -A`、`git reset`、`git clean`。动手前先 `git status`。
- 每条新断言必须做负对照：临时破坏被测行为（例如把动画时长改为 `Duration.zero`、把条件取反），确认测试变红，再恢复并确认恢复后的 `git diff` 只剩本任务改动。
- 不放宽既有断言。确需调整时，在提交信息中逐条写明：哪条断言、为什么调整、旧断言为什么不再成立。
- 代码、界面文字、提交信息与本仓库文档中不出现任何竞品名称（本仓库为公开仓库）。
- 所有动效在 `MediaQuery.disableAnimationsOf(context)` 为真时直接呈现终态。
- 无限循环动画（光标闪烁、微光、呼吸点）只在对应元素处于「运行中」时存在；新动画不得出现在静止状态。
- 命令约定（在 `flutter_ui/` 下）：
  - 单测：`/e/tools/flutter/bin/flutter.bat test test/<file>.dart`
  - 全量：`/e/tools/flutter/bin/flutter.bat test`
  - 静态检查：`/e/tools/flutter/bin/flutter.bat analyze lib test`
  - 格式化：`/e/tools/flutter/bin/dart.bat format <files>`
  - Android 单测（在仓库根）：`flutter_ui/.android/gradlew.bat -p E:/tmp/wt-flutter-native-chat :app:testDebugUnitTest --tests <类名> -Pabi=arm64-v8a -Ppackage=noruntime --offline -Pkotlin.incremental=false --console=plain`
- 文件一律 LF 换行（仓库 `.gitattributes` 要求 `eol=lf`）。

## 1. 文件结构

| 文件 | 职责 | 部分 |
|---|---|---|
| 创建 `flutter_ui/lib/src/ui/header_cards.dart` | `HeaderCardKind`、`HeaderCard`、`buildHeaderCards`、`headerSymbolCount`、`HeaderCardsScope` | A |
| 创建 `flutter_ui/lib/src/ui/header_deck.dart` | `HeaderDeck`：叠卡绘制、竖滑切换、点按、长按切符号、读屏操作 | A |
| 创建 `flutter_ui/lib/src/ui/header_popups.dart` | `showHeaderCardList`（更多）、`showHeaderCardDetail`（项目、Agent 预设详情） | A |
| 修改 `flutter_ui/lib/src/bridge/host_bridge.dart` | `writeHeaderSymbols` | A |
| 修改 `app/src/main/java/app/dsh/mobile/NativeChatActivity.kt` | `readAppearance` 带出 `headerSymbols`；新增 `writeHeaderSymbols` | A |
| 修改 `flutter_ui/lib/main.dart` | 符号模式状态、写入与失败回滚、提供 `HeaderCardsScope` | A |
| 修改 `flutter_ui/lib/src/ui/chat_shell.dart` | `_TopBar` 改为菜单 + 标题 + 叠卡 + 更多；`ChatShell` 生成卡片并分派点按 | A |
| 创建 `flutter_ui/test/header_test_helpers.dart` | `openHeaderCard`：经「更多」打开某张卡（供迁移的既有测试使用） | A |
| 创建 `flutter_ui/lib/src/ui/session_time.dart` | `sessionInstant`、`sessionTimeLabel`、`SessionAge` 分段：纯函数 | B |
| 修改 `flutter_ui/lib/src/ui/session_drawer.dart` | 行尾相对时间、运行中呼吸点与副标题、按日期分段、当前会话强调条、打开时逐行入场 | B |
| 修改 `flutter_ui/lib/src/ui/row_entrance.dart` | 新增可选 `delay` 参数，供逐行入场使用 | B |
| 修改 `flutter_ui/lib/src/ui/turn_timeline.dart` | 时间线节点在状态变化时的「落定」弹跳与颜色过渡 | C |
| 创建 `flutter_ui/lib/src/ui/tool_motion.dart` | `BlinkingCursor`、`ShimmerLabel`、`CountUpText`：工具卡共用的小动效部件 | C |
| 修改 `flutter_ui/lib/src/ui/tool_process_card.dart` | 命令运行中光标、思考运行中微光、编辑增删行数滚动计数 | C |
| 修改 `flutter_ui/lib/src/ui/tool_content_view.dart` | 计划步骤完成时对勾弹出与进度条；子代理与文件卡逐项入场 | C |
| 测试：`test/header_cards_test.dart`、`test/header_deck_test.dart`、`test/header_popups_test.dart`、`test/header_symbols_persistence_test.dart`、`test/top_header_test.dart`、`test/session_time_test.dart`、`test/session_list_display_test.dart`、`test/tool_motion_test.dart` | 新增 | A/B/C |

## 2. 关键设计决定

1. **卡片点按复用既有入口。** 搜索卡调用 `ConversationSearchRequest.open`（打开既有对话内搜索栏），运行环境卡调用 `_openRuntimePanel`，子代理卡调用 `showSubagentPanel`；只有项目与 Agent 预设两张卡使用新的顶栏详情弹出层。这样既有面板及其测试不变，只是入口换了位置。
2. **弹出层用路由实现。** 「更多」列表与详情都是 `showGeneralDialog` 弹出层（透明遮罩、锚定在顶栏下方、与顶栏同宽），外部点按与返回键关闭由路由负责，不在 `ChatShell` 里另做遮罩。
3. **项目判定**：`EngineWorkspace.sessionIds` 含当前会话即为项目会话；不再依赖主目录路径比较。
4. **预设判定**：会话行的 `agentPresetId` → `selectedAgentPresetId` → 名单中 `isDefault` 的预设；都没有则不出现预设卡。
5. **退役键**（仅指顶栏中的；`ConversationFlow` 独立使用时自带的 `conversation-search-open` 保留，`conversation_search_test.dart` 依赖的是它，无需迁移）：`conversation-search-open`、`runtime-selector`、`subagent-selector`、`web-fallback`、`conversation-status-line`、`conversation-status-dot`。迁移清单见任务 A6。
6. **会话时间单位**：`EngineSession.updatedAt` 来自 Host，单位未在代码中注明。`sessionInstant` 以 `> 1e12` 判为毫秒、否则为秒、`<= 0` 视为未知（不显示时间）。任务 B6 在真机抓一条真实值核对。

---

## A 部分：顶栏叠卡

### 任务 A1：卡片生成规则 `header_cards.dart`

**文件：**
- 创建：`flutter_ui/lib/src/ui/header_cards.dart`
- 测试：`flutter_ui/test/header_cards_test.dart`

- [ ] **步骤 1：编写失败的测试**

```dart
import 'package:dsh_native_chat/src/bridge/host_bridge.dart';
import 'package:dsh_native_chat/src/model/engine_agent_preset.dart';
import 'package:dsh_native_chat/src/model/engine_workspace.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:flutter_test/flutter_test.dart';

List<HeaderCardKind> _kinds(List<HeaderCard> cards) => [
  for (final card in cards) card.kind,
];

List<HeaderCard> _build({
  List<EngineWorkspace> workspaces = const [],
  List<EngineAgentPreset> presets = const [],
  String? presetId,
  int subagents = 0,
}) => buildHeaderCards(
  sessionId: 's1',
  workspaces: workspaces,
  host: HostInfo.preview,
  presets: presets,
  presetId: presetId,
  subagents: subagents,
);

const _presets = [
  EngineAgentPreset(id: 'a', isDefault: true, name: '通用助手'),
  EngineAgentPreset(id: 'b', isDefault: false, name: '构建', description: '改代码、跑命令'),
];

void main() {
  test('a plain chat shows search and runtime only', () {
    final cards = _build();
    expect(_kinds(cards), [HeaderCardKind.search, HeaderCardKind.runtime]);
    expect(cards[1].label, 'Bionic Node');
  });

  test('a session inside a workspace leads with the project', () {
    final cards = _build(
      workspaces: const [
        EngineWorkspace(id: 'w', title: 'dsh-android', path: '/p/dsh-android', sessionIds: ['s1']),
      ],
    );
    expect(_kinds(cards).first, HeaderCardKind.project);
    expect(cards.first.label, 'dsh-android');
    expect(cards.first.detail, '/p/dsh-android');
  });

  test('a workspace that does not hold this session adds nothing', () {
    final cards = _build(
      workspaces: const [
        EngineWorkspace(id: 'w', title: 'x', path: '/x', sessionIds: ['other']),
      ],
    );
    expect(_kinds(cards), isNot(contains(HeaderCardKind.project)));
  });

  test('the preset follows the session, then the default', () {
    String? label(String? id) => _build(presets: _presets, presetId: id)
        .where((c) => c.kind == HeaderCardKind.agent)
        .firstOrNull
        ?.label;
    expect(label('b'), '构建');
    expect(label(null), '通用助手');
    expect(label('gone'), '通用助手');
    expect(_build(presetId: 'b').map((c) => c.kind), isNot(contains(HeaderCardKind.agent)));
  });

  test('subagents appear only once observed', () {
    expect(_kinds(_build()), isNot(contains(HeaderCardKind.subagents)));
    final cards = _build(subagents: 2);
    expect(cards.last.kind, HeaderCardKind.subagents);
    expect(cards.last.label, '2 个子代理');
  });

  test('three symbols fit in one card width', () {
    expect(headerSymbolCount(112), 3);
    expect(headerSymbolCount(70), 1);
    expect(headerSymbolCount(10), 1);
  });
}
```

- [ ] **步骤 2：运行测试验证失败**

运行：`/e/tools/flutter/bin/flutter.bat test test/header_cards_test.dart`
预期：编译失败，`header_cards.dart` 不存在。

- [ ] **步骤 3：编写实现**

```dart
import 'package:material_ui/material_ui.dart';

import '../bridge/host_bridge.dart';
import '../model/engine_agent_preset.dart';
import '../model/engine_workspace.dart';

enum HeaderCardKind { project, search, runtime, agent, subagents }

/// One card in the header deck: what its face says and what it leads to.
@immutable
class HeaderCard {
  const HeaderCard({
    required this.kind,
    required this.label,
    required this.icon,
    this.detail = '',
  });

  final HeaderCardKind kind;

  /// The text on the card face.
  final String label;
  final IconData icon;

  /// Project path or preset description; empty for the other kinds.
  final String detail;

  String get title => switch (kind) {
    HeaderCardKind.project => '项目',
    HeaderCardKind.search => '搜索',
    HeaderCardKind.runtime => '运行环境',
    HeaderCardKind.agent => 'Agent 预设',
    HeaderCardKind.subagents => '子代理',
  };

  @override
  bool operator ==(Object other) =>
      other is HeaderCard &&
      other.kind == kind &&
      other.label == label &&
      other.icon == icon &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(kind, label, icon, detail);
}

/// The cards for the open conversation, in their default order. Only facts
/// the app actually has: nothing transient (running tools) and nothing it
/// would have to guess (model, turn time).
List<HeaderCard> buildHeaderCards({
  required String? sessionId,
  required List<EngineWorkspace> workspaces,
  required HostInfo host,
  required List<EngineAgentPreset> presets,
  required String? presetId,
  required int subagents,
}) {
  final project = sessionId == null
      ? null
      : workspaces.where((w) => w.sessionIds.contains(sessionId)).firstOrNull;
  final preset = presets.isEmpty
      ? null
      : presets.where((p) => p.id == presetId).firstOrNull ??
            presets.where((p) => p.isDefault).firstOrNull;
  return [
    if (project != null)
      HeaderCard(
        kind: HeaderCardKind.project,
        label: project.title.trim().isNotEmpty ? project.title.trim() : project.path,
        icon: Icons.folder_outlined,
        detail: project.path,
      ),
    const HeaderCard(
      kind: HeaderCardKind.search,
      label: '搜索对话',
      icon: Icons.search_rounded,
    ),
    HeaderCard(
      kind: HeaderCardKind.runtime,
      label: host.runtimeLabel,
      icon: host.runtimeMode.startsWith('ssh_')
          ? Icons.dns_outlined
          : Icons.terminal_rounded,
    ),
    if (preset != null)
      HeaderCard(
        kind: HeaderCardKind.agent,
        label: preset.label,
        icon: Icons.auto_awesome_outlined,
        detail: preset.description?.trim() ?? '',
      ),
    if (subagents > 0)
      HeaderCard(
        kind: HeaderCardKind.subagents,
        label: '$subagents 个子代理',
        icon: Icons.people_alt_outlined,
      ),
  ];
}

/// How many 32dp symbols (6dp apart) fit where one card would be.
int headerSymbolCount(double width, {double symbol = 32, double gap = 6}) =>
    ((width + gap) / (symbol + gap)).floor().clamp(1, 1 << 10);

/// The app-wide "cards or symbols" choice, stored by the Android host.
class HeaderCardsScope extends InheritedWidget {
  const HeaderCardsScope({
    super.key,
    required this.symbols,
    required this.onChanged,
    required super.child,
  });

  final bool symbols;
  final ValueChanged<bool> onChanged;

  static HeaderCardsScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HeaderCardsScope>();

  @override
  bool updateShouldNotify(HeaderCardsScope oldWidget) =>
      symbols != oldWidget.symbols || onChanged != oldWidget.onChanged;
}
```

- [ ] **步骤 4：运行测试验证通过**；负对照：把项目判定改为 `workspaces.firstOrNull`（不看 `sessionIds`），确认「does not hold this session」变红；把预设回退去掉（只按 `presetId` 找），确认「follows the session, then the default」变红；逐一恢复。

- [ ] **步骤 5：Commit**

```bash
git add -- flutter_ui/lib/src/ui/header_cards.dart flutter_ui/test/header_cards_test.dart
git commit -m "feat(native-chat): 新增顶栏卡片生成规则" -- flutter_ui/lib/src/ui/header_cards.dart flutter_ui/test/header_cards_test.dart
```

### 任务 A2：叠卡组件 `HeaderDeck`

**文件：**
- 创建：`flutter_ui/lib/src/ui/header_deck.dart`
- 测试：`flutter_ui/test/header_deck_test.dart`

- [ ] **步骤 1：编写失败的测试**

```dart
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:dsh_native_chat/src/ui/header_deck.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _search = HeaderCard(kind: HeaderCardKind.search, label: '搜索对话', icon: Icons.search_rounded);
const _runtime = HeaderCard(kind: HeaderCardKind.runtime, label: 'Bionic Node', icon: Icons.terminal_rounded);
const _agent = HeaderCard(kind: HeaderCardKind.agent, label: '通用助手', icon: Icons.auto_awesome_outlined);
const _project = HeaderCard(kind: HeaderCardKind.project, label: 'dsh-android', icon: Icons.folder_outlined, detail: '/p');
const _agents = HeaderCard(kind: HeaderCardKind.subagents, label: '1 个子代理', icon: Icons.people_alt_outlined);

class _Harness extends StatefulWidget {
  const _Harness({required this.cards, required this.activated});
  final List<HeaderCard> cards;
  final List<HeaderCardKind> activated;
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  bool symbols = false;
  @override
  Widget build(BuildContext context) => Center(
    child: HeaderDeck(
      cards: widget.cards,
      symbols: symbols,
      onSymbolsChanged: (value) => setState(() => symbols = value),
      onActivate: (card) => widget.activated.add(card.kind),
    ),
  );
}

Future<List<HeaderCardKind>> _pump(
  WidgetTester tester,
  List<HeaderCard> cards, {
  bool calm = false,
}) async {
  final activated = <HeaderCardKind>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: calm),
        child: Scaffold(body: _Harness(cards: cards, activated: activated)),
      ),
    ),
  );
  return activated;
}

final _deck = find.byKey(const ValueKey('header-deck'));

void main() {
  testWidgets('a tap activates the front card', (tester) async {
    final activated = await _pump(tester, const [_search, _runtime, _agent]);
    await tester.tap(_deck);
    expect(activated, [HeaderCardKind.search]);
  });

  testWidgets('swiping up brings the next card forward', (tester) async {
    final activated = await _pump(tester, const [_search, _runtime, _agent]);
    await tester.drag(_deck, const Offset(0, -30));
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    expect(activated, [HeaderCardKind.runtime]);
  });

  testWidgets('swiping down brings the last card forward', (tester) async {
    final activated = await _pump(tester, const [_search, _runtime, _agent]);
    await tester.drag(_deck, const Offset(0, 30));
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    expect(activated, [HeaderCardKind.agent]);
  });

  testWidgets('one swipe moves one card however far it goes', (tester) async {
    final activated = await _pump(tester, const [_search, _runtime, _agent]);
    await tester.drag(_deck, const Offset(0, -120));
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    expect(activated, [HeaderCardKind.runtime]);
  });

  testWidgets('cards glide instead of jumping', (tester) async {
    await _pump(tester, const [_search, _runtime, _agent]);
    final card = find.byKey(const ValueKey('header-card-search'));
    final before = tester.getRect(card);
    await tester.drag(_deck, const Offset(0, -30));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final mid = tester.getRect(card);
    await tester.pumpAndSettle();
    final after = tester.getRect(card);
    expect(after, isNot(before));
    expect(mid, isNot(before));
    expect(mid, isNot(after));
  });

  testWidgets('reduced motion moves at once', (tester) async {
    await _pump(tester, const [_search, _runtime, _agent], calm: true);
    final card = find.byKey(const ValueKey('header-card-search'));
    await tester.drag(_deck, const Offset(0, -30));
    await tester.pump();
    final first = tester.getRect(card);
    await tester.pumpAndSettle();
    expect(tester.getRect(card), first);
  });

  testWidgets('a long press shows three symbols; a symbol tap activates it', (
    tester,
  ) async {
    final activated = await _pump(tester, const [_project, _search, _runtime, _agent]);
    await tester.longPress(_deck);
    await tester.pumpAndSettle();
    for (final kind in ['project', 'search', 'runtime']) {
      expect(find.byKey(ValueKey('header-symbol-$kind')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('header-symbol-agent')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('header-symbol-runtime')));
    expect(activated, [HeaderCardKind.runtime]);
  });

  testWidgets('a long press on a symbol brings the cards back', (tester) async {
    await _pump(tester, const [_search, _runtime]);
    await tester.longPress(_deck);
    await tester.pumpAndSettle();
    await tester.longPress(find.byKey(const ValueKey('header-symbol-runtime')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('header-symbol-runtime')), findsNothing);
    expect(find.byKey(const ValueKey('header-card-runtime')), findsOneWidget);
  });

  testWidgets('a newly observed subagent card comes to the front', (tester) async {
    final activated = <HeaderCardKind>[];
    Widget app(List<HeaderCard> cards) => MaterialApp(
      theme: DshTheme.light(),
      home: Scaffold(body: _Harness(cards: cards, activated: activated)),
    );
    await tester.pumpWidget(app(const [_search, _runtime]));
    await tester.pumpWidget(app(const [_search, _runtime, _agents]));
    await tester.pumpAndSettle();
    await tester.tap(_deck);
    expect(activated, [HeaderCardKind.subagents]);
  });

  testWidgets('screen readers get next, previous and symbol actions', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, const [_search, _runtime]);
    final data = tester.getSemantics(_deck).getSemanticsData();
    expect(data.label, contains('搜索'));
    final labels = [
      for (final id in data.customSemanticsActionIds ?? const <int>[])
        CustomSemanticsAction.getAction(id)!.label,
    ];
    expect(labels, containsAll(['下一张', '上一张', '切换为符号']));
    handle.dispose();
  });
}
```

注意：若 `tester.getSemantics(_deck)` 取到的是子节点，改为 `find.ancestor(of: _deck, matching: find.byType(Semantics)).first` 对应的节点；以能取到带自定义操作的那个节点为准，断言内容不变。

- [ ] **步骤 2：运行测试验证失败**（`header_deck.dart` 不存在）。

- [ ] **步骤 3：编写实现**

```dart
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';

import '../theme/dsh_theme.dart';
import 'header_cards.dart';

/// The stacked cards beside the title. Swipe vertically to change the front
/// card, tap to open it, long press to fold the deck into symbols (and long
/// press a symbol to unfold it). The deck never changes cards on its own,
/// except that a newly observed subagent card is put in front once.
class HeaderDeck extends StatefulWidget {
  const HeaderDeck({
    super.key,
    required this.cards,
    required this.onActivate,
    required this.symbols,
    required this.onSymbolsChanged,
    this.width = 112,
  });

  final List<HeaderCard> cards;
  final ValueChanged<HeaderCard> onActivate;
  final bool symbols;
  final ValueChanged<bool> onSymbolsChanged;
  final double width;

  @override
  State<HeaderDeck> createState() => _HeaderDeckState();
}

class _HeaderDeckState extends State<HeaderDeck> {
  late List<HeaderCardKind> _order = [for (final c in widget.cards) c.kind];
  double _drag = 0;
  bool _shifted = false;

  @override
  void didUpdateWidget(covariant HeaderDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    final kinds = [for (final c in widget.cards) c.kind];
    final next = [for (final k in _order) if (kinds.contains(k)) k];
    for (final kind in kinds) {
      if (next.contains(kind)) continue;
      if (kind == HeaderCardKind.subagents) {
        next.insert(0, kind);
        continue;
      }
      final later = kinds.sublist(kinds.indexOf(kind) + 1);
      final at = next.indexWhere(later.contains);
      at < 0 ? next.add(kind) : next.insert(at, kind);
    }
    _order = next;
  }

  HeaderCard _card(HeaderCardKind kind) =>
      widget.cards.firstWhere((c) => c.kind == kind);

  void _shift(int direction) {
    if (_order.length < 2) return;
    setState(() {
      if (direction > 0) {
        _order.add(_order.removeAt(0));
      } else {
        _order.insert(0, _order.removeLast());
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final calm = MediaQuery.disableAnimationsOf(context);
    if (_order.isEmpty) return SizedBox(width: widget.width);
    final front = _card(_order.first);
    return Semantics(
      container: true,
      button: true,
      label: '会话卡片：${front.title} ${front.label}',
      onTap: widget.symbols ? null : () => widget.onActivate(front),
      customSemanticsActions: {
        const CustomSemanticsAction(label: '下一张'): () => _shift(1),
        const CustomSemanticsAction(label: '上一张'): () => _shift(-1),
        CustomSemanticsAction(label: widget.symbols ? '切换为卡片' : '切换为符号'):
            () => widget.onSymbolsChanged(!widget.symbols),
      },
      child: SizedBox(
        key: const ValueKey('header-deck'),
        width: widget.width,
        // 48dp: the same touch target height as every other header control.
        height: 48,
        child: AnimatedSwitcher(
          duration: calm ? Duration.zero : const Duration(milliseconds: 220),
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: ScaleTransition(
              scale: Tween(begin: .85, end: 1.0).animate(animation),
              child: child,
            ),
          ),
          child: widget.symbols
              ? _symbols(palette)
              : _deck(
                  palette,
                  calm ? Duration.zero : const Duration(milliseconds: 360),
                ),
        ),
      ),
    );
  }

  Widget _deck(DshPalette palette, Duration duration) => GestureDetector(
    key: const ValueKey('header-deck-cards'),
    behavior: HitTestBehavior.opaque,
    onTap: () => widget.onActivate(_card(_order.first)),
    onLongPress: () => widget.onSymbolsChanged(true),
    // Count movement from touch-down, so a swipe shifts as soon as the
    // framework accepts it as a drag (its touch slop, 18dp, exceeds 14).
    dragStartBehavior: DragStartBehavior.down,
    onVerticalDragStart: (_) {
      _drag = 0;
      _shifted = false;
    },
    onVerticalDragUpdate: (details) {
      if (_shifted) return;
      _drag += details.delta.dy;
      if (_drag.abs() > 14) {
        _shifted = true;
        _shift(_drag < 0 ? 1 : -1);
      }
    },
    child: ExcludeSemantics(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Painted back to front so the front card is on top.
          for (var i = _order.length - 1; i >= 0; i--)
            _layer(palette, _card(_order[i]), i, duration),
        ],
      ),
    ),
  );

  Widget _layer(DshPalette palette, HeaderCard card, int depth, Duration duration) {
    final d = depth.clamp(0, 2);
    return Positioned(
      key: ValueKey('header-layer-${card.kind.name}'),
      right: 0,
      bottom: 10,
      width: widget.width,
      height: 28,
      child: AnimatedSlide(
        duration: duration,
        curve: Curves.easeOutCubic,
        offset: Offset(0, -4 * d / 28),
        child: AnimatedScale(
          duration: duration,
          curve: Curves.easeOutCubic,
          alignment: Alignment.bottomCenter,
          scale: 1 - .06 * d,
          child: AnimatedOpacity(
            duration: duration,
            curve: Curves.easeOutCubic,
            opacity: depth < 3 ? 1 - .3 * depth : 0,
            child: _face(palette, card, showText: depth == 0),
          ),
        ),
      ),
    );
  }

  Widget _face(DshPalette palette, HeaderCard card, {required bool showText}) =>
      Container(
        key: ValueKey('header-card-${card.kind.name}'),
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: BoxDecoration(
          color: palette.paperDeep,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: palette.line, width: .6),
        ),
        child: Row(
          children: [
            Icon(card.icon, size: 15, color: palette.inkSoft),
            const SizedBox(width: 5),
            Expanded(
              child: Opacity(
                opacity: showText ? 1 : 0,
                child: Text(
                  card.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: palette.inkSoft),
                ),
              ),
            ),
          ],
        ),
      );

  Widget _symbols(DshPalette palette) {
    final count = headerSymbolCount(widget.width);
    final kinds = _order.take(count).toList();
    return Row(
      key: const ValueKey('header-deck-symbols'),
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        for (var i = 0; i < kinds.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          Semantics(
            button: true,
            label: _card(kinds[i]).title,
            child: GestureDetector(
              key: ValueKey('header-symbol-${kinds[i].name}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => widget.onActivate(_card(kinds[i])),
              onLongPress: () => widget.onSymbolsChanged(false),
              child: Container(
                width: 32,
                height: 28,
                decoration: BoxDecoration(
                  color: palette.paperDeep,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: palette.line, width: .6),
                ),
                child: Icon(_card(kinds[i]).icon, size: 15, color: palette.inkSoft),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
```

- [ ] **步骤 4：运行测试验证通过**；负对照（逐一做、逐一恢复）：
  - `_layer` 的 `duration` 恒为 `Duration.zero` → 「glide」变红；
  - `calm` 恒为 `false` → 「reduced motion」变红；
  - 去掉 `_shifted` 判断 → 「one swipe moves one card」变红；
  - 切换阈值 14 改为 40 → 「swiping up/down」两条变红；
  - `didUpdateWidget` 中子代理改为 `next.add` → 「subagent card comes to the front」变红。

- [ ] **步骤 5：Commit**

```bash
git add -- flutter_ui/lib/src/ui/header_deck.dart flutter_ui/test/header_deck_test.dart
git commit -m "feat(native-chat): 新增顶栏叠卡组件（竖滑切换、长按符号模式）" -- flutter_ui/lib/src/ui/header_deck.dart flutter_ui/test/header_deck_test.dart
```

### 任务 A3：「更多」列表与卡片详情弹出层

**文件：**
- 创建：`flutter_ui/lib/src/ui/header_popups.dart`
- 测试：`flutter_ui/test/header_popups_test.dart`

- [ ] **步骤 1：编写失败的测试**

```dart
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:dsh_native_chat/src/ui/header_popups.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _project = HeaderCard(kind: HeaderCardKind.project, label: 'dsh-android', icon: Icons.folder_outlined, detail: '/p/dsh-android');
const _search = HeaderCard(kind: HeaderCardKind.search, label: '搜索对话', icon: Icons.search_rounded);
const _agent = HeaderCard(kind: HeaderCardKind.agent, label: '构建', icon: Icons.auto_awesome_outlined, detail: '改代码、跑命令');
const _anchor = Rect.fromLTWH(12, 30, 376, 52);

Future<BuildContext> _host(WidgetTester tester, {bool calm = false}) async {
  late BuildContext captured;
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: calm, size: const Size(400, 800)),
        child: Scaffold(
          body: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    ),
  );
  return captured;
}

void main() {
  testWidgets('the list shows every card and returns the one tapped', (tester) async {
    final context = await _host(tester);
    final result = showHeaderCardList(context, cards: const [_project, _search], anchor: _anchor);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('header-row-project')), findsOneWidget);
    expect(find.byKey(const ValueKey('header-row-search')), findsOneWidget);
    final top = tester.getTopLeft(find.byKey(const ValueKey('header-card-list'))).dy;
    expect(top, closeTo(_anchor.bottom + 6, 1));
    await tester.tap(find.byKey(const ValueKey('header-row-search')));
    await tester.pumpAndSettle();
    expect(await result, _search);
  });

  testWidgets('tapping outside closes the list without a choice', (tester) async {
    final context = await _host(tester);
    final result = showHeaderCardList(context, cards: const [_search], anchor: _anchor);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(200, 700));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('header-card-list')), findsNothing);
    expect(await result, isNull);
  });

  testWidgets('the project detail shows the path and copies it', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    final context = await _host(tester);
    showHeaderCardDetail(context, card: _project, anchor: _anchor);
    await tester.pumpAndSettle();
    final detail = find.byKey(const ValueKey('header-card-detail'));
    expect(find.descendant(of: detail, matching: find.text('/p/dsh-android')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('header-copy-path')));
    await tester.pumpAndSettle();
    expect(copied, ['/p/dsh-android']);
  });

  testWidgets('the preset detail mentions the lock only when locked', (tester) async {
    final context = await _host(tester);
    showHeaderCardDetail(context, card: _agent, anchor: _anchor);
    await tester.pumpAndSettle();
    expect(find.text('改代码、跑命令'), findsOneWidget);
    expect(find.textContaining('不能更换'), findsNothing);
    await tester.tapAt(const Offset(200, 700));
    await tester.pumpAndSettle();
    showHeaderCardDetail(context, card: _agent, anchor: _anchor, presetLocked: true);
    await tester.pumpAndSettle();
    expect(find.textContaining('不能更换'), findsOneWidget);
  });

  testWidgets('reduced motion shows the list settled on the first frame', (tester) async {
    final context = await _host(tester, calm: true);
    showHeaderCardList(context, cards: const [_search], anchor: _anchor);
    await tester.pump();
    await tester.pump();
    final fade = tester.widget<FadeTransition>(
      find.ancestor(of: find.byKey(const ValueKey('header-card-list')), matching: find.byType(FadeTransition)).first,
    );
    expect(fade.opacity.value, 1);
  });
}
```

- [ ] **步骤 2：运行测试验证失败**（文件不存在）。

- [ ] **步骤 3：编写实现**

```dart
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/dsh_theme.dart';
import 'header_cards.dart';

/// A sheet pinned under the header, as wide as it. A route, so an outside tap
/// and the back button close it without the shell having to track it.
Future<T?> _showUnderHeader<T>(
  BuildContext context, {
  required Rect anchor,
  required WidgetBuilder builder,
}) {
  final calm = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: Colors.transparent,
    transitionDuration: calm ? Duration.zero : const Duration(milliseconds: 220),
    pageBuilder: (context, _, _) => Stack(
      children: [
        Positioned(
          left: anchor.left,
          width: anchor.width,
          top: anchor.bottom + 6,
          child: Material(type: MaterialType.transparency, child: builder(context)),
        ),
      ],
    ),
    transitionBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: AnimatedBuilder(
          animation: curved,
          builder: (context, child) => Transform.translate(
            offset: Offset(0, -6 * (1 - curved.value)),
            child: child,
          ),
          child: child,
        ),
      );
    },
  );
}

class _Sheet extends StatelessWidget {
  const _Sheet({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: palette.surfaceRaised,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: palette.line),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

/// Every card as a row; resolves to the card tapped, or null when dismissed.
Future<HeaderCard?> showHeaderCardList(
  BuildContext context, {
  required List<HeaderCard> cards,
  required Rect anchor,
}) => _showUnderHeader<HeaderCard>(
  context,
  anchor: anchor,
  builder: (context) {
    final palette = DshPalette.of(context);
    return _Sheet(
      key: const ValueKey('header-card-list'),
      children: [
        for (final card in cards)
          InkWell(
            key: ValueKey('header-row-${card.kind.name}'),
            borderRadius: BorderRadius.circular(12),
            onTap: () => Navigator.of(context).pop(card),
            child: SizedBox(
              height: 48,
              child: Row(
                children: [
                  const SizedBox(width: 10),
                  Icon(card.icon, size: 18, color: palette.inkSoft),
                  const SizedBox(width: 10),
                  Text(card.title, style: TextStyle(fontSize: 14.5, color: palette.ink)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      card.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: TextStyle(fontSize: 12.5, color: palette.inkFaint),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
              ),
            ),
          ),
      ],
    );
  },
);

/// The detail for cards that have no panel of their own (project, preset).
Future<void> showHeaderCardDetail(
  BuildContext context, {
  required HeaderCard card,
  required Rect anchor,
  bool presetLocked = false,
}) => _showUnderHeader<void>(
  context,
  anchor: anchor,
  builder: (context) {
    final palette = DshPalette.of(context);
    final faint = TextStyle(fontSize: 12.5, color: palette.inkFaint);
    return _Sheet(
      key: const ValueKey('header-card-detail'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
          child: Row(
            children: [
              Icon(card.icon, size: 16, color: palette.inkSoft),
              const SizedBox(width: 6),
              Text(card.title, style: faint),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            card.label,
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: palette.ink),
          ),
        ),
        if (card.detail.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
            child: card.kind == HeaderCardKind.project
                ? SelectableText(
                    card.detail,
                    style: TextStyle(fontSize: 12.5, fontFamily: 'monospace', color: palette.inkSoft),
                  )
                : Text(card.detail, style: TextStyle(fontSize: 13, color: palette.inkSoft)),
          ),
        if (card.kind == HeaderCardKind.agent && presetLocked)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
            child: Text('对话开始后不能更换预设', style: faint),
          ),
        if (card.kind == HeaderCardKind.project)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('header-copy-path'),
              onPressed: () async {
                final messenger = ScaffoldMessenger.maybeOf(context);
                final navigator = Navigator.of(context);
                await Clipboard.setData(ClipboardData(text: card.detail));
                navigator.pop();
                messenger?.showSnackBar(const SnackBar(content: Text('已复制路径')));
              },
              child: const Text('复制路径'),
            ),
          )
        else
          const SizedBox(height: 8),
      ],
    );
  },
);
```

- [ ] **步骤 4：运行测试验证通过**；负对照：`top: anchor.bottom + 6` 改为 `top: 0` → 「list」测试的位置断言变红；`transitionDuration` 恒为 220ms → 「reduced motion」变红；锁定提示条件去掉 `presetLocked` → 「lock only when locked」变红；逐一恢复。

- [ ] **步骤 5：Commit**

```bash
git add -- flutter_ui/lib/src/ui/header_popups.dart flutter_ui/test/header_popups_test.dart
git commit -m "feat(native-chat): 新增顶栏卡片列表与详情弹出层" -- flutter_ui/lib/src/ui/header_popups.dart flutter_ui/test/header_popups_test.dart
```

### 任务 A4：符号模式偏好持久化

**文件：**
- 修改：`app/src/main/java/app/dsh/mobile/NativeChatActivity.kt`（`readAppearance` 的返回表；`writeSessionSidebar` 分支之后新增分支）
- 修改：`flutter_ui/lib/src/bridge/host_bridge.dart`（`writeSessionSidebar` 之后）
- 修改：`flutter_ui/lib/main.dart`（状态字段约 127–129 行旁；`_applyInitialAppearance`、`_readAppearance`；`_setSessionSidebar` 之后；`SessionSidebarScope` 外层）
- 测试：`flutter_ui/test/header_symbols_persistence_test.dart`

- [ ] **步骤 1：编写失败的测试**

```dart
import 'dart:io';

import 'package:dsh_native_chat/main.dart';
import 'package:dsh_native_chat/src/ui/header_cards.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

void _mock(Future<Object?> Function(MethodCall call) handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, handler);
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null),
  );
}

HeaderCardsScope _scope(WidgetTester tester) =>
    tester.widget<HeaderCardsScope>(find.byType(HeaderCardsScope));

void main() {
  testWidgets('the symbol choice is stored and survives a fresh app', (tester) async {
    final values = <String, Object?>{'mode': 'light', 'mood': 'mist', 'headerSymbols': true};
    final writes = <Object?>[];
    _mock((call) async {
      if (call.method == 'readAppearance') return Map<String, Object?>.of(values);
      if (call.method == 'writeHeaderSymbols') {
        final symbols = (call.arguments as Map)['symbols'];
        writes.add(symbols);
        values['headerSymbols'] = symbols;
        return true;
      }
      return null;
    });
    await tester.pumpWidget(const DshApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_scope(tester).symbols, isTrue);
    _scope(tester).onChanged(false);
    await tester.pump();
    expect(writes, [false]);
    expect(_scope(tester).symbols, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const DshApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_scope(tester).symbols, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a failed write restores what the host kept', (tester) async {
    _mock((call) async {
      if (call.method == 'readAppearance') return {'headerSymbols': false};
      if (call.method == 'writeHeaderSymbols') return false;
      return null;
    });
    await tester.pumpWidget(const DshApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    _scope(tester).onChanged(true);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_scope(tester).symbols, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // Source contract only: real SharedPreferences execution needs Android validation.
  test('the host reads and commits the symbol choice', () {
    final source = File('../app/src/main/java/app/dsh/mobile/NativeChatActivity.kt').readAsStringSync();
    final read = source.substring(source.indexOf('"readAppearance" ->'), source.indexOf('"writeSessionSidebar" ->'));
    expect(read, contains('"headerSymbols" to prefs.getBoolean("headerSymbols", false)'));
    final start = source.indexOf('"writeHeaderSymbols" ->');
    expect(start, greaterThanOrEqualTo(0));
    final write = source.substring(start, source.indexOf('}\n                    }', start));
    expect(write, contains('putBoolean("headerSymbols", symbols).commit()'));
    expect(write, contains('prefs.getBoolean("headerSymbols", !symbols) == symbols'));
  });
}
```

说明：源码中 `"readAppearance" ->` 分支紧接着就是 `"writeSessionSidebar" ->` 分支（已核对，约 423 与 442 行），所以前者到后者之间即 `readAppearance` 分支全文。

- [ ] **步骤 2：运行测试验证失败**（`HeaderCardsScope` 不在应用树中；源码中无 `headerSymbols`）。

- [ ] **步骤 3：实现**

Kotlin，`readAppearance` 返回表中 `"sessionSidebarOpen"` 一行之后加：

```kotlin
                            "headerSymbols" to prefs.getBoolean("headerSymbols", false),
```

`writeSessionSidebar` 分支之后新增：

```kotlin
                    "writeHeaderSymbols" -> {
                        val symbols = call.argument<Boolean>("symbols")
                        if (symbols == null) {
                            result.success(false)
                        } else {
                            val prefs = getSharedPreferences("native_chat_ui", MODE_PRIVATE)
                            val committed = prefs.edit().putBoolean("headerSymbols", symbols).commit()
                            result.success(committed && prefs.getBoolean("headerSymbols", !symbols) == symbols)
                        }
                    }
```

`host_bridge.dart`，`writeSessionSidebar` 之后：

```dart
  static Future<bool> writeHeaderSymbols(bool symbols) =>
      _open('writeHeaderSymbols', {'symbols': symbols});
```

`main.dart`：

```dart
  bool _headerSymbols = false;
  bool _headerSymbolsChanged = false;
  int _headerSymbolsWriteEpoch = 0;
```

`_applyInitialAppearance` 末尾：

```dart
    final symbols = _boolFromWire(saved['headerSymbols']);
    if (symbols != null) _headerSymbols = symbols;
```

`_readAppearance` 的 `setState` 内、侧栏判断之后：

```dart
      if (!_headerSymbolsChanged && saved.containsKey('headerSymbols')) {
        final symbols = _boolFromWire(saved['headerSymbols']);
        if (symbols != null) _headerSymbols = symbols;
      }
```

`_setSessionSidebar` 之后（与其结构一致）：

```dart
  Future<void> _setHeaderSymbols(bool symbols) async {
    if (_headerSymbols == symbols) return;
    final previous = _headerSymbols;
    final epoch = ++_headerSymbolsWriteEpoch;
    _headerSymbolsChanged = true;
    setState(() => _headerSymbols = symbols);
    final saved = await HostBridge.writeHeaderSymbols(symbols);
    if (saved || !mounted || epoch != _headerSymbolsWriteEpoch) return;
    final persisted = await HostBridge.readAppearance();
    if (!mounted || epoch != _headerSymbolsWriteEpoch) return;
    setState(
      () => _headerSymbols = _boolFromWire(persisted?['headerSymbols']) ?? previous,
    );
    final context = _navigatorKey.currentContext;
    if (context != null && context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('顶栏显示方式未能保存，已恢复原设置。')),
      );
    }
  }
```

把 `SessionSidebarScope(...)` 包进：

```dart
                    child: HeaderCardsScope(
                      symbols: _headerSymbols,
                      onChanged: (symbols) => unawaited(_setHeaderSymbols(symbols)),
                      child: SessionSidebarScope(
                        // 原有参数不变
                      ),
                    ),
```

并在 `main.dart` 顶部加 `import 'src/ui/header_cards.dart';`。

- [ ] **步骤 4：运行测试验证通过**；负对照：去掉 `_readAppearance`/`_applyInitialAppearance` 中的读取 → 第一个测试变红；去掉回滚中的 `setState` → 第二个测试变红；Kotlin 中 `commit()` 改 `apply()` → 源码契约变红；逐一恢复。Kotlin 改动另跑一次 Android 编译：`:app:testDebugUnitTest --tests app.dsh.mobile.engine.DataExportPreferencesTest`（借它编译 `NativeChatActivity.kt`，预期 BUILD SUCCESSFUL）。

- [ ] **步骤 5：全量测试**（`main.dart` 改动面广），然后 Commit

```bash
git add -- app/src/main/java/app/dsh/mobile/NativeChatActivity.kt flutter_ui/lib/src/bridge/host_bridge.dart flutter_ui/lib/main.dart flutter_ui/test/header_symbols_persistence_test.dart
git commit -m "feat(native-chat): 顶栏符号模式偏好由宿主保存" -- app/src/main/java/app/dsh/mobile/NativeChatActivity.kt flutter_ui/lib/src/bridge/host_bridge.dart flutter_ui/lib/main.dart flutter_ui/test/header_symbols_persistence_test.dart
```

注意：`NativeChatActivity.kt` 与 `main.dart` 目前已有未提交改动（配色白名单修复、跟随壁纸色）。本任务提交前先确认那些改动已按其各自的提交单独提交；否则用 `git diff` 核对，避免把无关改动带进本提交。

### 任务 A5：顶栏接入叠卡

**文件：**
- 修改：`flutter_ui/lib/src/ui/chat_shell.dart`（`_TopBar` 约 1251–1466 行；`_TopBar(` 调用处约 1086 行；`_ChatShellState` 新增字段与方法）
- 创建：`flutter_ui/test/top_header_test.dart`
- 创建：`flutter_ui/test/header_test_helpers.dart`

- [ ] **步骤 1：编写辅助函数与失败的测试**

`test/header_test_helpers.dart`：

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Opens one header card the way a person reaches any card: through "more".
Future<void> openHeaderCard(WidgetTester tester, String kind) async {
  await tester.tap(find.byKey(const ValueKey('header-more')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.byKey(ValueKey('header-row-$kind')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}
```

`test/top_header_test.dart`：

```dart
import 'package:dsh_native_chat/src/model/engine_workspace.dart';
import 'package:dsh_native_chat/src/state/chat_controller.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/transport/fixture_transport.dart';
import 'package:dsh_native_chat/src/ui/chat_shell.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'header_test_helpers.dart';

Future<ChatController> _pump(WidgetTester tester, {List<EngineWorkspace> workspaces = const []}) async {
  final controller = ChatController(FixtureTransport());
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: DshTheme.light(),
      home: ChatShell(
        controller: controller,
        currentSessionId: 's1',
        workspaceOptions: workspaces,
      ),
    ),
  );
  await tester.pump();
  return controller;
}

void main() {
  testWidgets('the bar is menu, title, deck and more', (tester) async {
    await _pump(tester);
    final header = find.byKey(const ValueKey('floating-header'));
    for (final key in ['session-menu', 'conversation-title', 'header-deck', 'header-more']) {
      expect(find.descendant(of: header, matching: find.byKey(ValueKey(key))), findsOneWidget, reason: key);
    }
    for (final key in [
      'conversation-search-open',
      'runtime-selector',
      'subagent-selector',
      'conversation-status-line',
      'conversation-status-dot',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: '$key is retired');
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the search card opens the transcript search', (tester) async {
    await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('header-deck')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('conversation-search-input')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the runtime card opens the runtime panel', (tester) async {
    await _pump(tester);
    await openHeaderCard(tester, 'runtime');
    expect(find.byKey(const ValueKey('runtime-web-fallback')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a project conversation leads with its project', (tester) async {
    await _pump(
      tester,
      workspaces: const [
        EngineWorkspace(id: 'w', title: 'dsh-android', path: '/p/dsh-android', sessionIds: ['s1']),
      ],
    );
    await tester.tap(find.byKey(const ValueKey('header-deck')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final detail = find.byKey(const ValueKey('header-card-detail'));
    expect(find.descendant(of: detail, matching: find.text('/p/dsh-android')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('without a host the symbol choice still works for this run', (tester) async {
    await _pump(tester);
    await tester.longPress(find.byKey(const ValueKey('header-deck')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('header-symbol-search')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
```

执行前核对 `FixtureTransport` 的导入路径（`grep -rn "class FixtureTransport" lib/`），以及 `runtime-web-fallback` 在 `FixtureTransport` 下是否出现（`chat_screen_test.dart:265-267` 的既有用法即为此场景）。

- [ ] **步骤 2：运行验证失败**。

- [ ] **步骤 3：实现**

1. `_ChatShellState` 新增：

```dart
  bool _localHeaderSymbols = false;

  List<HeaderCard> _headerCards() {
    final session = widget.sessions
        .where((s) => s.id == widget.currentSessionId)
        .firstOrNull;
    return buildHeaderCards(
      sessionId: widget.currentSessionId,
      workspaces: widget.workspaceOptions,
      host: widget.hostInfo ?? HostInfo.preview,
      presets: widget.agentPresets,
      presetId: session?.agentPresetId ?? widget.selectedAgentPresetId,
      subagents: collectSubagents(widget.controller).length,
    );
  }

  void _activateHeaderCard(HeaderCard card, Rect anchor) {
    switch (card.kind) {
      case HeaderCardKind.search:
        _searchRequest.open();
      case HeaderCardKind.runtime:
        unawaited(
          _openRuntimePanel().then((report) {
            if (!report.ok && mounted) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                SnackBar(content: Text(report.message)),
              );
            }
          }),
        );
      case HeaderCardKind.subagents:
        unawaited(showSubagentPanel(context, controller: widget.controller));
      case HeaderCardKind.project || HeaderCardKind.agent:
        unawaited(
          showHeaderCardDetail(
            context,
            card: card,
            anchor: anchor,
            presetLocked: widget.agentPresetLocked,
          ),
        );
    }
  }
```

   `_openRuntimePanel()`（`chat_shell.dart` 约 954 行）返回 `ChatActionReport`，失败时自身不提示，所以这里对 `ok == false` 显示其 `message`。

2. `_TopBar(` 调用处改为：

```dart
                      _TopBar(
                        controller: widget.controller,
                        title: title,
                        onToggleSidebar: wide ? toggleSidebar : null,
                        sidebarOpen: showSidebar,
                        cards: _headerCards(),
                        symbols: HeaderCardsScope.maybeOf(context)?.symbols ?? _localHeaderSymbols,
                        onSymbolsChanged: (symbols) {
                          final scope = HeaderCardsScope.maybeOf(context);
                          if (scope != null) {
                            scope.onChanged(symbols);
                          } else {
                            setState(() => _localHeaderSymbols = symbols);
                          }
                        },
                        onCard: _activateHeaderCard,
                      ),
```

3. `_TopBar` 的字段改为：`controller`、`title`、`onToggleSidebar`、`sidebarOpen`、`cards`、`symbols`、`onSymbolsChanged`、`onCard`（`void Function(HeaderCard card, Rect anchor)`）；删除 `hostInfo`、`onOpenWebFallback`、`onSearch`。`build` 中 `GlassPanel(key: floating-header)` 内的 `Row` 改为：

```dart
              child: Builder(
                builder: (panelContext) {
                  Rect anchor() {
                    final box = panelContext.findRenderObject()! as RenderBox;
                    return box.localToGlobal(Offset.zero) & box.size;
                  }
                  return Row(
                    children: [
                      <原 session-menu IconButton，不变>,
                      const SizedBox(width: 2),
                      Expanded(
                        child: OverflowTitle(
                          key: const ValueKey('conversation-title'),
                          text: title,
                          style: <原标题样式，不变>,
                        ),
                      ),
                      HeaderDeck(
                        cards: cards,
                        symbols: symbols,
                        onSymbolsChanged: onSymbolsChanged,
                        onActivate: (card) => onCard(card, anchor()),
                      ),
                      IconButton(
                        key: const ValueKey('header-more'),
                        tooltip: '全部卡片',
                        onPressed: () async {
                          final picked = await showHeaderCardList(
                            context,
                            cards: cards,
                            anchor: anchor(),
                          );
                          if (picked != null) onCard(picked, anchor());
                        },
                        icon: Icon(Icons.more_vert_rounded, size: 21, color: actionColor),
                      ),
                    ],
                  );
                },
              ),
```

   删除 `statusStyle`、`statusText`、`hasAgents`、状态行 `LayoutBuilder`、搜索/子代理/运行环境三个按钮；删除不再使用的 `_StatusDot` 类与 `_statusLabel`（先 `grep -n "_StatusDot\|_statusLabel" lib/src/ui/chat_shell.dart` 确认无其他引用）。`fixture` 演示标记原在状态行，改为：`transport.isFixture` 时标题后缀 ` · 演示`（`title + (fixture ? ' · 演示' : '')`），并 `grep -rn "演示" test/` 核对既有断言。
4. 新增导入：`header_cards.dart`、`header_deck.dart`、`header_popups.dart`；`dart:async` 已有则不重复。

- [ ] **步骤 4：运行 `top_header_test.dart` 验证通过**；负对照：搜索卡分派改为空操作 → 「search card」变红；`workspaceOptions` 不传入 `buildHeaderCards`（传 `const []`）→ 「project」变红；恢复。此时既有测试会因退役键失败，进入任务 A6，**A5 与 A6 合并为一次提交**。

### 任务 A6：迁移依赖退役键的既有测试

**文件（逐个处理，断言意图不变，只改到达路径）：**

| 文件:行 | 原写法 | 改为 | 理由 |
|---|---|---|---|
| `chat_screen_test.dart:265` | 点 `runtime-selector` | `await openHeaderCard(tester, 'runtime')` | 运行环境入口改为卡片 |
| `theme_modes_test.dart:71` | 同上 | 同上 | 同上 |
| `floating_runtime_test.dart:41,179,225` | 点 `runtime-selector` | `openHeaderCard(tester, 'runtime')` | 同上 |
| `floating_runtime_test.dart:94,102,157-158` | `runtime-selector` 在 `floating-header` 内 | `header-deck` 在 `floating-header` 内 | 入口位置的断言改由叠卡承担 |
| `floating_runtime_test.dart:98,166` | `subagent-selector` 存在/不存在 | `header-card-subagents` 存在/不存在 | 子代理入口改为卡片 |
| `dock_integration_test.dart:167` | 同上 | 同上 | 同上 |
| `top_bar_entry_test.dart:97,110,115,120` | 同上 | 同上 | 同上 |
| `top_bar_entry_test.dart:172` | 点 `subagent-selector` | `openHeaderCard(tester, 'subagents')` | 同上 |
| `conversation_search_test.dart:32,540,659` | 点 `conversation-search-open` | `openHeaderCard(tester, 'search')` | 搜索入口改为卡片 |
| `conversation_search_test.dart:138` | 取 `conversation-search-open` 做后续断言 | 先读该测试意图（尺寸/位置/提示文字），改为对 `header-card-search` 做同一断言；若断言的是按钮专有属性（如 tooltip），在提交说明中写明该属性随按钮一同退役 | 同上 |
| `native_ui_polish_test.dart:271-286` | 搜索按钮在顶栏内；状态行含运行环境名与状态圆点 | 搜索卡 `header-card-search` 在顶栏内；运行环境名出现在 `header-card-runtime` 内；删除状态圆点断言 | 用户要求去掉状态圆点与状态行；连接异常由既有连接提示条表达（其测试不变） |
| `mobile_geometry_test.dart:48` | `web-fallback` 在视口内 | `header-deck` 在视口内 | 网页回退入口在运行环境面板内，顶栏上的可达性由叠卡承担 |

- [ ] **步骤 1**：逐文件改写，每个文件改完单独运行该文件测试并通过。
- [ ] **步骤 2**：`grep -rn "conversation-search-open\|runtime-selector\|subagent-selector\|'web-fallback'\|conversation-status" test/` 结果为空。
- [ ] **步骤 3**：全量测试与 `analyze` 通过。
- [ ] **步骤 4**：渲染自查：用 `flutter_ui/test_probe/shots_probe_test.dart`（`SHOT_PREFIX=header`）出浅色/深色、360/392 宽四张图，确认标题未被挤到不可读、叠卡露边可见；渲染图不等于真机截图，报告中注明。
- [ ] **步骤 5：Commit**（提交说明逐条列出上表中调整过的断言及理由）

```bash
git add -- flutter_ui/lib/src/ui/chat_shell.dart flutter_ui/test/top_header_test.dart flutter_ui/test/header_test_helpers.dart <上表中改过的测试文件>
git commit -F <说明文件> -- <同一批路径>
```

### 任务 A7：模拟器演示与真机核对

- [ ] 按此前流程编 x86_64 演示包到模拟器 `dshtimeline`，录屏：竖滑切换、点按搜索卡、更多列表、项目详情、长按切符号再切回；抽帧自查。
- [ ] 真机（经用户同意后安装）重点核对：在叠卡上向下滑是否误拉出系统通知栏；长按时长是否顺手。若误触通知栏，改为只在叠卡下半区响应下滑，或把下滑判定阈值提高，并补测试。

---

### A 部分第二版：可自定义卡片（用户调整后，取代 A1–A3、A5 中的项目与 Agent 预设卡）

用户确认：项目与 Agent 预设在对话中途不能更换，去掉这两张卡与详情弹出层；默认卡片为搜索、运行环境、新对话；其余入口（会话列表、设置、网页版、模型、权限、15 个设置页面、用户自建提示词卡）可在「更多 → 编辑卡片」中添加、移除、排序；子代理卡仍自动出现；符号模式支持横向滑动，符号切换为「缩成点 → 溶解 → 新点 → 展开」动效。规格见 `docs/superpowers/specs/2026-12-06-header-card-deck-design.md` 第二版。

| 任务 | 文件 | 测试（均做负对照） |
|---|---|---|
| A8 卡片目录与布局模型：`HeaderLayout`（解析、校验、编码、默认值）、`HeaderPrompt`、`headerCardCatalog`、`buildHeaderCards` | `lib/src/ui/header_cards.dart` | `test/header_cards_test.dart`：默认卡片、无回调时不提供新对话与网页版、目录含 15 个设置页与提示词卡、按保存顺序排列、无可用卡时回退默认、解析丢弃重复、未知、越界项 |
| A9 叠卡按 id 排序；编辑后保持最前一张；符号模式横向滑动；`_SymbolSlot` 点状切换动效（相邻位置延迟 60ms） | `lib/src/ui/header_deck.dart` | `test/header_deck_test.dart`：横向滑动前后各移一位、卡片模式横滑无效、动效中途缩小并出现圆点、结束时比例为 1 且无圆点、减少动画立即切换、编辑后保持最前一张 |
| A10 「更多」列表末行「编辑卡片」；编辑页（拖动排序、移除但保留至少一张、按组添加、提示词卡新建、修改、删除） | `lib/src/ui/header_popups.dart` | `test/header_popups_test.dart` |
| A11 布局持久化：`readAppearance` 带出 `headerCards`，新增 `writeHeaderCards`（上限 64 KB，`commit()` 后回读核对），失败回滚 | `NativeChatActivity.kt`、`host_bridge.dart`、`main.dart` | `test/header_symbols_persistence_test.dart`（含源码契约） |
| A12 外壳接入：各卡分派到既有入口；会话列表卡与菜单按钮行为一致；提示词卡追加到输入框不发送 | `lib/src/ui/chat_shell.dart` | `test/top_header_test.dart` |

## B 部分：会话列表显示

### 任务 B1：会话时间纯函数

**文件：**
- 创建：`flutter_ui/lib/src/ui/session_time.dart`
- 测试：`flutter_ui/test/session_time_test.dart`

- [ ] **步骤 1：编写失败的测试**

```dart
import 'package:dsh_native_chat/src/ui/session_time.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime(2026, 12, 6, 15, 0);

void main() {
  test('seconds and milliseconds are both understood', () {
    final at = DateTime(2026, 12, 6, 14, 57);
    expect(sessionInstant(at.millisecondsSinceEpoch), at);
    expect(sessionInstant(at.millisecondsSinceEpoch ~/ 1000), at);
    expect(sessionInstant(0), isNull);
  });

  test('labels read like a person would say them', () {
    String label(DateTime at) => sessionTimeLabel(at.millisecondsSinceEpoch, _now)!;
    expect(label(_now.subtract(const Duration(seconds: 20))), '刚刚');
    expect(label(_now.subtract(const Duration(minutes: 3))), '3 分钟前');
    expect(label(_now.subtract(const Duration(hours: 2))), '2 小时前');
    expect(label(DateTime(2026, 12, 5, 23, 10)), '昨天');
    expect(label(DateTime(2026, 12, 2, 9)), '周三');
    expect(label(DateTime(2026, 11, 20, 9)), '11月20日');
    expect(label(DateTime(2025, 11, 20, 9)), '2025/11/20');
    expect(sessionTimeLabel(0, _now), isNull);
  });

  test('a clock running ahead never says the future', () {
    expect(
      sessionTimeLabel(_now.add(const Duration(minutes: 5)).millisecondsSinceEpoch, _now),
      '刚刚',
    );
  });

  test('ages group by calendar day', () {
    SessionAge age(DateTime at) => sessionAge(at.millisecondsSinceEpoch, _now);
    expect(age(DateTime(2026, 12, 6, 0, 1)), SessionAge.today);
    expect(age(DateTime(2026, 12, 5, 23, 59)), SessionAge.yesterday);
    expect(age(DateTime(2026, 11, 30)), SessionAge.week);
    expect(age(DateTime(2026, 11, 29)), SessionAge.older);
    expect(sessionAge(0, _now), SessionAge.older);
    expect(SessionAge.today.label, '今天');
  });
}
```

- [ ] **步骤 2：运行验证失败**。

- [ ] **步骤 3：实现**

```dart
/// Host times arrive as epoch numbers whose unit is not declared: values past
/// 1e12 are milliseconds, smaller positive values seconds, the rest unknown.
DateTime? sessionInstant(num updatedAt) {
  if (updatedAt <= 0) return null;
  final ms = updatedAt > 1e12 ? updatedAt.toInt() : (updatedAt * 1000).toInt();
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);

const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

String? sessionTimeLabel(num updatedAt, DateTime now) {
  final at = sessionInstant(updatedAt);
  if (at == null) return null;
  final gap = now.difference(at);
  if (gap.inMinutes < 1) return '刚刚';
  final days = _day(now).difference(_day(at)).inDays;
  if (days == 0) {
    return gap.inHours < 1 ? '${gap.inMinutes} 分钟前' : '${gap.inHours} 小时前';
  }
  if (days == 1) return '昨天';
  if (days < 7) return _weekdays[at.weekday - 1];
  if (at.year == now.year) return '${at.month}月${at.day}日';
  return '${at.year}/${at.month}/${at.day}';
}

enum SessionAge {
  today('今天'),
  yesterday('昨天'),
  week('近 7 天'),
  older('更早');

  const SessionAge(this.label);
  final String label;
}

SessionAge sessionAge(num updatedAt, DateTime now) {
  final at = sessionInstant(updatedAt);
  if (at == null) return SessionAge.older;
  final days = _day(now).difference(_day(at)).inDays;
  if (days <= 0) return SessionAge.today;
  if (days == 1) return SessionAge.yesterday;
  if (days < 7) return SessionAge.week;
  return SessionAge.older;
}
```

注：「刚刚」分支先于未来时间判断，`gap` 为负时 `inMinutes < 1` 成立，满足「不说未来」。

- [ ] **步骤 4：运行验证通过**；负对照：去掉 `> 1e12` 分支（一律按秒），确认第一个测试变红；恢复。

- [ ] **步骤 5：Commit**

```bash
git add -- flutter_ui/lib/src/ui/session_time.dart flutter_ui/test/session_time_test.dart
git commit -m "feat(native-chat): 会话相对时间与日期分段" -- flutter_ui/lib/src/ui/session_time.dart flutter_ui/test/session_time_test.dart
```

### 任务 B2：会话行显示时间与运行状态

**文件：**
- 修改：`flutter_ui/lib/src/ui/session_drawer.dart`（会话行约 560–651 行；`SessionDrawer` 构造参数）
- 测试：`flutter_ui/test/session_list_display_test.dart`

- [ ] **步骤 1：编写失败的测试**（搭建方式参照现有抽屉测试：`grep -ln "SessionDrawer(" test/*.dart` 找到后复制其 `pumpWidget` 外壳）

```dart
  testWidgets('each row shows when it last moved', (tester) async {
    final now = DateTime(2026, 12, 6, 15);
    await _pumpDrawer(tester, now: now, sessions: [
      EngineSession(id: 's1', title: '构建流程', updatedAt: now.subtract(const Duration(minutes: 3)).millisecondsSinceEpoch),
      EngineSession(id: 's2', title: '旧会话', updatedAt: 0),
    ]);
    expect(find.descendant(of: find.byKey(const ValueKey('session-row-s1')), matching: find.text('3 分钟前')), findsOneWidget);
    expect(find.byKey(const ValueKey('session-time-s2')), findsNothing);
  });

  testWidgets('a running row breathes and says so', (tester) async {
    final now = DateTime(2026, 12, 6, 15);
    await _pumpDrawer(tester, now: now, sessions: [
      EngineSession(id: 's1', title: '构建流程', updatedAt: now.millisecondsSinceEpoch, running: true),
    ]);
    final row = find.byKey(const ValueKey('session-row-s1'));
    expect(find.descendant(of: row, matching: find.text('运行中')), findsOneWidget);
    final dot = find.byKey(const ValueKey('session-running-s1'));
    final a = tester.widget<FadeTransition>(find.descendant(of: dot, matching: find.byType(FadeTransition))).opacity.value;
    await tester.pump(const Duration(milliseconds: 500));
    final b = tester.widget<FadeTransition>(find.descendant(of: dot, matching: find.byType(FadeTransition))).opacity.value;
    expect(a, isNot(b), reason: 'the dot pulses while running');
  });
```

`_pumpDrawer(tester, {required DateTime now, required List<EngineSession> sessions})` 在本测试文件内定义，向 `SessionDrawer` 传入 `sessions` 与新参数 `now: () => now`。

- [ ] **步骤 2：运行验证失败**。

- [ ] **步骤 3：实现**

- `SessionDrawer` 新增参数 `final DateTime Function() now;`（默认 `DateTime.now`，同 `MessageList.now` 的做法），向下传到 `_SessionList`。
- 行内容由单行改为两行：第一行 `Row([运行点?, Expanded(OverflowTitle), 时间])`，时间为 `Text(label, key: ValueKey('session-time-' + row.id), style: 11.5 / inkFaint)`，`label` 为 `sessionTimeLabel(row.updatedAt, now())`，为空时不放。运行中时第二行显示 `Text('运行中', style: 11.5 / palette.ice)`。
- 运行点改为新私有部件 `_BreathingDot`：`AnimationController(duration: 1200ms)..repeat(reverse: true)`，`FadeTransition(opacity: Tween(.35, 1))`；减少动画时不启动控制器、透明度为 1。键 `session-running-<id>`。

- [ ] **步骤 4：运行验证通过**；负对照：`_BreathingDot` 不调用 `repeat`，确认第二个测试变红；恢复。

- [ ] **步骤 5：运行全部抽屉相关测试**：`/e/tools/flutter/bin/flutter.bat test $(grep -ln "SessionDrawer\|session-row-" test/*.dart | tr '\n' ' ')`。行高变化若使既有测试中的点击位置偏移，修测试搭建（例如 `ensureVisible`）而非放宽断言。

- [ ] **步骤 6：Commit**

```bash
git add -- flutter_ui/lib/src/ui/session_drawer.dart flutter_ui/test/session_list_display_test.dart
git commit -m "feat(native-chat): 会话行显示相对时间与运行状态" -- flutter_ui/lib/src/ui/session_drawer.dart flutter_ui/test/session_list_display_test.dart
```

### 任务 B3：未分组会话按日期分段

**文件：** 修改 `session_drawer.dart`（`entries` 组装处约 433–457 行与 `itemBuilder` 约 465 行）；测试追加到 `session_list_display_test.dart`。

- [ ] **步骤 1：追加失败的测试**

```dart
  testWidgets('ungrouped sessions are split by day', (tester) async {
    final now = DateTime(2026, 12, 6, 15);
    int at(DateTime t) => t.millisecondsSinceEpoch;
    await _pumpDrawer(tester, now: now, sessions: [
      EngineSession(id: 'a', title: '今天的', updatedAt: at(DateTime(2026, 12, 6, 9))),
      EngineSession(id: 'b', title: '昨天的', updatedAt: at(DateTime(2026, 12, 5, 9))),
      EngineSession(id: 'c', title: '上周的', updatedAt: at(DateTime(2026, 11, 2, 9))),
    ]);
    for (final age in ['today', 'yesterday', 'older']) {
      expect(find.byKey(ValueKey('session-age-$age')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('session-age-week')), findsNothing, reason: 'empty sections are not drawn');
    double y(String k) => tester.getTopLeft(find.byKey(ValueKey(k))).dy;
    expect(y('session-age-today') < y('session-row-a'), isTrue);
    expect(y('session-row-a') < y('session-age-yesterday'), isTrue);
    expect(y('session-age-yesterday') < y('session-row-b'), isTrue);
  });
```

- [ ] **步骤 2：运行验证失败**。

- [ ] **步骤 3：实现**：`entries` 的记录类型增加 `SessionAge? age` 字段（分段标题行：`workspace == null && session == null && age != null`）。未分组列表（无工作区时的全部会话，或有工作区时「未分组」之后的会话）在追加前按 `sessionAge(row.updatedAt, now())` 依次插入分段标题；会话本已按 `updatedAt` 降序，分段自然有序。`itemBuilder` 中分段标题渲染为 `Padding(EdgeInsets.fromLTRB(10, 14, 10, 4), Text(age.label, key: ValueKey('session-age-${age.name}'), style: 11.5 / inkFaint / w600))`。工作区分组内部不分段（分组已经是一层结构，再分段会过碎）。

- [ ] **步骤 4：运行验证通过**；负对照：跳过插入分段标题，确认测试变红；恢复。

- [ ] **步骤 5：Commit**（同上格式，提交信息「feat(native-chat): 未分组会话按日期分段」）。

### 任务 B4：当前会话强调条与打开时逐行入场

**文件：** 修改 `row_entrance.dart`、`session_drawer.dart`；测试追加到 `session_list_display_test.dart` 与 `row_entrance_test.dart`。

- [ ] **步骤 1：追加失败的测试**

`row_entrance_test.dart`：

```dart
  testWidgets('a delayed entrance waits before rising', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: RowEntrance(animate: true, delay: const Duration(milliseconds: 100), child: const Text('x')),
    ));
    final fade = find.byType(FadeTransition);
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.widget<FadeTransition>(fade).opacity.value, 0);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
  });
```

`session_list_display_test.dart`：

```dart
  testWidgets('the open session carries an accent bar', (tester) async {
    final now = DateTime(2026, 12, 6, 15);
    await _pumpDrawer(tester, now: now, currentSessionId: 's2', sessions: [
      EngineSession(id: 's1', title: '甲', updatedAt: now.millisecondsSinceEpoch),
      EngineSession(id: 's2', title: '乙', updatedAt: now.millisecondsSinceEpoch),
    ]);
    expect(find.byKey(const ValueKey('session-current-bar-s2')), findsOneWidget);
    expect(find.byKey(const ValueKey('session-current-bar-s1')), findsNothing);
  });

  testWidgets('rows rise in one after another when the drawer opens', (tester) async {
    final now = DateTime(2026, 12, 6, 15);
    await _pumpDrawer(tester, now: now, settle: false, sessions: [
      for (var i = 0; i < 4; i++)
        EngineSession(id: 's$i', title: '会话 $i', updatedAt: now.millisecondsSinceEpoch - i),
    ]);
    await tester.pump(const Duration(milliseconds: 60));
    double op(String id) => tester.widget<FadeTransition>(find.descendant(
        of: find.byKey(ValueKey('entrance-session-$id')), matching: find.byType(FadeTransition)).first).opacity.value;
    expect(op('s0'), greaterThan(op('s3')));
    await tester.pumpAndSettle();
    expect(op('s3'), 1);
  });
```

- [ ] **步骤 2：运行验证失败**。

- [ ] **步骤 3：实现**

- `RowEntrance` 新增 `final Duration delay;`（默认 `Duration.zero`）。`didChangeDependencies` 中启动动画处改为：`delay == Duration.zero ? _controller.forward() : Future.delayed(delay, () { if (mounted) _controller.forward(); });`，减少动画时仍直接置 1。为避免测试中悬空计时器，改用 `Timer` 字段并在 `dispose` 中取消。
- 抽屉中每个会话行外包 `RowEntrance(key: ValueKey('entrance-session-' + row.id), animate: _firstBuild, delay: Duration(milliseconds: 24 * index.clamp(0, 8)))`；`_firstBuild` 在 `_SessionListState` 首帧后置为假，之后的列表刷新（新会话、重命名）不再整体重播。
- 当前会话行左侧加 3×18 的圆角条 `palette.sendBlue`，键 `session-current-bar-<id>`；用 `AnimatedOpacity` 出现（切换会话时旧条淡出、新条淡入）。

- [ ] **步骤 4：运行验证通过**；负对照：`delay` 被忽略（直接 `forward`），确认「delayed entrance」与「one after another」变红；恢复。

- [ ] **步骤 5：Commit**（「feat(native-chat): 当前会话强调条与抽屉逐行入场」）。

### 任务 B5：B 部分全量验证

- [ ] 全量测试与 `analyze` 通过；渲染抽屉浅色/深色各一张自查。

### 任务 B6：真机核对时间单位

- [ ] 经用户同意后在真机打开抽屉，确认相对时间与 Host 实际更新时间一致（例如刚发过消息的会话显示「刚刚」）。若不一致，在 `session_time.dart` 修正单位判定并补测试。

---

## C 部分：工具调用动效

### 任务 C1：时间线节点「落定」动效

**文件：** 修改 `flutter_ui/lib/src/ui/turn_timeline.dart`；测试追加到 `test/tool_motion_test.dart`（新建）。

- [ ] **步骤 1：编写失败的测试**

```dart
import 'package:dsh_native_chat/src/model/chat_model.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/turn_timeline.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _rail(TimelineNode node, {bool calm = false}) => MaterialApp(
  theme: DshTheme.light(),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: calm),
    child: Scaffold(body: TimelineRail(node: node, child: const SizedBox(height: 32))),
  ),
);

double _nodeScale(WidgetTester tester) =>
    TimelineRail.debugNodeScale(tester.element(find.byType(TimelineRail)));

void main() {
  testWidgets('a step settling pops its node once', (tester) async {
    await tester.pumpWidget(_rail(TimelineNode.running));
    await tester.pump();
    await tester.pumpWidget(_rail(TimelineNode.done));
    await tester.pump(const Duration(milliseconds: 90));
    expect(_nodeScale(tester), greaterThan(1.05));
    await tester.pump(const Duration(milliseconds: 400));
    expect(_nodeScale(tester), 1);
  });

  testWidgets('reduced motion settles without a pop', (tester) async {
    await tester.pumpWidget(_rail(TimelineNode.running, calm: true));
    await tester.pumpWidget(_rail(TimelineNode.done, calm: true));
    await tester.pump(const Duration(milliseconds: 90));
    expect(_nodeScale(tester), 1);
  });
}
```

`TimelineRail.debugNodeScale` 是 `@visibleForTesting` 的静态读法：`static double debugNodeScale(BuildContext element) => (element as StatefulElement).state is _TimelineRailState ? ((element).state as _TimelineRailState)._scale.value : 1;`，在步骤 3 中随 `StatefulWidget` 改造一起加入。

- [ ] **步骤 2：运行验证失败**。

- [ ] **步骤 3：实现**：`TimelineRail` 改为 `StatefulWidget`，持有 `AnimationController(duration: 320ms)`；`didUpdateWidget` 中 `old.node == running && node != running` 且未禁用动画时 `forward(from: 0)`。缩放曲线：`TweenSequence([1→1.45 (40%, easeOut), 1.45→1 (60%, easeIn)])`，未播放时为 1。颜色用 `ColorTween(old→new)` 跟随同一控制器。`_RailPainter` 增加 `nodeScale` 字段并纳入 `shouldRepaint`；绘制半径乘以 `nodeScale`。用 `AnimatedBuilder` 包 `CustomPaint`，只重绘不重布局。`debugNodeScale` 返回 `state._scale.value`。

- [ ] **步骤 4：运行验证通过**；负对照：`didUpdateWidget` 不触发 `forward`，确认第一个测试变红；恢复。既有 `turn_timeline_test.dart` 全部通过。

- [ ] **步骤 5：Commit**（「feat(native-chat): 时间线节点完成时的落定动效」）。

### 任务 C2：共用小动效部件

**文件：** 创建 `flutter_ui/lib/src/ui/tool_motion.dart`；测试追加到 `test/tool_motion_test.dart`。

- [ ] **步骤 1：编写失败的测试**

```dart
  testWidgets('the cursor blinks while shown', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: BlinkingCursor(color: Colors.black))));
    double op() => tester.widget<FadeTransition>(find.byType(FadeTransition)).opacity.value;
    final a = op();
    await tester.pump(const Duration(milliseconds: 530));
    expect(op(), isNot(a));
  });

  testWidgets('reduced motion shows a steady cursor', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: MediaQuery(
      data: MediaQueryData(disableAnimations: true),
      child: Scaffold(body: BlinkingCursor(color: Colors.black)))));
    await tester.pumpAndSettle();
    expect(tester.widget<FadeTransition>(find.byType(FadeTransition)).opacity.value, 1);
  });

  testWidgets('counts roll up to the final value', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: CountUpText(value: 12, prefix: '+'))));
    await tester.pump(const Duration(milliseconds: 100));
    final mid = tester.widget<Text>(find.byType(Text)).data!;
    expect(mid, isNot('+12'));
    await tester.pumpAndSettle();
    expect(find.text('+12'), findsOneWidget);
  });

  testWidgets('a shimmer label keeps its text readable', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ShimmerLabel(text: '思考中', active: true))));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('思考中'), findsOneWidget);
    expect(find.byType(ShaderMask), findsOneWidget);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ShimmerLabel(text: '思考', active: false))));
    expect(find.byType(ShaderMask), findsNothing, reason: 'no shimmer once settled');
  });
```

- [ ] **步骤 2：运行验证失败**。

- [ ] **步骤 3：实现**

```dart
import 'package:material_ui/material_ui.dart';

/// A block cursor that blinks while a command runs.
class BlinkingCursor extends StatefulWidget {
  const BlinkingCursor({super.key, required this.color});
  final Color color;
  @override
  State<BlinkingCursor> createState() => _BlinkingCursorState();
}

class _BlinkingCursorState extends State<BlinkingCursor>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 530), value: 1);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _c..stop()..value = 1;
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _c,
    child: Container(width: 6, height: 12, color: widget.color),
  );
}

/// A number that rolls up from zero once, e.g. lines added by an edit.
class CountUpText extends StatelessWidget {
  const CountUpText({super.key, required this.value, this.prefix = '', this.style});
  final int value;
  final String prefix;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: value.toDouble()),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 420),
    curve: Curves.easeOutCubic,
    builder: (context, v, _) => Text(prefix + v.round().toString(), style: style),
  );
}

/// A label with a light sweeping across it while [active].
class ShimmerLabel extends StatefulWidget {
  const ShimmerLabel({super.key, required this.text, required this.active, this.style});
  final String text;
  final bool active;
  final TextStyle? style;
  @override
  State<ShimmerLabel> createState() => _ShimmerLabelState();
}

class _ShimmerLabelState extends State<ShimmerLabel>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  bool get _running => widget.active && !MediaQuery.disableAnimationsOf(context);

  void _sync() {
    if (_running) {
      if (!_c.isAnimating) _c.repeat();
    } else {
      _c.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(ShimmerLabel old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Text(widget.text, style: widget.style);
    if (!_running) return text;
    final base = DefaultTextStyle.of(context).style.merge(widget.style).color ?? Colors.black;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) => ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (bounds) => LinearGradient(
          colors: [base.withValues(alpha: .55), base, base.withValues(alpha: .55)],
          stops: const [0, .5, 1],
          begin: Alignment(-1 - 2 + 4 * _c.value, 0),
          end: Alignment(1 - 2 + 4 * _c.value, 0),
        ).createShader(bounds),
        child: child,
      ),
      child: text,
    );
  }
}
```

- [ ] **步骤 4：运行验证通过**；负对照：`BlinkingCursor` 不 `repeat`、`CountUpText` 时长为零、`ShimmerLabel` 忽略 `active`，各自对应测试变红；恢复。

- [ ] **步骤 5：Commit**（「feat(native-chat): 工具卡共用动效部件」）。

### 任务 C3：命令、思考、编辑三类工具接入动效

**文件：** 修改 `flutter_ui/lib/src/ui/tool_process_card.dart`；测试追加到 `test/tool_motion_test.dart`。

- [ ] **步骤 1：追加失败的测试**（`ToolProcessCard` 直接渲染，`ToolRun` 构造参照 `test/status_transition_test.dart` 中的 `_tool`）

```dart
  testWidgets('a running command shows a blinking cursor, a finished one does not', (tester) async {
    Widget card(ToolStatus s) => MaterialApp(theme: DshTheme.light(), home: Scaffold(body: ToolProcessCard(
      tool: ToolRun(id: 't', name: 'bash', messageId: 'm', status: s,
        content: ToolContent(title: 'bash', command: const CommandResult(command: 'ls'))),
      compact: true)));
    await tester.pumpWidget(card(ToolStatus.running));
    await tester.pump();
    expect(find.byKey(const ValueKey('command-cursor-t')), findsOneWidget);
    await tester.pumpWidget(card(ToolStatus.complete));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('command-cursor-t')), findsNothing);
  });

  testWidgets('an edit counts its added and removed lines', (tester) async {
    const diff = '--- a/x\n+++ b/x\n@@\n-old\n+new\n+more\n context';
    await tester.pumpWidget(MaterialApp(theme: DshTheme.light(), home: Scaffold(body: ToolProcessCard(
      tool: ToolRun(id: 'e', name: 'edit', messageId: 'm', status: ToolStatus.complete,
        content: ToolContent(title: 'edit', edits: [const CodeEdit(path: 'x', unifiedDiff: diff)])),
      compact: true))));
    await tester.pumpAndSettle();
    final stat = find.byKey(const ValueKey('edit-stat-e'));
    expect(find.descendant(of: stat, matching: find.text('+2')), findsOneWidget);
    expect(find.descendant(of: stat, matching: find.text('-1')), findsOneWidget);
  });

  testWidgets('running reasoning shimmers its label', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: DshTheme.light(), home: Scaffold(body: ToolProcessCard(
      tool: ToolRun(id: 'r', name: 'think', messageId: 'm', status: ToolStatus.running,
        content: ToolContent(title: 'think', reasoning: '分析中')),
      compact: false))));
    await tester.pump();
    expect(find.descendant(of: find.byKey(const ValueKey('process-reasoning-r')), matching: find.byType(ShaderMask)), findsOneWidget);
  });
```

执行前核对 `CodeEdit` 构造函数的必填参数（`tool_content.dart:80`），按实际补全 `before`/`after` 等字段；`unifiedDiff` 的统计规则：以 `+`/`-` 开头、且不是 `+++`/`---` 文件头的行。

- [ ] **步骤 2：运行验证失败**。

- [ ] **步骤 3：实现**
  - 命令区标题行：`running` 时在摘要后追加 `Padding(left: 4, child: BlinkingCursor(key: ValueKey('command-cursor-' + tool.id), color: palette.terminal))`。
  - 思考区标题：`label` 文本改为 `ShimmerLabel(text: label, active: running, style: <原样式>)`；`_ProcessSection` 的 `label` 参数类型若为 `String`，新增可选 `Widget? labelWidget` 优先使用，避免改动其他调用方。
  - 编辑区：新增顶层函数 `({int added, int removed}) diffStat(List<CodeEdit> edits)`（逐个 `unifiedDiff` 按上述规则计数）；编辑区标题行尾放 `Row(key: ValueKey('edit-stat-' + tool.id), children: [CountUpText(value: added, prefix: '+', style: good), SizedBox(width: 6), CountUpText(value: removed, prefix: '-', style: bad)])`，两者都为 0 时不显示。

- [ ] **步骤 4：运行验证通过**；负对照：光标条件改为恒真、`diffStat` 把文件头也计入，对应测试变红；恢复。运行 `tool_process_card`/`status_transition`/`chat_screen` 相关测试确认无回归。

- [ ] **步骤 5：Commit**（「feat(native-chat): 命令、思考与编辑的运行动效」）。

### 任务 C4：计划、子代理、文件卡接入动效

**文件：** 修改 `flutter_ui/lib/src/ui/tool_content_view.dart`（`_PlanView` 约 66–127 行、`_AgentView` 约 128 行、`_ResourceView` 约 168 行）；测试追加到 `test/tool_motion_test.dart`。

- [ ] **步骤 1：追加失败的测试**

```dart
  testWidgets('a step finishing pops its check mark', (tester) async {
    Widget plan(StepState s) => MaterialApp(theme: DshTheme.light(), home: Scaffold(body: ToolContentView(
      content: ToolContent(title: 'p', steps: [PlanStep(id: 's', title: '一步', status: s)]),
      showPlan: true, showAgents: false)));
    await tester.pumpWidget(plan(StepState.running));
    await tester.tap(find.byKey(const ValueKey('tool-plan')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(plan(StepState.completed));
    await tester.pump(const Duration(milliseconds: 80));
    final scale = tester.widget<ScaleTransition>(find.descendant(
      of: find.byKey(const ValueKey('plan-step-s')), matching: find.byType(ScaleTransition))).scale.value;
    expect(scale, lessThan(1));
    await tester.pumpAndSettle();
    expect(tester.widget<ScaleTransition>(find.descendant(
      of: find.byKey(const ValueKey('plan-step-s')), matching: find.byType(ScaleTransition))).scale.value, 1);
  });

  testWidgets('the plan progress bar follows completed steps', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: DshTheme.light(), home: Scaffold(body: ToolContentView(
      content: ToolContent(title: 'p', steps: const [
        PlanStep(id: 'a', title: 'a', status: StepState.completed),
        PlanStep(id: 'b', title: 'b', status: StepState.running),
      ]),
      showPlan: true, showAgents: false))));
    await tester.pumpAndSettle();
    final bar = tester.widget<LinearProgressIndicator>(find.byKey(const ValueKey('tool-plan-progress')));
    expect(bar.value, .5);
  });
```

`ToolContentView` 的必填参数以 `tool_content_view.dart:1-30` 为准（执行时核对，`onOpenResource` 等按需补 `null` 或空函数）。

- [ ] **步骤 2：运行验证失败**。

- [ ] **步骤 3：实现**
  - `_PlanView` 标题下方加 `TweenAnimationBuilder<double>(tween: Tween(end: completed / steps.length), duration: 300ms 或零, builder: (_, v, __) => LinearProgressIndicator(key: ValueKey('tool-plan-progress'), value: v, minHeight: 3, color: palette.good, backgroundColor: palette.line))`。测试读取的是动画结束后的值。
  - 每步的 `_StatusIcon` 外包新私有部件 `_PoppingStatus(state: step.status, child: ...)`：`StatefulWidget`，状态从非 `completed` 变为 `completed` 时 `ScaleTransition` 由 0.6 弹到 1（`Curves.easeOutBack`，260ms），减少动画时直接为 1；静止时 `scale` 为 1。
  - `_AgentView` 的子代理行、`_ResourceView` 的文件/图片/链接卡各自外包 `RowEntrance(key: ValueKey('entrance-agent-<id>') / ValueKey('entrance-resource-<index>'), animate: true, delay: Duration(milliseconds: 40 * index.clamp(0, 6)))`；键随条目稳定，已存在的条目不重播。

- [ ] **步骤 4：运行验证通过**；负对照：`_PoppingStatus` 不触发、进度条用 `steps.length` 作分子，对应测试变红；恢复。

- [ ] **步骤 5：Commit**（「feat(native-chat): 计划、子代理与文件卡的动效」）。

### 任务 C5：C 部分验证与模拟器演示

- [ ] 全量测试、`analyze` 通过。
- [ ] 扩展 `flutter_ui/test_probe/stream_demo_main.dart` 的演示脚本：同一回合中依次出现命令（运行 1 秒后完成）、编辑（带 diff）、计划（三步逐步完成）、思考段；按此前流程编译 x86_64 包到模拟器 `dshtimeline`，录屏并抽帧自查；演示入口不进入正式包（编译正式包后检查 `libapp.so` 不含 `DEMO-TIMING`）。

---

## D. 收尾

- [ ] 顶栏实现与 `docs/superpowers/specs/2026-12-06-header-card-deck-design.md` 有出入之处（例如真机核对后调整的滑动判定）回写到该规格；`docs/superpowers/specs/2026-12-05-conversation-turn-timeline-design.md` 增补第 7 节（会话列表、工具动效的规则与测试清单）。
- [ ] 版本号递增并打 arm64 包（先删旧 APK；`aapt2` 读版本、`apksigner` 验签、确认正式包不含演示入口）。
- [ ] 经用户同意后安装到真机，以用户截图为验收依据。
- [ ] 推送前清理：本地未推送提交中含竞品名称的提交说明与对标文档（`docs/reports/2026-11-24-*gap*`、`2026-11-29-feature-parity-audit.md`、`2026-12-05-native-ui-*`、`AI_CONTEXT.md` 相关段落等）先移出或改写，用户确认方式后再推送。
- [ ] 删除 `flutter_ui/test_probe/`（提交前）。
