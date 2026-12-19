package app.dsh.mobile

import org.junit.Assert.*
import org.junit.Test

class WebPanelShortcutsTest {
    @Test fun onlyPlainRowsLeaveTheHost() {
        val rows = WebPanelShortcuts.decode("""[
            {"id":"order","label":"任务","order":1,"private":"ignored"},
            {"id":"order","label":"also ignored","order":2},
            {"id":"https://example.org","label":"Not a panel","order":3},
            {"id":"foo","label":"a\u0000b","order":4},
            {"id":"demo","label":"Demo","order":{}},
            {"id":"../path","label":"Invalid","order":0},null
        ]""")
        assertEquals(listOf(mapOf("id" to "order", "label" to "任务", "order" to 1)), rows)
        assertTrue(WebPanelShortcuts.decode("not-json").isEmpty())
        assertTrue(WebPanelShortcuts.decode(null).isEmpty())
    }

    @Test fun listingCannotSurviveAHostRestartOrDocumentReplacement() {
        val panels = WebPanelShortcuts()
        val request = panels.begin("boot1")
        assertTrue(panels.publish(request, "boot1", sample).isNotEmpty())
        assertTrue(panels.allows("boot1", "tools"))
        assertFalse(panels.allows("boot2", "tools"))
        assertFalse(panels.allows("boot1", "not-in-registry"))
        val stale = panels.begin("boot1")
        panels.invalidate()
        assertTrue(panels.publish(stale, "boot1", sample).isEmpty())
        assertFalse(panels.allows("boot1", "tools"))
        assertTrue(panels.publish(panels.begin("boot1"), "boot2", sample).isEmpty())
    }

    private val sample = """[{"id":"tools","label":"Tools","order":0}]"""
}
