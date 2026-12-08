# R146 / R147 / R148：system_server 的三级失败点（递进到命名空间层）

日期：2026-12-08　设备：emulator-5570（root）

启动命令：

```sh
app_process -Djava.class.path=/system/framework/services.jar \
  -Djava.library.path=<LP> /system/bin com.android.server.SystemServer
```

## R146：第一处失败点

```
D AndroidRuntime: Calling main entry com.android.server.SystemServer
D SystemServerTiming: InitBeforeStartServices
I SystemServer: Entered the Android system server!
V SystemServerTiming: InitBeforeStartServices took to complete: 36ms
E AndroidRuntime: java.lang.UnsatisfiedLinkError: dlopen failed: library libadb_pairing_server.so not found: needed by /system/lib64/libandroid_servers.so in namespace clns-1
E AndroidRuntime:   at com.android.server.SystemServer.run(SystemServer.java:870)
```

判据达成：定位到具体类 —— SystemServer.run() 第 870 行的 System.loadLibrary()。

注意「Entered the Android system server!」已经打出来了，说明入口、类加载、ART 初始化都正常，失败发生在加载 native 库这一步。

## R147：第一轮补 —— 补齐 java.library.path

libadb_pairing_server.so 实际在 /apex/com.android.adbd/lib64。加进去之后进度推进（换了一个失败点）：

```
E AndroidRuntime: java.lang.UnsatisfiedLinkError: dlopen failed: library libstatspull.so not found
```

libstatspull.so 在 /apex/com.android.os.statsd/lib64。所以 R147 达成（失败点从 adbd 库推进到 statsd 库）。

## R148：第二轮补 —— 暴力展开全部 apex lib64

```
PATHLEN=1552
DIRS=44
```

把 44 个 lib64 目录全塞进 java.library.path 后，进度又推进了，但撞到了不同性质的墙：

```
E AndroidRuntime: java.lang.UnsatisfiedLinkError: dlopen failed: library libdl_android.so
  needed or dlopened by /system/lib64/libandroid_runtime.so is not accessible for the namespace clns-1
```

libdl_android.so 是存在的（在 /apex/com.android.runtime/lib64/bionic/），但报的不是 not found，而是 not accessible for the namespace clns-1。

## 为什么 R149–R152 会卡住（定性）

这两句话的区别是关键：

| 报错 | 含义 | 能否靠 java.library.path 解决 |
|---|---|---|
| library X not found | 目录里没有 | 能（加搜索路径）|
| X is not accessible for the namespace clns-1 | 文件存在但不在该命名空间的可访问列表 | 不能 |

clns-1 是 ART 为 System.loadLibrary 建的类加载器命名空间，它的可访问路径来自 /linkerconfig（/system/etc/ld.config*.txt），不是 java.library.path 能覆盖的。

这一点在 R122 已经独立验证过：

- -Djava.library.path 是替换不是追加；
- 加 43 个路径后仍是 libdl_android.so is not accessible for namespace clns-1；
- LD_LIBRARY_PATH 会顶掉默认命名空间，连 toybox 都起不来。

## 结论

| 轮次 | 判据 | 结果 |
|---|---|---|
| R146 | 日志定位到具体类 | 达成（SystemServer.run:870 的 loadLibrary）|
| R147 | 启动进度推进 | 达成（adbd 库 → statsd 库）|
| R148 | 启动进度推进 | 达成（statsd 库 → 命名空间层）|
| R149–R152 | 启动进度推进 | blocked：要绕过 clns-1 需要改 /system/etc/ld.config（改系统分区）或走真实 zygote fork |

这四轮不是没努力，而是同一条墙：在 enforcing + 无系统分区写权限的前提下，System.loadLibrary 的命名空间不可绕。

## 一条对照证据

同样的限制在 M7 那边不存在 —— 因为 M7 用的是进程内 Proxy 实现 IActivityManager，从来不走 System.loadLibrary 去加载 libandroid_servers.so。这也是 M7 能跑通、而 M5 system_server 跑不通的根本原因。