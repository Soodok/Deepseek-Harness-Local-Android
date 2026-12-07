# APK(zip) 作为 classpath 会被 SIGKILL（M7 预研记录）

日期：2026-12-07　设备：Android 14 x86_64 模拟器

## 现象

| classpath 形态 | 结果 |
|---|---|
| `classes.dex` 文件 | rc=0，正常打印 `HELLO_FROM_APP_PROCESS` |
| `hello.apk`（deflate 压缩的 zip，内含 classes.dex）| **rc=137（SIGKILL）**，只输出 `Killed` |
| `hello_s.apk`（ZIP_STORED，未压缩）| 同样 rc=137 |

命令：

```sh
ANDROID_ROOT=/system ANDROID_DATA=/data/local/tmp/guest/data \
  /system/bin/app_process -Djava.class.path=/data/local/tmp/guest/hello.apk /system/bin Hello
```

## 已排除

- **不是 uid 问题**：root（uid 0）与 shell（uid 2000）都是 rc=137。
- **不是内存**：`MemAvailable` 1.5 GB，dmesg 无 OOM 记录。
- **不是压缩方式**：deflate 与 STORED 都复现。
- **不是 SELinux 读权限**：apk 文件挂在 /data/local/tmp，root 可读；日志里只有无关的 `build_attestation_prop` 拒绝。

## 结论（未定位根因，但已能指导 M7）

1. 用「zip/apk 作为 classpath」这条路在当前环境下不可用，进程会被直接 SIGKILL，且没有 ART 错误信息。
2. 可行做法是**先把 classes.dex 从包里解出来**，再用 dex 文件作为 classpath —— 这条已实测可用（就是我们跑 Hello 的方式）。
3. M7 的装载流程因此定为：解包 → 得到 classes.dex（或多个 dex）→ 以文件形式喂给 ART；真实 APK 的安装路径（PMS）留到有 system_server 之后再说。

## 五、更正：根因是我的测试类，不是 APK

后续抓到该 pid 的专属日志，真相是：

```
E AndroidRuntime: FATAL EXCEPTION: main
E AndroidRuntime: java.lang.NoClassDefFoundError: Failed resolution of: Ljava/lang/management/ManagementFactory;
E AndroidRuntime: Caused by: java.lang.ClassNotFoundException: java.lang.management.ManagementFactory
E AndroidRuntime: Error reporting crash
E AndroidRuntime: java.lang.RuntimeException: Bad file descriptor
E AndroidRuntime:   at com.android.internal.os.RuntimeInit$KillApplicationHandler.uncaughtException(RuntimeInit.java:160)
I Process : Sending signal. PID: 32304 SIG: 9
```

**我的 Hello 类用了 `java.lang.management.ManagementFactory`——Android 上没有这个 API。**
类初始化抛异常 → RuntimeInit 的 KillApplicationHandler 想上报给 ActivityManagerService →
连不上（`Bad file descriptor`）→ 直接 `Process.killProcess` → **SIGKILL**。

所以 rc=137 的语义是：「子进程有未捕获异常，且崩溃上报链路不通」。

### 修正后的结论

| classpath 形态 | 结果 |
|---|---|
| `hello.apk`（zip，含 classes.dex）| **rc=0**，`HELLO_FROM_APK_OK` |
| `classes.dex` | rc=0，同上 |

APK 作为 classpath **完全可用**；M7 不需要「先解包再喂 dex」，直接把 APK 路径传给 ART 即可。

### 附带发现的判读规则

- `rc=137 + 只有 Killed` → 子进程未捕获异常 + 崩溃上报失败（不是 OOM、不是 SELinux、不是 ART 崩溃）
- `rc=134 + Aborted` → ART 自身的 fatal（例如 classpath 里没有 classes.dex）
