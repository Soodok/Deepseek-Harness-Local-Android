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
