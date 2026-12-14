package app.dsh.mobile.engine

import android.content.Context
import android.os.Build
import android.os.SystemClock
import android.util.Log
import org.json.JSONObject
import org.tukaani.xz.XZInputStream
import java.io.BufferedInputStream
import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FilterInputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.Proxy
import java.net.URL
import java.nio.charset.StandardCharsets
import java.nio.file.FileVisitResult
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.SimpleFileVisitor
import java.nio.file.attribute.BasicFileAttributes
import java.util.ArrayDeque
import java.util.concurrent.locks.ReentrantLock
import java.util.Collections
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.zip.GZIPInputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore

/**
 * 环境扩展管理器（v1.2.1 重构：Termux 仓库实时安装）。
 *
 * 下载源：Termux 官方仓库的国内镜像（TUNA/USTC/BFSU，官方兜底）——解决用户真机
 * GitHub Releases 全超时的问题。安装链路：
 *   Packages.gz 索引 → 依赖闭包解析 → 逐包 .deb（SHA256 强校验）→
 *   ar 归档 → data.tar.xz → tar 解包（GNU longname / PAX / symlink / 硬链接）→
 *   usr/ 前缀拍平 → 恢复可执行位 → rename 原子发布。
 * 相比预打包 zip：版本永远最新、国内直连快、无需人工维护包仓库。
 *
 * 三态判定（UI 红黄绿）：
 *  - 红  NOT_DOWNLOADED：extensions/<id>/ 无 .ext-version 标记
 *  - 黄  DOWNLOADED    ：已安装但未激活（并入引擎 PATH 需激活+重启引擎）
 *  - 绿  ACTIVATED     ：已激活（下次引擎重启后二进制进入 PATH/LD_LIBRARY_PATH）
 */
class ExtensionManager(private val ctx: Context) {

    // ================= 数据模型 =================

    data class Extension(
        val id: String,
        val name: String,
        val category: String,
        /**
         * 分类的**稳定键**（lang / build / debug / cross / media）。
         *
         * 为什么不能只用 [category]：它是**本地化显示名**，中文 catalog 里是
         * 「语言运行时」，英文是 "Language runtimes"。过去着色靠 `when (category)`
         * 同时列出两种语言的字符串来匹配 —— 一旦资源语言与 catalog 语言不一致
         * （比如系统 zh 但 App 语言设了 en），两边都匹配不上，所有图标掉进
         * else 分支变成同一种紫色（用户实测反馈「图标怎么都灰了/都紫了」）。
         *
         * 有了稳定键，着色再也不依赖语言。
         */
        val categoryKey: String = "",
        val desc: String,
        val bins: List<String>,
        val packages: List<String>,
        val iconRes: String = "",
        /**
         * 额外构件（非 Termux 仓库来源的文件，如 android.jar）。
         * catalog 声明 url + sha256 + dest（扩展内相对路径），安装时下载并强校验，
         * 与 deb 走同一条 SHA-256 校验链路。空 = 该扩展不需要额外构件。
         */
        val artifacts: List<Artifact> = emptyList(),
        /**
         * APK 型扩展（v1.2.127）：非 Termux 包，而是**独立 Android 应用**的 APK。
         * 安装流程 = 下载 + SHA-256 校验 + PackageInstaller 触发系统安装器
         * （用户点「安装」确认——Android 侧无法静默装第三方 App）。
         * state 检测按 [apkPackage] 的包名是否已装判断。
         */
        val apkUrl: String = "",
        val apkSha256: String = "",
        val apkPackage: String = "",
        /**
         * 可选多版本（v1.6.19）。空 = 只有默认那一版，行为与以前完全一致。
         *
         * 为什么要它：Alpine 仓库里同一家族常有多个共存版本 —— openjdk 有
         * 8/11/17/21，clang 有 15~20，php 有 82/83/84，lua 有 5.1~5.4。
         * 这些版本**不是升级关系而是并存关系**（openjdk17 与 openjdk21 可以
         * 同时装、各自有独立的 /usr/lib/jvm 目录），所以不能靠「装新替旧」，
         * 必须让用户明确选一个。
         *
         * 注意：`packages` 仍是「默认版本」的包名列表，versions 里每一项
         * 自带自己的 packages —— 安装时用选中项覆盖，不叠加。
         */
        val versions: List<ExtVersion> = emptyList(),
        /**
         * 仅 Linux（容器）模式可用（v1.6.20）。
         *
         * 存在这类条目的原因是两边仓库的能力并不对称：`gcovr` / `lcov` /
         * `gcc-arm-none-eabi` / `gcc-aarch64-none-elf` / `openocd` / `dtc`
         * 在 Alpine 里都有，Termux 仓库（3026 个包）里一个都没有。
         *
         * 所以不能因为「Termux 装不了」就把条目删掉 —— 那等于凭空丢掉 Linux
         * 模式下的能力；也不能照原样留着让用户在 Termux 模式点下载，那会拿到
         * `Package gcovr is not in the Termux repository index`。
         * 标 true 后：Termux 模式置灰并说明，Linux 模式正常安装。
         */
        val linuxOnly: Boolean = false,
        /**
         * 需要 Root 才能真的用起来（v1.6.21）。
         *
         * 与 [linuxOnly] 的区别：linuxOnly 是「这个包装不上」，rootOnly 是
         * 「装得上，但没 root 就是装个摆设」。组网类工具是典型 —— `tailscale` /
         * `wireguard-tools` / `openvpn` 都要建虚拟网卡（`/dev/net/tun`）或改
         * 路由表，App uid 打开 `/dev/net/tun` 直接被拒（实测
         * `Permission denied`），只有 root 下才 `TUN_OK`。
         *
         * 标 true 后：非 Root 模式下条目**仍可安装**（装完能给 root 用户用、
         * 也能拿来读 `--help`），但状态行会明确写「需要 Root」，而不是让用户
         * 装完、跑起来、拿到 `Permission denied` 才发现。
         */
        val rootOnly: Boolean = false,
    )

    /**
     * 一个可选版本。
     *
     * [id] 要稳定且可读（`openjdk17` / `lua5.4`），因为它是 pkgManager 的
     * 安装单位、也是「已装哪个版本」判据的唯一依据。不要用 "v17" 这种
     * 丢了家族名的写法 —— 多个扩展都叫 "v1" 时无法分辨。
     */
    data class ExtVersion(
        val id: String,
        val label: String,
        val packages: List<String>,
    )

    /** 额外构件：url 下载到扩展内 dest，sha256 强校验（非空时） */
    data class Artifact(
        val url: String,
        val dest: String,
        val sha256: String = "",
    )

    enum class ExtState { NOT_DOWNLOADED, DOWNLOADED, ACTIVATED }

    /** Packages 索引中的一个包 */
    private data class RepoPkg(
        val name: String,
        val version: String,
        val filename: String,
        val sha256: String,
        val size: Long,
        val depends: List<String>,
        /** 仓库声明的安装后体积（KB）；0 = 索引未提供。用于安装后体积核对 */
        val installedSizeKb: Long = 0L,
    )

    /** 延后落地的链接（symlink/硬链接），rename 发布后在最终目录创建 */
    private data class LinkJob(val linkRel: String, val target: String, val isSymlink: Boolean)

    // ============ 下载任务（进程级，独立于扩展中心 Activity 生命周期）============

    enum class TaskState { QUEUED, RUNNING, DONE, FAILED }

    /** 一个扩展下载任务的实时快照：UI 观察 [tasks] 流渲染进度 */
    data class ExtTask(
        val id: String,
        val name: String,
        val progress: Float,
        val stage: String,
        val state: TaskState,
        val error: String? = null,
    )

    /** 进程级 scope：任务不随扩展中心 Activity 的销毁/重建而取消（后台下载） */
    private val taskScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val _tasks = MutableStateFlow<Map<String, ExtTask>>(emptyMap())

    /** 扩展下载任务表（id → 快照）。UI 收集此流渲染进度；Activity 重建后自动恢复显示 */
    val tasks: StateFlow<Map<String, ExtTask>> = _tasks

    /**
     * [enqueue] 的原子占位集合：抢到 id 才启动任务。
     * 与 companion 里的 [installing] 分工不同 —— installing 表示「正在执行」，
     * 本集合表示「已被某个入口认领」，用于消除「判空与启动之间」的竞态窗口。
     * 由 [installTask] 的 finally 释放。
     */
    private val pendingIds = mutableSetOf<String>()

    /** 进度最小落库间隔（ms）：见 installTask 里 rep() 的节流说明。 */
    private val PROGRESS_EMIT_MIN_MS = 200L

    /** 并发上限：网络段允许 3 个扩展同时下载；解包/发布按扩展分锁（v1.2.41 起可并行） */
    private val dlSemaphore = Semaphore(3)

    private fun updateTask(id: String, f: (ExtTask) -> ExtTask) {
        _tasks.update { cur -> cur[id]?.let { cur + (id to f(it)) } ?: cur }
    }

    /**
     * 入队一个扩展安装任务并立即返回。任务在进程级 scope 上执行：
     * 网络下载段最多 3 个并发（[dlSemaphore]）；解包/发布段按扩展 id 分锁（不同扩展可并行，
     * 见 [INSTALL_LOCKS]，历史上「并发解包互删 tmp」的根因已随清理逻辑收窄而消除）。
     * 进度经 [tasks] 流广播，UI 收集渲染。
     * 退出扩展中心、销毁 Activity 均不影响任务执行（后台下载）。
     */
    fun enqueue(ext: Extension) {
        check(!RuntimeInstaller.installing) { "Runtime is being set up — wait for the engine to finish starting, then try again" }
        // ⚠️ 去重必须在**入队时原子地**完成，不能靠「这里 contains 就 return、那里 installTask 再判一次」：
        // 旧实现中，若第二条路径漏进来，installTask 抛的 IllegalStateException 会被它自己的
        // catch 吞掉并写成**同一个 id** 的 FAILED —— 把正在正常跑的那个任务快照改成失败，
        // UI 随即弹「安装失败」；而 installing 集合仍占着 id，用户再点下载时
        // 旧代码的 contains 分支直接 return → 按钮毫无反应。
        // 现在用 pendingIds 做原子占位：抢到才启动，抢不到就是真的在跑/在队列，直接忽略。
        val claimed = synchronized(pendingIds) {
            if (pendingIds.add(ext.id)) true else false
        }
        if (!claimed) return
        _tasks.update { cur ->
            val existing = cur[ext.id]
            if (existing != null &&
                (existing.state == TaskState.QUEUED || existing.state == TaskState.RUNNING)
            ) cur // 已在队列/执行中，去重
            else cur + (ext.id to ExtTask(ext.id, ext.name, 0f, "Queued…", TaskState.QUEUED))
        }
        taskScope.launch { installTask(ext) }
    }

    /**
     * 执行一个完整的扩展安装任务（挂起直至完成/失败）。
     * UI 入口用 [enqueue]（异步 + [tasks] 状态流），AI 通道可挂起直调。
     */
    suspend fun installTask(ext: Extension, report: (Float?, String) -> Unit = { _, _ -> }) {
        /** 上次把进度落进 StateFlow 的时间戳（见下方 rep() 的节流说明）。 */
        var lastEmit = 0L
        // check-then-act 必须原子：旧的 `contains` 后紧跟 `add` 是两次独立加锁，
        // 两个入口（UI enqueue 与 AI 通道 runBlocking 直调）可以同时通过检查 → 双装。
        val alreadyRunning = synchronized(installing) { !installing.add(ext.id) }
        if (alreadyRunning) {
            throw IllegalStateException("Extension ${ext.id} is already installing")
        }
        try {
            updateTask(ext.id) { it.copy(state = TaskState.RUNNING, stage = "Preparing…") }
            fun rep(p: Float?, s: String) {
                report(p, s)
                // ★节流（v1.10）：downloadTo() 每 64KB 回调一次，解包大包时一秒能回调几十上百次。
                // 每次 updateTask 都会推一次 StateFlow，UI 侧（哪怕只重绑一行）在高频下依然
                // 会被主线程 MessageQueue 灌满 —— 表现就是「装扩展时整机卡、最后弹无响应」。
                // 这里按「阶段文案变化 或 进度涨了 >=1% 或 距上次落库 >=200ms」才落一次，
                // 画面仍然是平滑的（1% 一格 / 每秒 5 次足够），但事件量下降两个数量级。
                val now = SystemClock.elapsedRealtime()
                val prevProgress = _tasks.value[ext.id]?.progress ?: 0f
                val stageChanged = s.isNotEmpty() && s != _tasks.value[ext.id]?.stage
                val jumped = p != null && kotlin.math.abs((p - prevProgress) * 100f) >= 1f
                if (stageChanged || jumped || now - lastEmit >= PROGRESS_EMIT_MIN_MS) {
                    lastEmit = now
                    updateTask(ext.id) { it.copy(progress = p ?: it.progress, stage = s.ifEmpty { it.stage }) }
                }
            }
            // ── APK 型扩展分支（v1.2.127）：下载 + 校验 + PackageInstaller ──
            if (ext.apkUrl.isNotBlank()) {
                installApkTask(ext, ext.apkUrl, ext.apkSha256) { p, s -> rep(p, s) }
                return
            }
            // 阶段 1：网络下载（可并发，每扩展独立 cacheDir）—— 0~0.95
            val permit = dlSemaphore.acquire()
            val downloaded = try {
                try {
                    downloadPhase(ext) { p, s -> rep(p, s) }
                } catch (e: Exception) {
                    // 自愈重试（v1.2.36 实测缺口）：镜像索引与 .deb 存在同步窗口，
                    // CDN 边缘可能先给出新版索引（文件名带新版本）而 .deb 尚未同步 →
                    // 四个镜像全 404（实测 ca-certificates_1:2026.08.13 全 404）。
                    // 换一个镜像作索引源重来一次即可拿到一致的那份索引。
                    Log.w(TAG, "download ${ext.id} failed, retrying once with another index mirror: ${e.message}")
                    rep(0f, "Retrying (switching mirror)…")
                    // ⚠️ 重试前清掉上一轮下到一半的 .deb：旧文件名带版本号，
                    // 索引换代后新旧不同名，旧文件不会被覆盖 → 永久占着 cacheDir
                    // （下载阶段抛错时只有 installPhase 的 finally 才清 cache，
                    // 而失败的安装根本走不到那里）。实测可残留数百 MB。
                    runCatching { File(ctx.cacheDir, "ext-${ext.id}").deleteRecursively() }
                    downloadPhase(ext, rotatePreferred = true) { p, s -> rep(p, s) }
                }
            } finally {
                dlSemaphore.release()
            }
            // 阶段 2：解包/发布（按扩展 id 加锁：同扩展互斥、不同扩展可并行；见 INSTALL_LOCKS）
            val installT0 = System.currentTimeMillis()
            val lock = installLockFor(ext.id)
            lock.lock()
            try {
                installPhase(ext, downloaded) { p, s -> rep(p, s) }
            } finally {
                lock.unlock()
                Log.i(TAG, "install ${ext.id}: unpack + publish took ${System.currentTimeMillis() - installT0}ms")
            }
            updateTask(ext.id) { it.copy(state = TaskState.DONE, progress = 1f, stage = "Done") }
            // 30s 后从任务表移除：防 UI 重建时把历史完成重放成 Toast，也防 map 无限增长
            taskScope.launch {
                kotlinx.coroutines.delay(30_000)
                _tasks.update { it - ext.id }
            }
        } catch (e: CancellationException) {
            updateTask(ext.id) { it.copy(state = TaskState.FAILED, stage = "Cancelled") }
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "install task ${ext.id}: ${e.message}")
            updateTask(ext.id) {
                it.copy(state = TaskState.FAILED, stage = e.message ?: "Install failed", error = e.message)
            }
            // 失败任务同样 30s 后移除（防重放/防增长）
            taskScope.launch {
                kotlinx.coroutines.delay(30_000)
                _tasks.update { it - ext.id }
            }
        } finally {
            installing.remove(ext.id)
            // 释放 enqueue 的占位，否则该扩展再也无法被 UI 入队（按钮永久无反应）
            synchronized(pendingIds) { pendingIds.remove(ext.id) }
            // 失败/取消时清掉下载缓存：installPhase 的 finally 只在解包阶段能跑到，
            // 而下载阶段就失败（镜像 404、校验不过）时，cacheDir 里的半成品 .deb
            // 没有任何路径会清理 → 永久残留（单扩展可达数百 MB）。
            // 成功路径由 installPhase 自己清理，这里再删一次是幂等的。
            if (_tasks.value[ext.id]?.state != TaskState.DONE) {
                runCatching { File(ctx.cacheDir, "ext-${ext.id}").deleteRecursively() }
            }
        }
    }

    // ================= 存储 =================

    private val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private val extRoot get() = File(EngineConfig.engineRoot(ctx), "extensions")

    init {
        // 启动清理：上次会话中断遗留的 .tmp-install（ANR/崩溃时发布中断的孤儿目录，
        // 实测 ffmpeg 遗留 136MB）。
        //
        // ⚠️ 这里只能清「真正的孤儿」：ExtensionManager **不是单例**，除 DshApp 的
        // lazy 单例之外，AgentBridge.extList/extCheck、SettingsActivity.refreshExtEntry、
        // EngineSupervisor 迁移都会各自 new 一个；而安装协议本身要求 UI 与 AI 反复
        // 轮询 /ext/list 等 state=green —— 于是安装过程中必然有新实例被构造出来。
        // 旧实现「无条件删光 extRoot 下所有 *.tmp-install」会把**正在解包**的临时
        // 目录整棵删掉。
        //
        // 实测后果（bun，负载 88MB）：解包中原目录被清空后，后续写盘重新建出半套
        // 负载，最终报「none of the executables declared by Bun (bun, bunx) were
        // installed (dir has 242 file(s))」—— 用户看到的是主程序缺失，与真实原因
        // （临时目录被并发清理）完全对不上。设备上造一个属主正确的
        // bun.tmp-install 再打开设置页即可稳定复现删除（属主为 root 时删不掉，
        // runCatching 会静默吞掉失败，看起来像「没这个 bug」）。
        //
        // 两道保护：① 进程内只清一次（清理本来只为「上次会话遗留」而设）；
        //          ② 跳过 installing 集合里正在安装的 id（同进程跨实例兜底）。
        if (startupCleanupDone.compareAndSet(false, true)) {
            runCatching {
                extRoot.listFiles()
                    ?.filter { it.isDirectory && it.name.endsWith(".tmp-install") }
                    ?.filterNot { installing.contains(it.name.removeSuffix(".tmp-install")) }
                    ?.forEach {
                        Log.i(TAG, "startup cleanup: removing orphan ${it.name}")
                        it.deleteRecursively()
                    }
            }
        }
        // 历史扩展补链迁移（v1.2.32）：旧版本（≤v1.2.30）安装的扩展没有 sh/env
        // 解释器补链（v1.2.31 新增），对已装扩展补齐 —— 否则 166 个 shebang 脚本
        // 仍报 bad interpreter（Agent 实测）。
        // v1.2.35：同时做声明 bins 核对 + 跨扩展解释器 shebang 升级（PATH 依赖 → 绝对直指）
        // v1.6.0-beta.15：同时补回「被 v1.7.12 落点守卫误拦」的入口软链。
        // 那时候相对 target 按扩展根解析，deb 里最常见的 `bin/x -> ../lib/x/x` 全被
        // 判越界跳过 —— 已装扩展里根本没有这条链，修判定只能救将来的安装。
        // 这里按安装期清单重放 + 按上游已知布局探测（见 ExtensionLinkRepair）。
        // v1.6.x 代码优化（2026-12-04）：这段「已装扩展补链迁移」原来**每次构造**
        // 都会整跑一遍 —— 读 26KB extensions/catalog.json + 逐扩展重建 sh/bash 软链
        // + 重放 link manifest + 探测声明的 bins。而 ExtensionManager 不是单例：
        // SettingsActivity 的 onResume、AgentBridge 的 /ext/list 与 /ext/check、
        // EngineSupervisor 迁移都会各 new 一个，于是打开一次设置页就在主线程重跑一遍。
        // 它本质是「给旧版本装好的扩展补课」的一过性迁移，同一进程跑一次足够
        //（新装扩展走 installPhase 里那一处 ensureShimInterpreters，不受影响）。
        if (startupMigrateDone.compareAndSet(false, true)) migrateInstalledExtensions()
    }

    /**
     * 已装扩展的一过性补链迁移（进程内只跑一次，由 [startupMigrateDone] 保证）：
     * 补 sh/env 解释器软链、声明名别名、重放被落点守卫拦掉的链接、探测缺失 bins。
     *
     * 幂等：已带标记的目录与已存在的软链都会被跳过，重复执行只是多花时间。
     */
    private fun migrateInstalledExtensions() {
        runCatching {
            val engine = EngineConfig.engineRoot(ctx)
            val binsOf = loadCatalog().associate { it.id to it.bins }
            // 只列一次目录：原来每个扩展都调一次 otherExtBins()，而它内部又整列一遍
            // extRoot —— N 个扩展就是 N 次全目录列举（N² 路径探测）落在主线程上。
            val allDirs = extRoot.listFiles() ?: emptyArray()
            allDirs
                .filter { it.isDirectory && File(it, MARKER).isFile }
                .forEach { dir ->
                    ensureShimInterpreters(dir, dir, engine, otherExtBins(dir, allDirs.toList()))
                    // 声明名与上游产物名不一致的（binutils 的 gar/gnm/…）先补别名
                    runCatching { ExtensionBinAliases.apply(dir.name, dir) }
                    // 被守卫拦掉的链接：先按清单重放，再按已知布局兜底
                    val manifest = File(dir, LINK_MANIFEST)
                    runCatching {
                        if (manifest.isFile) {
                            val n = ExtensionLinkRepair.replayManifest(
                                dir, manifest.readLines().filter { it.isNotBlank() })
                            if (n > 0) Log.i(TAG, "ext ${dir.name}: replayed $n link(s) from manifest")
                        }
                    }
                    val declared = binsOf[dir.name].orEmpty()
                    runCatching {
                        val healed = ExtensionLinkRepair.repairMissingBins(
                            dir, declared) { d, n -> binExists(d, n) }
                        if (healed.isNotEmpty()) {
                            Log.i(TAG, "ext ${dir.name}: healed missing bins " +
                                healed.joinToString(", ") { it.first + " -> " + it.second })
                        }
                    }
                    // 声明的 bins 全缺 = 负载没落地（历史残缺安装），启动日志留证据
                    val missing = declared.filterNot { binExists(dir, it) }
                    if (missing.isNotEmpty()) {
                        Log.w(TAG, "ext ${dir.name}: missing bins $missing (reinstalling this extension fixes it)")
                    }
                }
        }
    }

    private fun dirOf(id: String) = File(extRoot, id)
    private fun markerOf(id: String) = File(dirOf(id), MARKER)

    // ================= 清单 =================

    /** 按当前界面语言选择清单文件；无中文变体时回退到基础（英文）清单 */
    private fun catalogAsset(): String {
        val lang = runCatching { ctx.resources.configuration.locales[0].language }
            .getOrDefault("en")
        return if (lang == "zh") "extensions/catalog.zh-rCN.json" else "extensions/catalog.json"
    }

    /**
     * Catalog cache (v1.10).
     *
     * Why: [state] goes through [catalogById], which used to call [loadCatalog] --
     * i.e. **every** state query re-opened assets/catalog.json and parsed the whole
     * JSON (60 entries, several arrays each). The extension screen queries state
     * several times per row and once per download tick, so that alone was enough to
     * block the main thread for seconds and trip Android's ANR dialog.
     *
     * The catalog is a build-time asset: it cannot change while the process lives, so
     * one parse per asset language is enough. Keyed by asset name because the language
     * can change at runtime (the language switcher recreates activities, not the process).
     */
    private val catalogCache = java.util.concurrent.ConcurrentHashMap<String, List<Extension>>()

    private fun catalogById(id: String): Extension? =
        runCatching { loadCatalog().firstOrNull { it.id == id } }.getOrNull()

    fun loadCatalog(): List<Extension> {
        val asset = catalogAsset()
        catalogCache[asset]?.let { return it }
        val parsed = parseCatalog(asset)
        catalogCache[asset] = parsed
        return parsed
    }

    private fun parseCatalog(asset: String): List<Extension> {
        val raw = ctx.assets.open(asset).bufferedReader().use { it.readText() }
        val root = JSONObject(raw)
        val items = root.getJSONArray("items")
        return (0 until items.length()).map { i ->
            val o = items.getJSONObject(i)
            Extension(
                id = o.getString("id"),
                name = o.getString("name"),
                category = o.optString("category", "Extension"),
                categoryKey = o.optString("categoryKey", ""),
                desc = o.optString("desc", ""),
                bins = o.optJSONArray("bins")?.let { a -> (0 until a.length()).map { a.getString(it) } } ?: emptyList(),
                packages = o.optJSONArray("packages")?.let { a -> (0 until a.length()).map { a.getString(it) } } ?: emptyList(),
                iconRes = o.optString("iconRes", ""),
                artifacts = o.optJSONArray("artifacts")?.let { a ->
                    (0 until a.length()).map { i ->
                        val ao = a.getJSONObject(i)
                        Artifact(
                            url = ao.getString("url"),
                            dest = ao.getString("dest"),
                            sha256 = ao.optString("sha256", ""),
                        )
                    }
                } ?: emptyList(),
                // v1.4.25（issue #47）：APK 型扩展的三个字段此前**从未被解析**——
                // 数据类里有 apkUrl/apkSha256/apkPackage，但这里一直没赋值，于是
                // 永远为空字符串。后果：Offline ASR / 本地识别应用这类「独立 APK」
                // 扩展无论点多少次都走到 deb 下载路径，而它们的 packages 为空 →
                // 抛「List is empty」（v1.4.24 起是「catalog entry … is broken」）。
                // 用户报的正是这个：明明是有效条目，却被判成损坏。
                apkUrl = o.optString("apkUrl", ""),
                apkSha256 = o.optString("apkSha256", ""),
                apkPackage = o.optString("apkPackage", ""),
                versions = o.optJSONArray("versions")?.let { a ->
                    (0 until a.length()).map { vi ->
                        val vo = a.getJSONObject(vi)
                        ExtVersion(
                            id = vo.getString("id"),
                            label = vo.optString("label", vo.getString("id")),
                            packages = vo.optJSONArray("packages")
                                ?.let { pa -> (0 until pa.length()).map { pa.getString(it) } }
                                ?: emptyList(),
                        )
                    }
                } ?: emptyList(),
                linuxOnly = o.optBoolean("linuxOnly", false),
                rootOnly = o.optBoolean("rootOnly", false),
            )
        }
    }

    private fun mirrors(): List<String> {
        val raw = ctx.assets.open("extensions/catalog.json").bufferedReader().use { it.readText() }
        val arr = JSONObject(raw).optJSONArray("mirrors") ?: return emptyList()
        return (0 until arr.length()).map { arr.getString(it) }
    }

    /** 设备 ABI → Termux 仓库架构键（binary-aarch64 / binary-x86_64） */
    fun deviceAbiKey(): String =
        when (Build.SUPPORTED_ABIS.firstOrNull()) {
            "arm64-v8a", "aarch64" -> "aarch64"
            else -> "x86_64"
        }

    // ================= 三态 =================

    fun state(id: String): ExtState {
        // APK 型扩展（v1.2.127）：按 apkPackage 是否已装判断（不走扩展目录）
        val ext = catalogById(id)
        if (ext != null && ext.apkUrl.isNotBlank()) {
            val pkg = ext.apkPackage
            val installed = runCatching {
                ctx.packageManager.getInstalledPackages(0).any { it.packageName == pkg }
            }.getOrDefault(false)
            return if (installed) ExtState.ACTIVATED else ExtState.NOT_DOWNLOADED
        }
        val installed = markerOf(id).isFile
        if (!installed) {
            if (prefs.getBoolean(keyActivated(id), false)) {
                // 目录被手动清掉：惰性修正标记，避免幽灵激活
                prefs.edit().putBoolean(keyActivated(id), false).apply()
            }
            return ExtState.NOT_DOWNLOADED
        }
        return if (prefs.getBoolean(keyActivated(id), false)) ExtState.ACTIVATED else ExtState.DOWNLOADED
    }

    /**
     * 主程序是否存在（安装校验与健康检查共用）。
     * 不能只看 `<ext>/bin/`：Termux 的 openjdk 包把 java/javac/jar 放在
     * `lib/jvm/<ver>/bin/`（bin/ 下的入口靠 dpkg postinst 建链接，我们不执行），
     * 引擎侧是把 `lib/jvm/<ver>/bin` 整段并入 PATH 的。故按已知布局依次探测。
     */
    fun binExists(extDir: File, name: String): Boolean {
        if (File(extDir, "bin/$name").exists()) return true
        if (File(extDir, "usr/bin/$name").exists()) return true
        val jvm = File(extDir, "lib/jvm")
        if (jvm.isDirectory) {
            jvm.listFiles()?.forEach { v -> if (File(v, "bin/$name").exists()) return true }
        }
        return false
    }

    // ================= 健康检查（一键检测 / AI 自查） =================

    /**
     * 单个扩展的健康状况。判定依据（均为只读探测，不动目录）：
     *  - installed：版本标记存在（= 安装流程走完）
     *  - binsMissing：catalog 声明的可执行文件缺失（悬空软链也算缺失——exists() 会跟随链接）
     *  - danglingLinks：bin/ 下指向不存在目标的软链数（残缺安装的典型表征）
     *  - blockedDirs：目录树中「应用不可写」的目录（root 属主残留的指纹，会导致下次发布被拒）
     *  - ok：installed 且 binsMissing 为空 且 blockedDirs 为空
     */
    data class ExtHealth(
        val id: String,
        val name: String,
        val installed: Boolean,
        val version: String?,
        val binsMissing: List<String>,
        val danglingLinks: Int,
        val blockedDirs: List<String>,
        val active: Boolean,
    ) {
        val ok: Boolean get() = installed && binsMissing.isEmpty() && blockedDirs.isEmpty()

        /** 一句人话描述（UI/日志/AI 共用） */
        fun reason(): String = when {
            !installed -> "Not installed"
            blockedDirs.isNotEmpty() -> "Permission leftovers in ${blockedDirs.size} place(s) (force-clean with su, then reinstall)"
            binsMissing.isNotEmpty() -> "Main executables missing (${binsMissing.size}): ${binsMissing.take(4).joinToString(", ")}"
            danglingLinks > 0 -> "Only dangling symlinks ($danglingLinks); optional to fix"
            else -> "Healthy"
        }
    }

    /** 检测全部 catalog 扩展（只读，可在任意线程调用；目录树较深时耗时几十~几百 ms） */
    fun checkHealth(): List<ExtHealth> {
        val catalog = runCatching { loadCatalog() }.getOrDefault(emptyList())
        return catalog.map { ext -> checkOne(ext) }
    }

    private fun checkOne(ext: Extension): ExtHealth {
        val dir = dirOf(ext.id)
        val installed = markerOf(ext.id).isFile
        if (!installed) {
            return ExtHealth(ext.id, ext.name, false, null, emptyList(), 0, emptyList(), false)
        }
        val bin = File(dir, "bin")
        val missing = runCatching { ext.bins.filterNot { binExists(dir, it) } }.getOrDefault(emptyList())
        val dangling = runCatching {
            bin.listFiles()?.count {
                java.nio.file.Files.isSymbolicLink(it.toPath()) && !it.exists()
            } ?: 0
        }.getOrDefault(0)
        // 权限残留探测：浅层遍历，找出应用不可写的目录（root 属主 755 的指纹）
        val blocked = runCatching {
            dir.walkTopDown().maxDepth(3)
                .filter { it.isDirectory && !it.canWrite() }
                .take(5)
                .map { it.relativeTo(dir).path.ifEmpty { "." } }
                .toList()
        }.getOrDefault(emptyList())
        val active = prefs.getBoolean(keyActivated(ext.id), false)
        return ExtHealth(ext.id, ext.name, true, installedVersion(ext.id), missing, dangling, blocked, active)
    }

    /** 一键修复：对健康检查不通过的扩展排队强制重装（复用同一安装队列，走并发下载/串行发布） */
    fun repairBroken(): List<String> {
        val broken = checkHealth().filter { it.installed && !it.ok }.map { it.id }
        val catalog = runCatching { loadCatalog() }.getOrDefault(emptyList()).associateBy { it.id }
        broken.forEach { id -> catalog[id]?.let { runCatching { enqueue(it) } } }
        return broken
    }

    /** 已安装扩展的实际版本号（安装时从仓库索引记录），未安装返回 null */
    fun installedVersion(id: String): String? =
        markerOf(id).takeIf { it.isFile }?.readText()?.trim()?.takeIf { it.isNotEmpty() }

    fun isInstalling(id: String): Boolean = installing.contains(id)

    // ================= 安装主流程（阻塞，须在 IO/后台线程调用） =================

    /**
     * 从 Termux 镜像安装扩展（依赖闭包全自动）。装完【不自动激活】——
     * 激活由调用方决定（App UI 保持黄色态等用户确认；AI 通道 /ext/install 会自动激活）。
     *
     * @param report 进度（null = 仅更新阶段文案；0f = indeterminate）与阶段文案。
     *               failover 期间持续上屏，给用户「活着」的证据
     */
    /** 下载阶段产物：解包所需全部 .deb（cacheDir 内）+ 主包版本 + cacheDir 句柄 */
    private data class DownloadedDebs(
        val debs: List<File>,
        val mainVersion: String,
        val cacheDir: File,
        /** 闭包包元数据（含仓库声明的 Installed-Size，供安装后体积核对） */
        val pkgs: List<RepoPkg> = emptyList(),
    )

    /** 阶段 1：仓库索引 → 依赖闭包 → 逐包 .deb 下载（SHA256 强校验）。
     *  纯网络段，可多扩展并发（每扩展独立 cacheDir，互不干扰）；
     *  解包/发布在 [installPhase]。
     *  @param rotatePreferred 索引源改用 mirrors[1]（自愈重试：规避 CDN 陈旧索引） */
    private fun downloadPhase(
        ext: Extension, rotatePreferred: Boolean = false, report: (Float?, String) -> Unit,
    ): DownloadedDebs {
        val cacheDir = File(ctx.cacheDir, "ext-${ext.id}").apply { mkdirs() }
        val allMirrors = mirrors().ifEmpty {
            listOf("https://mirrors.tuna.tsinghua.edu.cn/termux/apt/termux-main")
        }
        report(0f, "Resolving dependency closure…")   // 0 = indeterminate：解析/索引阶段无确定字节量，UI 转旋转动画
        // v1.4.20（issue #47）：packages 为空时 first() 抛「List is empty」——
        // 报错完全不可读（用户以为 App 坏了）。catalog 条目既无 apkUrl 又无
        // packages 属于条目损坏，这里给出可操作的错误。
        if (ext.packages.isEmpty()) {
            throw IllegalStateException(
                "Catalog entry '${ext.id}' has no packages and no APK URL — " +
                    "the entry is broken; please report this with a screenshot"
            )
        }
        // v1.6.20：linuxOnly 条目在 Termux 模式下**必然**失败（包只存在于 Alpine
        // 仓库）。UI 已置灰并说明原因，这里是第二道防线 —— 防止 AI 通道或其他
        // 入口绕过 UI 直接调起安装，让用户看到「Package gcovr is not in the
        // Termux repository index」这种像 bug 的文案。
        if (ext.linuxOnly) {
            throw IllegalStateException(
                "Extension '${ext.name}' is only available in Linux container mode — " +
                    "switch the engine to Linux mode and install it from there"
            )
        }
        val preferred = if (rotatePreferred) allMirrors.getOrElse(1) { allMirrors.first() } else allMirrors.first()
        val index = fetchPackagesIndex(preferred) { s -> report(null, s) }
        val closure = resolveClosure(ext.packages, index)
        val mainPkg = index[ext.packages.first()]
            ?: throw IllegalStateException("Package ${ext.packages.first()} is not in the repository index")
        Log.i(TAG, "download ${ext.id}: ${closure.size} pkgs, ${closure.sumOf { it.size } / 1048576}MB index=${preferred}")
        // 包名清单：诊断「载荷错位」类问题（如 ffmpeg 目录出现 python3.14 —— Agent 实测）
        // 时用来核对闭包内容 —— 若是闭包污染此处直接可见
        Log.i(TAG, "download ${ext.id} closure: " + closure.joinToString(",") { it.name })

        // 逐包下载 + SHA256 强校验（进度按字节累计，占 0~0.95）
        val totalBytes = closure.sumOf { it.size }.coerceAtLeast(1)
        var done = 0L
        val debs = mutableListOf<File>()
        closure.forEachIndexed { idx, p ->
            // ★ 净化后再拼文件名（v1.7.12）。name/version 来自 Packages.gz 索引，
            //   索引一旦被篡改（镜像劫持 / TLS 被破），"../../../data/data/..." 这种
            //   名字会让 uid 1000 的 App 在**自己的权限范围内**读写任意位置。
            //   这是纵深缺口（前提已是镜像被破），但封住它成本几乎为零。
            val f = File(cacheDir, safeFilePart(p.name) + "_" + safeFilePart(p.version) + ".deb")
            val label = "${ext.name} package ${idx + 1}/${closure.size}"
            downloadDebWithFailover(allMirrors, p.filename, f, label, { s -> report(null, s) }) { frac ->
                report(((done + p.size * frac).toDouble() / totalBytes).toFloat() * 0.95f, "")
            }
            check(p.sha256.isEmpty() || RuntimeInstaller.sha256(f) == p.sha256.lowercase()) {
                // 校验失败必须顺手删掉这个坏文件：否则它以正式文件名留在 cacheDir，
                // 后续重试/自愈若命中故障路径，会把「已存在的坏文件」当成可用产物。
                runCatching { f.delete() }
                "SHA-256 verification failed: ${p.name} (corrupt mirror data?)"
            }
            done += p.size
            debs.add(f)
        }
        return DownloadedDebs(debs, mainPkg.version, cacheDir, closure)
    }

    /** 阶段 2：解包 → 拍平 usr/ → 可执行位 → 版本标记 → rename 原子发布 → 链接落地。
     *  只操作本扩展自己的 tmp/final 目录；调用方（installTask）需持该扩展的分锁。 */
    /**
     * APK 型扩展安装（v1.2.127）：下载 APK → SHA-256 强校验 → PackageInstaller
     * 触发系统安装器。**用户必须在系统弹窗里点「安装」**（第三方 App 无法静默装），
     * 点完后 state() 按包名检测为 green。下载进度 0~0.95，安装确认 0.95~1。
     */
    private suspend fun installApkTask(
        ext: Extension, apkUrl: String, apkSha256: String,
        report: (Float?, String) -> Unit,
    ) {
        val cacheDir = File(ctx.cacheDir, "ext-${ext.id}").apply { mkdirs() }
        val apkFile = File(cacheDir, "${ext.id}.apk")
        // 下载（GitHub release 直连；404/断点由调用方上层统一报错）
        report(0f, "Downloading APK…")
        val req = urllibRequest(apkUrl)
        java.net.HttpURLConnection.setFollowRedirects(true)
        val conn = (req.url.openConnection() as java.net.HttpURLConnection).apply {
            connectTimeout = 15_000; readTimeout = 60_000
            instanceFollowRedirects = true
        }
        conn.connect()
        val total = conn.contentLengthLong.coerceAtLeast(1)
        var done = 0L
        conn.inputStream.use { ins ->
            apkFile.outputStream().use { out ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = ins.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n)
                    done += n
                    report((done.toDouble() / total * 0.95f).toFloat(), "")
                }
            }
        }
        // SHA-256 强校验（与 deb 同链路）
        val sha = java.security.MessageDigest.getInstance("SHA-256").digest(apkFile.readBytes())
            .joinToString("") { b -> "%02x".format(b) }
        check(apkSha256.isBlank() || sha == apkSha256.lowercase()) {
            "APK SHA-256 mismatch (expected $apkSha256, got $sha)"
        }
        report(0.95f, "Waiting for user install…")
        // 装包提交统一走 ApkInstaller（与 App 自更新同一套 session + 回执实现）：
        // 旧实现拿 getLaunchIntentForPackage() 当 commit 的 IntentSender，等于没有回执
        // —— 用户取消/被拦/空间不足全都无从得知，只能傻等 10 分钟后报"未确认"。
        // ⚠️ 必须带 KIND_EXTENSION：扩展包不能触发应用自更新的收尾（清 update 目录等）。
        val resultIntent = android.content.Intent(ctx, app.dsh.mobile.update.InstallResultReceiver::class.java)
            .setAction(app.dsh.mobile.update.InstallResultReceiver.ACTION_INSTALL_RESULT)
            .putExtra(
                app.dsh.mobile.update.InstallResultReceiver.EXTRA_KIND,
                app.dsh.mobile.update.InstallResultReceiver.KIND_EXTENSION,
            )
        check(app.dsh.mobile.update.ApkInstaller.commit(ctx, apkFile, resultIntent)) {
            "APK install session could not be committed"
        }
        Log.i(TAG, "installApk ${ext.id}: session committed, waiting for user confirmation")
        // 轮询包名（用户点完「安装」后变 green；最长 10 分钟）
        val pkg = ext.apkPackage
        val deadline = System.currentTimeMillis() + 600_000L
        while (System.currentTimeMillis() < deadline) {
            kotlinx.coroutines.delay(3000)
            val installed = runCatching {
                ctx.packageManager.getInstalledPackages(0)
                    .any { it.packageName == pkg }
            }.getOrDefault(false)
            if (installed) {
                report(1f, "Installed")
                updateTask(ext.id) { it.copy(state = TaskState.DONE, progress = 1f, stage = "Installed") }
                Log.i(TAG, "installApk ${ext.id}: package $pkg installed")
                return
            }
        }
        throw IllegalStateException("APK install not confirmed within 10 min (user cancelled?)")
    }

    private fun urllibRequest(url: String) = java.net.URL(url).openConnection()

    private fun installPhase(ext: Extension, dl: DownloadedDebs, report: (Float?, String) -> Unit) {
        val finalDir = dirOf(ext.id)
        val tmpDir = File(extRoot, "${ext.id}.tmp-install")
        try {
            extRoot.mkdirs()
            // 清场：半截安装（目录无 marker）与重装（目录完整）统一删除旧目录——
            // 否则 tmp→finalDir 的 rename 对非空目标必失败；重装会清扩展目录（含用户手装内容）。
            // ⚠️ 只清自己的 tmp：历史上「清全部 .tmp-install」在并发安装时会删掉
            // 别的线程正在解包的目录（perl 实体被清光实锤）——串行锁已根治并发
            // v1.2.39：删除不可信（deleteRecursively 会静默跳过删不掉的节点）——
            // 残留（典型：Root 模式引擎以 root 属主写进扩展目录的文件）会让随后的
            // rename 撞 ENOTEMPTY，用户只看到笼统的「扩展目录发布失败」。此处核验 +
            // Root 模式自动强清 + 明确的残留清单（写进日志与异常文案）
            val staleDirs = purgeDir(finalDir) + purgeDir(tmpDir)
            if (staleDirs.isNotEmpty()) {
                Log.w(TAG, "install ${ext.id}: stale directories could not be removed ${staleDirs}")
            }

            // 解包（symlink/硬链接延后到 rename 之后创建——避免绝对链接指向临时目录）
            report(0.95f, "Unpacking and installing…")
            val pendingLinks = mutableListOf<LinkJob>()
            var totalEntries = 0
            dl.debs.forEach { deb ->
                val n = extractDeb(deb, tmpDir, pendingLinks)
                totalEntries += n
                // 逐包条目数入库日志：残缺安装（负载半套）时一眼可见是哪个包对不上
                Log.i(TAG, "extract ${ext.id}: ${deb.name} -> $n entries")
            }
            Log.i(TAG, "extract ${ext.id}: ${dl.debs.size} pkgs, $totalEntries entries total")

            // 额外构件（catalog 的 artifacts）：Termux 仓库里没有、但对功能必需的文件
            // （如 android-buildtools 的 android.jar）。下载到扩展内并做 SHA-256 强校验，
            // 与 deb 走同一条校验链路；失败即整体失败（宁可报错，不产出「看着装好了但用不了」）。
            if (ext.artifacts.isNotEmpty()) {
                report(0.96f, "Downloading extra artifacts…")
                ext.artifacts.forEach { art ->
                    val dst = File(tmpDir, art.dest)
                    dst.parentFile?.mkdirs()
                    downloadArtifact(art, dst) { s2 -> report(null, s2) }
                    Log.i(TAG, "artifact ${ext.id}: ${art.dest} (${dst.length()} bytes)")
                }
            }
            report(0.96f, "")

            // 拍平 usr/ 布局 → 可执行位 → 版本标记 → 原子发布
            flattenUsrLayout(tmpDir)
            restoreExecBits(tmpDir)
            rewriteTermuxShebangs(tmpDir, finalDir)
            rewriteTermuxPaths(tmpDir, finalDir)
            // 传 tmpDir：文件此刻还在临时目录，bin 存在性检查必须看 tmpDir；
            // shebang 文本里的路径由 finalDir 生成（rename 后才是真实路径）
            ensureShimInterpreters(tmpDir, finalDir, EngineConfig.engineRoot(ctx), otherExtBins(finalDir))
            File(tmpDir, MARKER).writeText(dl.mainVersion)
            if (!tmpDir.renameTo(finalDir)) {
                // 失败原因二选一：源缺失（解包被并发清场等）或目标残留非空（删不掉的文件）
                val srcOk = tmpDir.isDirectory
                val leftover = purgeDir(finalDir)
                if (!srcOk && leftover.isEmpty()) {
                    throw IllegalStateException("Extension publish failed: the temp directory was wiped after unpacking (${tmpDir.name})")
                }
                // 兜底（放在抛错之前！）：残留清不掉（通常是 root 属主目录）时改「合并发布」——
                // 把新内容逐项搬进旧目录，能覆盖就覆盖、同名目录递归合并；扩展整体照常可用，
                // 只有真正写不进去的条目会列为 failed。⚠️ v1.2.39 曾把这条分支写成「先抛错」，
                // 导致兜底永不执行（v1.2.40 修正顺序）。
                val failed = mergeMove(tmpDir, finalDir)
                if (failed.isNotEmpty() || !File(finalDir, MARKER).isFile) {
                    // ⚠️ v1.2.40 曾把这里做成「部分落地也算成功」→ 用户实测 19/19 green 但
                    // 主程序缺失（残留占位处写入被拒，新 payload 没落地、旧文件又没了）
                    // → 级联损坏更多扩展。v1.2.42 起：发布不完整一律判失败并**删掉版本标记**，
                    // 宁可显式报错，也不留「绿了但不能用」的假状态。
                    runCatching { File(finalDir, MARKER).delete() }
                    throw IllegalStateException(
                        "Extension publish incomplete: ${failed.size} new item(s) could not be written" +
                            (if (leftover.isNotEmpty()) ", and ${leftover.size} leftover(s) could not be removed (${leftover.take(3).joinToString(", ")}${if (leftover.size > 3) "…" else ""})" else "") +
                            ". These are usually root-owned placeholders written by a Root-mode engine: grant su and retry (the app force-cleans automatically), " +
                            "or delete the extension directory with a root-capable file manager and retry"
                    )
                }
            }
            report(0.99f, "")

            createLinks(finalDir, pendingLinks)
            report(1f, "")
            if (ext.id == "rust") ensureRustUnwindStub(finalDir)
            if (ext.id == "vim") patchVimLinks(finalDir)
            if (ext.id == "lua") patchLuaLinks(finalDir)
            // 目录声明名与上游产物名不一致时补别名（binutils：ar/nm/objdump/strip/ld
            // 在上游叫 gar/gnm/gobjdump/gstrip/ld.bfd —— issue #116）。放在主程序
            // 存在性校验**之前**，否则这类扩展会被判「装失败」并删掉版本标记。
            val aliased = ExtensionBinAliases.apply(ext.id, finalDir)
            if (aliased > 0) Log.i(TAG, "ext " + ext.id + ": created " + aliased + " bin alias link(s)")
            patchGradleLauncher(finalDir)
            // 发布后主程序存在性校验（v1.2.42 收严，Agent 实测「19/19 green 但主程序没落地」）：
            // 声明 bins **全部**缺失 = 依赖装上了、主程序没落地 → 判安装失败（删标记），
            // 避免假绿；部分缺失仅告警（个别包声明与产物不完全一致）。
            // 放在 createLinks 之后：deb 自带的软链（python3 → python3.14 等）此时已落地。
            val missingBins = ext.bins.filterNot { binExists(finalDir, it) }
            if (ext.bins.isNotEmpty() && missingBins.size == ext.bins.size) {
                runCatching { File(finalDir, MARKER).delete() }
                // ⚠️ 报错文案必须给出**真实**可能原因。旧文案一口咬定「权限残留 / 要 root」，
                // 而实测最常见的其实是传输层问题（.deb 下载被截断 → 二进制根本没落地，
                // 如 aapt/openjdk 解包后只剩 share/doc 与 legal/）。按这种文案去排查会
                // 白折腾 su 和文件管理器。这里把「已落地的文件数」一并报出来便于定位。
                val landed = finalDir.walkTopDown().count { it.isFile }
                throw IllegalStateException(
                    "Extension verification failed: none of the executables declared by ${ext.name} " +
                        "(${ext.bins.joinToString(", ")}) were installed (dir has $landed file(s)). " +
                        "Usually the download was incomplete or the package payload did not unpack — " +
                        "retry the install (a fresh download is attempted). If it keeps failing: " +
                        "grant su and retry (root-owned leftovers), or delete the extension directory " +
                        "with a root-capable file manager"
                )
            } else if (missingBins.isNotEmpty()) {
                Log.w(TAG, "extension ${ext.id}: missing bins $missingBins")
            }
            // 体积核对（v1.2.51）：把实际占用与仓库声明的 Installed-Size 对比。
            // 用户反馈「有些扩展装完比预期大很多」—— 根因是闭包里的每个包都带
            // include/（C 头文件）与 share/（man/info/doc/licenses）等运行时无用内容。
            // 这里只做**可见性**：正常/偏大都写进日志，偏差过大时告警，便于定位膨胀源。
            runCatching {
                val declaredKb = dl.pkgs.sumOf { it.installedSizeKb }   // 0 = 索引未提供
                val actualKb = dirSizeKb(finalDir)
                if (declaredKb > 0) {
                    val ratio = actualKb.toDouble() / declaredKb
                    val msg = "extension ${ext.id} size: actual=${actualKb / 1024}MB " +
                        "declared=${declaredKb / 1024}MB (${(ratio * 100).toInt()}%)"
                    if (ratio > 1.25) Log.w(TAG, msg + " — larger than declared; check include/share dirs")
                    else Log.i(TAG, msg)
                } else {
                    Log.i(TAG, "extension ${ext.id} size: actual=${actualKb / 1024}MB (no declared size in index)")
                }
            }
            Log.i(TAG, "extension ${ext.id} installed v${dl.mainVersion} (${dl.debs.size} pkgs, $totalEntries entries)")
        } finally {
            dl.cacheDir.deleteRecursively()
        }
    }

    // ================= 镜像与仓库索引 =================

    /** 单包 .deb 下载：按镜像顺序 failover，每次切换都上报阶段（用户可见），全部失败抛聚合错误 */
    private fun downloadDebWithFailover(
        mirrors: List<String>, filename: String, dest: File,
        label: String, onStage: (String) -> Unit, onProgress: (Float) -> Unit
    ) {
        var lastErr: Exception? = null
        for ((i, m) in mirrors.withIndex()) {
            try {
                onStage("$label · ${URL(m).host}")
                downloadTo("$m/$filename", dest, onProgress)
                return
            } catch (e: Exception) {
                lastErr = e
                Log.w(TAG, "deb fail: $m/$filename (${e.message})")
                dest.delete()
                if (i < mirrors.lastIndex) onStage("$label · ${URL(m).host} failed, switching to mirror ${i + 2}/${mirrors.size}…")
            }
        }
        throw IllegalStateException("$label: download failed on all ${mirrors.size} mirrors (${lastErr?.message})")
    }

    /** 拉取并解析 Packages.gz（按镜像顺序自动 failover，选第一个成功的；切换时上报阶段） */
    private fun fetchPackagesIndex(preferred: String, onStage: (String) -> Unit = {}): Map<String, RepoPkg> {
        val abiPath = "binary-${deviceAbiKey()}"
        var lastErr: Exception? = null
        // 优先用户目录排前的镜像，失败顺延
        val ordered = listOf(preferred) + mirrors().filter { it != preferred }
        for ((i, m) in ordered.withIndex()) {
            try {
                onStage("Fetching repo index · ${URL(m).host}")
                val url = "$m/dists/stable/main/$abiPath/Packages.gz"
                val gz = GZIPInputStream(ByteArrayInputStream(downloadBytes(url)))
                val index = parsePackages(gz)
                Log.i(TAG, "packages index from $m: ${index.size} pkgs")
                return index
            } catch (e: Exception) {
                lastErr = e
                Log.w(TAG, "mirror fail: $m (${e.message})")
                if (i < ordered.lastIndex) onStage("Mirror ${URL(m).host} unreachable, switching to mirror ${i + 2}/${ordered.size}…")
            }
        }
        throw IllegalStateException("All Termux mirrors are unreachable — check your network: ${lastErr?.message}")
    }

    /** 解析 apt Packages 文本索引（含续行过滤：缩进行属于上一键，直接忽略） */
    private fun parsePackages(gz: InputStream): Map<String, RepoPkg> {
        val text = gz.bufferedReader(StandardCharsets.UTF_8).use { it.readText() }
        val out = HashMap<String, RepoPkg>(2048)
        text.split("\n\n").forEach { block ->
            var name = ""; var ver = ""; var fn = ""; var sha = ""
            var size = 0L; var deps = emptyList<String>(); var installedKb = 0L
            block.lineSequence().forEach { line ->
                if (line.isEmpty() || line[0] == ' ' || line[0] == '\t') return@forEach
                val idx = line.indexOf(": ")
                if (idx <= 0) return@forEach
                val key = line.substring(0, idx)
                val v = line.substring(idx + 2).trim()
                when (key) {
                    "Package" -> name = v
                    "Version" -> ver = v
                    "Filename" -> fn = v
                    "SHA256" -> if (v.length == 64) sha = v
                    "Size" -> size = v.toLongOrNull() ?: 0L
                    "Installed-Size" -> installedKb = v.toLongOrNull() ?: 0L
                    "Depends" -> deps = v.split(",").map { it.trim() }.filter { it.isNotEmpty() }
                }
            }
            if (name.isNotEmpty() && fn.isNotEmpty()) {
                out[name] = RepoPkg(name, ver, fn, sha, size, deps, installedKb)
            }
        }
        check(out.isNotEmpty()) { "Packages index parsed to nothing" }
        return out
    }

    /** 依赖闭包（BFS）：剥版本约束，| 备选项依序取第一个索引中存在的 */
    private fun resolveClosure(wants: List<String>, index: Map<String, RepoPkg>): List<RepoPkg> {
        val out = LinkedHashMap<String, RepoPkg>()
        val queue = ArrayDeque(wants)
        while (queue.isNotEmpty()) {
            val name = queue.removeFirst()
            if (out.containsKey(name)) continue
            val p = index[name] ?: throw IllegalStateException("Package $name is not in the Termux repository index")
            out[name] = p
            p.depends.forEach { dep ->
                val candidates = dep.split("|").map { it.trim().substringBefore(' ').trim() }
                val hit = candidates.firstOrNull { index.containsKey(it) }
                    ?: candidates.firstOrNull { it.isNotEmpty() }
                if (!hit.isNullOrEmpty() && !out.containsKey(hit)) queue.addLast(hit)
            }
        }
        return out.values.toList()
    }

    // ================= .deb / tar 解包 =================

    /** ar 归档定位 data.tar.* 成员并解 tar（Termux .deb 为 data.tar.xz）；返回解出的条目数 */
    private fun extractDeb(deb: File, target: File, pending: MutableList<LinkJob>): Int {
        DataInputStream(BufferedInputStream(FileInputStream(deb))).use { din ->
            val magic = ByteArray(8)
            din.readFully(magic)
            check(String(magic, 0, 8, StandardCharsets.US_ASCII) == "!<arch>\n") {
                "Not a valid .deb: ${deb.name}"
            }
            while (true) {
                val h = ByteArray(60)
                try {
                    din.readFully(h)
                } catch (e: EOFException) {
                    break
                }
                val name = String(h, 0, 16, StandardCharsets.US_ASCII).trim().trimEnd('/')
                val size = String(h, 48, 10, StandardCharsets.US_ASCII).trim().toLongOrNull() ?: break
                if (name.startsWith("data.tar.")) {
                    val limited = LimitInputStream(din, size)
                    val tar: InputStream = when {
                        name.endsWith(".xz") -> XZInputStream(limited)
                        name.endsWith(".gz") -> GZIPInputStream(limited)
                        name.endsWith(".tar") -> limited
                        else -> throw IllegalStateException("Unsupported data.tar format: $name")
                    }
                    return untar(tar, target, pending)
                }
                skipFully(din, size + (size and 1))   // ar 成员 2 字节对齐
            }
            throw IllegalStateException("No data.tar member found in .deb: ${deb.name}")
        }
    }

    /**
     * tar 流解包。完整支持：目录/普通文件/symlink('2')/硬链接('1')、
     * GNU longname('L')、PAX 扩展头('x' 的 path record)。
     * 设备特殊文件与 mtime 一律忽略；symlink/硬链接延后到 createLinks() 落地。
     *
     * 完整性：只有读到全零结束块才算正常收尾；半截头/无结束块一律抛错 ——
     * 历史实现把 EOF 当「正常结束」静默 break，deb 不完整时会留下半套负载
     * 且安装仍标成功（Agent 实测「主包缺失、依赖在位」一类残缺安装的温床）。
     * @return 实际解出的条目数（调用方记日志）
     */
    private fun untar(input: InputStream, target: File, pending: MutableList<LinkJob>): Int {
        var entries = 0
        DataInputStream(BufferedInputStream(input)).use { din ->
            val bh = ByteArray(512)
            var gnuLongName: String? = null
            var paxPath: String? = null
            while (true) {
                // 手工填满 512B 头：区分「流尾」（0 字节）与「流中途截断」（1..511 字节），
                // readFully 的 EOFException 不携带已读字节数，无法区分二者
                var off = 0
                while (off < 512) {
                    val r = din.read(bh, off, 512 - off)
                    if (r < 0) break
                    off += r
                }
                if (off == 0) {
                    // dpkg-deb 产物必有零块结束标记；无标记即流尾 = 文件不完整
                    throw EOFException("tar stream ended without a closing block ($entries entries extracted) — the .deb may be incomplete")
                }
                if (off < 512) throw EOFException("tar header truncated ($off/512, $entries entries extracted)")
                if (bh.allZero()) break   // 结束块
                entries++
                val size = octal(bh, 124, 12)
                val type = bh[156].toInt().toChar()
                when (type) {
                    'L' -> {   // GNU longname：内容是下一个 entry 的真实名字
                        gnuLongName = readBodyString(din, size)
                        continue
                    }
                    'x' -> {   // PAX 扩展头：path record 覆盖下一个 entry 名
                        paxPath = parsePaxPath(readBodyString(din, size)) ?: paxPath
                        continue
                    }
                    'g' -> { skipBody(din, size); continue }   // PAX 全局头，忽略
                }
                var name = gnuLongName ?: paxPath ?: str(bh, 0, 100)
                gnuLongName = null; paxPath = null
                val prefix = str(bh, 345, 155)
                if (prefix.isNotEmpty()) name = "$prefix/$name"
                val linkname = str(bh, 157, 100)

                // 前导 '/' 的条目（vim 等包混用 './data/...' 与 '/data/...' 两种形态）
                // 必须先 trimStart('/') 再剥 Termux data 前缀，否则残留 data/data/... 深嵌套
                val rel = name.removePrefix("./").trimStart('/').removePrefix(TERMUX_DATA_PREFIX).removePrefix("/")
                if (rel.isBlank()) { skipBody(din, size); continue }
                val out = File(target, rel).canonicalFile
                // ⚠️ 必须按**目录边界**比较，不能只 startsWith 字符串：
                // target = .../extensions/foo 时，条目 "../foo-evil/x" 解析成
                // .../extensions/foo-evil/x —— 它的路径字符串同样以 ".../foo" 开头，
                // 旧写法 `out.path.startsWith(target.canonicalPath)` 会放行，于是
                // 压缩包能写到同级目录（谁的目录名前缀相同就写谁）。
                // 现在要求 out == target 或 out 以 "target + 分隔符" 开头。
                val targetPath = target.canonicalPath
                check(
                    out.path == targetPath || out.path.startsWith(targetPath + File.separator),
                ) { "tar path escape: $name" }

                when (type) {
                    '5' -> {   // 目录
                        out.mkdirs()
                        skipBody(din, size)
                    }
                    '0', '\u0000' -> {   // 普通文件（手写循环，防 FilterInputStream 连带关闭上游）
                        out.parentFile?.mkdirs()
                        out.outputStream().use { o ->
                            var left = size
                            val buf = ByteArray(64 shl 10)
                            while (left > 0) {
                                val r = din.read(buf, 0, minOf(left, buf.size.toLong()).toInt())
                                if (r < 0) throw EOFException("tar stream truncated: $name")
                                o.write(buf, 0, r)
                                left -= r
                            }
                        }
                        // 按 tar 头 mode（offset 100, 8B octal）重建权限——Termux 包内
                        // 755/644 语义真实，不保留则全部 664 → go pkg/tool 等大量
                        // 可执行缺 +x（171 个 Permission denied 实测清单的根因）
                        val mode = octal(bh, 100, 8)
                        if (mode > 0) {
                            // 0o111=73(rwx) 0o444=292(r) 0o222=146(w)——Kotlin 1.9 无 0o 字面量
                            out.setExecutable((mode and 73L) != 0L, false)
                            out.setReadable((mode and 292L) != 0L, false)
                            out.setWritable((mode and 146L) != 0L, false)
                        }
                        skipPadAfter(din, size)
                    }
                    '2' -> {   // symlink
                        pending.add(LinkJob(rel, linkname, isSymlink = true))
                        skipBody(din, size)
                    }
                    '1' -> {   // 硬链接
                        pending.add(LinkJob(rel, linkname, isSymlink = false))
                        skipBody(din, size)
                    }
                    else -> skipBody(din, size)   // char/block/fifo 等设备文件，忽略
                }
            }
        }
        return entries
    }

    /** 目录实际占用（KB，按文件大小累加，跳过软链避免重复计数） */
    private fun dirSizeKb(dir: File): Long {
        var total = 0L
        dir.walkTopDown().forEach { f ->
            if (f.isFile && !java.nio.file.Files.isSymbolicLink(f.toPath())) {
                total += f.length()
            }
        }
        return total / 1024
    }

    /** 512 对齐 padding 计算与跳读见 skipPadAfter；GNU/PAX 头内容读取由 readBodyString 完成 */

    /** symlink/硬链接落地：rename 发布后创建，绝对 target 从 Termux 前缀重写到扩展根 */
    private fun createLinks(finalDir: File, pending: List<LinkJob>) {
        pending.forEach { job ->
            // linkRel 带 usr/ 前缀（解包期原始布局）；flattenUsrLayout 已把 usr/* 提升到根，
            // 必须同步剥前缀，否则 symlink 落进重建的 usr/ 残留目录、bin 下缺链接
            // （golang bin/go、vim bin/vim 缺失实测事故）。相对 target 因 usr/* 同级化平移，语义不变。
            val link = File(finalDir, job.linkRel.removePrefix("usr/"))
            link.parentFile?.mkdirs()
            runCatching {
                if (job.isSymlink) {
                    // 绝对 target 必须按「剥 PREFIX（= <files>/usr/）」映射，不能只剥 <files>/：
                    // flattenUsrLayout 已把 usr/* 提升到扩展根，留下一个 usr/ 就会指向不存在的
                    // <ext>/usr/...（pip 的 certifi/cacert.pem → pip 读不到 CA 包直接
                    // FileNotFoundError；archivers 的 zipinfo/bzcmp/bzless、openjdk 与
                    // android-buildtools 的 etc/alsa/conf.d 同理）。
                    val t = remapTermuxTarget(finalDir, job.target)
                    // ★ 约束目标落在扩展根内（v1.7.12）。remapTermuxTarget 只处理两种
                    //   已知前缀，其余 target 原样返回 —— 于是 "../../.." 或 "/system/x"
                    //   这类值会被照建，指到扩展目录之外。越界只能是索引/包被篡改，
                    //   此时不建才是对的。
                    //
                    // ⚠️ v1.6.0-beta.15 修：相对 target 的基准必须是**链接父目录**。
                    //   v1.7.12 的实现以扩展根为基准解析，于是 deb 里最常见的
                    //   `bin/zig -> ../lib/zig/zig`、`bin/go -> ../lib/go/bin/go`、
                    //   `bin/d2j-dex2jar -> ../opt/dex2jar/d2j-dex2jar.sh` 全被判越界并
                    //   静默跳过 —— 负载 171MB 完好，bin/ 却没有主程序，校验报
                    //   「none of the executables declared by Zig (zig) were installed」。
                    //   判定口径移到 ExtensionLinkPolicy（纯 JVM，单测直接覆盖）。
                    val linkRel = job.linkRel.removePrefix("usr/")
                    if (!isInExtensionRoot(finalDir, linkRel, t)) {
                        Log.w(TAG, "symlink target escapes extension root, skipped: " +
                            job.linkRel + " -> " + job.target)
                        return@forEach
                    }
                    Files.deleteIfExists(link.toPath())
                    Files.createSymbolicLink(link.toPath(), java.nio.file.Paths.get(t))
                } else {
                    // 硬链接 target 同样可能是 <files>/usr/... 或 usr/... 形式；flattenUsrLayout
                    // 之后 usr/ 已不存在，不剥就会建出指向 <ext>/usr/... 的空链接
                    val srcRel = job.target.removePrefix("./").removePrefix(TERMUX_DATA_PREFIX)
                        .removePrefix("/").removePrefix("usr/")
                    val src = File(finalDir, srcRel)
                    if (link.exists()) link.delete()
                    Files.createLink(link.toPath(), src.toPath())
                }
            }.onFailure { e ->
                // symlink 创建失败（个别 ROM 限制）→ 复制目标内容兜底
                val src = resolveLinkSource(finalDir, job)
                if (src?.isFile == true) {
                    if (link.exists()) link.delete()
                    src.copyTo(link, overwrite = true)
                } else {
                    Log.w(TAG, "link materialisation failed (ignored): ${job.linkRel} -> ${job.target}: ${e.message}")
                }
            }
            // restoreExecBits 只扫 bin/ 且在 rename 前执行，追不到后建的链接目标本体
            // （go -> ../lib/go/bin/go 实测 Permission denied）；setExecutable 沿 symlink 落到本体
            link.setExecutable(true, false)
            link.setReadable(true, false)
        }
        // 记录本次要落地的全部链接：落点守卫以后若再次收紧/调整基准，启动期能按清单
        // 把「当时被跳过」的链接补回来（存量用户手里的 deb 早已清掉，重放不了原始载荷）。
        runCatching {
            File(finalDir, LINK_MANIFEST).writeText(
                pending.joinToString("\n") {
                    ExtensionLinkRepair.encodeLink(it.linkRel, it.target, it.isSymlink)
                },
            )
        }.onFailure { Log.w(TAG, "link manifest write failed: " + it.message) }
    }

    /**
     * 把外部索引里的字符串净化成可安全拼进文件名的片段。
     *
     * 只保留字母、数字与 . _ + - ；其余一律替换成下划线，长度截到 80。这样
     * "../x"、"a/b"、空串（→ "_"）都不会跳出 cacheDir。
     *
     * 为什么宁可替换而不抛错：索引里出现奇怪字符时用户要的是「装不上并看到原因」，
     * 而不是整个下载阶段崩掉。真正的完整性由 SHA-256 校验负责 —— 这里只防路径穿越。
     */
    private fun safeFilePart(raw: String): String {
        if (raw.isEmpty()) return "_"
        val sb = StringBuilder(raw.length)
        for (c in raw) {
            val ok = c.isLetterOrDigit() || c == '.' || c == '_' || c == '+' || c == '-'
            sb.append(if (ok) c else '_')
        }
        return sb.toString().take(80)
    }

    /** 兜底复制时解析链接目标（相对 target 以链接父目录为基准） */
    private fun resolveLinkSource(finalDir: File, job: LinkJob): File? = when {
        job.target.startsWith(TERMUX_USR_PREFIX) || job.target.startsWith(TERMUX_PREFIX) ->
            File(remapTermuxTarget(finalDir, job.target))
        job.target.startsWith("/") -> null
        else -> File(File(finalDir, job.linkRel).parent, job.target)
    }.takeIf { it?.isFile == true }

    /**
     * 链接目标是否仍在扩展根内（v1.7.12 引入，v1.6.0-beta.15 修正基准）。
     *
     * 具体口径见 [ExtensionLinkPolicy] —— 移到那里是为了能直接被 JVM 单测覆盖：
     * 这段判定出过一次「相对 target 以扩展根为基准」的方向性错误，把 35 个真实
     * deb 包里最常见的入口软链形态（`bin/x -> ../lib/x/x`）全判成越界。
     * 保留这个薄封装是为了不改动调用方，同时避免两处实现漂移。
     */
    private fun isInExtensionRoot(finalDir: File, linkRel: String, target: String): Boolean =
        ExtensionLinkPolicy.isInExtensionRoot(finalDir, linkRel, target)

    // Absolute symlink target -> path inside the extension dir.
    // Termux PREFIX is "<files>/usr" and the unpacked extension root IS that
    // PREFIX after flattenUsrLayout moved usr/* to the root, so both prefixes
    // must be stripped:
    //   /data/data/com.termux/files/usr/etc/tls/cert.pem -> <ext>/etc/tls/cert.pem
    //   /data/data/com.termux/files/home/x               -> <ext>/home/x (rare)
    // The old code stripped only "<files>/", leaving an extra "usr/" in the
    // target so every such link dangled - that is why pip failed with
    // FileNotFoundError (vendored certifi cacert.pem pointed at
    // <ext>/usr/etc/tls/cert.pem).
    private fun remapTermuxTarget(finalDir: File, target: String): String = when {
        target.startsWith(TERMUX_USR_PREFIX) ->
            File(finalDir, target.removePrefix(TERMUX_USR_PREFIX)).absolutePath
        target.startsWith(TERMUX_HOME_PREFIX) ->
            File(finalDir, target.removePrefix(TERMUX_HOME_PREFIX)).absolutePath
        else -> target
    }

    // ================= Termux 布局 =================

    /** usr/ 前缀布局：usr 存在且根下无 bin 时，把 usr 内条目提升到根（bin/lib 平级，相对链接仍成立） */
    /**
     * 强清目录并核验：返回**未能删除**的条目（相对路径，最多 8 条，便于报错/日志）。
     * 刻意不用 File.deleteRecursively 的返回值（它对删不掉的节点静默跳过，调用方
     * 无从得知 → 历史上就因此把「rename 失败」报成了笼统的发布失败）。
     * Root 模式（DSH_ANDROID_PRIV_MODE=ROOT）下额外用 su 强清一次：root 属主残留
     * 普通应用身份删不掉，但 Root 模式已取得 su，可清理。
     */
    private fun purgeDir(dir: File): List<String> {
        if (!dir.exists()) return emptyList()
        runCatching { dir.deleteRecursively() }
        if (!dir.exists()) return emptyList()
        // 正常删除失败（典型：Root 模式引擎留下的 root 属主目录/文件）→ 用 su 强清。
        // v1.2.42：不再限于 Root 模式——这是**用户主动安装动作**的一部分，且只清理该扩展
        // 自己的目录；su 管理器（Magisk 等）仍会逐次授权把关，AI 侧的提权闸门不受影响。
        // 没有这一步，残留会让发布静默残缺（Agent 实测：19/19 green 但主程序没落地）。
        runCatching {
            // v1.2.108：走 runSu（旧实现硬编码 su -c，toybox 设备上扩展残留清不掉）
            Privilege.runSu("rm -rf " + shellQuotePath(dir.absolutePath))
        }
        if (!dir.exists()) return emptyList()
        return dir.walkTopDown().take(9).map { it.relativeTo(dir).path.ifEmpty { "." } }.toList()
    }

    /**
     * 合并发布：把 src 的内容逐项搬进已存在的 dst（能覆盖覆盖、同名目录递归合并）。
     * 返回**未能落地**的相对路径（≤ 若干条；调用方记日志）。
     * 场景：旧目录里有 root 属主残留，应用身份删不掉 → rename 必失败；改为逐项合并，
     * 让扩展先可用，而不是整次安装失败。
     */
    /**
     * 兜底发布：把 tmp 内容逐项搬进已有目录（用于 rename 失败、旧目录清不掉的场景）。
     *
     * ⚠️ 旧实现是 `runCatching { recurse(src, dst) }` 后**无条件** `src.deleteRecursively()`：
     * recurse 内部一旦真抛异常（而不是走 failed.add 分支），异常被 runCatching 整体吞掉，
     * tmp 照删不误，但只搬过去一部分 —— 而 failed 仍是空列表，调用方的
     * `failed.isNotEmpty()` 判断不出问题，于是把「装了一半」当成成功发布。
     * 实测症状：扩展目录里 share/doc 齐全、bin/ 下实体可执行文件全无（openjdk 只剩 legal/），
     * 而安装流程没有报错，直到发布后校验才以「权限残留」的误导文案失败。
     *
     * 现在：异常必须计入 failed（让调用方判失败并删版本标记），且**失败时不清 src**，
     * 保留现场便于重试与排查。
     */
    private fun mergeMove(src: File, dst: File): List<String> {
        val failed = mutableListOf<String>()
        fun recurse(s: File, d: File) {
            d.mkdirs()
            s.listFiles()?.forEach { child ->
                val target = File(d, child.name)
                if (target.isDirectory && child.isDirectory) {
                    val before = failed.size
                    recurse(child, target)
                    // 子目录里若有没搬成功的条目，不要删源目录 —— 否则失败的那部分
                    // 数据直接丢失，而父级只看到「子目录已处理完」。
                    if (failed.size == before) child.delete()
                    return@forEach
                }
                // 同名项已存在：先尝试直接换掉（rename 会失败，所以先删旧）。
                // ⚠️ 但删除之前的旧内容是不可恢复的，因此这里只适用于「新内容确实在 tmp 里」
                // 的常规场景；真正搬不动时由下方 copied 判断记入 failed，调用方会判安装失败
                // 并删掉版本标记，不会留下「绿了但不可用」的假状态。
                if (target.exists()) target.deleteRecursively()
                if (child.renameTo(target)) return@forEach
                val copied = runCatching { child.copyRecursively(target, overwrite = true) }.isSuccess
                if (copied && target.exists() && (target.length() == child.length() || child.isDirectory)) {
                    child.deleteRecursively()
                } else {
                    failed.add(child.relativeTo(src).path)
                }
            }
        }
        // 中途异常也计入失败：否则「搬了一半」会被当成成功（见上方说明）
        val thrown = runCatching { recurse(src, dst) }.exceptionOrNull()
        if (thrown != null) {
            failed.add("<aborted: ${thrown.message ?: thrown.javaClass.simpleName}>")
        }
        // 只有全部搬完才清理源目录；有失败时保留 tmp，便于下次重试直接复用
        if (failed.isEmpty()) {
            runCatching { src.deleteRecursively() }
        }
        return failed
    }

    /** 供 su -c 使用的单引号路径转义 */
    private fun shellQuotePath(p: String): String = "'" + p.replace("'", "'\''") + "'"

    private fun flattenUsrLayout(root: File) {
        val usr = File(root, "usr")
        // 条件不能含「根下已有 bin 则跳过」：部分包条目缺 usr 中缀（如 clang wrapper 直落根 bin），
        // 会令整个提升被跳过、usr 全体残留（golang 的 go 本体困在 usr/lib 实测事故）
        if (!usr.isDirectory) return
        usr.listFiles()?.forEach { child ->
            val dest = File(root, child.name)
            if (dest.exists()) dest.deleteRecursively()
            if (!child.renameTo(dest)) {
                child.copyRecursively(dest, overwrite = true)
                child.deleteRecursively()
            }
        }
        usr.delete()
    }

    /**
     * Rust aarch64-android target 的动态链接段带 -lunwind，但 Termux rust 的 rustlib
     * 不含 libunwind（ld.lld: unable to find library 实测）。Android 的 unwind 符号
     * 由 bionic/libc++abi 运行时提供，放一个空 ar 归档满足链接器查找即可（社区标准做法）。
     */
    private fun ensureRustUnwindStub(finalDir: File) {
        val rustlib = File(finalDir, "lib/rustlib/aarch64-linux-android/lib")
        if (!rustlib.isDirectory) return
        val stub = File(rustlib, "libunwind.a")
        if (!stub.isFile) {
            stub.writeBytes("!<arch>\n".toByteArray(StandardCharsets.US_ASCII))
            stub.setReadable(true, false)
        }
    }

    /**
     * 【社区审计 P0-1 修复】Termux 包内容物的编译期路径重定位：
     * Termux 包把 PREFIX=/data/data/com.termux/files/usr 编译/写死进内容
     * （sshd 21 处、git 12 处、*-config 脚本 119 个）。设备装着 Termux 时该路径
     * 恰好有效会掩盖缺陷，干净设备上集中爆雷。
     * 修复：遍历扩展目录全部文本文件，把该前缀替换为扩展根（幂等：替换后
     * 不再含 termux 前缀）。ELF 二进制（首 4 字节 \x7fELF）与超 256KB 文件跳过
     * ——ELF 内嵌路径等长替换在本项目不可行（我们路径更长），深度依赖
     * （sshd hostkeys 等）为已知限制，长期由 PRoot 活环境系统性解决。
     */
    private fun rewriteTermuxPaths(root: File, finalDir: File) {
        val termuxPrefix = "$TERMUX_PREFIX/usr"
        val extRoot = finalDir.absolutePath
        root.walkTopDown()
            .filter { it.isFile && it.length() in 1..(256 shl 10) }
            .forEach { f ->
                if (java.nio.file.Files.isSymbolicLink(f.toPath())) return@forEach
                val bytes = runCatching { f.readBytes() }.getOrNull() ?: return@forEach
                if (bytes.size >= 4 && bytes[0] == 0x7F.toByte() && bytes[1] == 'E'.code.toByte()) return@forEach
                // ⚠️ 必须严格解码（v1.2.51 修复）：String(bytes, UTF_8) 对非法字节**不抛异常**，
                // 而是静默替换成 U+FFFD，随后 writeText 把每个 U+FFFD 编成 3 字节写回
                // → 文件被撑大且内容损坏（实测：49 字节的含非法字节文件涨到 85 字节，
                // 1.73 倍）。这是「扩展装完比预期大」的真实原因之一（非 UTF-8 编码的
                // 脚本/数据文件都会中招）。改用严格解码：非法即跳过该文件（不改写，
                // 保持原样），避免「为了改路径而损坏文件」。
                val text = decodeStrictUtf8(bytes) ?: return@forEach
                if (!text.contains(termuxPrefix)) return@forEach
                runCatching {
                    f.writeText(text.replace(termuxPrefix, extRoot), StandardCharsets.UTF_8)
                }
            }
    }

    /**
     * 严格 UTF-8 解码：非法字节序列返回 null（调用方跳过该文件）。
     *
     * 与 `String(bytes, UTF_8)` 的关键区别：后者用 REPLACE 策略静默吞掉非法字节，
     * 写回时把每个替换字符编成 3 字节，导致文件膨胀且内容损坏。
     */
    private fun decodeStrictUtf8(bytes: ByteArray): String? = runCatching {
        val decoder = StandardCharsets.UTF_8.newDecoder()
            .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
            .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
        decoder.decode(java.nio.ByteBuffer.wrap(bytes)).toString()
    }.getOrNull()

    private fun restoreExecBits(root: File) {
        listOf("bin", "usr/bin", "libexec").forEach { rel ->
            File(root, rel).takeIf { it.isDirectory }?.listFiles()?.forEach {
                it.setExecutable(true, false)
                it.setReadable(true, false)
            }
        }
    }

    /**
     * Termux 包的 bin wrapper（pip/pydoc 等）shebang 硬编码 /data/data/com.termux/files/usr，
     * 拍平后指向本扩展根 —— 不重写则执行报 "No such file or directory"（pip 实测炸点）。
     * 只处理 bin/ 下小于 1MB 且首行为 #! 的文件；usr/ 前缀映射为扩展根（拍平后 bin 平级）。
     */
    private fun rewriteTermuxShebangs(root: File, finalDir: File) {
        val bin = File(root, "bin").takeIf { it.isDirectory } ?: return
        val badPrefix = "$TERMUX_PREFIX/usr/bin/"
        bin.listFiles()?.forEach { f ->
            if (!f.isFile || f.length() > 1 shl 20) return@forEach
            val first = try {
                f.inputStream().use { ins ->
                    val buf = ByteArray(256)
                    val n = ins.read(buf)
                    if (n <= 0 || buf[0] != '#'.code.toByte() || buf[1] != '!'.code.toByte()) return@forEach
                    String(buf, 0, n, StandardCharsets.UTF_8).lineSequence().first()
                }
            } catch (_: Exception) {
                return@forEach
            }
            if (!first.startsWith("#!$badPrefix")) return@forEach
            val fixed = first.replaceFirst("#!$badPrefix", "#!${finalDir.absolutePath}/bin/")
            // 严格解码：文件体含非法 UTF-8 时放弃改写（避免「为改 shebang 而损坏文件」）
            val full = decodeStrictUtf8(runCatching { f.readBytes() }.getOrNull() ?: return@forEach)
                ?: return@forEach
            val body = full.substringAfter('\n')
            f.writeText("$fixed\n$body", StandardCharsets.UTF_8)
        }
    }

    /**
     * shebang 重写后的解释器补链（系统性 bug #1：183 个脚本指向不存在的解释器）：
     *  1) `<finalDir>/bin/sh` → `engine/bin/bash` 软链（重写目标 sh 在扩展包里不存在；
     *     engine/bin 也只有 bash，软链用相对路径 `../../bin/bash`，runtime 重装不悬空）
     *  2) `#!…/bin/env <prog>` 形式：扩展包无 env → 直接解析 prog 并重写为
     *     `#!<finalDir>/bin/<prog>`（prog 在包内 bin/ 时成立，python/node 等均如此）
     */
    /**
     * shebang 解释器补链（Agent 扩展实测四类根因，共 64 个文件）：
     *  A 缺 bin/bash（32：xzgrep 系列 / LLVM 交叉包装 / pa-info…）→ 软链 ../../../bin/bash
     *  B 缺 bin/env（24：scan-build 系列…）→ 软链 /system/bin/env（Android 无 /usr/bin）
     *  C 绝对 /usr/bin/env 的 shebang（6：glib-* 系列）从未被重写 → 归一为 <bin>/env
     *  D 缺跨扩展解释器（2：git-cvsserver / bdftogd 需 perl）→ 其他扩展 bin 里找同名软链
     *  另：env <prog> 若 prog 在包内 bin 可直接解析 → 直指（不依赖 PATH）
     *
     * @param root    文件当前所在根（安装期=tmpDir，启动修复期=已发布目录）。
     *                bin 存在性检查必须基于它，否则安装期（finalDir 尚未 rename 出来）
     *                整个函数被 `bin.isDirectory` 提前 return，shebang 修复推迟到重启才生效。
     * @param finalDir 发布后的真实根：shebang 文本写绝对路径时必须用它。
     */
    private fun ensureShimInterpreters(
        root: File, finalDir: File, engineRoot: File, otherBins: List<File> = emptyList(),
    ) {
        val bin = File(root, "bin")
        val pubBin = File(finalDir, "bin")
        if (!bin.isDirectory) return

        // A：sh/bash → engine/bin/bash（每次覆盖重建：坏链 exists()=false 但占位，
        //    必须先 deleteIfExists；基准为软链所在目录 <ext>/bin/，三级到 engineRoot）
        val engineBash = File(engineRoot, "bin/bash")
        if (engineBash.isFile) {
            listOf("sh", "bash").forEach { name ->
                val link = File(bin, name)
                runCatching {
                    java.nio.file.Files.deleteIfExists(link.toPath())
                    java.nio.file.Files.createSymbolicLink(
                        link.toPath(), java.nio.file.Paths.get("../../../bin/bash"),
                    )
                }
            }
        }

        // B：env → /system/bin/env（绝对路径；Android 没有 /usr/bin/env）
        val systemEnv = File("/system/bin/env")
        if (systemEnv.isFile) {
            val link = File(bin, "env")
            runCatching {
                java.nio.file.Files.deleteIfExists(link.toPath())
                java.nio.file.Files.createSymbolicLink(link.toPath(), systemEnv.toPath())
            }
        }

        // ⚠️ v1.2.42 移除「D：跨扩展解释器软链」。用户实测它制造**级联故障**：
        // 某扩展载荷受损后，别的扩展的修复期扫描会把链指过去（如 lua/bin/lua →
        // ../../android-tools/bin/lua），一个扩展坏了连坐一片；同时把大量无关名字
        // 灌进各扩展 bin，干扰用户与 Agent 的判断。
        // 真正的需求（`env <prog>` 脚本要在无 PATH 时也能跑）由下面 C 段的
        // 「跨扩展绝对解析」覆盖：直接写解释器绝对路径，可靠且无链式耦合。

        // C + env 直指：shebang 归一（termux 前缀 env / 绝对 /usr/bin/env / 本包 bin/env 三种形态）
        val envPrefixes = listOf("#!$TERMUX_PREFIX/usr/bin/env ", "#!/usr/bin/env ")
        val localEnvPrefix = "#!${pubBin.absolutePath}/env "
        bin.listFiles()?.forEach { f ->
            if (!f.isFile || f.length() > 1 shl 20) return@forEach
            val first = runCatching {
                f.inputStream().use { ins ->
                    val buf = ByteArray(256)
                    val n = ins.read(buf)
                    if (n <= 0 || buf[0] != '#'.code.toByte() || buf[1] != '!'.code.toByte()) return@forEach
                    String(buf, 0, n, StandardCharsets.UTF_8).lineSequence().first()
                }
            }.getOrNull() ?: return@forEach

            val prefix = envPrefixes.firstOrNull { first.startsWith(it) } ?: localEnvPrefix
            if (!first.startsWith(prefix)) return@forEach
            val prog = first.removePrefix(prefix).trim().substringBefore(' ')
            if (prog.isEmpty()) return@forEach
            val resolved = File(bin, prog)
            // 跨扩展绝对解析（v1.2.35）：glib-genmarshal 等 `env python3` 脚本原先写成
            // <glib>/bin/env python3 → 依赖 PATH 里有 python3（python 扩展激活才成立，
            // Agent 直调脚本时全部失败）。这里在本包 bin 找不到时扫其他已装扩展 bin，
            // 找到即写绝对路径，执行不再依赖 PATH 与被测进程环境。
            val otherHit = if (resolved.isFile) null else otherBins.firstNotNullOfOrNull {
                File(it, prog).takeIf { c -> c.exists() || java.nio.file.Files.isSymbolicLink(c.toPath()) }
            }
            val newShebang = when {
                resolved.isFile -> "#!${File(pubBin, prog).absolutePath}"   // 包内直指
                otherHit != null -> "#!${otherHit.absolutePath}"            // 跨扩展绝对直指
                else -> localEnvPrefix + prog                               // 走 <bin>/env（PATH 查找兜底）
            }
            if (newShebang != first) {
                // 严格解码：文件体含非法 UTF-8 时放弃改写（避免「为改 shebang 而损坏文件」）
                val full = decodeStrictUtf8(runCatching { f.readBytes() }.getOrNull() ?: return@forEach)
                    ?: return@forEach
                val body = full.substringAfter('\n')
                f.writeText("$newShebang\n$body", StandardCharsets.UTF_8)
            }
        }
    }

    /** 其他已装扩展的 bin（跨扩展解释器补链用；排除 exclude 自身） */
    private fun otherExtBins(
        exclude: File,
        allDirs: List<File> = extRoot.listFiles()?.toList() ?: emptyList(),
    ): List<File> =
        allDirs
            .filter {
                it.isDirectory && it.absolutePath != exclude.absolutePath && File(it, MARKER).isFile
            }
            .map { File(it, "bin") }
            .filter { it.isDirectory }

    /** vim：Termux 把本体装在 libexec/vim/vim 而 bin/vim 缺失（rview/rvim 悬空）→ 补 bin 软链 */
    private fun patchVimLinks(finalDir: File) {
        val bin = File(finalDir, "bin")
        val real = File(finalDir, "libexec/vim/vim")
        if (!real.isFile || !bin.isDirectory) return
        listOf("vim", "vi", "view", "ex", "rview", "rvim").forEach { name ->
            val f = File(bin, name)
            if (!f.exists()) runCatching {
                java.nio.file.Files.createSymbolicLink(
                    f.toPath(), java.nio.file.Paths.get("../libexec/vim/vim"),
                )
            }
        }
    }

    /**
     * gradle（issue #86）：Termux 的 gradle 启动脚本在 Android 上**开箱即坏**，两个独立断点。
     *
     *  1) **toybox xargs 不剥引号**。脚本用
     *     `printf '%s\n' "$DEFAULT_JVM_OPTS …" | xargs -n1 | sed … | eval "set -- …"` 解析
     *     `DEFAULT_JVM_OPTS='"-Xmx64m" "-Xms64m" …'`。GNU xargs 会剥掉引号，而 Android 的
     *     `/system/bin/xargs`（toybox）原样输出 `"-Xmx64m"` → java 把带引号的那串当主类名：
     *     `Could not find or load main class "-Xmx64m"`。
     *  2) **内嵌 JDK 的 user.home / java.io.tmpdir 指向 Termux 私有目录**。Termux 版 openjdk
     *     编译期把 user.home 写死成 `/data/data/com.termux/files/home`、java.io.tmpdir 写死成
     *     `…/usr/tmp` —— 这两个目录属别的包、本 App 不可写（JVM 无视 `$HOME`）。后果：jansi
     *     native 库创建失败；即便绕过，`gradle help` 又死在
     *     `java.io.tmpdir is set to a directory that doesn't exist`。
     *
     * 修法（对 issue #86 的对照实验已验证 `BUILD SUCCESSFUL`，这里落进安装后处理，用户无需
     * 手工 export）：在启动脚本里注入一个剥引号的 `xargs` 包装函数，并在 option 解析**之前**
     * 把 GRADLE_OPTS / GRADLE_USER_HOME 指向可写目录。幂等：已打过补丁直接跳过；GNU xargs
     * 环境下那条 sed 是空操作，不会破坏原语义。
     */
    private fun patchGradleLauncher(finalDir: File) {
        val launcher = File(finalDir, "opt/gradle/bin/gradle").takeIf { it.isFile }
            ?: File(finalDir, "bin/gradle")
                .takeIf { it.isFile && !java.nio.file.Files.isSymbolicLink(it.toPath()) }
            ?: return
        val text = decodeStrictUtf8(runCatching { launcher.readBytes() }.getOrNull() ?: return) ?: return
        if (text.contains(GRADLE_PATCH_MARK)) return
        // 两个锚点缺任一说明脚本形态变了（上游改版）→ 不动它，宁可维持原样也不写坏启动器
        val anchorXargs = """
            # Stop when "xargs" is not available.
            if ! command -v xargs >/dev/null 2>&1
            then
                die "xargs is not available"
            fi
        """.trimIndent()
        val anchorOpts = "eval \"set -- \$("
        if (!text.contains(anchorXargs) || !text.contains(anchorOpts)) {
            Log.w(TAG, "gradle launcher: unknown layout, skip patch (upstream changed?)")
            return
        }
        val xargsPatch = anchorXargs + """

            $GRADLE_PATCH_MARK: /system/bin/xargs is toybox and does NOT strip surrounding quotes.
            # Gradle builds DEFAULT_JVM_OPTS='"-Xmx64m" "-Xms64m" …' and relies on `xargs -n1` to
            # unquote it; on Android java instead received the literal '"-Xmx64m"' as the main
            # class name ("Could not find or load main class"). Wrap it with a quote-stripping
            # filter — with GNU xargs the sed below matches nothing and changes nothing.
            xargs() {
                command xargs "${'$'}@" | sed -e 's/^"//' -e 's/"${'$'}//'
            }
        """.trimIndent()
        val optsPatch = """
            $GRADLE_PATCH_MARK: the bundled Termux JDK hard-codes user.home=/data/data/com.termux/files/home
            # and java.io.tmpdir=/data/data/com.termux/files/usr/tmp — both belong to another package
            # and are not writable here (JVM ignores ${'$'}HOME). jansi/native libs then fail to load and
            # `gradle help` dies on a missing tmpdir. Point both at a writable dir before option parsing.
            # HOME is always injected by the engine (EngineConfig.buildEnv); when the launcher is
            # started from an adb/serial shell HOME is "/" or empty, and pointing the overrides at
            # a read-only root would fail exactly like the unpatched defaults — skip them then.
            dsh_home=${'$'}{HOME:-}
            if [ "${'$'}dsh_home" = "/" ]; then dsh_home=; fi
            if [ -n "${'$'}dsh_home" ]; then
                dsh_gh=${'$'}{GRADLE_USER_HOME:-${'$'}dsh_home/.gradle}
                mkdir -p "${'$'}dsh_gh/tmp" 2>/dev/null
                export GRADLE_USER_HOME="${'$'}dsh_gh"
            fi
            # native-platform ships glibc builds (no libc.so.6 under bionic) - turn it off
            dsh_jopts=-Dorg.gradle.native=false
            if [ -n "${'$'}dsh_home" ]; then
                dsh_jopts="-Duser.home=${'$'}dsh_home -Djava.io.tmpdir=${'$'}dsh_gh/tmp ${'$'}dsh_jopts"
            fi
            GRADLE_OPTS="${'$'}dsh_jopts${'$'}{GRADLE_OPTS:+ ${'$'}GRADLE_OPTS}"

        """.trimIndent() + "\n"
        val patched = text.replace(anchorXargs, xargsPatch).replace(anchorOpts, optsPatch + anchorOpts)
        runCatching {
            launcher.writeText(patched, StandardCharsets.UTF_8)
            launcher.setExecutable(true, false)
            launcher.setReadable(true, false)
        }.onFailure { Log.w(TAG, "gradle launcher patch failed: ${it.message}") }
    }

    /** lua：Termux 只装 lua5.4/luac5.4 → 补 lua/luac 别名（用户敲 lua 即可用） */
    private fun patchLuaLinks(finalDir: File) {
        val bin = File(finalDir, "bin")
        listOf("lua" to "lua5.4", "luac" to "luac5.4").forEach { (alias, real) ->
            val src = File(bin, alias)
            if (!src.exists() && File(bin, real).isFile) runCatching {
                java.nio.file.Files.createSymbolicLink(src.toPath(), java.nio.file.Paths.get(real))
            }
        }
    }

    // ================= 激活 / 停用 / 卸载 =================

    /** 激活：并入引擎 PATH/LD_LIBRARY_PATH。**不自动重启引擎** —— 主线程等待
     *  引擎退出会阻塞 5s+ 导致 ANR（用户实测事故），改为置标记 + UI 警告，
     *  用户手动重启（healthy 后标记自动解除）。
     */
    fun activate(id: String) {
        check(markerOf(id).isFile) { "Extension is not installed and cannot be activated" }
        prefs.edit().putBoolean(keyActivated(id), true).apply()
        pendingRestart.add(id)
    }

    /** 停用：从引擎环境中摘除（保留文件，可随时再激活）。同样需重启生效。 */
    fun deactivate(id: String) {
        prefs.edit().putBoolean(keyActivated(id), false).apply()
        pendingRestart.add(id)
    }

    /** 卸载：删除文件与全部状态标记（引擎内的 bin/lib 残留需重启清除） */
    fun remove(id: String) {
        dirOf(id).deleteRecursively()
        prefs.edit().remove(keyActivated(id)).apply()
        pendingRestart.add(id)
    }

    /** 已激活且目录健在的扩展数（UI 副标题计数用） */
    fun activeCount(): Int = activeRoots(ctx).size

    /**
     * 启动迁移（issue #86）：给**已经在老版本装好**的 android-buildtools 补打 gradle 补丁。
     *
     * 安装期补丁只对新装的扩展生效；本次修复之前装过 gradle 的用户，其启动脚本仍是坏的原样，
     * 升级 App 后也不会自动变好（扩展不重装就不会重走 installPhase）。这里在引擎启动前扫一遍
     * 已激活的扩展目录补打，幂等（已带标记直接跳过），对外不抛异常。
     */
    fun migrateGradleLaunchers() {
        runCatching {
            activeRoots(ctx).forEach { dir ->
                patchGradleLauncher(dir)
            }
        }.onFailure { Log.w(TAG, "gradle launcher migration failed: ${it.message}") }
    }

    /** 该扩展是否等待「重启引擎生效」（激活/停用/卸载后置位，引擎 healthy 后清除） */
    fun needsRestart(id: String): Boolean = pendingRestart.contains(id)

    // ================= 网络 =================

    /** 403/4xx 的可读化：403 高概率是手机侧加速器/VPN 劫持了国内镜像流量 */
    private fun httpFail(code: Int, url: String): String = when (code) {
        403 -> "HTTP 403 denied: $url — turn off any accelerator/VPN and retry"
        404 -> "HTTP 404 not found: $url (mirror out of sync?)"
        else -> "Download failed with HTTP $code: $url"
    }

    /**
     * 统一连接工厂。关键：connectTimeout 不覆盖 DNS 解析阶段——
     * DNS 黑洞（被劫持/防火墙吞包）会让请求挂 30s+ 且任何超时参数都管不到，
     * 表现为用户侧「永远没有反馈」。因此连接前先做 5s 超时的 DNS 预检，
     * 解析不出来立刻抛错触发镜像 failover。
     */
    private fun openConn(url: String, readTimeoutMs: Int): HttpURLConnection {
        val u = URL(url)
        val addrs = dnsResolve(u.host, timeoutMs = 5_000)
            ?: throw IllegalStateException("DNS resolution timed out: ${u.host} (restricted network, or hijacked by an accelerator/VPN?)")
        check(addrs.isNotEmpty()) { "DNS resolution failed: ${u.host}" }
        val conn = u.openConnection(Proxy.NO_PROXY) as HttpURLConnection
        conn.connectTimeout = 8_000
        conn.readTimeout = readTimeoutMs
        conn.instanceFollowRedirects = true
        conn.setRequestProperty("User-Agent", HTTP_UA)
        conn.setRequestProperty("Connection", "Close")
        return conn
    }

    /** 带超时的 DNS 解析；null = 超时或错误（调用方快速 failover） */
    private fun dnsResolve(host: String, timeoutMs: Long): Array<InetAddress>? = try {
        DNS_POOL.submit(Callable<Array<InetAddress>> { InetAddress.getAllByName(host) }).get(timeoutMs, TimeUnit.MILLISECONDS)
    } catch (e: Exception) {
        Log.w(TAG, "dns resolve fail/timeout: $host (${e.message})")
        null
    }

    private fun downloadBytes(url: String): ByteArray {
        val conn = openConn(url, readTimeoutMs = 45_000)
        val code = conn.responseCode
        check(code in 200..299) { httpFail(code, url) }
        return conn.inputStream.use { it.readBytes() }
    }

    private fun downloadTo(url: String, dest: File, onProgress: (Float) -> Unit) {
        val conn = openConn(url, readTimeoutMs = 120_000)
        val code = conn.responseCode
        check(code in 200..299) { httpFail(code, url) }
        val total = conn.contentLengthLong
        conn.inputStream.use { input ->
            dest.outputStream().use { out ->
                val buf = ByteArray(64 shl 10)
                var done = 0L
                while (true) {
                    // ⚠️ 只有 -1 才是 EOF。InputStream.read() 返回 0 表示「本次没读到数据，
                    // 但流还没结束」（HttpURLConnection 在网络卡顿/TLS 分片/服务端限速时会出现）。
                    // 旧代码写 `if (n <= 0) break`，把 0 当成 EOF → 下载被静默截断，
                    // 文件只写了一半；随后 SHA-256 校验必然失败并报 "corrupt mirror data?"，
                    // 而截断的半成品已写成正式文件名留在 cacheDir 里。
                    // 这就是「下载老是失败、手动重试有时才成功」的根因。
                    val n = input.read(buf)
                    if (n < 0) break
                    if (n == 0) continue
                    out.write(buf, 0, n)
                    done += n
                    if (total > 0) onProgress((done.toDouble() / total).toFloat().coerceIn(0f, 1f))
                }
                // 服务端声明了长度就核对：短读即视为传输失败，交给 failover 换镜像重来，
                // 而不是把一个截断文件当成功写进 cache。
                if (total > 0 && done != total) {
                    throw java.io.IOException("truncated download: $done/$total bytes ($url)")
                }
            }
        }
    }

    /**
     * 下载 catalog 声明的额外构件并做 SHA-256 强校验。
     * 与 deb 下载共用 failover 思路：单 URL（artifacts 由 catalog 指定，不做镜像切换），
     * 但校验失败一律抛错 —— 构件损坏会直接导致编译链路不可用，静默通过代价太大。
     */
    private fun downloadArtifact(art: Artifact, dst: File, onStage: (String) -> Unit) {
        onStage("Downloading ${dst.name}…")
        downloadTo(art.url, dst) { /* 构件通常较小，不报细粒度进度 */ }
        if (art.sha256.isNotEmpty()) {
            val actual = RuntimeInstaller.sha256(dst)
            check(actual.equals(art.sha256, ignoreCase = true)) {
                "Artifact checksum mismatch: ${dst.name} (expected ${art.sha256.take(12)}…, got ${actual.take(12)}…)"
            }
        }
        check(dst.length() > 0) { "Artifact is empty: ${dst.name}" }
    }

    // ================= 流小工具 =================

    /** 限量输入流（ar 成员按 header size 精确截断，不关闭上游） */
    private class LimitInputStream(src: InputStream, private val limit: Long) : FilterInputStream(src) {
        private var remaining = limit
        override fun read(): Int {
            if (remaining <= 0) return -1
            val r = super.read()
            if (r >= 0) remaining--
            return r
        }
        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (remaining <= 0) return -1
            val r = super.read(b, off, minOf(len.toLong(), remaining).toInt())
            if (r > 0) remaining -= r
            return r
        }
    }

    private fun readBodyString(din: DataInputStream, size: Long): String {
        val buf = ByteArray(size.toInt())
        din.readFully(buf)
        skipPadAfter(din, size)
        // GNU longname body 以 NUL 结尾（tar 规范填充）；不去掉会带 \0 建路径，
        // 底层 canonicalize 抛 "Invalid file path"（python 等 74 个 L 头条目实测炸点）
        return String(buf, StandardCharsets.UTF_8).trimEnd('\u0000')
    }

    private fun parsePaxPath(content: String): String? =
        content.lineSequence().firstNotNullOfOrNull { rec ->
            val i = rec.indexOf(" path=")
            if (i >= 0) rec.substring(i + 6) else null
        }

    /** 跳过整个未读 body 及其 512 对齐 padding（目录/链接/设备等不落地条目） */
    private fun skipBody(din: DataInputStream, size: Long) {
        skipFully(din, size)
        skipPadAfter(din, size)
    }

    /** body 已精确读完时，仅跳过其 512 对齐 padding */
    private fun skipPadAfter(din: DataInputStream, size: Long) {
        skipFully(din, ((size + 511) / 512 * 512) - size)
    }

    /**
     * 跳读 n 字节（read 循环实现，不经 InputStream.skip）。
     *
     * 本地复现（python deb 全 1042 条目解包）已证 skip 路径不产生静默截断，
     * 但 skip 的「单次可短返回/返回 0」语义依上层流实现而异（Buffered/XZ/Limit
     * 各层行为不同），read 循环在所有流上语义恒定：短读即继续、EOF 即抛错。
     */
    private fun skipFully(din: DataInputStream, n: Long) {
        var left = n
        val buf = ByteArray(8 shl 10)
        while (left > 0) {
            val r = din.read(buf, 0, minOf(left, buf.size.toLong()).toInt())
            if (r < 0) throw EOFException("tar/ar skip read was truncated")
            left -= r
        }
    }

    private fun str(bh: ByteArray, off: Int, len: Int): String =
        String(bh, off, len, StandardCharsets.UTF_8).substringBefore('\u0000').trim()

    private fun octal(bh: ByteArray, off: Int, len: Int): Long {
        val s = String(bh, off, len, StandardCharsets.US_ASCII).trim('\u0000', ' ')
        return if (s.isEmpty()) 0L else s.toLong(8)
    }

    private fun ByteArray.allZero(): Boolean = all { it == 0.toByte() }

    // ================= 引擎环境注入（供 EngineConfig 调用） =================

    companion object {
        private const val TAG = "ExtensionManager"
        // UA 必须是包管理器身份：TUNA/USTC/BFSU 的 WAF 会 403 自创 UA
        // （v1.2.2 的 Mozilla+自定义后缀实测被 TUNA 反爬拦截，apt 身份三源全 200）
        private const val HTTP_UA = "APT/2.12.10 (aarch64; android; termux)"
        private const val PREFS = "dsh_extensions"
        private const val MARKER = ".ext-version"
        private const val KEY_PREFIX = "activated_"
        private const val TERMUX_PREFIX = "/data/data/com.termux/files"
        /** 真实 PREFIX（= <files>/usr）：symlink 绝对目标重映射的锚点 */
        private const val TERMUX_USR_PREFIX = "$TERMUX_PREFIX/usr/"
        private const val TERMUX_HOME_PREFIX = "$TERMUX_PREFIX/"
        /** 悬空链接自愈标记：修过一次就不再扫（见 repairFlattenedUsrLinks） */
        private const val LINK_REPAIR_MARK = ".link-map-v2"
        /** 安装期待落地链接清单（每行 linkRel<TAB>target<TAB>s|h）：落点守卫修正后用于补回存量 */
        private const val LINK_MANIFEST = ".links.tsv"
        // gradle 启动脚本补丁的幂等标记 —— 出现过就不再重复打（见 patchGradleLauncher）
        private const val GRADLE_PATCH_MARK = "# dsh-android-patch: gradle-launcher"

        /**
         * 解包/发布锁（v1.2.41 起**按扩展 id 分锁**，不再全局串行）。
         *
         * 历史：全局串行是为兜住「并发解包互删 tmp 目录」的竞态——但那次事故的根因是清理逻辑
         * 删了**别人的** `.tmp-install`（已改为只清自己的），且临时目录/发布目录都按扩展 id
         * 隔离（`<id>.tmp-install` → `<id>`），不同扩展之间没有共享写入面；跨扩展只读
         * （otherExtBins 的 MARKER 过滤）在 rename 原子发布下是安全的。
         * 故改为分扩展互斥：同一扩展不会并发（installing 集合去重 + 本锁双保险），
         * 不同扩展解包/发布可并行（XZ 解压是 CPU 大头，多扩展同时装时明显更快）。
         * 并发度天然受下载段 Semaphore(3) 约束，不会无限膨胀。
         */
        private val INSTALL_LOCKS = java.util.concurrent.ConcurrentHashMap<String, ReentrantLock>()
        private fun installLockFor(id: String): ReentrantLock =
            INSTALL_LOCKS.computeIfAbsent(id) { ReentrantLock() }

        /**
         * 正在安装中的扩展 id —— 进程级单例（companion）：
         * App UI 与 AI 通道（/ext/install）各自 new 的 ExtensionManager 实例
         * 必须共享同一份状态，否则 UI 看不见 AI 触发的安装、且会双装冲突。
         */
        private val installing = Collections.synchronizedSet(mutableSetOf<String>())

        /**
         * 「上次会话遗留」清理只跑一次。
         *
         * ExtensionManager 不是单例（DshApp 的 lazy 单例之外，AgentBridge.extList /
         * extCheck、SettingsActivity、EngineSupervisor 迁移都会 new），而安装协议
         * 要求反复轮询 /ext/list —— init 里的清理会在安装过程中被反复触发，
         * 无条件删 *.tmp-install 就会删掉正在解包的目录（bun 88MB 主程序缺失的
         * 真实成因，见 init 注释）。
         */
        private val startupCleanupDone = java.util.concurrent.atomic.AtomicBoolean(false)

        /**
         * 已装扩展的补链迁移是否已跑过（进程内一次）。
         *
         * 与 [startupCleanupDone] 同理：ExtensionManager **不是单例**，UI 与 AI 通道
         * 会各自 new 实例；迁移是给旧版本扩展补课的一过性动作，同一进程重复跑纯属浪费
         *（实测代价：读 26KB catalog + 逐扩展重建软链 + 重放 manifest + 探测 bins）。
         * 新装扩展不受影响——它们走 installPhase 里的 [ensureShimInterpreters]。
         */
        private val startupMigrateDone = java.util.concurrent.atomic.AtomicBoolean(false)

        /** 激活/停用/卸载后待重启标记：引擎手动重启并 healthy 后由 Supervisor 清除 */
        private val pendingRestart = Collections.synchronizedSet(mutableSetOf<String>())

        /** 引擎 healthy 后由 Supervisor 调用：全部待重启标记解除（扩展自此生效） */
        fun clearPendingRestart() {
            pendingRestart.clear()
        }

        /** DNS 预检线程池（daemon，防进程悬挂）；同一时刻只有一次解析在跑，单线程足够 */
        private val DNS_POOL = Executors.newSingleThreadExecutor { r ->
            Thread(r).apply { isDaemon = true; name = "dsh-dns-resolve" }
        }
        private const val TERMUX_DATA_PREFIX = "data/data/com.termux/files/"

        private fun keyActivated(id: String) = "$KEY_PREFIX$id"

        // One-time self-heal: older builds wrote absolute symlink targets as
        // "<ext>/usr/..." while flattenUsrLayout had already moved usr/* to the
        // extension root, so those links dangled. Rewrite them to "<ext>/..."
        // (skip when the target really does not exist - no guessing, no deletes).
        private fun repairFlattenedUsrLinks(dir: File) {
            val marker = File(dir, LINK_REPAIR_MARK)
            if (marker.isFile) return
            val root = dir.absolutePath
            val stale = root + "/usr/"
            var fixed = 0
            val visitor = object : SimpleFileVisitor<Path>() {
                override fun visitFile(file: Path, attrs: BasicFileAttributes): FileVisitResult {
                    if (attrs.isSymbolicLink) {
                        val target = runCatching {
                            Files.readSymbolicLink(file).toString()
                        }.getOrNull()
                        if (target != null && target.startsWith(stale)) {
                            val repaired = File(root, target.removePrefix(stale))
                            if (repaired.exists()) {
                                runCatching {
                                    Files.deleteIfExists(file)
                                    Files.createSymbolicLink(
                                        file,
                                        java.nio.file.Paths.get(repaired.absolutePath),
                                    )
                                    fixed++
                                }
                            }
                        }
                    }
                    return FileVisitResult.CONTINUE
                }
            }
            runCatching { Files.walkFileTree(dir.toPath(), visitor) }
                .onFailure { Log.w(TAG, "link repair walk failed for " + dir.name + ": " + it.message) }
            runCatching { marker.writeText("v2") }
            if (fixed > 0) Log.i(TAG, "self-healed " + fixed + " usr-prefixed symlink(s) in " + dir.name)
        }

        /** 已激活且目录健在的扩展根目录列表（EngineConfig.buildEnv 拼 PATH 用） */
        fun activeRoots(ctx: Context): List<File> {
            val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val extRoot = File(EngineConfig.engineRoot(ctx), "extensions")
            return prefs.all.keys.filter { it.startsWith(KEY_PREFIX) }
                .filter { prefs.getBoolean(it, false) }
                .mapNotNull { key ->
                    val dir = File(extRoot, key.removePrefix(KEY_PREFIX))
                    dir.takeIf { File(it, MARKER).isFile }?.also { repairFlattenedUsrLinks(it) }
                }
                .sortedBy { it.name }
        }
    }
}
