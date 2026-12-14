# M7 第六步：ActivityThread 的第一个真实阻塞点（AMS 不认识我们）

日期：2026-12-07　身份：shell（uid 2000）

## 实验

```sh
ANDROID_ROOT=/system ANDROID_DATA=/data/local/tmp/guest/data \
  app_process -Djava.class.path=<harness.dex>:<apk> /system/bin android.app.ActivityThread
```

## 结果

```
D AndroidRuntime: Calling main entry android.app.ActivityThread
W ActivityManager: No pending application record for pid 11940
→ rc=137（未捕获异常 + 崩溃上报失败，进程被 kill）
```

## 判读

`ActivityThread.main` **真的进到了**，它按正常流程去 `attachApplication`，
但连的是**真实** ActivityManagerService —— 那边没有这个 pid 的任何记录，于是直接判定为野进程。

这条和之前 system_server 那次是同一个根因的不同表现：

| 主体 | 现象 | 根因 |
|---|---|---|
| 我们的 system_server | `SecurityException: Unable to find app for caller` | 真实 AMS 不认识它 |
| 我们的 ActivityThread | `No pending application record for pid N` | 真实 AMS 不认识它 |

## 结论

M7 要跑起 Activity，**必须提供自己的 AMS**（而不是让进程去连系统 AMS）。
这条与我们已有的 usbinder broker 方向一致：把 `activity` 这个服务名在我们自己的 servicemanager 里实现掉。

## 下一步（按优先级）

1. 在 broker 里实现 `activity` 服务的**最小 `attachApplication`**（返回成功 + 必要的 binder 回调）；
2. 让 `ActivityThread` 走 shim（`LD_PRELOAD` + `USBINDER_SOCK`）连到我们的 broker；
3. 第一步目标不是启动界面，而是**让 `ActivityThread.main` 不被打死**（能进消息循环）。
