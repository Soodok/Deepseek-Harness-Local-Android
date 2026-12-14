package app.dsh.mobile.update

import android.util.Log

/** 选包结果。 */
sealed interface PickResult {
    /**
     * 唯一确定的包。
     * @param runtimePrepare 装完首启是否需要重解压运行时（会提示"首次启动 1–3 分钟"）
     */
    data class Single(
        val asset: IndexAsset,
        val mode: ModeNote,
        val runtimePrepare: Boolean,
    ) : PickResult

    /**
     * 运行时有变更，两种形态都存在 → 交给用户选（F2）。
     * @param appOnly 只更新应用（noruntime，体积小、秒起）
     * @param withRuntime 连运行时一起更新（full，体积大、首启重解压）
     */
    data class AskUser(
        val appOnly: IndexAsset,
        val withRuntime: IndexAsset,
    ) : PickResult

    /** 索引里没有匹配当前环境的资产（如 debug 构建只看到 release 包）。 */
    data object NoAsset : PickResult
}

/**
 * 「同变体没有资产」归因为哪一种失败。
 *
 * debug 构建 + 本 ABI 的**正式包确实存在** = 发布侧不再发 debug 这一类，
 * 是产品决策，用户该做的是装正式版；其余情况才是「这次发布缺了包」。
 *
 * 两个条件必须同时满足：只看 `debuggable` 会把「真的缺货」也说成「不再发布」，
 * 用户照着提示去找正式包，结果那里也没有 —— 比原来的模糊文案更糟。
 *
 * 纯函数，便于单测（见 DebugNotPublishedTest）。
 */
fun classifyNoAsset(index: UpdateIndex, env: RuntimeEnv): UpdateFailure {
    val releaseExists = index.assets.any {
        it.variant == IndexAsset.VARIANT_RELEASE && it.abi == env.abi
    }
    return if (env.debuggable && releaseExists) UpdateFailure.DebugNotPublished
    else UpdateFailure.NoAsset
}

/**
 * 资产选择（纯函数，不依赖 Android 框架 → 可被 `scripts/probes/_test_update_asset_picker.py`
 * 用同一套规则复刻断言）。
 *
 * 匹配维度：`(variant, abi)` + 形态决策。**绝不按文件名猜** —— 这是旧
 * `UpdateChecker` 两个事故的根因。
 */
object UpdateAssetPicker {

    private const val TAG = "UpdatePicker"

    /**
     * @param strategy [AppUpdatePrefs.STRATEGY_AUTO] / [AppUpdatePrefs.STRATEGY_KEEP]
     */
    fun pick(index: UpdateIndex, env: RuntimeEnv, strategy: String): PickResult {
        val sameVariant = index.assets.filter { it.variant == env.variant }
        val sameAbi = sameVariant.filter { it.abi == env.abi }
        if (sameAbi.isEmpty()) {
            Log.i(TAG, "no asset for variant=${env.variant} abi=${env.abi}; have=${index.assets.map { it.name }}")
            return PickResult.NoAsset
        }
        val full = sameAbi.firstOrNull { it.isFull }
        val noRuntime = sameAbi.firstOrNull { it.isNoRuntime }

        return when (strategy) {
            AppUpdatePrefs.STRATEGY_KEEP -> pickKeepMode(env, full, noRuntime)
            else -> pickAuto(env, full, noRuntime)
        }
    }

    /** 保守策略：尽量与当前形态一致（不确定的地方就不改）。 */
    private fun pickKeepMode(
        env: RuntimeEnv,
        full: IndexAsset?,
        noRuntime: IndexAsset?,
    ): PickResult {
        if (env.packageMode == IndexAsset.NORUNTIME) {
            noRuntime?.let { return PickResult.Single(it, ModeNote.KEPT_RUNTIME, false) }
            // 索引里没有 noruntime（发布侧缺失）→ 退回 full，但要提示会重解压
            full?.let {
                val changed = runtimeChanged(it, env)
                return PickResult.Single(it, ModeNote.ADDED_RUNTIME, changed)
            }
            return PickResult.NoAsset
        }
        // 当前是 full
        full?.let {
            val changed = runtimeChanged(it, env)
            return PickResult.Single(it, ModeNote.KEPT_RUNTIME, changed)
        }
        noRuntime?.let { return PickResult.Single(it, ModeNote.FULL_TO_NORUNTIME, false) }
        return PickResult.NoAsset
    }

    /** 智能策略（F2）：运行时没变更就省 250MB；有变更让用户决定要不要现在换。 */
    private fun pickAuto(
        env: RuntimeEnv,
        full: IndexAsset?,
        noRuntime: IndexAsset?,
    ): PickResult {
        if (env.packageMode == IndexAsset.NORUNTIME) {
            // 本来就是精简包：优先继续精简；只有索引缺 noruntime 时才退 full。
            noRuntime?.let { return PickResult.Single(it, ModeNote.KEPT_RUNTIME, false) }
            full?.let {
                return PickResult.Single(it, ModeNote.ADDED_RUNTIME, runtimeChanged(it, env))
            }
            return PickResult.NoAsset
        }

        // 当前是 full
        if (full == null) {
            // 发布侧没给 full 包 → 只能拿 noruntime（运行时保持本机现状，不重解压）
            noRuntime?.let { return PickResult.Single(it, ModeNote.FULL_TO_NORUNTIME, false) }
            return PickResult.NoAsset
        }
        val changed = runtimeChanged(full, env)
        if (!changed) {
            // 运行时没变 → 优先 noruntime：省 ~250MB，且装完不用重解压
            noRuntime?.let { return PickResult.Single(it, ModeNote.FULL_TO_NORUNTIME, false) }
            return PickResult.Single(full, ModeNote.KEPT_RUNTIME, false)
        }
        // 运行时变了：两种都给用户看，让他自己权衡流量 vs 首启耗时
        noRuntime?.let { return PickResult.AskUser(appOnly = it, withRuntime = full) }
        return PickResult.Single(full, ModeNote.ADDED_RUNTIME, true)
    }

    /**
     * 远端的 full 包是否携带**比本机更新**的运行时。
     *
     * 判据优先级（v1.4.56 起）：
     * 1. **内容 sha256**（索引 `runtimeSha256` vs 本机 `.runtime.json` 的 `sha256`）
     *    —— 这是唯一"内容说了算"的判据。builtAt 是构建时刻、version 带构建日期，
     *    runtime 只要被重新构建（哪怕内容一字未改，如 Termux 安全兜底重建）二者
     *    必然变化，会让所有 full 用户被劝去重下 250MB。
     * 2. builtAt（与 `RuntimeInstaller.ensureInstalled()` 内部
     *    `installed.builtAt > manifest.runtime.builtAt` 同源），旧索引/旧安装兜底；
     * 3. 版本字符串；两者都没有时按"没变"处理 —— 宁可少下一个大包，也不要
     *    无谓地让用户重解压 580MB。
     */
    fun runtimeChanged(full: IndexAsset, env: RuntimeEnv): Boolean {
        val remoteSha = full.runtimeSha256?.trim()?.lowercase()
        val localSha = env.installedRuntimeSha256?.trim()?.lowercase()
        if (!remoteSha.isNullOrBlank() && !localSha.isNullOrBlank()) {
            return !remoteSha.equals(localSha, ignoreCase = true)
        }
        val remoteBuiltAt = full.runtimeBuiltAt
        val localBuiltAt = env.installedRuntimeBuiltAt
        if (remoteBuiltAt > 0 && localBuiltAt > 0) return remoteBuiltAt > localBuiltAt
        val remoteVersion = full.runtimeVersion
        if (remoteVersion.isNullOrBlank()) return false
        val localVersion = env.installedRuntimeVersion
        // 本机还没装运行时（noruntime 首启中断等）→ 装上就是"变更"
        if (localVersion.isNullOrBlank()) return true
        // 装了、但本地版本事实是占位值（v1.4.37 及更早写戳 bug 留下的 "unknown"）：
        // 无法证明运行时变过，一律按"未变更"处理。猜"变更"的代价是所有存量用户被
        // 劝去多下 130MB，且选中后要在升级 APK 的同时换装运行时 —— 换装窗口比单纯
        // 升级 APK 大得多，收益（省一个兼容风险）远小于代价。真需要换运行时的用户
        // 仍可从运行时页显式更新。
        if (localVersion == VERSION_UNKNOWN) {
            Log.i(TAG, "installed runtime version unknown; treating as unchanged")
            return false
        }
        return remoteVersion != localVersion
    }

    /** MANIFEST / 索引里表示"版本未知"的占位值（与 RuntimeIndexClient 的判断保持一致）。 */
    private const val VERSION_UNKNOWN = "unknown"
}
