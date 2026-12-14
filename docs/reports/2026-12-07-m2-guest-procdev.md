# M2 补测：guest 里的 /proc 与 /dev（R34 / R35）

日期：2026-12-07　设备：emulator-5570（x86_64，Android 14）　身份：shell(uid 2000)

## 这轮先把「能跑 guest」的地基搭起来了

之前的轮次没有可复用的 guest 环境，这次补上（后续 R36–R41 都能用）：

```bash
# 1. 宿主机下载 alpine minirootfs（3.5MB）
curl -sSL -o /tmp/alpine-x86.tar.gz \
  https://dl-cdn.alpinelinux.org/alpine/v3.20/releases/x86_64/alpine-minirootfs-3.20.3-x86_64.tar.gz
# 2. 推上设备并解包
adb push <win路径>/alpine-x86.tar.gz /data/local/tmp/alpine-x86.tar.gz
adb push dsh-linux-runtime/build/libdsh_alpine-x86_64.so /data/local/tmp/libdsh_alpine.so
adb shell 'cd /data/local/tmp && rm -rf rootfs-x86 && mkdir -p rootfs-x86 && tar xzf alpine-x86.tar.gz -C rootfs-x86'
# 3. 跑 guest（.so 其实是静态链接的可执行文件，可直接 exec）
adb shell '/data/local/tmp/libdsh_alpine.so /data/local/tmp/rootfs-x86 \
  /lib/ld-musl-x86_64.so.1 /bin/busybox sh -c "..."'
```

注意：`/bin/sh -c 'cat ...'` **不行**，因为 rootfs 里的 applet 是绝对符号链接；
见下面「发现的问题」。用 `/bin/busybox <applet>` 直接调可以。

## R34：/proc/version 与 /proc/cpuinfo

```
Linux version 6.1.23-android14-4-00257-g7e35917775b8-ab9964412 (build-user@build-host)
  (Android (9796371, based on r487747) clang version 17.0.0 ...) #1 SMP PREEMPT
  Mon Apr 17 20:50:58 UTC 2023
CPUINFO:
processor	: 0
vendor_id	: GenuineIntel
cpu family	: 6
```

判读：**走的是透传**（`is_host_passthrough` 把 /proc、/sys、/dev 原样交给内核），
所以 guest 看到的是**宿主内核**的版本与 CPU 型号——稳定、可解释，但不是「合成假值」。
按 R30 的先例记为 done（透传式）。

## R35：/dev/null、/dev/zero、/dev/random

```
cat /dev/null              → 无输出
echo x > /dev/null         → rc=0
dd if=/dev/zero bs=4 count=1 | od → 00 00 00 00
head -c 4 /dev/random | od       → 17 7b 3b 8b
ls -l /dev/null /dev/zero /dev/random
  crw-rw-rw- 1 root root 1, 3 /dev/null
  crw-rw-rw- 1 root root 1, 8 /dev/random
  crw-rw-rw- 1 root root 1, 5 /dev/zero
```

判读：三个字符设备**真实可用**（读语义正确、写 rc=0、random 每次不同）。
也是宿主节点透传（非 root 无法 mknod，这是设计使然）。

顺带确认 /dev/socket 目录可见：`adbd`、`audioserver`、`dnsproxyd`（宿主 socket 列表）。

## 发现的问题（新）

rootfs 里的 applet 是**绝对符号链接**：

```
/data/local/tmp/rootfs-x86/bin/cat -> /bin/busybox
```

在 guest 里执行 `cat` 报 `not found`：loader 把 `/bin/cat` 翻成 host 的 `rootfs/bin/cat`，
内核随后解析这个**绝对**符号链接时按宿主根目录找 `/bin/busybox` → ENOENT。
用 `/bin/busybox cat` 直接调用则正常。

这解释了为什么以前都是直接跑 `/bin/busybox ...` 或具体程序路径。
要支持 PATH 里的 applet，需要在 loader 里对符号链接做二次翻译（下一轮候选）。
