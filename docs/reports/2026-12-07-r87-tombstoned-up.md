# R87：init 拉起 tombstoned（含 socket）——达成

日期：2026-12-07　设备：emulator-5570

## 结论

```
12-07 22:49:17.815 15104 15104 I tombstoned: tombstoned successfully initialized
Name:	tombstoned
State:	S (sleeping)
wchan: do_epoll_wait
```

tombstoned **起来了并且在跑**（不是在崩溃重启循环里）。

## 之前失败的三层原因（逐层排掉）

### 1. socket 名字不对

我一开始只声明了 `socket tombstoned`。但 tombstoned 实际要三个：

```
tombstoned_crash
tombstoned_intercept
tombstoned_java_trace
```

（从二进制里 `strings` 挖出来的。）只给一个 → `getenv` 拿到 NULL →
`failed to get socket from init: Success` → signal 6。

### 2. 用探针逐项复现了 libcutils 的检查

写了个 bionic 探针（`harness/m3/getsock_probe.c`）把 `android_get_control_socket` 的步骤逐条打出来：

```
STEP1 getenv ANDROID_SOCKET_tombstoned = 3
STEP2 fd = 3
STEP3 fstat OK mode=140777 issock=1
STEP4 getsockopt OK type=1
STEP5 getsockname path=/data/local/tmp/r87/socket/tombstoned family=1
RESULT ALL_OK
```

说明环境变量和 fd 传递都是好的 —— 问题在**名字**，不在传递链路。

### 3. 三个 socket 都声明之后

```
miniinit: 1 services, 3 sockets, 0 actions
socket tombstoned_crash -> fd=3
socket tombstoned_intercept -> fd=4
socket tombstoned_java_trace -> fd=5
start tombstoned pid=15104
```

```
service tombstoned pid=15104 restarts=0 state=running class=main
```

**restarts=0、state=running** —— 一次成功，没有重启。

## 一个判据纠正（重要）

计划里 R87 的判据写的是 `service check tombstoned → found`。**这条判据是错的**：
tombstoned 不向 servicemanager 注册服务（它只监听三个 unix socket），
所以 `service check tombstoned` 永远是 `not found`，与它是否正常工作无关。

正确的判据应该是：

| 判据 | 实测 |
|---|---|
| 进程存活 | `State: S`、`wchan=do_epoll_wait` |
| 日志有 initialized | `I tombstoned: tombstoned successfully initialized` |
| 三个 socket 文件存在 | `/dev/socket/tombstoned_crash` 等 3 个 |
| 不重启 | `restarts=0` |

## 附带修的一个真缺陷

miniinit 的服务日志目录是写死的 `/data/local/tmp/guest/dev/log`，
测试脚本用 `UB_LOG_FILE` 隔离了 init 日志，服务日志却还在老地方 ——
**服务为什么挂完全看不到**（tombstoned 就是这样白跑两轮的）。

现在支持 `UB_SVC_LOGDIR` 覆盖。
