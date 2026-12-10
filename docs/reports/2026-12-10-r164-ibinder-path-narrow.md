# R164 第三次收窄：`javaObjectForIBinder` 平时正常，只在 SystemServer 启动后失效

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34）

## 实验一：进程刚起来时，这条路径是通的

`harness/svcprobe/SsHook3.java` 在调 `SystemServer.main()` **之前**先走一次
`ServiceManager.getService("activity")` —— 这会把 native `IBinder` 转成 Java 对象，
正是 `javaObjectForIBinder` 的路径。

```
SS3 start
BEFORE_MAIN binder=android.os.BinderProxy     <-- 成功
SS3_PROXY_INSTALLED
AFTER_PROXY binder=android.os.BinderProxy     <-- 装完 AMS 代理后仍然成功
SS3 calling SystemServer.main
```

随后进程 abort（`rc=134`）。

**结论：这个 mid 不是全程 null，进程启动阶段是好的。**
所以「app_process 直启缺 JNI 初始化」这个说法不成立。

## 实验二：排除「两份 libandroid_runtime.so」

假设：我们给 default 命名空间加了 `/apex/com.android.runtime/${LIB}/bionic`，
可能让进程加载了第二份 `libandroid_runtime.so`，其 `gBinderOffsets` 未初始化。

实测：

```
ls /apex/com.android.runtime/lib64/bionic/libandroid_runtime.so
  -> No such file or directory
ls -l /system/lib64/libandroid_runtime.so
  -> 2463208 字节，md5 ee7fb39e4a5df6671fc6a35363755d4d
```

**该路径根本不存在，假设排除。**

顺带一个发现：我们之前往 `namespace.default.search.paths` 加的那条
`/apex/com.android.runtime/${LIB}/bionic` **在这台设备上是空指向**（目录里没有这个库）。
它没有害处，但也没起作用——真正需要的是 adbd / statsd / i18n 那三条。

## 三次尝试的采样失败（记下来，避免再犯）

想用 `/proc/PID/maps` 看实际映射了几份库，三次都没取到：

| 尝试 | 失败原因 |
|---|---|
| `P=$!` 后 cat /proc/$P/maps | 得到 0 行 —— 进程在这个时点已崩 |
| `pgrep -f SsHook3` | 返回空 —— 2 秒时进程已不在 |
| 同上换 `head -1` | 仍空 |

**问题不是我查错了字段，是采样窗口太靠后**：这个进程从启动到 abort 只有约 2 秒，
而我习惯性 `sleep 2~3`，每次都踩在死亡之后。
正确做法是把采样放在 `sleep 0.5`，或者让被测程序自己在启动早期 fork 一个自检子进程。

## 现在确定的失败链

```
clns-1 命名空间          ✅ 已解（ld.config 加 adbd/statsd/i18n）
PackageWatchdog 缺失     ✅ 已解（加 crashrecovery jar）
getContentProvider       ✅ 已解（IActivityManager 代理）
javaObjectForIBinder     ⚠️ 启动早期 OK，SystemServer 启动后 mid 变 null
```

## 下一步可以做的（本轮未做）

1. 采样窗口前移到 0.5 秒，确认是否真的只映射了一份库
2. 在 `SsHook3` 里起一个后台线程，每 200ms 探一次 `ServiceManager.getService`，
   定位「从第几次探测开始失败」——这能圈出是哪个启动阶段破坏的
3. 若落在某个 `System.loadLibrary` 之后，再对照该库的命名空间

第 2 条最有价值：它不需要 root，也不依赖 maps，直接看毫秒级的可用性变化。
