# 用户态 Android 系统服务启动 —— 计划与当前状态（2026-12-05）

> 目标：不 root、不改内核，在普通 App 进程里把 Android 的服务模型（servicemanager → 服务 → 客户端）
> 跑起来。依据 `docs/reports/2026-12-05-android-in-android-reverse.md` 的逆向结论：
> 商业产品（光速 / VMOS）都不需要 PID 1、不需要 namespace，第一块基石是 **syscall 服务器**，
> 其中 binder 必须自己实现。

## 夜间执行计划（2026-12-05 夜，无人工介入）

| 序号 | 任务 | 验收判据 |
|---|---|---|
| N1 | P2 属性服务：shim 拦截 `__system_property_get`，提供我们自己的属性表 | 真机 `/system/bin/getprop demo.prop` 打印我们给的值 |
| N2 | 属性列表路径 `__system_property_foreach`（getprop 无参） | `getprop` 至少列出我们伪造的属性 |
| N3 | 回归脚本 `scripts/probes/usbinder-device-regression.sh`：一条命令跑完 broker/服务/list/check | 脚本 exit 0 且输出关键行 |
| N4 | 文档收尾：把 N1–N3 的证据写进本文档 | 文档含原始输出 |
| N5 | 全量回归：自有两进程链路 + service list/check + 属性 | 四条全绿 |

失败即如实记录，不把「能启动」当验收。

## 阶段划分与验收判据

| 阶段 | 内容 | 验收判据 | 状态 |
|---|---|---|---|
| P0 | broker + 服务注册表 + shim（LD_PRELOAD 接管 open/ioctl/mmap） | 自有两进程跑通「注册→查询→事务→回包」 | **完成**（032d0f6 / 859f7e3） |
| P0.5 | 独立测试 App（lab-usbinder） | 普通应用 UID 下界面打出 `reply=echo:hello-from-app` | **完成**（0dda3243） |
| P1 | 真实 libbinder 客户端接入（`/system/bin/service`） | `service list` 能列出我们注册的服务 | **完成**（2026-12-05 23:0x） |
| P2 | servicemanager 完整 AIDL（getService/listServices/INTERFACE/death 通知） | `service check <name>` 成功 | 未开始 |
| P3 | 属性服务 + AIDL 服务闭环 | `getprop` 读到我们的属性；AIDL 注册后被真实 `service check` 认出、AIDL 事务能回包 | **完成**（2026-12-06 00:5x） |
| P4 | sensor/audio 之类的原生服务 | 服务进程能注册并被客户端发现 | 未开始 |
| P5 | init/zygote/system_server（需要系统级 syscall 服务器） | `system_server` 起来并注册 activity 等服务 | 远期（VMOS 级工程量） |

## 夜间里程碑（2026-12-05 23:0x – 次日）：P2 属性层 + 设备端回归

### P2 属性服务（已验证）

真机 `getprop` 能读到我们提供的属性（用户态接管，不碰 /dev/__properties__）：

```
$ LD_PRELOAD=libprop_shim.so /system/bin/getprop demo.prop
usbinder-ok
$ LD_PRELOAD=libprop_shim.so /system/bin/getprop | head -2
[demo.prop]: [usbinder-ok]
```

实现：`prop_shim.c` 接管 `__system_property_get` / `__system_property_find` /
`__system_property_read_callback` / `__system_property_foreach`。

**踩到的坑（重要）**：属性接管必须拆成**独立的 .so**。把它放进 `libbinder_shim.so`
会让 `service list` 启动时读不到真实属性而**直接卡住**（实测 rc=124），拆开后恢复正常。

### AIDL 形态的端到端（2026-12-06 00:2x）

服务端现在能识别 AIDL 形态的请求（首个 String16 是描述符），并回 `[status][String16]`：

```
$ ./client_aidl demo.echo hello-aidl
status=0 reply=aidl-echo:hello-aidl
--- server
aidl request token=demo.echo arg=hello-aidl
```

### 回归抓到的第二个真 bug：多客户端 SIGPIPE

回归里第一个客户端（client2）退出后，第二个客户端（client_aidl）**必然超时**。
根因：broker 回包时对方已关闭连接 → SIGPIPE → 默认动作**直接杀进程**。
修法：`signal(SIGPIPE, SIG_IGN)` + 读失败时 `drop_conn()`（同时加了 poll 循环的越界保护）。

### 设备端回归脚本（一条命令验收）

`src/usbinder/regression.sh`，在设备上 `su 2000 sh regression.sh`：

```
PASS client2 echo
PASS client_aidl echo
PASS service list
PASS service check
PASS service check missing
PASS getprop demo.prop
PASS getprop list
ALL PASS
```

### 回归脚本的负对照（脚本自己也要能转红）

去掉 `libbinder_shim.so` 再跑：

```
FAIL client2 echo (... shim not found)
FAIL service list (...)
FAIL service check (...)
PASS service check missing
PASS getprop demo.prop     ← 属性用的是独立 libprop_shim，符合预期
SOME FAILED   script-rc=1
```

**这一步抓到并修掉了我自己的假绿**：原来判据写 `"found"`，而 `"not found"` 也含 `"found"`，
导致没 shim 时 `service check` 也判 PASS。改成精确短语 `"Service demo.echo: found"` 后才真正转红。

### NDK 客户端最终定位（2026-12-06 00:2x）

- 官方文档明确：`AIBinder_transact` 必须配合 **`AIBinder_prepareTransaction` 产出的 parcel** 使用；
  我们手工 `AParcel_create` 的 parcel 一律 **-22 (EINVAL)**（四种布局都试过，含空 parcel）；
- `AIBinder_prepareTransaction` 在**真实服务**（activity）上返回 **-38**，两种链接方式都一样：
  1. 直接链接设备 `/system/lib64/libbinder_ndk.so`；
  2. 链接 NDK 自带的 API34 桩库（`sysroot/usr/lib/aarch64-linux-android/34/libbinder_ndk.so`）+ `dlopen` 取 `AServiceManager_*`。
- 对照：`AIBinder_ping` 在同一个 binder 上返回 **0**（进程状态、fd、事务通道都正常）。

补充对照（2026-12-06 00:3x）：`dlsym("libbinder_ndk.so", "AIBinder_prepareTransaction")` 拿到的函数指针
调用同样返回 **-38**，排除「链接到桩库导致的假符号」；`AIBinder_ping` 同一 binder 仍返回 0。
→ 该设备上 `prepareTransaction` 对 remote binder 不可用，NDK 客户端路线暂时走不通。

结论：这是**客户端 API/环境**层面的问题，与我们的 broker 无关；真实 AOSP 客户端（`service`）已证明
broker 的 servicemanager 兼容层可用。后续要么查 prepareTransaction 的 -38 具体分支，要么改用 C++ libbinder
（需要 AOSP 头）来做 AIDL 客户端回归。

### 一个明确排除的项（不冤枉 broker）

NDK 客户端 `AIBinder_transact` 返回 **-22 (EINVAL)**，在**真实 binder**（UB_PASS=1）上同样复现
→ 属于我们这套「直接链接设备 libbinder_ndk.so」的客户端用法问题，与 broker 无关。
真实 AOSP 客户端（`service`）已能正常工作，P1/P2 结论不受影响。

## P1 验收：真机 `service` 工具已能列出/检查我们的服务（2026-12-05 23:0x）

```
$ /system/bin/service list
Found 1 services:
0	demo.echo: []

$ /system/bin/service check demo.echo
Service demo.echo: found

$ /system/bin/service check no.such.svc
Service no.such.svc: not found
```

用的是设备自带 AOSP 的 `service` 二进制（libbinder C++ 路径），中间只加了我们的 shim，
说明 **servicemanager 兼容层（getService/checkService/listServices）已经可用**。

关键实现（都写在 `broker.c` 里，且是实测反推的）：
- `checkService/getService` 回复用真机同款 **52 字节布局 + 双偏移 `[20, 0]`**（单偏移会被读成 null）；
- `listServices` 回复 `[status][count][String16...]`；
- PING 回 `BR_SPAWN_LOOPER(0x720c) + BR_TRANSACTION_COMPLETE + BR_REPLY`；
- 服务的 `INTERFACE_TRANSACTION` 由 broker 代答（服务端不用实现描述符查询）。

## P1 补充：NDK 客户端的事务路径（仍未通，但不影响 P1 结论）

- `AParcel_create()` 返回的是 `AParcel*` 不是 status（我之前当 status 判断，误报 rc=3）；
- 修正后 `AIBinder_transact` 返回 **-22 (EINVAL)**，broker 完全没收到事务（只有 ACQUIRE/RELEASE）；
- `AIBinder_prepareTransaction` 仍返回 **-38 (ENOSYS)**，且在**真实 binder**（UB_PASS=1）上同样失败
  → 属于我们这套「直接链接设备 libbinder_ndk.so」的用法问题，与本项目 broker 无关。

结论：真实 AOSP 客户端（`service`）已经能列出/检查我们的服务，NDK 客户端这条仅用于后续做 AIDL 事务回归，
需要换成 `AIBinder_prepareTransaction` 的可用姿势（或直接链 NDK stub 库）再修。

## P1 早期进展（2026-12-05 晚）

已经打通到「**真实 AIDL 服务能被注册**」：

```
$ LD_PRELOAD=libbinder_shim.so ./ndk_server        # 用 NDK libbinder_ndk 写的真实 AIDL 服务
addService(demo.ndk) status=0                     # ← 经我们 broker 注册成功
```

broker 侧同时解析出服务名与 binder 对象：
`aidl addService demo.ndk binder=b400007d... cookie=b400007d...` → 分配 handle 1。

关键突破（每一条都是实测踩出来的）：

1. **`bwr->write_consumed` 必须报告**。内核会告诉 libbinder「写缓冲消费了多少」；
   不设置它的话 libbinder 认为命令没写出去，会把同一批命令反复追加重发
   （实测写缓冲 68 → 136 → 204 累加），这是所有「ping 无限重试」的真正根因。
2. libbinder 的 open 走 **`__open_2`（fortify）**，只拦 `open/openat` 全漏。
3. 请求方向 `data.ptr.buffer` 是**客户端用户态指针**，必须拷进帧改成帧内偏移；
   回复方向要反过来还原成真实指针，且 **offsets 偏移表**同样要还原。
4. 单程请求（read_size=0）多出来的回复必须丢弃，否则写穿客户端缓冲。
5. 本机 `BR_SPAWN_LOOPER` 的编号是 **0x720c**（NDK 头里写的是 13 / 0x720d）。

## P1 新证据：真实 checkService 的回复字节（2026-12-05 晚）

透传模式（`UB_PASS=1`，直接问真机 servicemanager）抓到的回复原文：

```
BR_REPLY: data_size=52  offsets_size=8
parcel: 00 00 00 00 | 01 00 00 00 | 00 00 00 00 | 01 00 00 00
        24 00 00 00 | 85 2a 68 73 | 00 00 00 00 | 01 00 00 00
        00 00 00 00 | 00 00 00 00 | 00 00 00 00 | 0c 00 00 00
        00 00 00 00
```

要点：
- 回复里 `offsets_size=8`（**两个**对象槽），说明 AIDL 的 `checkService` 返回不像我们想的「status + 一个 object」那么简单；
- 我们目前回的是 `[status][HANDLE object]`（28 字节、1 个 offset），客户端解析成 null；
- 需要按这份 52 字节的真实布局逐字段还原（下一步：把 5 个头部字与尾部 2 个字与 AIDL 的 nullable-binder 编码对上）。

**已试过的回复形态**（2026-12-05 晚最终结果）：

| 形态 | 结果 |
|---|---|
| 1 个偏移 `[20]`（52 字节照抄） | 客户端读成 **null**（NOT FOUND） |
| 2 个偏移 `[20, 0]`（与真机 offsets 一致） | **found service**（解析成功！）但随后 `AParcel_create` 返回非 OK（rc=3），疑似对象表第二项 0 让 libbinder 原地改写越界 |
| 2 个偏移 `[20, 44]` | found，随后同样失败 |

真机实测 offsets 数组原文：`20 0`（两个 4 字节项）。
下一步只需搞清第二项 0 的含义（null 对象占位？）——**P1 的「找到服务」这一半已经通了**。

早期三种尝试（均失败，留档）：
1. `[status][object] + offsets=[4]`（28 字节）
2. 逐字照抄真机 52 字节布局、只替换 handle（`UB_AIDL_MIMIC=1`）
3. `[status][int32 null]`（未找到时的 AIDL null）

说明真正的编码差异不在「长度/对象位置」，更可能在 **AIDL 版本化的 binder 表示**（例如 bundle/stability 头）。
下一步建议：直接用真实 servicemanager 的 reply parcel 与我们的做一个**逐字节 diff**，
并用 `AParcel_readNullableStrongBinder` 的最小 C 程序验证（而不是靠 ndk_client 的黑盒结果猜）。

**P1 当前最新状态（2026-12-05 晚 22:5x）**

- `addService`：**通过**（status=0，broker 解析出名字与 binder 对象）
- `checkService`：**通过**（客户端打印 `found service, transacting`；关键是照抄真机 52 字节布局 + 双偏移 `[20,0]`，单偏移会被读成 null）
- 下一步立刻卡在 `AIBinder_prepareTransaction` 返回 **-38 (ENOSYS)**，没有任何 IPC 发生
  （broker 侧看不到发往 handle 1 的事务）。已确认 `AIBinder_prepareTransaction@LIBBINDER_NDK`
  在设备 libbinder_ndk.so 里确实导出，所以不是符号缺失，而是该函数内部提前返回。
  下一步查 libbinder_ndk 源码里 prepareTransaction 的 ENOSYS 分支（很可能与
  `AIBinder::getInterfaceDescriptor()`/class 为空有关）。

## P1 剩余阻塞

`addService` 返回 0 之后，服务端 `ABinderProcess_joinThreadPool()` 立刻报
`getAndExecuteCommand(fd=3) returned unexpected error -2147483648, aborting`。
轨迹显示失败发生在注册后的下一条事务（68 字节、带读缓冲）——我们回的是
`BR_REPLY + 空 data_size`，libbinder_ndk 侧拿到 -`INT_MIN`。
下一步：把这条事务的 code 与 parcel 抓出来（`UB_DUMP_STRUCT=1`），按 AIDL 语义回
status 头（很可能需要 `[int32 status]` 而非空 data）。

## P1 早前卡点（已解释，保留作记录）

已解决：
- libbinder 打开 `/dev/binder` 走的是 **`__open_2`（fortify 形态）**，只拦 `open/openat` 会全部漏掉；
- 事务里的 `data.ptr.buffer` 是**本进程用户态指针**，转发前必须把 parcel 拷进帧、把指针改成帧内偏移；
  回复方向要反过来，把偏移还原成真实指针（否则 libbinder 直接解引用野指针）；
- 只回 0 字节会让 libbinder 认为"还没回"而原地重试，必须回合法 `BR_REPLY`；
- 无待回复命令（BC_FREE_BUFFER/BC_ACQUIRE）也要回空读，否则客户端永久阻塞。

仍未解决：`service list` 对 handle 0 先发 `PING_TRANSACTION`（code `0x5f504e47`，**无 parcel**），
我们按内核形态回 `BR_SPAWN_LOOPER + BR_TRANSACTION_COMPLETE + BR_REPLY`（并试过 data_size=0/4、
指针为偏移/真实指针），客户端仍然 1 秒一次重试、直到超时打印 `Found 0 services:`。
现象：broker 侧只看到连续 PING，永远等不到后续的 `listServices`（真机上该调用 code=6，dsize=76）。

下一步排查方向（按成本排序）：
1. 用 `UB_PASS=1` 对比真机内核回复的完整字节序列（已抓到：`0c 72 / 06 72 / 03 72 40 80 + struct`），
   逐字段比对 `sender_pid/sender_euid/flags`；
2. 确认 `service` 是否把 PING 的返回值当作"服务管理器存活"的判据（看 `pingBinder` 的返回值消费）；
3. 退而验证其它真实客户端（`cmd`、`dumpsys`）走同一条链路，排除 `service` 自身特殊逻辑。

## 已知工程约束

- targetSdk 必须是 28（sideload 下豁免 W^X，否则不能从应用数据目录 exec）；
- bionic 只对 debuggable 进程认 `LD_PRELOAD`（lab-app 是 debug 包）；
- App 进程不能写 `/data/local/tmp`，套接字必须用 `USBINDER_SOCK` 指到 filesDir；
- 桥只跑在 arm64 真机上（模拟器 x86_64 需要另编一份）。


## AIDL 服务闭环验收（2026-12-06 00:5x）

```
$ ./server_aidl demo.aidl          # 用 AIDL 的 code=5 注册
addService(name=demo.aidl) status=0

$ /system/bin/service list
Found 1 services:
0	demo.aidl: []

$ /system/bin/service check demo.aidl
Service demo.aidl: found

$ ./client_aidl demo.aidl hi        # 走 broker 到服务端，AIDL 编码
status=0 reply=aidl-server:hi
--- server
txn code=2 tok=demo.aidl arg=hi
```

设备端回归现在 9 项（新增 `service check (aidl reg)` 与 `aidl server txn`），全部 PASS。

## P4 预演：真实 dumpsys 打到了我们的服务（2026-12-06 00:5x）

把服务注册成 `activity` 后运行真实客户端：

```
$ dumpsys activity          # 带 shim
dumpsys-rc=0（无输出，符合预期：我们没有回 fd）
--- server saw
addService(name=activity) status=0
txn code=1598311760 tok= arg=      # 0x5F444D50 = DUMP_TRANSACTION
```

意义：**真实系统客户端已经能把事务投递到我们的用户态服务**（不只是我们自己的客户端）。
下一步要让它有输出，需要实现 DUMP_TRANSACTION 的 **fd 传递**（reply 里塞 BINDER_TYPE_FD），
broker 目前还不支持 fd 透传——这是 P4 的第一个具体任务。

### 2026-12-06 夜：任务 A（fd 透传）完成
- 方向纠正：DUMP 的 fd 由 dumpsys 放在**请求**里（客户端 → 服务），服务写入后关闭副本；上面"reply 里塞 fd"的描述有误。
- 真机结果：`LD_PRELOAD=libbinder_shim.so dumpsys activity` → `usbinder-dump-ok svc=activity`，rc=0；服务端日志 `txn code=DUMP fd=4`。
- 负对照：去掉 shim，dumpsys 输出 75858 行真实 activity 内容，计数 0。
- 回归 10 项 ALL PASS；去掉 `libbinder_shim.so` 时 7 项 FAIL，脚本 rc=1。
- 提交：dsh-linux-runtime `764077a`（实现 + 回归），`1682983`（build.sh 退出码修正）。
- 详细原文与未验证项见交接文档 P4 小节。

### 2026-12-06 夜：任务 B（joinThreadPool abort）与任务 C（service call）
- B 根因：shim 把带 parcel 的 BR_REPLY 整帧报告为 read_consumed，libbinder 把 parcel 字节当命令读到 0
  → logcat `*** BAD COMMAND 0 received from Binder driver` → abort（rc=134）。修后 rc=124（常驻）。提交 `240bf53`。
- 纠正：旧表里的 0x720c 其实是 BR_NOOP，BR_SPAWN_LOOPER 是 0x720d。
- C：真实 `service call demo.aidl 2 …` 拿到 `Result: Parcel(00000000 00000026 …)` = `aidl-server:android.os.IServiceManager`；
  请求里的严格模式头（0x80000000 / -1 / SYST）由服务端跳过后解析参数。
  此前怀疑 INTERFACE 回复内容：四种形态结果相同，已排除。
- 回归 11 项 ALL PASS；去掉 shim FAIL。未做：`cmd` 客户端；任务 D（syscall 服务器）未开始。

### 2026-12-06 深夜：cmd（shellCommand + 反向回调）打通
- 真机原文：`cmd demo.aidl hello world` → `shell-ok svc=demo.aidl args=hello world`，`cmd-rc=0`（uid 2000）。
- 三处根因：① shim 所有线程共用一条 socket，阻塞读占住流（`1297c4e`，改为每 (fd, tid) 一条连接）；
  ② 客户端本地 `ResultReceiver` 没有反向路由（`f7580aa`：broker 节点表 + SO_PEERCRED 分组 + 投递给同进程空闲 looper 线程）；
  ③ 回调描述符实测必须是 `com.android.internal.os.IResultReceiver`，`android.os.IResultReceiver` 会让 cmd 卡到超时（rc=124）。
- 回归 13 项 ALL PASS；负对照（改名 shim）10 项 FAIL、rc=1。ndk_server 仍常驻（rc=124）。
- 细节、未验证项与 commit 索引见交接文档「P4 续二」。

### 2026-12-06 深夜：任务 D（syscall 服务器）原型
- 机制：ptrace（TRACEME 启动、syscall 入口/出口改写），不用 seccomp+SIGSYS 与 linker 替换（理由见交接文档「任务 D」）。
- 前置实测：`su 2000` 下 TRACEME + 逐 syscall 跟踪 `toybox echo` 跑完 1048 个 syscall，内核 6.12、SELinux Enforcing、无 Yama。
- 真机（不设 LD_PRELOAD）：未修改 `service check demo.aidl` → `found`；`service list` 列出 `demo.aidl`；`dumpsys activity` → `usbinder-dump-ok svc=activity`；
  不经跟踪器的 `service check` → `not found`（负对照）。
- 回归 17 项 ALL PASS；改名 shim 后 12 项 FAIL、rc=1。提交 `70aac53`。
- 未通：`cmd` 的反向回调（空纯读立即返回，回调收不到，rc=124）。

## 夜间收尾状态（2026-12-06 00:4x）

**已完成并验证**：P1（真实 `service list/check` 可见我们的服务）、P2（真实 `getprop` 读我们的属性）、
AIDL 形态端到端、设备端回归脚本（7 项 ALL PASS，含负对照）。

**今晚修掉的真问题**
1. `bwr.write_consumed` 未上报 → libbinder 反复追加重发（ping 无限重试的总根因）；
2. `__open_2`（fortify 形态）没拦 → 真实 libbinder 完全绕过我们；
3. 多客户端 SIGPIPE → broker 被第二个客户端间接杀死；
4. 属性接管混进 binder shim → `service list` 卡死（拆成独立 `libprop_shim.so`）；
5. 我自己的回归判据 `"found"` 被 `"not found"` 假绿 → 改为精确短语。

**明确阻塞**
`AIBinder_prepareTransaction` 对 remote binder 恒返回 **-38**（直接调用、`dlsym` 调用、真实系统服务、
root 与 shell 身份均一致），而 `AIBinder_ping` 正常返回 0 → 该设备上 NDK 事务路线不可用。
下一轮换 **C++ libbinder**（需 AOSP 头）或手写 AIDL 客户端来继续 P3。

**下一步（按序）**
1. 用 C++ libbinder 做 AIDL 客户端回归（`libbinder.so` 在设备上，头可从 AOSP 取）；
2. 服务端 `ABinderProcess_joinThreadPool` 的 abort 定位；
3. P3 真正的 AIDL 服务闭环（事务进/出）；
4. 之后才是 HAL / init / zygote（P4–P5）。
