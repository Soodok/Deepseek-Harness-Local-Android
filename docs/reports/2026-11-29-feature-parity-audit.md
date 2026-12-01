# DSH Android 原生端功能盘点与移植差距

调查日期为 2026-11-29。基线为 `feat/flutter-native-chat` 的当前工作树，包含 HEAD `411fa453` 之后尚未提交的修改。

## 第一批实施回写

以下盘点表保留调查时的基线。2026-11-29 的实现进度如下。

| 调查项 | 当前分支的行为 | 验收边界 |
|---|---|---|
| 子代理停止 | 一次性和可续聊子会话运行时均可请求停止。控制器等待子会话状态回读或订阅确认结束。 | 运行态、回执、重复点击及拒绝已用模拟宿主和 Flutter 页面验证。 |
| 跨会话待发消息 | 同一宿主内从 A 切到 B 再回 A 可找回队列。支持逐条移除、手动发送、保留附件和提交选项，以及丢回执后用原请求编号重试。 | 当前为内存队列。进程重启恢复、操作宿主已接收的 inbox 条目仍待开发。 |
| 外部文件分享 | Flutter 聊天可从 Android 私有收件目录恢复分享文件，追加到现有输入框附件，由用户决定何时发送。 | 支持单次最多 5 个文件、合计 20 MiB。系统分享面板冷启动和热启动的完整流程待设备验证。 |

## 开始记录

- 上轮提出三个候选方向：跨会话检索、草稿与发送队列反馈、断线和错误恢复操作。三项均待核查，尚未排入开发。
- 已知当前聊天有会话内搜索。需要查明侧栏能否跨会话搜正文、草稿与待发消息的保存边界，以及失败后有哪些可执行操作。
- 本次清单：核对打包宿主及 Flutter 入口，复查 DSH Go 与历史差距清单，核对其他同类产品官方资料，列出覆盖、差距和验收场景。

## 快速结论

- 当前 Flutter 已覆盖日常本机聊天、模型与权限、工具/审批、当前会话搜索、文件交付、草稿恢复以及 15 个原生设置目的地；旧报告中几项“完全没有”的判断已过时。
- 真实高价值缺口集中在跨会话/远程工作：聊天还不能切换远程主机；会话检索/归档管理不完整；当前宿主队列和 Flutter 本地待发队列没有统一生命周期；原生缺工作区文件树、终端和整回合 diff 汇总。
- 另外已定位两个可直接修的流程断点：子代理停止按钮硬关闭；系统分享文件仍送入旧 WebView，而不是 Flutter 输入区。
- DSH Go 仍在 Flutter 原生端缺失的语音、选段引用、整段会话回放分享、自动化及任务面板上覆盖更完整。Android 设备操控、Linux 运行环境和编译工具链是本项目已有能力，不应误记为“未实现”；两端优劣仍要按相同设备、Host/profile 和权限逐项核验。

## 取证范围

| 对象 | 可复查基线 | 用途 |
|---|---|---|
| DSH Android | 工作树 `E:/tmp/wt-flutter-native-chat`，HEAD `411fa4537e237aaa809fee3e0bdf7c00a6b86ea9` | 查生产入口、Flutter 到 Android 或 RPC 的实际调用、已有测试。未提交文件也计入。 |
| DSH Go | 旧报告用 `97635eb8`（11 月 8 日）。本次 `git ls-remote --symref origin HEAD` 返回 `main` 的 `2068c27ec3b9022d18f08adbba4abf9564d905a4`（11 月 29 日）。本地 `git show <提交>:<路径>` 可复查稀疏检出之外的文件。 | 最接近的移动端同类。正文搜索的状态和页面、归档操作、交付文件和通知均复核到新提交。 [固定版本源码](https://github.com/ccch1mneyyy/dsh-Go/tree/2068c27ec3b9022d18f08adbba4abf9564d905a4/app/lib) |
| DSH 官方 | 远端 `master` 回读 `841f76d3c51966375ebed9b25512ebce4ac02079`。官方 Web 指南说明了工作区、代理工具及审批。跨普通会话消息是 Web profile 可选能力，默认关闭，收件回执仅表示已入队。 | 上游文档用来解释能力边界。手机能否直接移植还要检查打包版本、插件和协议。[Web 指南](https://github.com/deepseek-ai/deepseek-harness/blob/841f76d3c51966375ebed9b25512ebce4ac02079/docs/user/guide/index.md) · [会话消息](https://github.com/deepseek-ai/deepseek-harness/blob/841f76d3c51966375ebed9b25512ebce4ac02079/docs/user/session-control.md) |

## 同类产品

| 对照场景 | 对方用户可以做什么 | 我们已有的基础 | 具体差距及成本 |
|---|---|---|---|
| GitHub Mobile + Copilot，手机上发起仓库任务 | 从 Issue 指派给代理，选择仓库及基线分支，查看运行中和历史任务并按状态过滤，要求代理创建 PR。 | Flutter 能选择本机工作目录、新建会话、查看执行过程。 | 未查到从 Issue 建任务、关联分支和 PR、回查合并状态的原生流程。完整移植需仓库授权、任务关联和远端状态同步。先验证团队是否需要从 Issue 开工。[GitHub 官方移动端说明](https://docs.github.com/en/copilot/how-tos/use-copilot-agents/cloud-agent/use-cloud-agent-on-mobile) |
| Claude Code，审阅一次任务产生的代码改动 | 云会话 Changes 面板聚合文件差异，可更换比较分支，把具体行的评论随下一条消息发给代理。 | Flutter 支持单次工具 diff、交付文件预览和按回合回滚。 | 缺会话级变更列表、比较基线和带文件行号的追问入口。第一步可以汇总本次工具报告的差异，仓库级比较再接真实 Git 数据。工具事件仅覆盖可观测到的修改。[Anthropic 官方审阅说明](https://code.claude.com/docs/en/claude-code-on-the-web#review-changes) |
| Claude Code，手机接续电脑上已经运行的会话 | 电脑发出会话链接或二维码，手机打开后能看到同一会话及运行中的子任务。 | 手机已有手动 SSH 和 LAN Web 服务。 | 可比较的产品体验是从手机找回特定远程会话。跨公网配对、身份绑定、会话路由和主机在线状态都需要单独设计。[Anthropic 官方远程控制说明](https://code.claude.com/docs/en/remote-control#connect-from-another-device) |

## 当前产品盘点

### 已有且可走通的主路径

| 产品面 | 当前覆盖 | 边界 |
|---|---|---|
| 设备与引擎 | 项目主 README 列出原生 bionic 与 Linux rootfs、手机编译工具链；设备能力覆盖屏幕/交互、通知、媒体、网络/无线、个人数据、权限及定时动作，并宣称 176 条路由、42 条目录项和 21 个独立开关。 | 这些是项目 README 的产品能力清单，不是本轮逐 API 复测。实际能力受设备、Android 版本、授权和插件 profile 影响；由 Android 宿主/插件实现也不等于 Flutter 聊天内有统一操作页。 |
| Flutter 对话 | 新建/切换本机会话、工作区分组、流式消息、工具进度和编辑 diff、思考内容、审批/问答、模型及推理强度、会话权限、附件、草稿、发送队列、停止、当前对话搜索、消息操作、文件交付、文件预览和恢复错误都有原生入口。 | 搜索只覆盖当前已加载页；队列是当前 ChatController 内的队列。特定审批问题结构不符合原生卡片范围时转 Web。 |
| 设置 | Flutter 已为 models、appearance、instructions、connections、containers、language、plugins、extensions、pet、permissions、diagnostics、backup、update、feedback、about 配置独立路由。入口检查与设置集成测试均存在。 | 这些结论只针对 Flutter 设置。WebView 页面仍有 Android `SettingsActivity` 路径；不应把旧 Web 入口误计成 Flutter 专项页面。 |
| Linux 页面 | 可选 Ubuntu 或 Alpine、查看安装进度、安装/启用并按状态启动或重启引擎；页面没有命令行输入。 | 这是已验证代码意图下的精简安装页，不是完整 Linux 工作区管理器。终端和文件树是另一个产品能力。 |
| 插件、扩展及维护 | 有插件市场、插件控制、扩展目录、健康检查/安装操作、日志诊断、备份、更新、修复、仓库配置及限定范围的配置编辑。 | 旧设置入口或 Android 维护功能仍保留在 Web/原生页面的，属于现有产品能力但不是 Flutter 全部具备。复杂审批卡也保留 Web 兜底。 |

### 主要差距

| 优先级 | 功能与场景 | 当前原生端事实 | 对照与实施边界 |
|---|---|---|---|
| P1 | **聊天直接连接/切换远程主机** | Flutter 的手动 SSH 页面可以运行远程命令，应用也能提供 LAN WebUI；原生聊天会话连接仍由本机 NativeChat 宿主提供，没有发现聊天层面的 SSH/Relay 主机选择和会话切换。 | DSH Go 支持连接电脑或服务器上的 DSH，并继续远端对话；Claude Remote Control 展示了电脑会话与手机接续的另一种形态。需选清楚是托管 SSH、Relay 配对还是两者，否则主机认证、密钥存储、断线和会话所有权范围会失控。 |
| P1 | **会话抽屉搜索及管理** | Flutter 有工作区分组、折叠和当前会话标记，并会按 Host 已回传的 archived 状态隐藏归档行；未发现抽屉内搜索、查看归档、置顶、改名、归档/恢复或从某会话直接分叉的动作。高级维护中已有批量删除，不能笼统说完全不能管理。 | DSH Go 搜索标题、目录及可用的 Host 正文摘要，也呈现归档项和会话操作。打包 DSH 有 `session/search` API 及 SQLite FTS provider，但 Web profile 默认将 provider 设为 `openAt: never`；experimental 搜索 patch 才改为首次搜索时开启。本轮没有发现 Android overlay 启用该 patch，Flutter 也未调用该 RPC。可实现原生入口，但必须在 Flutter 搜索前显式启用/探测 provider，并覆盖未启用与查询失败状态。 |
| P1 | **跨会话草稿和发送队列** | 普通 composer 文本按会话保存；队列对象则保存在当前 controller 的内存中。队列面板最多展示两条和总数，只能发队首，没有编辑、删除、排序或将队列项切换为插话的控件。附件与文本草稿恢复边界也应分别处理。 | DSH Go 的 Host inbox 队列支持查看排队项及更新动作。即使原生先做本地持久队列，也须明确应用重启、会话切换、发送超时和服务端不确定回执下谁是唯一消息所有者，防止重复发送。现有 `session_drafts` / `recovery_actions_integration_test` 已覆盖草稿持久化及重新接回，但不能证明队列落盘。 |
| P1 | **工作区文件树、文件搜索和终端** | 文件交付卡及工具编辑结果可以打开已知路径，SSH 页可以连接后执行命令；未发现 Flutter 原生提供当前 DSH 工作区的浏览器、路径搜索或会话终端。Android 手动 SSH 不等同于会话工作区终端。 | 随包 Web profile 含 workspace files 与 terminal 组件，DSH Go 也有工作区和终端页面。这依赖 Host `workspaceFiles` / terminal 能力及隔离策略；先提供只读文件树和预览比默认开放任意 shell 风险低。 |
| P1 | **整回合改动审阅** | Flutter 能展开单个工具的编辑 diff、预览文件，并通过 turn-rewind 回滚回合；没有发现一页聚合本回合所有文件改动的变更摘要。 | 打包 Web `dsh-client-ui-deliverables` 有 `workspace/changes` 提供的摘要及逐文件比较路由，数据不可用时 Host 返回 404；不能把记录缺失解释成零变更。Claude 的会话 Changes 面板及行级评论是可比较体验。可先接 DSH 已有摘要/差异端点，显示源事件和过期状态，再考虑 Git 分支比较。 |
| P1 | **子代理停止** | Flutter 子代理卡把 `canStop` 固定为 `false`，因此用户无法从该卡停止子代理。 | 当前打包 Host `subagents/interruptByUser` 存在，但 Host 的 `accepted: true` 可表示 idle/已结束目标的无操作受理，不能当作已停止。可达性是窄而明确的缺口；实现应依据子会话实际运行状态展示按钮，并回读状态。 |
| P1 | **从其他 App 分享文件到原生会话** | Android `ShareInboxActivity` 接收文本/单个/多个文件后会拉起旧 `MainActivity`，再由 WebView 把路径填进旧输入框；没有发现发往 Flutter composer 的收件交接。 | 系统分享入口和私有 Inbox 已存在，缺的是将同一待消费队列路由到当前 Flutter 草稿/附件模型，而不是重做 Android MIME 接收。需保留冷启动时文件不丢、文件权限及多文件选择。 |
| P2 | **选段引用与对话元素快速追问** | Flutter 有消息选择/复制及分享，未发现长按文本“引用”后将引用片段放入 composer 的入口，也未发现 Go 式 `@` 文件/其他会话候选菜单。 | DSH Go 在回答上选段引用，文件和会话选择器通过 `@` 插入引用。引用文本编码简单，但 UI 需覆盖部分选择、超长内容截断、会话切换后引用保存及 TalkBack 操作。 |
| P2 | **语音输入** | 设置里有系统语音/语音合成相关页面，但在 Flutter 聊天 composer 未找到录音/语音转文本按钮；设置页面不等于聊天语音输入。 | DSH Go 使用独立语音输入能力。需要评估识别服务、权限、听写取消/确认及离线状态；当前仅能把聊天语音输入标为未发现，不能推断设备本身不支持语音。 |
| P2 | **整段对话导出、回放和分享链接** | Flutter 有单条问答分享预览（复制、保存或系统分享），并可将消息文本导出；未发现整段对话打包、跨设备回放、加密分享链接、分享链接撤销/到期管理。 | DSH Go 文档提供选消息范围、排除思考/工具内容、加密链接、HTML/Markdown/对话包和回放续聊。完整链接能力有加密、敏感信息遮罩、过期删除和副本不可召回等高维护成本；轻量第一步可做显式选择范围的整段 Markdown/离线 HTML 导出。 |
| P2 | **定时任务、后台作业、目标和团队面板** | Flutter 有子代理列表/消息能力和当前轮计划卡；未发现 Flutter 对话可达的 schedule 列表/新建/编辑/立即执行、后台 jobs 列表、Goal 面板或 Agent Team 任务板。 | 当前 APK 打包 Web profile 已声明 Schedule、Jobs、Goal、Agent Team、Trajectory 和 Reference 客户端模块；这是“Web 已有，Flutter 尚未接”的有力信号，但 Host 方法需按对应命名空间和权限逐项核验。可从只读 jobs/schedule 状态页起步。 |
| P2 | **完成/审批/提问通知及准确回到会话** | Android 有任务完成/turn-end 通知，但未找到 Flutter 对审批、提问、完成状态的系统通知全流程，或通知点击后定位具体主机、会话及卡片。 | DSH Go 有完成、失败、审批、提问和会话定位通知。通知需绑定目标会话并确认失效/已答请求行为；现有通知权限及任务通知不能代替这套会话通知语义。 |
| P2 | **高级模型与扩展管理** | Flutter 有模型/provider 编辑和插件商店；未发现自定义模型 `reasoningEfforts` 映射、provider `retryPolicy` 表单，以及 Host Web 允许的任意来源插件安装/细分 entry 开关。 | Host Web profile 能配置这些字段；任意 package/Git/path 安装会扩大供应链风险，优先补 schema 驱动的模型参数，不建议先暴露自由来源安装。 |
| P2 | **审批/问题卡协议覆盖率** | 单一常见审批和问答已有原生组件；限时需前台认领的问题、单请求多问题及部分 intent/本地化 schema 会被标 unsupported 并委托 Web。 | 这是有意设置的安全兜底边界，不应为了“全原生”静默接受未知字段。先统计 Host 真实事件样本，再逐类实现有完整数据回读和拒绝处理的卡片。 |
| P3 | **旧 Web 界面的设置入口** | Flutter 内设置目的地已有 15 个专门页面；但传统 WebView 的设置入口仍可能打开原 Android `SettingsActivity`，同一产品有两套路由外观。 | 这是入口统一性问题，不是 Flutter 缺设置页面。下一步若要消除旧风格，需逐一清点 WebView 顶栏/侧栏/悬浮入口及通知跳转，并明确哪些必须保留原生 Android 管理能力。 |

## 证据索引

以下行号对应本次只读检查的工作树或已固定提交；APK 内 Host/Web 文件与本机展开源码逐字节核对。未发现入口的判断表示检查了 Flutter 路由、bridge/transport 和相关组件，不代表该功能在所有宿主 profile 中都不存在。

| 调查项 | Flutter / Android 端 | Host / DSH Go 对照 |
|---|---|---|
| 远程聊天主机 | `app/src/main/java/app/dsh/mobile/NativeChatActivity.kt:778`；手动 SSH 和连接设置 `flutter_ui/lib/src/ui/manual_ssh_page.dart:1-220`、`flutter_ui/lib/src/ui/settings/settings_detail_pages.dart:1198-1208` | DSH Go 固定提交 `2068c27e`：`docs/guide/zh/03-engine-hosts.md:82-127` |
| 会话查找与组织 | `flutter_ui/lib/src/ui/session_drawer.dart:379-398`；当前会话查询实现 `flutter_ui/lib/src/ui/conversation_search.dart:8-59`；未找到跨会话 `session/search` transport | 打包 Host `dsh-api-session-controller/src/index.ts:295-305`、`src/list.ts:202-293`；默认 Web profile 的 `dsh-web-app/cordis.patch.yml:21-26` 将 provider `openAt` 设为 `never`，实验 patch `dsh-experimental-session-search/cordis.patch.yml:1-15` 改为 `first-search`。APK 有 SQLite provider 包，但本次没发现 Android overlay 启用 experimental patch。DSH Go `app/lib/state/session_search.dart`、`app/lib/ui/shell/session_search_page.dart` |
| 草稿和队列 | 按会话草稿 `flutter_ui/lib/src/state/session_drafts.dart:1-219`；本地队列 `flutter_ui/lib/src/state/chat_controller.dart:328-420`；队列 UI `flutter_ui/lib/src/ui/composer.dart:414-485` | DSH Go `app/lib/state/chat_state.dart:1890-2088`；Host `dsh-api-session-controller/src/index.ts:509-511` 有 `updateQueue` |
| 文件及终端 | 已知文件预览 `flutter_ui/lib/src/ui/file_preview_sheet.dart:6-167`；交付文件 `flutter_ui/lib/src/transport/native_file_delivery_service.dart:136-180` | Web profile `dsh-web-app/cordis.patch.yml:126-136,323-327`；Host `dsh-api-workspace-files/src/index.ts:350`、`dsh-client-ui-sidebar-files/src/client/face.ts:108`、`search-workspace.ts:65` |
| 回合变更 | 工具内编辑 diff `flutter_ui/lib/src/ui/tool_process_card.dart:1629-1665`；回合回滚 `flutter_ui/lib/src/transport/native_action_transport.dart:151-209` | Web 摘要/差异路由 `dsh-client-ui-deliverables/src/present-open.ts:27-34,130-180`；记录过期返回 404 `:130-159` |
| 子代理停止 | `flutter_ui/lib/src/ui/subagent_panel.dart:543` (`canStop: false`) | `dsh-subagent/src/index.ts:497-511` 提供 `interruptByUser`，其 accepted 结果不承诺运行态变化 |
| 外部文件导入 | `app/src/main/java/app/dsh/mobile/ShareInboxActivity.kt:63-84`；目前由 WebView 消费 `app/src/main/java/app/dsh/mobile/MainActivity.kt:4149-4179` | Flutter composer 的附件入口 `flutter_ui/lib/src/ui/composer.dart:145-177` |
| 引用与语音 | Flutter 消息操作 `flutter_ui/lib/src/ui/message_action_bar.dart:75-150`；composer `flutter_ui/lib/src/ui/composer.dart`；本次搜索未找到引用/录音入口 | DSH Go `app/lib/state/composer_quote.dart:1-95`、`app/lib/ui/chat/chat_screen.dart:212-220`；用户指南 `docs/guide/zh/01-chat.md` |
| 分享与回放 | 单问答预览 `flutter_ui/lib/src/ui/chat_shell.dart:539-556`、`flutter_ui/lib/src/ui/share_preview.dart:1-150` | DSH Go `docs/guide/zh/07-sharing.md` |
| 计划、jobs 与团队 | Flutter 设置只有明确列出的 15 个设置目的地 `flutter_ui/lib/src/ui/settings/settings_home.dart:39-57`；当前轮计划卡 `flutter_ui/lib/src/ui/composer_dock.dart:35-98` | 打包 Web profile `dsh-web-app/cordis.patch.yml:126-136,323-327,412-438,494-495` 声明 terminal、schedule、workspace files、team、jobs、goal、trajectory 客户端模块 |
| 通知 | 本地完成通知 `app/src/main/java/app/dsh/mobile/TaskReportNotifier.kt:18-77`；引擎 turn/end 处理 `app/src/main/java/app/dsh/mobile/engine/AgentBridge.kt:247-329` | DSH Go `app/lib/state/notify_state.dart:13-142`、`app/lib/ui/notify/chat_alert_host.dart:93` |
| 模型与扩展细项 | Flutter 写模型设置 `flutter_ui/lib/src/transport/native_settings_service.dart:201-260`；商店入口 `flutter_ui/lib/src/ui/settings/store_settings_pages.dart:964-980` | Host Web `dsh-client-ui-settings-models/src/client/ProviderEditor.tsx:595`、`ModelReasoningEfforts.tsx:123`、`dsh-client-ui-plugin-manager/src/client/manager-store.ts:870,1267` |
| 审批边界和设置 | 交互回退条件 `flutter_ui/lib/src/transport/native_interactions.dart:793-889`；15 项路由 `flutter_ui/lib/src/ui/settings/settings_home.dart:39-57`；入口契约测试 `app/src/test/flutter-settings-entrypoints.mjs:1-55` | Host/Web 审批组件由打包 `dsh-client-ui-approval` 提供；系统权限仍由 Android 授权。 |

## 已过时或需修正的旧判断

- 11 月 24 日报告称 Flutter 没有会话内搜索；当前工作树已有当前会话搜索栏、消息和工具摘要命中高亮、命中切换/定位、回到最新，并有测试。未补的是跨会话正文检索。
- 旧报告称 Flutter 缺少断线和错误操作；当前已有退避重连、可操作连接异常、针对失败类型的重试/打开设置/复制诊断，以及独立的草稿恢复入口。仍可比较的是 Go 的失败原消息“重发/继续”语义，而不是说 Flutter 完全没有恢复。
- 草稿已经有会话级文本持久化与恢复测试；发送队列不是同一件事，当前仍是控制器内队列。
- Flutter 有按回合回滚和编辑、单工具 diff、交付文件预览/分享，以及单条问答分享；不可把这些扩大描述为“没有回滚/文件分享”，也不可把它们说成“已经有 Git 工作区总览/整段加密分享回放”。
- Flutter 设置目的地、Linux 两发行版选择、无命令安装页和多个设置专项页面均已有代码/测试。旧 WebView 入口仍存在，只影响从哪些入口进入，不改变 Flutter 页面本身的覆盖事实。

## 推荐推进次序

1. 先补窄而明确的功能/回归：子代理停止的运行态识别；外部文件送入 Flutter composer；当前队列的持久化与可移除操作。三者各自写边界测试，避免把 Host `accepted` 或本地内存队列误当成已持久交付。
2. 决定远程聊天主机策略，再做 Host/Flutter 主机模型。远程主机是 DSH Go 的核心能力差异，但触及身份、密钥和会话隔离，不宜只加一个主机选择菜单。
3. 利用已打包的 session-query provider 实现跨会话搜索；当前 Web 默认 `openAt: never`，需为原生搜索显式采用懒启用策略，并让 UI 能检测 provider 未装/未启用。随后再做归档查看和会话管理，不用只按标题过滤冒充正文搜索。
4. 增加工作区文件树/终端及整回合变更摘要，利用当前 Host profile 已有接口并设置只读/授权边界。
5. 根据实际用户频次再做语音输入、引用追问、整段回放分享、定时任务、jobs/team 面板；每项分别验证 DSH Host RPC、手机权限和数据生命周期。

## 验证与未验证边界

- 只读核验现有 release APK：`output-metadata.json` 为 `1.6.0-beta.177` / code `552`；包内 DSH CLI 与 Web frontend `package.json` 均为 `0.2.2-rc.2`。这是工作树已有产物，不是本轮构建结果。
- DSH Go `main` SHA 由 `git ls-remote --symref origin HEAD` 取得为 `2068c27ec3b9022d18f08adbba4abf9564d905a4`；官方 Harness master 为 `841f76d3c51966375ebed9b25512ebce4ac02079`。调查内容固定在提交，避免滚动分支造成差异。
- 本轮运行 `node --test app/src/test/flutter-settings-entrypoints.mjs app/src/test/startup-critical-path.mjs`：6 pass、0 fail；运行回滚/分享插件契约 `node --test docs/reports/2026-11-17-conversation-parity-plugin-test/core.test.mjs docs/reports/2026-11-17-conversation-parity-plugin-test/client.test.mjs`：46 pass、0 fail。
- 尝试执行 8 个相关 Flutter 测试文件，但当前 shell 的 `PATH` 中没有 `flutter` 命令，测试未启动。未编译 APK、未安装或操作设备。前述 Node 契约测试通过不能替代 Flutter UI 测试或真机验收。
- 未穷举 176 条 Android 设备能力逐项是否都能从 Flutter 原生触达；未确认每一台设备/API 组合、所有可选市场插件或用户实际启用的 profile patch。模块声明/源码方法不能替代运行时授权和终端功能验证。
