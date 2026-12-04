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

同一台设备、同一版本，分三批各 5 轮，**批间差异极大**：

| 批次 | 引擎就绪中位 | 区间 |
|---|---|---|
| A（先测） | 5,060 ms | 3,391 ~ 6,265 ms |
| B | 3,793 ms | 3,382 ~ 4,370 ms |
| C（最后一批，设备已静置） | **2,585 ms** | 2,541 ~ 2,595 ms |

三批中位数跨度 2.59 ~ 5.06 s，说明**取样环境（后台负载、温度、WebView 冷热）对结果影响可达 2 倍**，单次或单批数据都不能当结论；对外引用应写区间与批次数，不写单点。

**C 批逐轮**（引擎就绪 / 页面可用，同一轮两个锚点）：

| 轮次 | 引擎就绪 | 页面可用 | 中段差值 |
|---|---|---|---|
| 1 | 2,572 ms | 2,854 ms | 282 ms |
| 2 | 2,585 ms | 2,872 ms | 287 ms |
| 3 | 2,595 ms | 2,896 ms | 301 ms |
| 4 | 2,541 ms | 2,839 ms | 298 ms |
| 5 | 2,592 ms | 2,880 ms | 288 ms |

中位：引擎就绪 **2,585 ms**，页面可用 **2,872 ms**，中段 **287 ms**。

**阶段拆分**（C 批邻近的一轮）：`parallel-preflight` 28 ms → `runtime-install` 7 ms → `health-poll` 1,713 ms（累计 2,189 ms）。另一批同口径采样中 `health-poll` 为 4,413 ms（累计 4,919 ms）。**波动几乎全部落在 health-poll**，即引擎进程启动与端口轮询；文件检查与运行时安装稳定在 30~50 ms。


**应用自身 boot.log 同批记录**（权威分段，与脚本量到的 TOTAL 一致）：

| 阶段 | 耗时 | 累计 |
|---|---|---|
| orphan-reap | 4 ms | 17 ms |
| home-owner-check | 1 ms | 17 ms |
| guardian-restore | 16 ms | 17 ms |
| parallel-preflight | 11 ms | 28 ms |
| runtime-install | 7 ms | 35 ms |
| **hardssh-install**（实为三段并行，见注） | **411 ms** | 446 ms |
| user-data | 0 ms | 446 ms |
| profile-plugins | 3 ms | 449 ms |
| spawn | 27 ms | 476 ms |
| **health-poll** | **1,713 ms** | 2,189 ms |
| TOTAL（引擎就绪） | **2,350 ms** | — |
| webview-first-paint | — | **2,636 ms**（= TOTAL + 286 ms） |

注：`hardssh-install` 这个 step 名**名不副实**——它计时的是 `supervisorScope` 里三段并行任务
（hardssh 插件安装、Gradle launcher 迁移、用户数据外置）中最慢的那一段，而不是 ssh 安装本身。
本次 logcat 可见 `HardsshInstaller: no bundled hardssh assets (older APK); skip`，ssh 那段基本瞬时；
因此「每次冷启固定耗 411 ms 装 ssh」的说法不成立。但**具体由哪一段占掉 411 ms 尚未逐段取证**：
三段各自的耗时日志不在本次采样窗口内，需后续在各段临时打点才能归因。本文不猜测归属。

`health-poll` 1,713 ms 才是主体，与上述三段合计占引擎段 97%。

**系统级对照**：`am start -W` 的 `TotalTime` 三轮为 171 / 179 / 179 ms（`LaunchState: COLD`），只反映首帧，不代表引擎可用。


## 4. 已有优化尝试与已被否证的方向（避免重复试）

以下均来自 `AI_CONTEXT.md` 的历史章节，都是**实测结论**，不是推测。

### 4.1 已生效

| 措施 | 收益 | 记录位置 |
|---|---|---|
| Node 编译缓存（`NODE_COMPILE_CACHE` + 刷盘器） | 1,111.6 ms / 24.5% | 一·六·补 |
| 三路并行 preflight（orphan-reap / home-owner-check / guardian-restore） | 省 1,161 ms / 20.5%（模拟器） | 第一百四十二章 |
| guardian 338 次目录枚举收敛 | 同上批次 | 第一百四十二章 |
| WebUI shiki 预热改 `requestIdleCallback` | 首屏解析省 797 ms / 27.6% | 第一百四十三章（`23ce8bf5`） |
| WebView 预热占位页（`about:blank`） | 冷启前建好 Chromium 管线 | `MainActivity.preheatWebView()` |

### 4.2 试过且失败（不要再试）

| 方案 | 结果 | 原因 |
|---|---|---|
| V8 startup snapshot（`--build-snapshot`） | ❌ | 内部用 `minimalRunCjs` 跑入口，ESM 直接 `SyntaxError: Cannot use import statement outside a module`；快照不捕获 ESM `ModuleJob/ModuleMap` |
| Single Executable Application（SEA） | ❌ | blob 能生成，但 `main` 只支持 CJS；CJS 动态 `import()` 出的 ESM 仍逐个走磁盘，收益归零 |
| `--max-semi-space-size=16/32` | ❌ 更慢 | 1,140 ms → 1,430 / 1,370 ms |
| oniguruma `lazyCompileLength` 调参 | ❌ 噪声 | 配对 5 轮差值 −1 ~ +77 ms，不成立 |
| 全量预读 engine 下所有 js/mjs/cjs/json | ❌ 比不读还贵 | 8,000 ms（8,380 文件 / 633 MB），而引擎冷启只要 4.1~5.6 s |
| 删掉 shiki 预热 | ⚠️ 只是挪移 | 首屏快 624 ms，但首次滚到代码块要现场编译 500~660 ms |

### 4.3 冷/热盘是最大变量

同一份 engine、同一命令行，只改文件系统缓存（`drop_caches`）实测：热态中位 2,343~2,919 ms，冷盘中位 5,579~7,035 ms，**差 3.2~4.1 秒**。
所以任何"我们启动 X 秒"的结论都必须写明是冷盘还是热态——这也是本文三批数据差异（2.59 / 3.79 / 5.06 s）的主要解释。

### 4.4 一次失败实验：设备端直跑引擎做 A/B（2026-12-02）

想绕过重新打包，直接在设备上用同一份运行时手动起引擎、换 `android-overlay.yml` 做裁剪 A/B。**失败，结论不可用**：

- 复制 overlay 时误把 Kotlin `trimMargin` 的 `|` 前缀写进 YAML，引擎启动即 `YAMLException: end of the stream or a document separator is expected`；
- 更关键的是：`EngineConfig.ensureAndroidOverlay` 在**每次引擎启动时重写** `android-overlay.yml`（315 行自动生成），手动改的设备端文件会被覆盖，所以运行时改 overlay 不可能长期生效；
- 直跑还需要复刻 28 个环境变量，漏掉 `OPENSSL_CONF` 会直接走到 `/data/data/com.termux/...` 报 `Permission denied`。

设备已还原：overlay 回到自动生成的 315 行、引擎 `healthy on :3080`、临时文件已清。**结论：裁剪必须改源码 `EngineConfig.kt` 的 Tier0 名单并重新打包，不能在设备上热改。**

### 4.5 裁剪的实际空间（2026-12-03 归档取证，纠正 4.4 的方向）

在 `_runtime_bak/rt-arm64-20261112.zip`（15,299 entries / 419.1 MB 解压）里逐项统计，结论与直觉相反。

**① 实验性插件根本不在启动路径上。**
从 `dsh-base/cordis.patch.yml` 与 `dsh-web-app` 的 5 个 preset 合并出的默认装配集合是 **216 个插件 id**；
其中 **experimental 类为 0 个**。实验插件（`dsh-experimental-*`，共 32 个）只出现在 `OPTIONAL_BUNDLES` / `EXPERIMENTAL_BUNDLES` 清单里，
要用户在插件管理里手动开启才会加载。所以「扩 Tier0 到实验插件」这个方向**无效**——裁了也不减少启动加载。

**② 默认装配里零 UI 引用的有 77 个，但绝大多数是主干功能。**
216 个已装配 id 中，85 个自带 `client.js`（进 WebUI）；剩下里 77 个「既无 client.js、也没有被任何 client.js 引用」，
但逐个看描述是 `agent-loop` / `llm-deepseek` / `sandbox` / `bash-sandbox` / `session-persistence-jsonl` 这类**主干插件**，裁掉就是砍功能。

**③ 真正零用户可见行为的遥测/开发类只剩 5 个，已全部裁完。**
扫描 216 个已装配 id 中名字含 telemetry / otel / inventory / dev-context / hmr 的：

| 插件 | 状态 |
|---|---|
| `desktop-product-telemetry` | 已禁（Tier0） |
| `otel` | 已禁（Tier0） |
| `session-telemetry-otel` | 已禁（Tier0） |
| `plugin-package-inventory-deepseek` | 已禁（Tier0） |
| `harness-dev-context` | 已禁（Tier0） |
| `hmr` | **未禁**，纯开发热重载；被 20 个文件引用，裁它有风险，收益仅数十毫秒级 |

**判据自校验**：用这 5 个已生效的 Tier0 名字回查装配集合，**5/5 全部命中**——
说明「是否在装配集合内」这个判据本身成立，上面的零命中不是漏采导致。

**④ 归档侧仍有空间，但省的是首启解压而非每次冷启。**

| 类别 | 文件数 | 体积 | 占比 |
|---|---|---|---|
| `<pkg>/src/**`（TS 源码，运行时不加载） | 1,716 | 10.8 MB | 文件数 11.2%，字节 2.6% |
| `*.d.ts` / `*.map` | 0 | 0 | 该归档已不含 |
| `*.md` | 16 | 小 | 可忽略 |
| **合计** | **15,299** | **419.1 MB** | — |

`scripts/trim-runtime.py` 还能砍掉这 1,716 个文件。按历史记录「4.5 万文件解压 40 秒 vs 2 万文件 12 秒」，
这部分主要影响**首启解压**；对每次冷启的 `health-poll`（JS 模块解析）影响有限。

### 4.6 结论：插件裁剪这条路已到尽头

- 不损失功能的前提下能裁的，就是已落地的 5 个（省约 140 ms）。
- 再往下要么砍主干功能，要么冒 UI 白屏风险（有 client 引用的）。
- 实验插件不在启动路径，裁掉只省包体积与磁盘，不省启动时间。
- 归档 `trim-runtime` 的收益集中在首启解压，不在每次冷启。

**若要继续压启动，按收益排序：** ①后台预热（把等待藏起来，唯一能把感知降到亚秒的）；②`hmr` 试裁（数十毫秒级，需验证）；③`trim-runtime`（改善首启，非冷启）。

## 5. 结论与边界

- 本次真机（PLZ110 / Android 16 / beta.177）引擎就绪落在 **2.35 ~ 5.06 秒**（boot.log 记录 2.35/2.37/2.40/2.42 s，脚本侧最慢一批中位 5.06 s；差异来自批间环境不同），页面可用比引擎就绪晚 **约 0.29 秒**。外部实测 5 秒与最慢一批相当，**与 README 标注的「主流中端 5~6 秒」一致，不是数据造假，是场景与口径未对齐**。
- **中段（引擎就绪 → 页面可用）只有约 0.29 秒（webview-first-paint − TOTAL = 286 ms）**，不是主要耗时来源。真正的开销集中在 `health-poll`（引擎进程启动 + 端口就绪轮询），实测 1.7 ~ 4.4 秒，外加每次都跑的 `hardssh-install` 411 ms；两者占引擎段 97%。要优化应从这里入手，而不是 WebUI 加载。
- README 的 2.3 秒目前**只有结论、没有留存证据**：仓库内没有对应机型的 boot.log 或测量记录，该数值应视为历史观察值，复现前不宜再对外引用为确定值。
- **Linux 容器模式：尝试了，但未能进入，数据无效。** 本次通过 root 临时改 `dsh_ui` 偏好把 `engine_linux_mode` 置 true 后测了 3 轮，结果为 3,385 / 6,064 / 5,541 ms（页面可用 3,868 / 6,870 / 7,017 ms）。
  但取证发现**引擎并没有跑在容器里**：
  · `/proc/<node>/root` 仍指向宿主的 `/`，不是 rootfs；
  · `files/linux/runner` 下只有 `dsh_alpine`（42,856 B，启动时落盘），没有解包后的 rootfs；
  · logcat 无 `EngineMode` 判定行、无 `LinuxEngineLauncher` 启动行。
  原因：`LinuxEngineLauncher.readiness()` 需要 `LinuxEnvironmentManager.status() == READY`，而该机 `files/linux` 从未部署过 rootfs，返回 `NeedsDeploy` → 回落到原生模式。
  因此这三轮实际是**原生模式**在「刚改过偏好、系统较热」时的数据，不能作为 Linux 启动耗时引用。要测 Linux 必须先在工作台的「部署/修复」入口完成 rootfs 解包与装包，属独立验收项。
  设备已恢复：偏好改动已撤销（`engine_linux_mode` 键已移除，`grep -c` 回读为 0），备份留在 `/data/local/tmp/dsh_ui.xml.bak`，重启后确认回到原生模式。
- 未区分的变量：设备温度/后台负载、WebView 冷热、是否首启解压、网络状态。若要做版本间对比（如怀疑某版本变慢），需固定版本、同机、同轮数、同冷热状态，各测 ≥5 轮取中位数。