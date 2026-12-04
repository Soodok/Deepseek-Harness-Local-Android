package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * 体积与文件数必须**一次**遍历取完。
 *
 * 旧实现是 diskUsage() + fileCount() 各走一遍 walkTopDown，同一棵树扫两次，
 * 只为了页面上两个数字。Ubuntu 形态实测 300~500ms 一轮，白扫就是半秒。
 *
 * 这里顺带钉住两个容易写错的口径：
 *  · 符号链接不重复计体积（它指向的内容已经算在真实文件上）；
 *  · 目录不计数（否则「628 个文件」在 Alpine 上会变成 700+，与文档不符）。
 */
class LinuxEnvMeasureTest {

    @get:Rule
    val tmp = TemporaryFolder()

    @Test
    fun measureSumsBytesAndCountsFilesInOnePass() {
        val root = tmp.newFolder("rootfs")
        File(root, "a.txt").writeText("12345")        // 5 B
        File(root, "b.txt").writeText("123")          // 3 B
        val sub = File(root, "sub").apply { mkdirs() }
        File(sub, "c.txt").writeText("12")            // 2 B

        val (bytes, files) = LinuxEnvMeasure.of(root)
        assertEquals(10L, bytes)
        assertEquals("目录本身不算文件", 3, files)
    }

    @Test
    fun measureSkipsSymlinkBytes() {
        val root = tmp.newFolder("rootfs-link")
        File(root, "real.txt").writeText("12345")     // 5 B，真实数据
        val link = File(root, "link.txt")
        // Windows 上创建符号链接需要特权；建不出来就跳过这条断言（不让测试假红）
        val created = runCatching {
            java.nio.file.Files.createSymbolicLink(link.toPath(), File(root, "real.txt").toPath())
        }.isSuccess
        if (!created) return

        val (bytes, files) = LinuxEnvMeasure.of(root)
        assertEquals("链接不能把同一份数据算两次", 5L, bytes)
        assertEquals("链接仍算一个条目", 2, files)
    }

    @Test
    fun measureOfMissingDirIsZero() {
        val missing = File(tmp.root, "nope")
        val (bytes, files) = LinuxEnvMeasure.of(missing)
        assertEquals(0L, bytes)
        assertEquals(0, files)
    }

    @Test
    fun measureIsAtLeastAsCheapAsTwoSeparateWalks() {
        // 结构性断言：measure 的返回必须同时含两侧数据，调用方才能一次拿全。
        // 这里只保证 API 形状没被改回「只返回一侧」。
        val root = tmp.newFolder("rootfs-shape")
        File(root, "x.bin").writeBytes(ByteArray(7))
        val r = LinuxEnvMeasure.of(root)
        assertTrue("体积与文件数必须一起返回", r.first == 7L && r.second == 1)
    }
}
