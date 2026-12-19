package app.dsh.mobile.engine

import android.util.Log
import app.dsh.mobile.pet.PetBridgeServer
import java.io.File
import java.nio.file.Files

/**
 * 引擎静态配置与目录拓扑。
 *
 * 目录约定（全部位于 app 私有存储内，targetSdk 28 下可执行）：
 *   filesDir/
 *     engine/          运行时根（node + node_modules，升级时整体替换）
 *       bin/node       bionic 编译的 Node 二进制（Termux 构建产物）
 *       lib/           动态库（libuv/openssl 等）
 *     dsh-home/        $DSH_HOME（凭证、会话、配置）
 *     workspaces/      默认工作区根
 *     tmp/             TMPDIR
 *
 * 升级引擎时绝不能触碰 dsh-home 与 workspaces —— 会话数据是用户资产。
 */
object EngineConfig {

    const val HEALTH_TIMEOUT_MS = 45_000L
    /**
     * 健康轮询间隔。
     *
     * 从 500ms 降到 100ms：容器引擎从 spawn 到 HTTP 就绪实测只有 **1.5 秒**，
     * 500ms 的轮询粒度意味着平均白等 250ms、最坏白等 500ms —— 这占了
     * 「spawn → healthy」这段的 1/3。轮询本身只是一次 loopback connect，
     * 100ms 一次的开销可以忽略（实测引擎就绪时刻的抖动比这可观测误差还大）。
     *
     * ⚠️ 不要为了「更准」降到 10ms 级：那会让 IO 线程里出现持续 connect 风暴，
     * 反而拖慢引擎自己的启动（它也要抢 CPU）。
     */
    const val HEALTH_INTERVAL_MS = 100L

    /** web listen 后的稳定观察窗：挺过此窗才判定 Healthy 并快照 last-good */
    const val STABLE_WINDOW_MS = 3_000L

    /** 崩溃退避序列（毫秒），连续健康后重置 */
    val BACKOFF_STEPS = longArrayOf(2_000, 4_000, 8_000, 16_000, 32_000)
    // 必须 > guardian 两阶段所需（5 回滚 + 5 归档 = 10 次连续真死），
    // 否则第 8 次就进 Failed 停机、安全模式在数学上永远无法触发（实测事故）
    const val MAX_RESTART = 14

    /**
     * 端口冲突自动清场的最大连续次数（v1.3.1）。
     *
     * 端口被**我们的**孤儿引擎占用时，清场后即可恢复，通常一次足够；但若端口被
     * 完全无关的进程（用户自己跑的、别的 app 的）永久占用，清场永远不会成功 ——
     * 那时必须放行走正常退避与 State.Failed，让用户看到明确错误，
     * 而不是绕过 MAX_RESTART 无声地无限重试。
     */
    const val MAX_PORT_RECLAIMS = 8

    /**
     * 插件自动隔离触发的重启总次数上限（v1.4.9）。
     *
     * ## 为什么必须单独设限（用户反馈「等几十分钟引擎都准备不好」）
     *
     * 插件探针报 degraded 时会摘掉一个第三方插件并重启引擎。这条路径旧实现：
     *   · `backoffIndex = 0`（重置退避额度）
     *   · 且不计入 `MAX_RESTART`
     *   · 且当轮**没有 delay**，直接进下一次 spawn
     *
     * 于是「摘插件 → 重启 → 再报告 degraded → 再摘」可以远比 14 次更多轮。
     * 每轮成本 = 45s 健康检查 + 20s 探针等待 + 引擎自身启动时间，20 轮就 30 分钟以上。
     *
     * 更要紧的是 v1.4.7 的一个 bug 让探针**稳定误报** degraded（把已被 disabled 的
     * `directory-picker` 行拿去比对 browse 包名）—— 对这类用户，本来自愈的路径
     * 变成了稳定失败循环。
     *
     * 设为 3：与 `PluginRecovery.MAX_ATTEMPTS` 对齐（摘 3 个插件足够覆盖
     * 「多个坏插件」的真实场景），超过就停在 degraded 可用状态，等用户处置。
     */
    const val MAX_PLUGIN_RECOVERY_RESTARTS = 3

    /**
     * 一次「用户可见的启动」总时限（v1.4.9）。
     *
     * 用户按下启动/打开 App 后，超过这个时间还没进入 Healthy/SafeMode/Failed 的
     * 任一可见状态，就主动收敛为 Failed 并给出可操作提示，而不是继续在后台重试。
     *
     * ## 为什么需要它（用户反馈「等几十分钟引擎都准备不好」）
     *
     * 各层自愈（端口清场、插件隔离、guardian 回滚、退避重启）都有独立边界，但
     * **组合起来没有总预算**。真实用户遇到的组合：探针稳定报 degraded（v1.4.7 bug）
     * + 每次重启都要完整跑一遍 45s 健康检查 —— 单轮 ~70s，20 轮就是 23 分钟。
     * 期间界面一直停在「正在准备运行环境」，没有任何错误可看。
     *
     * 5 分钟是「还能接受、但已经明显不正常」的分界：低端设备首次冷启动含解压
     * 实测可达 55s（模拟器），到 5 分钟必然是某个循环在空转。
     */
    const val BOOT_WALL_CLOCK_BUDGET_MS = 5 * 60_000L

    fun engineRoot(ctx: android.content.Context): File =
        File(ctx.filesDir, "engine").apply { mkdirs() }

    fun nodeBin(ctx: android.content.Context): File =
        File(engineRoot(ctx), "bin/node")

    fun dshEntry(ctx: android.content.Context): File =
        File(engineRoot(ctx), "lib/node_modules/@deepseek-ai/dsh/lib/bin.js")

    /**
     * 内置 SSH 远程工作区插件（@xiaopb/dsh-hardssh）的包名。
     *
     * v0.2.11 起 XiaoPb fork 的 npm 包名由 @tiphareth/dsh-hardssh 改为
     * @xiaopb/dsh-hardssh；旧名字只用于识别用户自己装过的历史插件，避免
     * 内置层与用户 bundle 同时插入同一组 hardssh 行。
     *
     * 插件由 CI 从 GitHub 固定 ref 构建，作为 runtime.zip 的一部分躺在引擎目录
     * （`lib/node_modules`）里，因此与引擎同版本、同生命周期：升级 runtime 即
     * 升级插件，而 profiles / sessions 等用户数据不受影响。
     */
    const val SSH_PLUGIN_PACKAGE = "@xiaopb/dsh-hardssh"

    /** 旧 fork / 上游包名，仅用于 profile 让位判断。 */
    const val LEGACY_SSH_PLUGIN_PACKAGE = "@tiphareth/dsh-hardssh"

    fun sshPluginDir(ctx: android.content.Context): File =
        File(engineRoot(ctx), "lib/node_modules/$SSH_PLUGIN_PACKAGE")

    /**
     * 让内置 SSH 插件能被 web profile 解析，并返回它的 patch 层文件；不可用时返回 null。
     *
     * ## 为什么需要一条符号链接
     * dsh 的 Loader 以 profile 目录为 baseUrl 解析插件名（Node 的父目录
     * node_modules 查找）。内置插件在 `engine/lib/node_modules`，不在 profile 的
     * 查找链上；在 `$DSH_HOME/profiles/node_modules/@xiaopb/dsh-hardssh` 放一条
     * 指向引擎目录的链接，既让 patch 里的 `@xiaopb/dsh-hardssh` / `/fs` /
     * `/subprocess` 三个名字可解析，又不复制文件 —— runtime 升级后链接自动指向
     * 新版本。
     *
     * ## 为什么不写 profile 的 dsh.profile.bundles
     * bundle 是「用户安装」语义（插件管理器按它升级/卸载），而这是随 APK 发布的
     * 内置能力。App 在启动参数里追加插件自己的 patch 层（repeatable `--patch`），
     * 启用/停用只影响本次启动，不改写用户 profile。用户自己用社区插件中心装过
     * 同名插件时则让位给 bundle —— 否则同一组 insert 行会被应用两次（重复 id、
     * 服务冲突）。
     *
     * ## 失败即降级
     * 链接创建失败（个别 ROM 的文件系统限制）时返回 null：SSH 能力不启用，但引擎
     * 与其它功能照常启动。内置能力绝不能让整个引擎起不来。
     */
    fun ensureBundledSshPlugin(ctx: android.content.Context): File? {
        val pkg = sshPluginDir(ctx)
        val patch = File(pkg, "cordis.patch.yml")
        if (!File(pkg, "lib/index.js").isFile || !patch.isFile) {
            Log.w(TAG, "bundled ssh plugin missing at ${pkg.absolutePath}; ssh workspace disabled")
            return null
        }
        val profileModules = File(dshHome(ctx), "profiles/node_modules")
        cleanupLegacySshLink(ctx, profileModules)
        if (profileManagesSshPlugin(ctx)) {
            Log.i(TAG, "ssh plugin is managed by the web profile bundle; built-in patch layer skipped")
            return null
        }
        val link = File(profileModules, SSH_PLUGIN_PACKAGE)
        val ok = runCatching {
            link.parentFile?.mkdirs()
            if (Files.isSymbolicLink(link.toPath())) {
                val target = runCatching { Files.readSymbolicLink(link.toPath()) }.getOrNull()
                val same = target != null && runCatching {
                    File(target.toString()).canonicalFile == pkg.canonicalFile
                }.getOrDefault(false)
                if (same) return@runCatching true
                Files.delete(link.toPath())   // 旧引擎路径 / 失效目标
            } else if (link.exists()) {
                // 不是本层创建的实体目录：可能来自手工安装，绝不覆盖用户文件。
                Log.w(TAG, "ssh plugin link path is occupied by a real directory: ${link.absolutePath}")
                return@runCatching false
            }
            Files.createSymbolicLink(link.toPath(), pkg.toPath())
            File(link, "lib/index.js").isFile
        }.getOrElse { e ->
            Log.w(TAG, "ssh plugin link failed: ${e::class.simpleName}: ${e.message}")
            false
        }
        if (!ok) {
            Log.w(TAG, "bundled ssh plugin present but not resolvable from the web profile")
            return null
        }
        Log.i(TAG, "bundled ssh plugin enabled: ${pkg.absolutePath}")
        return patch
    }

    /**
     * 清掉旧版 App 创建的 @tiphareth/dsh-hardssh 内置链接。
     *
     * 只删「指向 engine 目录内的符号链接」，不碰用户自己安装的实体目录或外部链接；
     * 否则升级到新包名后，旧链接仍可能让 profileManagesSshPlugin 误判为
     * 「用户已管理」而跳过新内置层。
     */
    private fun cleanupLegacySshLink(ctx: android.content.Context, profileModules: File) {
        val legacy = File(profileModules, LEGACY_SSH_PLUGIN_PACKAGE)
        if (!Files.isSymbolicLink(legacy.toPath())) return
        val target = runCatching { Files.readSymbolicLink(legacy.toPath()) }.getOrNull() ?: return
        val targetFile = if (target.isAbsolute) target.toFile() else File(profileModules, target.toString())
        val engine = engineRoot(ctx)
        val isOurs = runCatching {
            targetFile.canonicalPath.startsWith(engine.canonicalPath + File.separator)
        }.getOrDefault(false)
        if (isOurs) {
            runCatching { Files.delete(legacy.toPath()) }
                .onFailure { Log.w(TAG, "legacy ssh link cleanup failed: ${it.message}") }
        }
    }

    /**
     * profile 是否已经自己管理了 SSH 插件（社区插件中心安装）。
     *
     * 只看真正会生效的 bundle 列表与 profile 本地 node_modules：dependencies 里
     * 残留但没进 bundles 的情况不算（那种状态下 dsh 不会应用插件的 patch 层）。
     */
    private fun profileManagesSshPlugin(ctx: android.content.Context): Boolean = runCatching {
        val profileDir = File(dshHome(ctx), "profiles/web")
        val managed = setOf(SSH_PLUGIN_PACKAGE, LEGACY_SSH_PLUGIN_PACKAGE)
        val manifest = File(profileDir, "package.json")
        if (manifest.isFile) {
            val bundles = org.json.JSONObject(manifest.readText())
                .optJSONObject("dsh")?.optJSONObject("profile")?.optJSONArray("bundles")
            if (bundles != null &&
                (0 until bundles.length()).any { bundles.optString(it) in managed }
            ) {
                return@runCatching true
            }
        }
        managed.any { File(File(profileDir, "node_modules"), it).isDirectory }
    }.getOrDefault(false)

    /**
     * 用户数据根（v1.2.99）：**放在公开目录**，卸载重装不丢。
     *
     * ## 为什么外置
     * 原先 dsh-home / workspaces 都在 `filesDir`（应用私有）——**卸载即删**。
     * 用户重装、换机、清数据都会丢掉全部会话与配置，这是最痛的体验问题
     * （同类项目 DSHA 的卖点之一就是「卸载重装数据不丢」）。
     *
     * ## 做法
     * 真实数据放外部存储的 `Android/data/<pkg>/files/dshdata`（文件管理器可见、可备份），
     * 私有目录留**符号链接**指向它 —— 引擎代码与既有路径完全不用改。
     *
     * ## 兼容
     * - 已有私有目录数据：首次调用时**迁移**到公开目录（先复制校验再删旧）
     * - 无法创建（如未授予存储权限、Documents 不可写）：**静默回退**私有目录，
     *   功能不受影响（只是卸载会丢），并在日志说明
     */
    /**
     * 目录是否**真正可用**（写 + 读回 + 列目录三步，v1.2.101）。
     *
     * ## 为什么不能只看 canWrite()
     * Android 11+ 的 FUSE（scoped storage）下，`canWrite()` 对某些路径返回 true，
     * 而实际 `listFiles()` / 读取会被拒绝 —— 实测（模拟器）：
     *   `canWrite()=true` 但 `ls /storage/emulated/0/Android/data/<pkg>/files/` → Permission denied
     * 只看 canWrite 就采用该目录，会造成「报告成功、实际读不到」的静默失败
     * （主人实测：悬浮条永远空白且无任何错误日志）。
     */
    /**
     * 目录是否真的能被引擎**长期**使用。
     *
     * ## 为什么不能只看 canWrite()
     * Android 11+ 的 FUSE（scoped storage）下，`canWrite()` 对某些路径返回 true，
     * 而实际 `listFiles()` / 读取会被拒绝 —— 实测（模拟器）：
     *   `canWrite()=true` 但 `ls /storage/emulated/0/Android/data/<pkg>/files/` → Permission denied
     * 只看 canWrite 就采用该目录，会造成「报告成功、实际读不到」的静默失败
     * （主人实测：悬浮条永远空白且无任何错误日志）。
     *
     * ## 为什么还要多查一步（v1.4.0，issue #25 后续）
     * 「写入→读回→删除」只验证了**自己刚创建的那个文件**。Android 的共享存储上
     * 这远远不够：
     *
     *   · 探针文件由本进程创建，SELinux 允许自己读写它；
     *   · 但目录里**别的应用/媒体扫描器创建的条目**属 media_rw 或其它 uid，
     *     父目录的读权限在 SELinux 层被拒绝 → `readdir()` 返回 EACCES。
     *
     * 实测（Android 16 模拟器，MANAGE_EXTERNAL_STORAGE 未授予）：
     * ```
     * publicDataRoot probe: docs=true storageManager=false   ← 探针假阳性
     * externalise workspaces: pub=/storage/emulated/0/Documents/dshdata/workspaces
     * $ ls files/dsh-home/workspaces/  → Permission denied    ← 引擎实际用不了
     * ```
     * 后果就是用户看到的两条症状：文件预览「文件资源服务不可用」（stat 失败），
     * 目录反复刷新（每次列举都抛错后重试）。
     *
     * 修法：**有 MANAGE_EXTERNAL_STORAGE 才认 Documents**。这是系统层面的布尔事实，
     * 不依赖任何探针推断；未授权时直接回退 app 专属外部目录（零权限、稳定可用，
     * 代价只是卸载会清除）。另外保留原有的写读探针，作为授权后仍不可用
     * （volume 未挂载、被其它策略拦截）的兜底。
     *
     * @param requireManager true 时，未获「所有文件访问」直接判否（共享存储用）
     */
    private fun isDirUsable(dir: File, requireManager: Boolean = false): Boolean = runCatching {
        if (requireManager) {
            val isManager = android.os.Build.VERSION.SDK_INT >= 30 &&
                android.os.Environment.isExternalStorageManager()
            if (!isManager) return@runCatching false
        }
        // ⚠️ 探针文件名必须**唯一**。
        // 旧实现固定用 ".dsh-probe"：`publicDataRoot()` 会被 `externaliseSubdir`（启动时）
        // 与 `userDataLocation()`（设置页每次刷新文案）等多处调用，彼此可能并发；
        // 两个探测撞在同一文件名上时，A 刚 writeText，B 就 delete 掉再读 →
        // A 的 readText() 抛 FileNotFoundException → runCatching 兜成 false →
        // 明明可用的目录被判成「不可用」，于是工作区被回退到私有目录，
        // 表现就是「有时候工作区选择突然不可用」且没有任何明确日志。
        // 加进 pid + 纳秒时间戳后各探测互不干扰。
        val tag = "${android.os.Process.myPid()}-${System.nanoTime()}"
        val probe = File(dir, ".dsh-probe-$tag")
        var ok = false
        try {
            probe.writeText("ok")
            val readBack = probe.readText() == "ok"
            // 列目录也要能过（有些路径允许创建文件但拒绝枚举）
            ok = readBack && dir.list() != null
        } finally {
            // 无论成功失败都清理，避免中断时在用户可见目录留下垃圾文件
            runCatching { if (probe.exists()) probe.delete() }
        }
        ok
    }.getOrDefault(false)

    private fun publicDataRoot(ctx: android.content.Context): File? = runCatching {
        // ⚠️ v1.2.110：**Documents 升为首选**（用户反馈：卸载重装后对话无法恢复）。
        // 旧首选 `Android/data/<pkg>/files` 在**卸载时被系统清除**：覆盖升级数据在，
        // 卸载重装全丢 —— 已有人实际遇到。`Documents/` 是共享存储，卸载后保留。
        // 代价是需要 MANAGE_EXTERNAL_STORAGE（设置页「权限中心」可授）；未授权时
        // 探针失败自动回退 app external（至少保证覆盖升级不丢数据）。
        //
        // 探针为什么必须用「写入→读回→列目录」三步（isDirUsable）而不是 canWrite：
        // Android 11+ 的 FUSE（scoped storage）下 canWrite() 可能返回 true 而实际
        // list()/读取被拒（文件属 media_rw 组、mode 660）—— 历史踩坑两次：
        // 软链建了、App 却读不到，会话文件找不到、悬浮条空白，且无任何错误日志。
        val docs = File(android.os.Environment.getExternalStorageDirectory(), "Documents/dshdata")
        // 诊断（v1.2.110）：记录存储管理权限的真实状态与探针结果，便于确认
        // 「用户已授权却仍不可用」是权限没生效还是探针误判。
        val manager = android.os.Build.VERSION.SDK_INT >= 30 &&
            android.os.Environment.isExternalStorageManager()
        val docsProbe = runCatching {
            // ⚠️ v1.4.0（issue #25 后续）：Documents 是**共享存储**，必须要求
            // MANAGE_EXTERNAL_STORAGE。此前只跑写读探针，在未授权的设备上会出现
            // 假阳性：探针文件是自己创建的、SELinux 允许，于是判为可用并建软链；
            // 但引擎真正 readdir/stat 别人创建的条目时被拒 → 文件面板「资源服务
            // 不可用」、目录反复刷新（Android 16 模拟器实测，storageManager=false
            // 时 docsProbe 仍为 true）。权限是系统事实，不该由探针推断。
            (docs.exists() || docs.mkdirs()) && isDirUsable(docs, requireManager = true)
        }.getOrDefault(false)
        Log.i(TAG, "publicDataRoot probe: docs=$docsProbe storageManager=$manager mkdirs=${runCatching { docs.mkdirs() }.getOrDefault(false)}")
        if (docsProbe) {
            Log.i(TAG, "publicDataRoot: ${docs.absolutePath} (Documents, survives uninstall)")
            return@runCatching docs
        }
        Log.w(TAG, "publicDataRoot: Documents unusable (grant All Files Access in Settings; storageManager=$manager), trying app external")

        // 回退：App 专属外部目录（零权限，但卸载清除）
        val ext = ctx.getExternalFilesDir(null)
        if (ext != null) {
            val root = File(ext, "dshdata")
            if ((root.exists() || root.mkdirs()) && isDirUsable(root)) {
                Log.i(TAG, "publicDataRoot: ${root.absolutePath} (app external, cleared on uninstall)")
                return@runCatching root
            }
            Log.w(TAG, "publicDataRoot: app external not readable (FUSE?)")
        }
        null
    }.getOrElse {
        Log.w(TAG, "publicDataRoot failed: ${it.message}")
        null
    }

    /**
     * 用户数据外置（v1.2.99）—— **选择性外置**，不是整个 DSH_HOME。
     *
     * ## 为什么不整体外置（实测踩坑两次）
     * 1. 最初用「私有目录留软链指向公开位置」→ 引擎起不来：dsh 的插件配置走
     *    `file://` URL 做 ESM 解析，**不跟随符号链接**，模块 id 对不上。
     * 2. 改成「DSH_HOME 直接指向公开目录」→ 仍然起不来：
     *
     *        credentials-local: .../.credentials.yaml is readable beyond its owner
     *        (mode 664); run "chmod 600 ..." before starting again
     *        at assertOwnerOnly (dsh-credentials-local/lib/index.js:104)
     *
     *    上游 `assertOwnerOnly` 强制凭证文件必须 0600（`mode & GROUP_OTHER_BITS == 0`），
     *    而 `Documents/` 是共享存储（sdcardfs/FUSE），**给不出 Unix 权限位** —— 必然失败。
     *
     * ## 现在的分工
     * | 内容 | 位置 | 理由 |
     * |---|---|---|
     * | `dsh-home/sessions/`（对话） | **公开** | 用户最在意、最需要备份/迁移 |
     * | `dsh-home/workspaces/`（工作区） | **公开** | 用户文件，文件管理器要能看 |
     * | `dsh-home/profiles/`（凭证+插件配置） | **私有** | 上游强制 0600，共享存储给不了 |
     *
     * DSH_HOME 仍在私有目录，只把内部的 sessions / workspaces 用**软链**指到公开位置。
     * 子目录软链不影响 `file://` 解析（只有 profiles 那棵树参与 ESM 解析，它原地不动）。
     */
    private fun externaliseSubdir(ctx: android.content.Context, name: String): Boolean {
        val priv = File(ctx.filesDir, "dsh-home/$name")
        val pubRoot = publicDataRoot(ctx) ?: run {
            // 无公开目录可用（未授权等）→ 若此前留过指向公开位置的软链，
            // 必须解开并恢复真实目录，否则引擎读到的是「权限拒绝」而非数据。
            //
            // ⚠️ 但「删链」会让用户看到数据消失 / 工作区选择不可用，属不可逆的
            // 用户可见故障。publicDataRoot() 为 null 可能只是**探针瞬态失败**
            // （刚开机 FUSE 未就绪、MediaProvider 正在索引、与并发探测撞名等），
            // 并不代表权限真的没了。所以只在「权限确实是系统层面缺失」时删链；
            // 仅仅是探针失败时保留软链 —— 链指向的目录若确实不可读，引擎报的
            // EACCES 是准确信息，比悄悄把用户数据「换没」要好得多。
            runCatching {
                if (Files.isSymbolicLink(priv.toPath())) {
                    val managerGranted = android.os.Build.VERSION.SDK_INT >= 30 &&
                        android.os.Environment.isExternalStorageManager()
                    if (managerGranted) {
                        Log.w(
                            TAG,
                            "$name: keeping symlink — public dir probe failed but " +
                                "All-Files-Access is granted (transient probe failure, not a permission loss)",
                        )
                    } else {
                        Log.w(TAG, "$name: removing stale symlink (All Files Access not granted)")
                        priv.delete()
                    }
                }
            }
            // 仅当私有目录不是软链（=没被上面保留）时才补建
            if (!runCatching { Files.isSymbolicLink(priv.toPath()) }.getOrDefault(false)) {
                priv.mkdirs()
            }
            return false
        }
        val pub = File(pubRoot, name)
        var isLink = runCatching { Files.isSymbolicLink(priv.toPath()) }.getOrDefault(false)
        // 诊断（v1.2.111）：迁移分支的选择依据一次打全，避免「sessions=false 无日志」再出现
        Log.i(
            TAG,
            "externalise $name: pub=${pub.absolutePath} link=$isLink privExists=${priv.exists()} privFiles=${runCatching { priv.list()?.size }.getOrNull()}",
        )

        // ⚠️ v1.2.110：pubRoot 变更（app external → Documents）后，软链还指向旧位置、
        // 数据也还躺在旧位置 —— 必须「重指向 + 搬数据」两步都做，否则会话继续写旧
        // 位置，卸载重装依然全丢（用户反馈「删了应用重新下回来对话无法恢复」）。
        // ① 重指向：软链目标与当前 pub 不一致 → 删旧软链重建（数据在目标目录里，删链不删数据）
        //
        // target/targetFile 提到 if 外层：后面的 legacy 迁移需要判断「链当前是否
        // 正指向 legacy 目录」——若在块内声明，外层不可见（编译错误）。
        val linkTarget = if (isLink) {
            runCatching { Files.readSymbolicLink(priv.toPath()).toString() }.getOrNull()
        } else null
        val targetFile = linkTarget?.let { File(it) }
        if (isLink) {
            val target = linkTarget
            // v1.4.0（issue #25 后续）：**目标存在但不可访问**同样要解开。
            // 旧版本在 MANAGE_EXTERNAL_STORAGE 未授予时把 Documents 判为可用并建链
            // （探针假阳性：只验证了自建文件），升级后权限依旧没给 → 链还在、目标读不了，
            // 引擎每条 readdir/stat 都 EACCES —— 用户看到的「文件资源服务不可用」
            // 与「目录反复刷新」正是这条链造成的。这里做升级自愈：目标不可用就删链。
            //
            // ⚠️ 但「删链」是不可逆的用户可见故障：链一删，sessions/workspaces 就指回
            // 私有目录，用户看到的是数据「消失」、工作区选择不可用。所以判据必须区分
            // 「真的不可用」与「这一刻抖动」：
            //   · 权限是系统事实：只有 MANAGE_EXTERNAL_STORAGE 确实没给，才立即删链；
            //   · 探针失败可能只是临时状态（刚开机 FUSE 未就绪、MediaProvider 正在索引、
            //     与并发探测撞名等）。此时复探一次，仍失败才删链。
            // 旧实现直接 `!isDirUsable(target)` 一次判死，正是「有时工作区突然不可用」
            // 且事后无法解释的来源之一。
            //
            // ⚠️⚠️ v1.4.6 关键修正（用户反复反馈「文件系统突然又不可用」）：
            // 上一版仍然会误删链，因为判据是「探针能否成功」，而探针本身不可靠 ——
            //   · `publicDataRoot()` **每次调用都重新探测**；某一刻抖动就会回退到
            //     app external，于是 pub 变了 → 目标"不一致" → 删链重建；
            //   · 结果软链指向 app external（里面没有数据），真数据还躺在 Documents，
            //     用户看到的就是「工作区/文件面板突然不可用」；
            //   · app external 还会被系统随时清理，等于数据悬空。
            //
            // 现在的原则变了：**目录存在就绝不删链刚从**。数据在不在由「目录是否
            // 存在」判断（廉价且稳定），能不能读写由引擎在真正访问时报错。
            // 探针只用于决定**是否新建**外置，不用于拆已有的链。
            // 目标目录是否真实存在（只 stat，不做写读探针 —— 后者在此处过于敏感）
            val targetExists = targetFile?.isDirectory == true
            // 路径是否与当前首选位置一致。不一致**不再等于要删链**：
            // 只要旧目标还能访问，就保留它（数据在那边）。
            val sameAsPreferred = target.equals(pub.absolutePath, ignoreCase = true)
            val stale = target == null || (!targetExists && !sameAsPreferred)
            if (target == null || stale) {
                Log.i(
                    TAG,
                    "$name: relink $target -> ${pub.absolutePath} " +
                        "(targetExists=$targetExists sameAsPreferred=$sameAsPreferred)",
                )
                runCatching { priv.delete() }
                isLink = false
            } else if (!sameAsPreferred && targetExists) {
                // 目标仍可用但不是当前首选：**保留**（数据在那里），只记诊断。
                // 强行重指会让用户数据"消失"，这是历史事故的根源。
                Log.w(
                    TAG,
                    "$name: keeping symlink to $target (reachable, differs from preferred " +
                        "${pub.absolutePath}); data stays where it is",
                )
            }
        }
        // ② 历史数据迁移：旧首选位置（app external）还有数据 → **逐文件合并**到新位置。
        //    ⚠️ 不能用 copyRecursively(overwrite=false)：目标已有同名文件时会**抛异常**中断。
        //    逐文件判断「目标不存在才补」，既保留目标里已有的（假定更新），又不丢源里独有的
        //    （实测场景：Documents 有 10-08 的旧会话、app external 有 10-09 的新会话，双份并存，
        //    合并后两者都在）。搬完核对「目标文件数 >= 源文件数」才删源；不满足保留源（不删）。
        val legacyRoot = legacyPublicRoot(ctx)
        if (legacyRoot != null && pubRoot.absolutePath != legacyRoot.absolutePath) {
            val legacy = File(legacyRoot, name)
            // ⚠️ v1.4.6（审查 A1）：软链**当前正指向 legacy** 时绝不能删 legacy。
            // 典型升级路径：用户刚授予「所有文件访问」→ Documents 可用 → 链还指向
            // app external → 迁移把数据复制过去后 deleteRecursively 掉 legacy，
            // 而链此刻仍指向它 → 本次启动拿到悬空链 → 引擎 readdir ENOENT →
            // 工作区/文件面板全部不可用。数据在 Documents 里，但这次就是坏的。
            val legacyIsActiveTarget = targetFile?.let {
                runCatching { it.canonicalPath }.getOrNull()
            } == runCatching { legacy.canonicalPath }.getOrNull()
            if (legacyIsActiveTarget) {
                Log.i(
                    TAG,
                    "$name: legacy dir is the active symlink target — copying but not deleting",
                )
            }
            if (legacy.exists() && legacy.list()?.isNotEmpty() == true) {
                runCatching {
                    var copied = 0
                    // 用 walkNoFollow：不跟随软链进入外部目录（审查 A6）——
                    // 旧实现会把链指向的外部内容整体复制进来，磁盘暴涨/ENOSPC。
                    legacy.walkTopDown().forEach { f ->
                        if (f.isFile && !isSymbolicLink(f)) {
                            val dst = File(pub, f.relativeTo(legacy).path)
                            if (!dst.exists()) {
                                dst.parentFile?.mkdirs()
                                f.copyTo(dst)
                                copied++
                            }
                        }
                    }
                    // 目录（含空目录）也要建出来，否则空工作区会被当成"迁移完成"后删掉
                    legacy.walkTopDown()
                        .filter { it != legacy && it.isDirectory && !isSymbolicLink(it) }
                        .forEach { File(pub, it.relativeTo(legacy).path).mkdirs() }
                    val missing = legacy.walkTopDown().any { f ->
                        f.isFile && !isSymbolicLink(f) && !File(pub, f.relativeTo(legacy).path).isFile
                    }
                    if (!missing && !legacyIsActiveTarget) {
                        deleteNoFollow(legacy)
                        Log.i(TAG, "migrated legacy $name -> ${pub.absolutePath} ($copied files)")
                    } else if (!missing) {
                        Log.i(
                            TAG,
                            "migrated legacy $name -> ${pub.absolutePath} ($copied files); " +
                                "kept legacy because the symlink still points at it",
                        )
                    } else {
                        Log.w(TAG, "legacy migration of $name incomplete; keeping legacy copy")
                    }
                }.onFailure { Log.w(TAG, "legacy migration of $name failed: ${it.message}") }
            }
        }

        // ⚠️ v1.2.159 修复「对话丢失」疑根：链接前做**真实读写探测**。
        // 日志里反复出现 `session-persistence-jsonl: EACCES scandir .../sessions`——
        // 指向外部存储（Documents/dshdata）的软链存在，但**引擎进程实际列目录被拒**
        // （Android 13+ 分区存储 / run-as 受限挂载等场景下 File 操作看似可用、真读写失败）
        // → 会话根本没持久化 → 用户重进应用对话全部丢失。
        // 探测失败 → 回退内部存储（不建软链、拆旧链），数据至少写在本机私有区。
        val pubWritable: Boolean = runCatching {
            // ⚠️ v1.2.159 真机取证（PLZ110）：以 app uid `ls <dir>` 报 Permission denied，
            // 但 **Java `File.list()` 在 FUSE 上对这种目录返回空数组而不是 null**（老坑），
            // 所以"list() != null"永远为真、探测形同虚设。
            // 改为**写入 + 列名字 + 读回**三步，用真实文件名验证（不依赖 null 语义）。
            val marker = ".dsh-probe-" + System.nanoTime()
            val pf = File(pub, marker)
            pf.writeText("ok")
            val names = pub.list()?.toList().orEmpty()
            val seen = names.contains(marker)
            val readBack = pf.isFile && pf.readText() == "ok"
            pf.delete()
            val ok = seen && readBack
            ok
        }.getOrDefault(false)
        if (!pubWritable) {
            // v1.2.159 实测取证（真机 PLZ110）：目录 drwxrws--- u0_a299 media_rw ——
            // **重装 app 后 uid 变了（安装 uid 会变），旧目录 770 直接拒绝新 uid**，
            // 于是引擎 scandir EACCES、会话永不落盘、重进应用对话全丢。
            // 先尝试**接管**：su 改属主/权限 + 清掉别的 uid 留下的不可读文件；
            // 不行再回退内部存储（数据至少留在本机私有区）。
            val q = "" + 34.toChar() + ""
            val suCmd = "chown -R " + android.os.Process.myUid() + ":" + android.os.Process.myUid() +
                " " + q + "$pub" + q +
                " 2>/dev/null; chmod -R u+rwX " + q + "$pub" + q +
                " 2>/dev/null; echo ok"
            val fixed = runCatching { Privilege.runSu(suCmd)?.contains("ok") == true }
                .getOrDefault(false)
            val retried = fixed && runCatching {
                val marker2 = ".dsh-probe-" + System.nanoTime()
                val pf2 = File(pub, marker2)
                pf2.writeText("ok")
                val ok = (pub.list()?.toList().orEmpty().contains(marker2)) &&
                    pf2.isFile && pf2.readText() == "ok"
                pf2.delete()
                ok
            }.getOrDefault(false)
            if (retried) {
                Log.w(TAG, "$name: took ownership of $pub (uid changed after reinstall) — external storage OK now")
            } else if (isLink && targetFile?.isDirectory == true) {
                // ⚠️⚠️ v1.4.6 关键修正（用户反复反馈「文件系统突然又不可用」）：
                // 上一版在这里直接 `priv.delete()` 拆链 —— 只要**这一次**写读探针失败
                // （FUSE 抖动、MediaProvider 正在索引、开机初期、系统存储瞬时繁忙），
                // 软链就被删掉，sessions/workspaces 指回空的私有目录。
                //
                // 用户看到的是：本来好好的对话/工作区，某次启动后突然全没了、
                // 工作区选择报 unavailable —— 而数据其实一直躺在共享存储里。
                // 重启几次后探针又成功，于是「有时好有时坏」，完全无法复现。
                //
                // 现在的原则：**链在、目标目录也在 → 绝不拆链**。
                // 探针失败只说明"这一刻写不进去"，不代表数据丢了；引擎真正读写时
                // 若仍然失败，它会自己报 EACCES —— 那是有日志、可诊断的失败，
                // 比我们悄悄把数据"变没"要好得多。
                Log.w(
                    TAG,
                    "$name: public storage probe failed but symlink target exists " +
                        "($targetFile) — keeping the link (transient failure, data is there)",
                )
            } else {
                Log.w(TAG, "$name: public storage NOT writable ($pub) — keeping data internal (no symlink)")
                runCatching { if (Files.isSymbolicLink(priv.toPath())) priv.delete() }
                priv.mkdirs()
                return false
            }
        }

        // 已就绪：软链在、目标在
        if (isLink && pub.exists()) return true

        // ---- 迁移：把私有目录的真实数据搬到公开位置 ----
        //
        // ⚠️ v1.2.100 二次修复（独立审查发现的数据丢失风险）：
        // 旧实现的条件是 `!pub.exists()`，且删 priv 前**不核对内容**。两条丢数据路径：
        //  ① 上次迁移中途失败（ENOSPC/IO）→ pub 残留部分数据、priv 仍是全量。
        //     下次启动：pub.exists() 为真 → 跳过迁移 → 直接删 priv → **全量数据没了**。
        //  ② 外置不可用期间回退到私有目录写入了新会话；存储恢复后 pub（旧数据）已存在
        //     → 跳过迁移 → 删 priv → **新会话连同删除**。
        // 现在：迁移前先合并、迁移后**核对条目数一致才删**，任何不一致都保留私有副本。
        val privHasData = !isLink && priv.exists() && priv.list()?.isNotEmpty() == true
        Log.i(TAG, "externalise $name: privHasData=$privHasData (list=${runCatching { priv.list()?.joinToString() }.getOrNull()})")
        if (privHasData) {
            runCatching {
                // ⚠️ v1.2.111：**逐文件合并**取代 copyRecursively(overwrite=false)。
                // 实测踩坑：pub 里已存在同名文件时 copyRecursively 抛
                // FileAlreadyExistsException 中断整次迁移 → sessions 整个不外置，
                // 数据留在私有目录（sessions=false）→ 卸载重装即丢。
                // 逐文件「目标不存在才补」：任何场景都能推进，pub 已有的保留（假定更新），
                // 缺的补上；最后按文件数核对，不满足才保留私有副本。
                pub.mkdirs()
                var copied = 0
                priv.walkTopDown().forEach { f ->
                    if (f.isFile && !isSymbolicLink(f)) {
                        val dst = File(pub, f.relativeTo(priv).path)
                        if (!dst.exists()) {
                            dst.parentFile?.mkdirs()
                            // ⚠️ 不能用 overwrite=true：Documents/FUSE 上「覆盖」= 先删目标，
                            // 而删除非本 app 创建的文件会失败 —— 实测抛
                            // FileAlreadyExistsException: Tried to overwrite the destination,
                            // but failed to delete it（迁移整体中断，sessions=false）。
                            // 已存在的视为已迁移：半途残留的文件由「缺的补上」补齐，
                            // 内容完整的不会被碰；pub 独有的文件（多外置过一次）保留。
                            f.copyTo(dst)
                            copied++
                        }
                    }
                }
                // 核对**按相对路径**（不能用文件总数：pub 原本自带文件会让总数恒 >= 源，
                // 掩盖漏拷；反过来 pub 文件多时又误判失败 —— 实测 `50 < 51` 就是这个）。
                // 正确的语义是：priv 的每个文件都必须落到 pub 对应的位置。
                val missing = priv.walkTopDown().any { f ->
                    f.isFile && !isSymbolicLink(f) && !File(pub, f.relativeTo(priv).path).isFile
                }
                if (missing) {
                    // 复制不全（磁盘满/权限）→ 保留私有目录，本次不外置
                    Log.w(TAG, "migration of $name incomplete; keeping private copy")
                    return false
                }
                deleteNoFollow(priv)
                Log.i(TAG, "migrated dsh-home/$name -> ${pub.absolutePath} ($copied files)")
            }.onFailure {
                Log.w(TAG, "migration of dsh-home/$name failed: ${it.message}", it)
                return false
            }
        }

        pub.mkdirs()
        return runCatching {
            // 只有确认 pub 可用、且私有目录已无未迁移数据时，才删私有目录并建链
            if (priv.exists() && !runCatching { Files.isSymbolicLink(priv.toPath()) }.getOrDefault(false)) {
                if (priv.list()?.isNotEmpty() == true) {
                    // 走到这里说明上面没搬（如 priv 为空但 pub 也刚建）——再核一次
                    val src = priv.walkTopDown().count()
                    val dst = pub.walkTopDown().count()
                    if (dst < src) {
                        Log.w(TAG, "$name: private dir still holds data ($src > $dst); not linking")
                        return false
                    }
                }
                deleteNoFollow(priv)
            }
            if (!priv.exists()) Files.createSymbolicLink(priv.toPath(), pub.toPath())
            Log.i(TAG, "dsh-home/$name -> ${pub.absolutePath} (symlink)")
            true
        }.getOrElse {
            Log.w(TAG, "symlink for dsh-home/$name failed: ${it.message}; using private")
            false
        }
    }

    /**
     * v1.2.110：旧首选外置位置（app external，卸载即被系统清除）。
     * 仅用于升级迁移检测 —— pubRoot 从它改为 Documents 后，把残留数据搬过去。
     */
    private fun legacyPublicRoot(ctx: android.content.Context): File? = runCatching {
        val ext = ctx.getExternalFilesDir(null) ?: return null
        val root = File(ext, "dshdata")
        if (root.isDirectory) root else null
    }.getOrNull()

    /**
     * 确保 sessions / workspaces 已外置（引擎启动前调用；幂等，可重复调用）。
     * profiles 保持私有 —— 见 [externaliseSubdir] 的说明。
     */
    fun ensureUserDataExternal(ctx: android.content.Context) {
        runCatching {
            File(ctx.filesDir, "dsh-home").mkdirs()
            val a = externaliseSubdir(ctx, "sessions")
            val b = externaliseSubdir(ctx, "workspaces")
            Log.i(TAG, "user data external: sessions=$a workspaces=$b")
        }.onFailure { Log.w(TAG, "externalise failed: ${it.message}") }
        // SSH 私钥目录（本次修复）：
        //   · 私有 $DSH_HOME/.ssh —— 表单“导入/生成”写入这里（0600）；
        //   · 公开数据根/ssh —— 供用户用文件管理器手动放 id_ed25519；
        //     hardssh 通过 DSH_ANDROID_USER_DATA/ssh 自动发现。
        runCatching {
            File(dshHome(ctx), ".ssh").mkdirs()
            publicDataRoot(ctx)?.let { pub ->
                File(pub, "ssh").mkdirs()
                Log.i(TAG, "ssh key dir: ${File(pub, "ssh").absolutePath}")
            }
        }.onFailure { Log.w(TAG, "ssh key dir setup failed: ${it.message}") }
        // 外置/迁移之后，引擎存的「工作区注册表」里可能还指向旧路径。
        // 不修的话 workspace 服务起不来 → 连锁导致 directoryPickerController 缺失，
        // 用户看到的正是「迁移完成后选工作区提示 unavailable」（v1.4.3 修复）。
        runCatching { healWorkspaceRegistry(ctx) }
            .onFailure { Log.w(TAG, "workspace registry heal failed: ${it.message}") }
        // 会话回收站自愈（v1.7.7）：旧版回收站建在 sessions/ 里，引擎扫描会话时会把
        // 它判成「corrupt session log」，进而 dsh-workspace 激活失败、工作区/会话/
        // 交付物三组插件全部 pending（真机事故见 SessionTrash 类注释）。这里把残留
        // 的 sessions/.trash-* 迁出去。没有旧目录时只做一次 listFiles，不影响启动。
        runCatching { SessionTrash.migrateLegacy(dshHome(ctx)) }
            .onFailure { Log.w(TAG, "session trash migrate failed: ${it.message}") }
    }

    /**
     * 安全遍历：**不跟随符号链接**。
     *
     * ## 为什么不能用 walkTopDown()
     * Kotlin 的 `walkTopDown()` 用 `File.isDirectory()` 决定是否进入子目录，而
     * `isDirectory()` **跟随软链**。工作区里出现软链是常态（AI 跑 npm/pnpm 会
     * 生成 `.bin` 软链、用户也可能手建）。由此产生三类真实故障：
     *
     *   · 迁移时穿过软链把**外部**内容复制进公开目录 → 磁盘暴涨 / ENOSPC；
     *   · `deleteRecursively()`（同样是跟随语义的 walkBottomUp + delete）会把
     *     软链**指向的外部文件逐个删掉** → 静默毁掉用户别处的数据；
     *   · 存在软链环时遍历无限加深 → OOM / 被系统杀，表现为「莫名崩溃」。
     *
     * 本函数只进入**真实目录**（`lstat` 语义），软链本身作为叶子返回，
     * 由调用方决定如何处理（复制链接本身 / 只 unlink 链接）。
     *
     * @param root 起始目录
     * @param maxEntries 最大访问条目数（防环与失控，超出即停止并记录）
     * @param onEntry 每个条目回调；`isLink=true` 表示该条目是符号链接
     * @param skipDir 返回 true 的真实目录既不回调、也不进入（如 node_modules）
     * @return false = 触及 [maxEntries] 上限、遍历不完整（数据导出必须据此报错，不能静默截断）
     */
    internal fun walkNoFollow(
        root: File,
        maxEntries: Int = 200_000,
        skipDir: (File) -> Boolean = { false },
        onEntry: (file: File, isLink: Boolean) -> Unit,
    ): Boolean {
        var visited = 0
        val stack = ArrayDeque<File>()
        if (root.isDirectory || isSymbolicLink(root)) stack.addLast(root)
        while (stack.isNotEmpty()) {
            val dir = stack.removeLast()
            val children = runCatching { dir.listFiles() }.getOrNull() ?: continue
            for (child in children) {
                if (++visited > maxEntries) {
                    Log.w(TAG, "walkNoFollow: entry cap ($maxEntries) reached under $root; stopping")
                    return false
                }
                val link = isSymbolicLink(child)
                if (!link && child.isDirectory && skipDir(child)) continue
                onEntry(child, link)
                // 只进入真实目录；软链目录不跟随（防穿越与环）
                if (!link && child.isDirectory) stack.addLast(child)
            }
        }
        return true
    }

    /** 是否是符号链接（不跟随）。 */
    internal fun isSymbolicLink(f: File): Boolean =
        runCatching { java.nio.file.Files.isSymbolicLink(f.toPath()) }.getOrDefault(false)

    /**
     * 安全删除：**绝不穿过软链删除目标内容**。
     *
     * `deleteRecursively()` 会跟随目录软链往下走 —— 在 `workspaces/` 含软链时
     * 等于把链指向的外部数据一起删了。这里只递归真实目录，软链仅删链接本身。
     */
    internal fun deleteNoFollow(root: File) {
        if (!root.exists() && !isSymbolicLink(root)) return
        walkNoFollow(root) { f, link ->
            if (link) runCatching { f.delete() }
        }
        // 由深到浅删目录（walkNoFollow 只报告子项，目录本身单独收尾）
        runCatching {
            root.walkBottomUp()
                .filter { it != root && !isSymbolicLink(it) && it.isDirectory && !isSymbolicLink(it) }
                .forEach { it.delete() }
        }
        runCatching { root.delete() }
    }

    /**
     * 容器视角路径 → 宿主路径（null = 不是容器拼写）。
     *
     * 与 [LinuxEngineLauncher.buildBinds] 的 bind 表同源，具体映射见 [GuestPaths]。
     * 公开是为了让 [ChatRecovery] 这类「把路径写回注册表」的代码用同一套规则 ——
     * 否则修好的条目会被会话恢复流程再写回去。
     */
    fun guestToHost(ctx: android.content.Context, path: String): String? =
        GuestPaths.toHost(path, dshHome(ctx), workspaces(ctx), engineRoot(ctx))

    /**
     * 修复 `storages/workspace.json` 里失效的工作区路径。
     *
     * ## 为什么需要（用户反馈：数据迁移完成后选择工作区提示 unavailable）
     * 引擎把工作区列表存在 `$DSH_HOME/storages/workspace.json`，每个工作区带绝对
     * `path`。而本应用为了「卸载不丢数据」会把 `workspaces/` 软链到公开目录
     * （Documents/dshdata 或 app external）；升级、授权变化、迁移都会让**软链
     * 目标变化**，但注册表里的绝对路径仍是旧值：
     *
     *   workspace.json:  "path": "/storage/emulated/0/Android/data/<pkg>/files/..."
     *   软链现在指向:     "/storage/emulated/0/Documents/dshdata/workspaces"
     *   → workspaceRegistry 解析失败 → workspace / storageDomain 起不来
     *   → directoryPickerController 缺失 → 选工作区直接报 unavailable
     *
     * 仅转换 [GuestPaths] 有明确映射且目标目录存在的路径，再合并重复登记。
     * 缺失的目录或仅在容器内可见的路径不能凭同名推断。0 表示没有可安全写回的改动。
     *
     * [FullRepair] 在引擎停止后调用，读写及解析失败必须传给其 runStep。
     * 冷启动由 [ensureUserDataExternal] 自行捕获异常。
     */
    fun healWorkspaceRegistryPublic(ctx: android.content.Context): Int = healWorkspaceRegistry(ctx)

    private fun healWorkspaceRegistry(ctx: android.content.Context): Int {
        val registry = File(ctx.filesDir, "dsh-home/storages/workspace.json")
        return healWorkspaceRegistry(registry, ::validateWorkspaceRegistryJson) { registryGuestPath(ctx, it) }
    }

    internal fun registryGuestPath(ctx: android.content.Context, path: String): String? {
        // workspaces(ctx) 和 engineRoot(ctx) 会建目录；修复时只读已有的 bind 目标。
        val home = File(ctx.filesDir, "dsh-home")
        val engine = File(ctx.filesDir, "engine")
        val legacy = File(home, "workspaces")
        val wsRoot by lazy {
            if (legacy.list()?.isNotEmpty() == true) {
                legacy
            } else if (android.os.Build.VERSION.SDK_INT >= 30 && android.os.Environment.isExternalStorageManager()) {
                File(android.os.Environment.getExternalStorageDirectory(), "Download/DSH MOBILE")
            } else {
                legacy
            }
        }
        return GuestPaths.toHost(path, home, wsRoot, engine)
    }

    // Android 的 JSONTokener 允许非标准语法，且同名键会被后值覆盖（包括整条会话列表）。
    private fun validateWorkspaceRegistryJson(text: String) {
        android.util.JsonReader(text.reader()).use { reader ->
            fun readValue(depth: Int) {
                check(depth <= 128) { "Workspace registry JSON is too deeply nested" }
                when (reader.peek()) {
                    android.util.JsonToken.BEGIN_OBJECT -> {
                        reader.beginObject()
                        val names = HashSet<String>()
                        while (reader.hasNext()) {
                            check(names.add(reader.nextName())) { "Duplicate key in workspace registry" }
                            readValue(depth + 1)
                        }
                        reader.endObject()
                    }
                    android.util.JsonToken.BEGIN_ARRAY -> {
                        reader.beginArray()
                        while (reader.hasNext()) readValue(depth + 1)
                        reader.endArray()
                    }
                    else -> reader.skipValue()
                }
            }
            readValue(0)
            check(reader.peek() == android.util.JsonToken.END_DOCUMENT) { "Trailing data in workspace registry" }
        }
    }

    internal fun healWorkspaceRegistry(
        registry: File,
        validateJson: (String) -> Unit = {},
        mapGuest: (String) -> String?,
    ): Int {
        val file = registry.toPath()
        val noFollow = java.nio.file.LinkOption.NOFOLLOW_LINKS
        if (Files.notExists(file, noFollow)) return 0
        check(Files.isRegularFile(file, noFollow)) { "Workspace registry is not a readable regular file" }
        val original = Files.readAllBytes(file)
        val text = original.decodeToString(throwOnInvalidSequence = true)
        var changed = 0
        val updated = try {
            validateJson(text)
            val input = org.json.JSONTokener(text)
            val root = input.nextValue() as? org.json.JSONObject
                ?: error("Invalid workspace registry: expected an object")
            check('\u0000' !in text && input.nextClean() == '\u0000') { "Trailing data in workspace registry" }
            val tables = root.getJSONObject("tables").getJSONObject("workspaces")
            for (id in tables.keys()) {
                val ws = tables.getJSONObject(id)
                val path = ws.opt("path")
                check(id.isNotBlank() && path is String && path.isNotBlank() && '\u0000' !in path) {
                    "Invalid workspace id or path"
                }
                if (!GuestPaths.isGuest(path)) continue
                val mapped = mapGuest(path) ?: continue
                if (mapped == path || !File(mapped).isDirectory) continue
                ws.put("path", mapped)
                changed++
            }
            // /ws/X、/dsh/workspaces/X 和宿主路径可能在映射后才相同。
            changed += dedupeWorkspaceRegistry(root, tables)
            if (changed == 0) return 0
            (root.toString(2) + "\n").encodeToByteArray(throwOnInvalidSequence = true)
        } catch (e: org.json.JSONException) {
            // Android JSONException.message 可能包含整份注册表，不能直接进入修复报告。
            throw IllegalArgumentException("Invalid workspace registry JSON or schema", e)
        }

        val parent = requireNotNull(registry.parentFile)
        fun writeSynced(target: File, bytes: ByteArray) {
            target.outputStream().use { out ->
                out.write(bytes)
                out.fd.sync()
            }
        }
        val backup = File.createTempFile("workspace.json.before-heal-", ".bak", parent)
        try {
            writeSynced(backup, original)
        } catch (e: Exception) {
            backup.delete()
            throw e
        }
        val tmp = File.createTempFile(".workspace.json.", ".tmp", parent)
        try {
            writeSynced(tmp, updated)
            check(Files.isRegularFile(file, noFollow) && original.contentEquals(Files.readAllBytes(file))) {
                "Workspace registry changed during repair"
            }
            Files.move(
                tmp.toPath(), file,
                java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                java.nio.file.StandardCopyOption.REPLACE_EXISTING,
            )
        } finally {
            tmp.delete()
        }
        return changed
    }

    /**
     * 把「同一个 path 被多个 workspace 认领」的表合并掉。
     *
     * 只改内存里的 [root]/[tables]，不写文件 —— 写与备份由调用方统一做（它已经
     * 有一次原子写，不要写两遍）。返回改动条数（0 = 本来干净）。
     *
     * 先校验全部记录再执行 [WorkspaceDedupe] 的计划。字段类型错误时整次中止，
     * 不能把读不出来的会话当成空数组再删掉原记录。
     */
    private fun dedupeWorkspaceRegistry(
        root: org.json.JSONObject,
        tables: org.json.JSONObject,
    ): Int {
        fun ids(obj: org.json.JSONObject, key: String): List<String> {
            val arr = obj.getJSONArray(key)
            return List(arr.length()) { i ->
                val value = arr.get(i)
                check(value is String && value.isNotBlank()) { "Invalid $key entry at $i" }
                value
            }
        }

        val global = root.getJSONObject("global")
        val order = ids(global, "workspaceIds")
        check(order.all { tables.has(it) }) { "Workspace order references a missing record" }
        val records = ArrayList<WorkspaceDedupe.Record>(tables.length())
        for (id in tables.keys()) {
            val ws = tables.getJSONObject(id)
            fun field(key: String): String {
                if (!ws.has(key)) return ""
                return ws.get(key) as? String ?: error("Invalid workspace $key")
            }
            records += WorkspaceDedupe.Record(
                id = id,
                path = ws.getString("path"),
                title = field("title"),
                sessionIds = ids(ws, "sessionIds"),
                createdAt = field("createdAt"),
                updatedAt = field("updatedAt"),
            )
        }

        val plan = WorkspaceDedupe.plan(order, records)
        if (!plan.changed && plan.order == order) return 0
        val winners = plan.merges.mapTo(mutableSetOf()) { it.winner }
        for (r in plan.keep) {
            if (r.id !in winners) continue
            val ws = tables.getJSONObject(r.id)
            if (r.title.isNotBlank()) ws.put("title", r.title)
            ws.put("sessionIds", org.json.JSONArray(r.sessionIds))
            if (r.createdAt.isNotBlank()) ws.put("createdAt", r.createdAt)
            if (r.updatedAt.isNotBlank()) ws.put("updatedAt", r.updatedAt)
        }
        for (m in plan.merges) tables.remove(m.loser)
        global.put("workspaceIds", org.json.JSONArray(plan.order))
        return plan.merges.size.coerceAtLeast(1)
    }

    /** $DSH_HOME（凭证、会话、配置）—— 保持私有；sessions/ 由 ensureUserDataExternal 外置 */
    fun dshHome(ctx: android.content.Context): File =
        File(ctx.filesDir, "dsh-home").apply { mkdirs() }

    /**
     * 原生模式的 Node 编译缓存根目录。
     *
     * ## 为什么不复用 `dshHome/.node-compile-cache`（那是 Linux 模式用的）
     *
     * 两个模式跑的是**两个不同的 node**：原生是 `engine/bin/node`（bionic，v24.x），
     * 容器里是 apk 装的 musl node（v22.x）。而
     * [LinuxEnvironmentManager.pruneCompileCache] 会删掉缓存根下所有「不属于当前
     * node 版本」的子目录 —— 共用根目录时，每切一次模式对方就把自己那份删光，
     * 来回切等于永久拿不到缓存收益。
     *
     * 分根后各自只保留自己的版本目录，互不干扰；Linux 侧沿用老路径不动，
     * 已有用户的缓存不会失效。
     *
     * ## 为什么不在缓存内部再按版本分子目录
     *
     * 没有必要。Node 的实现是 `root + "/" + <版本>-<arch>-<hash>` 直接拼路径，
     * 只读自己那个子目录，不扫描根目录也不碰兄弟目录（实测
     * `NODE_DEBUG_NATIVE=COMPILE_CACHE` 输出里无关版本目录出现 0 次）。
     * 根下堆 6 个无关版本目录（5701 个文件）后，300 模块 ESM 负载 344ms
     * vs 干净目录 355ms —— 差异在噪声内。
     */
    fun nativeCompileCacheDir(ctx: android.content.Context): File =
        File(dshHome(ctx), ".node-compile-cache-native").apply { mkdirs() }

    /**
     * 外部共享进来的文件落地目录（`files/inbox/`）。
     *
     * 放在 files/ 下而不是 dsh-home 里，理由有两条：
     * 1. `dsh-home` 会被部分用户通过 LAN/备份外置，混进用户的共享文件不好清理；
     * 2. 这里是**临时落地区**，不是用户的正式工作目录 —— AI 读完后该搬到
     *    自己的 workspace，留在 inbox 的可以随时删。
     *
     * 由 [app.dsh.mobile.ShareInboxActivity] 写入、[app.dsh.mobile.Inbox] 消费。
     */
    fun inboxDir(ctx: android.content.Context): File =
        File(ctx.filesDir, "inbox").apply { mkdirs() }

    /**
     * 默认工作区根（引擎 cwd）：优先沿用 `$DSH_HOME/workspaces`，只有它还是空的
     * （全新安装 / 从未用过）才切到 `Download/DSH MOBILE`。
     *
     * ⚠️ 为什么不无条件用 Download（v1.4.30 修正）：
     * `$DSH_HOME/workspaces` 是 `ensureUserDataExternal` 外置出来的软链，指向
     * `Documents/dshdata/workspaces` —— **老用户的工作区、DataExport 的导出源、
     * 导入的落地目录全在那边**。无条件换根会让老用户看到「工作区空了」，
     * 新生成的文件也不再进导出包。已存在数据时保持原路径，行为零变化。
     */
    fun workspaces(ctx: android.content.Context): File {
        val legacy = File(dshHome(ctx), "workspaces")
        // 有内容 = 老用户（或曾用过），沿用；这里只列一层目录条目，不做写读探针
        val hasData = runCatching { legacy.list()?.isNotEmpty() == true }.getOrDefault(false)
        val root = if (hasData) legacy else (publicFilesRoot(ctx) ?: legacy)
        return root.apply { mkdirs() }
    }

    /** [publicFilesRoot] 的探测结果缓存（探测含写→读→列目录三步，不能每次都跑） */
    @Volatile private var filesRootCache: File? = null
    @Volatile private var filesRootCheckedAt = 0L
    private const val FILES_ROOT_TTL_MS = 30_000L

    /**
     * 用户文件根（v1.4.26）：`Download/DSH MOBILE` —— 与 DSHA 的 `Download/DSHA` 对齐，
     * 文件管理器里直接可见，不用去 Documents 里翻 dshdata。
     *
     * 需要「所有文件访问」（与 Documents 同一要求）；不可用时返回 null，
     * [workspaces] 自动回退到 `$DSH_HOME/workspaces`（软链 → Documents/dshdata/workspaces）。
     *
     * ⚠️ 必须缓存（v1.4.30）：[isDirUsable] 是「写文件→读回→列目录」三步磁盘探针，
     * 而本函数现在位于两个热路径上——引擎 spawn 取 cwd、`AgentBridge.isOpenablePath`
     * 每次打开文件都调一次。不缓存等于每次判权限都打一轮 Download 目录 IO，
     * 与 issue #58（插件中心反复解析目录导致主线程 ANR）是同一类故障。
     * 授权状态变化最多 30s 后被重新探测，对实际使用没有影响（引擎不会因授权重启）。
     */
    @Suppress("UNUSED_PARAMETER") // ctx 保留在签名里：调用方一律传 ctx，便于将来按用户/目录策略分流
    fun publicFilesRoot(ctx: android.content.Context): File? {
        val now = System.currentTimeMillis()
        filesRootCache?.let { if (now - filesRootCheckedAt < FILES_ROOT_TTL_MS) return it }
        val probed = probeFilesRoot()
        // 只缓存成功结果：失败可能只是权限刚授予/FUSE 未就绪，下次要能重试
        if (probed != null) {
            filesRootCache = probed
            filesRootCheckedAt = now
        }
        return probed
    }

    private fun probeFilesRoot(): File? = runCatching {
        val dir = File(android.os.Environment.getExternalStorageDirectory(), "Download/DSH MOBILE")
        if (!(dir.exists() || dir.mkdirs())) return@runCatching null
        if (!isDirUsable(dir, requireManager = true)) return@runCatching null
        dir
    }.getOrElse {
        Log.w(TAG, "publicFilesRoot failed: ${it.message}")
        null
    }

    /**
     * 旧工作区根（`Documents/dshdata/workspaces`）：v1.4.26 把工作区根迁到
     * `Download/DSH MOBILE` 后，老用户的数据仍在这里，文件桥要放行。
     *
     * 只用 `isDirectory`（一次 stat）而不是 [isDirUsable] 的写读列探针 ——
     * 调用方 `AgentBridge.isOpenablePath` 在**每次打开文件**时都会走这里，
     * 不该为一个只做路径白名单比对的检查去打一轮磁盘 IO。
     */
    @Suppress("UNUSED_PARAMETER") // 路径由系统环境决定，与 ctx 无关；签名保持一致
    fun legacyWorkspacesRoot(ctx: android.content.Context): File? =
        File(android.os.Environment.getExternalStorageDirectory(), "Documents/dshdata/workspaces")
            .takeIf { it.isDirectory }

    /**
     * 用户数据在公开目录中的位置；null = 落在应用私有目录（卸载会删除）。
     * 文案由 UI 层按语言给出，此处只回路径。
     */
    fun userDataLocation(ctx: android.content.Context): String? =
        publicDataRoot(ctx)?.absolutePath

    fun tmpDir(ctx: android.content.Context): File =
        File(ctx.filesDir, "tmp").apply { mkdirs() }

    /**
     * Android 适配覆盖层（v1.2.36）：写成 YAML patch 文件，由启动参数 `--patch` 注入。
     *
     * 为什么必须覆盖沙箱模式：dsh 的沙箱后端是 Linux landlock / macOS seatbelt，
     * **Android 上两者都不存在** → sandbox-policy 默认 `read-only`：
     *   - read-only/workspace-write 下 bash 工具直接拒绝执行（模拟器实测原文：
     *     `sandbox mode "workspace-write" ... refusing to run the command unconfined;
     *      no sandbox backend usable on host`）→ AI 一条命令都跑不了；
     * 本项目的安全边界是 App 自身的权限模式（Normal 沙箱 / Shizuku ADB 级 / Root）
     * 与 su 闸门（applySuGate），而非引擎内部沙箱，故置 danger-full-access。
     * 用户在 WebUI 仍可逐会话选择更严格模式。
     *
     * 只覆盖 id 精确匹配的插件；上游升级若改 id，未知条目会被忽略（不阻断启动）。
     */
    /**
     * 运行期修复 engine/bin 里指向 Termux 的 wrapper shebang（v1.2.159）。
     *
     * 背景（真机 AI 反馈实测）：`getprop` 一跑就崩 `bad interpreter` —— 设备上 **37 个**
     * wrapper 的 shebang 仍是 `#!/data/data/com.termux/files/usr/bin/sh`，该路径在本机不存在。
     * 打包脚本 `collect-termux-runtime.sh` 里早有"归一为 /system/bin/sh"的一段，但它只
     * **构建期**生效；老 runtime（或扩展解出的 runtime）里仍带着旧 shebang，运行期无人兜底。
     * 这里做幂等自愈：只改第一行 shebang，其余内容一字不动（那些 shim 遮蔽系统命令是
     * **有意的**，见打包脚本注释，不能删）。
     */
    fun healTermuxShebangs(ctx: android.content.Context): Int {
        var fixed = 0
        runCatching {
            val bin = File(engineRoot(ctx), "bin")
            if (!bin.isDirectory) return@runCatching
            var f0 = 0
            bin.listFiles()?.forEach { f ->
                if (!f.isFile) return@forEach
                val head = f.inputStream().use { ins ->
                    val buf = ByteArray(2); if (ins.read(buf) == 2) String(buf) else ""
                }
                if (head != "#!") return@forEach
                val first = f.bufferedReader().use { it.readLine() } ?: return@forEach
                if (!first.contains("com.termux")) return@forEach
                runCatching {
                    val rest = f.readLines().drop(1)
                    f.writeText("#!/system/bin/sh\n" + rest.joinToString("\n") + "\n")
                    f.setExecutable(true, false)
                    f0++
                }
            }
            fixed = f0
            if (f0 > 0) Log.i(TAG, "healed $f0 Termux shebang(s) in engine/bin")
        }.onFailure { Log.w(TAG, "shebang heal failed: ${it.message}") }
        // ★不许把这一句删掉（2026-11-27 差点犯的错）。
        //
        // 自 v1.4.9 起，启动链（EngineSupervisor）只显式调 healTermuxShebangs 这一个
        // 入口，corepack 那道自愈（`dist/*.js` 被硬链接写穿）是**在这里末尾顺带跑**的。
        // 本轮把本函数从 `Unit` 改成返回改动计数时，我一度把末尾这句换成了 `return fixed`，
        // 于是启动链悄悄丢掉了 corepack 自愈 —— 已装出去的旧包再也不会被兜底修好。
        // 探针 `_test_corepack_hardlink.py` 的「启动时调用自愈」当场转红，把它抓了回来。
        // 幂等：内容正确时一个字节都不动，所以 FullRepair 里再显式调一次也无害。
        healClobberedCorepackEntry(ctx)
        return fixed
    }

    /**
     * 修复被硬链接写穿的 `corepack/dist` 下的 JS 入口（v1.4.9）。
     *
     * ## 事故（用户实测报告 #1）
     *
     * Termux 的 npm 用**硬链接**把 `bin/corepack` 链到 `dist/corepack.js`（同一 inode）。
     * 打包脚本曾用 `cat > "$ROOT/bin/corepack"` 生成 sh wrapper —— shell 的 `>`
     * 是 truncate 已存在文件，不是新建，所以这次写入**同时改掉了共享 inode 里的
     * dist/corepack.js**。结果该 JS 变成一段 `exec` 自己的 shell 脚本：
     *   · `node dist/corepack.js` → SyntaxError
     *   · 直接执行 → exec 目标是自身 → 无限自循环
     * 而其余 6 个（npm/npx/pnpm/...）没坏，因为它们与 dist 不共享 inode。
     *
     * 打包脚本已修为「先 rm 再写」（断链）；这里兜底**已经装出去的旧包**：
     * 运行时检测到 dist 下的文件是 shell wrapper、且内容指向自己，就还原成
     * 正常的 node 入口（与同目录其它 6 个同构）。
     *
     * 幂等：内容正确时不动任何文件。
     */
    fun healClobberedCorepackEntry(ctx: android.content.Context): Int {
        var healedTotal = 0
        runCatching {
            val dist = File(engineRoot(ctx), "lib/node_modules/corepack/dist")
            if (!dist.isDirectory) return@runCatching
            var healed = 0
            dist.listFiles()?.forEach { f ->
                if (!f.isFile || !f.name.endsWith(".js")) return@forEach
                val text = runCatching { f.readText() }.getOrNull() ?: return@forEach
                // 判据：它是我们的 wrapper（而不是正常 JS 入口）。正常入口第二行是
                // `process.env.COREPACK_...` 或 `require(...)`，绝不会是 exec。
                if (!text.contains("Android corepack") || !text.contains("/system/bin/sh")) {
                    return@forEach
                }
                val base = f.name.removeSuffix(".js")
                val restored = buildString {
                    append("#!/data/data/com.termux/files/usr/bin/env node\n")
                    append("process.env.COREPACK_ENABLE_DOWNLOAD_PROMPT??='1'\n")
                    append("require('module').enableCompileCache?.();\n")
                    append("require('./lib/corepack.cjs').runMain(['")
                    append(base)
                    append("', ...process.argv.slice(2)]);\n")
                }
                f.writeText(restored)
                healed++
                Log.w(
                    TAG,
                    "healed clobbered corepack entry: ${f.name} " +
                        "(was a shell wrapper written through a hard link)",
                )
            }
            if (healed > 0) Log.i(TAG, "healed $healed clobbered corepack entry/entries")
            healedTotal = healed
        }.onFailure { Log.w(TAG, "corepack heal failed: ${it.message}") }
        return healedTotal
    }

    /**
     * 部署 Node 编译缓存刷盘器到 engine 目录，返回其**容器内**路径（/eng/...）。
     *
     * 为什么需要（实测踩过的坑）：NODE_COMPILE_CACHE 是懒写盘的 —— 引擎跑到
     * 就绪那一刻缓存目录里 0 个文件，只有**优雅退出**才落盘。App 停引擎用
     * kill -9，缓存永远写不进去，这个优化就完全失效。这个 CJS 由 `node --require`
     * 注入，起一个 unref 定时器定期 flushCompileCache()。
     *
     * 失败只返回 null（不改行为）：刷盘器是纯优化，缺了就该退回「没有缓存」的老路。
     */
    /**
     * 部署 Node 编译缓存刷盘器，返回**调用方该用的路径**。
     *
     * @param forContainer true 返回容器内路径（`/eng/...`，engineRoot 被 bind 到 /eng）；
     *   false 返回宿主绝对路径。**这个参数不是可选的装饰**：原生模式没有 `/eng`
     *   这个挂载点，返回容器路径会让 `node --require /eng/xxx.cjs` 直接
     *   `Error: Cannot find module '/eng/node-compile-cache-flusher.cjs'` →
     *   引擎起不来（实测踩到，见下方注释）。
     */
    fun deployCompileCacheFlusher(
        ctx: android.content.Context,
        forContainer: Boolean = true,
    ): String? = runCatching {
        val f = File(engineRoot(ctx), COMPILE_CACHE_FLUSHER)
        val bytes = ctx.assets.open("android-plugins/$COMPILE_CACHE_FLUSHER").use { it.readBytes() }
        // 内容相同就不重写，省一次 IO（每次冷启都会调到这里）
        val same = f.isFile && f.length() == bytes.size.toLong() &&
            runCatching { f.readBytes().contentEquals(bytes) }.getOrDefault(false)
        if (!same) {
            f.writeBytes(bytes)
            Log.i(TAG, "deployed $COMPILE_CACHE_FLUSHER (${bytes.size} bytes)")
        }
        // ⚠️ 这里曾经只返回 "/eng/$COMPILE_CACHE_FLUSHER"（为容器模式写死）。
        // 原生模式也接上 flusher 后，那条路径在宿主上不存在 → node 预加载失败 →
        // 引擎整个起不来（engine.log 里 "Cannot find module '/eng/...'"，
        // 而 App 只显示 "Engine failed to start / Cause not identified"）。
        // forContainer 让两种模式各拿各的路径。
        if (forContainer) "/eng/$COMPILE_CACHE_FLUSHER" else f.absolutePath
    }.getOrElse {
        Log.w(TAG, "compile cache flusher deploy failed: ${it.message}")
        null
    }

    /**
     * 引擎 V8 老生代上限（--max-old-space-size）的偏好键。
     *
     * 存在 "dsh_ui" 里（与界面偏好同库），值为 MB；0 或缺省 = 按设备内存自动推导。
     * 该键刻意不放进设置页：绝大多数用户不需要碰它，只有「超大会话打不开」这类
     * 场景才需要临时上调，用 /repair 或直接改 prefs 更合适。
     */
    const val KEY_ENGINE_HEAP_MB = "engine_heap_mb"

    /** --max-old-space-size 的允许区间（MB）。
     *
     * 下限 1536：再低装不下一条中等长度的会话（解析 + 事件对象 + 投影）。
     * 上限 8192：给到 8GB 已能装下远超实际使用的大会话；再往上抬就是在拿
     * 「被 LMK 静默杀掉整个 App」换「V8 抛 OOM」——前者连日志都留不下，更难查。
     */
    private const val MIN_ENGINE_HEAP_MB = 1536
    private const val MAX_ENGINE_HEAP_MB = 8192

    /**
     * 引擎自带 node 的默认老生代上限（MB）—— **Android 上与桌面完全不同**。
     *
     * 实测（真机 arm64、Android 16、runtime 自带 node v24.22.2，物理内存 15017MB）：
     * 不给任何参数时 `v8.getHeapStatistics().heap_size_limit` = 1174405120 B = **1120MB**，
     * 与物理内存无关（同机 free 4.2GB 时仍是 1120MB）。桌面 node v24 才是 4288MB。
     *
     * 这就是「15GB 内存的手机也照样 OOM」的原因：
     * 引擎侧一切对象都只能待在 1120MB 里，而一个 40MB 的 zstd 会话解压后有 128MB，
     * 解析成事件对象再叠投影（`readZstdPrefix` 全量 parse + 深度冻结 + 消息投影）之后，
     * 很容易把这 1120MB 吃穿，报
     * `FATAL ERROR: Reached heap limit - Allocation failed - JavaScript heap out of memory`，
     * 引擎进程直接死，App 侧只看到「重新连接中」。
     */
    private const val NODE_DEFAULT_HEAP_MB = 1120

    /** 设备物理内存（MB），取不到时返回 0。 */
    private fun totalRamMb(ctx: android.content.Context): Int = runCatching {
        val am = ctx.getSystemService(android.content.Context.ACTIVITY_SERVICE) as android.app.ActivityManager
        val info = android.app.ActivityManager.MemoryInfo()
        am.getMemoryInfo(info)
        (info.totalMem / (1024L * 1024L)).toInt()
    }.getOrDefault(0)

    /**
     * 该机型应给的引擎堆上限（MB）。
     *
     * 规则：`clamp(RAM/2, 1536, 8192)`
     *   · 15GB 机型 → 7508MB（128MB 级会话能装下）
     *   · 8GB 机型 → 4096MB
     *   · 6GB 机型 → 3072MB
     *   · 4GB 机型 → 2048MB（比 Android 默认 1120MB 高，但不到把设备逼进 LMK 的程度）
     *
     * 为什么取 RAM/2 而不是更多：引擎跑在 App 进程里，还要和 WebView、无障碍服务、
     * 系统 GUI 分同一份内存。给到一半是可解释的上界。
     *
     * 为什么下限不是 Android 默认的 1120MB：那个值装不下大一点的会话（见
     * [NODE_DEFAULT_HEAP_MB] 的实测），留着等于什么都不修。
     */
    fun defaultEngineHeapMb(ctx: android.content.Context): Int {
        val ram = totalRamMb(ctx)
        if (ram <= 0) return MIN_ENGINE_HEAP_MB
        return (ram / 2).coerceIn(MIN_ENGINE_HEAP_MB, MAX_ENGINE_HEAP_MB)
    }

    /**
     * 引擎应使用的老生代上限（MB）：优先取用户偏好，缺省按机型推导。
     *
     * 与 [EngineProcess] 里「刻意不限制堆」那段注释并不冲突：那条讲的是**不要往下压**
     * （压了会让 clang/gradle 这类构建任务提前 OOM），这里做的是**往上放**，方向一致。
     */
    fun engineHeapMb(ctx: android.content.Context): Int {
        val pref = runCatching {
            ctx.getSharedPreferences("dsh_ui", android.content.Context.MODE_PRIVATE)
                .getInt(KEY_ENGINE_HEAP_MB, 0)
        }.getOrDefault(0)
        if (pref > 0) return pref.coerceIn(MIN_ENGINE_HEAP_MB, MAX_ENGINE_HEAP_MB)
        return defaultEngineHeapMb(ctx)
    }

    /** 传给 node 的堆参数（原生模式与容器模式共用，容器模式下同样生效）。 */
    fun engineHeapFlag(ctx: android.content.Context): String =
        "--max-old-space-size=" + engineHeapMb(ctx)

    fun ensureAndroidOverlay(
        ctx: android.content.Context,
        mode: EngineModeSelector.Mode = EngineModeSelector.lastMode,
    ): File {
        val f = File(engineRoot(ctx), "android-overlay.yml")
        // NOTE: keep this file free of CJK text — the i18n gate scans Kotlin string
        // literals and would flag it (explanations live in the Kotlin comments below).
        //
        // Why all three rows are pinned here instead of relying on DSH_PERMISSION_MODE
        // alone: permission-presets derives its default from the *composed* pair
        // (sandbox mode + approval policy) and throws "composed sandbox and approval
        // defaults match no preset" when the pair names no table entry. A partially
        // applied permission stack (e.g. sandbox resolved but approval left at the
        // schema default 'ask') yields exactly {danger-full-access, ask} — which is
        // not in the table — and the entry then fails to activate on every boot.
        // Pinning the trio makes the composed pair match by construction.
        //
        // ⚠️ A patch REPLACES the targeted row's whole `config` (applyEntryPatches
        // does `target[key] = value`), so each row below restates every key it owns:
        //   · permission needs the full presets table — the plugin's own schema
        //     default only carries workspace-write + danger-full-access, and losing
        //     `read-only` would remove a preset the WebUI offers.
        //   · sandbox-policy needs workspaceRoot (schema marks it required).
        // Absolute path of the `mcp` gate script for the MCP client row below.
        // It CANNOT be process.cwd()-relative: the engine runs with cwd =
        // <home>/workspaces, while the gate scripts live in <engine>/bin. A wrong
        // command fails as a silent spawn error (failOnStartupError defaults to
        // false) and the tool just never appears -- measured on device.
        // Use the resolved mode for this launch, not a stale lastMode from the
        // previous engine. Linux gates have a separate directory and shebang;
        // the native path is not an interchangeable fallback inside a container.
        val mcpGate = if (mode == EngineModeSelector.Mode.LINUX) {
            "/eng/linux-bin/mcp"
        } else {
            File(engineRoot(ctx), "bin/mcp").absolutePath
        }
        val body = """
            |# [dsh-android] Android compatibility overlay (auto-generated, do not edit)
            |# Sandbox backends (landlock/seatbelt) do not exist on Android, and any
            |# confined mode would make the AI's shell tool refuse to run every command
            |# ("no sandbox backend usable on host"). The security boundary is the app's
            |# permission mode (Normal/Shizuku/Root) plus the su gate, not an engine-side
            |# sandbox. The user can still pick a stricter per-session preset in the WebUI.
            |#
            |# DSH_PERMISSION_MODE=danger-full-access is also exported (see buildEnv) so the
            |# upstream expressions agree with this layer; these rows are the authority.
            |- id: sandbox-policy
            |  config:
            |    mode: danger-full-access
            |    workspaceRoot: !!js process.cwd()
            |
            |- id: approval
            |  config:
            |    policy: never
            |
            |- id: permission
            |  config:
            |    defaultPreset: danger-full-access
            |    presets:
            |      read-only:
            |        sandbox: read-only
            |        approval: ask
            |        name: read-only
            |        description: Read-only file access; every write requires approval.
            |      workspace-write:
            |        sandbox: workspace-write
            |        approval: ask
            |        name: workspace-write
            |        description: Write inside the workspace and permitted temporary directories; wider retries require approval.
            |      danger-full-access:
            |        sandbox: danger-full-access
            |        approval: never
            |        name: danger-full-access
            |        description: Full file access without approval prompts.
            |
            |# Critical host services are repeated in this last overlay deliberately.
            |# Profile bundle patches and the user's profile patch are applied before
            |# --patch, and a later row with the same id replaces the complete row.
            |# This prevents an installed plugin from disabling the directory picker,
            |# workspace controller, loader, or web server by accident. The complete
            |# config is repeated because patching replaces, rather than merges, config.
            |- id: typert
            |  name: '@deepseek-ai/dsh-typert-registry'
            |  disabled: false
            |
            |- id: typert-loader
            |  name: '@deepseek-ai/dsh-typert-loader'
            |  disabled: false
            |
            |- id: typert-gateway
            |  name: '@deepseek-ai/dsh-api-gateway'
            |  disabled: false
            |
            |# Directory picker: pin the browse backend (v1.4.8).
            |#
            |# ⚠️ How the patch engine actually behaves (verified by reading
            |# cordis-plugin-include/lib/index.js):
            |#     const { id, insert, name, ...overrides } = patch
            |#     if (name && name !== target.name) { warn(...); continue }
            |# `name` is a MATCH GUARD, not an assignable field. A patch whose name
            |# differs from the target row is skipped with a single logger warning and
            |# nothing else happens. The v1.4.7 attempt here wrote id: directory-picker
            |# with name: ...-browse against a base row whose name is ...-auto, so the
            |# patch was silently dropped and the engine kept running -auto the whole
            |# time. Two raw strings stayed in sync, the build was green, and only a
            |# device log ("critical row must be ...-browse") revealed that the shipped
            |# fix had never taken effect.
            |#
            |# The correct shape is therefore: DISABLE the base row, then INSERT a new
            |# row under a different id. The insert carries `name` because there is no
            |# existing target to guard against.
            |#
            |# Why browse rather than auto: auto resolves its backend once per boot and
            |# mounts backend + surface dynamically via ctx.loader.create() inside
            |# ctx.effect(). If either mount throws, it unmounts and rethrows and Cordis
            |# never retries, so directoryPicker is missing for the rest of the process
            |# (workspace-controller's inject is never satisfied -> the WebUI reports
            |# "directoryPickerController is unavailable"). On Android the resolution is
            |# constant anyway: platform === "linux", no DISPLAY/WAYLAND, no
            |# zenity/kdialog -> always browse. Declaring browse removes the only dynamic
            |# link in that chain and behaves identically.
            |- id: directory-picker
            |  disabled: true
            |
            |- insert:
            |    - id: android-directory-picker
            |      name: '@deepseek-ai/dsh-host-directory-picker-browse'
            |      disabled: false
            |    # v1.4.10 (user report: "cannot pick an external folder after the
            |    # update, even with storage permission granted"):
            |    # The picker is a PAIR - a host backend plus a client surface. Pinning only
            |    # the backend (v1.4.8/v1.4.9) leaves the service present but the UI widget
            |    # unregistered, so the workspace chooser never opens. auto mounts both via
            |    # SURFACE_PACKAGES; when pinning by hand both rows are required.
            |    - id: android-directory-picker-surface
            |      name: '@deepseek-ai/dsh-client-ui-directory-picker-browse'
            |      disabled: false
            |
            |- id: session-persistence-jsonl
            |  name: '@deepseek-ai/dsh-session-persistence-jsonl'
            |  config:
            |    root: !!js dshHomePath('sessions')
            |  disabled: false
            |
            |- id: storage-domain
            |  name: '@deepseek-ai/dsh-storage-domain'
            |  config:
            |    backend: json
            |  disabled: false
            |
            |- id: workspace-controller
            |  name: '@deepseek-ai/dsh-api-workspace-controller'
            |  # Engine cwd is the Android-selected writable workspaces root in both modes.
            |  # Avoid desktop Documents discovery (unsupported on Android, xdg on Linux).
            |  config:
            |    documentsDirectory: !!js process.cwd()
            |  disabled: false
            |
            |- id: workspace
            |  name: '@deepseek-ai/dsh-workspace'
            |  disabled: false
            |
            |- id: webserver
            |  name: '@deepseek-ai/dsh-host-webserver'
            |  inject: [webStartup]
            |  disabled: false
            |  config:
            |    host: !!js ctx.webStartup.host ?? '127.0.0.1'
            |    port: !!js ctx.webStartup.port ?? 3080
            |    compression: gzip
            |    compressionLevel: 1
            |    compressionThresholdBytes: 1024
            |
            |# Startup trim, tier 0: telemetry/reporting only (v1.6.14).
            |#
            |# These five contribute nothing the user can see on Android and nothing
            |# any other plugin injects. On a device each one still costs module
            |# resolution plus service setup before the web server is ready, so
            |# dropping them is free time. Measured on-device, alternating runs with
            |# a warm compile cache: 1330/1330/1330 ms -> 1160/1220/1180 ms, three
            |# rounds, no overlap with baseline. The served HTML is byte-identical
            |# (49027 B, all 74 client plugins still listed in the boot manifest),
            |# so nothing in the UI moves.
            |#
            |# `otel` / `session-telemetry-otel` normally need an exporter endpoint;
            |# harness-dev-context only supplies developer build metadata;
            |# plugin-package-inventory-deepseek reports the installed plugin set.
            |#
            |# Keep this list limited to rows with zero user-visible behaviour: the
            |# agent tool plugins (web, skill, goal, subagent, workflow, mcp) were
            |# measured as well and sit inside the noise floor, so they stay enabled.
            |# A patch row replaces the whole config, which is why only `id` and
            |# `disabled` are restated here.
            |- id: desktop-product-telemetry
            |  disabled: true
            |
            |- id: otel
            |  disabled: true
            |
            |- id: session-telemetry-otel
            |  disabled: true
            |
            |- id: plugin-package-inventory-deepseek
            |  disabled: true
            |
            |- id: harness-dev-context
            |  disabled: true
            |
            |# This probe is intentionally last: Cordis keeps failed imports as
            |# entries without a fiber, while the HTTP port can still be healthy.
            |# The app consumes its marker and can quarantine only a user bundle.
            |- insert:
            |    - id: android-plugin-health
            |      name: ./android-plugins/plugin-health.mjs
            |
            |- insert:
            |    - id: android-priv-mode
            |      name: ./android-plugins/priv-mode.mjs
            |    # DSH_BRIDGE_TOKEN likewise: the bridges require it, but
            |    # dsh-subprocess.scrubbedParentEnv() drops every DSH_* variable, so
            |    # without registering it the gate scripts (scr/notify/say/shz) get an
            |    # empty token, the bridge answers 403, and the agent is locked out of
            |    # the device capabilities it is meant to have (found in review).
            |    - id: android-bridge-token
            |      name: ./android-plugins/bridge-token.mjs
            |    - id: android-container-env
            |      name: ./android-plugins/container-env.mjs
            |
            |# Settings -> "open configuration file" (v1.4.0, issue #25). Upstream
            |# hands the profile patch path to a *desktop* text editor (macOS
            |# `open -t`, Windows Explorer, Linux `xdg-open`); Android has none, so
            |# the engine throws "native path opener is unsupported on android" and
            |# the browser shows its generic failure string -- users read that as
            |# "my config file is broken" though the file is fine. This plugin
            |# replaces the settingsController's openTextFile seam (the same seam
            |# upstream uses for tests) with a call to the app bridge, which opens
            |# the app's own editor for that exact path.
            |- insert:
            |    - id: android-open-file
            |      name: ./android-plugins/open-file.mjs
            |
            |# Accessibility-time thinking switch (v1.2.165): the agent runs `fast on`
            |# before an accessibility task, so later steps stop paying the reasoning
            |# cost; `fast off` restores normal conversation. The plugin reads the
            |# ${'$'}DSH_HOME/fast-mode marker file and only affects reasoningEffort.
            |- insert:
            |    - id: android-fast-mode
            |      name: ./android-plugins/fast-mode.mjs
            |
            |# Native ask capture (v1.7.0): when the model calls ask_user_question, the
            |# question goes to the overlay panel (PhoneAsk) instead of a chat card, and
            |# the answer is returned as the tool result -- no card, no waiting turn in
            |# the transcript. Only while "allow AI to control the phone" is on; any
            |# failure falls through to the native tool with next().
            |- insert:
            |    - id: android-ask-bridge
            |      name: ./android-plugins/ask-bridge.mjs
            |
            |- insert:
            |    - id: android-cli-approval
            |      name: ./android-plugins/cli-approval.mjs
            |
            |# Screen as a picture (v1.7.2). Until now the only way to look at the phone
            |# was `scr shot`, which prints the PNG as base64 TEXT: a few hundred KB of
            |# context that still does not show the model the picture, so it had to save
            |# the file and read it back with read_image. The MCP client bridge turns a
            |# declared image block into durable conversation content, so exposing one
            |# endpoint through it makes the screenshot land in the transcript directly.
            |#
            |# Only `screenshot` is exposed: every registered tool costs prompt space on
            |# every request and invalidates the provider's cached prefix, so the 40+
            |# endpoint catalog stays behind the gate scripts the agent already uses.
            |# The command is the same `mcp` gate script (it finds node and the server).
            |#
            |# toolCallTimeoutMs is raised because one /screenshot on a busy device can
            |# take seconds, and a truncated result is worse than a slow one.
            |- insert:
            |    - id: android-mcp-device
            |      # Resolved relative to THIS file's directory (files/engine), the same way
            |      # ./android-plugins/*.mjs is. A bare package name resolves from the profile,
            |      # which does not depend on the MCP client; the row then fails silently
            |      # (failOnStartupError defaults to false) and the tool never appears.
            |      name: ./lib/node_modules/@deepseek-ai/dsh-mcp-client/lib/index.js
            |      config:
            |        serverName: device
            |        transport: stdio
            |        command: '$mcpGate'
            |        args: ['serve', '--only', 'screenshot']
            |        env:
            |          DSH_BRIDGE_TOKEN: !!js process.env.DSH_BRIDGE_TOKEN ?? ''
            |          DSH_BRIDGE_PORT: !!js process.env.DSH_BRIDGE_PORT ?? '3083'
            |        toolCallTimeoutMs: 120000
            |
            |# Device capability tools (P5): status, controlled hardware, persistent reminders,
             |# and the low-level radio layer (real BLE advertising / GATT / RFCOMM payloads,
             |# BLE scanning with raw manufacturer data, HCI text log, WiFi scan/link/capture).
             |# Every capability is gated by its own user switch in Settings > Permissions >
             |# AI device capabilities; all default off.
             |- insert:
             |    - id: android-device-tools
             |      name: ./android-plugins/device-tools.mjs
             |
             |# v1.6.3: the three built-in narrow-screen plugins (full-width sidebar,
             |# stacked settings, fullscreen right panel) were removed. Upstream
             |# dsh-client-ui-layout ships narrow-viewport handling since 0.2.2-rc.1
             |# (viewportWidth / narrowExpanded / 768px drawer breakpoint); our patches
             |# duplicated it and fought with it. See AI_CONTEXT "narrow plugin removal".
             |
            |# v1.5.0: mobile portrait layout (@xiaopb/dsh-mobile-layout) is no longer
            |# inserted here. It is a *user-space* plugin now: APK ships its tgz under
            |# assets/mobile-layout/, ProfilePluginProvisioner installs it into the
            |# profile once (`dsh plugin add <tgz>`), and the WebUI plugin manager owns
            |# it afterwards — the user can switch it off, update it, or uninstall it.
            |# An overlay insert would win over the user's own patch layer on every boot
            |# (this layer is applied last), which is exactly the "cannot toggle" bug.
            |
            |# Long-session rendering relief (v1.4.5, issue #26 layer 2): give chat
            |# rows outside the viewport content-visibility: auto so the browser can
            |# skip their layout and paint. The engine renders the transcript with a
            |# plain entries.map(...) - 300 turns accumulate thousands of live nodes.
            |# Pure CSS: no data touched, no DOM structure touched, identical visuals.
            |- insert:
            |    - id: android-chat-perf
            |      name: ./android-plugins/chat-perf/index.js
            |# Resume reconnect (v1.6.20): Android freezes the whole process (JS thread
            |# included) when the app sits in the background. The kernel keeps the TCP
            |# alive but nobody reads or writes it, so the WebSocket becomes half-open:
            |# both ends still believe it is connected, server pushes are lost, and
            |# messages silently fail on the WebSocket path (while the HTTP fallback
            |# still delivers them - which is why users see "already sent"). The engine
            |# has exponential-backoff recovery, but it only watches online/offline, and
            |# thawing does not change network state. There is no visibilitychange or
            |# pageshow handling in client.browser.js at all. So this plugin probes the
            |# host with a HEAD / and reconnects when it does not answer, and exposes
            |# window.__dshResume so MainActivity.onResume can wake it after a freeze.
            |    - id: android-resume-reconnect
            |      name: ./android-plugins/resume-reconnect/index.js
            |# Turn rewind (2026-11-17): the authoritative backend for retracting one
            |# message and for "output again". rc.2 ships no undo, and the human
            |# transcript only reads append-surface events, so a retraction must not
            |# hide or truncate the log: it forks the Session just before the target
            |# message (session/fork atSeq) and restores the files that Turn changed
            |# from this plugin's own snapshot store. The original branch is kept, so
            |# the retraction stays auditable. Both clients call one contract:
            |# turnRewind/list and turnRewind/rewind.
            |    - id: android-turn-rewind
            |      name: ./android-plugins/turn-rewind/index.js
            |# Anchor fallback (issue #119): old Android WebViews lack CSS anchor positioning.
            |    - id: android-chat-anchor-fallback
            |      name: ./android-plugins/chat-anchor-fallback/index.js
            |# Settings geometry guard (issue #122): on vivo y300pro / WebView 126
            |# opening a plugin settings page and then tapping one entry collapses the
            |# whole dialog to a sliver behind the status bar. Two known causes, both
            |# from mobile-layout text-regular expressions: (1) tagStatsDialog() tags any
            |# [role=dialog] whose textContent matches /tok|usage|context/ and CSS then
            |# pins it with !important to top:calc(...) + max-height:55vh; (2) the plugin
            |# fullscreen rule only applies under html[data-dshm-mode=mobile], so under the
            |# native preset it falls back to the floating-window branch. This guard only
            |# acts on structural markers ([data-shortcut-modal="settings"] / nav >= 3 /
            |# node inside the settings subtree), never on text, and it never touches
            |# [data-dshm-stats] (the real session-level stats bar).
            |    - id: android-settings-geometry-guard
            |      name: ./android-plugins/settings-geometry-guard/index.js
            |    - id: android-remote-hub-settings
            |      name: ./android-plugins/remote-hub-settings/index.js
            |    - id: android-panel-shortcuts
            |      name: ./android-plugins/panel-shortcuts/index.js
            |# v1.4.24: the community dsh-web-mobile plugin was removed. It turned the
            |# sidebar into a drawer and also registered a session-delete route plus
            |# response compression; in practice it produced many bugs (vanishing quick
            |# rail, broken panels), so it is no longer shipped. v1.6.3: the narrow-screen
            |# trio was removed too — upstream dsh-client-ui-layout handles narrow
            |# viewports natively now. Only chat-perf (pure CSS render relief) remains.

            |""".trimMargin()

        // v1.4.67：两套竖屏 UI 方案互斥，由设置里的「官方推荐手机 UI」决定。
        //   · 开 → 自制三件套禁用（mobile-layout 由 profile bundle 提供，见下）；
        //   · 关（默认）→ 反过来。
        // v1.5.0：mobile-layout 已挪出 overlay（改成 profile 里的用户态插件），所以
        // 这里只剩**三件套**这一个占位符。开关的「开」那一侧由
        // ProfilePluginProvisioner 把插件挂到 bundles 实现，两边共用同一个开关值。
        // 用字符串替换而不是三元拼进 trimMargin：那串 YAML 太长，拼表达式容易
        // 在缩进上出错；这里只在最后做一次确定性替换。
        // v1.6.3: 窄屏三件套移除后，overlay 里不再需要「自制 vs 官方」二选一的
        // 占位符替换，body 原样写入。
        val bodyFinal = body

        runCatching {
            if (!f.isFile || f.readText() != bodyFinal) f.writeText(bodyFinal)
        }
        // The overlay references the plugins by relative path, so the files must
        // sit beside it. Deploy from assets (kept in sync by the same idempotent check).
        // ★逐文件独立部署 + 读回校验（反馈 709664af21e8 的成因之一，详见 PluginDeploy）。
        //
        // 原实现把整批插件包在**一个** runCatching 里：任何一个文件写失败都会静默中断
        // 后面全部部署；而 deployOne 写完不读回。留下的旧 fast-mode.mjs 在新引擎上会
        // 每步 throw（"proposed reasoning effort \"off\" after step preparation fixed ..."），
        // 整轮对话失败。现在：每个文件独立处理，失败只影响该文件，并汇总成一行日志。
        // 两类失败要分开记：`assets.open` 失败多半是「这个包没打进 APK」（发版裁剪、
        // 新增插件漏同步），而写入失败才是权限/属主问题。混在一起会让日志把人引向
        // 错误的方向（历史教训：把打包缺文件报成「旧文件没被覆盖」）。
        val deployMissing = mutableListOf<String>()
        val deployFailed = mutableListOf<String>()
        var deployWritten = 0
        fun deployAsset(rel: String) {
            val dst = File(f.parentFile, "android-plugins/$rel")
            runCatching { ctx.assets.open("android-plugins/$rel").use { it.readBytes() } }
                .onSuccess { bytes ->
                    when (PluginDeploy.deploy(dst, bytes.toString(Charsets.UTF_8))) {
                        PluginDeploy.Outcome.UNCHANGED -> Unit
                        PluginDeploy.Outcome.WRITTEN,
                        PluginDeploy.Outcome.REWRITTEN_AFTER_RENAME -> deployWritten += 1
                        PluginDeploy.Outcome.FAILED -> deployFailed += rel
                    }
                }
                .onFailure { deployMissing += rel }
        }
        runCatching {
            // 单文件插件（.mjs）：overlay 直接指向文件
            listOf(
                "priv-mode.mjs",
                "bridge-token.mjs",
                "container-env.mjs",
                "fast-mode.mjs",
                "ask-bridge.mjs",
                "cli-approval.mjs",
                "device-tools.mjs",
                "plugin-health.mjs",
                "open-file.mjs",
            ).forEach { fileName -> deployAsset(fileName) }
            // 目录形式的客户端插件包（v1.2.175+）：引擎按 package.json 的 name 索引
            // 浏览器端 bundle，所以 index.js / client.js / package.json 三个文件
            // 必须同目录且完整。缺任何一个 → client-modules 抛
            // "declares dsh.client but exports no ./client bundle" 或 bundle 加载后
            // 未注册（"loaded without registering"）。
            // 新增插件的步骤：① 在 assets 建目录（含这三个文件）
            //               ② 在此列表追加目录名
            //               ③ 在 overlay 的 insert 段追加一条 entry（指向 index.js）
            listOf(
                "chat-perf" to listOf("package.json", "index.js", "client.js"),
                "resume-reconnect" to listOf("package.json", "index.js", "client.js"),
                "turn-rewind" to listOf("package.json", "index.js", "client.js", "core.js"),
                "chat-anchor-fallback" to listOf("package.json", "index.js", "client.js"),
                "settings-geometry-guard" to listOf("package.json", "index.js", "client.js"),
                "remote-hub-settings" to listOf("package.json", "index.js", "client.js"),
                "panel-shortcuts" to listOf("package.json", "index.js", "client.js"),
            ).forEach { (pkg, files) ->
                files.forEach { fileName -> deployAsset("$pkg/$fileName") }
            }
        }
        if (deployWritten > 0 || deployFailed.isNotEmpty() || deployMissing.isNotEmpty()) {
            Log.i(TAG, "android plugins redeployed: written=" + deployWritten +
                ", writeFailed=" + deployFailed.size + ", assetMissing=" + deployMissing.size +
                (if (deployFailed.isEmpty()) "" else " failed=" + deployFailed.joinToString(",")) +
                (if (deployMissing.isEmpty()) "" else " missing=" + deployMissing.joinToString(",")))
        }
        if (deployMissing.isNotEmpty()) {
            Log.w(TAG, "android plugin assets MISSING from this APK build: " + deployMissing.joinToString(",") +
                " (packaging problem, not a device permission problem)")
        }
        if (deployFailed.isNotEmpty()) {
            Log.w(TAG, "android plugin deploy INCOMPLETE: some files are still the OLD version (" +
                deployFailed.joinToString(",") + "). Old fast-mode is known to fail every turn on 0.2.2+ engines.")
        }
        // v1.5.0: 旧版把 mobile-layout 部署到 engine 目录并靠 overlay 挂载。升级后
        // 该目录已无人引用（overlay insert 已移除），清掉避免留下会被误认为
        // "内置副本"的陈旧文件。
        runCatching {
            File(f.parentFile, "android-plugins/mobile-layout").deleteRecursively()
        }
        return f
    }

    /**
     * 旧组合关闭时撤回插入层。Web 组合已预装的版本关闭时要显式禁用原条目。
     *
     * 文件落在 engineRoot 而不是 filesDir：容器模式 launcher 把 patch 路径映射成
     * guest `/eng/<rel>`，只有在 engine 目录下的文件两种模式才都可达。
     */
    fun ensureChatImportLayer(ctx: android.content.Context): File? {
        val layer = File(engineRoot(ctx), ChatImportLayer.LAYER_FILE_NAME)
        fun withdraw(reason: String) {
            runCatching { if (layer.isFile) layer.delete() }
                .onFailure { Log.w(TAG, "cannot remove chat import layer: ${it.message}") }
            Log.i(TAG, "chat import layer not provided: $reason")
        }
        val mode = ChatImportLayer.detect(engineRoot(ctx))
        val body = ChatImportLayer.patch(mode, app.dsh.mobile.DshApp.chatImportEnabled(ctx))
        if (body == null) {
            withdraw(if (mode == ChatImportLayer.Mode.MISSING) "plugin missing in this runtime" else "switched off")
            return null
        }
        runCatching {
            if (!layer.isFile || layer.readText() != body) layer.writeText(body)
            layer.setReadable(true, false)
        }.onFailure {
            Log.w(TAG, "chat import layer write failed: ${it::class.simpleName}: ${it.message}")
            return null
        }
        Log.i(TAG, "chat import layer ready: ${layer.absolutePath}")
        return layer
    }

    /**
     * 宽松 SemVer 比较：a 是否**大于** b（相等返回 false）。
     * 只处理数字段（1.2.3），prerelease 段截断后按数字比 —— 插件发版
     * 全是正式版，不需要完整 SemVer 规则。
     * v1.4.52: 改 internal，PluginMarket 的升级判定共用（防降级建议）。
     */
    internal fun semverGreater(a: String, b: String): Boolean {
        val pa = a.split('.').map { it.substringBefore('-').trim().toIntOrNull() ?: 0 }
        val pb = b.split('.').map { it.substringBefore('-').trim().toIntOrNull() ?: 0 }
        for (i in 0 until maxOf(pa.size, pb.size)) {
            val x = pa.getOrElse(i) { 0 }
            val y = pb.getOrElse(i) { 0 }
            if (x != y) return x > y
        }
        return false
    }


    /**
     * 引擎默认 shell 路径（v1.3.1，issue #18）。
     *
     * 首选自带 bash（`<engineRoot>/bin/bash`，门脚本与 /dev/tcp 都依赖 bash 特性）；
     * 若因解压不完整等原因缺失，退回 runtime 里的 `bin/sh`，再退回系统 toybox sh。
     * 绝不返回 Termux 前缀——那条路径在本机永远不存在。
     */
    fun shellPathFor(root: File): String {
        val bash = File(root, "bin/bash")
        if (bash.canExecute()) return bash.absolutePath
        val sh = File(root, "bin/sh")
        if (sh.exists()) return sh.absolutePath
        Log.w(TAG, "engine bash missing at ${bash.absolutePath}; falling back to /system/bin/sh")
        return "/system/bin/sh"
    }

    /**
     * 组装子进程环境变量。
     * PATH/LD_LIBRARY_PATH/PREFIX 对齐 Termux 布局，保证 bionic 二进制能找到依赖库。
     *
     * OPENSSL_CONF/SSL_CERT_FILE：Termux 编译的 node 将 OpenSSL 目录硬编码为
     * /data/data/com.termux/files/usr/etc/tls；设备共存真实 Termux 时 fopen 命中
     * EACCES → "OpenSSL configuration error" → node 启动即退（m1.1 真机事故根因，
     * 模拟器因无 com.termux 目录呈 ENOENT 静默通过故未暴露）。显式指回自带 etc/tls
     * 与宿主 Termux 彻底隔离。
     */
    fun buildEnv(ctx: android.content.Context, port: Int, bootId: String? = null): Array<String> {
        val root = engineRoot(ctx)
        // 运行权限模式（m1.24）：注入给 AI 侧感知，令其按模式调整执行行为
        val privMode = Privilege.getMode(ctx)
        // m1.29：按模式控制 AI 子进程能否用 su。engine/bin 在 PATH 首位，
        // 非 Root 模式往 engine/bin 放一个「拒绝执行」的 su 遮罩（覆盖 /system/bin/su），
        // Root 模式移除遮罩放行真 su。这样只有切到 Root 模式 AI 才提权。
        applySuGate(root, privMode)
        // m1.30：Shizuku 模式注入 shz 包装器（AI 显式 `shz <adb命令>` 走 ADB 级执行）；
        // 其他模式删除，AI 调 shz 将无命令。
        applyShzGate(root, privMode, port)
        // v1.1.0：notify/scr 包装器（所有模式可用——通知与无障碍是 App 自身能力，
        // 经 AgentBridge 127.0.0.1:3083 转发）。
        applyAgentGates(ctx, root)
        // v1.2.0 扩展环境：已激活扩展的 bin/lib 并入 PATH/LD_LIBRARY_PATH
        // （顺序：engine 自带 → 扩展 → 系统，保证 su/notify/scr 闸门优先级不被扩展覆盖）
        val extRoots = ExtensionManager.activeRoots(ctx)
        // JVM 扩展（openjdk 等）：Termux 的 java 入口靠 postinst 建链接（解包器不执行），
        // 本体在 lib/jvm/<ver>/bin —— 整段并入 PATH，java/javac/jar 全工具一次到位
        val jvmBins = extRoots.flatMap { ext ->
            File(ext, "lib/jvm").takeIf { it.isDirectory }
                ?.listFiles()?.mapNotNull { File(it, "bin").takeIf { b -> b.isDirectory } }
                ?: emptyList()
        }
        val env = mutableListOf(
            "PATH=" + (
                listOf(File(root, "bin"), File(root, "usr/bin")) +
                    extRoots.map { File(it, "bin") } + jvmBins +
                    listOf("/system/bin", "/system/xbin")
                ).joinToString(":"),
            "DSH_SHZ_PORT=${ShizukuHttpBridge.port(port)}",
            // 桥 token（v1.2.99）：只交给引擎子进程，供 scr/notify 等闸门脚本鉴权。
            // 第三方 App 拿不到 → 无法调用读屏/点击/通知等设备能力。
            "DSH_BRIDGE_TOKEN=${AgentBridge.currentToken().orEmpty()}",
            "DSH_BRIDGE_PORT=${AgentBridge.PORT}",
            "DSH_WEB_PORT=$port",
            // 桌宠桥 token（v1.4.21，PR #48 评审）：dsh-pet-bridge 插件 POST
            // /bubble 时带 X-DSH-Pet-Token 头；惰性生成，进程内稳定，不落盘。
            "DSH_PET_BRIDGE_TOKEN=${PetBridgeServer.currentToken()}",
            "LD_LIBRARY_PATH=" + (
                listOf(File(root, "lib"), File(root, "usr/lib")) +
                    extRoots.map { File(it, "lib") }
                ).joinToString(":"),
            "PREFIX=$root",
            // SHELL（v1.3.1，issue #18「终端错误」）：必须显式注入。
            // 引擎的 dsh-subprocess-local 按 `process.env.SHELL || os.userInfo().shell`
            // 推导默认 shell（terminalEnvironment），而 runtime 里的 node 是 Termux 官方
            // 构建——它在二进制内把 passwd 的 shell 硬编码成
            // /data/data/com.termux/files/usr/bin/bash（本机不存在，且与用户是否装过
            // Termux 无关）。不设 SHELL 时引擎就会拿这个坏路径去 resolveExecutable →
            // `subprocess-local: command "..." is not an executable file`（持久 bash
            // 工具与 Web 终端一起报错）。注入后 SHELL 优先级最高，且指向自带 bash。
            "SHELL=${shellPathFor(root)}",
            "HOME=${dshHome(ctx)}",
            "DSH_HOME=${dshHome(ctx)}",
            "TMPDIR=${tmpDir(ctx)}",
            "PORT=$port",
            "NODE_ENV=production",
            // Node 编译缓存（v1.5.2）：原生模式此前**完全没有**这个变量，而 Linux 模式
            // 一直有（`LinuxEngineLauncher` 注入 `/dsh/.node-compile-cache`）——
            // 也就是说「编译缓存省 ~1 秒」这条优化只对 Linux 模式生效，默认的原生
            // 模式一分钱没享受到。
            //
            // ★根目录**必须与 Linux 模式分开**：`LinuxEnvironmentManager.pruneCompileCache`
            // 会删掉「不属于当前 node 版本」的所有子目录，而两个模式用的是两个不同的
            // node（原生 engine/bin/node 是 bionic v24.x，容器里是 musl v22.x）。
            // 共用根目录 → 每次切模式，对方就把自己的缓存删光，来回切等于永久无缓存。
            // 分根后两边各自只留自己的版本目录，互不干扰。
            //
            // 是否需要给缓存内部再按版本分子目录：**不需要**。实测（Node 24.15.0，
            // `NODE_DEBUG_NATIVE=COMPILE_CACHE`）Node 用 `root + "/" + <版本>-<arch>-<hash>`
            // 直接拼路径，只读自己那个子目录，**从不 readdir 根目录、不碰兄弟目录**；
            // 在根下堆 6 个无关版本目录（5701 文件）后 300 模块 ESM 负载 344ms vs
            // 干净目录 355ms，差异在噪声内。所以「堆多了会变慢」不成立，
            // 真正要防的只有跨模式互删（上面那条）。
            "NODE_COMPILE_CACHE=${nativeCompileCacheDir(ctx).absolutePath}",
            // 取值统一小写（normal/shizuku/root），与 AGENTS 种子里 AI 读到的文档一致。
            // 此前注入 .name（ROOT）、种子写 lowercase（root）→ AI 按文档写
            // `[ "$DSH_ANDROID_PRIV_MODE" = "root" ]` 永远不成立，静默走错分支。
            "DSH_ANDROID_PRIV_MODE=${privMode.name.lowercase()}",
            // Android 标准环境（init 对普通进程的设定）。aapt / apksigner / zipalign 靠它
            // 判断「是否运行在 Android 上」，缺失时直接报 "ANDROID_DATA not set" 并退出
            // （扩展中心主推 android-buildtools，AI 又被种子引导使用这些工具 → 开箱即坏）。
            // 引擎进程环境会被所有子 shell 与扩展二进制继承，一处修复全局生效。
            "ANDROID_DATA=/data",
            "ANDROID_ROOT=/system",
            "ANDROID_STORAGE=/storage",
            // 权限三件套的单一驱动源（v1.2.52）：上游 dsh-base 用这一个变量同时决定
            // sandbox-policy.mode、approval.policy 与默认预设，保证三者组合一致。
            // Android 没有 landlock/seatbelt，任何受限模式都会让 shell 工具拒绝执行
            // （"no sandbox backend usable on host"），故固定 danger-full-access；
            // 真实安全边界是 App 的权限模式（Normal/Shizuku/Root）与 su 闸门。
            "DSH_PERMISSION_MODE=danger-full-access",
            *(bootId?.let { arrayOf("DSH_ANDROID_BOOT_ID=$it") } ?: emptyArray()),
        )
        // Perl/Ruby：编译期 @INC/$LOAD_PATH 硬编码 Termux 前缀（重写 shebang 碰不到），
        // 注入扩展内的库路径（Agent 实测注入后 json/openssl 等模块恢复正常）
        val perlLibs = extRoots.flatMap { ext ->
            File(ext, "lib/perl5").takeIf { it.isDirectory }
                ?.listFiles()?.filter { it.isDirectory }?.map { it.absolutePath } ?: emptyList()
        }
        val rubyLibs = extRoots.flatMap { ext ->
            // 真实布局 lib/ruby/<ver>/{,aarch64-linux-android}（Agent 实测：只注入
            // lib/ruby 不够 —— json.rb 在版本子目录下，且 json/ext/parser 在 arch 子目录）
            File(ext, "lib/ruby").takeIf { it.isDirectory }?.listFiles()
                ?.filter { it.isDirectory }
                ?.flatMap { ver ->
                    listOfNotNull(
                        ver.absolutePath,
                        File(ver, "aarch64-linux-android").takeIf { it.isDirectory }?.absolutePath,
                    )
                } ?: emptyList()
        }
        if (perlLibs.isNotEmpty()) env.add("PERL5LIB=" + perlLibs.joinToString(":"))
        if (rubyLibs.isNotEmpty()) env.add("RUBYLIB=" + rubyLibs.joinToString(":"))
        // git：编译期硬编码的系统级 gitconfig 指向 Termux 前缀 → 跳过（实测修复 git init）
        env.add("GIT_CONFIG_NOSYSTEM=1")
        // git 子命令查找路径（2026-10-05，Issue 反馈「git-remote-https 找不到」的根因）：
        // git 找 git-<cmd> 不靠 PATH，而靠编译期写死的 GIT_EXEC_PATH。Termux 包把它指向
        // /data/data/com.termux/files/usr/libexec/git-core —— 扩展装到别处后该目录不存在，
        // 于是 git-remote-https/http、git-upload-pack 等全部找不到（ELF 二进制内的路径
        // rewriteTermuxPaths 明确跳过，改不了）。GIT_EXEC_PATH 是官方支持的重定位机制
        // （git 文档 --exec-path："can also be controlled by setting the GIT_EXEC_PATH
        // environment variable"），一处注入即修复全部子命令。
        extRoots.firstOrNull { it.name == "git" }?.let { ext ->
            File(ext, "libexec/git-core").takeIf { it.isDirectory }?.let {
                env += "GIT_EXEC_PATH=${it.absolutePath}"
            }
            // 模板与系统配置同样硬编码 Termux 前缀：缺模板时 git init/clone 会告警或行为异常
            File(ext, "share/git-core/templates").takeIf { it.isDirectory }?.let {
                env += "GIT_TEMPLATE_DIR=${it.absolutePath}"
            }
            // 证书：git 经 libcurl 走 HTTPS，Termux 的 libcurl 编译期指向 Termux 证书路径。
            // 扩展闭包含 ca-certificates（git → openssl → ca-certificates），指向实装位置即可
            // （引擎侧 cert.pem 只在 runtime 根，扩展不共享）
            listOf("etc/tls/cert.pem", "etc/ssl/certs/ca-certificates.crt", "etc/ca-certificates.crt")
                .map { File(ext, it) }.firstOrNull { it.isFile }?.let {
                    env += "GIT_SSL_CAINFO=${it.absolutePath}"
                    env += "CURL_CA_BUNDLE=${it.absolutePath}"
                }
        }
        // ImageMagick：内置配置路径指向 Termux 前缀 → colors.xml 找不到，每次运行刷
        // "UnableToOpenConfigureFile `colors.xml'" 警告（Agent 实测：加此变量即干净 ✓）
        extRoots.firstOrNull { it.name == "imagemagick" }?.let { ext ->
            val etc = File(ext, "etc/ImageMagick-7")
            if (etc.isDirectory) env.add("MAGICK_CONFIGURE_PATH=" + etc.absolutePath)
        }
        // Python 扩展：Termux 二进制编译期 prefix 硬编码 /data/data/com.termux/files/usr，
        // 装进扩展根后找不到 stdlib，须显式指 PYTHONHOME=<扩展根>。
        // ⚠️ 只认扩展 id=python：imagemagick/lib 里是完整 stdlib 副本（连 os.py 都有，
        // 目录名/os.py 判据全被骗——PYTHONHOME 错指 imagemagick 实测事故）
        extRoots.firstOrNull { it.name == "python" }?.let { env += "PYTHONHOME=$it" }
        // 包管理器镜像（2026-10-05，Issue 反馈「pnpm 连不上 GitHub」）：
        // runtime 内没有任何 .npmrc，corepack/npm 默认走 registry.npmjs.org —— 国内直连常
        // 超时或被重置。三个变量覆盖三条路径，缺一不可：
        //   · COREPACK_NPM_REGISTRY —— corepack 拉取 pnpm/yarn 本体（corepack.cjs 内读取）
        //   · npm_config_registry    —— npm / pnpm 自身的包解析（小写环境变量是 npm 的规范形式）
        //   · NPM_CONFIG_REGISTRY    —— 大写别名，部分工具只认大写
        // 用户可通过设置里已导出的同名环境变量覆盖（种子文档也据此告诉 AI 如何换源）。
        listOf("COREPACK_NPM_REGISTRY", "npm_config_registry", "NPM_CONFIG_REGISTRY")
            .filterNot { System.getenv(it)?.isNotBlank() == true }
            .forEach { env += "$it=$NPM_REGISTRY_MIRROR" }
        // 编译工具链支持（AI 交叉编译清单实测）：
        // - GOTMPDIR：Termux go 的临时目录回退硬编码 /data/data/com.termux（不存在）→ 显式指到引擎 tmp
        // - LIBRARY_PATH：链接期库搜索（rust-lld/clang 的 -lunwind 等命中扩展 lib）
        // - CPATH：头文件搜索——ndk-sysroot 的 asm/types.h 在 include/<triple>/ 子目录，
        //   clang 内置的 $PREFIX 头路径是编译期硬编码、指向已不存在的 Termux 前缀
        // - RUSTFLAGS：rustc 传给 rust-lld 的额外 -L（LIBRARY_PATH 对 lld 不生效）
        tmpDir(ctx).takeIf { it.isDirectory }?.let { env += "GOTMPDIR=$it" }
        val libPaths = (listOf(File(root, "lib")) + extRoots.map { File(it, "lib") })
            .filter { it.isDirectory }.joinToString(":")
        if (libPaths.isNotEmpty()) env += "LIBRARY_PATH=$libPaths"
        val incPaths = extRoots.flatMap { ext ->
            listOf(File(ext, "include"), File(ext, "include/aarch64-linux-android"))
        }.filter { it.isDirectory }.joinToString(":")
        if (incPaths.isNotEmpty()) env += "CPATH=$incPaths"
        extRoots.firstOrNull { it.name == "rust" }?.let {
            env += "RUSTFLAGS=-C link-arg=-L${it.absolutePath}/lib"
        }
        File(root, "etc/tls/openssl.cnf").takeIf { it.isFile }?.let { env += "OPENSSL_CONF=$it" }
        File(root, "etc/tls/cert.pem").takeIf { it.isFile }?.let { env += "SSL_CERT_FILE=$it" }
        // 公开数据根（Documents/dshdata 或 app external）：hardssh 用它发现
        // 用户手动放进 <root>/ssh 的私钥，并在表单里显示实际路径。
        userDataLocation(ctx)?.let { env += "DSH_ANDROID_USER_DATA=$it" }
        return env.toTypedArray()
    }

    /**
     * su 闸门（m1.29）：engine/bin 在 PATH 首位，控制 AI 子进程能否提权。
     * - 非 Root（普通/Shizuku）：写入一个拒绝执行的 su 遮罩 —— AI 调 su 立即报错退出，
     *   覆盖系统 /system/bin/su。已 root 且投过权也不放行（符合「只有切 Root 才允许」）。
     * - Root：删除遮罩，让 AI 走系统真 su（引擎整体已以 root 启动）。
     */
    private fun applySuGate(root: File, mode: PrivMode, guestView: Boolean = false) {
        val bindir = File(root, if (guestView) "linux-bin" else "bin").apply { mkdirs() }
        val suShim = File(bindir, "su")
        if (mode == PrivMode.ROOT) {
            if (suShim.exists()) {
                suShim.delete()
                Log.i(TAG, "su gate: ROOT mode, removed su shim (AI can su)")
            }
            return
        }
        // 非 Root：写拒绝遮罩（幂等，总是覆盖成正确内容）
        try {
            suShim.writeText((if (guestView) "#!/bin/sh\n" else "#!/system/bin/sh\n") +
                "# [dsh-android] su gate: priv mode != ROOT, deny su.\n" +
                "echo 'su: Permission denied (dsh-android: run as Root mode to gain su)' >&2\n" +
                "exit 1\n")
            suShim.setExecutable(true, false)
            if (!suShim.canExecute()) {
                // 某些 ROM 需显式 chmod；setExecutable 失败罕见，写日志即可
                Log.w(TAG, "su gate: chmod failed on su shim")
            }
            Log.i(TAG, "su gate: mode=$mode, su denied via shim in engine/bin")
        } catch (e: Exception) {
            Log.w(TAG, "su gate: write su shim failed: ${e.message}")
        }
    }

    /**
     * shz 闸门（m1.30，v1.6.x 起由门脚本资产接管）：engine/bin 在 PATH 首位，
     * 控制 AI 能否用 ADB 级能力。
     *
     * **历史坑**：本函数原先自己写一份 `shz`（只支持 `shz <cmd>`，POST 到
     * [ShizukuHttpBridge]），并在非 Shizuku 模式下 `delete()` 它。后来
     * `assets/gates/shz` 也注册进了 [applyAgentGates] 的部署清单 —— 两份实现
     * 抢同一个路径，部署顺序决定谁活下来：ROOT 模式下本函数把资产版删掉，
     * 于是 `shz uidump` / `shz appdocs` 直接消失，而 `grep '"shz"' EngineConfig`
     * 看起来又是「已注册」，极难排查。
     *
     * 现在只有一个实现：`assets/gates/shz`。本函数只保留「清理」职责 ——
     * 在完全没有特权（NORMAL 模式）的机器上删掉它，避免 AI 看到一个必然
     * 失败的入口。Shizuku / ROOT 两种模式都交给脚本自己按 `cap.shizuku`
     * 判定（脚本经桥调 /dev/shz，桥侧再查能力开关，双层把关）。
     *
     * 兼容性：脚本的 `*)` 分支保留了旧的 `shz <任意命令>` 语义，
     * 所以历史上依赖它的提示词仍然有效。
     */
    private fun applyShzGate(root: File, mode: PrivMode, @Suppress("UNUSED_PARAMETER") port: Int) {
        if (mode != PrivMode.NORMAL) return
        val shz = File(File(root, "bin"), "shz")
        if (shz.exists() && shz.delete()) {
            Log.i(TAG, "shz gate: mode=NORMAL, removed shz (no adb-level channel)")
        }
    }

    /**
     * Agent 能力包装器（v1.1.0）：notify / scr，全模式注入。
     * 二者都是 node fetch 到 AgentBridge (127.0.0.1:3083) 的薄包装：
     *  - notify [message]        → POST /notify（任务完成系统通知；AGENTS.md 约定任务完成必调）
     *  - scr dump                → GET  /screen（读屏：可见文本+坐标 JSON）
     *  - scr tap <x> <y>         → POST /tap 坐标点击
     *  - scr tap-text <文本>     → POST /tap 按文本点击（无障碍服务开启才可用）
     */
    /**
     * 把 assets/gates 下的门脚本部署到 `$root/bin`。
     *
     * @param bashPath 脚本 `exec` 的目标解释器。原生模式传引擎自带的 bionic bash；
     *   **Linux 模式必须传容器的 `/bin/bash`** —— 引擎里那个 bash 是 bionic 二进制，
     *   在 musl 容器内 dlopen 会报 `Error relocating /eng/bin/bash:
     *   rl_macro_display_hook: symbol not found`，于是 `dev`/`scr`/`loop`/`notify`
     *   等全部门脚本直接失效（v1.6.13 真机实测）。
     * @param libDir   `LD_LIBRARY_PATH` 前缀。Linux 模式传 `/usr/lib`（bionic 库目录
     *   对 musl 无意义，且把 engine/lib 塞进去只会误导 dlopen）。
     */
    /**
     * Linux 模式专用：重新部署门脚本，让它们 exec 容器内的 bash。
     *
     * 为什么必须单独做一遍：Linux 模式的引擎**不经过 [buildEnv]**（argv/env 全由
     * [LinuxEngineLauncher] 的 envVars 决定），所以 `applyAgentGates` 那份
     * 「exec @DSH_BASH@」不会被重写，`$root/bin` 里留的还是上次原生模式部署的版本 ——
     * 它们 exec 的是引擎自带的 **bionic** bash，在 musl 容器内 dlopen 直接失败：
     *
     *     Error relocating /eng/bin/bash: rl_macro_display_hook: symbol not found
     *
     * 结果就是 `dev` / `scr` / `loop` / `notify` / `device-*` 全部失效
     * （v1.6.13 真机实测：容器里只剩 shell 内建命令可用）。
     *
     * 容器内的 bash 由 Alpine 提供，路径固定 `/bin/bash`（bootstrap 保证存在，
     * 见 LinuxEnvironmentManager.BOOTSTRAP_PACKAGES）。
     */
    fun deployLinuxAgentGates(ctx: android.content.Context) {
        val root = engineRoot(ctx)
        // Linux PATH deliberately uses a gate-only directory first; the shared
        // engine/bin contains bionic bash/node and must never shadow guest tools.
        applySuGate(root, Privilege.getMode(ctx), guestView = true)
        applyAgentGates(
            ctx, root,
            bashPath = "/bin/bash", libDir = "/usr/lib",
            guestView = true,
        )
    }

    private fun applyAgentGates(
        ctx: android.content.Context,
        root: File,
        bashPath: String = File(root, "bin/bash").absolutePath,
        libDir: String = File(root, "lib").absolutePath,
        guestView: Boolean = false,
    ) {
        val bindir = File(root, if (guestView) "linux-bin" else "bin").apply { mkdirs() }
        try {
            // ── 门脚本：从 assets/gates 部署（v1.2.50）─────────────────────────
            // 此前 notify/scr/say 内嵌在 Kotlin 字符串里，每次调用 `exec node -e fetch`
            // 都要冷启一个 Node（实测 ~150ms/次 + 数十 MB 峰值内存；内存高水位时
            // scr dump 挂 >60s）。现改为 assets 里的纯 bash 脚本（配 _dsh_http.sh
            // 共享 HTTP 客户端），零 Node 冷启 + 内建超时。
            // 放在 assets 而非 Kotlin 字符串：避免 bash/Kotlin 双层转义（易错且难维护）。
            // 门脚本 shebang 用 #!@DSH_BASH@ 占位符：部署时替换为引擎 bash 的实际路径。
            // 必须用 bash（/dev/tcp 是 bash 特性；/system/bin/sh 是 toybox，不支持）。
            val broken = mutableListOf<String>()
            // psx/killx（v1.2.52 恢复）：v1.2.50 把门脚本从 Kotlin 字符串搬到 assets 时
            // 漏掉了这两个，但种子仍在教 agent 使用 → agent 照着调用得到 command not found
            // （Agent 审计 N8 实测）。它们解决的是真问题：agent 常以 `bash -c '... pkill -f X'`
            // 形式执行，完整命令行含 pattern 会命中自己并自杀，必须按 comm 匹配。
            listOf("_dsh_http.sh", "notify", "scr", "dev", "dev-sms", "dev-contacts", "dev-calendar", "dev-phone", "dev-sensors", "dev-location", "dev-packages", "dev-camera", "dev-linux", "dev-jobs", "dev-clip", "dev-nfc", "dev-geofence", "dev-record", "dev-dialog", "dev-verify", "say", "psx", "killx", "loop", "fast", "device-ping", "device-status", "device-control", "remind", "bt-radio", "wifi-radio", "media", "notify-reply", "hid", "mcp", "getperm", "grantperm", "revokeperm", "root", "shz", "vscreen", "report").forEach { name ->
                val dst = File(bindir, name)
                runCatching {
                    val text = ctx.assets.open("gates/$name").use { it.readBytes().toString(Charsets.UTF_8) }
                    // ⚠️ CRLF 剥离（v1.2.52 事故）：门脚本曾被以 CRLF 打进 APK，
                    // 首行变成 `#!/system/bin/sh\r` → 内核按字面找解释器，报
                    // "bad interpreter: No such file or directory"（误导性地像文件丢失）。
                    // 三个门脚本 100% 失效，而 notify/scr/say 是种子要求 agent 必用的能力。
                    // 根因是工作区文件在 .gitattributes 生效前就已以 CRLF 检出；此处
                    // 无条件剥离，作为不依赖构建环境行尾的兜底防线。
                    val normalized = text.replace("\r\n", "\n").replace("\r", "\n")
                    // ★Linux 容器模式（v1.7.6 真机）：容器里 **exec 不了 bionic bash/node**
                    //   —— musl 的 ld 不认 bionic ELF，内核只报 ENOENT，日志看着像
                    //   「bash / node 不存在」。真机实测连锁结果：
                    //     BIONIC: cleaner_exec FAIL … exec: line 5: …/bin/bash: not found
                    //     {"ok":false,"error":"node not found at …/engine/bin/node"}
                    //   → mcp 门起不来 → 设备工具（截图/点击/通知）在 Linux 模式下全缺席。
                    //   容器内改用发行版自带的 bash / node（启动器注入 DSH_ANDROID_CONTAINER
                    //   与 DSH_NODE）；原生模式这两个变量都不存在，行为一字不变。
                    val containerAware = normalized
                        // ① 解释器：容器里有 /bin/bash（Alpine 自带），宿主上只有 bionic
                        //    bash。**按存在性在运行时选**，不依赖部署时写死的路径 ——
                        //    同一份门脚本在两种模式下都成立。
                        .replace(
                            "  LD_LIBRARY_PATH=\"@DSH_LIBDIR@\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}\"; export LD_LIBRARY_PATH\n" +
                                "  exec \"@DSH_BASH@\" \"\$0\" \"\$@\"",
                            "  if [ -f /bin/bash ]; then exec /bin/bash \"\$0\" \"\$@\"; fi\n" +
                                "  LD_LIBRARY_PATH=\"@DSH_LIBDIR@\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}\"; export LD_LIBRARY_PATH\n" +
                                "  exec \"@DSH_BASH@\" \"\$0\" \"\$@\"",
                        )
                        // ② node 的候选解析已内置在 gates/mcp 资产里（见该文件注释）。
                    // ★shebang 也要跟着模式走（v1.7.6 真机，关键）：
                    //   `#!/system/bin/sh` 是 **bionic** 解释器，容器里不存在 →
                    //   runner 判定「bionic 二进制」后转交宿主 cleaner 执行，
                    //   而 cleaner 在 rootfs 命名空间里跑：既看不到 /data/user，
                    //   也看不到容器自己的 /usr/bin/node → 门脚本必然报
                    //   `node not found at <宿主路径>`（真机实测，重启后一直刷）。
                    //   容器里改用 Alpine 的 /bin/bash 当解释器：musl 原生，
                    //   runner 直接 exec，路径视图就是容器视图。
                    val withShebang = if (guestView) {
                        containerAware.replaceFirst("#!/system/bin/sh", "#!/bin/bash")
                    } else {
                        containerAware
                    }
                    dst.writeText(
                        withShebang.replace("@DSH_BASH@", bashPath).replace("@DSH_LIBDIR@", libDir),
                    )
                }.onFailure { Log.w(TAG, "agent gate $name deploy failed: ${it.message}") }
            }
            // planner-daemon 已于 v1.2.167 移除（用户要求：AI 用自己的工具做无障碍）

    // LAN 反向代理脚本（v1.2.160）：与 daemon 同一套部署方式（assets → tools）。
    // 为什么用 node 而不是 app 内手写 HTTP 代理：chunked/压缩/Cookie/特殊 URL
    // （plugins/??a.js,b.js）/WebSocket 升级，手写全都要自己处理 —— 实测反复出
    // 问题（白屏 / 0 字节资源 / 满屏乱码）。node 的 http 模块天然处理这些。
    // 门脚本旁的 node 辅助程序（v1.5.0）：`hid` 门脚本 exec 到 `tools/hid.mjs`。
    // 统一遍历部署 —— 此前只写死部署 lan-web-proxy.mjs，新增一个就要复制一段。
    runCatching {
        val toolsDir = File(dshHome(ctx), "tools").apply { mkdirs() }
        listOf("lan-web-proxy.mjs", "hid.mjs", "mcp-device.mjs").forEach { toolName ->
            runCatching {
                val src = ctx.assets.open("tools/$toolName")
                    .use { it.readBytes().toString(Charsets.UTF_8) }
                val dst = File(toolsDir, toolName)
                // 同插件：读不了就删掉重建（重装后 uid 变化导致 EACCES 的解法）
                val stale = !dst.isFile ||
                    runCatching { dst.readText() != src }.getOrDefault(true)
                if (stale) {
                    runCatching { dst.delete() }
                    if (!dst.isFile || runCatching { dst.readText() }.getOrNull() != src) {
                        dst.writeText(src)
                    }
                }
                dst.setReadable(true, false)
                dst.setReadable(true, true)
            }.onFailure { Log.w(TAG, "tool $toolName deploy failed: ${it.message}") }
        }
    }.onFailure { Log.w(TAG, "tools deploy failed: ${it.message}") }

            listOf("notify", "scr", "dev", "dev-sms", "dev-contacts", "dev-calendar", "dev-phone", "dev-sensors", "dev-location", "dev-packages", "dev-camera", "dev-linux", "dev-jobs", "dev-clip", "dev-nfc", "dev-geofence", "dev-record", "dev-dialog", "dev-verify", "say", "psx", "killx", "loop", "fast", "device-ping", "device-status", "device-control", "remind", "bt-radio", "wifi-radio", "media", "notify-reply", "hid", "mcp", "getperm", "grantperm", "revokeperm", "root", "shz", "vscreen", "report").forEach { File(bindir, it).setExecutable(true, false) }
            File(bindir, "_dsh_http.sh").setReadable(true, false)

            // 部署后自检（v1.2.52）：逐个校验首行不含 \r 且指向存在的解释器。
            // 失败不静默——写进 engine.log 并给出明确原因，避免「看起来像文件丢了」的误判。
            listOf("_dsh_http.sh", "notify", "scr", "dev", "dev-sms", "dev-contacts", "dev-calendar", "dev-phone", "dev-sensors", "dev-location", "dev-packages", "dev-camera", "dev-linux", "dev-jobs", "dev-clip", "dev-nfc", "dev-geofence", "dev-record", "dev-dialog", "dev-verify", "say", "psx", "killx", "loop", "fast", "device-ping", "device-status", "device-control", "remind", "bt-radio", "wifi-radio", "media", "notify-reply", "hid", "mcp", "getperm", "grantperm", "revokeperm", "root", "shz", "vscreen", "report").forEach { name ->
                val f = File(bindir, name)
                val head = runCatching {
                    f.inputStream().use { ins ->
                        val buf = ByteArray(128)
                        val n = ins.read(buf)
                        String(buf, 0, maxOf(n, 0), Charsets.UTF_8).lineSequence().first()
                    }
                }.getOrNull().orEmpty()
                when {
                    !f.isFile -> broken += "$name (missing)"
                    head.contains('\r') -> broken += "$name (CRLF in shebang: ${head.take(30)})"
                    // 解释器存在性检查只在原生模式成立。
                    // Linux 模式里 shebang 指向的是**容器内**路径（`/bin/bash`），
                    // 拿宿主 `File(...)` 去判必然 false —— 宿主 android 上根本没有
                    // `/bin/bash`（只有 `/bin/sh`）。结果是每个门脚本都被误报
                    // `interpreter missing: /bin/bash`，日志刷满 BROKEN，而真正的
                    // 失败原因（rootfs 里 bootstrap 没装 bash）反而被这条假报盖住。
                    // 容器模式下这项交给容器内自检，宿主侧只校验结构与 CRLF。
                    head.startsWith("#!") && !guestView &&
                        !File(head.removePrefix("#!").trim()).isFile ->
                        broken += "$name (interpreter missing: ${head.removePrefix("#!").trim()})"
                }
            }
            if (broken.isNotEmpty()) {
                Log.w(TAG, "agent gates BROKEN: ${broken.joinToString("; ")}")
            } else {
                Log.i(TAG, "agent gates: notify/scr/say/_dsh_http.sh deployed (bridge :${AgentBridge.PORT})")
            }

            // ── Android 编译桩 jar 预置（v1.2.107）────────────────────────────
            // 动机：AGENTS.md 原先教 Agent 自己跑 `extract-android-stub.py` 去提取
            // android.jar，但那是**开发机上的脚本** —— 设备上既没有该脚本、也没有
            // git 仓库可 pull，Agent 照着做只会扑空（主人实测反馈「那个 py 文件似乎
            // 不存在」）。现在改为随包发布、启动即落位，Agent 直接 `-cp ~/android.jar`。
            // 幂等：按字节数比对（体积固定，内容变化必然反映在长度上），命中就跳过。
            runCatching {
                val jar = File(EngineConfig.dshHome(ctx), "android.jar")
                val want = ctx.assets.open("android-stub/android.jar")
                    .use { it.available().toLong() }
                if (!jar.isFile || jar.length() != want) {
                    ctx.assets.open("android-stub/android.jar").use { ins ->
                        jar.outputStream().use { ins.copyTo(it) }
                    }
                    jar.setReadable(true, false)
                    Log.i(TAG, "android.jar staged: ${jar.length()} bytes (expected $want)")
                }
            }.onFailure { Log.w(TAG, "android.jar staging failed: ${it.message}") }

            // ── 终端 PTY 助手部署（v1.3.1，issue #18 第二层）─────────────────
            // 引擎的 Web 终端与持久 bash 工具要经 node-pty 申请伪终端，而 node-pty
            // 在 Android 无预编译产物。真正干活的是随包分发的原生助手 dsh_pty_exec
            // （native 层打成 libdsh_pty_exec.so 才被 AGP 收进 APK），这里把它落到
            // engine/bin 并给出执行位 —— targetSdk 28 豁免 W^X，可直接 execve。
            // 助手在引擎侧由 node-pty 兼容层（runtime 内）spawn，见
            // scripts/patch-node-pty-android.py。
            runCatching {
                deployPtyHelper(ctx, root)
            }.onFailure { Log.w(TAG, "pty helper deploy failed: ${it.message}") }
        } catch (e: Exception) {
            Log.w(TAG, "agent gates: ${e.message}")
        }
    }

    /**
     * 把原生 PTY 助手从 APK 的 native 库目录落到 `engine/bin/dsh_pty_exec`。
     *
     * ⚠️ 为什么读 APK 而不读 `applicationInfo.nativeLibraryDir`：后者里的
     * `libdsh_pty_exec.so` 由系统安装器解出，路径与名字都带 lib 前缀，且**只在
     * 装了原生库的目录下存在**；直接从 APK 里取条目可以保证与本次运行的代码
     * 同版本（增量更新后 nativeLibraryDir 可能滞后）。条目是 stored（未压缩），
     * 读取很快。
     *
     * 幂等：按字节长度比对（体积固定，改动必然反映在长度上），命中即跳过，
     * 避免每次启动都写盘。
     */
    private fun deployPtyHelper(ctx: android.content.Context, root: File) {
        val dst = File(File(root, "bin").apply { mkdirs() }, PTY_HELPER_NAME)
        val apk = ctx.applicationInfo.sourceDir ?: return
        // 按设备实际 ABI 找条目：APK 里同时可能带多个架构目录
        val want = runCatching {
            java.util.zip.ZipFile(apk).use { zf ->
                zf.entries().asSequence()
                    .firstOrNull { it.name.endsWith("/lib$PTY_HELPER_NAME.so") }
                    ?.size ?: -1L
            }
        }.getOrDefault(-1L)
        if (want <= 0L) {
            Log.w(TAG, "pty helper missing in APK — terminal will be unavailable")
            return
        }
        val upToDate = dst.isFile && dst.length() == want && dst.canExecute()
        if (upToDate) return
        // 覆盖前先删：旧版本可能正被引擎子进程占用（Text file busy）
        runCatching { dst.delete() }
        java.util.zip.ZipFile(apk).use { zf ->
            val e = zf.entries().asSequence()
                .firstOrNull { it.name.endsWith("/lib$PTY_HELPER_NAME.so") } ?: return
            zf.getInputStream(e).use { ins ->
                dst.outputStream().use { ins.copyTo(it) }
            }
        }
        // 执行位对所有用户落地后再交给引擎（同 uid，但 SELinux 会看 mode）
        dst.setReadable(true, false)
        dst.setExecutable(true, false)
        Log.i(TAG, "pty helper deployed: ${dst.absolutePath} (${dst.length()} bytes)")
    }

    private const val TAG = "EngineConfig"

    /** Node 编译缓存刷盘器（assets/android-plugins/ 下的 CJS，随 engine 目录部署）。 */
    private const val COMPILE_CACHE_FLUSHER = "node-compile-cache-flusher.cjs"

    /** 原生 PTY 助手文件名（APK 内为 lib<name>.so，落盘后去掉 lib 前缀与扩展名） */
    private const val PTY_HELPER_NAME = "dsh_pty_exec"

    // ==================== Linux 运行器（免 root seccomp 容器）====================

    /**
     * 把 Linux 用户态运行器从 APK 落到 `filesDir/linux/runner/dsh_alpine`。
     *
     * 与 [deployPtyHelper] 同一套理由与做法（读 APK 而不是 nativeLibraryDir，
     * 按字节长度做幂等判据），但落点不同：它属于 Linux 工作区而不是 engine。
     *
     * ⚠️ 这个二进制是 **freestanding 静态 ET_EXEC、固定基址 0x2000000000**：
     * 它用 seccomp BPF 比对 `instruction_pointer` 来识别自己的裸 svc 桩，
     * 地址若随 ASLR 变化，白名单就失效（整个方案崩掉）。所以构建时必须
     * `-Wl,--image-base=0x2000000000 -Wl,-no-pie`，见 src/main/cpp/CMakeLists.txt。
     * 校验时用 [isFixedBaseLinuxRunner] 复核，避免将来构建配置被动过还悄悄发布。
     *
     * @return 落盘后的文件；APK 里没有该条目时返回 null
     */
    fun deployLinuxRunner(ctx: android.content.Context): File? {
        val dir = File(File(ctx.filesDir, "linux").apply { mkdirs() }, "runner").apply { mkdirs() }
        val dst = File(dir, LINUX_RUNNER_NAME)
        val apk = ctx.applicationInfo.sourceDir ?: return null

        // ★已部署且 APK 没变时，不再打开 APK。
        //
        // 原来每次冷启都要 `ZipFile(apk)` 打开那个 28.5MB 的 base.apk 找到
        // `lib/arm64-v8a/libdsh_alpine.so` 的 entry 只为读它的 size，
        // 判断要不要重推。实测 150~250ms，而判据可以缓存：APK 在进程生命周期内
        // 不会变（被更新时进程早已重启）。指纹取 (APK 长度, APK mtime)，
        // 任一变化即失效，走原校验。
        val apkFile = File(apk)
        val apkLen = apkFile.length()
        val apkMtime = runCatching { apkFile.lastModified() }.getOrDefault(0L)
        val cached = runnerStamp
        if (cached != null && dst.isFile && dst.canExecute() &&
            cached.first == apkLen && cached.second == apkMtime && cached.third == dst.length()
        ) {
            return dst
        }

        val want = runCatching {
            java.util.zip.ZipFile(apk).use { zf ->
                zf.entries().asSequence()
                    .firstOrNull { it.name.endsWith("/lib$LINUX_RUNNER_NAME.so") }
                    ?.size ?: -1L
            }
        }.getOrDefault(-1L)
        if (want <= 0L) {
            Log.w(TAG, "linux runner missing in APK — Linux workspace unavailable")
            return null
        }

        // ★v1.7.8：只比长度会漏掉「等长但内容变了」的 loader。
        //   dsh_alpine.c 的改动常常是等长替换（把 4 处 PATH 字面量换成宏、再加一行
        //   #define），重编出来的 .so 字节数可以完全一样 —— 于是这里判 upToDate、
        //   不覆盖，容器里永远跑着旧 loader。此时「源码改了、.so 也重编了」全对得上，
        //   只有真机行为不对（本次实测踩到：PATH 修完仍 `scr: not found`）。
        //   补一条时间判据：部署产物必须不早于 APK 本身。
        val upToDate = dst.isFile && dst.length() == want && dst.canExecute() &&
            dst.lastModified() >= apkMtime
        if (upToDate) {
            runnerStamp = Triple(apkLen, apkMtime, dst.length())
            return dst
        }

        // 覆盖前先删：旧版本可能正被运行中的容器占用（Text file busy）
        runCatching { dst.delete() }
        java.util.zip.ZipFile(apk).use { zf ->
            val e = zf.entries().asSequence()
                .firstOrNull { it.name.endsWith("/lib$LINUX_RUNNER_NAME.so") } ?: return null
            zf.getInputStream(e).use { ins ->
                dst.outputStream().use { ins.copyTo(it) }
            }
        }
        dst.setReadable(true, false)
        dst.setExecutable(true, false)
        runnerStamp = Triple(apkLen, apkMtime, dst.length())
        Log.i(TAG, "linux runner deployed: ${dst.absolutePath} (${dst.length()} bytes)")
        return dst
    }

    /**
     * 复核运行器确实是**固定基址的 ET_EXEC**。
     *
     * 只读 ELF 头前 32 字节，不解析段表：`e_type`（偏移 16，小端 2 字节）必须是
     * 2（ET_EXEC）而不是 3（ET_DYN / PIE）；`e_entry`（偏移 24，8 字节）必须落在
     * `[LINUX_RUNNER_BASE, LINUX_RUNNER_BASE + 1MB)`。
     *
     * 为什么必须复核：这两个属性由构建配置保证，任何人不小心删掉
     * `-Wl,--image-base` 或加上 `-pie`，产物仍能编译、仍能启动小命令，
     * 但**运行一段时间后会在某个 handler 里莫名崩溃**——排查成本极高。
     * 在部署期一次性拒绝，比线上随机崩溃好得多。
     */
    fun isFixedBaseLinuxRunner(f: File): Boolean {
        if (!f.isFile || f.length() < 64) return false
        return runCatching {
            f.inputStream().use { ins ->
                val h = ByteArray(32)
                if (ins.read(h) < 32) return@use false
                if (h[0] != 0x7F.toByte() || h[1] != 'E'.code.toByte() ||
                    h[2] != 'L'.code.toByte() || h[3] != 'F'.code.toByte()
                ) return@use false
                if (h[4].toInt() != 2) return@use false          // ELFCLASS64
                val type = (h[16].toInt() and 0xFF) or ((h[17].toInt() and 0xFF) shl 8)
                if (type != 2) return@use false                   // 必须 ET_EXEC
                var entry = 0L
                for (i in 0 until 8) entry = entry or ((h[24 + i].toLong() and 0xFF) shl (8 * i))
                entry >= LINUX_RUNNER_BASE && entry < LINUX_RUNNER_BASE + 0x100000L
            }
        }.getOrDefault(false)
    }

    /**
     * 在 Linux 容器内执行命令的完整 argv 前缀。
     *
     * 用法示例（执行 rootfs 内的 `node --version`）：
     * ```
     * buildList {
     *     addAll(EngineConfig.linuxContainerArgv(ctx, rootfs))
     *     add("/usr/bin/node"); add("--version")
     * }
     * ```
     *
     * 参数契约（dsh-alpine 的 CLI）：`dsh_alpine ROOTFS INTERP GUEST ...`，
     * 其中 ROOTFS 是宿主绝对路径、INTERP 与 GUEST 是 rootfs 内路径。
     */
    fun linuxContainerArgv(
        ctx: android.content.Context,
        rootfs: File,
        interp: String = LINUX_DEFAULT_INTERP,
    ): List<String> {
        val runner = File(File(File(ctx.filesDir, "linux"), "runner"), LINUX_RUNNER_NAME)
        // ★必须带上 /data/data 这条 bind，否则「执行器跑的容器」与「引擎跑的
        //   容器」看到的是两套文件系统（v1.6.18）。
        //
        // 背景：引擎启动走 [LinuxEngineLauncher.buildEngineArgv]，那里有完整的
        // buildBinds()（/eng /ws /dsh + /data/data /data/user /storage 等十几条）。
        // 但 LinuxContainerRunner.shell() 走的是**这个函数**，原来只返回三个参数
        // （runner rootfs interp），一条 bind 都没有。
        //
        // 后果是「按宿主路径传参」在两条路径上一条通一条不通：
        //   LinuxActivity.startFrameServer() 传 /data/data/<pkg>/files/dshframe.bin
        //   → 引擎那条路能写（有 bind）
        //   → runner.shell() 这条路容器里根本没有 /data/data → 写失败
        //   实测（模拟器 dsh34）：captureCompositor() 报 WLSHOT_NOSTART，
        //   /tmp/wlshot.log 里是
        //     FAIL open /data/data/app.dsh.mobile/files/dshframe.bin: No such file
        //   而产线注释还写着「该目录已由 buildBinds 映射进容器」—— 那句对
        //   shell() 这条路从来不成立。
        //
        // 修法：把 LinuxActivity 真正需要的那一条挂上。只挂 /data/data 而不是
        // 整个 buildBinds()：
        //   · buildBinds 需要 Context 里的工作区/外置存储判断，且那条表是给
        //     「引擎要访问用户工作区」设计的；
        //   · 执行器只被 App 自己调用来跑安装/帧服务/诊断，它的用途就是操作
        //     私有目录，挂私有根足够且最小。
        // 需要更多路径时再逐条加，不要整表复制 —— 两处表迟早会分叉。
        //
        // v1.7.8 复查追加第二条：引擎根 /eng。
        //
        // 这条是给 `dev linux exec` 用的（LinuxCap.exec -> LinuxContainerRunner）。
        // 门脚本（scr / dev / loop / notify…）都装在 engineRoot/bin，而容器内
        // PATH 首位是 /eng/bin —— 但此前执行器这条路既不挂 /eng，PATH 里也没有
        // /eng/bin，于是 `dev linux exec "scr dump"` 一律 127: scr: not found，
        // 用户看到的却是「门脚本坏了」。引擎自己那条路有 /eng（buildBinds 第一条），
        // 所以同一个命令「AI 直接跑」与「AI 让容器跑」表现不同，很难定位。
        //
        // 仍然只挂这两条，不整表复制：执行器的用途是安装/帧服务/诊断 + 门脚本，
        // 不需要用户工作区（那由引擎侧的 buildBinds 负责）。
        val priv = File("/data/data")
        val binds = if (priv.isDirectory) listOf("-m", "/data/data:/data/data") else emptyList()
        val eng = engineRoot(ctx)
        val engBind =
            if (eng.isDirectory) listOf("-m", "/eng:" + eng.absolutePath) else emptyList()
        return listOf(runner.absolutePath) + binds + engBind + listOf(rootfs.absolutePath, interp)
    }

    /**
     * 当前发行版的动态链接器在 rootfs 内的路径。
     *
     * 函数名保留历史（`linuxMuslInterp`），但现在**跟随当前发行版**：Alpine 返回
     * musl 的 `ld-musl-*`，Ubuntu 返回 glibc 的 `ld-linux-*`。用错的话容器连
     * 第一个程序都起不来（musl interp 加载 glibc 二进制报 `LOADER: preload FAIL`）。
     *
     * 保留旧名是为了不动全部调用点（容器执行器、引擎启动器、终端都用它）。
     * 新代码建议直接用 `LinuxRootfsCatalog.active(ctx).interpPath`。
     */
    fun linuxMuslInterp(ctx: android.content.Context): String {
        val opt = runCatching { LinuxRootfsCatalog.active(ctx) }.getOrNull()
        if (opt != null) return opt.interpPath
        // 目录尚未初始化（极早启动路径）时退回 Alpine 默认值
        return if (deviceAbiIsArm64()) "/lib/ld-musl-aarch64.so.1" else "/lib/ld-musl-x86_64.so.1"
    }

    private fun deviceAbiIsArm64(): Boolean {
        val abi = android.os.Build.SUPPORTED_ABIS.firstOrNull() ?: "arm64-v8a"
        return abi == "arm64-v8a" || abi == "aarch64"
    }

    /** 运行器文件名（APK 内为 lib<name>.so） */
    private const val LINUX_RUNNER_NAME = "dsh_alpine"

    /**
     * 运行器部署指纹：(APK 长度, APK mtime, 已部署文件长度)。
     *
     * 用于跳过「打开 APK 找 entry」这一步 —— 那是 28.5MB zip 的随机访问，
     * 实测每次冷启 150~250ms。APK 在进程生命周期内不变，所以只在应用被
     * 更新后（进程重启、length/mtime 变化）才需要重新核对。
     */
    @Volatile
    private var runnerStamp: Triple<Long, Long, Long>? = null

    /** 固定的映像基址；与 src/main/cpp/CMakeLists.txt 的 --image-base 必须一致 */
    private const val LINUX_RUNNER_BASE = 0x2000000000L

    /** Alpine musl 动态链接器（arm64）；x86_64 见 [linuxMuslInterp] */
    private const val LINUX_DEFAULT_INTERP = "/lib/ld-musl-aarch64.so.1"

    /**
     * npm 生态默认镜像。corepack / npm / pnpm 在 runtime 内无任何 .npmrc，
     * 默认 registry.npmjs.org 在国内网络下经常超时（实测反馈「pnpm 连不上」）。
     * 淘宝源为国内通用镜像，可被进程环境变量覆盖（见 buildEnv 的 filterNot 守卫）。
     *
     * v1.4.52: 插件中心「已安装」页的更新建议也改查此镜像 —— 引擎安装走镜像，
     * 建议若查官方源，官方有新版而镜像未同步时会显示一个**装不上**的更新
     * 建议（pet-bridge 0.3.1→0.3.3 死循环的次要成因），两边必须同源。
     */
    internal const val NPM_REGISTRY_MIRROR = "https://registry.npmmirror.com"
}
