package app.dsh.mobile

import app.dsh.mobile.EnvState
import app.dsh.mobile.Phase
import app.dsh.mobile.WorkbenchFacts
import app.dsh.mobile.reduceWorkbench
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 首屏骨架：读盘未完成时页面必须是「读取中」，不能是「未部署」。
 *
 * 起因（2026-12-03 用户反馈）：进入 Linux 容器首屏好几秒什么都不显示。
 * 排查结论是门控而不是线程 —— 视图树在 onCreate 里就建好了，但第一次
 * wb.render() 要等整串读盘做完，而那一串里既有 fork 容器查包（pkg.installed），
 * 也有两次整树遍历（diskUsage + fileCount）。渲染被慢 IO 门控，屏幕就停在空壳上。
 *
 * 修法是把读盘拆成快 / 慢两段，快段回来先画。于是需要一个「快段还没回来」
 * 的显式状态：[Phase.LOADING]。这个测试锁住它的语义边界：
 *   - 它压过一切，不会被归约成 SETUP / READY（把装好的机器报成没装比空白更糟）；
 *   - 它不说任何结论（没有故障文案、没有「缺什么」、画面与命令区都不出）；
 *   - 它不许可发起操作。
 */
class WorkbenchLoadingSkeletonTest {

    @Test
    fun loadingIsItsOwnPhaseNotNotDeployed() {
        // 字段全是默认值 —— 正是快事实还没回来的真实形态
        val state = reduceWorkbench(WorkbenchFacts(loading = true))
        assertEquals(Phase.LOADING, state.phase)
    }

    @Test
    fun loadingOutranksFactsThatLookDeployedOrBroken() {
        // 即便快照里已经带了「看起来就绪」或「看起来坏了」的字段，
        // loading 仍然优先：那些字段在快段回来前都是占位，不是结论。
        val readyish = WorkbenchFacts(loading = true, envState = EnvState.READY)
        assertEquals(Phase.LOADING, reduceWorkbench(readyish).phase)

        val brokenish = WorkbenchFacts(loading = true, envState = EnvState.BROKEN)
        assertEquals(Phase.LOADING, reduceWorkbench(brokenish).phase)
    }

    @Test
    fun loadingStatesNoVerdict() {
        val state = reduceWorkbench(WorkbenchFacts(loading = true))
        assertNull("读盘中不能报故障", state.fault)
        assertNull("读盘中不能报故障种类", state.faultKind)
        assertNull("读盘中不能报缺什么", state.bannerArg)
        assertFalse("读盘中画面区不能出现", state.screenVisible)
        assertFalse("读盘中命令区不能出现", state.consoleVisible)
        assertFalse("读盘中不能放行操作", state.actionsAllowed)
        assertFalse("读盘中也不该放行重装", state.repairAllowed)
    }

    @Test
    fun loadingShowsUnknownMetricsNotZero() {
        // 「还不知道」必须区别于「已知是 0」：工具数与体积都留 null，
        // 视图层据此显示破折号；写成 0 会让用户以为一个工具都没装。
        val state = reduceWorkbench(WorkbenchFacts(loading = true))
        assertNull(state.toolCount)
        assertNull(state.diskBytes)
    }

    @Test
    fun loadingEndsOnceFactsArrive() {
        // 反向对照：同一份默认事实，只要 loading=false 就必须落到 SETUP。
        // 这条是负向对照 —— 如果 LOADING 分支写成无条件返回，
        // 这里会红，说明骨架永远不会退出。
        val state = reduceWorkbench(WorkbenchFacts())
        assertEquals(Phase.SETUP, state.phase)
        assertTrue("SETUP 下引导步骤必须可见", state.currentStep >= 1)
    }
}
