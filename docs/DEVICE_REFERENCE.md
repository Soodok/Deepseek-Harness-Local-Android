# Android 设备接口与能力开关

[项目首页](../README.md) · [文档目录](README.md) · [权限与可用范围](CAPABILITY_MAP.md)

以下是按版本记录的接口快照。在工作区执行 `dev` 查看可用目录，`dev api GET /dev/help` 查看参数和限制。接口存在不代表已获得对应的系统权限。

以下是按分组列出的全部能力。前七组对应 `GET /dev/help` 的自描述目录（**42 条目录项 / 36 个唯一路径**），另附几个目录之外但真实存在的路由（`/dev/help`、`/dev/perms/status`、`/dev/perms/revoke`）。

### 感知（5 项）

| 端点 | 能力 |
|---|---|
| `GET /dev/status` | 设备总览：电量 / 温度 / 音量 / 屏幕 / 内存 / 网络 / 前台应用 |
| `GET /dev/ping` | 桥与无障碍是否在线（最快的一次健康检查） |
| `GET /dev/sensors` | 传感器读数：`type=accel\|gyro\|light\|proximity\|step\|magnet\|pressure` |
| `GET /dev/notifications` | 当前通知列表（需通知使用权），`limit=20` |
| `GET /dev/media` | 当前媒体会话：标题 / 艺术家 / 进度 / 播放状态 |

### 个人数据（4 项，各自独立授权）

| 端点 | 能力 |
|---|---|
| `GET /dev/calendar` | 查日程，`from` / `to` 为毫秒时间戳 |
| `GET /dev/contacts` | 搜通讯录，`q=<关键词> limit=20` |
| `GET /dev/sms` | 读短信，`q=<关键词> limit=20` |
| `GET /dev/calls` | 通话记录，`limit=20`（需 `READ_CALL_LOG`） |

### 控制（6 项）

| 端点 | 能力 |
|---|---|
| `POST /dev/control` | `op=wifi\|bt\|volume\|brightness\|torch\|vibrate`；WiFi / 蓝牙在 Android 10+ 会返回 `user_confirmation_required` |
| `POST /dev/clipboard` | 剪贴板读写 |
| `POST /dev/media` | 媒体控制：`op=play\|pause\|toggle\|next\|previous\|stop\|seek\|volume\|stream-volume` |
| `POST /dev/sms` | 打开短信发送界面（**不直接发送**，由用户确认） |
| `POST /dev/notify-reply` | 代用户回复可回复的通知（RemoteInput） |
| `POST /dev/calendar` | 新增日程 |

### 调度（3 项）

| 端点 | 能力 |
|---|---|
| `POST /dev/remind` | 建定时提醒，`in_seconds=` 或 `at=<ISO8601>`，`repeat={"kind":"once\|daily\|weekday"}`；不依赖网络，重启后仍在 |
| `GET /dev/remind-list` | 列出全部提醒 |
| `POST /dev/remind-cancel` | 取消提醒 |

### 底层射频与感知扩展（16 项）

| 端点 | 能力 | 需 Root |
|---|---|:---:|
| `POST /dev/bt` | 蓝牙底层：`op=status\|enable\|disable\|scan\|advertise\|connect\|services\|read\|write\|rfcomm\|log`；`log` 支持 `format=binary` 解析 HCI 抓包 | 部分 |
| `POST /dev/wifi-radio` | WiFi 底层：`op=status\|scan\|enable\|disable\|link\|capture` | 抓包需 |
| `POST /dev/net` | 按 App（UID）查流量 / 断网；查询不需 root，封锁需 | 封锁需 |
| `POST /dev/ble` | 手机当 BLE 外设（GATT Server），别的设备连上来读写你开放的特征值 | |
| `POST /dev/bt-hid` | 手机冒充蓝牙键盘控制别的设备（HID Device，部分 OEM 会拦） | |
| `POST /dev/pulse` | 通过振动传递摩斯电码：不用亮屏、不出声就知道结果 | |
| `GET /dev/context` | 上下文总线：时间 / 屏幕 / 锁屏 / Doze / 电池 / 网络 / 前台应用 / 通知概况 + `should_nudge` | |
| `POST /dev/nudge` | 主动提醒闸门：静音时段 / 息屏 / 锁屏 / Doze / 同一 key 的 30 分钟冷却，命中任一条件即拒，并回报具体原因 | |
| `POST /dev/hand` | 「AI 的手」可视化：`op=tap\|path\|clear\|hide\|status\|debugbg` | |
| `GET /dev/notify-digest` | 通知摘要：按 App 聚合计数 + 最近一条的时间（**不返回正文**） | |
| `POST /dev/scene` | 传感器场景推断：dark / covered / outdoor / still / moving / walking / running / altitude_change | |
| `POST /dev/screenwatch` | 屏幕变化检测：只回 `changed_ratio` / `mean_delta` / 变化网格，**不存视频也不存图** | |
| `POST /dev/doze` | 电池优化白名单自助：`op=add\|remove\|list`，并回报是否真的生效 | |
| `GET /dev/nfc` | NFC 硬件状态：硬件是否存在 / 系统是否开启 / 前台读标签是否已启动 | |
| `POST /dev/nfc` | NFC 前台读标签（NDEF 文本与原始字节）；**无刷写、无卡模拟** | |
| `POST /dev/geofence` | 地理围栏：`op=list\|add\|remove\|clear` | |

### 屏幕与交互（6 项）

| 端点 | 能力 |
|---|---|
| `POST /dev/dialog` | 弹窗检测：用几何判据（底部成对按钮）找出系统弹窗与安全按钮 |
| `POST /dev/verify` | 校验某个动作是否真的生效（前后屏幕对比），`expect=` / `gone=true\|false` / `timeout_ms=` |
| `GET /dev/record` | 录屏状态：是否拿到授权 / 是否正在录屏 / 已录多久 |
| `POST /dev/record` | 屏幕录制；`op=audio` 时用 `AudioPlaybackCaptureConfiguration` 录制其他 App 的音频 |
| `GET /dev/hid` | 虚拟 HID 设备状态：创建状态 / 设备类型 |
| `POST /dev/hid` | 虚拟 HID 设备：注册真实外设键盘 / 鼠标 / 多媒体键并注入按键；`op=status\|create\|key\|tap\|text\|mouse\|destroy` |

### 权限自助（2 项，另含 revoke 子路由）

| 端点 | 能力 |
|---|---|
| `GET /dev/perms` | 权限总览：声明数 / 已获授权数 / 尚缺数（另有 `GET /dev/perms/status` 看进度详情） |
| `POST /dev/perms` | 授予权限，body `{"force":true}` |
| `POST /dev/perms/revoke` | 撤销指定权限，body `{"perms":[...]}` |

### 扩展与诊断（1 项）

| 端点 | 能力 |
|---|---|
| `GET /diag` | 桥自诊断：端口 / token / 无障碍 / 各能力开关 |

### 21 个独立能力开关

每项能力都要用户单独授权，默认全关。开关保存在 `capabilities` 偏好设置中，键名前缀为 `cap.`：

| 开关 | 覆盖能力 |
|---|---|
| `status` | 设备总览、上下文总线 |
| `sensor` | 传感器读数、场景推断 |
| `notify` | 主动提醒（nudge） |
| `notify_read` | 通知列表、通知摘要 |
| `notify_action` | 代用户回复通知 |
| `clipboard` | 剪贴板读写 |
| `control` | 硬件开关、振动、Doze 白名单、弹窗检测、动作校验、「AI 的手」 |
| `wifi` | WiFi 底层 |
| `bt` | 蓝牙底层、BLE 外设、蓝牙 HID |
| `sched` | 定时提醒 |
| `media` | 媒体会话读写 |
| `personal_calendar` | 日历读写 |
| `personal_contacts` | 通讯录 |
| `personal_sms` | 短信读写 |
| `personal_calls` | 通话记录 |
| `personal` | 个人数据总开关 |
| `rf` | NFC、地理围栏 |
| `screen_capture` | 屏幕变化监控、录屏 |
| `hid` | 虚拟 HID 设备 |
| `net` | 按 UID 查流量与断网 |
| `root` | 系统级门脚本 |

### 33 个门脚本

门脚本是给 AI 直接调用的命令行入口，比 `dev api` 更省 token、更适合脚本化：

| 门脚本 | 用途 |
|---|---|
| `dev` | 统一自描述入口：能力目录、用法、执行、直调 API、查路由表 |
| `scr` | 屏幕脚本：dump / shot / tap / input / swipe / key / find / changed / batch |
| `loop` | 本地闭环执行器：多步计划一次下发，`PICK → ACT → VERIFY → RETRY` |
| `fast` | 无障碍操作期间的「思考开关」，临时关掉干扰 |
| `root` | 系统级 19 个子命令：`info` `ps` `kill` `cat` `ls` `rm` `undo` `cp` `mv` `chmod` `chown` `prop` `svc` `pm` `settings` `net` `mount` `journal` `exec` |
| `hid` | 虚拟 HID 一次性执行器：`probe` / `create` / `tap` / `text` / `key` / `mouse` |
| `mcp` | 设备 MCP server（stdio JSON-RPC）：`serve` / `list` / `selftest` / `probe` |
| `psx` | 列进程 |
| `killx` | 按 pid 或名称模式结束进程 |
| `say` | 朗读文本 |
| `media` | 控制当前正在播放的媒体 |
| `notify` | 发通知 |
| `notify-reply` | 代用户回复一条可回复的通知 |
| `remind` | 定时提醒 |
| `bt-radio` | 蓝牙应用层：扫描 / 广播 / GATT / RFCOMM |
| `wifi-radio` | WiFi 底层（基于 `iw`）：扫描（含隐藏 SSID）/ 链路 / 抓包 |
| `device-control` | 硬件开关 |
| `device-status` | 一次性设备快照 |
| `device-ping` | 最快的健康检查（桥 + 无障碍） |
| `dev-calendar` / `dev-clip` / `dev-contacts` / `dev-sms` / `dev-phone` | 个人数据各端点 |
| `dev-dialog` / `dev-verify` | 弹窗检测与动作校验 |
| `dev-geofence` / `dev-nfc` | 地理围栏与 NFC |
| `dev-record` / `dev-sensors` | 录屏与传感器 |
| `getperm` / `grantperm` / `revokeperm` | 权限查询、授予、撤销（只读 / 需 Root） |
| `_dsh_http.sh` | 公共库：用 bash 内建 `/dev/tcp` 实现 HTTP 客户端，不是独立入口 |

### 21 个动作原语

`loop` 执行器支持的完整动作集：

`tap` `tap_text` `double_tap` `long_press` `swipe` `drag` `pinch` `input` `key` `launch` `intent` `scroll` `scroll_find` `scroll_collect` `set_switch` `collect` `repeat` `repeat_until` `back_to` `sleep` `noop`
