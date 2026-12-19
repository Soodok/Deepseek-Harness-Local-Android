package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** issue 709664af21e8：读不了的 profiles/web/package.json 应被隔离并从快照还原。 */
class PrivilegeQuarantineTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun setup(withSnapshot: Boolean): Pair<File, File> {
        val home = tmp.newFolder("dsh-home")
        val pj = File(home, "profiles/web/package.json").apply {
            parentFile!!.mkdirs(); writeText("BROKEN")
        }
        if (withSnapshot) File(home, "profiles.last-good/web/package.json").apply {
            parentFile!!.mkdirs(); writeText("{\"good\":true}")
        }
        return home to pj
    }

    private val unreadable: (File) -> Boolean = { false }

    @Test fun readableFileIsUntouched() {
        val (home, pj) = setup(true)
        assertFalse(Privilege.quarantineUnreadableProfileManifestAt(home) { true })
        assertEquals("BROKEN", pj.readText())
    }

    @Test fun unreadableFileIsIsolatedAndRestoredFromSnapshot() {
        val (home, pj) = setup(true)
        assertTrue(Privilege.quarantineUnreadableProfileManifestAt(home, unreadable))
        assertEquals("{\"good\":true}", pj.readText())
        val kept = pj.parentFile!!.listFiles()!!.filter { it.name.startsWith("package.json.corrupt-") }
        assertEquals(1, kept.size)
        assertEquals("BROKEN", kept[0].readText())
    }

    @Test fun withoutSnapshotManifestIsLeftAbsent() {
        val (home, pj) = setup(false)
        assertTrue(Privilege.quarantineUnreadableProfileManifestAt(home, unreadable))
        assertFalse(pj.exists())
    }

    @Test fun missingManifestIsNoOp() {
        val home = tmp.newFolder("empty-home")
        assertFalse(Privilege.quarantineUnreadableProfileManifestAt(home, unreadable))
    }
}
