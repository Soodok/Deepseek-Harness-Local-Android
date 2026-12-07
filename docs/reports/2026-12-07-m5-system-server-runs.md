# system_server 在我们自己的 zygote 下启动（R123/R124 实证）

日期：2026-12-07　设备：Android 14 x86_64 模拟器

## 一、方法

zygote 带 `--start-system-server` 起（miniinit 托管，socket 在 /dev/socket 白名单内）：

```
service zygote2 /system/bin/app_process64 -Xzygote /system/bin --zygote --start-system-server --socket-name=zygote_secondary
    socket zygote_secondary stream 0660 root system
    socket usap_pool_secondary stream 0660 root system
```

## 二、结果：system_server 真的跑起来了

```
V Zygote: ...preloaded 17308 classes in 1739ms.
I Zygote: Called ZygoteHooks.endPreload()
I Zygote: Installed AndroidKeyStoreProvider in 0ms.
...
I system_server: Using CollectorTypeCC GC.
D SystemServerTiming: OnBootPhase_100_com.android.server.display.DisplayManagerService
V SystemServerTiming: WaitForDisplay took to complete: 23ms
D SystemServerTiming: StartDomainVerificationService
D SystemServerTiming: StartPackageManagerService
```

**544 条 SystemServerTiming 记录**，从 SystemServer 入口一路走到 PackageManagerService。

## 三、死因：它连的是「真」系统，而不是我们自己的服务

```
*** FATAL EXCEPTION IN SYSTEM PROCESS: android.display
java.lang.SecurityException: Unable to find app for caller android.app.IApplicationThread$Stub$Proxy@…
  (pid=10766) when getting content provider settings
        at android.app.IActivityManager$Stub$Proxy.getContentProvider
        at android.app.ActivityThread.acquireProvider
```

我们 fork 出的 system_server 用的是**真实 binder**，于是：

1. 它向真实 servicemanager 注册/查询服务；
2. 真实 ActivityManagerService 收到来自 pid 10766 的请求，查不到这个「app」，直接抛 SecurityException；
3. android.display 线程带着这个异常结束整个进程。

## 四、结论与下一步

**必须让我们的 system_server 走自己的 binder，而不是真实的。** 具体：

- 起 zygote 时带 `LD_PRELOAD=libbinder_shim.so` + `USBINDER_SOCK=…`（子进程会继承）；
- 我们的 broker 需要补成一个**够用的 servicemanager**：至少 service 注册/查询 + 事务路由 + 对 AddService 的回复格式；
- 然后 system_server 就和真实系统隔离，不再被「找不到 app」打死。

## 五、副作用警告

这次实验让真实的 init 对 apexd 发了 SIGKILL（`init: Sending signal 9 to service 'apexd'`），
说明**在同一台设备上跑第二个 system_server 会干扰真实系统**。后续实验：

- 优先在有快照的模拟器上做；
- 真实手机（用户的 PLZ110）上不要跑这一步。
