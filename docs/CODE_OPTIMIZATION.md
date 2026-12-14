# 代码优化清单（可感知优先）

> 日期：2026-12-04 · 基线 `main` `971b09dc` · 设备：PLZ110 / arm64 / Android 16 / SDK 36
> 口径：本文只写**实测数字**与**读到的源码位置**；未在真机量化收益的地方明确标注「未验证」。

## 0. 先纠正上一轮我给错的一个数

上一轮报告里我写了「`EndpointCatalog.e()` 一个函数 2149 行」。**那是我的度量错误**，
现在纠正：`e()` 是 **12 行的单表达式函数**（`EndpointCatalog.kt:42-53`），
真正长的是它下面的 `private val GROUPS`（`EndpointCatalog.kt:60` 起，到 `:2190` 的
`ENTRIES` 之前，约 **2130 行数据字面量**）。

差别很重要：**函数长 = 逻辑复杂度高；数据字面量长 = 只是表大**。
我的解析脚本前两版把「`val X = listOf(` 开头的括号块」误判成函数体，
第三版（排除无块体的声明）才得到可信结果：

| 度量 | 可信值 |
|---|---|
| Kotlin 块函数总数 | 3,393 |
| > 150 行的函数 | 49 |
| > 300 行的函数 | 9 |
| 最长函数 | `BehaviourTest.readTraceFile` **1,610 行** |

所以「拆 `EndpointCatalog`」的定性变了：它是**可读性/维护性**项，不是性能项。

---

## 1. 已做（本次改动的三项，可感知）

### 1.1 `ExtensionManager` 的「已装扩展补链迁移」改为进程内只跑一次

- **位置**：`app/src/main/java/app/dsh/mobile/engine/ExtensionManager.kt` `init`（原 `:373-406`）
- **问题（代码级已核实）**：`init` 里的迁移块**没有被任何守卫包住**，而
  `ExtensionManager` **不是单例**——`git grep` 实测 5 处各自 `new`：
  `DshApp.kt:21`（lazy 单例）、`SettingsActivity.kt:492`（`onResume` 每次回前台）、
  `AgentBridge.kt:1095` 与 `:1727`（`/ext/list`、`/ext/check`，安装协议会反复轮询）、
  `EngineSupervisor.kt:913`、`FullRepair.kt:304`。
  于是**打开一次设置页 = 主线程重跑一遍**：解析 26KB
  `extensions/catalog.zh-rCN.json`（实测 26,133 B）、逐扩展重建 `sh`/`bash` 软链、
  重放 link manifest、`binExists` 探测声明的 bins。
- **改法**：抽出 `migrateInstalledExtensions()`，用 `startupMigrateDone`（`AtomicBoolean`）
  与已有的 `startupCleanupDone` 同款守卫，**同一进程只跑一次**。
- **语义边界（为什么安全）**：它本质是「给旧版本装好的扩展补课」的一过性迁移；
  新装扩展走 `installPhase` 里另一处 `ensureShimInterpreters`（`ExtensionManager.kt:819`），
  **不受影响**。迁移本身幂等（已带 marker 的目录、已存在的软链都跳过）。

### 1.2 迁移里消除 O(N²) 目录列举

- **位置**：`otherExtBins`（原 `:1593-1600`）
- **问题**：原实现每次都自己 `extRoot.listFiles()`，而调用点在**每个扩展的循环体内**
  （原 `:379`）——N 个扩展 = N 次全目录列举 + N×N 次 `isDirectory`/`MARKER` 探测。
- **改法**：`otherExtBins(exclude, allDirs)` 接受已列出的目录列表；调用点只列一次。
  默认参数保留原行为，其他调用点无需改动。

### 1.3 设置页扩展计数移出主线程

- **位置**：`app/src/main/java/app/dsh/mobile/SettingsActivity.kt` `refreshExtEntry`
- **问题**：`onResume`（`:478`）→ `refreshExtEntry` → `ExtensionManager(this).activeCount()`
  **整条链在主线程上**。`activeCount` = `activeRoots(ctx).size`，而 `activeRoots`
  对**每个**已激活扩展做一次 `File(dir, ".ext-version").isFile` 探测，
  首次还会走 `repairFlattenedUsrLinks` 的 `Files.walkFileTree`（整棵扩展树）。
- **改法**：先渲染占位 `setting_ext_count_pending`（新增文案，**六种语言全部补齐**：
  en / de / pt-rBR / ru / th / zh-rCN），后台线程算完再 `runOnUiThread` 回填；
  读失败回落旧行为 0；`isFinishing || isDestroyed` 时丢弃结果，避免泄漏回调。
  **不给 0 当占位**：0 会被用户读成「一个扩展都没装」。

### 1.4 本次验证到的（附证据）

| 项 | 命令 | 结果 |
|---|---|---|
| Kotlin 编译 | `gradle :app:compileDebugKotlin -x :app:prepareRuntimeAssets` | **BUILD SUCCESSFUL in 18s** |
| JVM 单测 | `gradle :app:testDebugUnitTest -x :app:prepareRuntimeAssets` | **BUILD SUCCESSFUL in 50s**（16 个测试类全通过） |
| i18n 门禁 | `python scripts/check-i18n.py` | **EXIT 0**，All checks passed |
| 打包 | `gradle :app:assembleDebug -x :app:prepareRuntimeAssets` | BUILD SUCCESSFUL in 1m2s |

**未验证（明确标注）**：真机上的实际耗时收益。
原因两条，都不是「懒得测」：
1. 设备 `192.168.101.21:9000`（PLZ110 / Android 16 / SDK 36）上装的是
   **versionCode 556 / 1.6.0-beta.181**，而工作树 `app/build.gradle.kts:472` 是 **versionCode 412**——
   装我的 debug 包属于**降级安装**，会覆盖宝宝日常在用的正式包。
2. 我的 debug 包是 `-x :app:prepareRuntimeAssets` 出来的，**不含通过校验的 runtime zip**
   （仓库里 `_runtime_bak/rt-arm64-20261112.zip` 被 `prepareRuntimeAssets` 判为
   「lacks the sharp Android fallback」而拒绝），装上会直接跑不起引擎。

→ **真机量化必须走一次正式构建授权**，不能拿这个 debug 包顶上。

### 1.5 `EndpointCatalog.GROUPS` 数据拆分（P2-2.9，2026-12-04 完成）

把 2,127 行纯数据字面量（23 组 / 178 条端点）从 `EndpointCatalog.kt` 拆到
`app/src/main/java/app/dsh/mobile/engine/catalog/` 九个文件：

| 文件 | 组数 | 行数 |
|---|---|---|
| `PerceptionEntries.kt` | 5 | 326 |
| `RadioEntries.kt` | 1 | 288 |
| `ScreenInteractionEntries.kt` | 3 | 319 |
| `PrivilegedEntries.kt` | 5 | 238 |
| `ScreenActionEntries.kt` | 1 | 409 |
| `TaskHandoffEntries.kt` | 3 | 261 |
| `MemoryEntries.kt` | 2 | 156 |
| `SelfInspectionEntries.kt` | 1 | 104 |
| `UserDataEntries.kt` | 2 | 142 |

外加 `catalog/EntryDsl.kt`（包级 `internal fun e(...)`）。主文件 **2,600 → 约 510 行**。

**为什么这样拆而不是按编号机械切**：按组名映射到九个主题文件，而不是按 1..23 顺序切十段。
理由是「按主题」以后再加端点只需进对应文件，「按序号」每加一条都可能要重排后面的分段。
各组在原始顺序里本就连续，所以文件拼接后 178 条端点的顺序与拆分前逐条一致 ——
`renderRoster` / `search` / `flatMap` 都依赖顺序，这点是硬约束。

**等价性怎么证的**：不看「输出看起来一样」，而是把 178 条端点的 10 个字段 dump 到
`app/src/test/resources/catalog/golden.txt`（73,859 B，扁平 key=value）再逐条比对，
另加 23 组的分组顺序断言。**负对照**：把 `watch` 的 path 改成 `/dev/watch-BROKEN`，
恰 1/178 转红并报 `want=/dev/watch got=/dev/watch-BROKEN`；还原后复跑绿、字节比对一致。

**探针同步**：新增 `scripts/probes/_catalog_src.py` 的 `read_catalog()`，把主文件 + 九个数据文件
按固定顺序拼成一整段源码（14.4 万字符）。15 个探针改用 `_catalog_text()`。
顺带修掉 `.scratch/` 本地备份树让 `_test_webview_polyfill_gate` 长期假红的问题
（`.scratch/` 被 `.gitignore:3` 忽略，不是仓库内容；受管文件写死版本号仍会红，已用负对照证明）。

**验证**：`compileDebugKotlin` BUILD SUCCESSFUL（4m30s，需 `-Dkotlin.compiler.execution.strategy=in-process`，
否则首次报 `Daemon compilation failed: null`）；`testDebugUnitTest` **150 tests / 0 failures / 0 errors**；
`check-i18n.py` exit 0；`check-ui-tokens.py` exit 0；全量静态探针 **181 通过 / 0 失败 / 3 跳过**。

---

## 2. 待做（已定位到行，按可感知程度排序）

### P1·可感知，待授权（需要动 `onResume` / 生命周期）

| # | 位置 | 现象 | 代价 | 风险 |
|---|---|---|---|---|
| 2.1 | `SettingsActivity.kt:417` `versionName()` | `onResume` 每次都走 Binder 查包（`:397` 与 `:427` 两处调用） | 单次 ~0.1-1 ms，但每次回前台都付 | 低：加 `by lazy` 或进程级缓存即可 |
| 2.2 | `LinuxActivity.kt:188-193` `onCreate` | 四个 `get(this)` 单例在 `setContentView` **之前**；骨架渲染在 `:197` | 未逐项计时 | 中：`get()` 内部若有读盘就会推迟首帧。需先实测每个 `get()` 的耗时再动 |
| 2.3 | `ExtensionManager.kt:1974` `repairFlattenedUsrLinks` | 首次对每个扩展走 `walkFileTree` 整树 | 未测（大扩展如 ffmpeg 是 136MB 级） | 中：已移出主线程（1.3），若仍觉得慢可再改「后台预热 + 标记位」 |
| 2.4 | 全局 `Toast.makeText` 125 处 / 36 文件 | 不是性能问题，是**一致性**问题 | — | 低：抽 `Toasts.show(ctx, resId)`，但属重构，收益在可维护性 |

### P2·结构性，不直接影响手感（但影响 AI 协作与缺陷率）

| # | 项 | 实测数字 | 为什么值得做 |
|---|---|---|---|
| 2.5 | **静默失败面** | `runCatching` **1,976 处 / 208 文件**；`getOrNull()`+`getOrDefault()` **823 处**；`AgentBridge.kt` 单文件 167 处 | 823 个「失败折成 null/默认值继续跑」的出口，正好是宝宝反复强调的假绿温床 |
| 2.6 | **测试/源码比** | `app/src/test` **16 文件 / 2,026 行**；`app/src/main` **120,825 行** → **1.7%**；`androidTest` **0 个** | 有 `scripts/jvm/BehaviourTest.kt`（3,785 行）当行为基线，但没有覆盖到 engine/bridge 层 |
| 2.7 | **静态检查缺失** | gradle 里无 ktlint / detekt / spotless（`grep` 0 命中） | 有 i18n 与 UI token 两个 python 门禁，但无代码风格门禁 |
| 2.8 | **大文件集中** | >2,000 行 **10 个**；>1,000 行 **27 个**；最大 `AgentBridge.kt` **5,282 行**、`MainActivity.kt` **4,938 行** | 单文件 5 千行时，任何 agent 改一处都要读半个文件，是协作成本的硬上限 |
| 2.9 | ~~**`EndpointCatalog.GROUPS` 数据字面量**~~ **✅ 已做（2026-12-04）** | 2,127 行、23 组、178 条端点 → 拆成 9 个文件 2,126 行；主文件 2,600 → 510 行 | 见 §1.5 |

**2.9 的验收口径（已达成）**：不是靠「JSON 输出看起来一样」目测，而是先把 178 条端点的
10 个字段 dump 成 `app/src/test/resources/catalog/golden.txt`（73,859 B）再逐条比对，
外加 23 组的分组顺序断言 —— `EndpointCatalogGoldenTest` 共 2 项。

---

## 3. 不建议做（已用外部先例否掉）

**Rust 重写运行时**——已有实测证据，不再展开：
Bun 用 Rust 重写 535,496 行 Zig 代码，约 50 个动态工作流跑 11 天、$165,000，
换来的启动收益是 **Linux p50 517 → 464 ms（+10%）**，吞吐 +3~5%，另带 **19 个已知回归**。
原文结论句：*"Boring is good."*

我们的瓶颈在 `health-poll` 的 **JS 模块解析执行**，换宿主语言**动不了这一段**（JS 还是 JS）。
要否掉只需一个两小时的探针：设备上跑 `node --cpu-prof`，把 `health-poll`（实测 1.7-4.6 s）
拆成「Node/V8 初始化」与「JS 解析执行」。**前者 < 15% 就直接否掉**。

---

## 4. 方法论落点（Anthropic code-migration-kit 的可用部分）

六步法里，我们真正用得上的是三条硬规则，与「重写」无关：

1. **元规则**：如果两个 agent 可能答出不同结果，这件事必须写进规则手册，定死一次。
2. **无 judge 就无退出条件**：先有能跑的测试/对照，再允许批量改；没有就先建 parity harness，
   并且要**对着原版和「故意改坏版」双向验证**（只对原版验证等于没验证）。
3. **编译错误当工作队列，fixer 不许碰编译器**：一次 survey build 打分，错误列表按模块切分，
   由独占的 build daemon 跑编译。这样并行 fixer 不会互相污染构建缓存。

反信号（什么时候**不要**用 swarm）：少于约 10 个文件、文件强耦合需协调、预算撑不住。
我们 `EndpointCatalog` 拆分（178 条独立表项、规则一句话、judge 现成）**正命中适用区**；
`AgentBridge.kt` 拆分（5,282 行强耦合、无 judge）**正命中反信号**——先建 judge 再谈拆。

---

## 5. 复跑建议（下次接手时先跑这三条）

```sh
# 1) 编译（跳过 runtime 资产校验，因为仓库里的 zip 过不了 sharp 补丁检查）
gradle -p . :app:compileDebugKotlin -x :app:prepareRuntimeAssets

# 2) 单测
gradle -p . :app:testDebugUnitTest -x :app:prepareRuntimeAssets

# 3) 两个文本门禁
python scripts/check-i18n.py
python scripts/check-ui-tokens.py
```

Gradle 不在 PATH 上，本机可用：
`/c/Users/Qt/.gradle/wrapper/dists/gradle-9.5.0-all/aca6g93cdtcf0oapcfka748qh/gradle-9.5.0/bin/gradle`
（CI 与本地版本不同：CI 是 Gradle 8.9，AGP 8.6.1 要求 8.7+）。
