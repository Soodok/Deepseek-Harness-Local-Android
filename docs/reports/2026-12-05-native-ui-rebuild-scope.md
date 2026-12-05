# 原生对话界面重建范围收窄与工具卡输出缓存（2026-12-05）

范围：Flutter 原生聊天界面（`flutter_ui/`），工作树 `E:/tmp/wt-flutter-native-chat`，分支 `feat/flutter-native-chat`。
承接：`docs/reports/2026-12-05-native-ui-performance.md` 第五节未处置项 1、2。

> 本文所有数据均为 `flutter test` 的 widget 层测量，反映 Dart 侧构建与图层树成本，
> **不代表真机 GPU 采样耗时**。真机数据尚未采集（见第六节）。

## 一、结论

| 项 | 改前 | 改后 | 性质 |
|---|---|---|---|
| 流式 token：外壳整体重建次数 / 每 token | 1.0 | **0** | 已实测 |
| 流式 token：重建元素数 / 每 token | 568 | **443** | 已实测 |
| 打字：外壳整体重建次数 / 每次按键 | 1.0 | **0.05**（仅草稿空↔非空切换时 1 次） | 已实测 |
| 打字：重建元素数 / 每次按键 | 568 | **81** | 已实测 |
| 打字耗时 / 每次按键（模糊开 / 关） | 18.77 / 11.24 ms | **7.92 / 5.27 ms** | 已实测 |
| 流式耗时 / 每 token（模糊开 / 关） | 18.61 / 10.46 ms | 16.36 / 10.60 ms | 已实测，差异在噪声范围内 |
| 展开工具卡热重建（三种场景） | 5.21–7.15 ms，110–453 元素 | **2.06–4.67 ms，34–72 元素** | 已实测 |

流式耗时未见下降，原因是每 token 的成本主体在消息列表子树本身（外壳只占其中的 125 个元素），
这与上一份报告「真正的大头在 `_TextOutput`」的判断一致；工具卡输出缓存针对的正是这部分。
两项改动叠加后对流式整体耗时的影响**尚未在同一场景下合并测量**，不作断言。

## 二、计数探针：方法与可信度

上一份报告第四节记录了两次错误探针：一次每轮换 `ValueKey` 造成冷建树，一次计数变量包错层得到 0.0。
本次改用框架自带的调试钩子 `debugOnRebuildDirtyWidget`（`package:flutter/widgets.dart`），
它在每个 `Element.rebuild` 时回调，不依赖在业务代码里插桩，也不依赖包裹层级。

识别外壳重建的方法：统计父元素为 `ChatShell` 的 `AnimatedBuilder` 的重建次数，
并按类型统计 `_TopBar`、`Composer`、`MessageList`、`ConversationEdgeBlur`、`GlassPanel` 等。

可信度校验（负对照）：同一探针在**空闲帧**上计得外壳重建 0、元素重建约 0.25 / 帧，
说明计数器不会虚报；在改动前计得每 token、每按键各 1.0 次外壳重建，与代码结构推断一致。

口径：`physicalSize = 1080×2400`、`devicePixelRatio = 2.625`，`MaterialApp(theme: DshTheme.light(), themeAnimationDuration: Duration.zero)`，
`pump(600ms)` 两次预热；40 条历史消息；每轮 20 个事件，5 轮取中位；模糊开关用 `MediaQuery(disableAnimations: true)`。

## 三、改动一：`ChatShell` 外壳只在其依赖值变化时重建

文件：`flutter_ui/lib/src/ui/chat_shell.dart`

原实现中，`build` 顶层的 `AnimatedBuilder` 监听 `Listenable.merge([controller, _draft, _actions])`，
控制器每个流式 token、草稿每次按键都会触发外壳整体重建（顶栏、横幅、输入区外框、背景、模糊层）。

现实现：

1. 新增私有类 `_ShellSignal`：订阅上述三个源，但仅当「外壳签名」变化时才通知。
2. 外壳签名 `_chromeSignature()` 为一个 record，包含外壳实际读取的全部派生值：
   标题、`status`、`error`、启动就绪条件（`generation >= 0 && !needsResync`）、
   `configurationError`、草稿是否为空、编辑态、编辑文本、编辑中的消息 id。
   record 按结构比较，值不变即不重建。
3. 消息列表（含 `TurnNoticeActionScope`）改由独立的 `ListenableBuilder` 直接监听控制器与动作层，
   因此每个 token 仍会更新正文。
4. 源对象替换（控制器、草稿、动作层随 `didUpdateWidget` 更换）时重新绑定；`dispose` 时解绑。

风险点的处理：草稿恢复条（`_RecoveredDraftBanner.appends`）读取「草稿是否为空」，该值在签名中；
`_recoveredDraft`、`_sidebarOpen` 等字段仍经 `setState` 触发重建，不经过签名，行为不变。

回归测试：`flutter_ui/test/shell_rebuild_scope_test.dart`（3 项）。

| 断言 | 负对照（故意改坏后的结果） |
|---|---|
| 10 个流式 token 后正文出现最后一段，且顶栏重建 0 次 | 外壳改回监听合并源 → **红**；正文改为不监听 → **红** |
| 10 次按键仅在空→非空时重建顶栏 1 次 | 外壳改回监听合并源 → **红** |
| 状态 ready→streaming→ready 各触发一次顶栏重建 | 从签名中删去 `status` → **红** |

## 四、改动二：工具卡输出字段保留已构建子树

文件：`flutter_ui/lib/src/ui/tool_process_card.dart`

`_TextOutput`（工具卡中每个带标签的输出字段）由 `StatelessWidget` 改为 `StatefulWidget`：
状态保存上次构建的子树，在输入（id、标签、文本、强调色、各显示参数）相等且继承依赖未变化时，
直接返回同一个 widget 实例，框架据此跳过整棵子树（可选中文本、分片滚动区、选区容器等）。
任一输入变化（`didUpdateWidget`）或继承依赖变化（`didChangeDependencies`，如主题、配色、文字缩放）时丢弃缓存。

**与已否证方案的区别**：上一份报告第三节否证的是「字段投影结果缓存」（缓存的是几个 substring，比缓存判断还便宜）。
本次缓存的是**已构建的 widget 子树**，省掉的是数百个元素的重建，二者不是同一件事；`_projectedFields` 未作任何改动。

交替 A/B（HEAD 版本与改后版本轮流各跑 3 次，每次 5 轮 × 20 次热重建取中位，下表为三次中位的中位）：

| 场景（已展开，父级重建，内容不变） | HEAD | 改后 |
|---|---|---|
| 紧凑命令卡（400 行 stdout + 20 行 stderr） | 5.21 ms / 453 元素 | **2.95 ms / 72 元素** |
| 紧凑投影卡（20 KB，含 参数/结果/元数据 标题） | 7.15 ms / 312 元素 | **4.67 ms / 69 元素** |
| 完整推理卡（400 行） | 6.12 ms / 110 元素 | **2.06 ms / 34 元素** |

同一测试环境下空闲帧成本为 0.04 ms，上述差值不是计时底噪。

回归测试：`flutter_ui/test/tool_output_rebuild_test.dart`（3 项）。

| 断言 | 负对照 |
|---|---|
| 父级重建 5 次、内容不变时，输出字段的 `EditableText` 重建 0 次 | 去掉缓存 → **红** |
| 内容变化后字段显示新内容、不再含旧内容 | 去掉输入比较失效 → **红** |
| 切换配色方案（雾灰→暖砂）后字段正文颜色随之变化 | 去掉依赖失效 → **红** |

第三项特意选用两套强调色相同、正文色不同的配色方案，使字段自身输入在切换前后**完全相等**，
从而只能通过 `didChangeDependencies` 生效。最初版本用亮/暗切换做该断言，负对照未能转红
（暗色下强调色也变了，被输入比较先一步捕获），据此改写，记录于此。

## 五、验证

- 全量测试（工作树，含他人未提交改动）：改前 955 通过 / 8 失败；改后 968 通过 / 8 失败。
  **失败的 8 项在改前改后完全相同**，均位于他人正在修改的区域
  （`chat_screen_test` 2 项、`composer_action_matrix_test` 1 项、`floating_chrome_test` 2 项、
  `native_settings_service_test` 2 项、`theme_modes_test` 1 项），本次未处理。
- 隔离验证：在 HEAD（`c1235ac9`）的临时 worktree 中仅放入本次改动，`flutter analyze` 无问题；
  全量测试 952 通过 / 3 失败。将本次两个源文件还原为 HEAD 后，这 3 项（`chat_screen_test` 2 项、
  `theme_modes_test` 1 项）**仍然失败**，即它们在 HEAD 上即已失败，与本次改动无关。
- 提交方式：`chat_shell.dart` 工作区中另有其他会话未提交的同区域重写。本次提交的该文件内容为
  「HEAD + 本次改动」，以 blob 形式写入索引，工作区文件保持原样，他人改动仍为未提交状态。
- 临时探针 `zz_rebuild_probe_test.dart`、`zz_tool_probe_test.dart`、`zz_shot_probe_test.dart` 已从 `test/` 删除。

## 六、未处置项

1. **流式每 token 的消息列表成本**（约 443 元素 / token）。下一步应检查 `MessageList` 是否对未变化的历史行复用 widget，
   而非每 token 重建全部可见行。`message_list.dart` 目前有他人未提交改动，本次未动。
2. **真机 GPU 数据**：仍未采集。需在设备 `192.168.101.21:9000` 空闲时执行
   `flutter run --profile --trace-skia`，**操作前须征得设备使用者同意**。
3. **视觉问题（已截图确认，未改动）**：以下问题所在文件均有他人未提交改动，为避免冲突本次未修改。
   - 待确认问题卡片顶部被裁切，标题贴边（浮层布局；与当前失败的 `floating_chrome_test` 同一区域）。
   - 设置页向用户直接显示 `Bad state: …` 异常前缀（`settings_controller.dart`）。
   - 对话页悬浮搜索按钮压在首条用户消息气泡右上角（`conversation_flow.dart`）。
   - 暗色模式顶栏下方阴影过重，形成深色带（`glass_panel.dart`）。
   - 任务条同时显示「3/3 已完成」与「全部完成」，信息重复（`composer_dock.dart`，该文件无他人改动，
     但现有测试断言了「x/y 已完成」文案，修改需同步调整断言，待确认设计意图后处理）。
