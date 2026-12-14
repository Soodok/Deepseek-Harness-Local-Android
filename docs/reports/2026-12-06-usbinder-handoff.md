# 用户态 binder / Android 服务栈 —— 交接文档

> 日期：2026-12-06
> 执行域：真机 OnePlus PLZ110（Android 16 / arm64 / KernelSU），普通应用 UID `u0_a501` 与 `shell(2000)` 双域都验过
> 代码位置：`dsh-linux-runtime/src/usbinder/`（C，NDK 28.2 构建）
> 计划与逐日证据：`dsh-android/docs/reports/2026-12-05-android-services-plan.md`

---

## 一、这个项目在做什么

目标：**不 root、不改内核、不依赖 namespace**，在普通 Android 进程里实现一套用户态 binder，
让 Android 的服务模型（servicemanager → 服务 → 客户端）能跑起来，最终为"在 App 内启动 Android 系统服务"
（init → zygote → system_server）铺路。

依据：`docs/reports/2026-12-05-android-in-android-reverse.md` 对两家商业产品（光速虚拟机 / VMOS）的逆向结论——
它们都不需要 PID 1、不需要 namespace，**第一块基石是 syscall 服务器，其中 binder 必须自己实现**。

---

## 二、当前进度（P0–P3 已完成并验收）

| 阶段 | 内容 | 状态 | 验收证据 |
|---|---|---|---|
| P0 | broker + 服务注册表 + shim（LD_PRELOAD 接管 open/ioctl/mmap） | ✅ | 自有两进程 `reply=echo:hi` |
| P0.5 | 独立测试 App（lab-usbinder） | ✅ | 普通应用 UID 下界面打出 `reply=echo:hello-from-app` |
| P1 | servicemanager 兼容（getService/checkService/listServices/ping） | ✅ | 真实 `/system/bin/service list` / `check` |
| P2 | 属性层（`__system_property_get/find/read_callback/foreach`） | ✅ | 真实 `/system/bin/getprop demo.prop` → `usbinder-ok` |
| P3 | AIDL 服务闭环（code 5 注册 + 事务进出） | ✅ | AIDL 注册后被真实 `service check` 认出；事务回包 `aidl-server:hi` |
| P4 | 真实客户端打到我们的服务（dumpsys / service call / cmd） | ✅ 已通 | `dumpsys activity` 输出 `usbinder-dump-ok svc=activity`；`service call demo.aidl 2 …` 拿到结构化 Parcel；`cmd demo.aidl hello world` 输出 `shell-ok svc=demo.aidl args=hello world` 且 rc=0（含反向回调，见 P4 续二） |
| D | syscall 服务器（ptrace，未修改的 AOSP 二进制不设 LD_PRELOAD） | 🟡 原型通 | 未修改 `service check/list`、`dumpsys activity`、`toybox` 均在跟踪器下原样工作（见「任务 D」）；`cmd` 的反向回调未通 |
| P5 | init / zygote / system_server | ❌ 未开始 | 需要系统级 syscall 服务器，工程量最大；D 的 ptrace 原型是它的前置，但反向回调与纯读阻塞还要补 |

### 当前真机验收原文

```
$ /system/bin/service list
Found 1 services:
0	demo.aidl: []

$ /system/bin/service check demo.aidl
Service demo.aidl: found
$ /system/bin/service check no.such.svc
Service no.such.svc: not found

$ LD_PRELOAD=libprop_shim.so /system/bin/getprop demo.prop
usbinder-ok

$ ./client_aidl demo.aidl hi
status=0 reply=aidl-server:hi
--- server
txn code=2 tok=demo.aidl arg=hi
```

### 设备端回归（唯一权威判据）

```
adb push <所有二进制与 shim> /data/local/tmp/usbinder/
adb shell "su 2000 sh /data/local/tmp/usbinder/regression.sh"
```

最后一次结果：**9 项 ALL PASS**（client2 echo / client_aidl echo / service list / service check /
service check missing / getprop demo.prop / getprop list / service check (aidl reg) / aidl server txn）。
负对照：把 `libbinder_shim.so` 改名再跑必须转红（脚本 exit 1）。

### P4 小节：dumpsys 输出原文（任务 A，2026-12-06 夜，提交 `764077a`）

fd 透传实现后，真实 `dumpsys` 经 shim 得到的输出（原文，未删改）：

```
$ setsid ./broker &  ;  setsid env LD_PRELOAD=libbinder_shim.so ./server_aidl activity &
$ LD_PRELOAD=/data/local/tmp/usbinder/libbinder_shim.so timeout 10 /system/bin/dumpsys activity; echo dumpsys-rc=$?
usbinder-dump-ok svc=activity
dumpsys-rc=0
--- server log
addService(name=activity) status=0
txn code=DUMP fd=4
```

负对照（同一条 dumpsys，去掉 shim，走真实 servicemanager）：

```
$ timeout 15 /system/bin/dumpsys activity > out.txt; echo rc=$?
rc=0
out.txt: 75858 行
---- TIME 2026/12/6 09:18:18 ----
ACTIVITY MANAGER SETTINGS (dumpsys activity settings) activity_manager_constants:
  max_cached_processes=1024
  ...
grep -c usbinder-dump-ok out.txt  -> 0
```

设备端回归（10 项，`su 2000 sh regression.sh` 原文）：

```
PASS client2 echo
PASS client_aidl echo
PASS service list
PASS service check
PASS service check missing
PASS getprop demo.prop
PASS getprop list
PASS service check (aidl reg)
PASS aidl server txn
PASS dumpsys activity (fd passthrough)
ALL PASS
```

回归负对照：`mv libbinder_shim.so libbinder_shim.so.neg` 后运行 → 7 项 FAIL（client2 / client_aidl / service list / service check / service check (aidl reg) / aidl server txn / dumpsys），3 项 PASS（check missing 与两个 getprop：属性层走独立的 libprop_shim，符合预期），`SOME FAILED`，脚本 rc=1；恢复后再次 ALL PASS。

**关于 DUMP 的 fd 方向（纠正上一版计划）**：上一版写的是「服务建 pipe，把读端放进回复」，方向是反的。
AOSP 的约定是 dumpsys 把**自己的输出端**以 `BINDER_TYPE_FD` 对象放进 DUMP 请求，服务写入这个 fd，
写完关闭自己的副本，dumpsys 读到 EOF 即结束。本实现按此约定做（`server_aidl.c` 的 `DUMP_TXN` 分支）。

### P4 续：service call 结构化回复 + ndk_server 常驻（任务 B / C，提交 `240bf53`）

真实 AOSP 客户端 `service call` 打到我们的 AIDL 服务（请求里的严格模式头 / SYST 头 / token / 参数全部由服务端解析）：

```
$ LD_PRELOAD=libbinder_shim.so /system/bin/service call demo.aidl 2 s16 android.os.IServiceManager s16 hi
Result: Parcel(
0x00000000: 00000000 00000026 00690061 006c0064 '....&...a.i.d.l.'
0x00000010: 0073002d 00720065 00650076 003a0072 '-.s.e.r.v.e.r.:.'
0x00000020: 006e0061 00720064 0069006f 002e0064 'a.n.d.r.o.i.d...'
0x00000030: 0073006f 0049002e 00650053 00760072 'o.s...I.S.e.r.v.'
0x00000040: 00630069 004d0065 006e0061 00670061 'i.c.e.M.a.n.a.g.'
0x00000050: 00720065 00000000                   'e.r.....        '))
```
解码：status=0，String16 长度 0x26(38)，内容 `aidl-server:android.os.IServiceManager`。
服务端日志：`txn code=2 tok=demo.aidl arg=android.os.IServiceManager`（真实请求参数被正确解析）。

B（ndk_server）修复前后：

```
修复前（logcat 原文）：
E IPCThreadState: *** BAD COMMAND 0 received from Binder driver
F IPCThreadState: getAndExecuteCommand(fd=3) returned unexpected error -2147483648, aborting
ndk_server-rc=134
修复后：
addService(demo.ndk) status=0
ndk server ready pid=27338
ndk_server-rc=124        （常驻，6 秒超时退出，无 abort）
```

设备端回归（11 项，`su 2000 sh regression.sh` 原文）：

```
PASS client2 echo
PASS client_aidl echo
PASS service list
PASS service check
PASS service check missing
PASS getprop demo.prop
PASS getprop list
PASS service check (aidl reg)
PASS aidl server txn
PASS service call (structured reply)
PASS dumpsys activity (fd passthrough)
ALL PASS
```
负对照：去掉 `libbinder_shim.so` 后 FAIL（脚本 exit 1）。

**关于 INTERFACE 回复（C 的排查记录）**：在修复前，`service call` 拿到 handle 后会发 INTERFACE 并报 "does not exist"。
我试了四种 INTERFACE 回复形态（原样 / 带 status / 空 / 固定字符串），结果一样，因此**不是回复内容的问题**；
真正原因是读缓冲里 parcel 字节被当成命令（同 B）。修后 `service call` 直接成功。

**未验证项（诚实列出）**：
- `cmd`：已测，见 P4 续二（客户端 → 服务的 fd 透传与服务 → 客户端的反向回调都已通）；
- 回复方向（服务 → 客户端）携带 fd 的路径与请求方向共用同一套代码，但**没有真机用例**；
- 单帧多 fd、超过 `UB_MAXFD`(16) 的情形未测；
- 只测了 arm64；x86_64 未编、未测；
- 第一次跑回归时，因 Git Bash 把 `/data/local/tmp` 转成 Windows 路径，新二进制**没有推上机**，那次 ALL PASS 跑的是旧二进制，已作废；推送后用 md5 校验（`6961a424…` / `7b0d3c70…`）再重跑。

### P4 续二：cmd shellCommand 与反向回调（2026-12-06 深夜）✅

`cmd demo.aidl hello world` 原先卡死（rc=124）。拆开查到三处独立根因：

1. **线程共用一条 socket**（shim，提交 `1297c4e`）：libbinder 线程池线程阻塞在读上，和主线程共用 socket 时会占住整条流。现在按 (binder fd, tid) 每线程惰性建一条连接。
2. **反向回调无路由**（broker，提交 `f7580aa`）：`shellCommand` 的 parcel 带着客户端本地的 `ResultReceiver` binder，服务必须能回调它。broker 为它建节点（BINDER → HANDLE，按 owner 连接的 `SO_PEERCRED` 进程号分组）；服务对节点的事务投递给**同进程的空闲 looper 线程**（`pick_reader` 优先纯读线程，并立即投递，不等 200 ms 轮询）。
   最初投给了 cmd 的主线程——它正阻塞等自己这次调用的回复，之后不再读，回调永远停在队列里。
3. **回调接口描述符**：用 `android.os.IResultReceiver` 时 cmd 永远等不到结果（rc=124）；改成 `com.android.internal.os.IResultReceiver` 后 cmd 正常退出（rc=0）。这是**实测结论**：cmd 是 stripped 二进制，没有符号可查，未对照 AOSP 源码。

另有一处服务端 bug（同一提交）：`shell_scan` 把「第一个 FD 对象偏移为 0」误判成「未找到」，参数被整体丢掉（输出 `args=`）。改为单独返回 found 标志。

**真机原文**（uid 2000，`su 2000`）：
```
$ cmd demo.aidl hello world ; echo cmd-rc=$?
shell-ok svc=demo.aidl args=hello world
cmd-rc=0
```
服务端日志：`txn code=SHELL fds=3 [5,6,7] binder_fd=4 rr=3 args=hello world`。
参数解析的依据：parcel `dsize=164`、`osize=40`，即 3×24（fd）+ 4（计数）+ 40（"hello"+"world"）+ 2×24（binder）。

**回归**：`regression.sh` 13/13 ALL PASS（新增 `cmd shell out (fd passthrough)`、`cmd exits 0 after reverse callback`）。
负对照：把 `libbinder_shim.so` 改名后 **10 项 FAIL**、`NEG_RC=1`，随后改回（md5 `2b3314cafb…` 校验一致）。
> 更正：提交 `f7580aa` 的提交信息写的是「9 项 FAIL」，实际数到的是 10 项，以本处为准。

**ndk_server**：仍注册并常驻（`NDK_RC=124`），broker 的线程路由改动未影响它。

**未验证 / 已知限制**：
- 反向回调只在 `cmd` 上验证过一个客户端；`dumpsys` 没有回调路径；
- 回调按 `resultCode=0`、`Bundle=null` 发送，没有携带真实数据；
- 描述符是实测结果，不是读源码得到的；
- broker 只改写请求中 **客户端 → 服务** 方向的 BINDER 对象，服务返回的对象没有翻译；
- 服务端没有注册 pool 线程（服务只有一个主循环线程）；
- 线程连接不回收：每个 (fd, tid) 一条，线程退出后 socket 仍保留。

---

## 三、实现要点（照抄这些，别重新发明）

### 3.1 传输层
- shim 把 `/dev/binder` 的 open 重定向到 Unix socket（`USBINDER_SOCK`，默认 `/data/local/tmp/usbinder.sock`）；
- 帧头 `ub_hdr{magic 'UBIN', type, write_size, read_size}`；type 1 = 请求，type 2 = 回复；
- ioctl(BINDER_WRITE_READ) 整帧转发；BINDER_VERSION 本地回 8；SET_CONTEXT_MGR/MAX_THREADS 直接成功；
- mmap(binder fd) → 匿名映射。

### 3.2 必须拦的符号（少一个就静默漏接）
`open` / `open64` / `openat` / `openat64` / `__openat` / **`__open_2`** / **`__openat_2`** / `ioctl` / `mmap`。
> libbinder 实际用的是 fortify 形态 **`__open_2`**；只拦 open 系会全部漏掉，表现为"shim 明明加载了但 service 连到真 servicemanager"。

### 3.3 指针与偏移（双向对称）
- 请求方向：`tr.data.ptr.buffer` 是**客户端进程内指针** → shim 把 parcel 拷进帧、改成帧内偏移；
- 回复方向：把偏移还原成**真实指针**，`offsets` 偏移表同样要还原；
- 单程请求（read_size=0）多出来的回复必须丢弃，否则写穿客户端缓冲。

### 3.4 三个必须上报/处理的字段
1. **`bwr.write_consumed`**：内核会告诉 libbinder"写缓冲消费了多少"。不设置在，libbinder 认为命令没写出去，
   会把同一批命令**反复追加重发**（实测 68→136→204）。这是所有"ping 无限重试"的总根因。
2. `bwr.read_consumed` 按实际回包大小填。
3. 无回复命令（BC_FREE_BUFFER / BC_ACQUIRE / BC_RELEASE）也要回**空读**，否则客户端永久阻塞。

### 3.5 servicemanager 兼容细节（本机实测，勿照抄头文件）
- `BR_SPAWN_LOOPER` 本机是 **0x720c**（NDK 头写的是 0x720d）；
- PING（code `0x5f504e47`）回复 = `0x720c + BR_TRANSACTION_COMPLETE + BR_REPLY`；
- 事务码：addService=**5**、getService=**4**、checkService=**2**、listServices=**6**、INTERFACE=0x5f4e5446；
- **（2026-12-06 纠正）`0x720c` 是 `BR_NOOP`（`_IO('r',12)`），不是 `BR_SPAWN_LOOPER`；`BR_SPAWN_LOOPER` = `_IO('r',13)` = 0x720d。** 旧表写错了，pong 发的 0x720c 对 libbinder 来说是无害的 NOOP；
- getService/checkService 回复 = **52 字节布局 + 双偏移 `[20,0]`**（单偏移 `[20]` 会被读成 null）；
- listServices 回复 = `[status][count][String16...]`；
- 服务的 INTERFACE_TRANSACTION 由 broker 代答（服务端不用实现描述符查询）。

### 3.6 进程健壮性
- broker 必须 `signal(SIGPIPE, SIG_IGN)`，否则第一个客户端退出后回包会**直接杀死 broker**（第二个客户端必挂）；
- 读失败要摘除连接（`drop_conn`），poll 循环要防越界。

### 3.6b fd 与偏移表的实测事实（2026-12-06 核对 NDK 头）
- `BINDER_TYPE_FD` = `B_PACK_CHARS('f','d','*',0x85)` = **`0x66642a85`**（上一版写的 0x73666426 是错的，别照抄）；
- `binder_size_t` 为 u64：`offsets` 表的每一项是 **8 字节**，`offsets_size` 以字节计。真机回复 `[20,0]`（offsets_size=8）
  即一项 u64 = 20，这也是它必须是 8 字节的原因；
- flat_binder_object 为 24 字节：type(4) flags(4) handle/binder(8) cookie(8)，FD 对象的 fd 在 +8；
- 随帧 fd 用 `SCM_RIGHTS` 挂在**帧头的第一次 sendmsg** 上，接收端必须用 `recvmsg` 读帧头；
- 请求方向 BR/BC 命令流：`[cmd][tr][parcel][offsets]` 紧邻，解析时要跳过 offsets 段。

### 3.6c read_consumed 只覆盖 [cmd][tr]（2026-12-06，修 ndk_server abort）
- 真实内核里 parcel 与 offsets 在 mmap 区，**不在命令流里**；libbinder 只解析 `read_consumed` 之内的命令；
- 我们的 broker 把 parcel 内联在读缓冲里。若 shim 报告整帧长度，libbinder 会把 parcel 字节当命令读（见 §四-3 的 BAD COMMAND 0）；
- 所以 shim 对带数据的 BR_REPLY/BR_TRANSACTION 只报告 `4 + sizeof(tr)`，parcel 留在缓冲里，由 tr 里的指针访问；
- **连带影响**：自写的原始客户端（`server.c`/`client2.c`/`client_aidl.c`/`server_aidl.c`）用 `read_consumed` 判界时必须改成按缓冲容量判界；
  否则 addService 的回复会被判成失败（实测 `demo.echo` 注册失败、整条回归红）。

### 3.7 属性层必须独立成 .so
`libprop_shim.so` 单独提供 `__system_property_get/find/read_callback/foreach`。
**不要**混进 `libbinder_shim.so`：`service list` 启动时要读真实属性，被我们接管后拿不到真值会**直接卡死**（实测 rc=124）。

---

## 四、已知问题（按优先级）

1. ~~fd 透传缺失~~ **已解决（2026-12-06，提交 `764077a`）**：shim 用 `SCM_RIGHTS` 随帧带 fd → broker 排队并转发 →
   接收端 shim 把 `BINDER_TYPE_FD` 对象的 handle 换成真实 fd。`dumpsys activity` 已有输出，见 P4 小节。

2. **NDK 客户端事务不可用**
   `AIBinder_prepareTransaction` 对本机任何 remote binder 恒 **-38**（直接调用 / `dlsym` / 真实系统服务 / root 与 shell 身份都一样），
   而同一 binder 上 `AIBinder_ping` 返回 0；`AIBinder_transact` 必须配 prepare 产出的 parcel，手工 parcel 一律 **-22**。
   → 我们自己的 AIDL 客户端改用自写 C（`client_aidl.c`）绕过；如需 libbinder 侧回归，走 C++ libbinder（需 AOSP 头）。

3. ~~服务端 joinThreadPool abort~~ **已解决（2026-12-06，提交 `240bf53`）**
   根因：broker 把 parcel 内联在读缓冲里（紧跟 tr），shim 把整帧报成 `read_consumed`，libbinder 把 parcel 字节当成下一条命令读到 0，
   logcat 原文 `*** BAD COMMAND 0 received from Binder driver` → `getAndExecuteCommand ... aborting`（SIGABRT，rc=134）。
   修法见 §3.8。修后 `ndk_server` 常驻（6 秒超时退出，rc=124）。
   注意：`-2147483648` 就是 libbinder 的 `UNKNOWN_ERROR`（INT_MIN），它只是结果码，真正的错误记在 logcat 里，不在 stdout。

---

## 五、下一步计划（建议顺序 + 验收判据）

### 任务 A：fd 透传 —— ✅ 已完成（2026-12-06，提交 `764077a`）
- 验收结果：带 shim 的 `dumpsys activity` 输出 `usbinder-dump-ok svc=activity`，rc=0；去掉 shim 输出真实 activity 内容，计数 0；回归 10 项 ALL PASS；去掉 shim 回归转红。原文见 P4 小节。
- 与原计划的差异：DUMP 的 fd 方向是客户端 → 服务（dumpsys 的输出端），服务不建 pipe 回传（原描述有误）。

### 任务 B：服务端 looper（joinThreadPool 的 INT_MIN abort）—— ✅ 已修（2026-12-06，提交 `240bf53`）
- 根因与修法见 §3.6c 与 §四-3；**验收**：`ndk_server` 常驻（rc=124，非 134）。
- 未做：NDK 客户端的 `AIBinder_prepareTransaction` -38 仍未查（与本项无关，独立问题）。

### 任务 C（原 B）：真实客户端拿到结构化返回 —— ✅ 完成
- `service call demo.aidl 2 …`（真实 AOSP `service`，libbinder 解码）已拿到结构化 Parcel，见 P4 续；
- `cmd demo.aidl hello world`（真实 AOSP `cmd`，含反向回调）rc=0 且输出服务端的结构化结果，见 P4 续二。

### 任务 D：syscall 服务器雏形（P5 前置）—— 🟡 原型通（提交 `70aac53`）

**机制选择**（实测依据见下）：用 ptrace，不用 seccomp+SIGSYS 与 linker 替换。
- seccomp+SIGSYS 要在目标进程内安装过滤器并在信号处理里模拟 syscall，等于要目标配合，不算"外部"服务器；
- linker 替换（VMOS 路线）要换掉动态链接器，侵入太大，且会牵连整个进程启动链；
- ptrace 不改目标、不需要 LD_PRELOAD，由启动器 `TRACEME` 后在 syscall 入口/出口改写。代价是每个 syscall 两次上下文切换，且要处理多线程与阻塞读（见限制）。

**前置实测**（`su 2000` 下，`ptrace_probe`）：
```
tracee 25187 stopped at exec
...
  openat(/dev/__properties__/property_info)
  ...
tracee exited rc=0 after 1048 syscalls
total syscalls=1048 openat=59
```
内核 `6.12.38-android16`，SELinux Enforcing，`/proc/sys/kernel/yama` 不存在（无 Yama 限制）。

**实现**：`src/usbinder/syscall_server.c`。
- `openat("/dev/binder")` → 路径改成 `/dev/null`（内核给真实 fd），登记 fd 并连 broker；
- `ioctl(BINDER_WRITE_READ)` → 经 `/proc/<pid>/mem` 读 bwr、parcel、offsets（指针先去掉 tag：实测 `0xb4…`，不去会 EINVAL）；parcel 里的 fd 用 `pidfd_getfd` 复制，随帧头 SCM_RIGHTS 发出；回复写回读缓冲，并更新 write/read_consumed；
- `ioctl(BINDER_VERSION / SET_MAX_THREADS / ENABLE_ONEWAY_SPAM_DETECTION)` 与 shim 一致；
- `mmap(binder fd)` → 匿名私有映射；
- 多线程：`PTRACE_O_TRACECLONE`，每线程独立的入口/出口状态（`struct tst`）。

**踩过的坑（都是实测才发现）**：
1. 指针带 tag（`0xb4…`），`/proc/pid/mem` 返回 EINVAL → BWR 全部 `-EFAULT`；
2. `SET_MAX_THREADS` 原先返回 ENOTTY（libbinder 会认为线程上限为 0）。改成与 shim 一致返回 0 是必要的，但**单独改它修不好 dumpsys**——改后仍报 `Error with service 'activity' while dumping: -25`，真正原因是下面第 3 条；
3. `dumpsys` 会 `clone` 一个线程，线程不受控时它的 binder ioctl 落到 `/dev/null` 上也报 -25（`clone=1` 的 UB_TRACE 证据）→ 改为 `PTRACE_O_TRACECLONE`；
4. 空的纯读（looper 等待工作）若同步等 broker，会把整个串行跟踪循环卡死 → 原型里立即返回 0 并让出 1ms。

**真机原文**（uid 2000，**不设 LD_PRELOAD**）：
```
== A: unmodified service check (ptrace, no LD_PRELOAD)
Service demo.aidl: found
[sysrv] tracee exited rc=0 (syscalls=1568)
== B: unmodified service list (ptrace)
Found 1 services:
0	demo.aidl: [demo.aidl]
== C: negative control - same client without tracer
Service demo.aidl: not found
== D1: unmodified service call (structured reply)
Result: Parcel(00000000 00000026 00690061 006c0064 ...)   → aidl-server:...
== D2: unmodified dumpsys activity (fd passthrough, threads traced)
usbinder-dump-ok svc=activity
[sysrv] tracee exited rc=0 (syscalls=1624, threads seen=1)
[sysrv] binder-related syscalls=17, clone=1
```
（D1 的 `rc=141` 是 `head` 提前关管道的 SIGPIPE，不是服务端错误。）

**回归**：`regression.sh` **17/17 ALL PASS**（新增 4 项：`syscall_server runs toybox (no preload)`、`syscall_server service check (unmodified)`、`no tracer: service check misses demo.aidl`、`syscall_server dumpsys activity (unmodified)`）。
负对照：改名 `libbinder_shim.so` 后 **12 项 FAIL**、`NEG_RC=1`，恢复后 md5 `2b3314cafb…` 校验一致。

**未通 / 限制（诚实列出）**：
- **`cmd` 的反向回调未通**：`cmd demo.aidl hello world` 能把 `shell-ok svc=demo.aidl args=hello world` 写到 out fd（请求方向的 fd 透传 OK），但 cmd 收不到 ResultReceiver 的回调，rc=124。原因：空纯读被立即返回，不再有任何东西投递给 looper 线程。要补的是：每线程一条 broker 连接 + 纯读挂起/轮询（与 shim 的 `1297c4e` 同理），以及把节点回调投递到跟踪进程里的 looper 线程；
- 回复里带 fd 对象时无法装进被跟踪进程的 fd 表，目前丢弃并计数（`g_unsupported_fd_reply`）；
- 仅 arm64 编译与测试，x86_64 未测；
- 被跟踪进程的 `MAXB=16` 个 binder fd、`MAXT=64` 个线程都是写死的上限；超过时 openat 返回 ENOSPC（登记满时）。
- 服务端仍是 LD_PRELOAD 的 `server_aidl`：D 验收的是**客户端**未修改，不是服务端。

### 任务 E：init/zygote/system_server（远期，按周计）
- 前置：任务 A–D 全绿 + 属性区完整实现 + SELinux 标签伪造 + cgroup 委派；
- **验收**：`system_server` 启动并注册 `activity` 等服务，`service list` 能看到系统服务。

---

## 六、复现与开发流程

### 构建
```
cd dsh-linux-runtime/src/usbinder
sh build.sh arm64          # 需要 NDK 28.2（路径见 build.sh）
```
产物：`broker-arm64`、`shim`(`libbinder_shim-arm64.so`)、`libprop_shim-arm64.so`、
`server-arm64`、`server_aidl-arm64`、`client2-arm64`、`client_aidl-arm64` 等。

### 部署
```
adb push *-arm64 /data/local/tmp/usbinder/   # 注意改成不带 -arm64 的目标名
adb shell chmod 755 .../broker .../server* .../client*
```

### 回归
```
adb shell "su 2000 sh /data/local/tmp/usbinder/regression.sh"
# 期望 ALL PASS；负对照（删 shim）必须 SOME FAILED 且 exit 1
```

### 调试开关
- broker：`UB_TRACE_B=1`（逐条命令）、`UB_DUMP=1`（hex）、`UB_DUMP_STRUCT=1`（事务字段）、`UB_PASS=1`（透传真实内核，抓字节）
- shim：`UB_TRACE=1`（写/读/回复字节）、`UB_PASS=1`（不接管，只观察）
- 属性：`libprop_shim.so` 与 binder shim 分开加载

---

## 七、红线（别踩）

1. 不要在手机上做 `rm -rf`，删除前先 `umount` 并确认没有挂载点（本项目曾因此把测试机卡死）。
2. 不要把属性接管混进 binder shim（会让 `service` 卡死）。
3. 判据不要写成宽匹配（`"found"` 会被 `"not found"` 假绿），必须用精确短语并做负对照。
4. 改帧解析/指针/回包形态后，**先跑 regression.sh**，全绿再继续。
5. 真机上的 `/data/local/tmp/usbinder` 只放二进制，不要往里塞日志与备份。

---

## 八、提交索引（本轮相关）

`dsh-linux-runtime`
- `f17ff6b` P1 完成（service list/check）
- `63024f5` P2 属性层 + 回归脚本
- `91e282e` SIGPIPE 修复 + AIDL 形态端到端
- `8661486` AIDL 服务闭环（code 5 注册 + 事务进出）
- `57acd3d` 回归判据收紧（假绿修复）
- `61c8fb7` dlsym 对照（prepareTransaction -38）

`dsh-linux-runtime`（本轮）
- `1682983` build.sh 退出码修正（ls 文件名）
- `764077a` fd 透传（SCM_RIGHTS）+ DUMP 分支 + regression 第 10 项
- `240bf53` read_consumed 只覆盖 [cmd][tr]（修 ndk_server abort）+ 严格模式头解析 + regression 第 11 项（service call）
- `1297c4e` shim 按线程建立 broker 连接（阻塞读不再占住共享 socket）
- `f7580aa` 反向 binder 回调（节点表 + SO_PEERCRED 分组 + 单向事务）+ SHELL_COMMAND + regression 第 11–12 项（cmd）；dumpsys 顺延为第 13 项
- `70aac53` 任务 D 原型：ptrace 版 syscall 服务器（`syscall_server`）+ regression 新增第 11–13 项（toybox、未修改 service check、无跟踪器负对照）与第 17 项（未修改 dumpsys）；此后共 17 项

`dsh-android`
- `92aeaf29` P1 验收原文
- `d6ae88fa` P2 与负对照
- `83c0c923` AIDL 闭环验收
- `c4a8f59a` AI_CONTEXT 交接补记
- `9ff83a4e` dumpsys 到达服务 + fd 透传为下一步

## 稳定性修复：cmd 反向回调偶发丢失（2026-12-06 02:3x，提交 `fece4a2`）

现象：`cmd demo.aidl hello world` 约 10–20% 概率超时（rc=124），两种形态——
① 已经打印 `shell-ok` 但退出不了；② 什么都不打印。

三个根因（都实测定位）：

1. **反向回调投错了连接**：`pick_reader` 找不到纯读线程时会回落到「同进程任意阻塞读的连接」，
   而那个连接往往正在等某个事务的 **reply**；它把收到的 `BR_TRANSACTION` 当成回复处理，回调就此丢失。
   修法：反向回调**只投给 `pure_read` 的空闲 looper 线程**，没有就按 pid 挂起（`g_pend`），
   等该进程下一次纯读或 poll 超时时再投。
2. **挂起队列的刷新路径写错**（我在加挂起队列时引入的）：poll 超时分支在 `out_n==0` 时也调用
   `deliver_queued()`，`out[0]` 为空 → 给客户端发了一个空读，客户端从此等不到回调。
   修法：刷新分支区分「本连接有排队帧」与「只有 pid 挂起帧」，后者走 `pend_deliver_for()`。
3. **回归脚本自己的竞态**：`pkill` 只发信号不等退出，下一段启动的客户端可能连到**正在退出**的旧 broker。
   修法：cleanup 等 broker/server/server_aidl/ndk_server 进程全部消失（最多 5s）再删 socket、再 sleep 0.2。

证据：

```
# 修复前：15 次里 3 次失败
ok=12 bad=3
# 修复后：连续两轮各 15 次，0 失败
ok=15 bad=0   (×2)
# 回归连续 5 次
run 1..5: ALL PASS
```

同时把 `ndk_server` 的长驻检查补进回归（第 16/17 项）：
`ndk_server alive after 3s` 与 `ndk_server registered (joinThreadPool)`，回归现为 **17 项**。


## 任务 D 续：追踪模式下的反向回调已打通（2026-12-06 02:4x，提交 `65f47a0`）

**问题**：`syscall_server /system/bin/cmd ...` 能打印 `shell-ok` 但 rc=124（挂死）。
根因在追踪器：纯读（`write_size=0 && read_size>0`）时它直接给 tracee 报"没有数据"并睡 1ms，
**从不真的向 broker 要一次读**，所以排队的反向回调永远送不到 tracee。

**修法**：给帧协议加 `type=3`（非阻塞读）。追踪器纯读时发 type=3，broker 有排队/挂起帧就回，
没有就立刻回空；追踪器把回来的帧 `fix_reply` 后写进 tracee 的读缓冲。

**证据**（未修改的 cmd，不设 LD_PRELOAD）：

```
$ timeout 15 ./syscall_server /system/bin/cmd demo.aidl hello world
shell-ok svc=demo.aidl args=hello world
[sysrv] tracee exited rc=0 (syscalls=1791, threads seen=1)
[sysrv] binder-related syscalls=159, clone=1
rc=0
```

回归新增第 18 项 `syscall_server cmd (reverse callback, unmodified)`。

### 仍未定位的偶发（已如实标注）

shim 路径的 `cmd` 在**冷启动后第一次**约 1/10 概率 rc=124、**空输出**（连 `shell-ok` 都没有）。
已排除：反向回调投递（改成只投纯读线程 + 挂起队列后压测 15×2 全绿）、回归脚本进程竞态（cleanup 已等进程退出）。
仍未排除：fd 透传在冷启动时的竞态（空输出意味着 cmd 没拿到 out fd 的内容）。
回归里对该项做了**一次可见重试**（打印 `(cmd retried once)`），两次都失败仍判 FAIL。
**2026-12-06 03:0x 补充证据（冷启循环 12×3 轮，命中 1/10）**：

```
iter 0 FAIL rc=124 out=[]
--- srv.log:   addService(name=demo.aidl) status=0     ← 服务端从未收到该事务
--- broker.log:
broker ready at /data/local/tmp/usbinder.sock
addService demo.aidl -> handle 1
conn 2 closed
conn 1 closed
```

即：**服务端从未收到 shellCommand**，broker 只看到两个连接被 accept 后又在超时被杀时关闭。
所以问题不在 fd 透传/反向回调，而在**更早的建连或首帧阶段**（cmd 已连上 broker，但首帧没有走完）。
定位建议：给 broker 的 accept/首帧加一条**低成本计数日志**（不打印字节，只记「conn N connected / first frame type/size」），
在冷启循环里复现后即可判定是「shim 连上但没发首帧」还是「broker 收到了但没解析」。

定位建议（旧）：在 broker 收到 shellCommand 时记录「帧内 FD 对象数 vs 随帧 SCM_RIGHTS 的 fd 数」，
不一致即命中；或在 shim 接收侧记录 fd 改写前后的编号。


## M1 达成：真实系统服务二进制接入（2026-12-07）

判据：**未修改的 AOSP 服务端二进制**注册进我们的用户态 servicemanager，**未修改的 AOSP 客户端**能看到它。

```
$ service list      → Found 3 services: incident / drm.drmManager / gpu
$ service check drm.drmManager → found
$ service check no.such        → not found
```

### 这一代 Android 的真实协议（实测，不是猜）

| 项 | Android 14（模拟器） | 说明 |
|---|---|---|
| getService | code 4，回复 32 字节 nullable-binder 布局 | `[0][type][flags][handle][pad][cookie(8)][0x0c]` + offsets(u64)=[4] |
| service check | code 2，同样是 nullable-binder | 不是 bool；missing 时 type=0x73622a85、handle=0、osize=0 |
| listServices | 无参数（parcel 只有描述符） | 回复 `[status][count][String16...]` |
| addService | 描述符在前，服务名是最后一个 String16 | 回复必须是 `status=0`（原先把 handle 当 status，incidentd 因此退出） |
| 同名注册 | 第二次返回 `-17 (EEXIST)` | 不覆盖 |
| servicemanager 句柄 | 0（context manager） | 早先误用 1000 |

### 服务矩阵（可复现）

`sh matrix.sh`：5 项断言（broker 日志注册行 / list 恰为 1 个 / list 含服务名 / missing→not found / 杀进程后清理），
附负对照 `sh matrix.sh negative`（不加载 shim，真实系统 287 个服务 → 证明判据有区分力）。

### 模拟器 vs 真机（哪些结论只在模拟器成立）

| 项 | 模拟器 emulator-5570 | 真机 PLZ110 |
|---|---|---|
| Android / SDK | 14 / 34 | 16 / 36（vC552 引擎） |
| getService 回复布局 | 32 字节（本仓库默认对 SDK≤34 启用） | 52 字节（SDK≥35 启用，待 R14 真机复验） |
| /data/local/tmp 下 bind Unix socket | 需 `adb root`（shell 域被 SELinux 拒） | shell(2000) 可 |
| 真实服务集合 | 287 个（AOSP 镜像） | 系统完整，含厂商服务 |
| ptrace 追踪 | 可用（同上） | 可用（已验证 service/dumpsys/cmd） |

### 已修：冷启 cmd 偶发挂死（1/10）的根因

shim 里组帧用的 `g_rw_buf` 是**进程级静态缓冲**，而 `cmd` 有主线程 + looper 线程**同时**走 binder 往返 →
两个线程互相踩帧。失败现场：客户端发出 68 字节的 ping 帧，broker 收到的却是空帧并回 0 字节，
客户端此后永久等回复（`wchan=unix_stream_read_generic`，而 broker 自己 `wchan=do_sys_poll`，并没有卡死）。

修法：`static __thread uint8_t g_rw_buf[RW_MAX]`。修完冷启压测 20×2 全 0 失败（修复前 4/20）。

### 已修：miniinit 拉起的服务"没注册"的假象

`miniinit` 组装子进程环境时只拷了 **前 8 个** environment 变量，`LD_PRELOAD` 和 `USBINDER_SOCK` 恰好排在后面 →
被拉起的服务根本没加载 shim，binder 调用走真实内核，表现就是"服务起来了但没注册"。
修法：把父进程**全部**环境传下去。修完 `init.rc` 拉起 broker + drmserver，`service list` 正常显示。

### 已知阻塞

- `storaged`：注册前要求 `android.hardware.health.IHealth/default`，HIDL 走 `/dev/hwbinder`（我们只接管 `/dev/binder`）。
- `tombstoned`：libcutils 要求 `/dev/socket/tombstoned` 路径语义，`sockexec` 传 fd 仍判失败（留给 M3 的 init）。

