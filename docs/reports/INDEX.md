# 报告索引 —— 176 份文档怎么读

最后更新：2026-12-08

## 先读这五份（按顺序）

| # | 文件 | 为什么 |
|---|---|---|
| 1 | `../AI_CONTEXT.md`（项目根）| 当前状态、能力表、30 个未完成轮次的原因、7 条边界 |
| 2 | `2026-12-08-256-final-report.md` | 256 轮收口：七条主线结局、四条经验、最终交付面 |
| 3 | `2026-12-08-known-impossible.md` | **已知不可行清单**——哪些路试过了、卡在哪、有 root 怎么复活 |
| 4 | `2026-12-07-256-status.md` | 256 轮权威状态表（唯一真相源，每行含判据与证据）|
| 5 | `2026-12-07-256-rounds.md` | 原始计划（判据原文，供核对口径）|

## 按主线导航

### M2 · 容器（Alpine rootfs + syscall 翻译）

| 主题 | 文件 |
|---|---|
| 总复盘 | `2026-12-07-m2-retro.md` |
| 交接 | `2026-12-07-m2-handoff.md` |
| syscall 拦截修复（老式号 2/4/21/89/269）| `2026-12-07-r230-fixed.md` |
| 符号链接前缀 bug | `2026-12-07-m2-bionic-and-prefix-bug.md` |
| errno 语义对照 | `2026-12-07-m2-errno-semantics.md` |
| 性能（3.3µs/次）| `2026-12-07-m2-concurrency-perf.md` |
| storaged / tombstoned / gpuservice | `2026-12-07-m2-storaged-runs.md` / `2026-12-07-m2-gpuservice-tombstoned.md` |
| 视图对照 | `2026-12-07-m2-view-contrast-uidio.md` |

### M3 · miniinit（rc 解析 / socket / 属性 / 重启）

| 主题 | 文件 |
|---|---|
| rc 解析边界（33 项用例）| `2026-12-07-r90-rc-edge.md` |
| 触发器与属性并发 | `2026-12-07-r68-r69-triggers.md` / `2026-12-07-r91-prop-concurrency.md` |
| 失败矩阵 | `2026-12-07-m3-failure-matrix.md` |
| 服务隔离（每实例 broker）| `2026-12-07-per-instance-broker.md` / `2026-12-07-service-namespace-isolation.md` |

### M4 · zygote + fork（作上限探索，不作交付线）

| 主题 | 文件 |
|---|---|
| 协议（换行分帧、5 字节回复）| `2026-12-07-m4-zygote-protocol.md` |
| 五个坑（白名单路径/继承 fd/stdout/seinfo/setuid）| `2026-12-07-m4-zygote-args.md` |
| 结论与复现 | 见 `2026-12-07-r142-r143-m4-gate.md` |

### M5 · 服务命名空间 + 用户态 binder（**真机非 root 交付线**）

| 主题 | 文件 |
|---|---|
| **交付级交接** | `2026-12-08-r184-m5-handoff.md` |
| 路线决策（为何转路线 B）| `2026-12-07-m4-m5-handoff-and-route-decision.md` |
| App 域可行性三轮递进 | `2026-12-08-r180-nonroot-socket.md` / `r180b` / `r180c` |
| 零污染验证 | `2026-12-08-r163b-isolation.md` |
| 完整调用链 | `2026-12-08-r170b-appdomain-chain.md` |
| 真实 App 复验 | `2026-12-08-r185-real-app.md` |
| **M5 整体门禁** | `2026-12-08-r171-m5-matrix.md` |

### M6 · 图形（**13 轮从 deferred 复活**）

| 主题 | 文件 |
|---|---|
| **交付级交接** | `2026-12-08-r213-m6-handoff.md` |
| **三层架构**（GPU / CPU / 回传）| `2026-12-08-r207-m6-architecture.md` |
| 复活记录（推翻 R189）| `2026-12-08-r190-r191-egl-gpu-reopen.md` |
| 性能基线（389 fps）| `2026-12-08-r204-r205-gpu-baseline.md` |
| 5 分钟稳定（RSS 恒定）| `2026-12-08-r206-gpu-soak5min.md` |
| 帧序列 → 视频 | `2026-12-08-r208-frames-video.md` |
| **六条教训** | `2026-12-08-r209-m6-retro.md` |
| AHardwareBuffer | `2026-12-08-r192-ahardwarebuffer.md` |
| 门禁（74 轮 73 绿 + 1 未复现）| `2026-12-08-r210-r214-m6-gate.md` |

### M7 · 进程内假 AMS（**真机非 root 已跑通**）

| 主题 | 文件 |
|---|---|
| **交付级交接** | `2026-12-07-m7-handoff.md` 与 `2026-12-07-m7-retro.md` |
| APK 类 / 资源 / 清单（五篇）| `2026-12-07-m7-apk-classpath-killed.md` → `2026-12-07-m7-manifest.md` |
| MiniContext / ActivityThread / 最小 AMS | `2026-12-07-m7-mini-context.md` → `2026-12-07-m7-mini-ams.md` |
| attach 协议与回调通道 | `2026-12-07-m7-attach-protocol.md` / `2026-12-07-m7-callback-ping.md` |
| App Context / 自研 Application | `2026-12-07-m7-app-context.md` / `2026-12-07-m7-own-application.md` |
| **真机非 root 跑通（13 项）** | `2026-12-08-r247-m7-real-device.md` |
| 真机复测初版（含误判更正）| `2026-12-08-m7-real-device-nonroot.md` |
| **13 分钟稳定** | `2026-12-08-r248-app-soak10.md` |

### 交付 / 门禁 / 收口

| 主题 | 文件 |
|---|---|
| **交付总门禁**（20 项一条命令）| `2026-12-08-deliverable-gate.md` |
| 256 轮收口 | `2026-12-08-256-final-report.md` |
| **已知不可行清单** | `2026-12-08-known-impossible.md` |
| 判定口径说明（部分为何转 done）| `2026-12-08-partial-to-done-criteria.md` |
| R130 判定钉死 | `2026-12-08-r130-stability-verdict.md` |
| 边界与许可 | `2026-12-07-boundaries-and-license.md` |
| 文档总装（三张架构图 + 接口表）| `2026-12-07-docs-assembly.md` |
| 演示 runbook | `../demo/runbook.md` |
| **system_server 失败矩阵诊断** | `2026-12-08-ss-diag-matrix.md`（`scripts/probes/ss_diag.sh`）|
| **交付门禁的前置自检** | `2026-12-08-gate-precheck.md`（PRECHECK / exit 2 语义）|
| **设备自举（源码→推送→校验）** | `2026-12-08-bootstrap-device.md`（`scripts/bootstrap_device.sh`）|
| **fd 跨 cleaner 边界门禁（10 项）** | `2026-12-09-r8-gate.md`（`scripts/probes/r8_fdpass_gate.sh`）|

### 三条「教训类」文档（最值钱）

| 文件 | 内容 |
|---|---|
| `2026-12-08-r209-m6-retro.md` | M6 六条教训（外推过宽 / 判据不读被测值 / 注释谎称实测 / pty / run-as 五边界 / 性能口径）|
| `2026-12-08-known-impossible.md` | 七组不可行 + 有 root 后怎么复活 |
| `2026-12-08-256-final-report.md` 第八节 | 三条总经验（问「还有第二条吗」/ 判据必读被测值 / 零 avc 不能排除 SELinux）|

## 按轮次找证据

状态表 `2026-12-07-256-status.md` 每行的最后一栏都指向具体报告文件。
直接 `grep | R123 |` 就能定位。

## 文档命名约定

| 前缀 | 含义 |
|---|---|
| `2026-XX-XX-mN-…` | 按主线编号（M2–M7）|
| `2026-XX-XX-rNNN-…` | 按轮次编号 |
| `rNNN-…`（无日期）| 早期轮次，日期不统一 |