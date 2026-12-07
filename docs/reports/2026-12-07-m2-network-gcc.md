# 容器网络与包管理打通（附：符号链接 stat 的最小复现）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）

## 根因：minirootfs 没有 /etc/resolv.conf

第一次 `apk update` 的结果：

```
fetch https://dl-cdn.alpinelinux.org/alpine/v3.20/community/x86_64/APKINDEX.tar.gz
WARNING: updating and opening ...: temporary error (try again later)
4 unavailable, 0 stale; 14 distinct packages available
```

只有 14 个包 —— 索引根本没拉下来。补一行 DNS 之后：

```bash
adb shell "echo 'nameserver 8.8.8.8' > /data/local/tmp/rootfs-x86/etc/resolv.conf"
```

```
v3.20.10-123-g162aaa7b431 [https://dl-cdn.alpinelinux.org/alpine/v3.20/main]
v3.20.10-120-gef6cf7f0ba5 [https://dl-cdn.alpinelinux.org/alpine/v3.20/community]
OK: 24181 distinct packages available
```

**24181 个包**（原来 14 个），差异只在 resolv.conf。

## 装 gcc 成功

```
(13/14) Installing gcc (13.2.1_git20240309-r1)
(14/14) Installing musl-dev (1.2.5-r4)
OK: 157 MiB in 27 packages
```

容器内现在有完整编译链，能编静态程序 —— 这对后续验证是质变（不用再猜 busybox 的行为）。

## 顺手拿到的最小复现（符号链接 stat 问题）

写了个静态 C 探针（`dsh-android/harness/statprobe/statprobe.c`），在 guest 内编译运行：

```
stat       rc=-1 errno=2 (No such file or directory)
lstat      rc=0  errno=0
open       fd=-1 errno=2 (No such file or directory)
access     rc=-1 errno=2
faccessat  rc=-1 errno=2
readlink   rc=12 errno=0
```

结论非常干净：**所有「跟随符号链接」的操作全失败，所有「不跟随」的操作全成功**
（目标 `/bin/cat -> /bin/busybox`）。

这比之前用 busybox 猜要硬得多，而且是个 5 行的确定性复现 —— 下一轮直接拿它调 handler 打点即可。

同时纠正上一轮的一个误读：我曾以为 `cat /bin/cat` 是成功的，实际那也是失败
（`cat: ...` 的错误文案被 `od -N4` 截成了 "cat:"，看起来像内容）。
