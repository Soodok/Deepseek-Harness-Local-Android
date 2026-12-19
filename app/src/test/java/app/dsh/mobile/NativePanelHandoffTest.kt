package app.dsh.mobile

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativePanelHandoffTest {
    @Test
    fun successfulPanelOpenReturnsToTheExistingWebHost() {
        val source = File("src/main/java/app/dsh/mobile/NativeChatActivity.kt").readText()
        val start = source.indexOf("host.requestPanel(id, session, ::current)")
        val end = source.indexOf("\n    }", start)
        val section = source.substring(start, end)
        assertTrue(section.contains("returnToWebPluginPanel()"))
        assertFalse(section.contains("openWebFallback()"))
    }

    @Test
    fun pluginPanelReturnDoesNotReplayTheNativeSessionHandoff() {
        val source = File("src/main/java/app/dsh/mobile/NativeChatActivity.kt").readText()
        val start = source.indexOf("private fun returnToWebPluginPanel()")
        val end = source.indexOf("private fun openWebFallback()", start)
        val section = source.substring(start, end)
        assertTrue(section.contains("if (returnsToWeb())"))
        assertTrue(section.contains("setResult(RESULT_CANCELED)"))
        assertTrue(section.contains("finish()"))
    }
}
