package app.dsh.mobile.engine

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GuestPathsTest {
    private val home = File("files/dsh-home")
    private val ws = File("Download/DSH MOBILE")
    private val engine = File("files/engine")

    private fun host(path: String) = GuestPaths.toHost(path, home, ws, engine)

    @Test
    fun workspaceAndProfileSpellingsStayDistinct() {
        assertEquals(ws.absolutePath, host("/ws"))
        assertEquals(home.absolutePath, host("/dsh/"))
        assertEquals(File(ws, "project A").absolutePath, host("//ws/./project A/"))
        assertEquals(File(home, "workspaces").absolutePath, host("/dsh//workspaces"))
        assertEquals(File(engine, "plugins/p.tgz").absolutePath, host("/eng/plugins/p.tgz"))
        assertTrue(GuestPaths.isGuest("//ws/./project A/"))
    }

    @Test
    fun onlyReplaceTheExactEngineDirectoryInPatchArguments() {
        val root = "/data/user/0/app/files/engine"
        val guest = "/eng/lib/node_modules/@xiaopb/dsh-hardssh/cordis.patch.yml"
        assertEquals(guest, GuestPaths.enginePath(root + guest.removePrefix("/eng"), root))
        assertEquals(guest, GuestPaths.enginePath(guest, root))
        val sibling = "$root-extra/plugin patch.yml"
        assertEquals(sibling, GuestPaths.enginePath(sibling, root))
        assertNull(GuestPaths.enginePath("$root/../other", root))
        assertNull(GuestPaths.enginePath("relative.yml", root))
    }

    @Test
    fun neverRebaseAnUnrelatedPathOrAnEscapingParent() {
        for (path in listOf("ws/test", "/dshx/a", "/data/user/0/files/plugin-staging/p.tgz",
            "/ws/../other", "/eng/pkg/../../other", "/dsh/a\u0000b")) {
            assertNull(path, host(path))
            assertFalse(path, GuestPaths.isGuest(path))
        }
    }
}
