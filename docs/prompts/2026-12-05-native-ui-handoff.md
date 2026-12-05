# 交接：原生 UI 性能优化 + UI 视觉重做

> 写于 2026-12-05 23:10（Asia/Shanghai）。这份材料给接手的人（Claude）用。
> 作者：本会话（lead）。工作范围：**Flutter 原生聊天界面**，不是 WebView 外壳。

## 一、工作区（先确认这个，别在错的树里改）

| 项 | 值 |
|---|---|
| 工作树 | `E:/tmp/wt-flutter-native-chat`（隔离 worktree，主仓是 `E:/Deepeek harness/dsh-android`） |
| 分支 | `feat/flutter-native-chat` |
| HEAD | `e4f7e9b0 perf(settings): 扩展补链迁移进程内只跑一次 + 扩展计数移出主线程` |
| 与远端 | ahead 29，**未推送** |
| Flutter | `/E/tools/flutter/bin/flutter.bat`（3.50.0 stable） |
| Flutter 源码 | `flutter_ui/lib/`，105 个 dart 文件，43,208 行 |

**主仓 `E:/Deepeek harness/dsh-android` 里没有 `flutter_ui`，也没有 `NativeChatActivity.kt`。**
原生聊天在这棵 worktree 里，别改错地方。

## 二、工作树当前状态：59 个未提交改动，其中大多数不是我的

这是**多人并发**的工作树。**动手前必须看 `git status`，不要 stash、不要 checkout 整目录、不要 commit 全部。**

已知在他人在改（截至 2026-12-05 23:00）：

```
 M AI_CONTEXT.md                      M app/src/main/java/app/dsh/mobile/MainActivity.kt
 M app/build.gradle.kts               M app/src/main/java/app/dsh/mobile/NativeChatActivity.kt
 M assets/android-plugins/*.mjs       M app/src/main/java/app/dsh/mobile/IslandSidePanel.kt
 M app/src/main/res/values/themes.xml  M app/src/main/java/app/dsh/mobile/engine/{Privilege,SelfCheck}.kt
 M flutter_ui/lib/main.dart           M flutter_ui/lib/src/{ui,state,transport}/**（大量）
 M flutter_ui/lib/src/ui/conversation_edge_blur.dart     ← 本会话改过，见 §3
 M flutter_ui/test/conversation_edge_blur_test.dart      ← 本会话改过，见 §3
```

**踩过的坑**：我曾用 `git stash push -- <两个文件>` 想建基线，结果把别人未提交的 `showTop` 改动一起收走，
导致编译失败（`No named parameter with the name 'showTop'`）。后来 `git stash pop` 恢复，零丢失，
但这是**危险做法**。要建基线请复制文件到 `/tmp` 改副本。

## 三、本会话做了什么（净成果很小，但数据是实的）

### 3.1 边缘模糊 4 层 → 3 层（**基线是他人未提交的重写，务必看这段**）

`HEAD` 里的 `_Edge` 是 `static const _layers = 4` + `double sigma(int layer)` 函数式生成（284 行）。
工作树里已被**另一个会话重写**成常量数组形态（229 行）：

```dart
static const _sigmas = [.48, .72, .86, .94];   // 他人重写的原始值
static const _spans  = [1.0, .78, .58, .32];
static const _sigmas = [.52, .78, .94];        // ← 本会话只改了这一行
static const _spans  = [1.0, .70, .40];        // ← 和这一行
```

所以**「6 层/10 层」量的是那份未提交重写之上的形态，不是 HEAD**。

减层判据：
- 试 2 层 → 视觉断言 `ramp >= 6` 实得 5，**红**。说明会出台阶，不能只图省。
- 3 层 → 11 项测试全绿，含「边缘真模糊、中心清晰」与「相邻像素差 ≤ 20」。

测试断言也改了一处：`hasLength(8)` → `length >= 4 && isEven`（层数是实现参数，
写死会逼着每次调参改测试，且抓不住「只剩一层」这种真退化）。

滚动成本（30 次拖拽、200 条消息、5 次取中位）：

| 版本 | 模糊开 | 模糊关 | 模糊开销 |
|---|---|---|---|
| 4 层 | 889 ms | 610 ms | 279 ms |
| 3 层 | 578 ms | 553 ms | **25 ms** |

### 3.2 工具卡缓存：做了、测了、**撤了**

`tool_process_card.dart` 的 `_ProjectedToolFields` 在 `build()` 里调 `_projectedFields()`
（扫输出、切子串、有时 `jsonDecode`）。我改成 StatefulWidget 按 `(source, detail, command)` 缓存。

**负对照否掉了它**（20 KB 带真实标题输出，20 次热重建）：

| 行数 | 缓存开 | 缓存关 |
|---|---|---|
| 400 | 14.90 ms | 12.30 ms |
| 4000 | 12.10 ms | 10.60 ms |

启用反而慢 1.5 ms。原因是 `pumpWidget` 后 `tool` 是同一对象，投影只是切几个 substring，
比缓存判断更便宜。已 `git checkout` 回退（该文件原本无他人改动）。

## 四、测量方法学更正（**最重要，别重复踩**）

我早期报过两个错数，都记在这里：

1. **「工具卡单次重建 31 ms」是错的**。当时探针每次 `pumpWidget` 都传 `ValueKey(i)`，
   等于每次创建新 State 做**冷建树**，与「父级重建、内容不变」的真实流式场景不是一回事。
   改稳定 key 后是 11.10 ms。

2. **「每 tick 整页重建 8 次」是错的**。统计变量包错了层（`Builder` 没真正包住
   `ChatShell.build`），探针实测为 0.0。**该结论当前无有效证据，不要当真。**

**可靠的重测口径**（本会话验证过可用的写法）：
- 固定 `tester.view.physicalSize = Size(1080, 2400)`、`devicePixelRatio = 2.625`
- `ChatShell(controller: c, draft: d)` 包在 `MaterialApp(theme: DshTheme.light(), themeAnimationDuration: Duration.zero)`
- 先 `pump(600ms)` 两次预热，再测
- 一次只改一个变量（calm 用 `MediaQuery(disableAnimations: true)` 做模糊开关）
- 重复 5 次取中位，单次不可信

## 五、已测到的成本结构（可作继续优化的起点）

| 场景 | 模糊开 | 模糊关 |
|---|---|---|
| 流式 token 每 tick | 32.90 ms | 25.50 ms |
| 打字每次 | 27.35 ms | 26.60 ms |

**每 tick 成本与消息数无关**（10 条 34.65 / 40 条 31.60 / 200 条 29.80 ms），
是**固定开销**，不是「越长越卡」。

含义：
- 模糊在流式下占 7.4 ms（22%），在打字下只占 0.75 ms —— 键盘输入时模糊几乎不参与合成，
  这解释了为什么打字跟手、只有流式输出时最卡。
- 剩下的 25 ms 固定开销在 `ChatShell.build` 本身。

## 六、还没做的事（接手从这里挑）

按性价比排序：

1. **`ChatShell.build` 收窄重建范围**（低成本高收益，但风险最高）
   `chat_shell.dart:971` 的 `AnimatedBuilder` 监听
   `Listenable.merge([widget.controller, _draft, _actions])`，包住了整个外壳。
   理论上每条流式 token、每次敲键都重建标题+抽屉+模糊层+输入区。
   **重建次数尚未测准**（见 §4 第 2 条），先写出可靠探针再动。
   风险：草稿恢复、parked draft、跨会话切换都挂在这里，改错比掉帧更糟。

2. **`_TextOutput` 子树**（§3.2 的真正成本大头）
   给每段输出加 `RepaintBoundary`、缩短重建链。

3. **真机 GPU 数据**（这次完全没做）
   全部数据来自 `flutter test` 的 widget 层测量，测的是 Dart 侧构建与图层树成本，
   **不代表真机 GPU 采样耗时**。真机需 `flutter run --profile --trace-skia`，
   设备是 `192.168.101.21:9000`（PLZ110 / Android 16 / arm64），
   但**该设备常被用户占用前台，抢前台会干扰他**，需先征得同意。

## 七、UI 视觉重做（用户同批下达的第二个任务）

用户原话：「同时让 Claude 也优化下我们整个原生 UI 的 UI 界面」。

相关文件（都在 `flutter_ui/lib/src/`）：

```
ui/chat_shell.dart            1725 行  外壳：顶栏、抽屉、输入区、模糊组合
ui/tool_process_card.dart     1998 行  工具卡（最大文件）
ui/settings/settings_detail_pages.dart  1806 行
ui/conversation_flow.dart     1657 行  消息流、边缘模糊挂载点
ui/settings/pet_settings_pages.dart     1312 行
ui/settings/settings_page.dart          1170 行
theme/dsh_theme.dart                   调色板与主题（改视觉从这里入手）
ui/glass_panel.dart                    玻璃材质（BackdropFilter 封装）
ui/conversation_edge_blur.dart         边缘模糊（本会话改过，见 §3.1）
```

**注意**：UI 视觉与性能在这里是同一批代码。改 `glass_panel.dart` / `conversation_edge_blur.dart`
会同时改变渲染成本。建议**先定性能预算再改视觉**，否则容易改完更卡。
另外 `flutter_ui/test/` 里有大量像素级断言（`natural_glass_test.dart`、
`conversation_edge_blur_test.dart` 等），改视觉会撞到它们，**不要为了让测试变绿而放宽断言**。

## 八、必须遵守的约束

- **不要 stash**、不要 `git checkout -- <目录>`、不要 `git commit -a`。这棵树有 59 个他人改动。
- 提交只按路径：`git add -- <具体文件>` + `git commit -- <同一批路径>`。
- 报告里区分「已实测」与「推测」，不要把 widget 测试结果说成真机性能。
- 任何新断言都要做负对照（改坏后确实转红），否则是假绿。
- 用户要求：改环境前说明可逆性；不删对话历史；正式交付物用专业书面语，对话用中文。

## 九、本会话留下的文件

| 路径 | 状态 |
|---|---|
| `docs/reports/2026-12-05-native-ui-performance.md` | 未提交（性能调查完整数据） |
| `flutter_ui/lib/src/ui/conversation_edge_blur.dart` | 未提交（我的两行改动 + 他人重写） |
| `flutter_ui/test/conversation_edge_blur_test.dart` | 未提交（我的断言调整 + 他人改动） |
| `tool_process_card.dart` | **已回退到 HEAD**，无残留 |
| 临时探针 `test/zz_perf_probe_test.dart` | **已删除** |
