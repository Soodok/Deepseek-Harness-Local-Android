# system_server 走自家 binder 的首轮尝试（R125 预演）与操作教训

日期：2026-12-07　设备：Android 14 x86_64 模拟器

## 一、尝试

想验证「system_server 走我们自己的 servicemanager」这条路：

```sh
export USBINDER_SOCK=/data/local/tmp/usbinder/usbinder.sock
./broker &
export LD_PRELOAD=/data/local/tmp/usbinder/libbinder_shim.so
./miniinit zy4.rc --sockdir /dev/socket        # zygote --start-system-server
```

## 二、结果：子进程直接 abort

```
F DEBUG: Abort message: 'Binder driver '/dev/binder' could not be opened.
         Terminating: Opening '/dev/binder' failed: Permission denied'
I Zygote: Process 30320 exited due to signal 6 (Aborted)
```

broker 本身正常（`broker ready at /data/local/tmp/usbinder/usbinder.sock`），
所以是 shim 的转发没生效、回落到真实 `/dev/binder` 后**以 uid 1000 的身份被拒**。

## 三、结论

1. shim 在 zygote 这种「先 root 起、再 setuid」的进程里不可靠：回落到真实设备文件时权限上下文已经变了。
2. 正确做法不是在 zygote 上套 shim，而是**给子进程准备一个自己的 /dev/binder 视图**（mount namespace 里 bind 我们的代理节点），这也是光速/VMOS 那类方案的做法。
3. 本轮不继续硬推，先把结论记下来，下一步按 mount namespace 的方案设计。

## 四、操作教训（重要，写给后续的自己）

1. **跑第二个 system_server 会干扰真实系统。** 本轮出现：
   - `init: Sending signal 9 to service 'apexd'`（apexd 被杀）
   - 多个 GMS 进程 `FATAL EXCEPTION: GoogleLocationService`
   结论：只在有快照的模拟器上做；真机（PLZ110）绝对不要跑。
2. **`pkill -9 -x app_process64` 是危险命令**：真实 zygote 的二进制也是 app_process64，
   误杀会导致整机无 zygote（`pgrep -x zygote64` 为空）。实验脚本里应改成按 pid 精确杀。
3. 模拟器跑完这类实验后**必须重启**恢复：本次 `adb reboot` 后 zygote/system_server 回到单实例
   （zygote64=374、system_server=566），系统正常。

## 五、补充：一个把人带偏的环境陷阱（本轮回溯）

`adb root` **不会跨重启保持**。模拟器重启后 adb shell 回到 `uid=2000(shell)`，于是出现一串看起来像真 bug 的现象：

| 现象 | 真实原因 |
|---|---|
| `touch /dev/socket/testdsh: Permission denied` | 不是 root，不能写 /dev/socket |
| miniinit 里 `socket zygote_secondary -> fd=-1` | bind 失败，同上 |
| `Error changing dalvik-cache ownership : Permission denied` | 同上 |
| shim 回落时 `Opening '/dev/binder' failed: Permission denied` | 同上（部分） |

判断方法：动手前先 `adb shell id -u`，不是 0 就 `adb root` 再测。

## 六、模拟器一度进入 system_server 崩溃循环

实验后出现：

```
E Zygote: Zygote failed to write to system_server FD: Connection refused
I Zygote: Exit zygote because system server (pid 6446) has terminated
D Zygote: Forked child process …  → 0.5s 后又 exited due to signal 9
```

处理：`pkill -9 -x miniinit; pkill -9 -x broker`、删掉我们建的 zygote_secondary socket、`adb reboot`。
重启后确认健康：`zygote64 355` / `system_server 544`，load 从 12.75 回落到 3.37。

**结论**：这类实验必须「一次一启动、跑完立刻清理」，不要把我们的 zygote 留在设备上过夜。

## 七、enforcing 下为什么还是不通：SELinux 类型而非路径

把 broker socket 从 `/data/local/tmp/usbinder/usbinder.sock` 换到 `/dev/socket/dsh_broker` 后，
标签从 `shell_data_file` 变成 `socket_device`，但**仍然被拒**：

```
avc: denied { write } for name="dsh_broker" dev="tmpfs" ino=726
  scontext=u:r:system_server:s0 tcontext=u:object_r:socket_device:s0 tclass=sock_file permissive=0
```

结论：`system_server` 域只被允许写**自己类型**的 socket（`zygote_socket`、`virtualizationservice_socket` 等），
通用的 `socket_device` 也在拒绝之列。

所以 enforcing 下要跑通，必须：

1. 定义新类型 `dsh_broker_socket` 并给 socket 打标签（`sepolicy` 文件 + `restorecon`）；
2. 加规则：`allow system_server dsh_broker_socket:sock_file write;` 与 `unix_socket_connect`。

这需要**改系统 sepolicy**（root + 自定义策略），不是应用层能解决的。
因此结论是分层的：

| 条件 | 可行性 |
|---|---|
| SELinux permissive | ✅ 已验证：broker 收到 `addService`，system_server 跑 118 条 timing |
| enforcing + 自定义 sepolicy | 需改系统策略，未做 |
| enforcing + 现有标签 | ❌ 不可行（两种标签都被拒）|
