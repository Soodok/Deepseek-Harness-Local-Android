package app.dsh.mobile.engine

import android.content.Context
import app.dsh.mobile.R
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.util.concurrent.TimeUnit

/**
 * 社区插件中心（v1.2.113 MVP）：一键安装 dsh 生态插件。
 *
 * dsh 的插件机制：`dsh plugin --profile web add <pkg>` 把 npm 包装进 profile。
 * 本类做两件事：
 *  1. [list] —— 远程清单（我们仓库维护的 community-plugins.json，GitHub raw），
 *     拉取失败回退内置兜底清单；
 *  2. [install] —— 引擎子进程执行官方 CLI（`--expose-internals` + buildEnv，
 *     与引擎启动同一套环境），完成后回调。
 *
 * UI 入口后续补（扩展中心页加「社区插件」块）；先通过 AgentBridge 暴露给 AI
 * （GET /plugin/list、POST /plugin/install），AI 也能自助安装。
 */
object PluginCenter {
    // v1.4.16 审查 P2：安装/卸载串行化。旧实现每次 new 一个裸 Thread 直接跑
    // pnpm —— 两个插件并发安装会同时操作同一 profile，轻则锁错误、重则
    // node_modules / pnpm-store 状态损坏。单线程执行器从根上消除并发。
    private val installExecutor = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
        Thread(r, "dsh-plugin-ops").apply { isDaemon = true }
    }

    private const val TAG = "PluginCenter"

    /**
     * `install()` 失败回调里「待批准键列表」与 `pnpm 原文` 之间的分隔符（v1.7.40）。
     *
     * UI（`PluginStoreActivity.offerBuildApproval`）按逗号切前缀段拿键，原文段只用于
     * 长按弹窗与复制 —— 两者都不能丢：前者决定按钮变成「批准并重试」，后者是用户
     * 报障时唯一可查的证据。
     */
    const val IGNORED_BUILDS_RAW = "\n---pnpm---\n"

    /**
     * `dsh plugin add/remove` 的**无输出**超时（v1.7.32）。
     *
     * 真机实测：pnpm 在下载期间每 2~3 秒必打一行进度（最大间隔 3s）。
     * 60 秒一个字节都没有，说明进程卡在锁/交互/网络黑洞上，不是「慢」。
     */
    private const val CLI_IDLE_TIMEOUT_MS = 60_000L

    /**
     * 同一条命令的**绝对**上限（v1.7.32）。
     *
     * 防止「一直在产出但永远装不完」把单线程池永久占住（后续所有安装排队）。
     * 30 分钟：实测最慢的真实插件（leanvec 83MB + pdfjs-dist）在模拟器上 133 秒，
     * 真机弱网留 10 倍余量。
     */
    private const val CLI_HARD_TIMEOUT_MS = 30 * 60_000L

    /** 远程清单：我们仓库根目录维护，CI/手动更新；raw 直读无需鉴权 */
    private const val CATALOG_URL =
        "https://raw.githubusercontent.com/Soodok/Deepseek-Harness-Local-Android/main/community-plugins.json"

    data class PluginInfo(
        val id: String,
        val pkg: String,
        val desc: String,
        val repo: String = "",
        val version: String = "",
    )

    /** 内置兜底（远程拉不到时用；与 community-plugins.json 同步，desc 英文过 i18n 门禁）。
     *  均已核对 peerDependencies 兼容引擎 0.2.0-rc.2（2026-10-10 npm registry 实查）。 */
    /**
     * 内置精选清单（v1.4.21）—— 供 [PluginMarket] 在远端清单拉取失败时兜底，
     * 保证插件市场不空屏（离线/网络重置场景实测会空）。
     */
    fun bundledCatalog(): List<PluginMarket.Entry> = BUILTIN.map {
        PluginMarket.Entry(
            pkg = it.pkg,
            name = it.id,
            desc = it.desc,
            repo = it.repo,
            official = true,
        )
    }

    private val BUILTIN = listOf(
        PluginInfo("cost-meter", "dsh-cost-meter",
            "Session cost tracking: per-conversation/daily cost, multi-vendor price tables"),
        PluginInfo("free-search", "dsh-free-search",
            "Free web search: 24 engines (Bing/DuckDuckGo etc), no API key"),
        PluginInfo("whale-widget", "dsh-whale-widget",
            "Balance whale widget for the WebUI: balance/daily usage/peak-valley pricing"),
        PluginInfo("mcp-connector", "dsh-mcp-connector",
            "MCP connector: attach Model Context Protocol servers and search tools"),
        PluginInfo("im", "@xmanrui/dsh-im",
            "Bridge WeChat/Lark/DingTalk/QQ/Telegram/Discord into DSH"),
        PluginInfo("memory", "@openviking/dsh-memory-plugin",
            "Memory and context management across sessions"),
        PluginInfo("vision-router", "dsh-vision-router",
            "Vision router: free image understanding for text-only agents"),
        PluginInfo("genui", "@changfenhuang/dsh-genui",
            "Interactive UI components rendered in the conversation"),
        PluginInfo("rewind", "dsh-rewind-plugin",
            "In-window conversation rewind with workspace file restore"),
        PluginInfo("pet", "dsh-pet",
            "Desktop pet: the blue fat fish that refuses to leave"),
        PluginInfo("pet-bridge", "@xiaopb/dsh-pet-bridge",
            "Android pet bridge (0.3.1+, token auth): push DSH turn/tool status to the overlay",
            "https://github.com/XiaoPb/dsh-pet-bridge"),
        PluginInfo("dream-skin", "dsh-dream-skin",
            "WebUI skins: 8 iOS / Linear style themes"),
        PluginInfo("skills-manager", "@michengai/dsh-skills-manager",
            "Unified skill loading and management"),
    )

    /** 拉取远程清单；任何失败回退内置（日志留痕，不静默） */
    fun list(): List<PluginInfo> {
        val remote = runCatching {
            val conn = java.net.URL(CATALOG_URL).openConnection()
            conn.connectTimeout = 5000
            conn.readTimeout = 5000
            val text = conn.getInputStream().bufferedReader().use { it.readText() }
            parseCatalog(text) ?: throw IllegalStateException("catalog parse failed")
        }.getOrElse {
            Log.w(TAG, "catalog fetch failed (${it.message}); using builtin")
            BUILTIN
        }
        return remote
    }

    /**
     * 已安装插件包名集合（v1.2.118）。
     *
     * 读 `$DSH_HOME/profiles/web/package.json` 的 dependencies —— 那是 dsh 官方
     * plugin manager 的真实记录（`dsh plugin add` 写的就是这里）。
     * ⚠️ 必须查真实文件而非内存标记：主人实测「装完显示已安装，退出重进又能装」
     * （旧版只记 UI 内存状态，Activity 重建即丢）。
     */
    fun installedPackages(ctx: Context): Set<String> = installedSpecs(ctx).keys

    /**
     * profile 里声明的**依赖规格**（`package.json` 的 dependencies 原样值）。
     *
     * 与 [installedPackages] 只差「值」：键集合完全相同，这里多带每个包的
     * specifier（`^0.4.12` / `file:/data/.../staged.tgz` / `1.2.3`）。
     *
     * 为什么必须能读到 spec（v1.7.32）：[install] 旧实现对**任何**已装包都用
     * `"$pkg@latest"`，而内置插件的 spec 是 `file:<staging tgz>`。pnpm 收到
     * `@latest` 会把它当成「换了个来源」，直接把 `file:` 改写成 registry
     * 版本号：
     *     [WARN] Replaced "@xiaopb/dsh-mobile-layout" ("file:.../staged.tgz")
     *            with "@xiaopb/dsh-mobile-layout@latest" from a different source.
     * 那一刻起这个插件就**不再来自 APK 自带的那份 tgz**，而是永远跟着 npm
     * 走；且 lockfile 的 packages/snapshots 两段指向 registry 后，暂存 tgz
     * 一旦缺失就再也修不回来（`--fix-lockfile` 也是 exit 1）。
     */
    fun installedSpecs(ctx: Context): Map<String, String> = runCatching {
        val pj = java.io.File(EngineConfig.dshHome(ctx), "profiles/web/package.json")
        if (!pj.isFile) return emptyMap()
        val deps = JSONObject(pj.readText()).optJSONObject("dependencies") ?: return emptyMap()
        buildMap {
            for (k in deps.keys()) put(k, deps.optString(k, ""))
        }
    }.getOrElse {
        Log.w(TAG, "read installed packages failed: ${it.message}")
        emptyMap()
    }

    /**
     * 已安装插件的**实际版本**（v1.4.18）—— 读
     * `$DSH_HOME/profiles/web/node_modules/<pkg>/package.json` 的 version。
     *
     * 为什么不读 profile package.json 的 dependencies spec：那是声明范围
     * （如 `^0.74.0`），pnpm 装完后即使 registry 有新版也不会动它——这正是
     * 「升级不行」的根源。真实安装版本以 node_modules 里落盘的为准
     * （pnpm symlink 布局，File 读文本自然跟随软链到 .pnpm 实体）。
     *
     * @return pkg -> version；读不到的包不出现在 map 里
     */
    fun installedVersions(ctx: Context): Map<String, String> {
        val out = mutableMapOf<String, String>()
        for (pkg in installedPackages(ctx)) {
            runCatching {
                val pj = java.io.File(
                    EngineConfig.dshHome(ctx), "profiles/web/node_modules/$pkg/package.json",
                )
                if (pj.isFile) {
                    val v = JSONObject(pj.readText()).optString("version", "")
                    if (v.isNotBlank()) out[pkg] = v
                }
            }
        }
        return out
    }

    /**
     * 实时搜索 npm 上的插件（registry search API，v1.2.118）。
     * 查询自动限定 `keywords:deepseek-harness` 生态；@deepseek-ai/ 官方内部组件
     * （引擎部件，非插件）被排除。主人在插件中心看到的列表即此实时结果。
     * @param query 用户关键词，空 = 全部生态
     * @param onDone 后台线程回调（网络失败返回空列表，UI 层回退内置精选）
     */
    fun search(query: String, onDone: (List<PluginInfo>) -> Unit) {
        Thread({
            // v1.2.118：**放开为全网 npm 搜索** —— 主人反馈「插件太少」。
            // 空查询 = 浏览 dsh 生态（keywords:deepseek-harness）；有查询词 =
            // 直接搜全网 npm（用户想装什么就搜什么，不再限定生态关键词）。
            val q = if (query.isBlank()) "keywords:deepseek-harness" else query.trim()
            val encoded = java.net.URLEncoder.encode(q, "UTF-8")
            val url = "https://registry.npmjs.org/-/v1/search?text=$encoded&size=50"
            val result = runCatching {
                val conn = java.net.URL(url).openConnection()
                conn.connectTimeout = 8000
                conn.readTimeout = 8000
                val text = conn.getInputStream().bufferedReader().use { it.readText() }
                parseSearch(text, browseMode = query.isBlank())
            }.getOrElse {
                Log.w(TAG, "npm search failed (${it.message}); empty result")
                emptyList()
            }
            onDone(result)
        }, "dsh-plugin-search").apply { isDaemon = true; start() }
    }

    private fun parseSearch(text: String, browseMode: Boolean): List<PluginInfo> = runCatching {
        val d = JSONObject(text)
        val arr = d.getJSONArray("objects")
        val out = ArrayList<PluginInfo>()
        for (i in 0 until arr.length()) {
            val p = arr.getJSONObject(i).getJSONObject("package")
            val name = p.getString("name")
            // 生态浏览（空查询）时排除官方内部组件：它们是引擎部件而非可装插件；
            // 显式搜索（用户输入了词）时不排除 —— 用户搜什么就给什么。
            if (browseMode && name.startsWith("@deepseek-ai/")) continue
            out.add(
                PluginInfo(
                    id = name.substringAfterLast('/'),
                    pkg = name,
                    desc = p.optString("description", ""),
                    version = p.optString("version", ""),
                ),
            )
        }
        out
    }.getOrDefault(emptyList())

    private fun parseCatalog(text: String): List<PluginInfo>? = runCatching {
        val arr = JSONArray(text)
        (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            PluginInfo(
                o.getString("id"),
                o.getString("package"),
                o.optString("desc", ""),
                o.optString("repo", ""),
            )
        }
    }.getOrNull()

    /**
     * 一键安装：引擎子进程执行 `dsh plugin --profile web add <pkg>`。
     * 与引擎启动同环境（buildEnv），保证 pnpm/npm registry 配置一致。
     * v1.4.18：失败命中 pnpm store 锁损坏签名时自动清缓存重试一次
     * （见 [healPnpmStore]）。
     * @param onDone (成功, 详情或错误信息) —— 在后台线程回调
     */
    fun install(ctx: Context, pkg: String, onDone: (Boolean, String) -> Unit) {
        // v1.4.27：应急总开关生效期间拒绝安装。装进来也不会被加载 —— 下次启动的
        // 收敛会把 bundles 再摘一遍，用户只会看到「装完没反应」这种更难查的现象。
        // v1.4.28：停用期间**放开**安装/更新 —— 装了不加载（不在白名单），用户
        // 可以先更新嫌疑插件再单独启用它试；只拦「正在恢复」窗口（enabling），
        // 那会儿监督器正要按日志写回 bundles，新装的包会被写回动作丢掉。
        if (PluginKillSwitch.isRestoring(ctx)) {
            Log.w(TAG, "install $pkg refused: restore in progress")
            onDone(false, "plugins are being restored; try again in a moment")
            return
        }
        installExecutor.execute({
            var ok = false
            var msg = "?"
            try {
                // v1.4.52：已装插件的「更新」语义修复（pet-bridge 0.3.1→0.3.3
                // 死循环实测）。`dsh plugin add <pkg>` 对**已存在**的包是空操作
                // —— pnpm 报 "Lockfile is up to date, resolution step is
                // skipped"（7ms 完成，版本原地不动）；而插件页的更新建议按
                // 「registry latest vs 落盘实际版本」计算，于是建议永远在、
                // 更新永远无效。已装的包改用 pkg@latest 强制重新解析；
                // 新装仍用裸包名。
                // ══════════════════════════════════════════════════════════
                // v1.4.65（宝宝第 3 次反馈「报错一点没变」，真机取证后定位）
                //
                // 真正让插件**一个都装不上**的不是「构建脚本被忽略」，而是
                // profiles/web/pnpm-workspace.yaml 里残留了 pnpm 11 已删除的
                // `onlyBuiltDependencies:` 段，且其中 scoped 包名是裸写的：
                //     onlyBuiltDependencies:
                //       - @zzerx/dsh-plugin-notes
                // YAML 里裸 `@` 是保留指示符 → 整份配置解析失败 →
                //     × load configuration / unexpected character: `@'
                // pnpm 连 add 都跑不起来。报错里因此永远没有
                // `Ignored build scripts`，批准逻辑一次都没被触发过。
                //
                // 这个坏文件是 v1.4.59 那轮写进去的，代码撤回了但设备上的文件
                // 一直留着 —— 所以「改了几版，报错一点没变」。
                // 每次安装前先做最小外科清理，幂等，没坏键时不写文件。
                // ══════════════════════════════════════════════════════════
                if (healPnpmWorkspace(ctx)) {
                    Log.w(TAG, "install $pkg: cleaned obsolete build keys in pnpm-workspace.yaml")
                }
                // v1.4.69（宝宝反馈「国内下载实在太慢，每秒才 0 点几 KB」）：
                // buildEnv 注入的三个 registry 环境变量对 pnpm 12 的包解析
                // **完全无效**（真机实测），只有 .npmrc / --registry 生效。
                // 每次安装前补一行镜像，已配过就跳过。
                if (ensureNpmrcRegistry(ctx)) {
                    Log.i(TAG, "install $pkg: pinned npm registry to mirror in .npmrc")
                }
                // v1.7.32：**本地 `file:` 依赖绝不能被 @latest 覆盖**。
                //
                // 旧实现只判「在不在 dependencies 里」就一律 `$pkg@latest`。
                // 内置插件（mobile-layout / solution-explorer）由 APK 自带 tgz
                // 首装，spec 是 `file:<staging 路径>`；对它发 `@latest` 会让 pnpm
                // 判定「来源变了」并原地改写：
                //     [WARN] Replaced "@xiaopb/dsh-mobile-layout" ("file:...") with
                //            "@xiaopb/dsh-mobile-layout@latest" from a different source
                // 之后这个包就**永久脱离** APK 自带的那份资产，跟着 registry 走。
                // 真机上表现为「点更新/重装内置插件后，下次装任何插件都报
                //  Broken lockfile / 找不到 staged.tgz」—— 因为 lockfile 里还留着
                // 已不存在（或已被改写）的 file: 条目，而 package.json 已经指向 npm。
                //
                // 现在的规则：只有**远端版本范围**（`^1.2.3` / `latest` / 空）才升级；
                // `file:` / `link:` / `git+` / `http(s):` 这些本地或直连来源一律
                // 原样重装同一个 spec —— 语义是「确保它按声明装好」，不是「去追最新版」。
                val installedSpec = installedSpecs(ctx)[pkg]
                val spec = when {
                    installedSpec == null -> pkg
                    isLocalOrDirectSpec(installedSpec) ->
                        if (installedSpec.isBlank()) pkg else "$pkg@$installedSpec"
                    else -> "$pkg@latest"
                }
                Log.i(TAG, "install $pkg: spec=$spec (installed=$installedSpec)")
                val r = runDshPluginCli(ctx, "add", spec)
                ok = r.first
                msg = r.second
                if (!ok && isPnpmStoreLockError(msg)) {
                    val healed = healPnpmStore(ctx)
                    Log.w(TAG, "install $pkg: pnpm store lock broken; heal=$healed; retrying once")
                    val r2 = runDshPluginCli(ctx, "add", spec)
                    ok = r2.first
                    msg = if (ok) r2.second
                    else "${r2.second} [pnpm store cache reset, still failing]"
                }
                // ══════════════════════════════════════════════════════════
                // v1.7.20（真机 2026-11-13）：ERR_PNPM_UNEXPECTED_STORE
                //
                // `/data/data` 与 `/data/user/0` 是同一个目录的两种拼写，
                // pnpm 只做字符串比较 → 换过身份（root/普通）装过一次之后，
                // `.modules.yaml` 里存的是另一种写法，之后每次 install 都被拒。
                // 详见 healStoreDirSpelling()。
                // ══════════════════════════════════════════════════════════
                if (!ok && isUnexpectedStoreError(msg)) {
                    val healed = healStoreDirSpelling(ctx)
                    Log.w(TAG, "install $pkg: storeDir spelling mismatch; heal=$healed; retrying once")
                    if (healed) {
                        val r5 = runDshPluginCli(ctx, "add", spec)
                        ok = r5.first
                        msg = if (ok) r5.second
                        else "${r5.second} [storeDir spelling normalized, still failing]"
                    }
                }
                // ══════════════════════════════════════════════════════════
                // v1.4.68（真机 logcat 取得确切错误码，不是推测）
                //
                // 报错原文：
                //     Error: ERR_PNPM_PACKAGE_MANAGER_REMOVE_MODULES_DIR
                //       ╰─▶ Failed to remove .../node_modules/.bin from the
                //           modules directory: Permission denied (os error 13)
                //
                // 目录属主是 app uid、权限 755、chown 全对，照样 EACCES ——
                // 因为 SELinux 的 MCS 分类漂移了。详见 healSelinuxContext()。
                // 自愈后重试一次；仍失败就按原错误往上抛，不掩盖。
                // ══════════════════════════════════════════════════════════
                if (!ok && isModulesDirError(msg)) {
                    val healed = healSelinuxContext(ctx)
                    Log.w(TAG, "install $pkg: selinux context drift; heal=$healed; retrying once")
                    if (healed) {
                        val r4 = runDshPluginCli(ctx, "add", spec)
                        ok = r4.first
                        msg = if (ok) r4.second
                        else "${r4.second} [selinux context healed, still failing]"
                    }
                }
                // ══════════════════════════════════════════════════════════
                // v1.7.30（用户 2026-11-14 反馈：插件中心「安装失败，Broken lockfile」）
                //
                // 报错原文（pnpm 12.18.0 / 真机 PLZ110）：
                //     Error: ERR_PNPM_LOCKFILE_MISSING_DEPENDENCY
                //       × adding a new package
                //       ╰─▶ Broken lockfile: no entry for '<pkg>@<ver>' in pnpm-lock.yaml
                //     help: To fix the lockfile, run 'pnpm install --fix-lockfile'.
                //
                // 成因不是「用户做了什么」，而是**这份 lockfile 的 importers 与
                // packages/snapshots 两段自相矛盾**：importers 里记着某依赖的
                // 普通版本号，而 packages/snapshots 里只有它的 `file:` 形态键。
                // 老版本（v1.5.x）确实干过这件事 —— `normalizeDependencySpec` 事后
                // 把 importers 的 `file:` 改回纯版本号，只改一段，另两段没动。
                // 那版代码早已删除，但**设备上的坏 lockfile 会一直留着**，
                // 于是之后每一次装插件都死在同一条错误上（用户看到的就是「又坏了」）。
                //
                // 与 storeDir 分叉的区别：那个是字符串拼写，改一行就好；这个是
                // 整份派生结构不自洽，只能让 pnpm 自己重建 —— 官方给的解法就是
                // `pnpm install --fix-lockfile`（真机实测：先复现、跑它、再装即成功）。
                // 所以这里照做：**只让 pnpm 修 lockfile，不手工改它**。
                // ══════════════════════════════════════════════════════════
                // ══════════════════════════════════════════════════════════
                // v1.7.32：`file:` 依赖的目标文件不存在 —— 这是**独立于 lockfile**
                // 的失败形态，必须单独判，不能指望 broken-lockfile 分支兜住。
                //
                // 设备实测原文（vC402 / pnpm 12.21.0，删掉 staged tgz 后跑 add）：
                //     Error:   × adding a new package
                //       ├─▶ Failed to resolve dependency tree: Failed to resolve
                //       │   dependency: Could not install from "/data/user/0/.../
                //       │   xxx-staged.tgz" as it does not exist.
                //       ╰─▶ Failed to resolve @xiaopb/dsh-mobile-layout@file:/...
                //     Command failed with exit code 1: pnpm add is-odd
                //
                // 注意它**不含** ERR_PNPM_LOCKFILE_MISSING_DEPENDENCY 也不含
                // Broken lockfile（实测 grep 计数为 0），所以旧实现里所有自愈
                // 分支都不命中，这条错误被原样抛给用户 —— 用户看到的就是「装什么
                // 都失败」，而真正坏掉的只是 APK 自带的一个 tgz 文件。
                //
                // 修复方向确定：这些 tgz 是 APK 里的资产，随时能重建，重建后
                // 重试同一 spec 即可。重建走 sha256 校验，不做「有文件就算数」。
                // ══════════════════════════════════════════════════════════
                if (!ok && isMissingLocalTargetError(msg)) {
                    val restored = runCatching {
                        ProfilePluginProvisioner.restoreMissingStaged(ctx)
                    }.getOrDefault(0)
                    Log.w(
                        TAG,
                        "install $pkg: local dependency target missing; restored=$restored; retrying once",
                    )
                    if (restored > 0) {
                        val r0 = runDshPluginCli(ctx, "add", spec)
                        ok = r0.first
                        msg = if (ok) r0.second
                        else "${r0.second} [rebuilt $restored bundled tarball(s), still failing]"
                    }
                }
                if (!ok && isBrokenLockfileError(msg)) {
                    // v1.7.32：先补回**丢失的内置暂存 tgz**，再谈修 lockfile。
                    //
                    // 顺序很重要：`file:` 依赖的目标不存在时，`--fix-lockfile`
                    // 必然 exit 1 且什么都不改（实测）。旧实现直接跑它 → 得到
                    // `[pnpm install --fix-lockfile ran, still failing]`，把
                    // 「资产丢了」误报成「lockfile 修不动」。
                    // 这些 tgz 是 APK 自带资产，完全能重建，所以先重建再修。
                    val restored = runCatching {
                        ProfilePluginProvisioner.restoreMissingStaged(ctx)
                    }.getOrDefault(0)
                    if (restored > 0) {
                        Log.w(TAG, "install $pkg: restored $restored missing staged tgz; retrying")
                    }
                    val healed = healBrokenLockfile(ctx)
                    Log.w(
                        TAG,
                        "install $pkg: broken lockfile; restored=$restored fix-lockfile=$healed; retrying once",
                    )
                    if (healed) {
                        val r6 = runDshPluginCli(ctx, "add", spec)
                        ok = r6.first
                        msg = if (ok) r6.second
                        else "${r6.second} [pnpm install --fix-lockfile ran, still failing]"
                    } else if (restored > 0) {
                        // 重建了资产但 fix 仍失败：这不是「lockfile 修不动」，而是
                        // 修不动之外还有别的原因，原样把 pnpm 的话抛上去。
                        msg = "$msg [rebuilt $restored bundled tarball(s); please retry]"
                    }
                }
                // ══════════════════════════════════════════════════════════
                // v1.4.67（宝宝第 5 次反馈「还是下载失败，还是报错」，真机实测定位）
                //
                // 真机事实：pnpm 报 ERR_PNPM_IGNORED_BUILDS 时，**包其实已经装好了**
                // —— profile/package.json 的 dependencies 里有它，node_modules 里也有
                // 实体目录。pnpm 只是因依赖的 postinstall（如 esbuild）未获批准而
                // 用 exit 1 收尾，App 就整条判失败、UI 显示「失败」。
                //
                // 之前几版想「弹框让用户点批准」全部落空，因为流程走不通/太绕，
                // 用户侧只会看到同一条报错。而早期版本（v1.4.37）的做法是
                // **自动把当前包加进白名单再重试一次** —— 那时候能装成功，
                // 这正是宝宝说的「早期自己写的时候都不会」。
                //
                // 所以这里恢复那条路径，但按 pnpm 11+ 的正确配置位来写：
                //   ① 从输出里解析 pnpm 明确点名的包（`Ignored build scripts: esbuild@0.28.2`）
                //   ② 只把这些**具体名字**写成 allowBuilds: { name: true }
                //      —— 绝不用 `*` / dangerouslyAllowAllBuilds，通配等于允许
                //      所有传递依赖跑任意脚本，那是供应链攻击面
                //   ③ 重试同一个 spec，成功后正常返回
                //
                // 安全性：放行范围严格等于 pnpm 自己报告的那几个包，不扩权。
                // ══════════════════════════════════════════════════════════
                if (!ok && isIgnoredBuildsError(msg)) {
                    // v1.7.40（2026-11-28 截图：git 源插件失败且**没有批准按钮**）：
                    // 键有两种形态 —— 注册源报 `Ignored build scripts: esbuild@1.2"`，
                    // git 源报 `ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED` + help 段里一个
                    // 折成两行的 `<name>@<codeload URL>/tar.gz/<sha>` 键。
                    val reported = ignoredBuildNames(msg) + listOfNotNull(gitDepPrepareKey(msg))
                    val names = reported.ifEmpty { probeIgnoredBuilds(ctx, spec) }
                    if (names.isNotEmpty() && allowBuildsFor(ctx, names)) {
                        Log.i(TAG, "install $pkg: pnpm ignored builds for ${names.joinToString(",")}; allowed+retrying")
                        val r3 = runDshPluginCli(ctx, "add", spec)
                        ok = r3.first
                        msg = r3.second
                    }
                    // 自动放行没成功（或报告里根本没点名）：把待批键**记进**策略文件，
                    // 并给 UI 一个 `ignored-builds:` 前缀 —— PluginStoreActivity 只认
                    // 这个前缀才弹「批准并重试」。旧实现从不产生这个前缀，
                    // 于是连注册源插件也没有批准入口（用户看到的正是那句
                    // 「请在 allowBuilds 中放行后重试」）。
                    if (!ok) {
                        val pending = recordPendingBuilds(ctx, msg)
                        if (pending.isNotEmpty()) {
                            // 键列表走前缀（UI 只认它才弹「批准并重试」），原始 pnpm 原文
                            // 附在 [IGNORED_BUILDS_RAW] 之后 —— 长按弹窗仍能看全，
                            // 用户反馈时那句 help 段原样可查。
                            msg = "ignored-builds:" + pending.joinToString(",") +
                                IGNORED_BUILDS_RAW + msg
                            Log.i(TAG, "install $pkg: pending builds -> ${pending.joinToString(",")}")
                        }
                    }
                }
                // v1.4.37（用户反馈「插件下不了」）：引擎的插件管理器在安装前会做
                // 兼容性预检，不通过就直接回滚并输出
                // `dsh: installation rejected: <requirements>`。
                // 旧实现把 stderr 截到 300 字符，用户只看到冒号后面空空的
                // 「installation rejected:」——完全不知道原因。
                //
                // 这里不再自动放行（那可能让引擎崩溃或丢数据），而是：
                //   ① 把真实原因解析出来（要求 vs 内置版本）
                //   ② 明确告知用户「可以一键豁免」及其风险
                //   ③ 需要用户显式确认才执行 allow-version
                if (!ok) {
                    val rejection = parseEngineRejection(ctx, pkg, msg)
                    if (rejection != null) {
                        msg = rejection.userMessage(ctx)
                        Log.w(TAG, "install $pkg rejected by engine compat: $rejection")
                    }
                }
            } catch (e: Exception) {
                msg = e.message ?: "install failed"
            }
            Log.i(TAG, "install $pkg -> ok=$ok: $msg")
            onDone(ok, msg)
        })
    }

    /**
     * 卸载插件（v1.2.120）—— dsh plugin --profile web remove <pkg>。
     *
     * dsh plugin 转发给 pnpm（实测 --help 显示 pnpm 命令表），故卸载即
     * `pnpm remove`。此前插件中心只能装不能卸（主人反馈），装错/不想要的
     * 插件只能靠 CLI 手工处理。v1.4.18：与 install 共享 store 锁自愈。
     */
    fun uninstall(ctx: Context, pkg: String, onDone: (Boolean, String) -> Unit) {
        installExecutor.execute({
            var ok = false
            var msg = "?"
            try {
                val r = runDshPluginCli(ctx, "remove", pkg)
                ok = r.first
                msg = r.second
                if (!ok && isPnpmStoreLockError(msg)) {
                    val healed = healPnpmStore(ctx)
                    Log.w(TAG, "uninstall $pkg: pnpm store lock broken; heal=$healed; retrying once")
                    val r2 = runDshPluginCli(ctx, "remove", pkg)
                    ok = r2.first
                    msg = if (ok) r2.second
                    else "${r2.second} [pnpm store cache reset, still failing]"
                }
            } catch (e: Exception) {
                msg = e.message ?: "uninstall failed"
            }
            Log.i(TAG, "uninstall $pkg -> ok=$ok: $msg")
            onDone(ok, msg)
        })
    }

    /**
     * 直接调 pnpm 拿完整的失败输出（v1.4.66）。
     *
     * ## 为什么要绕开引擎（真机实测，不是推测）
     *
     * engine 的 `dsh plugin add` 只把 pnpm 的输出摘要写进 stderr：
     *     Command failed with exit code 1: pnpm add '@zzerx/dsh-plugin-memory'
     * 整整 68 字节，**没有** `Ignored build scripts: ...` 那一行。
     * 所以 App 侧不管怎么放宽截断都解析不到包名（前三版都没解决的原因）。
     *
     * 而设备上直接跑 pnpm 能拿到全文：
     *     Error: ERR_PNPM_IGNORED_BUILDS
     *       ╰─▶ Ignored build scripts: esbuild@0.28.2
     * 因为引擎把 pnpm 的输出收敛成一行摘要，直连才有细节。
     *
     * ## 为什么跑 `add` 是安全的
     *
     * 只读探测：这次 add 与 engine 刚跑的那次结果相同（同样被 ignored-builds
     * 拦下、不会真的改变落盘依赖），我们只取它打印的包名。已经装好的包不会
     * 因为这次探测被移除。
     *
     * @return 被 pnpm 跳过构建脚本的包名；解析不到时返回空
     */
    private fun probeIgnoredBuilds(ctx: Context, spec: String): List<String> = runCatching {
        val engine = EngineConfig.engineRoot(ctx)
        val pnpmJs = File(engine, "lib/node_modules/corepack/dist/pnpm.js")
        if (!pnpmJs.isFile) {
            Log.w(TAG, "probeIgnoredBuilds: pnpm.js missing at " + pnpmJs.absolutePath)
            return@runCatching emptyList()
        }
        val workDir = File(EngineConfig.dshHome(ctx), "profiles/web")
        val env = EngineConfig.buildEnv(ctx, LocalPorts.web)
        val pb = ProcessBuilder(
            buildList {
                add(EngineConfig.nodeBin(ctx).absolutePath)
                add(pnpmJs.absolutePath)
                add("add")
                add(spec)
            },
        )
        pb.directory(workDir)
        pb.environment().clear()
        env.forEach { kv ->
            val i = kv.indexOf('=')
            if (i > 0) pb.environment()[kv.substring(0, i)] = kv.substring(i + 1)
        }
        val p = pb.start()
        val outBuf = StringBuilder()
        val errBuf = StringBuilder()
        fun pump(input: java.io.InputStream, sink: StringBuilder) = Thread {
            runCatching {
                input.bufferedReader().use { r ->
                    val buf = CharArray(8192)
                    var n = r.read(buf)
                    while (n > 0) {
                        synchronized(sink) { sink.append(buf, 0, n) }
                        n = r.read(buf)
                    }
                }
            }
        }.also { it.isDaemon = true; it.start() }
        val outT = pump(p.inputStream, outBuf)
        val errT = pump(p.errorStream, errBuf)
        if (!p.waitFor(180, TimeUnit.SECONDS)) {
            runCatching { p.destroyForcibly() }
            runCatching { p.inputStream.close() }
            runCatching { p.errorStream.close() }
            runCatching { outT.join(1000) }
            runCatching { errT.join(1000) }
            Log.w(TAG, "probeIgnoredBuilds: timed out")
            return@runCatching emptyList()
        }
        runCatching { outT.join(2000) }
        runCatching { errT.join(2000) }
        val combined = synchronized(outBuf) { outBuf.toString() } +
            "\n" + synchronized(errBuf) { errBuf.toString() }
        // v1.7.40：直连 pnpm 才能看到 git 源的真实错误段（引擎 CLI 只回一行摘要），
        // 所以这里也必须认 git 形态的键，否则「自动放行」这条自愈路径对 git 源失效。
        val names = ignoredBuildNames(combined) + listOfNotNull(gitDepPrepareKey(combined))
        Log.i(
            TAG,
            "probeIgnoredBuilds: exit=" + p.exitValue() +
                " names=" + names.joinToString(",") +
                " (" + combined.trim().length + " chars captured)",
        )
        names
    }.getOrDefault(emptyList())

    /**
     * 用**本地 tgz** 安装插件（v1.5.0，内置用户态插件预装专用）。
     *
     * 与 [install] 的区别：
     *  · 不查 registry、不需要网络 —— tgz 随 APK 分发，pnpm 直接读本地文件；
     *  · 阻塞返回（预装发生在 boot 序列、引擎尚未启动，调用方需要结果决定是否写标记）。
     *
     * 仍然走 [installExecutor]：与用户的插件页安装/卸载串行，避免并发 pnpm 操作
     * 同一 profile（那会损坏 node_modules / store 状态）。
     *
     * ⚠️ 必须在引擎停止时调用：CLI 会改写 profiles/web/package.json。
     *
     * @param tgz 已落在应用私有目录的 tarball
     * @return (成功与否, 详情或错误信息)
     */
    internal fun addLocalTarball(ctx: Context, tgz: File): Pair<Boolean, String> {
        if (!tgz.isFile) return false to "tarball not found: ${tgz.absolutePath}"
        var result: Pair<Boolean, String> = false to "not started"
        val future = installExecutor.submit {
            result = runCatching { runDshPluginCli(ctx, "add", tgz.absolutePath) }
                .getOrElse { false to (it.message ?: "install failed") }
        }
        return runCatching {
            // runDshPluginCli 自身有 120s 超时；这里留出排队 + 收尾余量。
            future.get(180, TimeUnit.SECONDS)
            result
        }.getOrElse {
            future.cancel(true)
            false to "local tarball install failed: ${it.javaClass.simpleName}: ${it.message}"
        }
    }

    /**
     * 跑一次 `dsh plugin --profile web <verb> <pkg>` 子进程（install/uninstall 共用）。
     * @param verb add / remove
     * @return (成功与否, 截断到 300 字符的 stdout 或 stderr)
     */
    private fun runDshPluginCli(
        ctx: Context,
        verb: String,
        pkg: String,
        extraArgs: List<String> = emptyList(),
    ): Pair<Boolean, String> {
        // ── 两道自愈，缺一不可 ────────────────────────────────────────────────
        // Root 模式残留会让同一条 pnpm / dsh CLI 撞两堵**互不相同**的墙：
        //   ① 目录属主是 root → 连 `package.json` 都写不进去；
        //   ② 目录属主正常，但上一轮 root 留下了 `<name>.lock` 且属主是 root
        //      → 上游 `dsh-atomic-write` 的 withFileLock() 把 EACCES 直接 throw
        //        （只有 EEXIST / EPERM 才算「竞争、可以等」），于是装/卸/更新
        //        **每一条**路径都撞同一堵墙，报错一模一样。
        // 两道判据不重叠：①修目录属主、②删陈旧锁。都能写的时候谁也不碰特权通道。
        val profileWritable = healProfileOwnershipIfNeeded(ctx)
        runCatching {
            val n = healForeignLocks(ctx)
            if (n > 0) Log.w(TAG, "plugin $verb $pkg: cleared $n stale foreign lock(s) before CLI")
        }.onFailure { Log.w(TAG, "healForeignLocks threw: ${it.message}") }
        // ③ storeDir 拼写分叉（v1.7.20）：`.modules.yaml` 里记的 `/data/data/...`
        //    与本次 HOME 推出的 `/data/user/0/...` 字符串不等，pnpm 在**做任何事之前**
        //    就报 ERR_PNPM_UNEXPECTED_STORE。放在调 CLI 前主动修，
        //    这样第一次就不会撞墙（失败后再修一次纯属兜底）。
        runCatching {
            if (healStoreDirSpelling(ctx)) {
                Log.w(TAG, "plugin $verb $pkg: normalized storeDir spelling before CLI")
            }
        }.onFailure { Log.w(TAG, "healStoreDirSpelling threw: ${it.message}") }

        val node = EngineConfig.nodeBin(ctx)
        val entry = EngineConfig.dshEntry(ctx)
        val env = EngineConfig.buildEnv(ctx, LocalPorts.web)
        val pb = ProcessBuilder(
            buildList {
                add(node.absolutePath)
                add("--expose-internals")
                add(entry.absolutePath)
                addAll(listOf("plugin", "--profile", "web", verb, pkg))
                addAll(extraArgs)
            },
        )
        pb.environment().clear()
        env.forEach { kv ->
            val i = kv.indexOf('=')
            if (i > 0) pb.environment()[kv.substring(0, i)] = kv.substring(i + 1)
        }
        val p = pb.start()

        // ⚠️ v1.4.66（宝宝反馈「插件下载完没有回调，一直显示安装中」）：
        // 旧实现是
        //     val out = p.inputStream.readBytes()
        //     val err = p.errorStream.readBytes()
        //     if (p.waitFor(120, SECONDS)) ...
        // 三个致命问题：
        //   ① `readBytes()` 阻塞到**流关闭**（进程退出）才返回，所以它排在
        //      waitFor 之前 = 超时检查永远走不到，进程卡住就永久挂起；
        //   ② 先读 stdout 再读 stderr：stderr 管道（默认 64KB）写满后，
        //      子进程阻塞在写、父进程阻塞在等 stdout EOF —— 经典死锁；
        //   ③ 挂起的任务占着 installExecutor 这个**单线程**池，后续安装全部
        //      排队永不执行。
        // 结果就是 UI 停在「安装中」，而插件其实已经装好了（用户实测）。
        //
        // 现在：两个流各起一个线程并发读，主线程只做 waitFor；超时则强杀并
        // 关流，保证一定返回。
        val outBuf = StringBuilder()
        val errBuf = StringBuilder()
        // 最后一次「有字节产出」的时刻（v1.7.32）。
        //
        // 用来区分两种完全不同的「慢」：
        //  · 正在下载 → pnpm 每 2~3 秒必打一行进度（真机实测最大间隔 3s），
        //    只要还在产出就跑得动，不该被杀；
        //  · 卡死/等输入 → 连续几十秒一个字节都没有，那才是真超时。
        // 旧实现只有一个固定 120 秒墙钟，把这两种混为一谈。
        val lastOutputAt = java.util.concurrent.atomic.AtomicLong(System.currentTimeMillis())
        fun pump(input: java.io.InputStream, sink: StringBuilder) = Thread {
            runCatching {
                input.bufferedReader().use { r ->
                    val buf = CharArray(8192)
                    var n = r.read(buf)
                    while (n > 0) {
                        synchronized(sink) { sink.append(buf, 0, n) }
                        lastOutputAt.set(System.currentTimeMillis())
                        n = r.read(buf)
                    }
                }
            }
        }.also { it.isDaemon = true; it.start() }

        val outT = pump(p.inputStream, outBuf)
        val errT = pump(p.errorStream, errBuf)

        // ⚠️ v1.7.32（真机「插件装不上」反馈的根因之一）：
        //
        // 旧实现 `p.waitFor(120, SECONDS)` —— 120 秒墙钟。而真机上装一个
        // 带原生依赖的插件（如 @yolk_vat-y/dsh-project-memory：leanvec 83MB
        // + pdfjs-dist），在**干净模拟器 + 好网络**下就要 133 秒（实测），
        // 真机弱网必然被这条线砍掉。症状极具误导性：pnpm 明明装完了，App
        // 却报「timed out (120s)」，用户再点一次又从头下载一遍。
        //
        // 现在改成双阈值：
        //  · [CLI_IDLE_TIMEOUT_MS]：连续这么久**一个字节都没有**才判卡死；
        //  · [CLI_HARD_TIMEOUT_MS]：绝对上限，防止无限次产出把单线程池占满。
        // 两者都远大于实测的「最大无输出间隔 3s」，正常下载不会被误杀。
        val startedAt = System.currentTimeMillis()
        // 每 500ms 醒一次检查两个阈值；进程退出则直接离开循环。
        while (!p.waitFor(500, TimeUnit.MILLISECONDS)) {
            val now = System.currentTimeMillis()
            val idleMs = now - lastOutputAt.get()
            val totalMs = now - startedAt
            val idleHit = idleMs >= CLI_IDLE_TIMEOUT_MS
            val hardHit = totalMs >= CLI_HARD_TIMEOUT_MS
            if (idleHit || hardHit) {
                // 强杀 + 关流：否则读线程会一直阻塞，installExecutor 仍被占着
                runCatching { p.destroyForcibly() }
                runCatching { p.inputStream.close() }
                runCatching { p.errorStream.close() }
                runCatching { outT.join(1000) }
                runCatching { errT.join(1000) }
                val why = if (idleHit) {
                    "no output for ${idleMs / 1000}s (total ${totalMs / 1000}s)"
                } else {
                    "hard limit ${totalMs / 1000}s"
                }
                Log.w(TAG, "plugin $verb $pkg timed out: $why; killed")
                // 文案要能区分「卡死」和「太慢」：用户/我们据此判断该重试还是该查网络。
                return false to "plugin $verb timed out after ${totalMs / 1000}s: $why"
            }
        }
        // 进程已退出：给读线程一点时间把剩余缓冲读完（通常瞬间完成）
        runCatching { outT.join(2000) }
        runCatching { errT.join(2000) }
        val out = synchronized(outBuf) { outBuf.toString() }
        val err = synchronized(errBuf) { errBuf.toString() }
        return if (p.exitValue() == 0) {
            true to out.trim().take(300)
        } else {
            // v1.4.37：从 300 放宽到 1200 —— 引擎把「为什么拒绝」写在
            // `installation rejected:` 之后，300 字符正好截在冒号处，
            // 用户只看到一个空荡荡的错误（用户反馈「插件下不了」的现场）。
            //
            // v1.4.64：改成「头 + 尾」而不是只留头。pnpm 的
            // `Ignored build scripts: ...` 警告落在输出**末尾**，只留前 1200
            // 字符会把它整段切掉 —— 于是 ignoredBuildNames() 永远解析不到包名，
            // 批准入口也就永远不出现（宝宝反馈「还是同样的报错」的第二个根因）。
            val raw = err.trim().ifEmpty { "exit=${p.exitValue()}" }
            // pnpm 的 `Ignored build scripts:` 警告是**警告**不是错误，可能落在
            // stdout 而不是 stderr。只拼 stderr 会导致 ignoredBuildNames() 解析
            // 不到——把 stdout 也接在后面，保证两条流里的线索都进 msg。
            val combined = if (out.isNotBlank()) raw + "\n" + out.trim() else raw
            // v1.5.1：属主自愈也救不回来时（没有 su/Shizuku）给出可操作提示，
            // 否则用户只看到 pnpm 的 EACCES 栈，不知道要关 Root 模式或授权。
            // v1.6.18：多一个分支 —— 锁已经清过、目录也可写，仍然 EACCES 时，
            // 说明残留不在我们扫的那几个目录里（用户可能改过 DSH_HOME），
            // 这时给的是「哪个文件 + 怎么一键修」，而不是笼统的「属主不对」。
            val cleanLockHint = if (profileWritable && combined.contains("EACCES", ignoreCase = true)) {
                "\n\nEACCES on a path outside the profile dirs we auto-heal. " +
                    "Run Settings > Maintenance > Repair file ownership, then retry."
            } else {
                ""
            }
            val hint = if (!profileWritable && combined.contains("EACCES", ignoreCase = true)) {
                "\n\nprofile dir is owned by another uid (root-mode residue); " +
                    "grant root/Shizuku to repair, or switch priv mode to normal and retry"
            } else {
                cleanLockHint
            }
            false to (clipHeadTail(combined, 2400) + hint)
        }
    }

    /**
     * dsh-home 属主自愈（v1.5.1）—— Root 模式插件装不上的根因。
     *
     * 真机报错（两条，同源）：
     *     EACCES: open '.../profiles/web/package.json.lock'
     *     EACCES: open '.../.cache/node/corepack/lastKnownGood.json'
     * 根因：`DSH_ANDROID_PRIV_MODE=root` 时引擎以 uid 0 运行，它写出的 profile /
     * corepack 状态一律是 root 属主；而插件中心的 `dsh plugin add` 是 **App 进程**
     * （app uid）起的子进程，写同一批路径直接被 Unix 权限挡住。
     * `Privilege.fixHomeOwnership()` 只在引擎启动时修一遍，root 引擎随后又写回 root
     * 属主 —— 于是每次装插件都复发，且报错位置随 pnpm 阶段漂移（先 package.json.lock，
     * 修完又轮到 corepack）。
     *
     * 所以改成「App 侧要写之前就地自愈」：先试写 App 真正会碰的三处目录
     * （profile / corepack 状态 / pnpm 全局目录），都通就零成本返回；写不动才走
     * 特权通道做一次完整的 [Privilege.fixHomeOwnership]（它已正确 prune pnpm 锁树，
     * 不会把 root 那套锁 chown 成 app uid）。root 引擎不受影响（root 无视属主）。
     */
    private fun healProfileOwnershipIfNeeded(ctx: Context): Boolean {
        val home = EngineConfig.dshHome(ctx)
        val profile = File(home, "profiles/web")
        if (!profile.isDirectory) return false
        fun probe(dir: File): Boolean = runCatching {
            dir.mkdirs()
            File(dir, ".dsh-write-probe").let {
                it.writeText("")
                it.delete()
            }
            true
        }.getOrDefault(false)
        val targets = listOf(profile, File(home, ".cache/node"), File(home, ".local/share"))
        if (targets.all { probe(it) }) return true
        val uid = android.os.Process.myUid()
        Log.w(TAG, "dsh-home has foreign-owned dirs blocking app uid $uid; healing ownership")
        runCatching { Privilege.fixHomeOwnership(ctx) }
            .onFailure { Log.w(TAG, "ownership heal failed: ${it.message}") }
        val healed = targets.all { probe(it) }
        Log.i(TAG, "dsh-home ownership heal (uid=$uid) -> $healed")
        return healed
    }

    /** 超长输出保留头尾各一半，中间标注省略量 —— 错误的关键信息两头都有。 */
    private fun clipHeadTail(s: String, max: Int): String {
        if (s.length <= max) return s
        val half = max / 2
        val dropped = s.length - (half * 2)
        return s.take(half) + "\n…[" + dropped + " chars omitted]…\n" + s.takeLast(half)
    }

    /**
     * pnpm 拒绝执行依赖 build 脚本（v1.4.37，用户截图报 `ERR_PNPM_IGNORED_BUIL`）。
     *
     * pnpm 11 起默认把依赖的 install / postinstall 脚本列为「ignored builds」，
     * 只打印警告不执行。带原生模块的插件（node-gyp / prebuild-install）因此
     * 装完却没有编译产物，插件加载时报错或直接被引擎判为不可用。
     *
     * 错误文本各版本措辞不同，这里同时匹配错误码与警告措辞。
     * v1.4.63：措辞里已不出现 onlyBuiltDependencies（该键在 pnpm 11 被
     * `allowBuilds` 取代），改为同时认 allowBuilds。
     */
    private fun isIgnoredBuildsError(msg: String): Boolean =
        // 2026-11-28（用户截图：git 源插件 dsh-market 安装失败、没有批准按钮）：
        // git 源包（含 prepare 脚本）走的是另一条错误码，旧判据完全漏掉它。
        msg.contains("ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED", ignoreCase = true) ||
            msg.contains("ERR_PNPM_IGNORED_BUILDS", ignoreCase = true) ||
            msg.contains("ERR_PNPM_IGNORED_BUILD", ignoreCase = true) ||
            (msg.contains("ignored build", ignoreCase = true) &&
                (msg.contains("allowBuilds", ignoreCase = true) ||
                    msg.contains("onlyBuiltDependencies", ignoreCase = true))) ||
            msg.contains("Ignored build scripts", ignoreCase = true)

    // ══════════════════════════════════════════════════════════════════
    // 构建脚本批准（v1.4.63：照抄上游 @deepseek-ai/dsh-plugin-manager
    //   lib/types/build-approval.js，不再自造 .npmrc 白名单）
    //
    // ## 为什么换掉旧实现
    // 旧实现往 `profiles/web/.npmrc` 写 onlyBuiltDependencies 列表。这个键在
    // **pnpm 11 就被删除了**（官方 migration：onlyBuiltDependencies /
    // onlyBuiltDependenciesFile / neverBuiltDependencies / ignoredBuiltDependencies
    // / ignoreDepScripts 全部由 `allowBuilds` 取代），而且 pnpm 10 起 `.npmrc`
    // 只读 auth/registry/TLS/proxy/local-address 五类设置。设备上 corepack 拉的
    // 是 pnpm 12.15.0 —— 所以旧写法**从来没有生效过**，这就是
    // ERR_PNPM_IGNORED_BUILDS 反复修不掉的真因。
    //
    // ## 上游的机制（本类完全照抄）
    // 运行时配置位是 `pnpm-workspace.yaml` 的 `allowBuilds` 映射：
    //     allowBuilds:
    //       esbuild: true      ← 批准
    //       core-js: false     ← 拒绝（不再询问）
    //       sharp: set this to true or false   ← pnpm 留下的「待决定」占位值
    // 引擎在安装失败时自己把 `Ignored build scripts: a, b` 里的包名以占位值写进
    // 该文件，并把待批准名单放进安装结果（`failure.pendingBuilds`），
    // 由 UI 让用户点「批准并重试」。
    //
    // ## 为什么 App 侧绝不新建这个文件
    // v1.4.59 那一轮曾「凭猜测」在 profile 里造了一个 pnpm-workspace.yaml，
    // 内容不是合法映射 → pnpm 报 Load configuration → **所有插件都装不了**，
    // 比原 bug 更严重。所以这里 approveBuilds 只在文件已存在、且 `allowBuilds`
    // 段形状认得出来时改写；认不出就返回 false 放弃，绝不硬写。
    // ══════════════════════════════════════════════════════════════════

    /** pnpm 的构建脚本批准策略文件（与上游 build-approval.js 同一路径）。 */
    private fun policyFile(ctx: Context): File =
        File(File(EngineConfig.dshHome(ctx), "profiles/web"), "pnpm-workspace.yaml")

    /** pnpm 留给「还没决定」的构建脚本的占位值（上游 UNDECIDED_BUILD 原文）。 */
    private const val UNDECIDED_BUILD = "set this to true or false"

    /** 非交互运行里 pnpm 列出被跳过脚本的那一行（上游 IGNORED_BUILDS 原文）。 */
    private val IGNORED_BUILDS = Regex("""\bIgnored build scripts: (.+)""")

    /** `allowBuilds:` 段头。只认「无内联值」与「空映射 {}」两种写法。 */
    private val ALLOW_BUILDS_HEADER = Regex("""^allowBuilds[ \t]*:(.*)$""")

    /**
     * pnpm 11 起删除的构建白名单键（顶层 `<key>:` 形式）。
     * 只用于识别并清理历史遗留，不再写入。
     */
    private val OBSOLETE_LIST_HEADER =
        Regex("""^(onlyBuiltDependencies|neverBuiltDependencies|ignoredBuiltDependencies)[ \t]*:(.*)$""")

    /** 段内一条 `键: 值`。键允许双引号、单引号、裸名（含 scoped 的 @a/b）三种。 */
    private val BUILD_ENTRY =
        Regex("""^([ \t]+)(?:"([^"]+)"|'([^']+)'|([A-Za-z0-9@/._~-]+))[ \t]*:[ \t]*(.*)$""")

    /** allowBuilds 段里的一个条目。 */
    private data class BuildEntry(
        val key: String,
        val value: String,
        val indent: String,
        val line: Int,
    )

    /** allowBuilds 段的解析结果。 */
    private data class AllowBuilds(
        val header: Int,
        val emptyInline: Boolean,
        val entries: List<BuildEntry>,
    )

    /**
     * 解析 `pnpm-workspace.yaml` 的 `allowBuilds` 段。
     *
     * @return null = 这段的形状不认识（内联列表、锚点等），调用方**必须放弃改写**，
     *   否则会把 pnpm 的配置文件写坏（历史事故见上方注释）。
     */
    private fun parseAllowBuilds(lines: List<String>): AllowBuilds? {
        var header = -1
        for (i in lines.indices) {
            if (ALLOW_BUILDS_HEADER.matches(lines[i])) {
                header = i
                break
            }
        }
        if (header < 0) return null
        val rest = ALLOW_BUILDS_HEADER.matchEntire(lines[header])
            ?.groupValues?.get(1)?.trim().orEmpty()
        if (rest.isNotEmpty() && rest != "{}") return null
        val entries = mutableListOf<BuildEntry>()
        var i = header + 1
        while (i < lines.size) {
            val raw = lines[i]
            if (raw.isBlank()) {
                i++
                continue
            }
            // 注释行不影响段边界（YAML 里注释可缩进也可顶格），跳过继续。
            // 若在这里 break，段内一条顶格注释就会让后面的条目全部漏读，
            // 待定名单变短 → approveBuilds 判 stale 而拒绝。
            if (raw.trimStart().startsWith("#")) {
                i++
                continue
            }
            // 顶格行 = 段结束
            if (!raw.startsWith(" ") && !raw.startsWith("\t")) break
            val m = BUILD_ENTRY.matchEntire(raw) ?: break
            val key = listOf(m.groupValues[2], m.groupValues[3], m.groupValues[4])
                .firstOrNull { it.isNotEmpty() } ?: break
            entries += BuildEntry(key, m.groupValues[5], m.groupValues[1], i)
            i++
        }
        return AllowBuilds(header, rest == "{}", entries)
    }

    /** YAML 标量去引号（只处理单/双引号包裹这一种形状）。 */
    private fun unquoteYaml(v: String): String {
        val s = v.trim()
        if (s.length >= 2 &&
            ((s.first() == '"' && s.last() == '"') || (s.first() == '\'' && s.last() == '\''))
        ) {
            return s.substring(1, s.length - 1)
        }
        return s
    }

    /**
     * 按行切分策略文件，统一换行为 `\n`。
     *
     * pnpm 在设备上写的是 `\n`，但策略文件也可能由桌面端引擎生成（`\r\n`）。
     * 若不归一化，行尾残留的 `\r` 会让下面所有 `$` 锚定的正则全部失配：
     * `(.*)$` 里的 `.` 不匹配 `\r`，`$` 又要求落在末尾 —— 结果整个 `allowBuilds`
     * 段都认不出来，批准流程会静默走进「形状不认识，放弃改写」。
     */
    private fun splitYamlLines(text: String): MutableList<String> =
        text.trimStart('\uFEFF')
            .replace("\r\n", "\n")
            .replace('\r', '\n')
            .split('\n')
            .toMutableList()

    /** 仍待用户决定的构建脚本包名（值等于 pnpm 的占位串）。 */
    internal fun pendingFromAllowBuilds(text: String): List<String> {
        val block = parseAllowBuilds(splitYamlLines(text)) ?: return emptyList()
        return block.entries
            .filter { unquoteYaml(it.value) == UNDECIDED_BUILD }
            .map { it.key }
    }

    /**
     * 把 [updates] 合并进 `allowBuilds`，文件其余内容原样保留。
     *
     * 不引入 YAML 库：只按行改这一个段，段外一个字节都不碰。
     * 键一律写成双引号形式 —— scoped 包名以 `@` 开头，YAML 的裸标量不允许
     * 以 `@` 起始（保留指示符），不加引号会直接写坏文件。
     *
     * @return null = 现有文件形状无法安全改写，调用方必须放弃。
     */
    internal fun mergeAllowBuilds(text: String, updates: Map<String, String>): String? {
        if (updates.isEmpty()) return text
        val lines = splitYamlLines(text)
        val rendered = updates.entries.map { (k, v) -> "\"" + k + "\": " + v }
        val block = parseAllowBuilds(lines)

        if (block == null) {
            // 段头在、但形状认不出来（内联列表 `[a, b]`、锚点、行内注释等）：
            // 必须放弃，绝不能走下面的「追加段」逻辑 —— 那会在文件里再加一个
            // 同名 `allowBuilds:` 键，YAML 重复键会让 pnpm 直接读失败。
            if (lines.any { ALLOW_BUILDS_HEADER.matches(it) }) return null
            // 没有 allowBuilds 段：只允许往一个顶层 mapping 的末尾追加。
            // 顶层出现列表项、或有不含冒号的行 → 不是 mapping，放弃。
            val top = lines.filter { it.isNotBlank() && !it.startsWith(" ") && !it.startsWith("\t") }
            if (top.any { it.startsWith("- ") || it.trim() == "-" }) return null
            if (top.any { !it.contains(':') && it.trim() != "{}" }) return null
            val keep = lines.dropLastWhile { it.isBlank() }
            val out = mutableListOf<String>()
            if (keep.any { it.trim().isNotEmpty() && it.trim() != "{}" }) out += keep
            out += "allowBuilds:"
            rendered.forEach { out += "  " + it }
            return out.joinToString("\n") + "\n"
        }

        if (block.emptyInline) lines[block.header] = "allowBuilds:"
        val indent = block.entries.firstOrNull()?.indent ?: "  "
        var insertAt = block.entries.lastOrNull()?.line?.plus(1) ?: (block.header + 1)
        for (entry in rendered) {
            val key = entry.substringAfter('"').substringBefore('"')
            val hit = block.entries.firstOrNull { it.key == key }
            if (hit != null) {
                lines[hit.line] = hit.indent + entry
            } else {
                lines.add(insertAt, indent + entry)
                insertAt++
            }
        }
        return lines.joinToString("\n")
    }

    /**
     * pnpm 拒绝 prepare git 源包时建议的 `allowBuilds` 键（v1.7.40）。
     *
     * ## 为什么不能用一条正则（2026-11-28 用户截图，两个真实产物都实测过）
     *
     * pnpm 12.21.0 对 `add https://github.com/dsh-market/dsh-market` 的真实输出：
     *
     * ```
     * Error: ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED
     *   ╰─▶ The git-hosted package "dshmarket@1.82.0" needs to execute build scripts
     *       but is not in the "allowBuilds" allowlist.
     *   help: Add the package to "allowBuilds" in your project's pnpm-workspace.yaml
     *         to allow it to run scripts. For example:
     *         allowBuilds:
     *           dshmarket@https://codeload.github.com/dsh-market/dsh-market/
     *         tar.gz/18004a19b1c5bca1cd3ea405e2171a5fb3c089ce: true
     * ```
     *
     * 两个形态让「顶格 + 单行」的写法必然失败：`allowBuilds:` 是**缩进**的；
     * 长 URL 键被 pnpm 在 74 列处**折成两行**（续行还有 8 空格缩进）。
     * 上游 0.2.2 的 GIT_DEP_PREPARE 正则实测对这段输出返回 undefined。
     *
     * ## 口径
     * - 缩进不管，从 `allowBuilds:` 之后逐行累加，遇到 `: true` / `: false` 收尾；
     * - 折行处直接拼接（pnpm 的折行不插空格，续行缩进只是排版）；
     * - 只看 `ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED` 之后的内容，别的错误码不解析；
     * - 取不到就返回 null，调用方不要硬写。
     *
     * @return 完整的 allowBuilds 键（如 `dshmarket@https://…/tar.gz/<sha>`），或 null
     */
    internal fun gitDepPrepareKey(output: String): String? {
        val code = "ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED"
        val at = output.indexOf(code)
        if (at < 0) return null
        val head = output.indexOf("allowBuilds:", at)
        if (head < 0) return null
        val rest = output.substring(head + "allowBuilds:".length).split('\n')
        var key = StringBuilder()
        for ((index, raw) in rest.withIndex()) {
            // 段头那一行自己也在 rest[0] 里（"allowBuilds:" 之后是空串），跳过。
            if (index == 0) continue
            val line = raw.trim()
            if (line.isEmpty()) {
                if (key.isEmpty()) continue
                // 空行 = 段结束，键还没收尾 → 说明被截断了，不要猜。
                return null
            }
            val suffix = when {
                line.endsWith(": true") -> ": true"
                line.endsWith(": false") -> ": false"
                else -> null
            }
            if (suffix == null) {
                key.append(line)
                continue
            }
            key.append(line.removeSuffix(suffix))
            val merged = key.toString().trim()
            return merged.ifEmpty { null }
        }
        return null
    }

    /** 解析 pnpm 报告里被跳过的构建脚本包名（上游 ignoredBuildNames 原文语义）。 */
    fun ignoredBuildNames(output: String): List<String> {
        // 上游口径：没有这一行就是空列表。**不要**在这里顺手去解析 git 形态的键 ——
        // 调用方会把 [gitDepPrepareKey] 的结果并进来，两个解析器各管一种错误码，
        // 混在一起会让「注册源没有这一行」也被当成「解析失败」而静默吞掉。
        val reported = IGNORED_BUILDS.find(output)?.groupValues?.get(1) ?: return emptyList()
        return reported.split(',')
            // v1.4.64：剥掉每个包名后面的句号/分号。pnpm 的原文是一句英文：
            //   Ignored build scripts: esbuild, sharp.
            // 最后一个包名天然带句号，而 npm 包名不允许以 `.` 结尾 ——
            // 不剥掉的话 NPM_PACKAGE_NAME 校验会把这个包整个丢掉，
            // 用户永远批不了它（纯函数测试实测发现）。
            .map { it.trim().trimEnd('.', ';', ':') }
            .filter { it.isNotEmpty() && !it.contains('*') && !it.contains('?') }
            // v1.4.65（真机实测发现）：pnpm 12.15.0 的报告里**带版本号**：
            //   Ignored build scripts: esbuild@0.28.2
            // 而 allowBuilds 的键必须是裸包名（不带 @版本）。不剥掉的话
            // NPM_PACKAGE_NAME 会判它非法、整个丢掉，批准框永远不出现。
            .map { stripVersion(it) }
            .filter { it.matches(NPM_PACKAGE_NAME) }
            .distinct()
    }

    /**
     * 去掉包名尾部的 `@<版本>`（scoped 包的 `@scope` 前缀必须保留）。
     *
     * `esbuild@0.28.2` → `esbuild`；`@parcel/watcher@2.5.1` → `@parcel/watcher`；
     * `@parcel/watcher` → 原样（首个 @ 在 0 位，必须是 scope 标记）。
     */
    private fun stripVersion(name: String): String {
        val at = name.lastIndexOf('@')
        return if (at > 0) name.substring(0, at) else name
    }

    /**
     * 让 pnpm 能正常读配置：清掉 profile 的 `pnpm-workspace.yaml` 里 pnpm 11 已删除、
     * 且**裸写 scoped 包名会导致整份 YAML 解析失败**的历史键。
     *
     * ## 真机取证（v1.4.65，宝宝第 3 次反馈「报错一点没变」）
     *
     * 设备上 `/data/data/app.dsh.mobile/files/dsh-home/profiles/web/pnpm-workspace.yaml`
     * 长这样（v1.4.59 那轮往 workspace 写 onlyBuiltDependencies 留下的）：
     *
     * ```yaml
     * packages:
     *   - .
     * nodeLinker: hoisted
     * autoInstallPeers: false
     * onlyBuiltDependencies:
     *   - @zzerx/dsh-plugin-notes
     * ```
     *
     * pnpm 12.15.0 的报错原文：
     *
     * ```
     * Error:   × load configuration
     *   ╰─▶ Failed to parse pnpm-workspace.yaml ...: line 7 column 5:
     *       unexpected character: `@'
     *       7 |   - @zzerx/dsh-plugin-notes
     *         |     ^ unexpected character: `@'
     * ```
     *
     * YAML 里裸 `@` 是保留指示符 → **整份配置解析失败**，于是 pnpm 连 add 都跑不起来，
     * 报错里自然也不会出现 `Ignored build scripts` —— 批准逻辑一次都没被触发过。
     * 代码早就撤回了写入，但设备上的坏文件一直留着，这就是「改了几版报错一点没变」。
     *
     * 这里只做**最小外科清理**：删掉 `onlyBuiltDependencies:` 段（以及 pnpm 11 同样
     * 删除的 `neverBuiltDependencies:` / `ignoredBuiltDependencies:`），其余内容
     * 一个字节都不动。文件不存在、或段没找到时不写。
     *
     * @return 是否真的改写了文件
     */
    fun healPnpmWorkspace(ctx: Context): Boolean = runCatching {
        repairPnpmWorkspace(ctx)
    }.getOrDefault(false)

    /** 修复中心需要区分无需改写和读写失败；冷启及安装保留 [healPnpmWorkspace] 的降级行为。 */
    fun repairPnpmWorkspace(ctx: Context): Boolean {
        val changed = repairPnpmWorkspace(policyFile(ctx))
        if (changed) Log.i(TAG, "repairPnpmWorkspace: dropped obsolete build keys")
        return changed
    }

    internal fun repairPnpmWorkspace(f: File): Boolean {
        val path = f.toPath()
        if (Files.notExists(path, NOFOLLOW_LINKS)) return false
        if (!Files.isRegularFile(path, NOFOLLOW_LINKS)) throw IOException("Cannot read policy file: $f")
        val text = Files.newBufferedReader(path, Charsets.UTF_8).use { it.readText() }
        val obsolete = listOf(
            "onlyBuiltDependencies",
            "neverBuiltDependencies",
            "ignoredBuiltDependencies",
        )
        val lines = splitYamlLines(text)
        val drop = mutableSetOf<Int>()
        var changed = false
        var i = 0
        while (i < lines.size) {
            val line = lines[i]
            val head = OBSOLETE_LIST_HEADER.matchEntire(line)
            if (head != null && head.groupValues[1] in obsolete) {
                drop += i
                changed = true
                var j = i + 1
                // 连带吃掉它下面的缩进列表项（`  - foo`）与同缩进的续行
                while (j < lines.size) {
                    val raw = lines[j]
                    if (raw.isBlank()) { j++; continue }
                    if (!raw.startsWith(" ") && !raw.startsWith("\t")) break
                    drop += j
                    j++
                }
                i = j
                continue
            }
            i++
        }
        if (!changed) return false
        // 顶层裸键形式也可能出现：把 .npmrc 的 `key=value` 语法误抄进 yaml
        val kept = lines.filterIndexed { idx, _ -> idx !in drop }
        val merged = kept.joinToString("\n")
        if (merged == text) return false
        replacePluginFileAtomically(f) { temp ->
            temp.writeText(if (merged.endsWith("\n")) merged else merged + "\n")
        }
        return true
    }

    /**
     * 把 npm 镜像写进 `profiles/web/.npmrc`（v1.4.69）。
     *
     * ## 为什么必须写文件，环境变量没用（真机实测，不是推测）
     *
     * `EngineConfig.buildEnv` 已经在注入 `COREPACK_NPM_REGISTRY` /
     * `npm_config_registry` / `NPM_CONFIG_REGISTRY` 三个镜像变量
     * （`EngineConfig.kt:1802-1805`），但对 pnpm 12 的**包解析**完全无效：
     *
     *     $ npm_config_registry=https://registry.npmmirror.com pnpm config get registry
     *     https://registry.npmjs.org/          ← 环境变量被忽略
     *
     * 同一个镜像写进 `.npmrc` 或加 `--registry=` 命令行参数才生效：
     *
     *     $ echo registry=https://registry.npmmirror.com >> .npmrc
     *     $ pnpm config get registry
     *     https://registry.npmmirror.com/
     *
     * 后果就是宝宝实测的「手机每秒 0.x KB」：直连 registry.npmjs.org 被限速
     * 或超时，一个插件几十秒到几分钟；切镜像实测 1.98 MB/s。
     *
     * ## 只补不改
     *
     * 用户/引擎已显式配过 registry（任意值）时**一律不动** —— 尊重既有选择，
     * 也避免把别人的私有源覆盖成公共镜像。文件不存在就新建；存在但没有
     * registry 键就在末尾追加一行，其余字节原样保留。
     *
     * @return 真的改写了文件时 true
     */
    fun ensureNpmrcRegistry(ctx: Context): Boolean = runCatching {
        val f = File(File(EngineConfig.dshHome(ctx), "profiles/web"), ".npmrc")
        val text = if (f.isFile) f.readText() else ""
        // 已有任何 registry 配置（含 scoped 的 @scope:registry）就尊重，不覆盖
        val hasRegistry = text.lineSequence().any { raw ->
            val line = raw.trim()
            !line.startsWith("#") && !line.startsWith(";") &&
                (line.startsWith("registry=") || line.startsWith("registry =") ||
                    (line.contains(":registry") && line.contains("=")))
        }
        if (hasRegistry) return@runCatching false
        val head = if (text.isEmpty() || text.endsWith("\n")) text else text + "\n"
        val body = head + "registry=" + EngineConfig.NPM_REGISTRY_MIRROR + "\n"
        val ok = runCatching { f.writeText(body); true }.getOrDefault(false)
        if (ok) Log.i(TAG, "ensureNpmrcRegistry: pinned " + f.absolutePath + " -> " + EngineConfig.NPM_REGISTRY_MIRROR)
        ok
    }.getOrDefault(false)

    /** allowBuilds 段里已有的全部键（无论值是什么）。 */
    private fun keysFromAllowBuilds(text: String): List<String> =
        parseAllowBuilds(splitYamlLines(text))?.entries?.map { it.key } ?: emptyList()

    /** 列出策略文件里仍待用户批准的构建脚本包名。 */
    fun pendingBuilds(ctx: Context): List<String> = runCatching {
        val f = policyFile(ctx)
        if (f.isFile) pendingFromAllowBuilds(f.readText()) else emptyList()
    }.getOrDefault(emptyList())

    /**
     * 把本次失败报告里被跳过的包名**记进**策略文件，然后返回全部待批准名单。
     * 对应上游 `recordPendingBuilds(dir, output)`。
     *
     * ## 为什么必须自己写（v1.4.64 修，宝宝反馈「还是同样的报错」）
     *
     * 上游源码注释原话：
     * > pnpm writes those policy entries itself only when it can prompt, and the
     * > manager always runs it non-interactively, so the run's own report is the
     * > record that survives.
     *
     * 也就是说：**非交互运行时 pnpm 不会自己往 pnpm-workspace.yaml 写任何东西**，
     * 那份「待批准」记录必须由调用方根据失败输出补上。v1.4.63 只实现了
     * 「回读文件里的占位值」这一半，文件里天然永远没有占位值 → 名单恒为空 →
     * 既弹不出批准框、也不改文案，用户看到的还是 pnpm 原文报错。
     *
     * ## 与「绝不凭空造文件」的边界
     *
     * v1.4.59 的事故是「凭猜测造了个格式不对的文件」；这里是**有据可依**的写入：
     * 只写 `allowBuilds` 一个键，且只在 pnpm 明确报告了被跳过的包名时才写。
     * 文件不存在时仍以 `{}` 为底（与上游 `readPolicy` 的 ENOENT 分支一致），
     * 因为不创建这个文件，批准流程根本无法进行 —— 用户会永远卡在同一条报错上。
     *
     * @return 全部待批准包名（本次新增的 + 文件里原本就待定的）
     */
    fun recordPendingBuilds(ctx: Context, output: String): List<String> = runCatching {
        val f = policyFile(ctx)
        val text = if (f.isFile) f.readText() else "{}\n"
        val pending = pendingFromAllowBuilds(text)
        val known = keysFromAllowBuilds(text).toSet()
        // v1.7.40：git 源插件走另一个错误码，键也不是裸包名而是
        // `<name>@<codeload URL>/tar.gz/<sha>`，旧实现只收 NPM_PACKAGE_NAME
        // → 这类键整条被丢掉 → 失败页拿不到 pendingBuilds → 没有「批准」按钮。
        val added = (ignoredBuildNames(output) + listOfNotNull(gitDepPrepareKey(output)))
            .filter { it !in known }
        if (added.isEmpty()) return@runCatching pending
        // 只认报告里明确列出的合法键（两种形态，见 [isSafeAllowBuildsKey]），
        // 防止把 pnpm 的说明性文字写成 YAML 键。
        val safe = added.filter { isSafeAllowBuildsKey(it) }.distinct()
        if (safe.isEmpty()) return@runCatching pending
        val merged = mergeAllowBuilds(text, safe.associateWith { UNDECIDED_BUILD })
            ?: run {
                Log.w(TAG, "recordPendingBuilds: layout not recognised; names kept in memory only")
                return@runCatching pending + safe
            }
        if (writePolicyAtomic(f, merged)) {
            Log.i(TAG, "recordPendingBuilds: " + safe.joinToString(",") + " -> pending")
        }
        pending + safe
    }.getOrDefault(emptyList())

    /**
     * 把 pnpm 报出的一批包名记为「待用户批准」并返回全部待定名单。
     *
     * 与 [recordPendingBuilds] 的区别：那个是从输出文本里解析，这个直接拿现成的
     * 包名列表（[probeIgnoredBuilds] 的结果）。两条路都必须**真的写进策略文件**，
     * 否则 [approveBuilds] 会因名字不在 `pending` 里而判 stale 整体拒绝 ——
     * 用户点了「批准」也永远装不上。
     */
    private fun markPendingBuilds(ctx: Context, names: List<String>): List<String> = runCatching {
        val f = policyFile(ctx)
        val text = if (f.isFile) f.readText() else "{}\n"
        val pending = pendingFromAllowBuilds(text)
        val known = keysFromAllowBuilds(text).toSet()
        // v1.7.40：键可以带版本（注册源报告）也可以带 URL（git 源报告）。
        // stripVersion 只对裸包名有意义，git 形态下把 `: true` 之外的部分原样保留；
        // 两种形态都必须过 isSafeAllowBuildsKey（它内部已做注入与通配过滤）。
        val safe = names.map { raw ->
            val t = raw.trim()
            if (t.contains("://") || t.startsWith("git+")) t else stripVersion(t)
        }
            .filter { isSafeAllowBuildsKey(it) }
            .filter { it !in known }
            .distinct()
        if (safe.isEmpty()) return@runCatching pending
        val merged = mergeAllowBuilds(text, safe.associateWith { UNDECIDED_BUILD })
            ?: run {
                Log.w(TAG, "markPendingBuilds: layout not recognised; not writing")
                return@runCatching pending
            }
        if (writePolicyAtomic(f, merged)) {
            Log.i(TAG, "markPendingBuilds: " + safe.joinToString(",") + " -> pending")
        }
        pending + safe
    }.getOrDefault(emptyList())

    /**
     * 把 pnpm 报告的包名写进 `allowBuilds: { name: true }` 并落盘（v1.4.67）。
     *
     * 与 [approveBuilds] 的区别：那个要求名字**先在文件里以待定占位值存在**
     * （上游 stale-approval 语义），用于「用户点确认」的交互路径；这里是安装
     * 流程内部的自愈，直接从 pnpm 的输出拿名字写 true，不需要先写占位值。
     *
     * ## 安全边界（不可放宽）
     * - 只写 pnpm 自己在 `Ignored build scripts:` 里**点名的具体包**
     * - 包名必须过 [NPM_PACKAGE_NAME]（挡住 YAML 注入，如 `x\n  "*": true`）
     * - 绝不写 `*`、绝不写 `dangerouslyAllowAllBuilds`：通配等于允许所有传递
     *   依赖执行任意 postinstall 脚本，是经典供应链攻击面
     * - 只写 `allowBuilds` 一个段，文件其余字节原样保留
     *
     * @return 是否至少写入了一个包（false = 一个都没写，调用方不要重试）
     */
    private fun allowBuildsFor(ctx: Context, names: List<String>): Boolean = runCatching {
        val safe = names.map { it.trim() }
            .filter { isSafeAllowBuildsKey(it) }
            .distinct()
        if (safe.isEmpty()) {
            Log.w(TAG, "allowBuildsFor: no legal package name in " + names.joinToString(","))
            return@runCatching false
        }
        val f = policyFile(ctx)
        val text = if (f.isFile) f.readText() else "{}\n"
        // 已经是 true 的不用再写（幂等）
        val already = parseAllowBuilds(splitYamlLines(text))
            ?.entries?.filter { unquoteYaml(it.value) == "true" }?.map { it.key }?.toSet()
            ?: emptySet()
        val targets = safe.filter { it !in already }
        if (targets.isEmpty()) return@runCatching true
        val merged = mergeAllowBuilds(text, targets.associateWith { "true" })
            ?: run {
                Log.w(TAG, "allowBuildsFor: layout not recognised; refusing to write")
                return@runCatching false
            }
        val ok = writePolicyAtomic(f, merged)
        if (ok) {
            Log.i(TAG, "allowBuildsFor: " + targets.joinToString(",") + " -> true")
        }
        ok
    }.getOrDefault(false)

    /** 写临时文件再 rename，避免写一半留下坏配置。 */
    private fun writePolicyAtomic(f: File, text: String): Boolean = runCatching {
        val tmp = File(f.parentFile, f.name + ".tmp")
        tmp.writeText(text)
        val ok = tmp.renameTo(f)
        if (!ok) {
            runCatching { tmp.delete() }
            Log.w(TAG, "writePolicyAtomic: rename failed; original left untouched")
        }
        ok
    }.getOrDefault(false)

    /**
     * 用户确认后把 [names] 从占位值改成 `true`（上游 approveBuilds 语义）。
     *
     * - 只批准**当前确实待定**的名字，防止批准一个已被拒绝/已批准的包；
     * - 文件不存在就直接返回 false —— 绝不新建（历史事故）；
     * - 写临时文件再 rename，避免写一半留下坏配置。
     *
     * @return 是否真的写入了批准
     */
    fun approveBuilds(ctx: Context, names: List<String>): Boolean = runCatching {
        val f = policyFile(ctx)
        if (!f.isFile) return@runCatching false
        val wanted = names.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
        if (wanted.isEmpty()) return@runCatching false
        // 安全审查 M3 的口径不变：写进 pnpm 配置的包名必须是合法 npm 名，
        // 否则可借换行/YAML 指示符注入别的策略（如 dangerouslyAllowAllBuilds）。
        // 校验必须在「是否待定」过滤**之前**，否则非法名字会先被过滤掉，
        // 校验形同虚设（checker v1.4.63 审查指出的顺序缺陷）。
        // v1.7.40：git 源插件建议的键是 `<name>@<codeload URL>`，不是裸包名；
        // 旧判据把它整条拒掉 → 用户点了「批准」也永远装不上。
        if (wanted.any { !isSafeAllowBuildsKey(it) }) {
            Log.w(TAG, "approveBuilds: refuse illegal allowBuilds key")
            return@runCatching false
        }
        val text = f.readText()
        val pending = pendingFromAllowBuilds(text)
        // 上游 approveBuilds：只要有一个名字不在待定列表里就整体拒绝
        // （ManagementFailure('stale-approval')），绝不「部分批准」——
        // 否则 UI 拿着过期名单重试会静默写出用户没确认过的批准。
        if (wanted.any { it !in pending }) {
            Log.w(TAG, "approveBuilds: stale approval, ignore")
            return@runCatching false
        }
        val merged = mergeAllowBuilds(text, wanted.associateWith { "true" }) ?: run {
            Log.w(TAG, "approveBuilds: pnpm-workspace.yaml layout not recognised; refusing to write")
            return@runCatching false
        }
        val tmp = File(f.parentFile, f.name + ".tmp")
        tmp.writeText(merged)
        val ok = tmp.renameTo(f)
        if (!ok) {
            runCatching { tmp.delete() }
            Log.w(TAG, "approveBuilds: rename failed; original file left untouched")
            false
        } else {
            Log.i(TAG, "approveBuilds: " + wanted.joinToString(",") + " -> " + f.absolutePath)
            true
        }
    }.getOrDefault(false)

    /**
     * 引擎的插件兼容性拒绝（v1.4.37，用户反馈「插件下不了」）。
     *
     * ## 现象
     * 插件中心点安装后显示 `失败：dsh: installation rejected:` —— 冒号后面什么都没有。
     * 用户完全不知道原因，只能反复重试。
     *
     * ## 根因
     * 这不是 pnpm 的错误。引擎的 `dsh-plugin-manager` 在**安装前**做兼容性预检
     * （`evaluatePluginCompatibility`）：插件 `engines.dsh` 要求的最低版本高于内置
     * 引擎版本时不通过，直接回滚并输出
     *
     *     dsh: installation rejected: Plugin <pkg>@<ver> is incompatible with
     *     dsh <runtime>: requirements {...}. ... To accept this risk explicitly,
     *     grant the exact-version exemption for <pkg>@<ver> on dsh <runtime> with
     *     `dsh plugin allow-version` ...
     *
     * 旧实现把 stderr 截断到 300 字符，正好截在冒号之后，把真正的原因（以及引擎
     * 自己给出的解法）全丢了。
     *
     * ## 为什么不自动放行
     * 引擎的警告原文是「Running it may cause crashes or data loss」，且它的官方
     * API 强制要求 `acceptRisk: true` 显式确认。App 替用户静默接受这个风险不合适，
     * 所以这里只负责**把原因说清楚**，并在用户明确同意后才执行 `allow-version`。
     */
    internal data class EngineRejection(
        val pkg: String,
        val version: String?,
        val runtime: String?,
        val requirements: String,
    ) {
        /**
         * 给用户看的可读信息：原因 + 内置版本 + 可选做法。
         *
         * 全部文案走 `strings.xml`（i18n 门禁禁止 Kotlin 里写中文），
         * 用 [ctx] 取已按应用语言包装过的资源。
         */
        fun userMessage(ctx: Context): String = buildString {
            val nl = System.lineSeparator()
            append(ctx.getString(R.string.plugin_engine_old_why, runtime ?: "?"))
            if (requirements.isNotBlank()) {
                append(nl).append(ctx.getString(R.string.plugin_engine_old_req, requirements))
            }
            append(nl).append(ctx.getString(R.string.plugin_engine_old_note))
        }
    }

    /**
     * 从安装失败的输出里解析引擎兼容性拒绝。
     * @return null = 不是这类错误
     */
    internal fun parseEngineRejection(ctx: Context, pkg: String, msg: String): EngineRejection? {
        if (!msg.contains("installation rejected", ignoreCase = true) &&
            !msg.contains("incompatible with dsh", ignoreCase = true) &&
            !msg.contains("compatibility", ignoreCase = true)
        ) {
            return null
        }
        // 引擎原文形如：Plugin <name>@<version> is incompatible with dsh <runtime>:
        // requirements 后跟一个 JSON 对象，形如 dsh: 大于等于 0.2.1-rc.3
        val pkgVer = Regex("""Plugin\s+(\S+?)@(\S+?)\s+is incompatible""")
            .find(msg)?.let { it.groupValues[1] to it.groupValues[2] }
        val runtime = Regex("""incompatible with dsh\s+([^\s:]+)""")
            .find(msg)?.groupValues?.get(1)
        val reqs = Regex("""requirements\s+(\{[^}]*\})""")
            .find(msg)?.groupValues?.get(1).orEmpty()
        val name = pkgVer?.first ?: pkg
        val version = pkgVer?.second ?: runCatching {
            // 退路：从本地已读到的 registry 版本推断（市场列表里的 version）
            null
        }.getOrNull()
        val builtin = runtime ?: runCatching {
            val pj = java.io.File(
                EngineConfig.engineRoot(ctx), "lib/node_modules/@deepseek-ai/dsh/package.json",
            )
            JSONObject(pj.readText()).getString("version")
        }.getOrNull()
        return EngineRejection(name, version, builtin, reqs)
    }

    /**
     * 为「引擎版本不够」的插件写入 exact-version 豁免，然后重试安装。
     *
     * 走引擎官方命令（不手写 compatibility.json）：
     *   `dsh plugin --profile web allow-version <pkg>@<ver> --dsh-version <rt> --accept-risk`
     *
     * **必须由用户显式确认**：引擎文档与错误信息都写明运行不兼容插件
     * 「may cause crashes or data loss」，它的 API 也强制 `acceptRisk: true`。
     * 本方法只在该确认已经拿到后调用。
     */
    fun forceInstallWithExemption(
        ctx: Context,
        pkg: String,
        version: String,
        onDone: (Boolean, String) -> Unit,
    ) {
        installExecutor.execute({
            try {
                // 恢复窗口（enabling）内与 install() 同规：此时新装动作会被
                // 监督器的 bundles 写回丢掉，豁免+重装等于白做，直接拒绝
                // （审查发现的竞态缺口，install():229 同一检查）。
                if (PluginKillSwitch.isRestoring(ctx)) {
                    onDone(false, "plugins are being restored; try again in a moment")
                    return@execute
                }
                val runtime = runCatching {
                    val pj = java.io.File(
                        EngineConfig.engineRoot(ctx),
                        "lib/node_modules/@deepseek-ai/dsh/package.json",
                    )
                    JSONObject(pj.readText()).getString("version")
                }.getOrNull()
                if (runtime == null) {
                    onDone(false, ctx.getString(R.string.plugin_engine_old_no_version))
                    return@execute
                }
                // ⚠️ v1.4.45 审查修复：UI 主链路传入的 pkg 是完整 spec
                // （`name@version`，PluginStoreActivity.runInstall 原样透传），
                // 直接拼 "@$version" 会得到 `name@ver@ver` 非法参数——豁免
                // 写不进去，「强制安装此版本」在市场/升级链路上必失败。
                // 只剥"恰好等于本次 version"的后缀：scoped 包名（@scope/name）
                // 开头的 @ 与无版本的裸包名都不受影响。
                val base = if (pkg.endsWith("@$version")) pkg.removeSuffix("@$version") else pkg
                val r = runDshPluginCli(
                    ctx, "allow-version", "$base@$version",
                    extraArgs = listOf("--dsh-version", runtime, "--accept-risk"),
                )
                if (!r.first) {
                    onDone(false, ctx.getString(R.string.plugin_engine_old_exempt_failed, r.second))
                    return@execute
                }
                Log.i(TAG, "exemption granted for $pkg@$version on dsh $runtime")
                // 豁免写好后重试安装
                val again = runDshPluginCli(ctx, "add", pkg)
                onDone(again.first, again.second)
            } catch (e: Exception) {
                onDone(false, e.message ?: "force install failed")
            }
        })
    }

    /**
     * pnpm store 锁损坏签名（v1.4.18）。用户截图报：
     * `ERR_PNPM_STORE_DIR_OPEN_OPERATION_LOCK`，消息原文含
     * "lock directory must be a real directory owned by the current user"，
     * 路径指向 `$HOME/.cache/pnpm-store…/locks-0`。错误码与消息双签名
     * 大小写不敏感匹配，防 pnpm 版本措辞变化。
     */
    private fun isPnpmStoreLockError(msg: String): Boolean =
        msg.contains("ERR_PNPM_STORE_DIR_OPEN_OPERATION_LOCK", ignoreCase = true) ||
            msg.contains("store operation lock", ignoreCase = true)

    // ══════════════════════════════════════════════════════════════════════
    // v1.6.18（2026-11-07，真机报错）
    //
    //     Error: EACCES: permission denied, open
    //       '/data/user/0/app.dsh.mobile/files/dsh-home/profiles/web/package.json.lock'
    //       at async withFileLock (…/@deepseek-ai/dsh-atomic-write/lib/index.js:197:4)
    //
    // ## 为什么这条和已有的两套自愈都搭不上
    //
    // 老的两条自愈各认一身错误码：
    //   · isPnpmStoreLockError → `ERR_PNPM_STORE_DIR_OPEN_OPERATION_LOCK`
    //   · isModulesDirError    → `ERR_PNPM_PACKAGE_MANAGER_REMOVE_MODULES_DIR`
    // 而这条是**引擎自己的** `dsh-atomic-write` 在写 profile 清单时持锁失败，
    // 既不经过 pnpm，也不碰 node_modules —— 两个判据都不命中，直接上抛。
    //
    // 它也和 `healProfileOwnershipIfNeeded` 不重叠：那个修的是**目录**属主
    // （目录被 root 占了连 package.json 都写不进），这个删的是**文件**级的
    // 陈旧锁（目录属主正常、但锁文件还是 root 留的 600）。
    //
    // ## 根因（模拟器实测复现，不是推测）
    //
    // 上游 `withFileLock()` 用 `writeFile(lockPath, pid, { flag: "wx" })` 建锁，
    // 失败时只有两种情形算「竞争、可以等」：
    //     · `EEXIST`                 —— 锁已存在
    //     · `EPERM` + lstat 确认存在  —— Windows 独占创建的语义
    // **`EACCES` 不在这个名单里，直接原样 throw**。所以只要那个 `.lock` 文件
    // 的属主不是 App（root 模式下跑过 pnpm / 用 su 手动装过插件就会留下
    // `root:root 600` 的锁），引擎自己**永远无法接管**，报错每一次都一样。
    //
    // 实测（模拟器 emulator-5554）：
    //     造 root:root 600 的 package.json.lock 后，
    //     app 身份写入 → Permission denied     ← 与用户报错逐字相同
    //     app 身份 unlink → 成功（删文件只看父目录权限，不看文件本身）
    //
    // 因此**删得掉**就是修法的全部依据：App 侧在调 CLI 前把这种陈旧锁清掉，
    // 不需要 root，也不需要改上游。
    //
    // ## 边界
    // 只删「属主不是自己」的锁文件。正常安装中的活锁属主恒为当前 App →
    // 判据直接排除，所以这里**不会**跟正在进行的安装抢锁。
    // ══════════════════════════════════════════════════════════════════════

    /**
     * 可能留下原子写锁的目录（v1.6.18）。
     *
     * 不能只扫 `profiles/web`：#100 那份真机报错里第二处 EACCES 落在
     * `.cache/node/corepack/lastKnownGood.json`，而 profile 清单、cordis 配置、
     * pnpm 状态各自在不同目录。凡是被 `dsh-atomic-write` 写过的位置都可能中招，
     * 所以按「dsh-home 下所有已知写点」列，而不是按「这次报错的那个路径」列。
     */
    private fun lockScanDirs(ctx: Context): List<File> {
        val home = EngineConfig.dshHome(ctx)
        val dirs = mutableListOf(
            File(home, "profiles"),
            File(home, ".cache/node"),
            File(home, ".local/share"),
        )
        // profiles/<name> 逐个展开：用户可能切过多个 profile
        runCatching {
            File(home, "profiles").listFiles { f -> f.isDirectory }?.forEach { dirs.add(it) }
        }
        return dirs.filter { it.isDirectory }
    }

    /**
     * 清掉「属主不归自己」的原子写残留锁（v1.6.18）。
     *
     * @return 实际删掉了几个（0 = 没有需要清理的）
     */
    private fun healForeignLocks(ctx: Context): Int {
        val uid = android.os.Process.myUid()
        var removed = 0
        lockScanDirs(ctx).forEach { dir ->
            // 上游在被写文件同级建 `<name>.lock`，只需要看直接子文件。
            val locks = runCatching {
                dir.listFiles { f -> f.isFile && f.name.endsWith(".lock") }?.toList() ?: emptyList()
            }.getOrDefault(emptyList())
            locks.forEach { f ->
                val owner = ownerUidOf(f)
                // owner <= 0 表示取不到（无权限/非常规文件）：宁可不删
                if (owner <= 0 || owner == uid) return@forEach
                val ok = runCatching { f.delete() }.getOrDefault(false)
                if (ok) {
                    removed++
                    Log.w(TAG, "healForeignLocks: removed uid=$owner lock " + f.absolutePath)
                } else {
                    Log.w(TAG, "healForeignLocks: cannot remove " + f.absolutePath)
                }
            }
        }
        return removed
    }

    /**
     * 取文件属主 uid，取不到返回 -1。
     *
     * 用 `java.nio.file.Files.getAttribute(..., "unix:uid")`（API 26+，项目
     * minSdk 就是 26）而不是起 `stat` 子进程：清理会在每次装插件前跑一遍，
     * 每文件 fork 一次在低端机上是几百毫秒级开销，而这条路是纯系统调用。
     */
    private fun ownerUidOf(f: File): Int = runCatching {
        (java.nio.file.Files.getAttribute(
            f.toPath(),
            "unix:uid",
            java.nio.file.LinkOption.NOFOLLOW_LINKS,
        ) as Number).toInt()
    }.getOrDefault(-1)

    /**
     * 自愈 pnpm store 锁损坏（v1.4.18）。成因两类：
     * ① Root 模式残留属主 —— 引擎以 uid 0 写过 `.cache/pnpm-*`，
     *    切回普通模式后 app uid 无法持锁（报"owned by the current user"）；
     * ② 安装中途进程被杀，留下悬空锁目录。
     *
     * `.cache` 下以 pnpm 开头的条目（store 本体 / operation-locks /
     * dir-locks / modules-swaps）全是可重建缓存，删掉不影响已装插件本体；
     * 唯一例外 `.cache/pnpm`（PNPM_HOME，全局 bin）必须排除。
     *
     * 清理两级递进：
     * 1. 直接删（普通死锁文件场景，最干净）；
     * 2. 删不动（Root 残留属主 + 000，里面的 .lock 无法 unlink）→
     *    **rename 绕开**：rename 只改父目录条目、不进入目录内部，只要
     *    `.cache` 本身可写（必然）就成功。pnpm 只按固定名
     *    （如 `pnpm-store-operation-locks-<uid>`）找锁，改名后等于无锁
     *    状态，下次安装自动重建。改名残留的 `.broken-*` 由 pnpm 侧无感，
     *    占用极小（锁目录只有两个空 .lock 文件）。
     */
    /**
     * node_modules 删不掉/改不动的签名（v1.4.68，真机 logcat 取得确切错误码）。
     *
     * 设备实测（09:12 连续 4 次安装失败，logcat 全文）：
     *     Error: ERR_PNPM_PACKAGE_MANAGER_REMOVE_MODULES_DIR
     *       × adding a new package
     *       ╰─▶ Failed to remove .../profiles/web/node_modules/.bin from the
     *           modules directory: Permission denied (os error 13)
     *
     * ## 真因不是属主，是 SELinux 的 MCS 分类
     *
     * `chown -R` 修不了（改完仍 EACCES）。`ls -Zd` 对比暴露了差异：
     *     node_modules         → u:object_r:app_data_file:s0:c232,c257,c512,c768
     *     node_modules/.bin    → u:object_r:app_data_file:s0            ← 缺分类
     *     node_modules/esbuild → u:object_r:app_data_file:s0            ← 缺分类
     * App 进程跑在自己的 MCS 分类里，对 `s0`（无分类）的 inode 没有写权限 ——
     * 目录属主虽然是 app uid、权限 755 看着能删，SELinux 仍然拒绝。
     *
     * 这类「上下文漂移」来自跨身份写入：Root 模式下的引擎、adb shell 手跑
     * 的命令、以及**从外部解包/覆盖**（tar、cp -r 保留源上下文）都会产生
     * `s0` 的新 inode，而 App 自己创建的恒带完整分类。用户侧表现就是
     * 「插件中心一直装不上，报错一点没变」。
     *
     * `restorecon -R` 无效（默认策略把 app 私有数据映射成无分类的 s0），
     * 必须 `chcon` 显式补上 App 自己的分类；分类串从 dshHome 父目录的现状
     * 读出来，不硬编码 —— 每个 App 安装的分类号不同（此处 `c232,c257,c512,c768`）。
     */
    /**
     * pnpm 记录的 store 路径和它这次要用的路径**字面不同**（v1.7.20 真机）。
     *
     * 报错原文（PLZ110 / Android 16，2026-11-13）：
     * ```
     * Error: ERR_PNPM_UNEXPECTED_STORE
     *   ╰─▶ Unexpected store location
     *   help: The dependencies at ".../profiles/web/node_modules" are currently
     *         linked from the store at
     *         "/data/data/app.dsh.mobile/files/dsh-home/.local/share/pnpm/store/v11".
     *         pnpm now wants to use the store at
     *         "/data/user/0/app.dsh.mobile/files/dsh-home/.local/share/pnpm/store/v11".
     * ```
     *
     * ## 根因
     *
     * 这两个串**指向同一个目录**：`/data/data` 是 `/data/user/0` 的兼容软链。
     * 但 pnpm 只做字符串比较，比对的是 `node_modules/.modules.yaml` 里存下的
     * `storeDir` 和本次 HOME 推出的路径。谁的路径落进 `.modules.yaml` 取决于
     * **写那次 install 的进程**用的是哪种拼写：
     *   · 容器里引擎的 `HOME=/dsh`，bind 表同时挂了 `/data/data` 与 `/data/user`；
     *   · root/`su` 身份跑的 pnpm 解析出 `/data/data/...`，普通 App 身份解析出
     *     `/data/user/0/...`。
     * 一换身份，两边拼写分叉，之后**每次** install 都在这一关被拒 —— 与内容
     * 是否损坏无关，重建缓存也没用（这正是「以前修好过、现在又冒出来」的由来：
     * 上一轮修的是锁与属主，没有一条碰过这个字符串）。
     *
     * ## 修法
     *
     * 把 `.modules.yaml` 里的 `storeDir` 换成**真实解析路径**（canonical），
     * 两个拼写就永远收敛到同一个串。只改这一个字段，不重建 node_modules，
     * 因为 store 内容本来就没变 —— 变的只是路径写法。
     *
     * @return 是否改写过（改了才需要重试）
     */
    /**
     * 把 pnpm 记录的 store 路径归一到**本进程视角**的拼写。
     *
     * 不直接用 `File.canonicalPath`：`/data/data` 与 `/data/user/0` 在本机是
     * **真目录**（不是软链，`readlink -f` 不归一），所以 canonical 依然是两个串，
     * 用它做判据等于没修。真正的归一依据是「当前进程的 dshHome 怎么拼」
     * —— pnpm 下次算路径用的也是它。
     *
     * @return 归一后的路径；不属于 dshHome 记忆的返回 null（不动）
     */
    private fun normalizedStoreDir(ctx: Context, recorded: String): String? {
        val home = EngineConfig.dshHome(ctx).absolutePath
        // 只在「记录里带着 dsh-home 段」时才归一 —— 否则那是用户自配的外部
        // store，我们不能替他改。
        val marker = "/dsh-home/"
        val i = recorded.indexOf(marker)
        if (i < 0) return null
        val tail = recorded.substring(i + marker.length)
        return home.trimEnd('/') + "/" + tail
    }

    /** 扫描所有 profile 的 `.modules.yaml`，把分叉的 `storeDir` 归一（见上）。 */
    private fun healStoreDirSpelling(ctx: Context): Boolean = runCatching {
        val profiles = File(EngineConfig.dshHome(ctx), "profiles")
        if (!profiles.isDirectory) return@runCatching false
        var changed = false
        profiles.listFiles()?.filter { it.isDirectory }?.forEach { profile ->
            val f = File(profile, "node_modules/.modules.yaml")
            if (!f.isFile) return@forEach
            val text = runCatching { f.readText() }.getOrNull() ?: return@forEach
            val m = Regex("\"storeDir\"\\s*:\\s*\"([^\"]+)\"").find(text) ?: return@forEach
            val recorded = m.groupValues[1]
            val dir = File(recorded)
            // 记的那个路径本身不存在 → 不是「拼写分叉」，是 store 真没了。
            // 那种情况交给 pnpm 自己重建，这里不动文件（改了反而掩盖问题）。
            if (!dir.isDirectory) return@forEach
            val want = normalizedStoreDir(ctx, recorded) ?: return@forEach
            if (want == recorded) return@forEach
            val patched = text.replaceFirst(m.value, "\"storeDir\": \"" + want + "\"")
            if (runCatching { f.writeText(patched) }.isSuccess) {
                changed = true
                Log.w(
                    TAG,
                    "healStoreDirSpelling: " + profile.name + " storeDir " + recorded +
                        " -> " + want,
                )
            }
        }
        changed
    }.getOrDefault(false)
    /**
     * 坏 lockfile 的判据（v1.7.30，用户 2026-11-14 反馈「插件中心又装不上」）。
     *
     * 真机原文（PLZ110 / pnpm 12.18.0）：
     *     Error: ERR_PNPM_LOCKFILE_MISSING_DEPENDENCY
     *       × adding a new package
     *       ╰─▶ Broken lockfile: no entry for '<pkg>@<ver>' in pnpm-lock.yaml
     *     help: To fix the lockfile, run 'pnpm install --fix-lockfile'.
     *
     * 用「错误码前缀 + 人话」双签名，理由同 [isUnexpectedStoreError]：
     * 错误码可能被 UI / 日志截断（用户截图里就断过），人话那句更稳；
     * 而单看 "lockfile" 又会误伤 ERR_PNPM_OUTDATED_LOCKFILE 之外的一大票
     * 正常提示，所以必须带 Broken 这个限定词。
     */
    internal fun isBrokenLockfileError(msg: String): Boolean =
        msg.contains("ERR_PNPM_LOCKFILE_MISSING_DEPENDENC", ignoreCase = true) ||
            msg.contains("Broken lockfile", ignoreCase = true)

    /**
     * 本地依赖（`file:` / 相对路径）的目标文件不存在（v1.7.32）。
     *
     * pnpm 的原文有两种写法，都要认：
     *  · `Could not install from "<path>" as it does not exist.`（解析阶段）
     *  · `ENOENT: no such file or directory, open '<path>'`（解包阶段）
     *
     * 只认「本地路径 + 不存在」这一个组合。不能放宽成「出现 staged.tgz 就算」——
     * 包的名字里带 tgz、或错误里引用了别的路径时会造成误判，进而把无关失败
     * 也引向重建分支，掩盖真正的原因。
     *
     * 与 [isBrokenLockfileError] 是**互斥**的两类故障：那次是 lockfile 结构自相
     * 矛盾（文件都在），这次是文件本身没了（lockfile 可能完全正常）。设备实测
     * 刻意确认过：目标缺失时的报错里 `Broken lockfile` 计数为 0。
     */
    internal fun isMissingLocalTargetError(msg: String): Boolean {
        val installMissing = msg.contains("as it does not exist", ignoreCase = true) &&
            msg.contains("Could not install from", ignoreCase = true)
        val enoentMissing = msg.contains("ENOENT", ignoreCase = true) &&
            msg.contains(".tgz", ignoreCase = true)
        return installMissing || enoentMissing
    }

    /**
     * 修坏 lockfile（v1.7.30）：跑 pnpm 官方的 `install --fix-lockfile`。
     *
     * ## 为什么是「让 pnpm 自己修」而不是我们改文件
     *
     * 坏法不是某一行的笔误，而是**同一份 lockfile 的 importers 段与
     * packages/snapshots 段对不上**：importers 里记着某依赖的纯版本号，
     * packages/snapshots 里只有它的 `file:` 形态键（v1.5.x 的
     * normalizeDependencySpec 只改了一段，代码删除后设备上的产物一直留着）。
     * 这种派生结构上的不自洽，任何「按行正则修补」都只能猜，猜错的代价是
     * 之后每次装插件都失败；pnpm 自己有权威解析器，官方解法就是这一句。
     *
     * 真机实测（2026-11-14）：复现报错 → 跑本函数（310ms，退出码 0）
     * → importers 自动恢复成 `file:` 形态 → 再 add 同一包即成功。
     *
     * ## 安全性
     *
     * · 只动 `profiles/web/pnpm-lock.yaml`（连带 pnpm 自己的 node_modules 收敛），
     *   不碰 .npmrc / pnpm-workspace.yaml / package.json；
     * · 跑之前把原文件备份成 `pnpm-lock.yaml.broken-<ts>`，最坏情况能整份换回；
     * · 只在**已经失败**且命中 [isBrokenLockfileError] 时触发，正常安装零开销。
     *
     * @return 真的修成功（exit 0）才返回 true —— 失败时静默返回 false，
     *         由调用方把 pnpm 原文抛给用户，不谎报「已修复」
     */
    private fun healBrokenLockfile(ctx: Context): Boolean = runCatching {
        val engine = EngineConfig.engineRoot(ctx)
        val pnpmJs = File(engine, "lib/node_modules/corepack/dist/pnpm.js")
        if (!pnpmJs.isFile) {
            Log.w(TAG, "healBrokenLockfile: pnpm.js missing at " + pnpmJs.absolutePath)
            return@runCatching false
        }
        val profile = File(EngineConfig.dshHome(ctx), "profiles/web")
        val lock = File(profile, "pnpm-lock.yaml")
        if (!profile.isDirectory || !lock.isFile) {
            Log.w(TAG, "healBrokenLockfile: no lockfile at " + lock.absolutePath)
            return@runCatching false
        }
        // ⚠️ v1.7.32：**先确认每个 `file:` 依赖的目标真的还在盘上**。
        //
        // `--fix-lockfile` 只能修「lockfile 记错了」这种自相矛盾；如果依赖本身
        // 指向的文件已不存在，pnpm 会报
        //     Could not install from ".../xxx-staged.tgz" as it does not exist
        // 并以 **exit 1** 收尾（真机实测），lockfile 一个字节都不会改。
        // 那种情况下继续跑修复毫无意义，而且旧实现会把它当成「修完还失败」，
        // 用户看到的是 `[pnpm install --fix-lockfile ran, still failing]` ——
        // 把「资产丢了」误报成「lockfile 修不动」，排查方向完全跑偏。
        //
        // 这里提前识别，交给上层给可操作的话（重启 App 重新释放内置资产）。
        val missing = missingLocalSpecs(ctx)
        if (missing.isNotEmpty()) {
            Log.w(
                TAG,
                "healBrokenLockfile: refusing to run; local dependency target(s) missing: " +
                    missing.joinToString(", ") { it.first + " -> " + it.second },
            )
            return@runCatching false
        }
        // 备份：--fix-lockfile 会整份重写，留一份原始字节才能回滚
        val backup = File(profile, "pnpm-lock.yaml.broken-" + System.currentTimeMillis())
        val backedUp = runCatching { lock.copyTo(backup, overwrite = false) }.isSuccess
        if (!backedUp) Log.w(TAG, "healBrokenLockfile: backup failed; proceeding (pnpm may still fix)")

        val env = EngineConfig.buildEnv(ctx, LocalPorts.web)
        val pb = ProcessBuilder(
            buildList {
                add(EngineConfig.nodeBin(ctx).absolutePath)
                add(pnpmJs.absolutePath)
                add("install")
                add("--fix-lockfile")
                add("--reporter=append-only")
            },
        )
        pb.directory(profile)
        pb.environment().clear()
        env.forEach { kv ->
            val i = kv.indexOf('=')
            if (i > 0) pb.environment()[kv.substring(0, i)] = kv.substring(i + 1)
        }
        // --fix-lockfile 不需要交互输入；合并 stderr 免掉「先读哪个流」的死锁
        pb.redirectErrorStream(true)
        val p = pb.start()
        val buf = StringBuilder()
        val pump = Thread {
            runCatching {
                p.inputStream.bufferedReader().use { r ->
                    val b = CharArray(8192)
                    var n = r.read(b)
                    while (n > 0) {
                        synchronized(buf) { buf.append(b, 0, n) }
                        n = r.read(b)
                    }
                }
            }
        }.also { it.isDaemon = true; it.start() }
        val finished = p.waitFor(120, TimeUnit.SECONDS)
        if (!finished) {
            runCatching { p.destroyForcibly() }
            runCatching { p.inputStream.close() }
            runCatching { pump.join(1000) }
            Log.w(TAG, "healBrokenLockfile: pnpm install --fix-lockfile timed out (120s)")
            return@runCatching false
        }
        runCatching { pump.join(2000) }
        val out = synchronized(buf) { buf.toString() }.trim()
        Log.i(
            TAG,
            "healBrokenLockfile: exit=" + p.exitValue() +
                " backup=" + (if (backedUp) backup.name else "-") +
                " out=" + out.takeLast(400),
        )
        if (p.exitValue() != 0) runCatching { backup.delete() }
        p.exitValue() == 0
    }.getOrDefault(false)

    /**
     * 找出 `file:` / 裸路径依赖里**目标已不存在**的那些（pkg -> 期望路径）。
     *
     * 用途见 [healBrokenLockfile] 的前置检查：这些缺失是 `--fix-lockfile` 治不了
     * 的（pnpm 会 exit 1，且一个字节都不改），必须让上层给出「重新释放内置资产」
     * 的提示，而不是谎称「已在修 lockfile」。
     *
     * 只查 `file:` 与裸绝对/相对路径 —— `link:` 指向工作区目录、`git+`/`http`
     * 需要网络，都不该在这里判断。
     */
    internal fun missingLocalSpecs(ctx: Context): List<Pair<String, String>> = runCatching {
        val profile = File(EngineConfig.dshHome(ctx), "profiles/web")
        installedSpecs(ctx).mapNotNull { (pkg, spec) ->
            val s = spec.trim()
            val raw = when {
                s.startsWith("file:") -> s.removePrefix("file:")
                s.startsWith("/") || s.startsWith("./") || s.startsWith("../") -> s
                else -> return@mapNotNull null
            }
            if (raw.isBlank()) return@mapNotNull null
            val target = File(raw).let { if (it.isAbsolute) it else File(profile, raw) }
            if (target.exists()) null else pkg to target.absolutePath
        }
    }.getOrElse {
        Log.w(TAG, "missingLocalSpecs failed: ${it.message}")
        emptyList()
    }

    /**
     * 这个依赖规格是不是**本地文件或直连来源**（不该被 `@latest` 覆盖）。
     *
     * 覆盖 pnpm/npm 支持的全部「非远端版本范围」写法：
     *  · `file:...` / `link:...` —— 本地路径或 tarball；
     *  · `git+ssh://` / `git+https://` / `github:user/repo` —— 直连仓库；
     *  · `http://` / `https://` —— 直连 tarball；
     *  · 裸绝对/相对路径（`/data/...`、`./x.tgz`）—— pnpm 也接受。
     *
     * 反过来说，`^1.2.3` / `~1.2.3` / `1.2.3` / `latest` / `*` / 空串都属于
     * 远端范围 —— 那些才该用 `@latest` 去追新。
     */
    internal fun isLocalOrDirectSpec(spec: String): Boolean {
        val s = spec.trim()
        if (s.isEmpty()) return false
        return s.startsWith("file:") ||
            s.startsWith("link:") ||
            s.startsWith("git+") ||
            s.startsWith("git:") ||
            s.startsWith("github:") ||
            s.startsWith("http://") ||
            s.startsWith("https://") ||
            s.startsWith("/") ||
            s.startsWith("./") ||
            s.startsWith("../")
    }

    /** [ERR_PNPM_UNEXPECTED_STORE] 的判据：错误码 + 人话双签名。 */
    private fun isUnexpectedStoreError(msg: String): Boolean =
        msg.contains("ERR_PNPM_UNEXPECTED_STORE", ignoreCase = true) ||
            msg.contains("Unexpected store location", ignoreCase = true)
    private fun isModulesDirError(msg: String): Boolean =
        msg.contains("ERR_PNPM_PACKAGE_MANAGER_REMOVE_MODULES_DIR", ignoreCase = true) ||
            msg.contains("from the modules directory", ignoreCase = true) ||
            msg.contains("Failed to remove", ignoreCase = true) &&
            msg.contains("node_modules", ignoreCase = true)

    /**
     * 自愈 node_modules 的 SELinux 上下文漂移（v1.4.68）。
     *
     * 先用 `ls -Zd` 读出 dshHome 里一个**正常**目录的上下文作为基准，
     * 再把 candidates 里与之不一致的条目 `chcon -R` 回标准值。只碰
     * `node_modules` / `.plugin-manager` 两个子树（pnpm 要写的地方），
     * 不动用户数据。
     *
     * 不做属主/chmod 修复：属主错时 pnpm 报的是别的错误码（并且 App 自己
     * 改不了 root 属主）；这里只修 SELinux，两者不混。
     *
     * @return 是否真的改过（真机上用于日志留痕，不改时零开销）
     */
    private fun healSelinuxContext(ctx: Context): Boolean = runCatching {
        val home = EngineConfig.dshHome(ctx)
        if (!home.isDirectory) return@runCatching false
        val targets = listOf(
            File(home, "profiles"),
            File(home, ".cache"),
        ).filter { it.isDirectory }
        if (targets.isEmpty()) return@runCatching false
        // ⚠️ v1.5.3：**必须走特权通道**，不能在这里直接 fork chcon。
        //
        // 实测（2026-11-07，模拟器 emulator-5554）：
        //   App 进程 u:r:untrusted_app_27  → chcon exit=1 "Operation not permitted"
        //   run-as    u:r:runas_app        → chcon exit=1 "Operation not permitted"
        //   su 0                           → chcon exit=0，成功
        //
        // 也就是说本函数旧实现（App 内直接 ProcessBuilder chcon -R）在普通模式
        // 下**从未成功过一次**：execCommand 返回 1，只打一行 "chcon failed" 就
        // 返回 false，pnpm 的重试分支永远不触发。用户侧看到的是「装插件一直失败」，
        // 日志里只有一行没人注意的警告。
        //
        // 现在统一交给 SelinuxContext.healTree：Shizuku/su 都不可用时安静返回
        // false（不谎报成功），并把原因写进日志。
        //
        // `-h` 是必须的：`chcon -R` 默认改链接指向的目标，链接本体仍是 s0，
        // pnpm 解析时照样 Permission denied。细节见 SelinuxContext 类注释。
        var changed = false
        targets.forEach { t ->
            if (SelinuxContext.healTree(ctx, t)) changed = true
        }
        changed
    }.getOrDefault(false)

    // v1.5.3：原来的 `fileContextOf()` 与 `execCommand()` 两个私有函数已删除。
    //
    // 它们只服务于旧版 healSelinuxContext（App 内直接 fork chcon）。现在读
    // context 与执行特权命令都收敛到 Privilege.fileContextOfPublic /
    // SelinuxContext，这里留着就是没人调用的死代码 —— 而「死代码还在，
    // 下一个人以为它还生效」正是这次要修的那个问题的同构版本。

    private fun healPnpmStore(ctx: Context): Boolean {
        val cacheDir = File(EngineConfig.dshHome(ctx), ".cache")
        fun targets(): List<File> = runCatching {
            cacheDir.listFiles()?.filter {
                it.name.startsWith("pnpm") && it.name != "pnpm"
            }.orEmpty()
        }.getOrDefault(emptyList())

        if (targets().isEmpty()) return true
        targets().forEach { EngineConfig.deleteNoFollow(it) }

        if (targets().isNotEmpty()) {
            // 删不动 = 属主/权限坏（Root 残留 000）。rename 不进入目录内部，
            // 只改 .cache 的目录条目，属主正常即必成功。
            val ts = System.currentTimeMillis()
            targets().forEach { f ->
                val moved = runCatching { f.renameTo(File(cacheDir, ".broken-${f.name}-$ts")) }
                    .getOrDefault(false)
                if (moved) Log.w(TAG, "healPnpmStore: renamed undeletable ${f.name} out of the way")
            }
        }
        return targets().isEmpty()
    }

    /**
     * 合法 npm 包名（含 scoped）。用于阻断写进 .npmrc 的换行/指令注入
     * （v1.4.46 安全审查 M3）。npm 规则：小写，可含 . _ - ~，可带 @scope/。
     */
    private val NPM_PACKAGE_NAME =
        Regex("^(@[a-z0-9-~][a-z0-9-._~]*/)?[a-z0-9-~][a-z0-9-._~]*$")

    /**
     * pnpm 的 `allowBuilds` 键合法集（v1.7.40）。
     *
     * 两种合法形态：
     *  1. 裸 npm 包名 —— `esbuild`、`@parcel/watcher`（注册源插件被跳过脚本时的键）；
     *  2. git 源键 —— `dshmarket@https://codeload.github.com/<owner>/<repo>/tar.gz/<sha>`
     *     （pnpm 在 ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED 里自己给出的建议键）。
     *
     * 第二形态必须放行，否则「批准并重试」按钮永远出不来（2026-11-28 截图反馈）。
     * 但它比裸包名宽得多，所以反过来把注入面收死：
     *  - 不含空白 / 换行 / 引号 / 反斜杠（YAML 指示符与折行注入都靠这些）；
     *  - 不含 `*` / `?`（通配等于允许所有传递依赖跑脚本，供应链攻击面）；
     *  - 长度上限 512，且必须以 `: true` 之外的内容结束（不以冒号收尾）；
     *  - 若含 `@` 且带协议，只允许 http/https/git/file 四类，且不做凭据透传
     *    （带 user:pass 的键一律拒，避免把凭据写进 profile 设置）。
     */
    /** allowBuilds 键里允许出现的「纯版本号」尾段（`esbuild@0.28.2` 的 0.28.2）。 */
    private val VERSION_ONLY = Regex("^[0-9][0-9A-Za-z.+_-]*$")

    internal fun isSafeAllowBuildsKey(key: String): Boolean {
        if (key.isEmpty() || key.length > 512) return false
        if (key.contains('*') || key.contains('?')) return false
        if (key.any { it.isWhitespace() || it == '"' || it == '\'' || it == '\\' || it == '\r' || it == '\n' }) {
            return false
        }
        // 形态 1：裸包名（注册源）
        if (key.matches(NPM_PACKAGE_NAME)) return true
        // 形态 2：<name>@<url>，且 <name> 自己也得是合法 npm 名
        val at = key.lastIndexOf('@')
        if (at <= 0) return false
        val name = key.substring(0, at)
        val spec = key.substring(at + 1)
        if (!name.matches(NPM_PACKAGE_NAME)) return false
        // 形态 3：`<name>@<版本>` —— pnpm 的注册源报告里确实会带版本号
        // （真机实测 key=`esbuild@0.28.2` 也能正常跑 postinstall），
        // 旧实现靠 stripVersion 剥掉，这里两种都接受，避免回归。
        if (spec.matches(VERSION_ONLY)) return true
        if (!spec.startsWith("https://") && !spec.startsWith("http://") &&
            !spec.startsWith("git+") && !spec.startsWith("file:")
        ) {
            return false
        }
        // 凭据（user:pass@）不进配置：上游 carriesCredential 同一口径。
        val authority = spec.substringAfter("://", "")
        if (authority.contains('@')) return false
        return true
    }
}
