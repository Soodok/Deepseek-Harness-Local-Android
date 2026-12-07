# Android-in-Android 总计划（用户态内核路线）

> 版本：2026-12-07 · 负责人：AI（自主推进，按里程碑交证据）
> 目标：**在 Android 手机上完整跑起一个 Android 系统**，不 root、不改内核、不依赖 PID/USER namespace。
> 现状：P0–P4 已完成（binder / servicemanager / 属性 / AIDL / 真实客户端），P5 前置的 ptrace syscall 服务器原型已跑通。
> 本文件是**总纲**：里程碑、判据、任务拆解、风险与回退。逐日证据写在 `2026-12-05-android-services-plan.md` 与 `2026-12-06-usbinder-handoff.md`。

---

## 零、路线声明（为什么是这条）

| 路线 | 能否真跑 Android | 代价 | 结论 |
|---|---|---|---|
| 容器（redroid/Waydroid） | 否 | 本机内核缺 PID_NS/USER_NS，SELinux Enforcing | 已判死 |
| QEMU TCG + 现成镜像 | 能，但极慢 | 启动 20–40 分钟级，镜像适配 | 备用演示路线 |
| **用户态内核（本路线）** | 能 | 工程量最大，需自实现 syscall/binder/init/zygote 语义 | **主路线** |
| 特权 AVF（pKVM） | 能 | 需系统 App/厂商适配 | 不做产品路线 |

商业先例：光速虚拟机 = ptrace 截 syscall + 用户态内核；VMOS = 替换 linker/init + seccomp/SIGSYS。
两家共同点：**不改内核、不要 namespace、guest init 不是 PID 1**。我们的路线与之一致。

---

## 一、里程碑总览

| 里程碑 | 目标 | 判据（必须在真机取原文） | 预估 |
|---|---|---|---|
| **M0** | binder + servicemanager + 属性 + AIDL | 真实 `service`/`getprop` 可用；AIDL 闭环 | ✅ 已完成 |
| **M1** | 跑通**一个真实 Android 服务二进制** | 该二进制在我们环境里注册成功并被 `service list` 看到 | 3–7 天 |
| **M2** | **文件视图**：假的 `/system`、`/proc`、`/dev` 视图 | 真实二进制读 `/proc/self/status` 等不再失败，能跑过初始化 | 1–2 周 |
| **M3** | **init 原型**：我们自己解析 .rc 并拉起一组服务 | 我们的 init 拉起的 3 个服务同时出现在 `service list` | 2–4 周 |
| **M4** | **zygote + ART** | `app_process` 以 zygote 模式起来并接受 fork 请求 | 4–8 周 |
| **M5** | **system_server 起来并注册系统服务** | `service list` 出现 `activity`/`package`/`window` 等我们的实现 | 数月 |
| **M6** | **图形与输入** | 能显示一个窗口并接收触摸事件 | 数月（可与 M5 并行） |
| **M7** | **装并启动 APK** | `pm install` + 启动一个第三方 APK 到可见界面 | 远期 |

> 时间都是「不间断 AI 工作」的粗估，不是承诺；每个里程碑通过才进入下一个。

---

## 二、每个里程碑的任务拆解

### M1：真实服务二进制（当前）
候选（按依赖从少到多）：
1. `/system/bin/bugreportd`（注册 `bugreport` 服务，逻辑简单）
2. `/system/bin/drmserver`（注册 `drm.drmManager`，需要 `/dev/drm`）
3. `/system/bin/storaged`（注册 `storaged`，需要 `/proc/uid_io`）
4. `/system/bin/traced`（perfetto，需要 `/sys/kernel/tracing`）

任务：
- [ ] 盘点候选二进制的动态依赖、启动所需文件、注册的服务名；
- [ ] 逐个用 `libbinder_shim.so` 启动，记录**第一个失败点**（缺文件/权限/属性/syscall）；
- [ ] 为失败点做最小补齐（属性桩 → 文件桩 → syscall 拦截），一次只补一类；
- [ ] 验收：`service list` 出现该二进制注册的服务名，且进程存活 10s+；
- [ ] 回归：现有 20 项 device regression 仍全绿。

### M2：文件视图（假 /system、/proc、/dev）
- [ ] syscall 服务器支持 `openat/stat/access/readlink/getdents64` 的**路径重写表**：
      guest 看到 `/system/*`、`/apex/*`、`/proc/*`、`/dev/*`，实际落在我们自己的目录树/预置数据；
- [ ] `/proc/self/*` 合成（cmdline、status、maps 至少）；
- [ ] `/dev/binder` 已由 shim 处理，`/dev/__properties__` 用用户态属性层；
- [ ] 验收：`toybox cat /proc/self/cmdline`、`ls /system/bin` 在追踪器下返回合理内容。

### M3：init 原型
- [ ] 解析 `/system/etc/init/*.rc` 的 service/on 段（只支持 service + oneshot + socket）；
- [ ] 以我们的 init 进程为父，按顺序拉起 servicemanager（我们的 broker）→ 目标服务；
- [ ] 处理 `SIGCHLD` 重启、`/dev/socket/*` 创建；
- [ ] 验收：3 个服务同时在线，`service list` 全见；kill 一个后 5s 内被拉起。

### M4：zygote + ART
- [ ] `app_process` 以 zygote 参数启动（需要 `--zygote --start-system-server` 的 socket 与属性）；
- [ ] 提供 `/dev/socket/zygote`、`ANDROID_ROOT`/`ANDROID_DATA` 等环境；
- [ ] ART 需要 `/data/dalvik-cache` 可写 + `/apex/com.android.art` 可见（M2 提供）；
- [ ] 验收：zygote 打出 `Zygote started` 并接受一次 fork 请求。

### M5：system_server
- [ ] 逐个补系统服务：ActivityManager → PackageManager → WindowManager（顺序有依赖）；
- [ ] SELinux：不启用 enforcing 的情况下伪造 `/proc/self/attr/current` 返回值；
- [ ] 验收：`service list` 出现 `activity`，`cmd activity get-config` 有返回。

### M6：图形与输入
- [ ] SurfaceFlinger 路线的现实替代：先做 headless（无显示），再用「共享纹理/截图回传」方式显示；
- [ ] 输入：`/dev/input/*` 合成事件；
- [ ] 验收：能显示一帧自绘画面并响应一次点击。

### M7：APK
- [ ] PackageManager 安装路径、ART 编译（dex2oat）；
- [ ] 验收：`pm install` 成功并启动到 Activity 可见。

---

## 三、工程约束与红线

1. 所有改动必须能在真机回滚（先备份目标文件，再由脚本恢复）；
2. 每完成一个任务：`regression.sh` 全绿 + 一条新的判据项；
3. 判据必须能被最小破坏触发（做负对照），禁止宽匹配；
4. 手机端禁止 `rm -rf`、禁止改系统分区、禁止在 `/data/local/tmp` 之外落产物；
5. 只读取证免请示；改源码/装机/重启设备先说明影响面。

---

## 四、风险清单

| 风险 | 影响 | 缓解 |
|---|---|---|
| 内核缺 PID/USER namespace | 无法用容器方案 | 已在用户态绕开（不依赖 ns） |
| SELinux Enforcing | 大量 EACCES | 只在我们的进程树内伪造 attr，不改全局 |
| ART 依赖深层（apex/属性/文件视图） | M4 可能卡死 | 先跑 `app_process --help` 级别的冒烟，再逐层补 |
| 图形栈（SurfaceFlinger/GPU） | M6 最难 | 先 headless + 截图回传，不追求原生渲染 |
| 冷启偶发（cmd 1/10） | 稳定性 | 已记录，M1 期间一并定位 |

---

## 五、M1 进展（2026-12-07 04:2x，模拟器 emulator-5570 / x86_64 / Android 14）

### 已达成：真实 Android 系统服务二进制在我们环境里注册成功

```
$ cd /data/local/tmp/usbinder && UB_GETSVC_LAYOUT=14 ./broker &
$ LD_PRELOAD=./libbinder_shim.so /system/bin/drmserver &

--- broker:
addService drm.drmManager -> handle 1

--- 真实客户端（未修改的 /system/bin/service）:
$ LD_PRELOAD=./libbinder_shim.so /system/bin/service check drm.drmManager
Service drm.drmManager: found
```

这是 M1 的核心判据：**未修改的 AOSP 服务端二进制**（drmserver）把服务注册进我们的用户态
servicemanager，**未修改的 AOSP 客户端**（service）能查到它。

### 本轮为 M1 修的三个兼容性问题（全部来自 Android 14 实测）

1. **ADD_SERVICE 的 parcel 布局变了**：不再是「开头就是 String16 name」，而是先写接口描述符。
   修法：legacy 解析失败时用 `find_last_string16` 取最后一个可打印 String16 作为服务名。
2. **servicemanager 自己就是 `android.os.IServiceManager`**：客户端会先 getService 它；
   不认这条就会认为 0 个服务。修法：特判返回专用句柄（1000），dispatch 里当 0 处理。
3. **getService 回复布局与 Android 16 不同**：Android 14 是 32 字节
   `[status=0][type=0x73682a85][flags=0x13][handle][pad][cookie][0x0c]` + offsets(u64)=[4]，
   而 Android 16 是 52 字节。修法：加 `UB_GETSVC_LAYOUT=14` 分支，逐字节照抄实测回复。

### 已修通：`service list`（Android 14，2026-12-07 07:2x）

根因：listServices 的请求 parcel **只有接口描述符（1 个 String16）**，而 getService 是「描述符 + 服务名（2 个）」。
我最初用「parcel 里有没有可打印 String16」来区分，描述符本身就可打印 → listServices 被误路由到 getService，
回了 null binder，客户端于是认为 0 个服务。

修法：数 String16 的数量，`code∈{4,6} 且数量≤1` → listServices。

真机原文（模拟器 x86_64 / Android 14）：

```
$ LD_PRELOAD=./libbinder_shim.so /system/bin/service list
Found 1 services:
0	drm.drmManager: [drm.drmManager]
```

### 旧记录：`service list`（Android 14）

`service list` 打出 `Found 0 services:`，broker 日志里**没有对应的 listServices 事务**
（客户端 getService 拿到 servicemanager 后只做了 ACQUIRE/RELEASE 就退出）。
已排除：注册本身（check 能查到）、list 回复格式（真实回复已抓：`[status][count][String16...]`）。
下一步：用 PASS 模式抓「客户端拿到 servicemanager 后到底发了什么」，重点怀疑返回的 binder 对象
被 libbinder 判成 null（真实系统里 handle=1，我们这里返回 1000）。

### 环境说明

真机（PLZ110）当时 adb 掉线，本轮 M1 在模拟器 emulator-5570（x86_64 / Android 14 / adb root）完成；
arm64 产物同步编译，回归需回真机跑。模拟器上 `/data/local/tmp` 由 root 才能 bind Unix socket。

## 六、当前状态与下一步（本轮）

- 已完成：M0 全部；P5 前置的 ptrace syscall 服务器原型（未修改的 service/dumpsys/cmd 可跑）；
- 下一步：**M1 第 1 步**——盘点候选真实服务二进制并记录第一个失败点。
