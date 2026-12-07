# M2 补齐（第 3 轮）：gpuservice 起来了，tombstoned 卡在 init socket（R56）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）　身份：shell(root)

启动方式统一为：

```
libdsh_alpine.so -m /system:/system <rootfs> /lib/ld-musl-x86_64.so.1 /bin/sh -c '/system/bin/toybox setsid <daemon> >/tmp/x.log 2>&1 &'
```

## gpuservice —— 完整启动并注册服务（推进成功）

我们的实例 pid=14668，logcat：

```
12-07 15:40:36.713     0     0 W servicemanager: Service 'gpu' originally registered from
    SID u:r:gpuservice:s0 but it is now being registered from SID u:r:su:s0.
    Multiple instances installed?
12-07 15:40:36.720 14668 14668 I gpuservice: type=1400 audit(0.0:1391): avc: denied { bpf }
    for capability=39 scontext=u:r:su:s0 tcontext=u:r:su:s0 tclass=capability2 permissive=1
```

进程状态：

```
$ cat /proc/14668/status | head -3
Name:   binder:14668_2      ← 已经起了 binder 线程池
Umask:  0000
State:  S (sleeping)
```

结论：**gpuservice 在容器内完整启动、注册了 `gpu` 服务、进入常驻**。
（bpf 权限被 SELinux 拒了但因为是 su 域的 permissive 状态所以没拦住；真要收紧时这条会成为卡点。）

清理后宿主本身的服务都正常：`gpuservice 421`、`storaged 14503` 均在。

## tombstoned —— 推进到 main，卡在 init socket 注入

我们的实例 pid=14646，logcat：

```
12-07 15:39:07.042 14646 14646 F tombstoned: failed to get socket from init: Success
12-07 15:39:07.042 14646 14646 E tombstoned: received fatal signal 6
```

说明：ELF 装载与 `main()` 都进去了（能打自己的日志），死在取 socket ——
它按 Android 惯例从环境变量 `ANDROID_SOCKET_<name>` 拿 init 传下来的 fd，
容器里没有 init 注入，于是拿到 -1 并主动 abort（signal 6）。

**下一个补差点很明确**：给这类服务注入 `ANDROID_SOCKET_*`（自建 socket 并传 fd，
或复用宿主 /dev/socket 里同名 socket 的 fd）。

## 与上一轮相同的架构问题

gpuservice 也注册到了**宿主的 servicemanager**（`Service 'gpu' ... from SID u:r:su:s0`），
和 storaged 一样会和宿主同名服务打架。隔离 servicemanager 的需求进一步确认。
