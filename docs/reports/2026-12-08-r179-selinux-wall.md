# R179：SELinux 域墙 —— 决定性证据（R178 唯一未排除的假设已确认）

日期：2026-12-08　设备：emulator-5570

## 一、结论

**system_server 域（`u:r:system_server:s0`）对任何 `sock_file` 的 `write` 都被 SELinux 拒绝。**

这不是位置问题、不是权限问题、不是 shim 问题——是**策略层的域边界**。

## 二、决定性证据（dmesg/audit，不是 logcat）

### 位置 A：`/data/local/tmp`（`shell_data_file`）

```
avc: denied { write } for comm="system_server" name="br.sock"
  dev="dm-40" ino=207895
  scontext=u:r:system_server:s0 tcontext=u:object_r:shell_data_file:s0
  tclass=sock_file permissive=0
```

### 位置 B：`/dev/socket`（`socket_device`）

```
avc: denied { write } for comm="system_server" name="dsh_brok.sock"
  dev="tmpfs" ino=2529
  scontext=u:r:system_server:s0 tcontext=u:object_r:socket_device:s0
  tclass=sock_file permissive=0
```

**两个位置、两种目标类型，同样被拒。** 换位置不解决问题。

## 三、为什么上一轮看不到（重要方法教训）

R178 我看的是 `logcat | grep -c 'avc:'`，结果是 **0**，于是写「AVC 计数 0 但不能据此排除」。

这一轮改成 **`dmesg -c`** 直接抓内核审计缓冲：

```
stage=avc_before=0        ← logcat 看到的
stage=avc_after=39        ← logcat 看到的（12 秒后）
stage=dmesg_after bytes=10288   ← dmesg 里真实存在的拒绝
```

**教训：unix socket 的 `avc: denied` 只进 dmesg / audit，不进 logcat。**
只看 logcat 会得出「没有拒绝」的错误结论。这台设备上验证 SELinux 必须用 `dmesg`。

## 四、为什么三处对照都「通过」了

我先用 `su 1000` / `su 2000` / root 做对照，三处都能连上 broker（broker 日志 2→3→4）。

**原因**：`su` 只改变 uid，**不改变 SELinux 域**——这三者都还在 `u:r:su:s0`。

```
$ cat /proc/self/attr/current
u:r:su:s0
```

而真正失败的域是 `u:r:system_server:s0`（zygote fork 出的 system_server 的域）。
所以那组对照**测的不是同一个域**，结论无效。这是我这轮一开始的方法错误，自查后改的。

## 五、完整的因果链（现在全部有证据）

```
1. zygote fork system_server
2. system_server 进 nativeZygoteInit，调用 ProcessState，open("/dev/binder")
3. shim 拦截 open，改为 connect_broker()
4. connect 到 broker socket（/data/local/tmp 或 /dev/socket）
5. ★ SELinux: u:r:system_server:s0 无权 write sock_file → EACCES
6. ProcessState: "Binder driver '/dev/binder' could not be opened. Terminating"
7. SIGABRT → 进程死 → zygote 退出 → miniinit 重启
```

## 六、这条墙的性质

| 维度 | 判断 |
|---|---|
| 位置能否绕过 | ❌ 试了两处（shell_data_file / socket_device）|
| uid 能否绕过 | ❌ su 只换 uid 不换域 |
| socket 权限能否绕过 | ❌ 已确认 777 + 目录可进入 |
| 只能靠什么 | **改 SELinux policy**（`allow system_server <type>:sock_file write`）或 **permissive** |

这与「普通 App 免 root」的产品前提**直接冲突**：
改 policy 要写 `/system/etc/selinux/` 或 `magiskpolicy`，不是普通 App 能做的。

## 七、对路线的意义

之前判断的「服务命名空间未隔离」（R176）**仍然成立**，但它是**第二个墙**；
**第一个墙是 SELinux 域边界**，在它前面。

也就是说：即使我们解决了服务隔离（AMS 拿到本地 PlatformCompat），
system_server 依然连不上 broker——因为**连 broker 这一步就被拒**。

**两个墙都要过才通**，而第一个墙非 root 无解。

## 八、可交付的结论（给路线决策用）

| 路径 | 可行性 |
|---|---|
| 无 root 跑完整 system_server（连我们自己的 broker）| **不可行**（SELinux 域边界）|
| 有 root 但 permissive | 可行（R137/R138 已验证过 broker 被使用）|
| 有 root + 自定义 sepolicy | 可行，但要维护 policy |
| 有 root + 用**真实** servicemanager（不隔离）| 可行但会污染宿主（R176 已记录）|

## 九、设备状态

```
sys.boot_completed = 1
service check activity = found
system_server pid=11745 ctx=u:r:system_server:s0
getenforce = Enforcing
```

清理：`/dev/socket` 里的两个测试 socket 与 `/data/local/tmp` 的 socket 全部删除（`socks=0`）。
本轮未使用 `pkill -f zygote`。