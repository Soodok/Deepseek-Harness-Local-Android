package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 日志段「按字节截尾」的回归（2026-12-13 反馈 c33188d3e7ba / 6cd379f931ee）。
 *
 * ## 现场
 *
 * 两份反馈的日志段都停在半行：
 *
 *     ### logcat (last 300 lines, filtered)
 *     12-13
 *
 * 与
 *
 *     ### logcat (last 300 lines, filtered)
 *     12-13 10:41:49.885 D/WindowManager(226
 *
 * 这不是「logcat 没采到」，是**截断切在行中间**。
 *
 * ## 两处同向的缺陷
 *
 * 客户端 `ReportBundle.logcatTail()`：
 *
 *     main.lineSequence().filter { keepMain(it) }.joinToString("\n").take(LOG_TAIL_BYTES)
 *
 * `.take(65536)` 取的是**前** 64KB —— 既丢掉了最近的行（排查最需要的），
 * 又会在任意字符处切断（半个行头 `WindowManager(226` 就是这么来的）。
 *
 * 服务端 `report.php` 的 `f_str($in, "logs", 65536)` 用 `mb_substr($v, 0, 65536, "UTF-8")`，
 * 同样是**保留开头**：engine.log 一大，排在后面的 logcat 段就整段没了。
 *
 * 修法：截断一律**留尾部、按行边界**，并且给各段一个总预算。
 */
class LogcatTailTrimTest {

    private fun lines(vararg n: Int): String =
        n.joinToString("\n") { "12-13 10:41:$it.000 D/TAG(226): line $it" }

    @Test
    fun tailTrimKeepsTheNewestLinesNotTheOldest() {
        // 10 行、每行 40 字节左右；给 3 行的预算。
        val text = lines(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)
        val out = LogcatFilter.tailLines(text, 120)
        assertTrue("必须保留最新的一行", out.contains("line 10"))
        assertFalse("不能留下最旧的一行", out.contains("line 1\n"))
    }

    @Test
    fun tailTrimNeverCutsMidLine() {
        val text = lines(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)
        // 给一个故意不对齐行边界的预算。
        val out = LogcatFilter.tailLines(text, 95)
        for (line in out.lineSequence()) {
            assertTrue("每一行都要有完整的时间戳前缀（半个行头就是截断切在行中间的证据）: " + line,
                line.startsWith("12-13 10:41:"))
            assertTrue("每行都要完整收尾（不能停在 'WindowManager(226' 这种半截）: " + line,
                line.contains("line "))
        }
    }

    @Test
    fun emptyInputStaysEmpty() {
        assertEquals("", LogcatFilter.tailLines("", 1024))
    }

    @Test
    fun shortInputPassesThroughUnchanged() {
        val text = lines(1, 2)
        assertEquals(text, LogcatFilter.tailLines(text, 1 shl 20))
    }

    @Test
    fun singleHugeLineIsCutNotDropped() {
        // 一行就超预算（真实场景：一条超长 JSON 日志）。
        val huge = "12-13 10:41:00.000 D/TAG(226): " + "x".repeat(500)
        val out = LogcatFilter.tailLines(huge, 100)
        assertTrue("不能因为一行超长就返回空", out.isNotEmpty())
        assertTrue("要保留行首", out.startsWith("12-13 10:41:00.000"))
    }
}
