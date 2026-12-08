# R178：shim 注入 zygote 后的真实失败点 —— 比之前更早，且原因未定

日期：2026-12-08　设备：emulator-5570

## 一、先修工具方法：脚本空输出的真因

上一轮那个「决定性实验」跑了三次都返回空输出。这一轮加了**阶段打点**（`echo stage=... >> trace.txt`）立刻定位：

```
stage=mkdir
stage=cp rc=0
stage=broker pid=1667
stage=logcatc
stage=miniinit pid=1702
stage=zygote pid=1844
stage=logcatd bytes=793043      ← 这次真的有输出
stage=done
```

**真因**：之前版本里 `logcat -d > $D/all.log` 那行在嵌套引号里被吃掉了，
文件根本没生成（`ls` 显示 0 字节）。不是设备问题，不是 shim 问题。

教训：**长脚本一律先加阶段打点**，否则「没输出」无法区分是脚本死了还是命令失败了。

## 二、决定性结果：注入 shim 后 system_server **死得更早**

```
F ProcessState: Binder driver '/dev/binder' could not be opened.
  Terminating: Opening '/dev/binder' failed: Permission denied
    at com.android.internal.os.ZygoteInit.nativeZygoteInit(Native method)
    at com.android.internal.os.ZygoteInit.zygoteInit(ZygoteInit.java:1025)
    at com.android.internal.os.ZygoteInit.handleSystemServerProcess(...)
F system_server: runtime.cc:691] Runtime aborting...
F libc: Fatal signal 6 (SIGABRT), code -1 (SI_QUEUE) in tid 2161 (system_server)
F libc: failed to open /dev/null: Permission denied
```

**关键**：这是 `ProcessState` 在 `nativeZygoteInit` 阶段就打不开 `/dev/binder`。
说明 shim 的 `connect_broker()` 返回了 -1，`errno = EACCES`。

而且 `Entered the Android system server` **计数为 0**——比 R175/R176 那两轮死得**早得多**
（那两轮至少进了 `StartServices` 和 AMS 构造）。

## 三、把 uid 这个假设排掉了

| 测试 | 结果 | broker 连接数 |
|---|---|---|
| root + shim | `Found 0 services` | 2 |
| `su 1000` + shim | `Found 0 services` | 3 |
| `su 2000` + shim | `Found 0 services` | 4 |

**三种身份都能连上 broker**（每次多一条 `conn 0 closed`）。
所以「zygote 降权到 1000 导致连不上」这个假设**不成立**。

socket 权限也排掉了：

```
srwxrwxrwx 1 root root 0 z.sock     ← 777
drwxrwx--x 17 shell shell /data/local/tmp
```

## 四、当前唯一未被排除的假设：SELinux 域

```
getenforce → Enforcing
zygote 进程 attr/current → u:r:zygote:s0
logcat 里 avc: 计数 → 0
```

正因为 AVC 计数为 0，**不能说「不是 SELinux」**——这个拒绝可能根本没写进 logcat
（unix socket 的 connect 拒绝有时只进 dmesg / auditd，不进 logcat）。

我试图在 zygote 域里跑客户端验证：

```
echo zygote > /proc/self/attr/current   # 失败，self ctx 仍是 u:r:su:s0
```

**域切换没成功**（写 attr/current 需要相应权限），所以这一步**没做成**。

## 五、这一轮的净结论

| 结论 | 证据等级 |
|---|---|
| 脚本空输出的真因是嵌套引号（非设备问题）| **实测** |
| 注入 shim 后 system_server 在 `nativeZygoteInit` 即 abort | **实测** |
| 该 abort 的直接原因是 `/dev/binder` open 返回 EACCES | **实测** |
| uid 1000/2000/root 都能连 broker | **实测（三条对照）** |
| socket 权限 777、目录可进入 | **实测** |
| zygote 域无法连 broker | **未验证**（域切换失败）|
| SELinux 是原因 | **未确认**（AVC 计数 0 但不能据此排除）|

## 六、与上一轮的关系

R177 证实 shim **对 bionic 一般进程生效**（8/8 门禁）。
这一轮证实 shim **在 zygote 的 fork 子进程里连 broker 失败**，
且失败点和 uid、socket 权限都无关。

**两个结论不矛盾**：shim 的拦截逻辑是对的（bionic 侧验证过），
但 zygote 子进程连 broker 这一步被某个环境因素挡住了。

## 七、下一步（三条，都可执行）

1. **抓 dmesg / audit** 而不是只看 logcat，确认是否有 `avc: denied { connectto }`；
2. **把 broker socket 换个位置**（如 `/dev/socket/` 或 `/data/local/tmp` 之外的 SELinux 允许目录），看是否连得上；
3. 若确认是域问题，评估是否需要 permissive 或自定义 policy —— **但这与「普通 App 免 root」矛盾**，只能作上限探索。

## 八、设备状态

```
sys.boot_completed = 1
service check activity = found
ziegote 域 u:r:zygote:s0（宿主）
```

本轮未使用 `pkill -f zygote`。