# zygote 启动参数盘点（R106）

日期：2026-12-07　来源：设备实测（Android 14 x86_64 模拟器）

## 一、真实服务定义（`/system/etc/init/hw/init.zygote64.rc` 原文）

```
service zygote /system/bin/app_process64 -Xzygote /system/bin --zygote --start-system-server --socket-name=zygote
    class main
    priority -20
    user root
    group root readproc reserved_disk
    socket zygote stream 660 root system
    socket usap_pool_primary stream 660 root system
    onrestart exec_background - system system -- /system/bin/vdc volume abort_fuse
    onrestart write /sys/power/state on
    onrestart write /sys/power/wake_lock zygote_kwl
    onrestart restart audioserver
    ...
    task_profiles ProcessCapacityHigh MaxPerformance
    critical window=${zygote.critical_window.minute:-off} target=zygote-fatal
```

## 二、argv 拆解

| 参数 | 含义 | 我们支持 |
|---|---|---|
| `-Xzygote` | 以 zygote 模式初始化 ART | 透传给 app_process，无需我们实现 |
| `/system/bin` | cmd-dir（相对路径基准） | ✓ |
| `--zygote` | 进入 zygote 主循环 | 同上 |
| `--start-system-server` | fork 出 system_server | 需 zygote 起来之后 |
| `--socket-name=zygote` | 监听 socket 名（对应 ANDROID_SOCKET_zygote） | ✓ 我们 miniinit 已能造 socket 并传 fd |

## 三、环境变量（`/proc/367/environ` 实读）

```
ANDROID_ROOT=/system
ANDROID_DATA=/data
ANDROID_ART_ROOT=/apex/com.android.art
BOOTCLASSPATH=/apex/com.android.art/javalib/core-oj.jar:...（30+ 个 jar）
```

BOOTCLASSPATH 极长（framework.jar、framework-graphics.jar、各 apex 的 javalib），我们若要让 zygote 起来，**必须原样带上**，不能自己拼。

## 四、我们这边的对应物（zygote.rc 草稿）

```
service zygote /system/bin/app_process64 -Xzygote /system/bin --zygote --socket-name=zygote
    class main
    user root
    group root
    socket zygote stream 0660 root system
    socket usap_pool_primary stream 0660 root system
```

差异（有意简化）：
- `priority -20`：未实现（需 setpriority，容易做，但先不做）
- `task_profiles` / `critical`：未实现（内核接口类，见覆盖度文档）
- `--start-system-server`：先不带，等 zygote 能进循环再加
- `onrestart` 段：未实现（事件语义类）

## 五、下一步（R107）

1. 用 miniinit 建出 `zygote` 与 `usap_pool_primary` 两个 socket，验证可连。
2. 用真实 zygote argv 起一次，看它卡在哪（预期：属性、binder、或 BOOTCLASSPATH 的 dex 校验）。
