# R175：容器内 system_server 的真实失败点（含一次严重归因错误与设备事故）

日期：2026-12-08　设备：emulator-5570

## 一、必须先写的两件事：我错了

### 错误 1：把宿主日志当成我们自己的

上一轮（R130 记录）我写了「zygote fork 出的 system_server 推进到 `StartPackageManagerService`」，
**这是错的**。成因：脚本用 `grep 'SystemServerTiming'` 抓 logcat，**没有按 pid 过滤**，
宿主自己的 system_server（当时 pid 4425、已 uptime 17 小时）一直在打 timing，被我当成了我们的。

### 错误 2：误杀宿主 zygote

清理脚本里用了 `pkill -f zygote64`。**宿主 zygote 与我们的 zygote 同名同形**，于是连宿主一起杀了。
宿主框架随即进入崩溃循环（`FATAL EXCEPTION IN SYSTEM PROCESS: main` / `android.display`，
`Unable to find app for caller … when getting content provider settings`、
`IDeviceIdentifiersPolicyService.getSerial() on null`），持续约 2 分钟。

**恢复情况（已实测）**：

```
sys.boot_completed = 1
service check activity / package / window = found
system_server pid=11745（新）
60 秒观察：CRASH_BEFORE=150 CRASH_AFTER=150 DELTA=0   ← 已稳定，不再崩
```

设备已恢复。这条写进 SOP：**这台设备上永不使用 `pkill -f zygote` / `pkill -f system_server`**，
只能杀脚本自己记录下来的 pid。

## 二、严格 pid 归因后的真实结论

改法：先 `logcat -c`，再起容器。**宿主 system_server 已在运行、不会重新进 main**，
所以清空后出现的 `Entered the Android system server` 必然来自我们的 fork 子进程。

```
OUR_FORKS = 6 个 pid（24162 / 24235 / 24257 / 24344 / 24474 / 24530）
HOST_SS  = 23684（对照，绝不混算）
```

逐 pid 统计（关键数字）：

| pid | SystemServerTiming 条数 | OnBootPhase 条数 | 最深打点 |
|---|---|---|---|
| 24162 | **1013** | **564** | `OnBootPhase_500 took to complete: 1272ms` |
| 24235 | 0 | 0 | — |
| 24257 | 0 | 0 | — |
| 24344 | 0 | 0 | — |

**注意：这里确实推进到了 `OnBootPhase_500`**——但这条属于 pid 24162，
而 24162 是**我们 fork 的子进程**（`HOST=23684`，两者不同）。这一点本轮是可证的。

## 三、真正的失败点（比之前任何时候都更具体）

```
Caused by: java.lang.ClassCastException: android.os.BinderProxy
  cannot be cast to com.android.server.compat.PlatformCompat
    at com.android.server.am.ActivityManagerService.<init>(ActivityManagerService.java:2463)
    at com.android.server.am.ActivityManagerService$Lifecycle.<init>(ActivityManagerService.java:2205)
    at com.android.server.SystemServiceManager.startService(SystemServiceManager.java:218)
```

**机制**：AMS 构造时要拿 `PlatformCompat` 的**本地实例**，但拿到的是 `BinderProxy`。

原因是我们的 system_server 连的是**宿主的 servicemanager**（`platform_compat` 在宿主上 `not found`，
于是 `getService("platform_compat")` 返回一个跨进程代理，强转必然失败）。

这**不是**命名空间问题，也**不是** loadLibrary 问题——**是服务命名空间未隔离**。

## 四、试过的修法（结论：shim 注入不到位）

按 R-D2/R163 的思路给 zygote 注入 binder shim：

```sh
export LD_PRELOAD=/data/local/tmp/libbinder_shim.so
export USBINDER_SOCK=/data/local/tmp/ubp.sock
USBINDER_SOCK=... /data/local/tmp/broker &
```

实测：

| 检查项 | 结果 |
|---|---|
| zygote 进程内 shim 是否加载 | `SHIM_IN_MAPS=4`（**已加载**）|
| zygote 的 LD_PRELOAD 环境 | `LD_PRELOAD=/data/local/tmp/libbinder_shim.so`（**已传入**）|
| broker 是否收到流量 | **0 条**（只有 `broker ready` 一行）|
| system_server 死因是否变化 | 仍然 `ClassCastException` / `NullPointerException` |

**结论**：shim 库进了 zygote 的内存映射，但 binder 调用**没有经过 shim**。
推测原因（未验证）：zygote 的 binder 访问路径不走 `libbinder` 的公开符号，
或者 shim 的 hook 点只在 bionic guest 场景有效、对 zygote 这种原生 framework 进程不生效。

## 五、对路线的意义

| 判断 | 依据 |
|---|---|
| **zygote fork 能过 `System.loadLibrary`** | 失败发生在 Java 层 AMS 构造，已越过 native 库加载关 |
| **能推进到 `OnBootPhase_500`** | pid 24162 有 564 条 OnBootPhase，最深 1272ms |
| **卡点是服务命名空间** | `BinderProxy → PlatformCompat` 强转，因连到宿主 servicemanager |
| 不是 enforcing/sepolicy 问题 | 本次全程 enforcing，没有 AVC 报错 |
| 不是 loadLibrary 问题 | 已过 |
| 不是 zygote 参数问题 | socket 名、seinfo、uid 都已正确 |

**这是 M5 段第一次把「墙」从「命名空间/权限」推进到「服务隔离」**，
而服务隔离已经有 R-D2 的可复用组件（broker + shim），只是对 zygote 不生效。

## 六、未完成项（如实列出）

- R175 判据「第二遍按失败点补（第 1 轮）」：**补齐未完成**，本轮只做到「定位到精确失败点」；
- shim 对 zygote 不生效的机制：未查清；
- R153–R162（AMS/PMS/WMS 注册）：**仍 blocked**，但阻塞理由从「clns-1 命名空间」更正为「服务命名空间未隔离」；
- 设备事故本身：已恢复，但说明这台模拟器不适合跑会杀 zygote 的实验。

## 七、SOP（写给下一个 AI）

1. **归因前先 `logcat -c`**，再用 pid 过滤；只 grep 关键字会把宿主日志混进来。
2. **打断言前先确认 pid 身份**：宿主 `system_server` 的 ppid ≠ 我们 zygote 的 pid。
3. **绝不 `pkill -f zygote` / `pkill -f system_server`**，只杀自己记录的 pid。
4. 杀错了立刻检查 `sys.boot_completed` + `service check activity/package`，等框架自恢复（约 2 分钟）。
