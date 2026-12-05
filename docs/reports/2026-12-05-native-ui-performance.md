# 原生对话界面性能调查与边缘模糊收尾（2026-12-05）

范围：Flutter 原生聊天界面（`flutter_ui/`），工作树 `E:/tmp/wt-flutter-native-chat`。
触发：用户反馈「很多用户说卡，自己也能感到明显掉帧和发热」。

## 一、结论

| 项 | 实测 | 处置 |
|---|---|---|
| 对话页同时启用的模糊层 | 静止 6 层、滚动 10 层 | **已修：每组 4 层 → 3 层，静止 5、滚动 8** |
| 滚动成本（30 次拖拽，刷 200 条） | 改前 889 ms（模糊开）/ 610 ms（关） | **改后 578 / 553 ms，模糊开销从 279 ms 压到 25 ms** |
| 工具卡字段投影缓存 | 400/4000 行带标题输出：启用 14.90/12.10 ms，禁用 12.30/10.60 ms | **已回退（负收益）** |
| 流式每 tick 的整页重建次数 | 探针未能测出（见 §4） | **未处置** |

## 二、边缘模糊：4 层 → 3 层（**基线是他人未提交的重写**）

⚠️ 先看这一段，否则会误判归属。

`HEAD`（`e4f7e9b0`）里的实现和当前工作树**不是同一套**：

| | HEAD | 当前工作树 |
|---|---|---|
| 写法 | `static const _layers = 4` + `double sigma(int layer)` 函数式生成 | `static const _sigmas = [...]` + `static const _spans = [...]` 常量数组 |
| `_Edge` 起点 | 169 行 | 176 行 |
| 文件行数 | 284 | 229 |

这个「常量数组」形态是**另一个会话的未提交重写**（该文件与它的测试文件共有 215 行差异，非本会话产出）。
本会话的贡献只有一步：把那个已有数组从 4 个元素改成 3 个元素（`[.48,.72,.86,.94]` → `[.52,.78,.94]`），
外加把测试里写死的 `hasLength(8)` 改成表达意图的断言。

**所以「每帧 6 层 / 滚动 10 层」这个数字，量的是那份未提交重写之上的形态**，不是 HEAD 的行为。
HEAD 的 `_layers = 4` 大概率也是 4 层，但本会话没有在 HEAD 上量过，不作断言。

### 改法

`lib/src/ui/conversation_edge_blur.dart` 的 `_Edge` 在一条带区里叠 4 个 `BackdropFilter`：

```dart
static const _sigmas = [.48, .72, .86, .94];   // 改前
static const _spans  = [1.0, .78, .58, .32];
static const _sigmas = [.52, .78, .94];        // 改后
static const _spans  = [1.0, .70, .40];
```

每层都是一次整带区的离屏渲染 + 高斯采样。上下边缘各一组，所以单边一组就是 4 层，
两侧合计 8 层，再加输入区玻璃，实测首屏出现在视图树里的 `BackdropFilter` 是 6 个
（部分边缘因内容不足不启用），滚动中到 10 个。这些层只要页面在就一直参与合成。

**减层过程与判据**：
1. 先试 2 层（`[.52,.94]` / `[1.0,.52]`）→ 视觉断言 `ramp >= 6` 实得 5，**变红**。
   说明 2 层会让羽化带出现可见台阶，不能只图省。
2. 改 3 层（`[.52,.78,.94]` / `[1.0,.70,.40]`）→ 11 项测试全绿，含
   「rendered edge softens a solid stripe while center stays sharp」
   与「feather 相邻像素差 ≤ 20」两条真视觉判据。

**测试断言的调整**：原 `expect(..., hasLength(8))` 硬锁层数。层数是纯实现参数，
写死会逼着每次调参都改测试，也抓不住「只剩一层」这种真退化。改为
`length >= 4 && length.isEven`（两侧各至少 2 层、且对称）。

## 三、工具卡缓存：测了、做了、又撤了

`tool_process_card.dart` 的 `_ProjectedToolFields` 在 `build()` 里调
`_projectedFields()`，会扫整段输出、切子串、有时 `jsonDecode`。我改成
StatefulWidget 按 `(source, detail, command)` 缓存结果。

**负对照否掉了它**：同一份 20 KB 带真实标题（参数/结果/元数据）的输出，20 次热重建：

| 行数 | 缓存开 | 缓存关 |
|---|---|---|
| 400 | 14.90 ms | 12.30 ms |
| 4000 | 12.10 ms | 10.60 ms |

启用缓存反而慢 1.5 ms。原因：`pumpWidget` 后 `tool` 是同一对象，不缓存时投影只是
重新切几个 substring，比走缓存判断更便宜；真正吃掉那 12 ms 的是 `_TextOutput`
整棵子树重建，不是投影。

已 `git checkout` 回退该文件（回退前确认它原本无他人改动）。**真正该做的是给
`_TextOutput` 子树加 `RepaintBoundary` 并缩短重建链，属另一件事。**

## 四、测量方法学更正（重要，避免后来者踩同一坑）

早期我报过「工具卡单次重建 31 ms」，**那个数是错的**。当时探针每次 `pumpWidget`
都传 `ValueKey(i)`，等于每次创建新 State 做**冷建树**，与「父级重建、内容不变」的
真实流式场景不是一回事。改成稳定 key 后是 11.10 ms，再正确切分后是 12.10 ms。

另有一次探针测「每 tick 整页重建 8 次」得 0.0——因为统计变量包错了层
（`Builder` 没真正包住 `ChatShell.build`）。**该结论当前无有效证据支持**，
「8 次重建」不作为事实使用。

## 五、未处置项

1. **流式/打字时整页重建**：`chat_shell.dart:971` 的 `AnimatedBuilder` 监听
   `Listenable.merge([widget.controller, _draft, _actions])`，理论上每条流式 token
   与每次敲键都会重建整个外壳（含全部模糊层）。**重建次数尚未测准**，改动会碰到
   草稿恢复逻辑，需要先写出可靠的计数探针再动。
2. **`_TextOutput` 子树**：当前重建成本的真正大头，见 §3。
3. **真机 GPU 数据**：本次全部为 `flutter test` 的 widget 层测量，测的是 Dart 侧
   构建与图层树成本，**不代表真机 GPU 采样耗时**。真机测量需设备空闲时跑
   `flutter run --profile --trace-skia`。

## 六、复跑方式

```bash
cd E:/tmp/wt-flutter-native-chat/flutter_ui
/E/tools/flutter/bin/flutter.bat test --no-pub test/conversation_edge_blur_test.dart
/E/tools/flutter/bin/flutter.bat analyze --no-pub lib/src/ui/conversation_edge_blur.dart
```

结果：11 tests passed；analyze No issues found (24.9s)。
