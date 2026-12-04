package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 自检驱动的归因必须给出**重装运行时**这条路（2026-11-30 反馈 8d4ebc518fc4）。
 *
 * 用户现场：engine/ 下 node、bin.js、lib 全缺，cacheDir/runtime.zip 只剩 23MB，
 * 引擎"反复异常退出"。可界面给出的修复项里**没有重装运行时**：
 * 事实驱动的 runtime_missing 分支有（:372-377），而自检驱动的那条分支
 * （:489-525）只给了"清残渣 + 重启引擎"。重启只是重新读同一个坏运行时，
 * 用户点多少次都修不好 —— 这正是"反复退出"的体感来源。
 *
 * 断言落在 [EngineTriage.diagnose] 的返回值上：源码里"有这个词"证明不了
 * 用户真的会看到这个按钮。
 */
class SelfCheckTriageFixTest {

    private fun item(id: String, status: SelfCheck.Item.Status, detail: String = "") =
        SelfCheck.Item(id, id, status, detail)

    private fun report(vararg items: SelfCheck.Item) =
        SelfCheck.Report(items.toList(), startedAt = 0L, finishedAt = 0L)

    @Test
    fun selfCheckRuntimeFailuresOfferReinstall() {
        val facts = EngineTriage.Facts(
            logTail = "",
            runtimeIntact = true,   // 事实探测没跑（或还没坏到这个程度），只能靠自检
            selfCheck = report(
                item("runtime.entry", SelfCheck.Item.Status.FAIL, "missing bin.js"),
                item("runtime.node", SelfCheck.Item.Status.FAIL, "missing bin/node"),
                item("runtime.libs", SelfCheck.Item.Status.FAIL, "missing libreadline.so.8"),
                item("install.residue", SelfCheck.Item.Status.WARN, "runtime.zip cache 23MB"),
            ),
        )
        val d = EngineTriage.diagnose(facts)
        assertEquals(EngineTriage.Cause.RUNTIME_MISSING, d.cause)
        val kinds = d.fixes.map { it.kind }
        assertTrue(
            "运行时缺失时必须给出重装这条路，否则用户只能反复重启同一个坏运行时：" + kinds,
            kinds.contains(EngineTriage.Fix.Kind.REINSTALL_RUNTIME),
        )
        // 重装是最重的一步，必须带确认（不能一点就重下上百 MB）
        assertTrue(
            "重装必须需要确认：" + d.fixes,
            d.fixes.first { it.kind == EngineTriage.Fix.Kind.REINSTALL_RUNTIME }.needsConfirm,
        )
    }

    @Test
    fun selfCheckOnlyNonRuntimeIssuesDoNotOfferReinstall() {
        // 反例：只有磁盘/插件问题时报"重装运行时"是误导，会把用户拖去下 100MB+
        val facts = EngineTriage.Facts(
            selfCheck = report(
                item("space", SelfCheck.Item.Status.WARN, "free 800MB"),
                item("profile", SelfCheck.Item.Status.WARN, "not created yet"),
            ),
        )
        val d = EngineTriage.diagnose(facts)
        val kinds = d.fixes.map { it.kind }
        assertTrue("不该提供重装：" + kinds, !kinds.contains(EngineTriage.Fix.Kind.REINSTALL_RUNTIME))
    }
}
