package app.dsh.mobile.engine

import kotlin.math.floor

/**
 * 扩展中心「任务流该刷哪几行」的纯判定（2026-12-08 反馈：列表滑动卡顿）。
 *
 * ## 背景
 *
 * ExtensionStoreActivity 原来这么写：
 *
 *     uiScope.launch { manager.tasks.collect { items.forEach { refreshRow(it) }; refreshHeader() } }
 *
 * 每来一次任务发射就把**全部行**重建一遍。而 refreshRow 在 Linux 模式下走
 * stateOf() -> versionInventory(ext) -> ExtensionVersionPlan.state(...)，
 * 每个扩展要清点一串包名；一批装 20 个扩展、3 路并发下载，进度每前进一点就发射一次 ——
 * 于是「行数 × 发射次数」的重复清点全落在主线程上，用户手动滚动时被抢帧，
 * 表现就是「划一段距离就卡住、停顿」（红魔 10 Air 的实报症状）。
 *
 * ## 判据
 *
 * - **进度**只在跨过 10% 的桶时才重刷那一行（进度条是 2-3px 的细条，1% 的差别看不见）；
 * - **状态**（QUEUED / RUNNING / DONE / FAILED）变化必须刷，且表头也要刷；
 * - 首次发射没有上一帧 -> 全部重刷，否则页面一进来就是空的；
 * - 进出集合（新增/移除任务）也算变化。
 *
 * 这个对象只做判定，不碰 Android API，所以能在 JVM 单测里被最小破坏打红。
 */
object ExtensionRefreshPlan {

    /** 进度分桶粒度：10%。 */
    private const val BUCKET = 10f

    /** 把 0..1 的进度折成 0..10 的桶号。 */
    private fun bucket(p: Float): Int = floor(p.coerceIn(0f, 1f) * BUCKET).toInt()

    /**
     * 这一轮发射里，哪些行需要重刷。
     *
     * @param prev 上一帧的任务表（首次为空）。
     * @param next 本帧的任务表。
     * @returns 需要重刷的扩展 id 集合；空集 = 整轮都不用动。
     */
    fun changedIds(
        prev: Map<String, ExtensionManager.ExtTask>,
        next: Map<String, ExtensionManager.ExtTask>,
    ): Set<String> {
        val out = LinkedHashSet<String>()
        for ((id, t) in next) {
            val before = prev[id]
            if (before == null) {
                out.add(id)
                continue
            }
            if (before.state != t.state) {
                out.add(id)
                continue
            }
            if (bucket(before.progress) != bucket(t.progress)) out.add(id)
        }
        // 上一帧有、本帧没有 = 任务被移除（30s 后自动清理），那一行要回到「未安装」外观
        for (id in prev.keys) {
            if (!next.containsKey(id)) out.add(id)
        }
        return out
    }

    /**
     * 这一轮是否需要重刷表头（「已装 N / 总 M」）。
     *
     * 只跟**状态**走：进度前进不会改变已装数量，此时刷表头是纯浪费。
     * 首次发射（无上一帧）必须刷。
     *
     * @param prev 上一帧的任务表。
     * @param next 本帧的任务表。
     * @returns true = 需要重刷表头。
     */
    fun stateChanged(
        prev: Map<String, ExtensionManager.ExtTask>,
        next: Map<String, ExtensionManager.ExtTask>,
    ): Boolean {
        if (prev.isEmpty() && next.isNotEmpty()) return true
        if (prev.size != next.size) return true
        for ((id, t) in next) {
            val before = prev[id]
            if (before == null || before.state != t.state) return true
        }
        for (id in prev.keys) {
            if (!next.containsKey(id)) return true
        }
        return false
    }

    /**
     * 首次发射要不要全刷。
     *
     * @param next 本帧的任务表。
     * @param prev 上一帧的任务表。
     * @returns true = 全刷。
     */
    fun allIds(
        next: Map<String, ExtensionManager.ExtTask>,
        prev: Map<String, ExtensionManager.ExtTask>,
    ): Boolean = prev.isEmpty() && next.isNotEmpty()
}
