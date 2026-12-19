package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 2026-12-08 反馈（红魔 10 Air / beta.36）问题二：**扩展中心列表上下滑动卡顿，划一段距离就卡住**。
 *
 * 代码里有一处与「滚动」直接相关的主线程放大：`ExtensionStoreActivity` 收集
 * `manager.tasks` 状态流时，**每来一次发射就刷新全部行 + 表头**：
 *
 * ```
 * uiScope.launch { manager.tasks.collect { items.forEach { refreshRow(it) }; refreshHeader() } }
 * ```
 *
 * 而 `refreshRow` 在 Linux 模式下每次都要走 `stateOf()` → `versionInventory(ext)` →
 * `ExtensionVersionPlan.state(...)` 清点包集。三个并发下载各发若干次进度，
 * 一次批量安装就是「行数 × 发射次数」的重复清点 + 反复 setText/重排。
 * 用户手动滚动时，这条流照样在发射，主线程被抢走 → 滚动停顿。
 *
 * 这里守的是「只刷该刷的行」这条判据：
 *  · 进度小步前进（同一 10% 桶内）不该触发任何重刷；
 *  · 状态真的变了（排队/运行/完成/失败）必须刷；
 *  · 表头（已装/总数文案）只在**状态**变化时刷，进度变化不该动它；
 *  · 首次发射（没有上一帧）必须全刷，否则页面一进来就是空的。
 */
class ExtensionRefreshPlanTest {

    private fun task(id: String, state: ExtensionManager.TaskState, progress: Float) =
        ExtensionManager.ExtTask(id, id, progress, "stage", state)

    @Test fun firstEmissionRefreshesEverything() {
        val next = mapOf("a" to task("a", ExtensionManager.TaskState.RUNNING, 0.2f))
        assertTrue(ExtensionRefreshPlan.allIds(next, emptyMap()))
        assertEquals(setOf("a"), ExtensionRefreshPlan.changedIds(emptyMap(), next))
        assertTrue(ExtensionRefreshPlan.stateChanged(emptyMap(), next))
    }

    @Test fun progressInsideSameBucketDoesNotRefresh() {
        val prev = mapOf("a" to task("a", ExtensionManager.TaskState.RUNNING, 0.41f))
        val next = mapOf("a" to task("a", ExtensionManager.TaskState.RUNNING, 0.44f))
        assertEquals(emptySet<String>(), ExtensionRefreshPlan.changedIds(prev, next))
        assertFalse(ExtensionRefreshPlan.stateChanged(prev, next))
    }

    @Test fun progressCrossingBucketDoesRefreshThatRowOnly() {
        val prev = mapOf(
            "a" to task("a", ExtensionManager.TaskState.RUNNING, 0.41f),
            "b" to task("b", ExtensionManager.TaskState.RUNNING, 0.10f),
        )
        val next = mapOf(
            "a" to task("a", ExtensionManager.TaskState.RUNNING, 0.52f),
            "b" to task("b", ExtensionManager.TaskState.RUNNING, 0.10f),
        )
        assertEquals(setOf("a"), ExtensionRefreshPlan.changedIds(prev, next))
        // 只有进度前进、没有状态跃迁：表头不该被重刷。
        assertFalse(ExtensionRefreshPlan.stateChanged(prev, next))
    }

    @Test fun stateChangeRefreshesRowAndHeader() {
        val prev = mapOf("a" to task("a", ExtensionManager.TaskState.RUNNING, 0.9f))
        val next = mapOf("a" to task("a", ExtensionManager.TaskState.DONE, 1f))
        assertEquals(setOf("a"), ExtensionRefreshPlan.changedIds(prev, next))
        assertTrue(ExtensionRefreshPlan.stateChanged(prev, next))
    }

    @Test fun addedAndRemovedIdsCount() {
        val prev = mapOf("a" to task("a", ExtensionManager.TaskState.RUNNING, 0.5f))
        val next = mapOf("b" to task("b", ExtensionManager.TaskState.QUEUED, 0f))
        assertEquals(setOf("a", "b"), ExtensionRefreshPlan.changedIds(prev, next))
        assertTrue(ExtensionRefreshPlan.stateChanged(prev, next))
    }

    @Test fun unchangedMapIsFullyQuiet() {
        val same = mapOf("a" to task("a", ExtensionManager.TaskState.RUNNING, 0.5f))
        assertEquals(emptySet<String>(), ExtensionRefreshPlan.changedIds(same, same))
        assertFalse(ExtensionRefreshPlan.stateChanged(same, same))
    }
}
