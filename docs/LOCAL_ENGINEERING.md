# Android 本地工程：运行时、编译和设备能力

[项目首页](../README.md) · [文档目录](README.md) · [首次编译](GETTING_STARTED.md#试一次本地编译)

以下保留历次版本的工程记录。测试设备、缓存、运行时和扩展版本都会影响结果。工具数量、安装包大小和权限数量是当时的快照。

## 原生运行时与 Linux 工作区

默认使用 Android 原生的 bionic 运行时。项目依赖 glibc、`apt` 或 `apk` 时，再切换到相应的 Linux 环境。

### 路线 A：原生 bionic —— 直接 `execve`，不套中间层

整套 Node.js 运行时被编译成 Android 原生（bionic）二进制，直接打进 APK。**它不需要「搭建」**——没有 rootfs 要铺、没有伪文件系统要挂、没有软件源要初始化。冷启动只剩三件事：解压（仅首启一次）、用 `execve` 启动 Node、等待回环端口就绪。

| 场景 | 设备 | 冷启动到引擎就绪 |
|---|---|---|
| 真机实测 | 一加 15T（Android 16） | **2.3 秒** |
| 主流中端 | 各品牌 Android | **5 ~ 6 秒** |
| 极端低端 | 紫光展锐手表（**3 GB 内存**） | **13 秒** |
| 模拟器 | x86_64 / 2.5 GB | **2.2 ~ 2.7 秒** |

**口径**：「冷启动到引擎就绪」指从系统 `Start proc` 到 `EngineSupervisor: engine healthy on :3080`，
不含 WebView 首屏加载（页面可用要再晚一些，两段耗时分开记）。`am start -W` 的 `TotalTime` 只统计首帧，
数字会小得多，不是同一口径。测量脚本与逐轮原始数据见 [docs/STARTUP_MEASUREMENT.md](STARTUP_MEASUREMENT.md)。

2026-12-02 在 PLZ110（Android 16 / beta.177，运行时已安装）实测三批，每批 5 轮，三批引擎就绪时间中位数分别为 **5.060、3.793、2.585 秒**。不含首次解压和 Web 页面加载。

### 编译缓存：再提速约 20%

从新版本开始，两条路径都注入了 **Node.js 编译缓存**（`NODE_COMPILE_CACHE`），把 JS 模块的编译产物落到磁盘，下次启动直接复用，省掉重复解析与编译。

干净 A/B 对照（同一模拟器、x86_64、各 3 轮、每轮清场）：

| 状态 | 三轮结果 | 中位数 |
|---|---|---|
| **缓存命中** | 3652.2 / 3416.8 / 3385.7 ms | **3416.8 ms** |
| **缓存清空** | 4540.2 / 4088.8 / 4528.4 ms | **4528.4 ms** |

启动耗时减少 **1111.6 ms，约 24.5%**，缓存落盘体积为 **15 MB**。

有一个必须处理的细节：`NODE_COMPILE_CACHE` 是**懒写盘**的。不注入刷盘器时，跑完一整轮后，缓存目录也只有 **16 KB**——缓存等于不存在。所以我们内置了 `node-compile-cache-flusher.cjs`，在原生与容器两条路径中都注入它，让缓存真正落盘，达到 15 MB。

这是当前唯一还有正收益的启动优化项，已进入产线。

### 路线 B：Linux 容器 —— 端到端中位 **1.33 秒**，容器层只占 **0.8%**

这是最反直觉的一条数据。

在自研容器 `dsh_alpine` 里，**跑一条命令只要 2.4 ms**；「从零 → 进 Linux → 引擎就绪」的端到端耗时**中位数为 1.33 秒**。

拆开看这 1.33 秒花在哪：

| 环节 | 占端到端耗时 |
|---|---|
| **容器层本身**（路径翻译 + SIGSYS 处理 + ELF 加载） | **0.8%** |
| 引擎插件加载（Node 侧） | **96%** |

**结论：容器这层几乎不花时间。** 换任何 OS 级方案，瓶颈都在 Node 加载插件所占的那 96%，不在容器——而那 96% 恰恰是唯一无法绕过、也不该绕过的部分。

同一台设备（OPPO PLZ110 / Android 16 / 内核 6.12.38）横向对照：

| 方案 | 进 Linux 跑一条命令 |
|---|---|
| **我们的 `dsh_alpine`** | **2.4 ms** |
| 真 chroot（需 root） | 1.6 ms |
| `proot`（免 root） | **19 ~ 33 ms** |

我们只比需要 root 的真 `chroot` 慢**约 1 ms**（就是路径翻译与信号处理的成本），但**比 `proot` 快 8 ~ 14 倍**。

内存表现同样干净——跑引擎时与真 `chroot` 几乎等同（容器 180~186 MB vs 真 `chroot` 181~187 MB），容器 loader 自身 RSS 仅 **1.8 MB**。文件 IO 比 `proot` 快约 **30 倍**，syscall 快 **2.7 倍**。

> 换句话说：我们不是「在慢的基础上做优化」，而是**把容器这一层做到了接近零开销**。免 root，却有 root 级的性能。

### 起点为什么能这么快（六条硬约束）

| 决策 | 换来了什么 |
|---|---|
| **bionic 原生运行时**，不走 glibc、不套容器 | 省掉用户态翻译，省掉 rootfs 解压与挂载 |
| **容器用 seccomp + SIGSYS，不用 ptrace** | 省掉 `proot` 的全量 syscall 拦截与用户态模拟 |
| **编译缓存落盘**（两条路径都注入刷盘器） | 复用 JS 编译产物，再省约 1.1 秒 / 24.5% |
| 运行时**预置进 APK**（130.8 MB → 解压 418.1 MB / 15292 个文件） | 首启不用下载，装完即用，断网也能启动 |
| `targetSdk = 28`（sideload 策略） | 豁免 Android 10+ 的 W^X，可直接 `execve` 私有目录二进制 |
| **CI 收集 + SONAME 去重 + SHA 校验**，全部 `.so` **16 KB 页对齐** | 产物可复现；Android 15+ 的 16 KB 页内核直接可用 |

另有一条：前端注入 **polyfill**，把 WebView 门槛从 Chrome 126 **拉回 85**——国产 ROM 常见的 96 实测可用。

> 门槛分两笔账，别混：**JS 侧**（语法 + API）确实是 85，构建期用 esbuild 把 `static {}` 转译掉、再补 20 项现代 API（共 22 处安装：按 API 名去重 20 项，其中 `groupBy` 分挂 `Object` 与 `Map` 两处、`any`/`timeout`/`abort`/`throwIfAborted` 亦同名分挂），`MIN_CHROME = 85` 就是按它定的；**CSS 侧**做不到 85 —— 上游样式表用了 `:has()`（105）、`color-mix()`（111）、`anchor()` + `position-try`（125），在 85–124 上是**静默降级**（不报错、不白屏，但部分样式与弹层定位失效，例如 `anchor()` 缺失时弹出面板会落到视口顶部）。抬门槛会砍掉一大批现役设备，所以选择留在 85 并用客户端插件兜底已知的定位缺口，详见「边界」。

---

## 手机端工具链

先在扩展中心安装项目需要的工具，再在目标工作区执行 `command -v clang` 或 `java -version` 确认当前环境能找到它。

> 扩展中心里一共 **57 个条目**，分 8 类（编译构建 / 交叉编译 / 调试分析 / 逆向分析 / 语言运行时 / 系统与多媒体 / 终端工具 / 网络与组网）。其中**编译相关的就是下面这 20 套工具链**，剩下的是给 Agent 直接调用的能力包 —— 比如逆向分析（radare2、jadx、binwalk 等）、组网（tailscale、wireguard、frp 等）、调试（gdb、strace、valgrind）。

### 不是「能跑脚本」，是完整的编译链

| 分类 | 工具链 | 提供的二进制 |
|---|---|---|
| **C / C++** | Clang / LLVM | `clang` `clang++` **`make`** |
| **JVM** | OpenJDK 17 | `java` **`javac`** `jar` |
| **Android 构建** | android-buildtools | `aapt` `aapt2` **`apksigner`** **`gradle`** `d8` |
| **构建系统** | CMake | `cmake` |
| **Rust** | Rust | `rustc` `cargo` |
| **Go** | Go | `go` `gofmt` |
| **Python** | Python | `python3` `pip3` |
| **其他语言** | Ruby / PHP / Lua / Perl | `ruby` `gem` `php` `lua` `perl` |
| **版本控制** | Git | `git` |
| **打包** | Archivers | `zip` `unzip` `xz` |
| **媒体** | FFmpeg / ImageMagick | `ffmpeg` `ffprobe` `magick` `convert` |
| **数据库** | SQLite | `sqlite3` |
| **远程** | OpenSSH / ADB | `ssh` `scp` `adb` `fastboot` |
| **本地推理** | llama.cpp | `llama-server` `llama-cli` `llama-embedding` |
| **编辑** | Vim | `vim` |

### 三条编译链，都在这台手机上跑通

**① 原生 C / C++** —— clang + make + cmake，能编出 `.so`、能编 NDK 工程。

**② Java / Android** —— OpenJDK 17 + gradle + aapt2 + apksigner + d8。**这是一条真能打出 APK 的完整编译链**，我们用它在手机上编过本项目的扩展。

这条路有一个很容易踩的坑：`android-buildtools` 内嵌的 gradle 启动脚本在 Android 的 toybox 环境里是**开箱即坏**的——`/system/bin/xargs` 是 toybox 版本，不剥引号，会把 `"-Xmx64m"` 原样传给 JVM，报 `Could not find or load main class "-Xmx64m"`；内嵌 JDK 还把 `user.home` 与 `java.io.tmpdir` 硬编码为某个外部环境的固定路径。我们在安装期打补丁修掉了这些问题（issue #86），现在开箱可用。

**③ 更多语言** —— rustc / cargo、go、python、ruby、php、lua、perl，各自采用独立闭包安装，并进行 SHA-256 校验和原子发布。

### 兼容性：两条腿走路，不留缺口

第三条重点中，兼容性是最容易被忽略、却最实用的一层：

| 你要跑的 | 走哪条 |
|---|---|
| 常规 Node / Python / Go / Rust / C 工具链 | **原生 bionic**（2.3 秒启动，本地工具链直接可用） |
| 只发布 glibc 构建的预编译 CLI | **Linux 容器**（Ubuntu rootfs，`apt` 装依赖） |
| 需要 `apk add` / `apt install` 装任意系统软件 | **Linux 容器**（Alpine 或 Ubuntu） |
| 需要 jemalloc / libnuma 这类 glibc 专有库 | **Linux 容器**（glibc 2.39 完整用户态） |

**两条路线共用同一套引擎代码、同一个 `$DSH_HOME`、同一份工作区。** 切换路线不需要重装、不需要重新配置、不需要第二个 App。

把两条同时打通、还都保持秒级启动，是这件事最难的地方。**我们把两条都做成了开箱可用。**

### 需要 glibc 时：Linux Workspace

**可选加装，默认关闭。** 这是一套**自研的免 root 用户态容器**：

| 特性 | 实现方式 |
|---|---|
| 不依赖 `ptrace` | seccomp BPF 捕获指定 syscall + `SIGSYS` handler |
| 不依赖 user namespace | 固定基址 `0x2000000000`、`ET_EXEC` 非 PIE、自写 ELF loader |
| 不依赖 `chroot` | 用户态路径翻译，`/proc` `/sys` `/dev` 宿主透传 |
| 不要求 Root | 全程在 App 沙箱内运行 |
| 双向端口映射 | seccomp 同时改写 guest 与 host 侧端口 |

首次启动时，容器通过 `self-reexec` 完成 guest 用户态接管，之后运行的就是一个正常的 Linux 进程树。

两套 rootfs 任选：

| 发行版 | libc | 包管理器 | 来源 | 压缩 | 解压 |
|---|---|---|---:|---:|---:|
| **Alpine 3.22** | musl | `apk` | **APK 内置，离线可用** | 3,979,016 B | 8,510,313 B |
| **Ubuntu 24.04 base** | glibc 2.39 | `apt` | 首次联网下载 | 29,936,675 B | 100,784,109 B |

实测：容器启动 **31 ms**；Ubuntu 冷启 **2.6 ~ 4.2 秒**；Alpine 冷启 **0.1 秒级**。Ubuntu 比 Alpine 慢一个量级，是由发行版自身开销（glibc + init 脚本链）决定的，不是加载器缺陷。

**注意**：这不是安全沙箱。它保证兼容性和性能，**不隔离不可信代码**。

### 能编，就能跑

编完直接起本地服务，在手机内的 WebView 中预览：

> 「在当前工作区建个项目，编译它，起个开发服务器，把 127.0.0.1 预览链接发我。」

Agent 会真的执行：建目录 → 写代码 → `make` / `gradle build` → 起服务 → 给你回环链接。

**不提供 X11 / Wayland 桌面**，图形结果走本地 HTTP + WebView 预览。

---

## Android 设备能力

请以本机 `dev` 返回的目录和权限状态为准。另见[设备接口清单](DEVICE_REFERENCE.md)。

**1354 项权限声明**，真机实收 **432 项**。提供 **176 条 HTTP 路由**、**42 条自描述目录项**，配有 **21 个独立能力开关**——每项能力都要用户单独点头，不是一把梭全开。

### 它能真正操作这台手机

| 层面 | 能力 |
|---|---|
| **看** | 无障碍节点树（含坐标 / 角色 / 可点性）、截图（**不弹 MediaProjection 授权框**）、OCR 兜底、帧差判断、屏幕变化监控 |
| **动** | 点按 / 长按 / 双击 / 滑动 / 拖拽 / 双指缩放 / 输入 / 按键 / 启动 App / 构造 Intent / 滚动查找 / 滚动收集 / 等待 / 条件分支 |
| **闭环** | 21 个动作原语组成的 `PICK → ACT → VERIFY → RETRY` 执行器；执行失败时会换锚点、换动作、换路径，并把失败证据（候选列表、截图、原因）交回决策层 |
| **看见它的手** | `dev hand` 在屏幕上画出 AI 即将点击的点：绿 = 点击 / 橙 = 长按 / 蓝 = 滑动，2.5 秒淡出，不吃触摸事件 |
| **感知** | 电量 / 温度 / 音量 / 内存 / 网络 / 前台应用 / 加速度 / 陀螺仪 / 光线 / 距离 / 计步 / 磁场 / 气压 |
| **上下文** | `dev context` 一次返回时间 + 屏幕 + 锁屏 + Doze + 电池 + 网络 + 前台应用 + 通知概况 + 该不该打扰 |
| **个人数据** | 日历 / 联系人 / 短信 / 通话记录（**四项独立授权**） |
| **通知** | 列表 / 聚合摘要 / **直接回复（RemoteInput）** |
| **控制** | WiFi / 蓝牙 / 音量 / 亮度 / 手电筒 / 振动 / 媒体会话 / 定时提醒 / 地理围栏 / NFC 读标签 |
| **射频** | 蓝牙扫描 + 广播 + GATT + RFCOMM、手机当 BLE 外设、手机冒充蓝牙键盘、HCI 二进制日志解析、WiFi 链路与抓包 |
| **网络** | 按 App UID 查流量、**按 UID 插防火墙规则断网**（只断目标应用，不断自己） |
| **虚拟硬件** | 通过 `/dev/uhid` 注册**真实的**键盘 / 鼠标 / 多媒体键——系统分不出它和物理设备 |
| **系统层** | `root` 门脚本提供 19 个子命令：进程 / 文件 / 属性 / 服务 / 包管理 / 设置 / 网络 / 挂载 / 日志 / 任意命令 |

### Root 不是必需，但给了就是另一台机器

三档身份，从普通到 Root：

| 模式 | 引擎身份 | 能做什么 |
|---|---|---|
| **普通** | App 沙箱身份 | 工作区、文件、Shell、Node、PTY、插件、多数常规 Android 能力 |
| **Shizuku** | App 身份 + shell 桥 | `dumpsys` / `cmd` / `pm` / `am`、部分系统操作 |
| **Root** | uid 0 | `/dev/uhid` 虚拟输入、UID 级防火墙、Doze 白名单、系统级进程与文件、底层射频 |

**Root 模式下的四条自律**（不是能力限制，是我们自己划的线）：

1. `rm` / `exec` / `prop set` / `pm uninstall` **默认 dry-run**，必须显式传 `confirm=1` 才执行
2. 关键进程保护：对 `init` / `zygote` / `zygote64` / `system_server` / `surfaceflinger` / `servicemanager` / `logd` / `vold` / `netd` 的操作一律拒绝
3. `rm` 不真删——移进隔离区 `/data/local/tmp/dsh-root-trash/<batch>/`，`root undo <batch>` 可恢复
4. **绝不修改 SELinux 策略**：可执行代码里不存在 `setenforce` / `supolicy` / `magiskpolicy` / `sepolicy-inject`

### 这些坑是真机踩出来的，都写进了代码注释

| 现象 | 真因 |
|---|---|
| 虚拟 HID 在 App 进程里打不开 | `/dev/uhid` 只放行 `u:r:ksu:s0`；App 却是 `u:r:untrusted_app`。所以虚拟 HID 走引擎侧门脚本，不经桥 |
| 创建了设备却收不到按键 | 必须留 **200 ms** 等 `InputDispatcher` 注册；急着发出的按键会被丢弃 |
| 事件抓得到，系统不响应 | 屏幕必须 **Awake**。`Dozing` 下事件能到内核（`getevent` 看得见），但 `InputDispatcher` 不派发 |
| 音量键在 Consumer 页无效 | 两页 usage 号**不通用**：音量加在 Consumer 页是 **233**，在 Keyboard 页是 **128** |
| 防火墙规则明明在链上，却读回 null | `iptables -vL` 打印的是 `owner UID match 10360`，**不是**命令行的 `uid-owner`——第一版按后者 grep，结果全空 |
| 断网后 `ping` 全丢包，判不出成败 | `ping` 需要 ICMP raw socket，普通 uid 拿不到，**有没有规则都 100% 丢包**。必须读规则命中计数 |

### 自描述，不需要背文档

```bash
dev                    # 列出 9 组能力目录
dev <能力>             # 看某个能力的用法
dev <能力> k=v         # 直接执行
dev api GET /dev/help  # 原始目录 JSON（含 params / body / limits）
dev raw                # 真实路由表（可核对目录是否漂移）
```

`dev` 是纯渲染器，从服务端拉目录，**不在脚本里硬编码能力名**。MCP 工具表也从同一份目录派生——**42 个工具，新增端点会自动出现在工具表里，不用维护第二份清单。**

---

## 各条路线各自擅长什么

下表是不同实现路线的历史对照。选择时优先看目标程序依赖的运行库、工具链和权限。

| | 轻量聊天型移植 | 手工搭 Linux 环境 | `proot` 容器 | **本方案** |
|---|---|---|---|---|
| 强项 | 上手快、界面轻 | 环境完整、可控性高 | 免 root 跑 Linux 的成熟方案 | 编译环境 + 手机能力**同时**具备 |
| 需要 Root | 否 | 否 | 否 | **否**（要 Root 时有完整通道） |
| 需要额外 Linux 环境 | 否 | **是** | 常需要 | **否** |
| 原生启动 | 轻量场景更快 | 分钟级 | 十几秒起 | **2.3 秒** |
| 容器启动 | 不适用 | 分钟级 | 需完整 rootfs | **1.33 秒端到端（容器层 0.8%）** |
| 免 root 容器性能 | — | 不适用 | 成熟可用 | **2.4 ms/命令，接近真 chroot** |
| 编译缓存加速 | 无 | 无 | 无 | **有（约 24.5%）** |
| 手机端编译 C / C++ | 通常不做 | 有 | 有 | **有** |
| 手机端编译 Java / APK | 通常不做 | 部分 | 部分 | **有（JDK 17 + gradle + aapt2 + apksigner）** |
| glibc 兼容 | 无 | 是 | 是 | **容器可选（Alpine + Ubuntu 双 rootfs）** |
| 手机能力接入 Agent | 以界面为主 | 需自己写 | 需自己写 | **176 路由 / 42 目录 / 21 开关** |
| Root 级能力 | 无 | 需外挂 | 需外挂 | **19 个子命令 + 四道自律** |
| 装完即用 | 是 | 否 | 否 | **是** |
