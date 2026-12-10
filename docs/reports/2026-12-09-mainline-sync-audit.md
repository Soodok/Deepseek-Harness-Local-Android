# 2026-12-09 主线同步审计：feat/flutter-native-chat 对 main

## 0. 基本信息

| 项 | 值 |
|---|---|
| 分支 | `feat/flutter-native-chat` |
| 同步前 SHA | `59c44db2bc7ba5e26b4e1d69efa0699a9d802be7` |
| 同步后 SHA | `84cab55e`（修复提交；本报告随后单独提交） |
| 备份 tag | `backup/pre-main-sync-20261209` = `446e2259bd3b6029d9d362e7ad3e7aae4eaeb4d4` |
| 范围 | `HEAD..main` 共 328 个提交（本分支领先 main 67 个，未推送） |
| 实际操作 | 未合并 main；未推送；未改动远端；未触碰 `E:\tmp\wt-onboarding` |

## 1. 结论

**在已有的 5f6a9116（设置页三处缺陷）之外，只新增取入 1 项：`0519bdf7` 中 `SettingsActivity.kt` 的 7 行改动（本分支提交 `84cab55e`）。其余提交均不取，逐条理由见下。**

需要如实说明的两点：

1. `0519bdf7` 的提交标题为 `perf(settings)`，但其内容实质是一处竞态缺陷的修复，属于低严重度。取入依据是两条判据均成立（文件存在、缺陷在本分支源码中仍在），而不是“必须取”的紧迫性。若评审认为严重度不足以支撑取入，回退该提交即可，不影响其他内容。
2. 该提交原本还新增 `docs/reports/2026-12-04-emulator-acceptance.md`。该文件在本分支不存在，与缺陷修复无关，故未带入。因此未使用 `git cherry-pick -n`，而是只导出该提交在 `SettingsActivity.kt` 上的补丁，用 `git apply --index` 应用，以避免暂存区里出现无关新文件。零冲突。

### 1.1 取入项

| SHA | 主题 | 本分支落地 |
|---|---|---|
| `0519bdf7` | perf(settings): 扩展计数回填加代次守卫 | `84cab55e`，仅 `SettingsActivity.kt`（+7 行） |

### 1.2 排除项（逐条）

范围：`git log --oneline HEAD..main --grep='^fix'` 11 条、`--grep='^perf'` 3 条，另扫描所有触及 `app/`、构建脚本与门禁脚本的非 docs 提交（共 19 条）。`git log HEAD..main -- flutter_ui` 命中数为 0，主线从未修改原生聊天代码。

| SHA | 类别 | 处理 | 理由 |
|---|---|---|---|
| `5f6a9116` | fix(settings) | 已取（`59c44db2`） | 前序工作；`git cherry` 判定补丁等价 |
| `844a0682` | perf(settings) | 无需取 | `git cherry HEAD main` 标记为 `-`，补丁已存在于本分支（`ExtensionManager.kt` 与 main 无差异；`startupMigrateDone`、`migrateInstalledExtensions` 均在 HEAD） |
| `0519bdf7` | perf(settings) | **取** | 见 1.1 与第 2 节 |
| `35c4c043` | perf | 排除 | 三个文件（status 表、GPU 基线报告、`harness/swrender/gpubench.c`）在本分支均不存在（`git cat-file -e` 实测） |
| `466df60d` | fix(webview) | 排除 | 改 `app/src/main/assets/web-integration/manifest.json`，目录在本分支不存在 |
| `1b778720` | fix(webview) | 排除 | 5 个文件中 4 个不存在（`app/src/gecko/...`、`web-integration/*`）；唯一存在的 `MainActivity.kt` 改动是给 Gecko 转发块加 `BuildConfig.DEBUG` 判断，而该转发块（`LowBrowserActivity`）在本分支的 `MainActivity.kt` 中不存在（`git grep` 零命中），无可修复对象 |
| `ad87f8bf` | fix(webview) | 排除 | 仅改 `app/src/gecko/.../LowBrowserActivity.kt`，不存在 |
| `8129cadb` | fix(webview) | 排除 | 改 `app/src/gecko/`、`web-integration/content.js`（不存在）及 `AI_CONTEXT.md`（仅文档） |
| `4a757f0f` | fix(webview) | 排除 | 仅改 `web-integration/page-bridge.js`，不存在 |
| `2d3bb0d0` | fix(webview) | 排除 | 改 `web-integration/page-bridge.js`（不存在）及 `AI_CONTEXT.md`（仅文档） |
| `c16b3a6d` | fix(docs) | 排除 | 仅改 `docs/reports/` 状态表，文件在本分支不存在 |
| `8a22e50e` | fix(docs) | 排除 | 同上 |
| `e0128a60` | fix(docs) | 排除 | 同上 |
| `f602bb91` | fix(docs/probe) | 排除 | 改 docs/reports 两份状态表、`scripts/probes/r154_159_gate.sh`（均不存在）及 `harness/svcprobe/out*` 的 .class/.dex（A 路线产物） |
| `96935e04` | build(release) | 排除 | 发布渠道策略与 CI 作业变更，另含新增的 `UpdateFailure.DebugNotPublished` 文案；属于产品决策与新功能，不是缺陷修复，且涉及 11 个文件中有 1 个本分支不存在 |
| `c93a91c5` | refactor(catalog) | 排除 | 重构，14 个文件中 12 个不存在 |
| `dd204a5d` | chore(version) | 排除 | 仅版本号，且会与 `app/build.gradle.kts` 冲突 |
| `c59eaf98`、`c5df5326`、`2c09653c`、`3cc33fe0`、`2927fcfe` 等 webview/Gecko feat 与 test | feat/test | 排除 | 依赖缺失的 Gecko 目录；`2c09653c` 标题含“修好消息解析”，但修的是 Gecko 宿主自身代码 |

说明：本次逐条 `git cat-file -e` 的实测覆盖 `35c4c043`、`0519bdf7`、`844a0682`、`f602bb91`、六个 webview 修复与三个 docs fix，以及上表中涉及的 app/ 非 docs 提交的文件存在性汇总。对其余 docs、test、probe 提交（共约 250 条），仅依据“均不触及 `flutter_ui/` 且不触及 `app/src` 的现存文件”的路径统计排除，未逐条阅读。

## 2. 取入修复的详情：`0519bdf7`

**改动文件**：`app/src/main/java/app/dsh/mobile/SettingsActivity.kt`（+7 行，无删除）。

**为什么本分支需要**：`SettingsActivity.refreshExtEntry`（本分支 `:504` 起）在 `onResume` 路径中启动后台线程计算 `ExtensionManager(this).activeCount()`，回填前只判断 `isFinishing || isDestroyed`，没有轮次校验。设置页反复进出时，较早启动的线程可能晚于较新的线程完成，用较早时刻取得的计数覆盖较新的结果，也会提前盖掉占位符「…」。

**两条判据**：

1. 文件存在：`git cat-file -e HEAD:app/src/main/java/app/dsh/mobile/SettingsActivity.kt` 成功；前置提交 `844a0682` 的内容已在本分支。
2. 缺陷仍在：已阅读同步前 `SettingsActivity.kt:504-520`，无 `extCountGeneration`，回填线程仅判 `isFinishing || isDestroyed`。同步前 SHA 上 `git grep extCountGeneration` 命中 0 行（负对照）。

**落地核对**（`git grep -n extCountGeneration HEAD -- app/src/main/java/app/dsh/mobile/SettingsActivity.kt`）：

```
SettingsActivity.kt:55:    private var extCountGeneration = 0
SettingsActivity.kt:513:        val generation = ++extCountGeneration
SettingsActivity.kt:518:                if (generation != extCountGeneration) return@runOnUiThread
```

**严重度评估**：两轮线程调用的是同一个 `activeCount()`，在计数未变化时旧结果与新结果相同，界面上不可见。仅在两轮之间扩展数量发生变化（例如从扩展中心安装或卸载后返回）且旧线程晚于新线程完成时，才会显示过期数字。因此为低严重度。

**5f6a9116 三项缺陷的落地复核**（前序工作，本次只做只读复核，`git grep ... HEAD`）：

- `secLayoutMode` 重复块：同步前 `446e2259` 上命中 `SettingsBgActivity.kt:181` 与 `activity_settings_bg.xml:400`；当前 HEAD 对 `app/src/main` 命中 0 行，已移除。「设置页布局」的正式入口保留在 `activity_appearance.xml:210`、`AppearanceActivity.kt:364`。
- 模糊输入框字面 `%d`：`activity_settings_bg.xml:325` 现为 `android:hint="@string/setting_bg_blur_hint"`；`setting_bg_blur_hint` 已在 6 个语种 `strings.xml` 中定义（如 `values/strings.xml:1258`）。
- `setting_bg_blur_value` 仅剩定义（6 个语种），不再被引用。

## 3. 门禁结果

产物保存在 `E:\tmp\audit-flutter-sync-20261209\`（工作树之外）。

### 3.1 `git diff --name-only 59c44db2bc7ba5e26b4e1d69efa0699a9d802be7 HEAD`（修复提交后）

```
app/src/main/java/app/dsh/mobile/SettingsActivity.kt
```

仅此一个文件，无意外文件。本报告提交后会新增 `docs/reports/2026-12-09-mainline-sync-audit.md`。

### 3.2 check-i18n（`PYTHONIOENCODING=utf-8 python scripts/check-i18n.py`）

| 项 | 基线（备份 tag `446e2259`，临时 worktree） | 同步后 |
|---|---|---|
| 退出码 | 1 | 1 |
| `::error::` 行数 | 106 | 106 |

两份清单的 `::error::` 行按原顺序逐行比较，**完全一致**（`Compare-Object -SyncWindow 0` 无差异）。基线 worktree 已用 `git worktree remove --force` 删除，`git worktree list` 中无残留。

两份完整输出之间另有 20 条非错误行的差异，均已解释：

- 2 行 `SyntaxWarning` 仅路径前缀不同（基线 worktree 路径 vs 本工作树路径）。
- 字符串总数 1964 → 1965、各语种 sync 计数 +1、未使用列表多出 `setting_bg_blur_hint`：来自已提交的 `59c44db2`（该提交新增了 6 个语种的 `setting_bg_blur_hint`，见其 `git show --stat`），不是本次改动引入；本次改动不含任何资源文件。

### 3.3 check-ui-tokens（`PYTHONIOENCODING=utf-8 python scripts/check-ui-tokens.py`）

退出码 0，输出“All UI token checks passed.”。与基线（同为退出码 0）相比仅有一行差异：`android:tint` 计数 157 → 156，来自 `59c44db2` 对 `activity_settings_bg.xml` 的精简，非本次改动。

### 3.4 编译

```
gradle -p . --no-daemon :app:compileDebugKotlin -x :app:prepareRuntimeAssets \
  -Dkotlin.compiler.execution.strategy=in-process -Pkotlin.incremental=false
```

结果：`BUILD SUCCESSFUL in 2m 13s`，`GRADLE_RC=0`；`:app:compileDebugKotlin` 实际执行（非 UP-TO-DATE）。输出仅含既有的弃用与冗余调用警告；`SettingsActivity.kt` 的警告位于 `:440`、`:1199`、`:1253`、`:1281`，均不在本次新增行。

### 3.5 Flutter

- `flutter analyze`（`flutter_ui/`）：退出码 1，37 条（warning 10、info 27），**全部位于 `test_probe/`**，`lib/` 与 `test/` 均为 0 条。本次改动未触及 `flutter_ui/`（`git diff --name-only HEAD -- flutter_ui` 为 0 行），故这 37 条为既有问题，不是本次引入。
- `flutter test`（设置页与欢迎页相关 12 个文件：`settings_page_test`、`settings_controller_test`、`settings_integration_test`、`settings_readability_test`、`settings_session_permission_ui_test`、`native_settings_service_test`、`native_settings_profile_cache_test`、`host_settings_bridge_test`、`welcome_brand_test`、`welcome_layout_test`、`appearance_extras_page_test`、`update_settings_page_test`）：末行 `00:20 +123: All tests passed!`，123 项通过，退出码 0。

### 3.6 负对照

本次没有新增任何检查或断言，也没有放宽或删除任何断言。代次守卫本身只做了静态对照：在同步前 SHA 上 `git grep extCountGeneration` 命中 0 行、在 HEAD 上命中 3 行，说明该核对方式能区分有无守卫；但这只是存在性核对，不是行为测试。

## 4. 未验证项与风险

- **竞态行为未实测**：未在真机或模拟器上复现“连续进出设置页”场景，也没有为 `refreshExtEntry` 编写单元测试。编译通过只证明语法与类型正确，不证明行为正确。
- **逻辑推断**：代次守卫的正确性依据代码阅读：`++extCountGeneration` 与回填比较均在主线程执行（`onResume` 与 `runOnUiThread`），因此该字段无需 volatile。这是推断，未经测试验证。
- **Kotlin 单元测试未运行**：原提交自述 `testDebugUnitTest` 150 项通过，本次未复跑，以编译通过为准。
- **未覆盖的 Flutter 测试**：仅运行了与设置页、欢迎页相关的 12 个测试文件，完整 `flutter test` 未运行。
- **约 250 条 docs、test、probe 提交为路径级排除**：未逐条阅读内容。依据是它们不触及 `flutter_ui/`，也不触及本分支存在的 `app/src` 文件。若其中某条的标题或正文声称修复了 UI 缺陷，本次审计不会发现，这是该方法的固有局限。
- **`844a0682` 为“补丁等价”判定**：依据 `git cherry` 与 `ExtensionManager.kt` 同 main 无差异；`SettingsActivity.kt` 与 main 另有 52 行差异，其余差异未逐行比对，仅确认其中不含本次要取的代次守卫。
- **既有红项**：check-i18n 的 106 条错误与 `flutter analyze` 的 37 条 `test_probe/` 问题均为既有基线，本次未处理。
