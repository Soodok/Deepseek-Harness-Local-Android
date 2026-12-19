package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * issue 80fd70d6a5c9：升级后必须回收旧 Service Worker 状态，否则旧 SW 继续拦截
 * `/plugins`，首屏白屏。
 *
 * 这组断言盯的是**四件不同的事**，任何一条被改坏都要能各自变红：
 * 1. 主目录被改名（不是就地删除：改名是 O(1)，主线程不能递归删 469 MB）；
 * 2. 内容是"移走"而不是"清空"——改名前后文件名与内容都还在（证明是 rename）；
 * 3. 同版本号再跑一次不动任何东西（幂等）；
 * 4. 没有 SW 目录时也要记账，避免每次启动都 stat。
 */
class WebViewStaleStateTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun makeSwDir(root: File, files: Int = 3): File {
        val dir = WebViewStaleState.serviceWorkerDir(root)
        dir.mkdirs()
        repeat(files) { i ->
            File(dir, "ScriptCache/script-$i.js").apply {
                parentFile!!.mkdirs()
                writeText("SW-$i")
            }
        }
        return dir
    }

    @Test fun upgradeRetiresStaleServiceWorkerState() {
        val root = tmp.newFolder("data")
        val sw = makeSwDir(root)
        val result = WebViewStaleState.purge(root, versionCode = 412, lastPurgedVersion = 407, now = 1796583721L)

        assertTrue("升级后应清理", result.purged)
        assertFalse("原目录必须不再可见（否则 SW 继续生效）", sw.exists())
        val moved = result.movedTo!!
        assertTrue("新目录名必须带标记，便于遗留清扫识别", moved.name == WebViewStaleState.PURGE_PREFIX + "1796583721")
        // 证明是 rename 而不是"删了再建空目录"
        assertTrue("改名后内容必须还在（说明没走删除路径）", File(moved, "ScriptCache/script-0.js").readText() == "SW-0")
    }

    @Test fun sameVersionIsNoOp() {
        val root = tmp.newFolder("data2")
        val sw = makeSwDir(root)
        val result = WebViewStaleState.purge(root, versionCode = 412, lastPurgedVersion = 412)

        assertFalse("同版本不应重复清理", result.purged)
        assertNull("没有改名就不该有目标目录", result.movedTo)
        assertTrue("原目录必须原样保留", sw.isDirectory)
        assertEquals("账不前进", 412, result.versionCode)
    }

    @Test fun missingDirectoryStillAdvancesLedger() {
        val root = tmp.newFolder("data3")
        val result = WebViewStaleState.purge(root, versionCode = 412, lastPurgedVersion = 0)

        assertFalse("没有 SW 数据就不该报清理", result.purged)
        assertEquals("没数据也要记账，避免每次启动 stat", 412, result.versionCode)
    }

    @Test fun firstInstallPurgesAndRecordsVersion() {
        val root = tmp.newFolder("data4")
        makeSwDir(root)
        val result = WebViewStaleState.purge(root, versionCode = 412, lastPurgedVersion = 0)

        assertTrue(result.purged)
        assertEquals(412, result.versionCode)
    }

    @Test fun deleteTreeRemovesNestedContent() {
        val root = tmp.newFolder("data5")
        val sw = makeSwDir(root, files = 2)
        assertTrue(WebViewStaleState.deleteTree(sw))
        assertFalse(sw.exists())
        assertTrue("删除不存在的目标也返回成功", WebViewStaleState.deleteTree(sw))
    }

    @Test fun sweepRemovesOnlyLeftoverPurgeDirs() {
        val root = tmp.newFolder("data6")
        val sw = makeSwDir(root, files = 1)
        val leftover = File(sw.parentFile, WebViewStaleState.PURGE_PREFIX + "111").apply {
            File(this, "x").apply { parentFile!!.mkdirs(); writeText("x") }
        }
        assertEquals("应只扫掉遗留目录", 1, WebViewStaleState.sweepLeftovers(root))
        assertFalse(leftover.exists())
        assertTrue("在用的主目录不能被扫掉", sw.isDirectory)
    }

    @Test fun leftoverOnlyRunStillSweeps() {
        // 上次删除途中被杀：只剩半删目录，本次没有主目录要处理。
        // 这条断言盯的是「既不迁就也能清理」——否则残留永远没人管。
        val root = tmp.newFolder("data7")
        val parent = WebViewStaleState.serviceWorkerDir(root).parentFile!!
        parent.mkdirs()
        val leftover = File(parent, WebViewStaleState.PURGE_PREFIX + "999").apply {
            File(this, "Cache").apply { parentFile!!.mkdirs(); writeText("x") }
        }
        val result = WebViewStaleState.purge(root, versionCode = 412, lastPurgedVersion = 412)
        assertFalse("同版本且无主目录：不该报清理", result.purged)
        assertEquals("账要到 412", 412, result.versionCode)
        assertTrue("遗留目录必须被识别出来（否则后台线程不会起）",
            WebViewStaleState.listLeftovers(root).any { it.name == leftover.name })
        assertEquals("清扫数应为 1", 1, WebViewStaleState.sweepLeftovers(root))
        assertFalse(leftover.exists())
    }

    @Test fun renameBlockedKeepsInUseDirectory() {
        // 审查发现的真实危险分支：改名被拦时退回「原地递归删除」，会把**仍在使用的**
        // Service Worker 数据库删成半删状态。Chromium 遇到半删的 LevelDB/CacheStorage
        // 会注册一直失败 / 首屏反复异常，比什么都不做更糟。
        //
        // 这里用「目标改名位置已被同名目录占住」来制造 renameTo 失败（Windows 上
        // rename 到已存在的目录必失败），断言：绝不删原目录、且不记账。
        val root = tmp.newFolder("data8")
        val sw = makeSwDir(root, files = 2)
        val blocker = File(WebViewStaleState.serviceWorkerDir(root).parentFile, WebViewStaleState.PURGE_PREFIX + "555")
        blocker.mkdirs()
        File(blocker, "keep").apply { parentFile!!.mkdirs(); writeText("keep") }
        val result = WebViewStaleState.purge(root, versionCode = 412, lastPurgedVersion = 407, now = 555L)
        assertFalse("改名失败不能算清理成功", result.purged)
        assertNull("改名失败时不能返回要删除的目标", result.movedTo)
        assertTrue("仍在使用的目录必须原样保留", sw.isDirectory && File(sw, "ScriptCache/script-0.js").isFile)
        assertEquals("不记账，下次启动再试", 407, result.versionCode)
        assertTrue("占位的同名目录也不该被动", blocker.isDirectory)
    }
}
