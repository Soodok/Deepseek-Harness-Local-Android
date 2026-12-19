package app.dsh.mobile.engine

import android.content.Context
import android.util.Log
import java.io.File

/**
 * 回收 WebView 侧陈旧状态（私人反馈库 80fd70d6a5c9：冷启首屏白屏）。
 *
 * ## 为什么需要
 *
 * 反馈者的 App 升级前，某个历史版本注册过一个 Service Worker（origin
 * `127.0.0.1:3080`）。当前 dist 里**早就没有 sw.js** 了，但这个注册仍留存在
 * `app_webview/Default/Service Worker/`（脚本时间戳 11-19、CacheStorage 469 MB），
 * 它继续控制页面、拦截 `/plugins`。旧脚本里的资源正则要求前导 `/`，而当前前端
 * 刻意输出相对路径，于是拦截后没有正确返回 → bootstrap 脚本不执行 →
 * `HTML did not preload` → 首屏白屏。同样的页面第二次打开正常，是因为
 * 注销只对下一次加载生效。
 *
 * ## 做法（回收陈旧状态，而不是为过期缓存改契约）
 *
 * 1. 升级后**第一次**启动时，把整个 `Service Worker` 目录**改名**到
 *    `Service Worker.dsh-purge-<时间戳>`。改名是 O(1)，立刻让注册不再可见，
 *    主线程上只付这一步的成本（实测目录可达 469 MB，递归删除绝不能放主线程）。
 * 2. 改名后的目录交给后台线程递归删除，回收空间。
 * 3. 每次启动（**不限版本是否变化**）在后台扫掉崩溃/被杀留下的 `.dsh-purge-*` 半删目录；
 *    没有目标目录但有残留下也会起线程，否则那堆残留要等到下次升级才有人管。
 * 4. 用 `versionCode` 记账：同版本只扫一次；下次升级（版本号变大）再扫。
 *
 * ## 边界
 *
 * - 只删 WebView 的 Service Worker 数据目录，不碰 HTTP 缓存、Cookie、登录态。
 * - 该目录属于本 App 自己的 WebView profile，删的是自家状态，不影响其他应用。
 * - 失败只记日志、不抛：清理失败不能阻止 App 启动。
 */
object WebViewStaleState {
    private const val TAG = "WebViewStaleState"

    /**
     * 记账用的 SharedPreferences 文件（**独立**，不放进 dsh_ui）。
     *
     * 为什么不复用 dsh_ui：那是设置页与 AI 侧 SettingsCap 可写的文件，写入只校验
     * 文件名白名单（SPECS[key] 为 null 也照样写）。把「清理是否已发生」这种内部
     * 记账键放进去，等于让外部能把清理永久关掉（写个大值）或每次启动都重试（写 0）。
     */
    internal const val PREFS = "dsh_webview_state"
    internal const val KEY_PURGED_VERSION = "webview_stale_purged_version_code"

    /** WebView 的 Service Worker 目录，相对 app dataDir。 */
    internal const val SW_REL = "app_webview/Default/Service Worker"

    internal const val PURGE_PREFIX = "Service Worker.dsh-purge-"

    internal fun serviceWorkerDir(dataDir: File): File = File(dataDir, SW_REL)

    /**
     * 一次清理的结果。纯数据，便于单测断言，不依赖 Android 运行时。
     *
     * @property purged 本次是否真的把目录移走了。
     * @property movedTo 移走后的目录（后台删除的对象）；未移走时为 null。
     * @property versionCode 记账应写入的版本号（未清理时原样返回旧值）。
     */
    internal data class PurgeResult(
        val purged: Boolean,
        val movedTo: File?,
        val versionCode: Int,
    )

    /**
     * 纯逻辑版本：给定 dataDir 与版本号，判定是否需要清理并执行改名。
     *
     * @param dataDir App 的 dataDir（真机上是 `/data/user/0/<pkg>`）。
     * @param versionCode 当前安装版本号。
     * @param lastPurgedVersion 上次清理时记录的版本号（0 = 从未清理）。
     * @param now 改名时间戳（单测注入固定值，便于断言目录名）。
     */
    internal fun purge(
        dataDir: File,
        versionCode: Int,
        lastPurgedVersion: Int,
        now: Long = System.currentTimeMillis(),
    ): PurgeResult {
        // 这里只做 O(1) 的改名/判定；任何递归删除都由调用方放到后台线程，
        // 决不能在主线程遍历上百 MB 的目录树。
        if (lastPurgedVersion >= versionCode) {
            return PurgeResult(purged = false, movedTo = null, versionCode = lastPurgedVersion)
        }
        val dir = serviceWorkerDir(dataDir)
        if (!dir.isDirectory) {
            // 没有 SW 数据：直接记账，避免每次启动都 stat 一遍。
            return PurgeResult(purged = false, movedTo = null, versionCode = versionCode)
        }
        val moved = File(dir.parentFile, PURGE_PREFIX + now)
        val renamed = runCatching { dir.renameTo(moved) }.getOrDefault(false)
        if (!renamed) {
            // ★改名失败**绝不**退回「原地递归删除」。
            //
            // 改名被拦说明这个目录正被 WebView 沙箱进程持有（ROM/SELinux 限制、
            // 目录正在被扫）。此时把仍在使用的 SW 数据库递归删掉，比什么都不做更糟：
            // Chromium 遇到半删的 LevelDB / CacheStorage 的典型表现是注册一直失败、
            // 首屏反复异常。这里只记日志、**不记账**，下次启动再试。
            Log.w(TAG, "purge: rename blocked, leaving in-use Service Worker state alone: " + dir.absolutePath)
            return PurgeResult(purged = false, movedTo = null, versionCode = lastPurgedVersion)
        }
        // 体积统计要遍历目录树，属于后台工作；这里只改名。
        Log.w(TAG, "purge: stale Service Worker state retired -> " + moved.name)
        return PurgeResult(purged = true, movedTo = moved, versionCode = versionCode)
    }

    /**
     * App 启动入口：升级后第一次启动时清理，并把删除动作丢到后台线程。
     *
     * 幂等：同版本号重复调用只会 sweep 遗留目录，不会再动主目录。
     */
    fun purgeOnUpgrade(ctx: Context, versionCode: Int = app.dsh.mobile.BuildConfig.VERSION_CODE) {
        runCatching {
            val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val dataDir = File(ctx.applicationInfo.dataDir)
            val result = purge(dataDir, versionCode, prefs.getInt(KEY_PURGED_VERSION, 0))
            if (result.versionCode != prefs.getInt(KEY_PURGED_VERSION, 0)) {
                prefs.edit().putInt(KEY_PURGED_VERSION, result.versionCode).apply()
            }
            // ★target 只可能是「**已经改名成功**的那份副本」。
            //
            // 改名失败时 `purge()` 返回 movedTo=null（见那里的注释：那时目录还在被
            // WebView 使用，递归删它是比不动更糟的事故）。所以这里不存在「删掉正在用
            // 的目录」这条路径 —— 这条不变式由 WebViewStaleStateTest 的
            // renameBlockedKeepsInUseDirectory 断言守着。
            //
            // ★target 为 null 时**也要**有机会起后台线程：上一次若在删除途中被杀
            // （用户强杀、系统回收），会留下 `.dsh-purge-*` 半删目录；那段清扫与版本号
            // 无关，必须每次启动都有机会跑，否则残留要等到下次升级才有人管。
            reclaimInBackground(result.movedTo, dataDir)
        }.onFailure {
            Log.w(TAG, "purgeOnUpgrade failed: " + it.message, it)
        }
    }

    /**
     * 后台回收：先扫历史遗留目录，再统计体积并递归删除本次目标。
     *
     * 全部放在同一个后台线程里，主线程只付一次 `renameTo`。
     */
    private fun reclaimInBackground(target: File?, dataDir: File) {
        if (target == null && runCatching { listLeftovers(dataDir).isEmpty() }.getOrDefault(true)) {
            // 既没有本次目标、也没有历史残留：连线程都不必起（绝大多数启动都是这个分支）。
            return
        }
        Thread({
            runCatching {
                val swept = sweepLeftovers(dataDir)
                if (swept > 0) Log.i(TAG, "purge: swept " + swept + " leftover purge dir(s)")
                if (target != null && target.exists()) {
                    val bytes = sizeOf(target)
                    deleteTree(target)
                    Log.i(TAG, "purge: reclaimed " + bytes + " bytes from " + target.name)
                }
            }.onFailure { Log.w(TAG, "purge: background reclaim failed: " + it.message) }
        }, "dsh-webview-stale-reclaim").apply { isDaemon = true }.start()
    }

    /** 历史遗留的 `.dsh-purge-*` 目录列表（用于判断要不要起后台线程）。 */
    internal fun listLeftovers(dataDir: File): List<File> {
        val parent = serviceWorkerDir(dataDir).parentFile ?: return emptyList()
        val hits = parent.listFiles { f -> f.isDirectory && f.name.startsWith(PURGE_PREFIX) }
        return if (hits == null) emptyList() else hits.toList()
    }

    /** 递归删除；返回是否真的删干净。 */
    internal fun deleteTree(target: File): Boolean {
        if (!target.exists()) return true
        if (target.isDirectory) {
            target.listFiles()?.forEach { child -> deleteTree(child) }
        }
        return runCatching { target.delete() }.getOrDefault(false)
    }

    internal fun sizeOf(dir: File): Long {
        if (dir.isFile) return dir.length()
        var total = 0L
        dir.listFiles()?.forEach { child -> total += sizeOf(child) }
        return total
    }

    /**
     * 扫掉历史遗留的半删目录（上次被杀/崩溃时留下的 `.dsh-purge-*`）。
     *
     * @return 扫掉的目录数。
     */
    internal fun sweepLeftovers(dataDir: File): Int {
        var n = 0
        listLeftovers(dataDir).forEach { f -> if (deleteTree(f)) n += 1 }
        return n
    }
}
