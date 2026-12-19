package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 反馈 2026-12-08（红魔 10 Air / beta.36）：「一键批量装多个插件时应用崩溃」。
 *
 * 三条反馈的 logs 段里 `### logcat` 全是 `(logcat: no matching lines)` ——
 * 用户明明勾了 logcat，采集侧一条都没拿到，于是**崩溃堆栈一次都没有**，
 * 只有引擎反复冷启这一条间接证据，无法归因。
 *
 * 这里守两件事：
 *  1. **崩溃专用缓冲区**（`logcat -b crash`）必须被采集 —— 主缓冲区按 TAG 过滤，
 *     真崩溃常常是别的 TAG 或 native，过滤后正好漏掉；
 *  2. 但只留**本进程**的崩溃块 —— 崩溃缓冲区里可能有别的 App 的堆栈，
 *     那是别人的数据，不该发送出去。
 *
 * 另外 `filesDir/crash-last.txt`（DshApp 的全局 UncaughtExceptionHandler 落的盘）
 * 一定要进报告 —— 它是 Java 崩溃唯一可靠的现场，此前从未被采集。
 */
class LogcatFilterTest {

    // 主缓冲区：TAG 过滤

    @Test fun keepsOurPackageLines() {
        assertTrue(LogcatFilter.keepMain("12-08 17:32:25.123  1234  1234 I app.dsh.mobile: hello"))
        assertTrue(LogcatFilter.keepMain("12-08 17:32:25.123  1234  1234 I EngineSupervisor: restarted"))
    }

    @Test fun keepsCrashLookingLines() {
        assertTrue(LogcatFilter.keepMain("12-08 17:32:25.123  1234  1234 E AndroidRuntime: FATAL EXCEPTION: main"))
        assertTrue(LogcatFilter.keepMain("12-08 17:32:25.123  1234  1234 F libc: Fatal signal 11 (SIGSEGV)"))
        assertTrue(LogcatFilter.keepMain("12-08 17:32:25.123  1234  1234 E DEBUG: tombstone written"))
    }

    @Test fun dropsUnrelatedNoise() {
        assertFalse(LogcatFilter.keepMain("12-08 17:32:25.123  1234  1234 I WifiService: connecting..."))
        assertFalse(LogcatFilter.keepMain("12-08 17:32:25.123  1234  1234 D dalvikvm: GC freed 12KB"))
    }

    // 崩溃缓冲区：只留本进程的块

    @Test fun keepsOurCrashBlockAndDropsForeignOne() {
        val raw = listOf(
            "12-08 17:20:00.000  100  100 E AndroidRuntime: FATAL EXCEPTION: main",
            "12-08 17:20:00.000  100  100 E AndroidRuntime: Process: com.other.app, PID: 100",
            "12-08 17:20:00.000  100  100 E AndroidRuntime: java.lang.IllegalStateException: theirs",
            "12-08 17:32:25.123  1234  1234 E AndroidRuntime: FATAL EXCEPTION: main",
            "12-08 17:32:25.123  1234  1234 E AndroidRuntime: Process: app.dsh.mobile, PID: 1234",
            "12-08 17:32:25.123  1234  1234 E AndroidRuntime: java.lang.NullPointerException",
            "12-08 17:32:25.123  1234  1234 E AndroidRuntime: 	at app.dsh.mobile.ExtensionStoreActivity.onCreate",
        ).joinToString("\n")
        val out = LogcatFilter.renderCrash(raw)
        assertTrue("本进程崩溃块必须保留", out.contains("app.dsh.mobile, PID: 1234"))
        assertTrue("堆栈行必须跟着块一起保留", out.contains("ExtensionStoreActivity.onCreate"))
        assertFalse("别的 App 的崩溃不许外发", out.contains("com.other.app"))
        assertFalse("别的 App 的异常类不许外发", out.contains("theirs"))
    }

    @Test fun emptyCrashBufferRendersNothing() {
        assertEquals("", LogcatFilter.renderCrash(""))
    }

    // 整体渲染：空段要有可辨识的标注，且区分“没采到”与“没有崩溃”

    @Test fun renderMarksMissingSectionsDistinctly() {
        val text = LogcatFilter.render(main = "", crash = "", javaCrash = "")
        assertTrue(text.contains("(logcat: no matching lines)"))
        assertTrue(text.contains("(crash buffer: empty)"))
        assertTrue(text.contains("(crash-last: none)"))
    }

    @Test fun renderIncludesJavaCrashWhenPresent() {
        val text = LogcatFilter.render(
            main = "12-08 17:32:25.123 1 1 I app.dsh.mobile: hi",
            crash = "12-08 17:32:25.123 1 1 E AndroidRuntime: FATAL EXCEPTION: main",
            javaCrash = "time: 1796724745123\nthread: main\njava.lang.NullPointerException\n\tat X",
        )
        assertTrue(text.contains("### crash-last.txt"))
        assertTrue(text.contains("NullPointerException"))
        assertTrue(text.contains("### logcat (crash buffer)"))
    }
}
