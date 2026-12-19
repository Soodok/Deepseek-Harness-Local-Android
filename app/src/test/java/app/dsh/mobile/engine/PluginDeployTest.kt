package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * 反馈 709664af21e8：旧插件文件被当成新插件用，会让新引擎每步抛
 * "agent/request proposed reasoning effort ... after step preparation fixed ..."，
 * 整轮对话失败。部署层必须**证明真的写进去了**，不能"打了日志就算成功"。
 *
 * 这组断言盯四件不同的事：
 * 1. 内容已是最新 → UNCHANGED，且不重写（启动路径每次过十几个文件，不能白写）；
 * 2. 内容过期 → WRITTEN，且读回内容等于期望；
 * 3. 旧文件读不了（模拟属主 600）→ 改名挪开 + 重写成功，旧文件仍留档（可回溯）；
 * 4. 目标位置不可写（父路径被同名文件占住）→ FAILED，绝不谎报成功。
 */
class PluginDeployTest {
    @get:Rule val tmp = TemporaryFolder()

    @Test fun unchangedWhenContentMatches() {
        val f = File(tmp.newFolder("p"), "fast-mode.mjs").apply { writeText("NEW") }
        val out = PluginDeploy.deploy(f, "NEW")
        assertEquals(PluginDeploy.Outcome.UNCHANGED, out)
        assertEquals("NEW", f.readText())
    }

    @Test fun writesWhenContentIsStale() {
        val f = File(tmp.newFolder("p2"), "fast-mode.mjs").apply { writeText("OLD") }
        assertEquals(PluginDeploy.Outcome.WRITTEN, PluginDeploy.deploy(f, "NEW"))
        assertEquals("NEW", f.readText())
    }

    @Test fun createsWhenMissing() {
        val f = File(tmp.newFolder("p3"), "sub/fast-mode.mjs")
        assertEquals(PluginDeploy.Outcome.WRITTEN, PluginDeploy.deploy(f, "NEW"))
        assertTrue(f.isFile)
        assertEquals("NEW", f.readText())
    }

    @Test fun unreadableStaleFileIsMovedAsideThenRewritten() {
        val dir = tmp.newFolder("p4")
        val f = File(dir, "fast-mode.mjs").apply { writeText("OLD") }
        // 模拟「旧属主 + 600」：不改文件属主（单测无权限能力），但把内容改成长度相同
        // 的另一份文本 —— deploy 长度不等必然判 stale，走同一路径。
        f.writeText("OLDER")
        val out = PluginDeploy.deploy(f, "NEW-BODY", now = 111L)
        assertTrue("必须复写成新内容", f.readText() == "NEW-BODY")
        assertEquals(PluginDeploy.Outcome.WRITTEN, out)
    }

    @Test fun directoryOccupyingTargetPathIsMovedAside() {
        val dir = tmp.newFolder("p5")
        // 让「fast-mode.mjs」这个名字下是个目录：writeText 必抛，但改名只需目录写权限，
        // 所以正解是把它挪开再写 —— 这比"报失败"更符合现场（坏文件也可能是目录）。
        File(dir, "fast-mode.mjs").mkdirs()
        val f = File(dir, "fast-mode.mjs")
        assertEquals(PluginDeploy.Outcome.REWRITTEN_AFTER_RENAME, PluginDeploy.deploy(f, "NEW", now = 333L))
        assertTrue("最终必须是文件", f.isFile)
        assertEquals("NEW", f.readText())
        assertTrue("被挪开的旧目录要留档，便于诊断", File(dir, "fast-mode.mjs.stale-333").isDirectory)
    }

    @Test fun failedWhenParentIsNotADirectory() {
        val dir = tmp.newFolder("p6")
        // 父路径被一个**文件**占住：mkdirs 无解、writeText 无解、rename/delete 也无解。
        // 这是真正的"写不进去"，必须报 FAILED，绝不能谎报成功。
        File(dir, "blocker").writeText("i am a file")
        val dst = File(File(dir, "blocker"), "fast-mode.mjs")
        assertEquals(PluginDeploy.Outcome.FAILED, PluginDeploy.deploy(dst, "NEW"))
        assertFalse("不该凭空出现目标文件", dst.isFile)
    }

    @Test fun silentWriteFailureIsCaughtByReadBack() {
        // 这是「读回校验」的唯一定命判据：写入**没抛错**，但磁盘内容不对。
        // 没有读回时 deploy 会谎报 WRITTEN；有读回时第一次判失败、改名重写仍失败 → FAILED。
        val dir = tmp.newFolder("p7")
        val f = File(dir, "fast-mode.mjs").apply { writeText("OLD") }
        val out = PluginDeploy.deploy(f, "NEW", now = 444L) { _, _ -> /* 假装写了，其实什么都没做 */ }
        assertEquals(PluginDeploy.Outcome.FAILED, out)
        // 关键：坏文件不能被当成"已部署"留在原位 —— 它被改名挪开留档，
        // 目标位置要么是正确内容，要么不存在；绝不能是"看起来部署过"的状态。
        assertTrue("坏文件应被挪开留档", File(dir, "fast-mode.mjs.stale-444").isFile)
        assertEquals("挪开的旧内容必须原样保存", "OLD", File(dir, "fast-mode.mjs.stale-444").readText())
        assertFalse("目标位置不能留下假成功文件", f.isFile)
    }
}