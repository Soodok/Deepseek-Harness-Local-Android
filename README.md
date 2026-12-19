# ![DSH Mobile · DeepSeek Harness for Android · 在手机上完成桌面级工程](docs/promo/local-build-zh.png)

<h3 align="center">多数同类项目把精力放在界面和移植上。<br>DSH Mobile 补的是另外两件事：<b>手机上的完整编译环境</b>，以及 <b>Agent 对手机本身的操控</b>。</h3>

<p align="center">
  <b>原生启动 2.3 秒 · Linux 容器端到端 1.33 秒 · 进 Linux 跑一条命令 2.4 ms<br>
  20 套工具链 · 手机上编出签名 APK · 176 条设备路由 · 免 Root</b><br>
  <sub>启动：一加 15T / Android 16 实测，见<a href="docs/STARTUP_MEASUREMENT.md">引擎启动实测</a> · 2.4 ms：同机 OPPO PLZ110 / Android 16 对照，见<a href="docs/LOCAL_ENGINEERING.md">同机对照</a> · 路由数以 <code>dev raw</code> 实时输出为准</sub>
</p>

<p align="center">
  <b><a href="https://github.com/Soodok/Deepseek-Harness-Local-Android/releases/latest">下载 Android 稳定版</a></b> ·
  <a href="#性能">性能</a> ·
  <a href="#编译环境">编译环境</a> ·
  <a href="#手机操控">手机操控</a> ·
  <a href="#安装">安装</a> ·
  <a href="docs/README.md">文档</a><br>
  <sub>简体中文 · <a href="README_EN.md">English</a> · <a href="README.de.md">Deutsch</a></sub>
</p>

[![Downloads](https://img.shields.io/github/downloads/Soodok/Deepseek-Harness-Local-Android/total?style=for-the-badge&label=downloads&color=2563eb)](https://github.com/Soodok/Deepseek-Harness-Local-Android/releases)
[![Stars](https://img.shields.io/github/stars/Soodok/Deepseek-Harness-Local-Android?style=for-the-badge&color=f59e0b)](https://github.com/Soodok/Deepseek-Harness-Local-Android/stargazers)
[![Release](https://img.shields.io/github/v/release/Soodok/Deepseek-Harness-Local-Android?style=for-the-badge&color=16a34a)](https://github.com/Soodok/Deepseek-Harness-Local-Android/releases/latest)

[![CI](https://github.com/Soodok/Deepseek-Harness-Local-Android/actions/workflows/android-build.yml/badge.svg)](https://github.com/Soodok/Deepseek-Harness-Local-Android/actions/workflows/android-build.yml)
![Platform](https://img.shields.io/badge/Platform-Android%208.0%2B%20~%2016-3ddc84?logo=android&logoColor=white)
[![Telegram](https://img.shields.io/badge/Telegram-Join_group-26A5E4?logo=telegram&logoColor=white)](https://t.me/+4VN3pYyH6i8yNDA1)
[![Afdian](https://img.shields.io/badge/%E7%88%B1%E5%8F%91%E7%94%B5-%E8%B5%9E%E5%8A%A9%E4%BD%9C%E8%80%85-946ce6?style=for-the-badge&logo=heart&logoColor=white)](https://afdian.com/a/114514soodok)

---

## 性能

### 原生冷启动

| 场景 | 设备 | 冷启动到引擎就绪 |
|---|---|---|
| 真机实测 | 一加 15T（Android 16） | **2.3 秒** |
| 真机实测，5 轮中位 | OPPO PLZ110（Android 16） | **3.79 秒**（3.38 ~ 4.37 秒） |
| 主流中端 | 各品牌 Android | **5 ~ 6 秒** |
| 低内存设备 | 紫光展锐手表（3 GB 内存） | **13 秒** |
| 模拟器 | x86_64 / 2.5 GB | **2.2 ~ 2.7 秒** |

<sub>口径：从系统 `Start proc` 到引擎健康检查通过，不含 WebView 首屏。测量脚本与逐轮原始数据见 [docs/STARTUP_MEASUREMENT.md](docs/STARTUP_MEASUREMENT.md)。</sub>

### Linux 容器

| 指标 | 实测 |
|---|---|
| 从零到进 Linux 到引擎就绪，端到端中位 | **1.33 秒**（容器层占 0.8%） |
| 容器启动 | **31 ms** |
| Alpine 冷启 / Ubuntu 冷启 | 0.1 秒级 / 2.6 ~ 4.2 秒 |

同机横向对照（OPPO PLZ110 / Android 16 / 内核 6.12.38，见[同机对照](docs/LOCAL_ENGINEERING.md)）：

| 指标 | `dsh_alpine`（免 Root） | `chroot`（需 Root） | `proot`（免 Root） |
|---|---|---|---|
| 进 Linux 跑一条命令 | **2.4 ms** | 1.6 ms | 19 ~ 33 ms |
| 跑引擎时内存 | 180 ~ 186 MB | 181 ~ 187 MB | — |
| 文件 IO | 约 **30 倍**于 `proot` | — | 基准 |
| syscall | **2.7 倍**于 `proot` | — | 基准 |

比 `proot` 快 8 ~ 14 倍，与需要 Root 的 `chroot` 只差约 1 ms；loader 自身 RSS 1.8 MB。

---

## 编译环境

**20 套工具链，扩展中心一键安装。** Java / Android 链能在手机上直接打出签名 APK。

| 分类 | 工具链 | 提供的二进制 |
|---|---|---|
| C / C++ | Clang / LLVM | `clang` `clang++` `make` |
| JVM | OpenJDK 17 | `java` `javac` `jar` |
| Android 构建 | android-buildtools | `aapt` `aapt2` `apksigner` `gradle` `d8` |
| 构建系统 | CMake | `cmake` |
| Rust | Rust | `rustc` `cargo` |
| Go | Go | `go` `gofmt` |
| Python | Python | `python3` `pip3` |
| 其他语言 | Ruby / PHP / Lua / Perl | `ruby` `gem` `php` `lua` `perl` |
| 版本控制 | Git | `git` |
| 打包 | Archivers | `zip` `unzip` `xz` |
| 媒体 | FFmpeg / ImageMagick | `ffmpeg` `ffprobe` `magick` `convert` |
| 数据库 | SQLite | `sqlite3` |
| 远程 | OpenSSH / ADB | `ssh` `scp` `adb` `fastboot` |
| 本地推理 | llama.cpp | `llama-server` `llama-cli` `llama-embedding` |
| 编辑 | Vim | `vim` |

另有逆向分析（radare2、jadx、binwalk）、组网（tailscale、wireguard、frp）、调试（gdb、strace、valgrind）等能力包。

克隆仓库、跨文件修改、跑测试、起本地服务并在应用内通过 `127.0.0.1` 预览，全部在手机本地完成，不需要电脑、Root 或 Termux。适配记录见 [LOCAL_ENGINEERING](docs/LOCAL_ENGINEERING.md#三条编译链都在这台手机上跑通)。

### 运行环境

| 你要跑的 | 用哪个环境 |
|---|---|
| 常规 Node / Python / Go / Rust / C 工具链 | 原生 bionic |
| 只发布 glibc 构建的预编译 CLI | Ubuntu（`apt` 装依赖） |
| `apk add` / `apt install` 装系统软件 | Alpine 或 Ubuntu |
| jemalloc / libnuma 这类 glibc 专有库 | Ubuntu（glibc 2.39） |

| 发行版 | libc | 包管理器 | 来源 |
|---|---|---|---|
| Alpine 3.22 | musl | `apk` | APK 内置，离线可用 |
| Ubuntu 24.04 base | glibc 2.39 | `apt` | 首次联网下载 |

三种环境共用同一份工作区和配置，切换不需要重装。

---

## 手机操控

**1354 项权限声明 · 176 条 HTTP 路由 · 21 个独立能力开关**<br>
<sub>数量随版本变化，以 `dev raw`、`GET /dev/help` 的实时输出为准。开关默认全部关闭，逐项由用户授权。</sub>

| 能力 | 说明 |
|---|---|
| **读屏 + 操作** | 无障碍节点树、截图、OCR；点按 / 长按 / 滑动 / 拖拽 / 双指缩放 / 输入，执行后自动校验结果 |
| **操作可视化** | 在屏幕上实时标出 AI 即将点击的位置 |
| **虚拟硬件** | 注册键盘 / 鼠标 / 多媒体键输入设备（Root） |
| **按应用断网** | 按 App UID 查流量、单独切断某个应用的网络（Root） |
| **蓝牙** | 扫描、GATT、RFCOMM；手机当 BLE 外设，或当蓝牙键盘控制其他设备 |
| **通知** | 读取、聚合摘要、直接回复 |
| **传感器** | 加速度 / 陀螺仪 / 光线 / 距离 / 计步 / 磁场 / 气压，场景推断 |
| **个人数据** | 日历 / 联系人 / 短信 / 通话记录，四项独立授权 |
| **设备控制** | WiFi / 蓝牙 / 音量 / 亮度 / 手电筒 / 振动 / 媒体 / 定时提醒 / 地理围栏 / NFC 读标签 |
| **系统层** | Root 模式下进程、文件、属性、服务、包管理、挂载、日志的全套命令 |

完整清单：[设备能力清单与开关](docs/DEVICE_REFERENCE.md) · [权限与可用范围](docs/CAPABILITY_MAP.md) · [无障碍服务与操作验证](docs/ACCESSIBILITY.md)

<details>
<summary><b>完整能力总览</b></summary>

| 层面 | 能力 |
|---|---|
| **看** | 无障碍节点树（含坐标 / 角色 / 可点性）、截图（不弹 MediaProjection 授权框）、OCR 兜底、帧差判断、屏幕变化监控 |
| **动** | 点按 / 长按 / 双击 / 滑动 / 拖拽 / 双指缩放 / 输入 / 按键 / 启动 App / 构造 Intent / 滚动查找 / 滚动收集 / 等待 / 条件分支 |
| **闭环** | 21 个动作原语组成的 `PICK → ACT → VERIFY → RETRY` 执行器；失败时换锚点、换动作、换路径，并把失败证据（候选列表、截图、原因）交回决策层 |
| **操作可视化** | `dev hand` 在屏幕上画出 AI 即将点击的点：绿 = 点击 / 橙 = 长按 / 蓝 = 滑动，2.5 秒淡出，不吃触摸事件 |
| **感知** | 电量 / 温度 / 音量 / 内存 / 网络 / 前台应用 / 加速度 / 陀螺仪 / 光线 / 距离 / 计步 / 磁场 / 气压 |
| **上下文** | `dev context` 一次返回时间 + 屏幕 + 锁屏 + Doze + 电池 + 网络 + 前台应用 + 通知概况 + 该不该打扰 |
| **个人数据** | 日历 / 联系人 / 短信 / 通话记录（**四项独立授权**） |
| **通知** | 列表 / 聚合摘要 / **直接回复（RemoteInput）** |
| **控制** | WiFi / 蓝牙 / 音量 / 亮度 / 手电筒 / 振动 / 媒体会话 / 定时提醒 / 地理围栏 / NFC 读标签 |
| **射频** | 蓝牙扫描 + 广播 + GATT + RFCOMM、手机当 BLE 外设、手机作为蓝牙键盘、HCI 二进制日志解析、WiFi 链路与抓包 |
| **网络** | 按 App UID 查流量、**按 UID 插防火墙规则断网**（只断目标应用，不断自己） |
| **虚拟硬件** | 通过 `/dev/uhid` 以输入设备身份注册键盘 / 鼠标 / 多媒体键 |
| **系统层** | `root` 门脚本提供 19 个子命令：进程 / 文件 / 属性 / 服务 / 包管理 / 设置 / 网络 / 挂载 / 日志 / 任意命令 |

</details>

### 三档运行模式

| 模式 | 引擎身份 | 能做什么 |
|---|---|---|
| **普通** | App 沙箱身份 | 工作区、文件、Shell、Node、PTY、插件、多数常规 Android 能力 |
| **Shizuku** | App 身份 + shell 桥 | `dumpsys` / `cmd` / `pm` / `am`、部分系统操作 |
| **Root** | uid 0 | `/dev/uhid` 虚拟输入、UID 级防火墙、Doze 白名单、系统级进程与文件、底层射频 |

**Root 模式下的四条自律**（项目自行设定的约束，不是系统限制）：

1. `rm` / `exec` / `prop set` / `pm uninstall` **默认 dry-run**，必须显式传 `confirm=1` 才执行。
2. 关键进程保护：对 `init` / `zygote` / `zygote64` / `system_server` / `surfaceflinger` / `servicemanager` / `logd` / `vold` / `netd` 的操作一律拒绝。
3. `rm` 不真删：移进隔离区 `/data/local/tmp/dsh-root-trash/<batch>/`，`root undo <batch>` 可恢复。
4. **绝不修改 SELinux 策略**：可执行代码里不存在 `setenforce` / `supolicy` / `magiskpolicy` / `sepolicy-inject`。

---

## 路线对照

各路线的取舍不同，下表对比的是能力侧重，不是排名。界面成熟度、移植覆盖面和生态规模上，已有同类项目做得比我们好。

| | 轻量聊天型移植 | 手工搭 Linux 环境 | `proot` 容器 | **DSH Mobile** |
|---|---|---|---|---|
| 强项 | 上手快、界面轻 | 环境完整、可控性高 | 免 Root 跑 Linux 的成熟方案 | 编译环境 + 手机能力同时具备 |
| 需要 Root | 否 | 否 | 否 | 否（要 Root 时有完整通道） |
| 需要额外 Linux 环境 | 否 | 是 | 常需要 | 否 |
| 原生启动 | 轻量场景更快 | 分钟级 | 十几秒起 | 2.3 秒<sup>1</sup> |
| 容器启动 | 不适用 | 分钟级 | 需完整 rootfs | 1.33 秒端到端（容器层 0.8%） |
| 免 Root 容器性能 | — | 不适用 | 19 ~ 33 ms/命令<sup>2</sup> | 2.4 ms/命令<sup>2</sup> |
| 手机端编译 C / C++ | 通常不做 | 有 | 有 | 有 |
| 手机端编译 Java / APK | 通常不做 | 部分 | 部分 | 有（JDK 17 + gradle + aapt2 + apksigner） |
| glibc 兼容 | 无 | 是 | 是 | 容器可选（Alpine + Ubuntu 双 rootfs） |
| 手机能力接入 Agent | 以界面为主 | 需自己写 | 需自己写 | 176 路由 / 42 目录 / 21 开关 |
| Root 级能力 | 无 | 需外挂 | 需外挂 | 19 个子命令 + 四道自律 |
| 装完即用 | 是 | 否 | 否 | 是 |

<sub><sup>1</sup> 一加 15T / Android 16，见[引擎启动实测](docs/STARTUP_MEASUREMENT.md)。<sup>2</sup> 同机 OPPO PLZ110 / Android 16 对照，见[同机对照](docs/LOCAL_ENGINEERING.md)。更完整的路线对比见 [docs/android-agent-routes.zh.md](docs/android-agent-routes.zh.md)。</sub>


<p align="center">
  <img src="docs/promo/native-sessions.png" width="30%" alt="按工作区浏览会话并搜索标题">
  <img src="docs/promo/native-models.png" width="30%" alt="按提供商搜索模型并选择推理强度">
  <img src="docs/promo/native-devices.png" width="30%" alt="在本机和已连接设备之间切换，查看连接状态">
</p>

<p align="center"><sub>工作区与会话　·　模型与推理强度　·　设备切换<br>开发版界面，使用示例数据。</sub></p>

---

## 安装

**运行条件：Android 8.0+，64 位 ARM（`arm64-v8a`）。** 模型不在 APK 里，推理走你配置的 API 或模型服务，需要联网。

从[发布页](https://github.com/Soodok/Deepseek-Harness-Local-Android/releases/latest)的 **Assets** 选包（体积以发布页为准，详见[选择安装包](docs/GETTING_STARTED.md#选择安装包)）：

| 包 | 说明 |
|---|---|
| **完整包** `arm64-v8a-release.apk` | 运行时预置，装完即用，断网可启动。推荐 |
| 简单包 `-noruntime.apk` | 安装包小，首次启动联网下载运行时 |
| 模拟器包 `x86_64` | 供 x86_64 模拟器使用 |

首次启动：选运行模式 → 等运行时就位 → 配置模型 API Key 或登录 → 选工作区。验证编译环境（先从扩展中心装 Clang）：

```text
新建 hello.c，输出 Hello from Android。用 clang 编译成 hello 并运行，把命令、退出码和输出发给我。
```

预期输出 `Hello from Android`，退出码 `0`。[复核步骤](docs/GETTING_STARTED.md#试一次本地编译)

| 运行模式 | 说明 |
|---|---|
| **普通** | 不需要 Root，引擎、编译、文件和多数常规能力都可用 |
| Shizuku | 增加 `dumpsys` / `cmd` / `pm` / `am` 等系统操作 |
| Root | 开放系统级能力：虚拟输入、按应用断网、系统进程与文件 |

**无障碍需手动开启：** 系统设置 → 无障碍 → `DSH Screen Tap`，Android 13+ 还需确认「允许完全控制设备」。App 无法静默开启。

**Linux 环境可选：** 设置里切到 Linux 模式，Alpine 离线部署，Ubuntu 首次下载约 30 MB。

---

## 广告 · Infistar 无限星河AI

> 以下是一则广告。DSH Mobile 不绑定任何模型服务商，不用它，所有功能照常可用。

<a href="https://www.infistar.cc/register?aff=DEEPSEEKHARNESSL&amp;ref_source=link"><img src="docs/promo/infistar-zh-2x1-DSH-Mobile.png" alt="Infistar 无限星河AI 广告" width="420"></a>

还没有顺手的第三方 API？按 Infistar 的介绍，用一个 API Key 就能接入 Claude、GPT、Gemini、Grok、DeepSeek 等模型。

- **注册**：[通过推广链接注册 Infistar](https://www.infistar.cc/register?aff=DEEPSEEKHARNESSL&ref_source=link)（链接带推广参数）。注册赠额等活动以服务商页面的规则为准，本项目不保证额度，也不保证到账。
- **使用预设**：支持该预设的原生版本，打开「设置 → 模型配置 → Infistar 无限星河AI」，选择「预填配置」，核对服务地址后填入该站的 API Key，发现模型并保存。
- **不是必选项**：也可以在模型配置里接入其他服务，或登录你自己的模型服务。API 使用、数据处理和计费规则由你选择的服务商决定。

---

## 完整能力清单

按分组列出的端点、能力开关、门脚本和动作原语，整理自较早版本的说明。端点和开关会随版本增减，**以 `dev` / `dev raw` 的实时输出和[设备能力清单与开关](docs/DEVICE_REFERENCE.md)为准。**

<details>
<summary>端点清单</summary>

**感知**

| 端点 | 能力 |
| --- | --- |
| `GET /dev/status` | 设备总览：电量 / 温度 / 音量 / 屏幕 / 内存 / 网络 / 前台应用 |
| `GET /dev/ping` | 桥与无障碍是否在线（最快的一次健康检查） |
| `GET /dev/sensors` | 传感器读数：`type=accel\|gyro\|light\|proximity\|step\|magnet\|pressure` |
| `GET /dev/notifications` | 当前通知列表（需通知使用权），`limit=20` |
| `GET /dev/media` | 当前媒体会话：标题 / 艺术家 / 进度 / 播放状态 |

**个人数据**（各自独立授权）

| 端点 | 能力 |
| --- | --- |
| `GET /dev/calendar` | 查日程，`from` / `to` 为毫秒时间戳 |
| `GET /dev/contacts` | 搜通讯录，`q=<关键词> limit=20` |
| `GET /dev/sms` | 读短信，`q=<关键词> limit=20` |
| `GET /dev/calls` | 通话记录，`limit=20`（需 `READ_CALL_LOG`） |

**控制**

| 端点 | 能力 |
| --- | --- |
| `POST /dev/control` | `op=wifi\|bt\|volume\|brightness\|torch\|vibrate`；WiFi / 蓝牙在 Android 10+ 会返回 `user_confirmation_required` |
| `POST /dev/clipboard` | 剪贴板读写 |
| `POST /dev/media` | 媒体控制：`op=play\|pause\|toggle\|next\|previous\|stop\|seek\|volume\|stream-volume` |
| `POST /dev/sms` | 打开短信发送界面（不直接发送，由用户确认） |
| `POST /dev/notify-reply` | 代用户回复可回复的通知（RemoteInput） |
| `POST /dev/calendar` | 新增日程 |

**调度**

| 端点 | 能力 |
| --- | --- |
| `POST /dev/remind` | 建定时提醒，`in_seconds=` 或 `at=<ISO8601>`，`repeat={"kind":"once\|daily\|weekday"}`；不依赖网络，重启后仍在 |
| `GET /dev/remind-list` | 列出全部提醒 |
| `POST /dev/remind-cancel` | 取消提醒 |

**底层射频与感知扩展**

| 端点 | 能力 | 需 Root |
| --- | --- | :-: |
| `POST /dev/bt` | 蓝牙底层：`op=status\|enable\|disable\|scan\|advertise\|connect\|services\|read\|write\|rfcomm\|log`；`log` 支持 `format=binary` 解析 HCI 抓包 | 部分 |
| `POST /dev/wifi-radio` | WiFi 底层：`op=status\|scan\|enable\|disable\|link\|capture` | 抓包需 |
| `POST /dev/net` | 按 App（UID）查流量 / 断网；查询不需 Root，封锁需要 | 封锁需 |
| `POST /dev/ble` | 手机当 BLE 外设（GATT Server），别的设备连上来读写你开放的特征值 | |
| `POST /dev/bt-hid` | 手机当蓝牙键盘控制别的设备（HID Device，部分 OEM 会拦） | |
| `POST /dev/pulse` | 用振动传递摩斯电码：不亮屏、不出声就知道结果 | |
| `GET /dev/context` | 上下文总线：时间 / 屏幕 / 锁屏 / Doze / 电池 / 网络 / 前台应用 / 通知概况 + `should_nudge` | |
| `POST /dev/nudge` | 主动提醒闸门：静音时段 / 息屏 / 锁屏 / Doze / 同一 key 的 30 分钟冷却，命中任一条件即拒，并回报原因 | |
| `POST /dev/hand` | 「AI 的手」可视化：`op=tap\|path\|clear\|hide\|status\|debugbg` | |
| `GET /dev/notify-digest` | 通知摘要：按 App 聚合计数 + 最近一条的时间（不返回正文） | |
| `POST /dev/scene` | 传感器场景推断：dark / covered / outdoor / still / moving / walking / running / altitude_change | |
| `POST /dev/screenwatch` | 屏幕变化检测：只回 `changed_ratio` / `mean_delta` / 变化网格，不存视频也不存图 | |
| `POST /dev/doze` | 电池优化白名单自助：`op=add\|remove\|list`，并回报是否真的生效 | |
| `GET /dev/nfc` | NFC 硬件状态 | |
| `POST /dev/nfc` | NFC 前台读标签（NDEF 文本与原始字节）；无刷写、无卡模拟 | |
| `POST /dev/geofence` | 地理围栏：`op=list\|add\|remove\|clear` | |

**屏幕与交互**

| 端点 | 能力 |
| --- | --- |
| `POST /dev/dialog` | 弹窗检测：用几何判据（底部成对按钮）找出系统弹窗与安全按钮 |
| `POST /dev/verify` | 校验某个动作是否真的生效（前后屏幕对比），`expect=` / `gone=true\|false` / `timeout_ms=` |
| `GET /dev/record` | 录屏状态 |
| `POST /dev/record` | 屏幕录制；`op=audio` 时录制其他 App 的音频 |
| `GET /dev/hid` | 虚拟 HID 设备状态 |
| `POST /dev/hid` | 虚拟 HID 设备：注册键盘 / 鼠标 / 多媒体键并注入按键；`op=status\|create\|key\|tap\|text\|mouse\|destroy` |

**权限自助与诊断**

| 端点 | 能力 |
| --- | --- |
| `GET /dev/perms` | 权限总览：声明数 / 已获授权数 / 尚缺数（另有 `GET /dev/perms/status` 看进度详情） |
| `POST /dev/perms` | 授予权限，body `{"force":true}` |
| `POST /dev/perms/revoke` | 撤销指定权限，body `{"perms":[...]}` |
| `GET /diag` | 桥自诊断：端口 / token / 无障碍 / 各能力开关 |

</details>

<details>
<summary>能力开关</summary>

每项能力都要你单独授权，默认全关。开关保存在 `capabilities` 偏好设置中，键名前缀为 `cap.`：

| 开关 | 覆盖能力 |
| --- | --- |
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

</details>

<details>
<summary>门脚本</summary>

门脚本是给 AI 直接调用的命令行入口，比 `dev api` 更省 token、更适合脚本化：

| 门脚本 | 用途 |
| --- | --- |
| `dev` | 统一自描述入口：能力目录、用法、执行、直调 API、查路由表 |
| `scr` | 屏幕脚本：dump / shot / tap / input / swipe / key / find / changed / batch |
| `loop` | 本地闭环执行器：多步计划一次下发，`PICK → ACT → VERIFY → RETRY` |
| `fast` | 无障碍操作期间的「思考开关」，临时关掉干扰 |
| `root` | 系统级子命令：`info` `ps` `kill` `cat` `ls` `rm` `undo` `cp` `mv` `chmod` `chown` `prop` `svc` `pm` `settings` `net` `mount` `journal` `exec` |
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
| `getperm` / `grantperm` / `revokeperm` | 权限查询、授予、撤销 |
| `_dsh_http.sh` | 公共库：用 bash 内建 `/dev/tcp` 实现 HTTP 客户端，不是独立入口 |

`loop` 执行器的动作原语：

`tap` `tap_text` `double_tap` `long_press` `swipe` `drag` `pinch` `input` `key` `launch` `intent` `scroll` `scroll_find` `scroll_collect` `set_switch` `collect` `repeat` `repeat_until` `back_to` `sleep` `noop`

</details>

---

## 边界

- **不是端侧大模型**：模型不在 APK 里，推理走你配置的 API 或模型服务。
- **不是安全沙箱**：Linux 环境也不隔离不可信代码；Root 模式下 Agent 拥有整台设备的读写能力。
- **有些权限静默不了**：无障碍服务、录屏授权、Android 13+ 的 WiFi / 蓝牙开关等需要你手动确认，系统不允许时返回 `user_confirmation_required`，不会假装成功。
- **长任务可能中断**：用户强停、极端省电策略、厂商冻结后台、设备重启都会打断任务，需要重新派发。
- **无障碍读不全所有界面**：纯 Canvas、游戏画面、部分受保护页面没有可用节点树。
- **不该拿它做的事**：不要用虚拟输入、无障碍或 Root 绕过风控、欺骗他人、操作未授权的设备。

---

## FAQ

**需要 Root 吗？** 不需要。普通模式已经能跑引擎、编译、读文件、用多数常规能力；Root 只是把系统级那一层也打开。

**Linux Workspace 需要 Root 吗？** 不需要。全程在 App 沙箱内运行。

**真的能在手机上编 APK 吗？** 能。OpenJDK 17 + gradle + aapt2 + apksigner + d8 全套，装 `android-buildtools` 扩展即可。

**装完整包就能离线聊天吗？** 不能。完整包里是整套 bionic Node 运行时（解压后 418.1 MB、15292 个文件），不含模型权重。用云端模型仍需联网，装额外工具也可能要下载依赖。

**Alpine 和 Ubuntu 选哪个？** 默认 Alpine（小、离线、快）；需要 glibc-only 的预编译程序或 `apt` 生态，就选 Ubuntu。

**为什么找不到编译器？** 先确认当前会话用的是本机还是远程主机，再确认扩展装在哪个环境。让 Agent 执行 `command -v clang` 查当前路径。

**切换了设备，原来的会话不见了？** 会话列表跟随当前主机，切回「本机」即可。

**能力「存在」但 Agent 不知道？** 五个条件必须全部满足：① 实现已注册进桥；② 已登记进能力目录；③ 能力开关已由你授权；④ 环境说明书已升级；⑤ 引擎已重启。自检：

```bash
dev
dev api GET /dev/help
dev api GET /dev/routes
```

**怎么从电脑访问手机 WebUI？** 在设置里开启局域网 WebUI，启动代理，配合一次性验证码访问，见[局域网 Web UI](docs/LAN_WEBUI.md)。**这暴露的是能操作文件、执行命令的 Agent，只在可信网络用，用完就关。**

**和手工搭 Linux 环境能一起用吗？** 能。跑的是同一个引擎，差别只在运行层。

### 更多玩法

| 任务 | 从哪里开始 |
| --- | --- |
| 导入官方 DeepSeek 对话 | [导出包格式、入口和大小限制](docs/GETTING_STARTED.md#导入官方对话) |
| 在另一台设备继续会话 | [切换设备与配对](docs/GETTING_STARTED.md#连接其他设备) |
| 只在远程目录执行构建 | [SSH 工作区](docs/SSH.md) |
| 让电脑浏览器访问手机界面 | [局域网 Web UI](docs/LAN_WEBUI.md) |

---

## 免责声明

独立社区项目，与 DeepSeek 官方**无隶属关系**。

只在你拥有或明确获授权的设备上使用。普通 / Shizuku / Root 三档模式的系统边界完全不同；Root 模式下 Agent 生成的命令可能修改或删除系统文件、应用数据、网络规则、设备配置。

使用者自行承担以下风险及后果：数据丢失、应用或系统损坏、设备无法启动、账号或服务条款风险，以及 Root / Shizuku / 无障碍 / 自动化带来的后果。

模型服务商的 API 使用、数据处理、计费规则由你配置的服务端点决定。

---

## 反馈

- [报告问题或建议功能](https://github.com/Soodok/Deepseek-Harness-Local-Android/issues/new/choose) · [私下报告安全问题](SECURITY.md) · [贡献与本地构建](CONTRIBUTING.md)
- QQ 群：1128769016 · [Telegram](https://t.me/+4VN3pYyH6i8yNDA1)

提 Issue 请附设备型号、Android 版本、应用版本、运行模式和最短复现步骤，并先移除日志里的密钥、账号和私人对话。

## 支持这个项目

所有功能免费、开源。[通过爱发电支持开发](https://afdian.com/a/114514soodok)，赞助用于真机测试与日常维护，不解锁任何功能。

## 贡献者与致谢

感谢所有贡献者，完整名单见 [Contributors](https://github.com/Soodok/Deepseek-Harness-Local-Android/graphs/contributors)。也感谢上游与生态：DeepSeek Harness、AOSP、bionic 工具链、Node.js、ripgrep、OpenSSH、SQLite、FFmpeg、llama.cpp。

模块化方案的取舍与「端点契约 / 授权总线 / 功能面注册表」的抽象，参考了 DSHA《新生计划》讨论稿的模块分类框架，感谢 **@133563825as-ai** 与 **DSHA 新生共创团队**。该稿在引用时尚未公开发布，相关说明、参考范围、时间线与致歉见 [docs/ATTRIBUTION.md](docs/ATTRIBUTION.md)。

## 许可证

除特别声明外，仓库内容（Kotlin、Java、XML、脚本、探针）均使用 [MIT License](LICENSE)。

`app/src/main/cpp/dsh_alpine.c` 及其运行时实现同样按 [MIT License](LICENSE) 发布，与仓库根许可一致。第三方组件原始许可证见 [NOTICE](NOTICE)。
