# 运行中插话与宿主队列（Flutter 原生对话）设计

日期：2026-12-06
分支：`feat/flutter-native-chat`
状态：设计已确认，待实现计划

## 1. 背景与目标

Flutter 原生对话目前不支持插话。对话运行期间发送的消息只进入 App 内存中的本地队列（`SessionPromptQueue`），待本回合结束后才提交给引擎。该队列存在以下问题：

- 不能插话，用户无法在回合进行中纠正方向；
- 队列只存在于 App 内存，重启或进程回收后丢失，宿主与其他客户端不可见；
- 队列面板最多显示两条，只能发送队首，不能编辑、删除或转为插话。

目标：在 Flutter 客户端按 DSH 既有协议与 DSH 自带对话界面的行为补齐插话与队列管理，使队列以宿主为唯一所有者。

## 2. 边界：不修改 DSH 内核

DSH 是本产品的内核。本设计只修改 Flutter 客户端：

- 不修改引擎、运行环境或宿主插件，不新增引擎补丁；
- 不依赖 `scripts/patch-steer-android.py`。该补丁影响的是「已在 next-step 中的条目再次转插话」的路径，本设计使用的两条路径不经过它（源码核对见第 9 节）；
- 只调用 DSH 已有的 RPC：`session/prompt`、`session/updateQueue`、`session/state`、`settings/describe`、`settings/mutate`；
- 交互语义以 DSH 自带对话界面（`dsh-client-ui-conversation`）为准，外观使用本项目自有样式。

## 3. DSH 既有能力（已核对源码）

核对对象：本地运行环境副本 `.scratch/rt-rc3`（`dsh-api-session-controller` 0.2.2-rc.3）。

| 能力 | 协议 | 行为 |
|---|---|---|
| 排队发送 | `session/prompt`，`mode: 'queue'` | `agent.followup`：进入 `inbox.nextTurn`；空闲时立即开始新回合。 |
| 插话发送 | `session/prompt`，`mode: 'steer'` | `agent.steer`：进入 `inbox.nextStep`，运行中的回合在下一步读取。DSH 注释说明：回合已结束时，AgentLoop 会把该提交转为下一次唤醒时的排队条目。 |
| 队列条目操作 | `session/updateQueue`，`action.kind` 为 `edit` / `remove` / `steer` | `edit` 仅接受纯文本；`steer` 仅在 `agent.status === 'running'` 时可用，否则返回 `session/steer-unavailable`；条目已被取走时返回 `session/queue-item-not-found`。 |
| 队列读取 | `session/state` 返回 `queue` | 每条含 `id`、`placement`（`queued` / `steering` / `context`）、可选 `rpcId`、`content`。 |
| 运行中发送默认方式 | 宿主用户设置 `ui-conversation.busyEnter` | 取值 `queue` / `steer`，默认 `queue`。 |
| 插话在对话中的呈现 | `SteeringMessageNode`（`kind: 'steering'`） | 定义为「回合运行期间从 next-step 收件箱收入的人类消息」，位于当前回合流程内，不开启新回合。 |
| 可插话范围 | `steeringAvailable` | 主会话，或 `mode === 'continuable'` 的子代理会话。 |

DSH 的提交方式判定（`resolveSubmitMode`）：未运行或不可插话时一律排队；运行中时，普通发送采用 `busyEnter`，加速手势采用相反方式。

## 4. 交互设计

### 4.1 发送

- 空闲时发送：与现状一致，`mode: 'queue'`，宿主立即开始回合。
- 运行中点按发送：采用 `busyEnter`（默认排队）。
- 运行中长按发送键：弹出「插话 / 排队」两项，对应 DSH 的加速手势；选中后按所选方式提交。
- 不可插话的会话（一次性子代理）：长按不提供插话项，一律排队。

### 4.2 运行中发送方式设置

- 设置中新增一行「运行中发送方式：排队 / 插话」，读写宿主的 `ui-conversation.busyEnter`，与 Web 端共用同一份设置。
- 宿主未声明该设置项时，不显示此行，运行中发送固定为排队（DSH 默认值），不在本机另存。

### 4.3 队列面板

替换现有「排队中 N 条」托盘，内容以宿主 `queue` 为准：

- 显示全部条目，标题「N 条排队消息」；
- `placement: 'queued'` 条目：显示文本，附件显示文件名或图标；操作为编辑（仅纯文本条目）、删除、插话（仅运行中可用，不可用时说明「仅运行中可插话」）；
- `placement: 'steering'` 条目：标示「插话中」，表示已交给本回合、模型尚未读取，不提供操作；
- `placement: 'context'` 条目不显示（非用户消息）；
- 运行中且存在 `queued` 条目时，面板头提供「全部插话」，按队列顺序逐条执行 `updateQueue steer`；
- 操作失败提示沿用 DSH 文案语义：编辑或删除失败时提示「这条消息可能已经开始发送」，插话失败时提示「插话失败，请重试」。

### 4.4 对话中的插话呈现

- 插话被模型读取后，作为当前回合时间线上的「插话」节点显示原文，后续工具与回答在同一回合内继续，不生成新回合标题。
- 判定规则（对应 `SteeringMessageNode` 的定义）：`source.kind === 'user'` 的 `user/message` 事件，若其 `seq` 位于某回合 `turn/start` 之后、该回合 `turn/end` 之前，则为插话；否则为普通用户消息。
- 实现前须以模拟器真实会话日志核对该判定（第 8 节验收项 1）。

## 5. 数据流与组件

### 5.1 发送路径

- `ChatController.sendPrompt` 在宿主队列可用的传输层上不再写入本地 `SessionPromptQueue`，改为直接调用传输层提交，并携带提交方式（`queue` / `steer`）。
- `NativeSessionTransport._sendContent` 的 `mode` 由固定 `'queue'` 改为参数。
- 请求编号与「结果不确定时以同一编号重试」的既有机制保持不变，防止重复提交。

### 5.2 队列状态

- 传输层解析 `session/state` 的 `queue` 字段，校验每条的 `id`（非空字符串）、`placement`（三值之一）、`content`（数组）；不合法时整体视为协议错误，不做部分采纳。
- 运行中在收到会话事件后刷新一次状态（合并并发读取，沿用 `refreshState` 的单飞机制），另在运行期间每 5 秒定时读取一次兜底（页面不可见时暂停）；回合结束后再读取一次以清除残留条目。
- 队列以宿主回读为准：编辑、删除、插话调用 `session/updateQueue`，成功后立即刷新状态；不做本地乐观删除。
- `session/queue-item-not-found`：静默刷新；`session/steer-unavailable`：提示「仅运行中可插话」并刷新。

### 5.3 本地队列的去留

- 支持宿主队列的传输层（`NativeSessionTransport`）：本地 `SessionPromptQueue` 不再参与主会话发送。
- 不支持宿主队列的传输层（fixture、HTTP 兜底）：保留现有本地队列行为，界面不提供插话。
- 传输层通过能力接口声明是否支持宿主队列与插话，界面据此决定是否显示插话入口与宿主队列面板。

## 6. 错误处理

| 情形 | 处理 |
|---|---|
| 提交结果不确定（`PromptOutcomeUnknown`） | 保留草稿，提示后以同一请求编号重试。 |
| 宿主拒绝提交 | 保留草稿，显示宿主返回的错误。 |
| 直接插话时回合恰好结束 | 由 DSH 转为排队条目，面板随状态刷新显示，无需客户端处理。 |
| 队列条目已被取走 | 静默刷新。 |
| 队列转插话时回合已结束 | 提示「仅运行中可插话」并刷新。 |
| `queue` 字段缺失或格式不符 | 视为协议错误，面板显示读取失败与重试，不回退到本地队列。 |

## 7. 测试

- 传输层（模拟 RPC）：`session/prompt` 的 `mode` 与请求编号；`session/updateQueue` 的参数结构；`queue` 字段解析与非法数据拒绝；`busyEnter` 设置读写与未声明时的行为。
- 状态层：宿主队列可用时运行中发送不进入本地队列；长按插话提交 `steer`；宿主错误码对应的提示与刷新。
- 界面：面板显示全部条目；各操作在不同 `placement` 与运行状态下的可用性；「全部插话」；插话节点位于当前回合内且不生成新回合标题；不支持插话的会话不显示插话入口。
- 每条新增断言做负对照：破坏对应实现须使测试变红，恢复后变绿。

## 8. 验收

1. 模拟器（运行环境 0.2.2-rc.3）真实会话：运行中插话被模型在下一步读取；会话日志中的插话事件符合第 4.4 节判定规则。若不符，先修正判定规则与本文档，再实现界面。
2. 运行中排队若干条，重启 App 后队列仍在，并可编辑、删除、转插话。
3. 同一会话在 Web 端可见相同队列，`busyEnter` 设置两端一致。
4. 真机验证须事先征得用户同意。

## 9. 源码依据

- 提交方式与插话：`dsh-api-session-controller/lib/index.js` 的 `prompt`（`request.mode === "steer"` 分支）与 `updateQueue`；队列投影 `queueItems`；状态读取 `readState`。
- 协议声明：`dsh-api-session-controller/lib/typert.host.js`（`mode: 'queue' | 'steer'`、`QueueAction`、`placement`）。
- 界面语义：`dsh-client-ui-conversation/src/client/input/submission-policy.ts`（`resolveSubmitMode`）、`src/submission-settings.ts`（`busyEnter` 默认 `queue`）、`src/client/queue/QueueDock.tsx`（队列操作）、`src/client/contract/records.ts`（`SteeringMessageNode`）。
- 补丁无关性：`patch-steer-android.py` 只移除 `updateQueue` 中 `target !== "next-turn"` 的限制。本设计的直接插话走 `prompt`，队列转插话只针对 `queued`（next-turn）条目，两者均不受该限制影响。

## 10. 不在本次范围

- 跨会话搜索、会话管理、整回合改动汇总等其他移植缺口；
- 会话列表、模型切换、子代理管理的界面重做（后续单独设计）；
- 引擎或运行环境的任何修改。
