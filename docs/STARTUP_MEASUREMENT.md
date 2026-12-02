# 冷启动耗时口径与实测记录

> 最后更新：2026-12-02 22:20（Asia/Shanghai）
> 起因：外部反馈「实测 5 秒」，与 README 的 2.3 秒对不上。核对后确认：README 表格未写明起止口径，
> 且 2.3 秒那台设备（一加 15T / Android 16）之外的机型本来就标着 5~6 秒，两个数字并不矛盾。
> 本文把口径写清，并给出可复跑的测量脚本与本次实机数据。

## 1. 口径定义

| 口径 | 起点 | 终点 | 含义 |
|---|---|---|---|
| **引擎就绪**（engine ready） | 系统日志 `Start proc <pid>:app.dsh.mobile` | `EngineSupervisor: engine healthy on :3080` | 引擎 HTTP 已可用，此时页面还在加载 |
| **页面可用**（page ready） | 同上 | `DshWebView: dropped preheat history entry`（`dismissSplash()` 紧接其后执行） | 用户能真正看到并操作界面 |

README 正文里的「冷启动到引擎就绪」指**第一种**。`am start -W` 的 `TotalTime` 只统计到首帧绘制，与引擎就绪不是一回事，不能混用：本次实测 `TotalTime` 仅 171~179 ms，而此时引擎尚未起来。

附注：`EngineSupervisor: boot step ...` 行可用于拆分阶段耗时，其中 `health-poll` 通常占大头。

## 2. 测量方法

    python scripts/probes/_measure_cold_start.py <adb-serial> <轮数>

脚本每轮执行：清 logcat → `am force-stop app.dsh.mobile` → 等 1.5 s → `am start -n app.dsh.mobile/.MainActivity` → 轮询日志至出现 `engine healthy` → 只统计**本轮新进程**（按 `Start proc` 抓到的 pid 过滤，避免上一进程残留行）→ 计算两者时间差，输出每轮值与中位数。要求设备已授权 ADB、屏幕点亮。

## 3. 本次实测（2026-12-02）

- 设备：**PLZ110**，Android 16（API 36），`arm64-v8a`，真机（无线 ADB）
- 版本：`app.dsh.mobile` **versionName 1.6.0-beta.177 / versionCode 552**，lastUpdateTime 2026-11-28 22:19:46
- 前提：运行时已安装（`runtime 2026.11.19-ff5488e9 already installed`），即**非首启解压**场景

**引擎就绪**（5 轮）：

| 轮次 | 耗时 |
|---|---|
| 1 | 4,370 ms |
| 2 | 3,793 ms |
| 3 | 4,160 ms |
| 4 | 3,382 ms |
| 5 | 3,439 ms |

中位数 **3,793 ms**，区间 3,382 ~ 4,370 ms。

早前脚本调试阶段另有两批 5 轮（口径一致）：中位数 5,060 ms（区间 3,391~6,265）与 3,435 ms（3,323~5,491）。本机跑间波动可达 ±2.8 s，单次取样不可作结论。

**阶段拆分**（其中一轮）：`parallel-preflight` 38 ms → `runtime-install` 12 ms → `health-poll` 4,413 ms（累计 4,919 ms）。瓶颈在引擎进程启动与健康轮询，不在文件检查或运行时安装。

**系统级对照**：`am start -W` 的 `TotalTime` 三轮为 171 / 179 / 179 ms（`LaunchState: COLD`），只反映首帧，不代表引擎可用。

## 4. 结论与边界

- 本次真机（PLZ110 / Android 16）引擎就绪中位 **3.8 秒**，落在 README 标注的主流中端区间内；外部实测 5 秒与该区间相符，**不是数据造假，是场景与口径未对齐**。
- README 的 2.3 秒目前**只有结论、没有留存证据**：仓库内没有对应机型的 boot.log 或测量记录，该数值应视为历史观察值，复现前不宜再对外引用为确定值。
- 页面可用（page ready）在本次采样中多数轮次未被脚本捕获（`dropped preheat history entry` 未出现于本轮进程日志），因此**页面可用耗时尚未取得有效数据**，不作结论。
- 未区分的变量：设备温度/后台负载、WebView 冷热、是否首启解压、网络状态。若要做版本间对比（如怀疑某版本变慢），需固定版本、同机、同轮数、同冷热状态，各测 ≥5 轮取中位数。
