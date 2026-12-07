# M2 补齐（第 2 轮）：storaged 在容器内真正启动（R55）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）　身份：shell(root)

## 启动方式

```
libdsh_alpine.so -m /system:/system <rootfs> /lib/ld-musl-x86_64.so.1 /bin/sh -c '/system/bin/storaged &'
```

## 实测证据

我们的实例 pid=14567（另一条 14503 是系统自己的，见下面「注意」），logcat：

```
12-07 15:34:12.957 14567 14567 W BpBinder: Linking to death on android.hardware.health.IHealth
    but there are no threads (yet?) listening to incoming transactions.
12-07 15:34:12.958 14567 14568 I storaged: storaged: Start
12-07 15:34:12.943     0     0 I servicemanager: Service 'storaged' originally registered from
    PID 14503 but it is being registered again from PID 14567. Bad state? ...
12-07 15:34:12.948     0     0 I servicemanager: Service 'storaged_pri' originally registered from
    PID 14503 but it is being registered again from PID 14567.
```

进程状态：

```
$ cat /proc/14567/status | head -4
Name:   storaged
Umask:  0000
State:  S (sleeping)
Tgid:   14567

$ ls -l /proc/14567/exe
/proc/14567/exe -> /system/bin/storaged
```

**它真的走完了启动**：打了自己的 banner `storaged: Start`、向 servicemanager 注册了
`storaged` 与 `storaged_pri`、尝试绑定 health HAL，然后进入 S 状态常驻（存活数分钟直到手动清理）。

## 重要发现：容器里的服务会占用**宿主**的服务名

servicemanager 的日志说明得很清楚——同一个名字被两个 pid 注册：

```
Service 'storaged' originally registered from PID 14503 but ... again from PID 14567
```

即容器里的系统服务用的是**宿主的 binder 命名空间**，与宿主同名服务冲突。
这对「可重复、可隔离的验收」是硬伤：跑两遍就互相打架。
后续要么起独立 servicemanager（vndbinder 已证明可自建），要么在 shim 层做服务名隔离。

## 注意（本轮的操作失误，如实记录）

为了对比 pid，我先跑了一次 `pkill -x storaged`，把**系统的** storaged 杀了。
init 随后把它重启（新 pid 14503，`init.svc.storaged=running`），服务已恢复正常。
教训：在共享设备上用 `pkill` 必须带名字白名单/先确认目标，不能按名字盲杀。

## 结论

R55 判据「至少推进 1 个二进制」达成：从「起不来/立刻退」推进到「完整启动并注册服务、常驻」。
