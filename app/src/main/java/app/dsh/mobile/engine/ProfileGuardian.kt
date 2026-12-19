package app.dsh.mobile.engine

import android.content.Context
import android.util.Log
import java.io.File
import java.io.IOException

/**
 * Profile 配置守护（自愈层）· m1.6.5 保守化重构。
 *
 * 背景：dsh 的插件配置是 AI/用户可写的 YAML，形状错误会让引擎在插件树加载阶段
 * fail-loud 循环崩溃。但真机实测证明：任何「主动预防」（启动前静态隔离）的误伤率
 * 都高到不可接受——能正常加载的插件被保护层自己搞掉，等于制造比原故障更严重的
 * 故障。本层从此只做【事后被动响应】，且触发条件极度保守：
 *
 *   只有在「引擎真实死亡」（非超时自杀、非安装异常）且签名连续一致的前提下，
 *   走两阶段升级，全程累计需 ≥10 次连续同签名真死才可能归档用户配置：
 *
 *   阶段0（计数 ≥5 次）→ 有 last-good 则回滚；没有则只观望（绝不直接归档，
 *                          因为 AI 可能正在初始化，崩溃也可能与配置无关）
 *                       → 计数清零、进入阶段1（给回滚效果完整的一轮观察期）
 *   阶段1（再计数 ≥5 次）→ 仍同签名真死 → 才进入安全模式（归档 + 空配置拉起）
 *
 * 引擎 Healthy 时一切计数/阶段归零。 Healthy 后运行中退出不计入（那是资源类
 * 偶发问题，交给监督器普通退避即可，与配置无关）。
 *
 * 只动配置面：dsh-home/profiles/ + dsh-home 顶层的 *.{yml,yaml,json} 配置文件
 * （settings.yaml/pet.json 等——AI 也会写这些，m1.8 事故证明坏 settings.yaml
 * 会让安全模式都救不回来）。workspaces/sessions/storages/tools 零接触；
 * 归档不删除可找回。
 */

/** 每个阶段的容忍额度：同签名【引擎真死】连续达到该值才升级动作 */
private const val FAILURES_PER_STAGE = 5

/** crash-archive 滚动保留上限：风暴场景（2-3s 一崩）防止磁盘堆上百份 */
private const val MAX_CRASH_ARCHIVES = 3

private const val TAG = "ProfileGuardian"

class ProfileGuardian(private val ctx: Context) {

    /** 崩溃计数持久化文件名。内容格式：<streak>|<phase>|<signature> */
    private var crashMeta: File = File(ctx.filesDir, "profile-guardian.meta")

    fun profilesRoot(): File = File(EngineConfig.dshHome(ctx), "profiles")

    private fun lastGoodDir(): File = File(EngineConfig.dshHome(ctx), "profiles.last-good")

    /**
     * dsh-home 顶层的可写配置文件（AI 也会写这些）。m1.8 事故：AI 把坏配置写进
     * settings.yaml 类文件，旧版 guardian 只保护 profiles/ → 安全模式清了 profiles
     * 也救不回来。现在把这些一并纳入快照/回滚/归档范围。
     * sessions/storages/tools/pet 数据目录等均为目录不是顶层文件，天然不受影响。
     */
    private fun topLevelConfigFiles(dir: File = EngineConfig.dshHome(ctx)): List<File> {
        // 旧快照也要过滤：单次启动诊断和当前的插件恢复意图都不能随配置回滚。
        val marker = PluginRecovery.markerFile(ctx).name
        val extensions = setOf("yml", "yaml", "json")
        return dir.listFiles()?.filter {
            it.name != marker && it.name != PluginKillSwitch.LOG_NAME &&
                it.extension in extensions &&
                it.isFile && !java.nio.file.Files.isSymbolicLink(it.toPath())
        }.orEmpty()
    }

    /** 快照/归档里存放顶层配置文件的子目录名 */
    private val HOME_FILES_DIR = "__home__"

    // ---------- 1. last-good 快照 ----------

    /** 引擎 Healthy 后调用；同步做小型目录拷贝。
     *  刻意排除 node_modules（可重装的派生物、体量大、且可能含指向
     *  引擎目录的符号链接）；只保护配置层。 */
    fun snapshotLastGood() {
        val src = profilesRoot()
        if (!src.isDirectory) return
        val dst = lastGoodDir()
        try {
            dst.deleteRecursively()
            copyTreeSkippingNodeModules(src, dst)
            copyTopLevelConfigTo(File(dst, HOME_FILES_DIR))
            Log.i(TAG, "last-good snapshot updated (${dst.walkBottomUp().count()} entries)")
        } catch (e: IOException) {
            // 快照失败不影响引擎运行，只影响下次回滚质量
            Log.w(TAG, "last-good snapshot failed: ${e.message}")
        }
    }

    /** 把 dsh-home 顶层配置文件拷入 dstDir（快照与归档共用） */
    private fun copyTopLevelConfigTo(dstDir: File) {
        val files = topLevelConfigFiles()
        if (files.isEmpty()) return
        dstDir.mkdirs()
        files.forEach { f -> runCatching { f.copyTo(File(dstDir, f.name), overwrite = true) } }
    }

    /** 复制目录树但跳过任何名为 node_modules 的子树与符号链接项 */
    private fun copyTreeSkippingNodeModules(src: File, dst: File) {
        if (src.isDirectory) {
            if (src.name == "node_modules") return
            if (java.nio.file.Files.isSymbolicLink(src.toPath())) return
            dst.mkdirs()
            src.listFiles()?.forEach { child ->
                copyTreeSkippingNodeModules(child, File(dst, child.name))
            }
        } else {
            if (java.nio.file.Files.isSymbolicLink(src.toPath())) return
            src.copyTo(dst, overwrite = true)
        }
    }

    fun hasLastGood(): Boolean = lastGoodDir().isDirectory

    // ---------- 2. 两阶段确定性崩溃检测 ----------

    /** phase: 0=初始观察；1=已做过一次处置（回滚或观望），等待再次定罪 */
    private data class CrashState(val streak: Int, val phase: Int, val signature: String?)

    private fun readCrashState(): CrashState {
        if (!crashMeta.isFile) return CrashState(0, 0, null)
        val parts = crashMeta.readText().trim().split('|', limit = 3)
        return CrashState(
            streak = parts.getOrNull(0)?.toIntOrNull() ?: 0,
            phase = parts.getOrNull(1)?.toIntOrNull() ?: 0,
            signature = parts.getOrNull(2)?.takeIf { it.isNotEmpty() },
        )
    }

    private fun writeCrashState(state: CrashState) {
        runCatching {
            crashMeta.writeText("${state.streak}|${state.phase}|${state.signature ?: ""}")
        }
    }

    /** 引擎 Healthy 时归零一切计数与阶段，并清除安全模式标记（旧版升级残留）. */
    fun resetCrashStreak() {
        runCatching { crashMeta.delete() }
        runCatching { File(profilesRoot(), ".safe-mode").delete() }
    }

    enum class Action { NONE, ROLLED_BACK, SAFE_MODE }

    /**
     * 仅当「引擎自行死亡」时调用（监督器保证：健康检查超时自杀、安装异常等
     * 一律不进来）。内部逻辑见类注释的两阶段模型。
     *
     * @param failureSignature 本次失败的稳定签名（低频调用，允许 O(n) 拼接）
     */
    fun onFailure(failureSignature: String): Action {
        val st = readCrashState()
        val sameAsBefore = st.signature == failureSignature
        // 阶段 1 只验证上一次回滚所针对的签名，不能让另一种故障继承归档资格。
        val phase = if (sameAsBefore) st.phase else 0
        val nextStreak = if (sameAsBefore) st.streak + 1 else 1

        if (nextStreak < FAILURES_PER_STAGE) {
            writeCrashState(CrashState(nextStreak, phase, failureSignature))
            return Action.NONE
        }

        // 同签名连续真死已达阶段阈值
        return when (phase) {
            0 -> {
                // 第一次定罪：能回滚就回滚；不能就先观望——绝不立刻归档。
                // 无论哪种都切到阶段1重新计数，给处置效果完整的观察窗口。
                val action = if (hasLastGood()) {
                    rollbackToLastGood()
                    Log.w(TAG, "guardian stage-0: rolled back to last-good; entering verification stage")
                    Action.ROLLED_BACK
                } else {
                    Log.w(TAG, "guardian stage-0: no last-good snapshot; observing only (NO safe-mode yet)")
                    Action.NONE
                }
                writeCrashState(CrashState(0, 1, failureSignature))
                action
            }
            else -> {
                // 回滚/观望之后依然同签名连续真死 5 次 → 最后手段
                enterSafeMode(reason = failureSignature)
                writeCrashState(CrashState(0, 0, null))
                clearRolledBackMark()
                Action.SAFE_MODE
            }
        }
    }

    private fun clearRolledBackMark() {
        ctx.filesDir.listFiles()?.forEach { f ->
            if (f.name.startsWith("guardian.rolledback.")) f.delete()
        }
    }

    /**
     * 公开的「回滚到上次可用配置」（v1.5.3）—— 给引擎失败修复用。
     *
     * 与自动路径 [rollbackToLastGood] 的唯一区别：**顺带清掉崩溃计数**。
     * 自动路径靠「连续 N 次同签名」定罪，清计数会破坏它的判定；而用户手动点
     * 「回滚」是一次显式处置，不清计数就会出现「回滚完第一次重试就被判罪 →
     * 立刻再进 SAFE MODE」，用户看到的是「点了修复反而进安全模式」。
     *
     * 没有 last-good 快照时返回 false（界面据此提示用户没有可回滚的备份）。
     */
    fun rollbackManually(): Boolean {
        if (!hasLastGood()) return false
        return runCatching {
            rollbackToLastGood()
            resetCrashStreak()
            clearRolledBackMark()
            Log.w(TAG, "manual rollback to last-good done")
            true
        }.getOrElse {
            Log.e(TAG, "manual rollback failed: ${it.message}")
            false
        }
    }

    /** 用 last-good 覆盖当前 profiles + 顶层配置文件（当前 profiles 先移入回滚存档） */
    private fun rollbackToLastGood() {
        val cur = profilesRoot()
        val lg = lastGoodDir()
        val backupOfCurrent = File(EngineConfig.dshHome(ctx), "profiles.before-rollback")
        try {
            val saved = lg.listFiles() ?: throw IOException("cannot read last-good")
            if (cur.exists() && !cur.isDirectory) throw IOException("profiles is not a directory")
            backupOfCurrent.deleteRecursively()
            if (cur.isDirectory && !cur.renameTo(backupOfCurrent)) throw IOException("rename failed")
            if (!cur.mkdirs() && !cur.isDirectory) throw IOException("cannot create profiles")
            saved.filterNot { it.name == HOME_FILES_DIR }.forEach { f ->
                f.copyRecursively(File(cur, f.name))
            }
            // 顶层配置文件一并恢复（覆盖式：坏文件被好快照覆盖=修复）
            topLevelConfigFiles(File(lg, HOME_FILES_DIR)).forEach { f ->
                f.copyTo(File(EngineConfig.dshHome(ctx), f.name), overwrite = true)
            }
            Log.w(TAG, "rolled back profiles + home configs to last-good; previous saved at ${backupOfCurrent.name}")
        } catch (e: IOException) {
            Log.e(TAG, "rollback failed: ${e.message}", e)
            throw e
        }
    }

    // ---------- 3. 安全模式（最后手段） ----------

    /**
     * 归档当前配置面（profiles + dsh-home 顶层配置文件）并以空配置拉起。
     * 归档命名带时间戳，多次触发互不覆盖。
     *
     * m1.9 两处关键修正：
     * 1. 【删 last-good】安全模式意味着配置层全线溃败，旧快照不可信。若保留，
     *    下轮阶段0 又会用坏快照回滚 → 再崩 → 再归档 → 风暴死循环
     *    （m1.8 真机 103 个 crash-archive 的机制实锤）。删除后阶段0 只观望，
     *    引擎在空配置下自建默认 profiles → healthy → 重建可信快照。
     * 2. 【滚动上限】crash-archive 只保留最近 MAX_CRASH_ARCHIVES 份，防堆积。
     *
     * workspaces/sessions/storages/tools 等用户资产不在此范围，零接触。
     */
    fun enterSafeMode(reason: String? = null) {
        val cur = profilesRoot()
        try {
            if (cur.isDirectory && cur.list()?.isNotEmpty() == true) {
                val stamp = java.text.SimpleDateFormat("yyyyMMdd-HHmmss").format(java.util.Date())
                val archive = File(EngineConfig.dshHome(ctx), "profiles.crash-archive-$stamp")
                check(!archive.exists()) { "archive name collision" }
                if (!cur.renameTo(archive)) throw IOException("archive rename failed")
                // 顶层配置文件：复制进归档（不能 rename 整个 dsh-home，资产目录在里面）
                copyTopLevelConfigTo(File(archive, HOME_FILES_DIR))
                topLevelConfigFiles().forEach { runCatching { it.delete() } }
                Log.e(TAG, "SAFE MODE: quarantined bad config surface to ${archive.name}")
                pruneCrashArchives()
            } else {
                cur.deleteRecursively()
                topLevelConfigFiles().forEach { runCatching { it.delete() } }
            }
            cur.mkdirs()
            // 快照已不可信，删除之（断风暴循环的关键）
            lastGoodDir().deleteRecursively()
            File(cur, ".safe-mode").writeText(
                "engine entered safe mode ${System.currentTimeMillis()}\n" +
                    (reason?.let { "failure signature: $it\n" } ?: "") +
                    "your plugin configs and top-level config files were archived to\n" +
                    "the newest profiles.crash-archive-* (__home__/ holds top-level files)\n" +
                    "recover: copy needed files back after fixing them\n",
            )
        } catch (e: IOException) {
            // 最坏情况兜底：连归档都失败也必须保证空目录存在
            Log.e(TAG, "safe-mode archive failed hard: ${e.message}; forcing empty profiles", e)
            cur.deleteRecursively()
            cur.mkdirs()
            lastGoodDir().deleteRecursively()
        }
    }

    /** crash-archive 滚动保留最近 N 份（按名字排序=时间序） */
    private fun pruneCrashArchives() {
        EngineConfig.dshHome(ctx).listFiles()
            ?.filter { it.isDirectory && it.name.startsWith("profiles.crash-archive-") }
            ?.sortedBy { it.name }
            ?.dropLast(MAX_CRASH_ARCHIVES)
            ?.forEach { runCatching { it.deleteRecursively() } }
    }

    fun inSafeMode(): Boolean = File(profilesRoot(), ".safe-mode").isFile

    // ---------- 4. 历史误隔离残留的自愈（唯一的「预检」类能力） ----------

    /**
     * 修复被历史版本（≤m1.6.4 的启动前预检）误隔离的引擎自带 cordis.patch.yml。
     *
     * 事故 90535/90537/90546：早期扫描器经 pnpm 符号链接钻进 engine 内置包目录，
     * 把 dsh-base / dsh-headless / dsh-web-app 的内置 cordis.patch.yml 改名成了
     * *.quarantine-N。引擎每次启动都要 loadOverlayPatches 读这些内置 patch，
     * 缺失任一即 ENOENT fail-loud → 无限重启。老 APK 升级后磁盘上可能仍有残留，
     * 此方法把「原文件缺失 + 存在 .quarantine-*」恢复回原名。
     * 只对 engine 内置目录操作，绝不触碰用户配置层。
     */
    fun restoreQuarantinedBuiltinOverlays(): Int {
        var restored = 0
        val dshAi = File(EngineConfig.engineRoot(ctx), "lib/node_modules/@deepseek-ai")
        if (!dshAi.isDirectory) return 0
        dshAi.listFiles()?.forEach { pkg ->
            if (!pkg.isDirectory || java.nio.file.Files.isSymbolicLink(pkg.toPath())) return@forEach
            // 先用单次 stat 判「原文件健在」，不要上来就 listFiles。
            //
            // 这个方法跑在冷启动的并行块里，engine 内置包实测有 **338 个**，
            // 每个目录 listFiles 一次就是 338 次目录枚举（每次 ~0.7ms），
            // 实测吃掉 247ms —— 而这个并行块的总墙钟就是三者中最慢的那条，
            // 所以它直接等于启动延迟。338 个里被隔离过的通常**一个都没有**，
            // 也就是说 338 次目录枚举全是为了确认「没事」。
            //
            // `isFile` 是单次 stat，比 listFiles 便宜一个量级；只有极少数
            // 真正缺原文件的包才需要枚举目录找 .quarantine-*。
            if (File(pkg, "cordis.patch.yml").isFile) return@forEach // 原文件健在，无需恢复
            val quarantine = pkg.listFiles()
                ?.filter {
                    it.isFile &&
                        it.name.startsWith("cordis.patch.yml.quarantine-") &&
                        !java.nio.file.Files.isSymbolicLink(it.toPath())
                }
                ?.minByOrNull { it.lastModified() } ?: return@forEach
            val target = File(pkg, "cordis.patch.yml")
            if (quarantine.renameTo(target)) {
                restored++
                Log.e(TAG, "restored quarantined builtin overlay: ${quarantine.name} -> cordis.patch.yml (pkg=${pkg.name})")
            }
        }
        return restored
    }
}
