# 已知不可行清单 —— 给接手者的路标

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36 / Adreno 840）　域：非 root / `u:r:runas_app:s0`

## 这个文件解决什么问题

256 轮里有 28 轮 blocked、1 轮未达成、1 轮部分。**它们不是「没做」，而是「做了、查到根因、判定不可行」。**
不写清楚，接手的人会重复踩同样的坑。

## 一、上屏：需要 SurfaceFlinger，非 root 无通道

**涉及**：R198、R199、R211（及 R192 判据改述前的部分）

| 尝试 | 结果 |
|---|---|
| `surfaceflinger` 二进制直接跑 | 卡在 linker 命名空间：`libselinux.so is not accessible for the namespace`（R189）|
| `/dev/graphics/fb0` | **节点不存在**（R202）|
| `/dev/dri/card0` | 权限 666 可打开，但 **DRM master 被 SF 占用**，无法接管显示 |
| EGL pbuffer（离屏） | **可用**（Adreno 840，389 fps），但画进内存，无通道送屏 |

**结论**：能在离屏画，不能上屏。差的是 `SurfaceControl` → `SurfaceFlinger` 这一跳。

## 二、输入：SELinux neverallow，任何 app 域都不许开

**涉及**：R196、R197、R200、R212

实测证据（一轮轮收窄）：

| 检查 | 结果 |
|---|---|
| `stat /dev/input/event0` | `0660 root:input(1004)` |
| 进程 `id -G` | **含 1004**（DAC 应允许）|
| `su 0` 域打开 | ✅ 成功 |
| `shell` 域（`u:r:shell:s0`）打开 | ❌ `EACCES` |
| app 域打开 | ❌ `EACCES` |
| SELinux allow 规则里 app 域 | **0 条** |
| neverallow | `neverallow base_typeattr_265 input_device (chr_file (…open…))`，`265 = (and (appdomain)(not (shell)))` |
| logcat/dmesg 里的 avc | **0 条**（同机 `uhid` 有明确 avc）|

**结论**：这是 MAC 拦截（同一 DAC 权限下，换域结果不同），但**审计日志是静默的**——
推测（**未验证**）本机 ROM 的 `secureguard` 类内核模块在 SELinux 之外还有一层拒绝。

★ 重要：**「零 avc」不能单独用来排除 SELinux**。R202 就是因为这个判错方向。

## 三、system_server：两堵墙串联

> **先跑诊断**：`scripts/probes/ss_diag.sh` 用 6 个检查点逐层定位你卡在哪一层（见 `2026-12-08-ss-diag-matrix.md`）。

**涉及**：R149–R162、R164、R166–R168（共 18 轮）

| 墙 | 内容 |
|---|---|
| 墙 1：ART 命名空间 | `System.loadLibrary` 建 `clns-1`，可访问路径来自 `/linkerconfig/ld.config.txt`，不受 `java.library.path` / `LD_LIBRARY_PATH` / 绝对路径影响（R146–R148、R189）|
| 墙 2：SELinux 域 | `avc: denied { write } for comm="system_server" scontext=u:r:system_server:s0 tclass=sock_file`，`/data/local/tmp`（shell_data_file）与 `/dev/socket`（socket_device）两处都拒（R179）|

完整失败链（严格 pid 归因后）：

```
zygote fork ✅
  → loadLibrary ✅
  → nativeZygoteInit open /dev/binder ❌ SELinux
  → 不注入 shim 则 StartServices ✅（但污染宿主 servicemanager 21 条）
  → AMS 构造 ❌ ClassCastException: BinderProxy → PlatformCompat
  → SIGABRT → zygote 退出 → init 重启（每 2–4s 一次，永不稳）
```

**结论**：无 root 不可解。唯一出路是改 sepolicy（`allow system_server dsh_broker_socket:sock_file write` + `unix_socket_connect`），
与「普通 App 免 root」直接矛盾——这是 R186 已否掉的**路线 A**。

## 三·补、R8 的 fd 边界问题：**已修复**（不再是不可行项）

2026-12-09 用 **SCM_RIGHTS** 修掉了「fd 不过 cleaner 边界」的协议级缺陷：

| | 旧 loader | 新 loader |
|---|---|---|
| 子进程 fd 列表 | 0 1 14 2 3 4 5（无 9/10/11）| 0 1 10 14 2 23 3 4 5 9 |
| cleaner 日志 | 无 | CLEANER_SEND_FDS n=3 / CLEANER_FDS got=3 placed=3 |

★**2026-12-09 更新：端到端也达成了** —— tombstoned 在容器里真的跑起来（`successfully initialized` + 存活）。
关键在于 socket 路径必须严格等于 `/dev/socket/<name>`（不能带 `.sock` 后缀、不能在 `/tmp`），
且需要 4 个 socket（`tombstoned` / `_crash` / `_intercept` / `_java_trace`）。
见 `2026-12-09-r8-tombstoned-achieved.md`，门禁 `scripts/probes/r8_tombstoned_gate.sh`（12 项）。

原以为的另一件事：端到端启动 tombstoned 曾受阻于
`run-as ... ls /system/bin/tombstoned` → Permission denied（R85 同类 MAC 拦截）。
详见 `2026-12-09-r8-fd-scope-fixed.md`。

**现在有常驻门禁了**：`scripts/probes/r8_fdpass_gate.sh`（10 项，`R8_GATE PASS=10`），
并已并入交付总门禁 D 组。见 `2026-12-09-r8-gate.md`。

## 四、多 Activity：Activity **能创建**，但窗口上不了屏

**涉及**：R233（部分）

★ 这一节的定性在 2026-12-08 晚发生了**本质变化**：
从「ActivityClientRecord 不生成」推进到「**ActivityClientRecord 生成、Activity 对象被创建、onCreate 卡在窗口系统**」。
详见 `2026-12-08-r233-layer5-activity-created.md`。

### 4.0 五层卡点的最终答案

| 层 | 卡点 | 解法 |
|---|---|---|
| 1 | 「没有 AMS 给的 token」 | 自己 `new android.os.Binder()`，24 参 `LaunchActivityItem` 接受 |
| 2 | `ClientTransaction.obtain` 不存在 / `addCallback` private | 构造器 + `getDeclaredMethod` + `setAccessible` |
| 3 | lifecycle request 为 null / Looper 不跑 / 抛异常 | 三假设全排除 |
| 4 | **`BasicDreams.apk` 无 `<activity>`**（只有 `<service name=Colors>`）| 换 `EasterEgg.apk` |
| 4b | **ClassLoader 是空 `DexPathList[[]]`** | `new PathClassLoader(apkPath, system)` |
| 5 | `rec.packageInfo` 为 null | 反射造带 APK loader 的 `LoadedApk` 塞进 record |

结论：**`mActivities size=1`，但 `onCreate` 报**
```
NullPointerException: Attempt to invoke interface method
'boolean android.view.IWindowManager.hasNavigationBar(int)' on a null object reference
```

### 4.0b 第六层与对照实验（2026-12-08 晚）

| 层 | 卡点 | 解法 / 结果 |
|---|---|---|
| 6 | `IWindowManager.hasNavigationBar()` 为 null（NPE）| ✅ 注入动态 Proxy（字段真名 **`sWindowManagerService`**，不是 `sWindowManager`）|
| 7 | **PMS 拒绝改组件状态**（`Attempt to change component state`）| ❌ 真实系统权限检查，代理绕不过 |
| 对照 | 换 `CaptivePortalLoginActivity` | PMS 过了，但撞 `IContentProvider` 为 null |

**结论：卡点不是「所有 Activity 都不行」，而是「取决于它 `onCreate` 里做什么」。**
每换一个就往下一层撞新的真实系统依赖（PMS 权限 → ContentProvider → …）。
### 4.1 原以为的障碍（均已推翻，保留供参考）

已经推倒的墙：

| 原以为的障碍 | 实际 |
|---|---|
| 「必须用 AMS 生成的 IBinder token」| **自己 `new android.os.Binder()` 就行** |
| `ClientTransaction.obtain` 存在 | SDK36 **已移除**，改用 `ClientTransaction(IApplicationThread)` 构造器 |
| `addCallback` 可公开调 | **private**，需 `getDeclaredMethod` + `setAccessible` |
| `LaunchActivityItem` 用 22 参 | 22 参是「重建」路径（`intent`/`info` 为 null），**必须 24 参** |
| `ActivityWindowInfo` 可传 null | 24 参构造器内部 `new ActivityWindowInfo(原对象)`，**null 会 NPE** |

现在的状态：

```
LAUNCH delivered (no exception)
LOOPER posted=true main_ran=true    ← 主线程 Looper 确实在跑
LAUNCH mActivities size=0           ← 但仍然没有 ActivityClientRecord
MAIN_THREAD_UNCAUGHT = 0 条          ← 也没有抛异常
```

**已排除**：lifecycle request 为空（补 `ResumeActivityItem` 后仍 0）、Looper 不跑、执行抛异常。

**推测（未验证）**：`handleLaunchActivity` 内部某处静默 return（例如 `mInstrumentation` 为空，或 `ActivityClientRecord.packageInfo` 不可用时不报错直接跳过）。

**为什么停在这里**：查下去要给 `ActivityThread` 打点或 hook `handleLaunchActivity`；而且**即便 Activity 建起来也画不到屏幕**（见第一节）。

## 五、R130：10 分钟稳定 —— 判据对象是 system_server，必然不达

实测 60 秒窗口：`restarts` 0→16，每 2–4 秒一次，退避 200ms→2000ms 封顶。
**换算 10 分钟约 60 次重启。**

**同一判据换对象就达成**：

| 对象 | 10 分钟结果 |
|---|---|
| system_server（经 zygote）| ❌ 永不稳 |
| **假 AMS + Application（真机非 root）** | ✅ **实跑 780s，RSS 恒定 222860KB，0 fatal** |
| **GPU 渲染循环（真机）** | ✅ 300s / 341747 帧 / `errors=0` / RSS 恒定 22252KB |

**不是做不到 10 分钟，是做 10 分钟的对象不同。**

## 六、R7 / R85：判据本身没有区分度

| 轮次 | 判据 | 为什么失效 |
|---|---|---|
| R7 | `service check storaged → found` | **恒为 found**——宿主本身就有 storaged（pid 14503），启不启动都一样 |
| R85 | `check found` | 同上，且非 root 下 `/system/bin/storaged` **连 stat 都 EACCES** |

R7 当年给的正解「改用隔离视角（broker addService）」只能回答「我们的注册机制是否工作」，
**回答不了「storaged 这个真实系统服务能否被我们拉起」**。

## 七、R8：需要 SCM_RIGHTS 传 fd（协议级改动）

tombstoned 需要三个 socket（`tombstoned_crash` / `_intercept` / `_java_trace`）。
桩建 socket 后 exec，`/proc/self/fd` 里**没有那个 fd**——因为 bionic 程序由 `cleaner_exec` 交给
**loader 启动时就 clone 出来的 cleaner 进程**执行，调用方的 fd 从未传过去。

**修法**：手写 `sendmsg`/`recvmsg` 传 fd + `dup2`，属协议级改动，本轮未做。

## 八、如果你有 root，这些路可以复活

| 项 | 需要的改动 |
|---|---|
| 上屏 / 输入 | 改 sepolicy（`allow app input_device`、给 SF layer 权限、`allow system_server sock_file write`）|
| system_server | 同上，且需接受「污染宿主 servicemanager」或做命名空间隔离 |
| R233 Activity | 有 root 后可以先查 `handleLaunchActivity` 的静默返回点 |

**这就是 R186 已否掉的路线 A。** 它不是「不成立」，而是「与免 root 的目标冲突」，
留作实验台上限记录，见 `docs/reports/2026-12-08-r186-headless-route.md`。

## 九、一张表

| 组 | 轮次 | 一句话 |
|---|---|---|
| 上屏 | R198/R199/R211 | 能画不能显示，缺 SF |
| 输入 | R196/R197/R200/R212 | 能读不能取，SELinux neverallow |
| system_server | R149–R168（18 轮）| 两堵墙，非 root 不可解 |
| 多 Activity | R233（部分）| 投递成功，记录不生成 |
| 稳定性 | R130（未达成）| 对象是 system_server，必然重启 |
| 判据失效 | R7/R85 | 恒真，零区分度 |
| 协议级 | R8 | 需 SCM_RIGHTS |