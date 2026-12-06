# 未提交改动复核、修复与提交交接（2026-12-05）

## 1. 背景

`feat/flutter-native-chat` 工作树中积累了多轮会话未提交的改动（Flutter 原生对话界面、Android 宿主、运行时插件与探针脚本），各轮只运行了定向测试批次，从未在同一状态下跑过全量。用户要求复核这些改动中未完成或有缺陷之处，修复后一并提交，并留下交接。本文为该轮的交接记录。

## 2. 复核方法

1. 在基于 `HEAD`（`61f278bf`）的临时工作树中运行 Flutter 全量测试，作为提交前基线。
2. 在当前工作树中运行 Flutter 全量测试、`flutter analyze`、Android `testDebugUnitTest`、`scripts/probes` 下的 Python/Node 探针以及 `app/src/test/flutter-settings-entrypoints.mjs`。
3. 对每项失败阅读完整报错、定位到引入它的改动，判断是产品缺陷还是测试未随设计更新，再分别处理。

## 3. 发现与处理

### 3.1 Flutter

| # | 现象（已实测） | 根因 | 处理 |
|---|---------------|------|------|
| 1 | `native_settings_service_test` 两项失败：`Binding has not yet been initialized` | 新增的账号快照缓存（`HostBridge.writeCachedAccountProfile`）在 `loadProfile` 中以 `unawaited` 调用、在 `signOut` 中直接 `await`。`HostBridge._open` 只捕获 `MissingPluginException`/`PlatformException`，其他异常（无宿主绑定、宿主返回非布尔值导致的类型转换错误）会在 `loadProfile` 中成为未处理的异步错误，在 `signOut` 中使引擎已确认的退出被报告为失败。**属产品缺陷。** | 新增 `_mirrorProfile`，缓存写入为尽力而为、吞掉所有异常。新增 `native_settings_profile_cache_test.dart`（3 项）：缓存确被写入/清空；缓存写失败时退出仍成功、资料读取不抛出。修前 2 项按预期失败。 |
| 2 | `composer_action_matrix_test`「model capsule…」失败：发送圆 38≠40 | 前一轮「压缩 composer」把发送/停止圆由 40 改为 38、权限圆由 38 改为 36，未更新规格测试。 | 设计决定：保留 40/38 的既定规格（主操作 40、次操作 38，均在 48dp 触控区内），恢复实现，测试未改。 |
| 3 | `floating_chrome_test` 两项失败：转录区底部预留 420≠300、330>300 | 前一轮按计划把键盘 inset 从外层 `Padding` 移入 `FloatingConversationLayout`（目的是欢迎页不随键盘重算布局）。此后转录区延伸到屏幕底部、位于键盘之后，其底部预留必然包含键盘高度。**属测试未随设计更新，非产品缺陷。** | 断言改写（见 §4）。 |
| 4 | `theme_modes_test`「system appearance…」失败：亮度 0.116 未 >0.8（`HEAD` 即失败） | `GlassPanel` 的面板底色早已改由 `BackdropFilter` 下的 `ColoredBox` 绘制，测试仍取面板内第一个 `DecoratedBox`，读到的是面板内容而非底色。 | 测试改为读取 `BackdropFilter` 下的 `ColoredBox` 颜色，阈值不变（见 §4）。 |
| 5 | `chat_screen_test` 两项欢迎页测试失败（`HEAD` 即失败） | 欢迎页重设计已移除四张快捷卡片，`welcome_layout_test` 明确断言 `welcome-suggestion-*` 不存在。两项旧测试针对已移除功能。 | 第一项保留仍然成立的部分（品牌居中位于问候语上方、输入草稿不被欢迎页发送）并改名；第二项删除，其「窄屏大字号可达」由 `welcome_layout_test`「large text keeps all welcome actions reachable」覆盖（见 §4）。 |
| 6 | `flutter analyze` 的 `use_build_context_synchronously`（`engine_sessions_native.dart`） | 实际已由 `_currentCatalog()` 内部的 `mounted` 保护，分析器看不穿。 | 显式加 `!mounted ||`，行为不变；`analyze` 现为 0 问题。 |

### 3.2 Android 与脚本

| # | 现象（已实测） | 根因 | 处理 |
|---|---------------|------|------|
| 7 | `NativeChatColdEntryTest.coldEntryWaitsForReadyHostBeforeOriginalHandoff` 失败 | 前一轮为原生入口加了触感（仅 `EntryDecision.Accepted` 时），该测试对 `requestNativeChat` 的源码做整串匹配，未随之更新。不变量「入口只经协调器、不绕过」仍成立。 | 匹配串更新为新实现的完整函数体，仍为整串精确匹配（见 §4）。 |
| 8 | `NativeWorkspacePathsTest` 中 3 项符号链接测试失败：`A required privilege is not held by the client` | 本机 Windows 账户无创建符号链接权限，属环境问题；相关源码与测试本轮均未改动。 | 未处理。在具备符号链接权限的环境（开发者模式或 Linux CI）下应复核。 |
| — | `scripts/probes` 四个 Python 探针、`flutter-settings-entrypoints.mjs` | — | 全部通过（24/0、41/0、全部通过、20/0；Node 6/0），无需修改。 |

复核过但未发现问题的 Android 改动：设置入口回到 `SettingsActivity`（`MainActivity`、`IslandSidePanel`）、原生页进出转场改为 `dsh_hold`（由 Flutter 自行淡出交接截图）、宿主账号快照缓存（`NativeChatActivity`，长度上限、空 ID 拒绝、写后回读校验）、`ProfileAccess.java` 权限判定、`fast-mode.mjs` 与 `chat-anchor-fallback/client.js`。

## 4. 断言调整说明

按「不得为变绿放宽断言」的要求，逐条说明：

- **`floating_chrome_test`「keyboard resize keeps active question overlay inset accurate」**：旧断言 `padding.bottom ≈ composer.height` 隐含「转录区底边即键盘顶边」。键盘 inset 移入布局后转录区底边为屏幕底边，旧断言不再成立。新断言为 `padding.bottom ≈ 转录区底边 − composer 顶边`（直接表达「最后一条消息恰在输入区之上」），并新增 `composer.bottom ≈ 800 − inset`。容差仍为 0.1。
- **同文件「composer stays anchored and transcript reserve converges after layout」**：上限断言改为「预留减去键盘部分 ≤ (800 − inset) × 0.5 − 40」，收敛断言改为 `padding.bottom ≈ 转录区底边 − 实测 composer 顶边`。键盘为 0 时两式与旧式等价。
  - 负对照发现：该测试只输入 6 行，composer 自然高度从未触及上限，因此把上限改回按整屏计算（NC-D）不会使其变红；这是旧断言本来就有的覆盖缺口，本轮未加强，列入 §6。
- **`theme_modes_test`**：只更正取色对象（从「第一个 DecoratedBox」改为「面板 BackdropFilter 下的 ColoredBox」），亮度阈值 >0.8 / <0.1 不变。
- **`chat_screen_test`**：删除针对已移除快捷卡片的断言；保留的部分新增 `brand.bottom ≤ greeting.top`。
- **`NativeChatColdEntryTest`**：匹配串由 `funrequestNativeChat(){coldEntryCoordinator.request()}` 改为包含触感分支的完整函数体，仍为精确匹配，任何绕过协调器的改动都会失败。

## 5. 验证

### 5.1 已实测

- `HEAD` 基线：Flutter 全量 952 通过、1 跳过、3 失败。
- 修复前工作树：981 通过、1 跳过、8 失败（新增 5 项均由未提交改动引入）。
- 修复后工作树：`flutter analyze` 无问题；Flutter 全量 **991 通过、1 跳过、0 失败**。
- Android `testDebugUnitTest`：270 项中除 3 项符号链接环境失败外全部通过（见 §5.3）。
- 负对照 10 条：A（缓存写入不加保护）、B（缓存从不写入）、C（预留不含键盘）、D2（键盘重复计入）、E（玻璃底色不随主题）、F（品牌偏离中线）、G（品牌落到问候语之下）、H（发送圆回到 38）、Kotlin（入口去掉协调器判定）均按预期转红；D（上限按整屏计算）保持绿色，原因见 §4。每条改动后均已还原并逐字节核对。

### 5.2 推测 / 未验证

- 真机观感（发送圆恢复 40dp、键盘弹出时的转录区）未在真机验证。
- 符号链接相关 3 项在具备权限的环境中是否通过未验证。

### 5.3 Android 单元测试结果

`./flutter_ui/.android/gradlew.bat -p . :app:testDebugUnitTest -Pabi=arm64-v8a -Ppackage=noruntime --offline -Pkotlin.incremental=false`：共 270 项，1 跳过，3 失败，失败项即 `NativeWorkspacePathsTest` 的 `sharedSymlinkCannotResolveOutsideAuthorizedStorage`、`traversalPrefixSiblingAndOutsideSymlinkCannotEscapePrivateRoot`、`registeredPrivateSymlinkDoesNotFallThroughAsALegacyPath`，报错均为 Windows 符号链接权限不足。修复 `NativeChatColdEntryTest` 前同一命令为 4 项失败。

## 6. 遗留事项

1. `MessageList.onStarter` 在快捷卡片移除后已无调用方使用（`ChatShell` 仍传入 `_draft.append`，`welcome_layout_test` 多处传入空函数），属死参数，可在后续清理。
2. `floating_chrome_test` 的 composer 上限断言从未触及边界，建议增加一条输入足够多行使 composer 达到上限的用例。
3. `.kotlin/errors/*.log` 为本机构建残留，未纳入提交，可加入 `.gitignore`。
4. 真机 GPU 数据与本轮视觉改动的真机截图仍待用户提供或同意后采集。
