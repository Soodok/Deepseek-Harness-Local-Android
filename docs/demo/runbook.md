# 演示物料：5 分钟流程 + 真实运行记录

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）

> 本目录里的 `t-*.txt` 是**设备上的真实输出**，不是手写的期望值。
> 采集命令就在每段下面，任何人都能复现。

## 一、一句话介绍

在 Android 设备上、**不需要 root**，跑起一个 Linux 用户态容器（Alpine），
并在同一个 App 进程里驱动 Android 的 Application 生命周期 —— 全部由自研 loader + 进程内假 AMS 完成。

```
           ┌──────────────────────────────────────────────┐
           │  Android App 进程（uid 2000，无 root）         │
           │                                              │
  guest ──▶│  loader（seccomp 按 IP 白名单 trap）           │
  进程     │    ├─ 路径翻译：bind / 透传 / rootfs / 链接   │
           │    └─ 同一内核，无命名空间                   │
           │                                              │
           │  AmsHook（假 AMS，Proxy 实现 IActivityManager）│
           │    └─ ActivityThread.main → Application       │
           └──────────────────────────────────────────────┘
```

## 二、演示顺序（约 5 分钟）

### 1. 全链路（约 25 秒）

```bash
adb push scripts/probes/full_chain.sh /data/local/tmp/
adb shell 'sh /data/local/tmp/full_chain.sh'
```

真实输出（`t-full_chain.txt`）：

```
== 1/4 前置检查
  OK   /data/local/tmp/rootfs-x86/lib/ld-musl-x86_64.so.1
  OK   /data/local/tmp/libdsh_alpine.so
  OK   /data/local/tmp/amshook.dex
== 2/4 容器文件视图门禁（m2_demo）
M2_DEMO PASS=5 FAIL=0
== 3/4 M7 骨架门禁（m7_demo）
M7_DEMO PASS=4 FAIL=0
== 4/4 汇总
FULL_CHAIN RESULT=ALL_PASS
```

### 2. 容器 43 项矩阵（约 20 秒）

```bash
adb shell 'sh /data/local/tmp/m2_matrix.sh'
```

```
== 基础视图
== 设备与透传
== 符号链接（R230）
== 错误码（R61）
== 只读与挂载（R38/R54）
== 工具链（R-D1/R231/R232）
== 并发（R51）
== M7 骨架
MATRIX PASS=43 FAIL=0 TOTAL=43
```

讲解点：符号链接那组是 R230 的成果 —— musl 走的是老式 syscall（open/stat/access），
必须先把绝对链接链按 guest 语义解析，否则 `cat` 一律 not found。

### 3. M7 骨架 10 项（约 15 秒）

```bash
adb shell 'sh /data/local/tmp/m7_matrix.sh'
```

```
M7_MATRIX PASS=10 FAIL=0 TOTAL=10
```

### 4. 回滚演练（约 5 秒）

```bash
adb shell 'sh /data/local/tmp/rb_drill.sh'
```

```
BK_RC=0 BK_SIZE=456704
GONE_SOCK=1 GONE_DEX=1 NO_PROC=1
SVC_BASE=264 SVC_NOW=264 STO_BASE=running STO_NOW=running
RESTORE_RC=0 DEX_BACK=1 ELAPSED=0s
RB_DRILL PASS
```

### 5.（可选）30 分钟压测

```bash
adb shell 'sh /data/local/tmp/m7_soak30.sh'
# 结果看 /data/local/tmp/m7_soak_rss.log 或 harness 日志里的 PERF soak 行
```

已测数据：存活 31 分钟、30/30 采样、RSS 159664 → 160072 KB（+0.26%）、0 崩溃。

## 三、演示时要强调的三件事

1. **不需要 root**：全程 uid 2000 / 2000，未改系统分区；
2. **不污染宿主**：容器服务走自己的 broker，宿主 servicemanager 零新增（R-D2）；
3. **可回滚**：拆除 + 还原 1 秒内完成，宿主 binder 服务数 264 不变（R251）。

## 四、诚实边界（被问到要说）

- 拉不起 Activity：需要真实 AMS 的 token 与 WMS 通道，属非目标；
- 判据只在 x86_64 模拟器上取得；
- 90 个计划轮次仍未开工，交付文档里列了「未覆盖范围」。
