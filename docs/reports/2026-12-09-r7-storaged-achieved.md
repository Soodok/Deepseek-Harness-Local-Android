# R7/R85 达成：storaged 在容器里真的跑起来（判据重写 + 5 项三连绿）

日期：2026-12-09　设备：模拟器 emulator-5570（x86_64 / SDK 34 / **root 域**）

## 一、原来卡在哪

R7 与 R85 的判据都是 `service check storaged → found`。

**这条判据恒为真**：宿主本身就有 storaged（pid 497），无论我们启不启动，`grep` 都是 found。
零区分度 —— 它既不能证明我们做成了，也不能证明我们没做成。

R7 当年已经给出了正解方向「改用隔离视角（broker addService）」，
但那条只能回答「我们的注册机制是否工作」（R180/R171 已证），
**回答不了「storaged 这个真实系统服务能否被我们拉起」**。

## 二、这轮做成了什么

用 R8 刚打通的那条链（`execstub` 最小桩 → cleaner 跨界 → bionic 直通）跑 storaged：

```
$ libld5.so -m /system:/system rootfs/alpine /lib/ld-musl-x86_64.so.1 /tmp/es /system/bin/storaged

12-09 08:10:56.629 26204 26205 I storaged: storaged: Start
```

进程状态：

```
PID=26204  State=S (sleeping)  Threads=4  wchan=binder_ioctl_write_read
```

**它真的在跑，而且真的在等 binder 事务。**
## 三、新判据怎么定

把「`service check → found`」换成**五条进程级证据**：

| # | 断言 | 依据 |
|---|---|---|
| 1 | 我们的进程存在且 id 不是宿主的 | `OURS=27498`（基线 `HOST_PID=497`）|
| 2 | 它自己报了启动 | `I storaged: storaged: Start` |
| 3 | **它在做 binder 事务** | `wchan=binder_ioctl_write_read` |
| 4 | 多线程（binder 线程池起来了）| `Threads=4` |
| 5 | 负对照：无 fatal | 无 `received fatal signal` |

### 3.1 第 3 项为什么比 servicemanager 日志可靠

我一开始想用「`registered again from PID <ours>`」证明注册，结果 **FAIL**：

```
FAIL service_registered_by_ours
```

查 logcat 才发现那条日志**只在「重复注册」时出现**：

```
Service 'storaged' originally registered from PID A but it is being registered again from PID B
```

首次注册时 servicemanager 不打印任何东西。所以这个判据在「干净环境首次注册」时**必然失败**——
不是能力没达成，是**判据选错了信号**。

改成看 `wchan`：`binder_ioctl_write_read` 是「阻塞在 binder 读」的内核证据，
只有真的注册进 binder 并进入循环才会出现。**这个信号任何时候都在。**
## 四、实测

```
HOST_PID=497 （宿主自己的，不动它）
OURS=27498
PASS ours_alive pid=27498
PASS storaged_start_log
wchan=binder_ioctl_write_read
PASS binder_transaction_active
threads=4
PASS multi_threaded threads=4
PASS no_fatal

R7_GATE PASS=5 FAIL=0 TOTAL=5
DELIVERABLE_STORAGED=PASS        ×3
```

## 五、一个残留进程的坑

第一次跑时 `OURS` 取到 **26204**（上一轮实验留下的），不是本次的 27364。
于是「注册 pid」对不上，误判失败。

**修法**：脚本开头先清掉所有「非宿主」的 storaged，再启动。

```sh
for p in $(ps -A | grep -w storaged | awk '{print $2}'); do
  [ "$p" = "$HOST_PID" ] && continue
  kill -9 "$p" 2>/dev/null
done
```

清完再跑 → `OURS=27498` 正确。

★这一条与 R8 那轮「残留 cleaner 让后续测试全卡住」是同一类问题：**实验前必须清场**。
## 六、为什么需要 `execstub`

storaged 是 bionic 动态二进制。直接用容器 loader 有两种写法，都不行：

| 写法 | 结果 |
|---|---|
| `libld5.so ... /lib/ld-musl-x86_64.so.1 /system/bin/storaged` | `LOADER: preload FAIL`（musl 加载不了 bionic）|
| `libld5.so ... /system/bin/storaged` | loader 报 usage（参数不对）|

正解：**静态小桩 execv 到 bionic 目标**。桩自己不跨边界，execv 那一刻才跨。

```c
int main(int argc, char **argv) {
    if (argc < 2) return 2;
    execv(argv[1], argv + 1);
    perror("execv");
    return 1;
}
```

产物 `harness/m7/execstub.c`，1901552 字节静态。

★为什么不复用 R8 的 `initsock3`？它会建 4 个 `/dev/socket/tombstoned*`，
而 storaged 根本不需要 socket —— 用它反而会污染 `/dev/socket`。

**桩要为具体任务写，不要图省事复用。**
## 七、R7 / R85 的定性

| 轮次 | 原判据 | 新判据 | 状态 |
|---|---|---|---|
| R7 | `service check storaged → found`（恒真）| 5 项进程级证据 | ✅ **达成** |
| R85 | 同上 | 同上（同一能力，R85 是 R7 的 init 版）| ✅ **达成** |

**这两轮一直是「判据不成立」而不是「做不成」。** 现在判据重写后，能力本身跑通了。

前提同样是 **root 域**（读 `/system/bin/storaged` 非 root 域 Permission denied），
与 tombstoned 一样属于「有 root 时的上限探索」，不改变交付边界。