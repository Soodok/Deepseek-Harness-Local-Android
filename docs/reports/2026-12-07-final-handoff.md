# 总交接：Android-in-Android（M2 容器 + M7 进程内假 AMS）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）

这是**接手者先读**的一份。细节在 `docs/reports/` 各轮文档里，这里只放：能做什么、怎么跑、判据在哪、坑在哪。

## 一、能做什么（都有实测证据）

| 能力 | 判据 | 轮次 |
|---|---|---|
| 在 Android 上跑 Alpine 用户态（无 root、uid 2000 亦可）| `m2_demo.sh` 5 项 | R34–R58 |
| 路径翻译（bind / 宿主透传 / rootfs / 绝对符号链接）| `m2_matrix.sh` 符号链接组 10 项 | R230 |
| 执行 bionic 二进制 | `toybox id` → `uid=0 root context=u:r:su:s0` | R54 |
| 容器内装包（apk / gcc / sqlite）| 24181 包索引；gcc 13.2.1 | R-D1 / R231 |
| 容器内 unix / tcp socket | `RESULT unix=OK tcp=OK` | R232 |
| 服务注册隔离（不污染宿主 servicemanager）| 宿主 `registered again` 计数 0 | R-D2 |
| 进程内假 AMS + 真实 Application 生命周期 | `APP_STATE initialApplication=android.app.Application` | R225–R229 |
| 自造 LoadedApk 加载自定义 Application 类 | `MYAPP_INSTANCE MyApp@…` | R228/R229 |
| 资源解析（系统 Resources + 独立 Resources）| `value=Basic Daydreams` | R225–R229 |
| 稳定性 | 30 分钟存活、RSS +0.26% | R240/R250 |
| 可回滚 | 拆除+还原 1 秒、服务数不变 | R251 |

## 二、怎么跑

```bash
# 1) 全链路（会依次跑容器门禁与 M7 门禁）
adb push scripts/probes/full_chain.sh /data/local/tmp/
adb shell 'sh /data/local/tmp/full_chain.sh'

# 2) 单跑
adb shell 'sh /data/local/tmp/m2_demo.sh'      # 容器 5 项
adb shell 'sh /data/local/tmp/m2_matrix.sh'    # 容器 43 项
adb shell 'sh /data/local/tmp/m7_matrix.sh'    # M7 10 项
adb shell 'sh /data/local/tmp/m7_demo.sh'      # M7 4 项
adb shell 'sh /data/local/tmp/m7_soak30.sh'    # 30 分钟压测（进程内自采样）
adb shell 'sh /data/local/tmp/rb_drill.sh'     # 回滚演练
```

前置：设备上要有 `/data/local/tmp/rootfs-x86`（Alpine 3.20.3 解包）、`libdsh_alpine-x86_64.so`、`amshook.dex`，以及 `/tmp/statprobe`、`/tmp/netprobe`（容器 43 项矩阵依赖后两个探针）。

## 三、判据在哪

| 门禁 | 断言 | 最后实测 |
|---|---|---|
| `m2_demo.sh` | 5 | PASS=5（多次）|
| `m2_matrix.sh` | 43 | PASS=43 ×3 |
| `m7_demo.sh` | 4 | PASS=4 ×3 |
| `m7_matrix.sh` | 10 | PASS=10 ×3 |
| `full_chain.sh` | 9 | ALL_PASS |
| `rb_drill.sh` | 9 项检查 | PASS ×3，1s |
| 30 分钟压测 | 存活/崩溃/RSS | 1800s+、0 崩溃、+0.26% |

## 四、性能（x86_64 模拟器）

| 项 | 值 |
|---|---|
| 单次路径拦截开销 | 3.3 µs（上界 6.7）|
| M7 attach → bind → 就绪 | 8–16 ms → 65–85 ms → 145–203 ms |
| M7 内存 | 119 MB → 160 MB（+40 MB）|
| 43 项容器矩阵 | 20 s |

## 五、没走通 / 不做

| 项 | 状态 | 原因 |
|---|---|---|
| 拉 Activity / 多窗口 | blocked | 需真实 AMS 的 IBinder token 与 WMS 通道（R233）|
| enforcing 下的自定义 system_server | 不做 | 需自定义 sepolicy + root，与「免 root」矛盾 |
| /apex 视图 | 未达成 | 目录根本不存在于 guest 视图（R39）|
| /data 视图 | 未达成 | 未纳入 bind 表（R40）|
| tombstoned 完整启动 | 部分 | 缺 `ANDROID_SOCKET_*` 注入（R56）|
| 每实例 broker 并发 | 部分 | 有活 broker 时 bionic 报 shim not found（R-D3）|
| /dev/__properties__ 用户态化 | pending | 属性服务仍在宿主 |

## 六、五个最容易再踩的坑

1. **musl 走老式 syscall**（2/4/21/89），补丁打在 `*at` 上是无效的 —— 见 R230。
2. **`/sys` 裸前缀会命中 `/system`** —— 前缀必须要求路径边界。
3. **`long[].class.getName()` 是 `[J`**，用它做分支判断永远不成立。
4. **框架自造 LoadedApk 的 `mIncludeCode=false`**，自定义 Application 必须自造 LoadedApk。
5. **shell 判定器自己会错**：`sed 's/^0$/1/;s/^1$/0/'` 会叠加成 0，导致全红；`set -u` 下变量名打错会让脚本静默中断。
