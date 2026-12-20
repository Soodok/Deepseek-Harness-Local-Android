package app.dsh.mobile.engine

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

// Host org.json rejects duplicate keys; Android needs the same strict reader used at startup.
internal fun validateRegistryFixture(text: String) {
    if (System.getProperty("java.vm.name") == "Dalvik") {
        EngineConfig.validateWorkspaceRegistryJson(text)
    } else {
        val input = org.json.JSONTokener(text)
        require(input.nextValue() is JSONObject && input.nextClean() == '\u0000')
    }
}

class WorkspaceRegistryRepairTest {
    @get:Rule val temp = TemporaryFolder()
    private val registry get() = File(temp.root, "storages/workspace.json")
    private val workspaces get() = File(temp.root, "workspaces")
    private fun mapGuest(path: String) =
        GuestPaths.toHost(path, temp.root, workspaces, File(temp.root, "engine"))

    private fun heal() = EngineConfig.healWorkspaceRegistry(registry, ::validateRegistryFixture, ::mapGuest)

    private fun write(text: String) {
        registry.parentFile!!.mkdirs()
        registry.writeText(text)
    }

    private fun backups() = registry.parentFile!!.listFiles()!!.filter {
        it.name.startsWith("workspace.json.before-heal-")
    }

    private fun fixture(vararg paths: String): JSONObject {
        val rows = JSONObject()
        val ids = JSONArray()
        paths.forEachIndexed { index, path ->
            val id = "w$index"
            ids.put(id)
            rows.put(id, JSONObject().put("path", path).put("sessionIds", JSONArray().put("s$index")))
        }
        return JSONObject().put("tables", JSONObject().put("workspaces", rows))
            .put("global", JSONObject().put("workspaceIds", ids))
    }

    @Test
    fun missingIsANoOpButNonFileAndBrokenRegistriesFailClosed() {
        assertEquals(0, heal())
        assertFalse(registry.parentFile!!.exists())
        val valid = fixture("/project").toString()
        val duplicateKey = """{"global":{},${valid.drop(1)}"""
        for (bad in listOf("", "{", "{}", "[]", "$valid {}", duplicateKey, """{"tables":{"workspaces":[]}}""")) {
            write(bad)
            assertThrows(Exception::class.java) { heal() }
            assertEquals(bad, registry.readText())
            assertTrue(backups().isEmpty())
        }
        assertTrue(registry.delete())
        assertTrue(registry.mkdir())
        assertThrows(Exception::class.java) { heal() }
    }

    @Test
    fun reportsParsingFailureWithoutEchoingRegistryContents() {
        write("""{"private-path":"sensitive","global":{""")
        val failure = assertThrows(Exception::class.java) { heal() }
        assertFalse(failure.message.orEmpty().contains("sensitive"))
        assertTrue(failure.message.orEmpty().contains("workspace", ignoreCase = true))
    }

    @Test
    fun malformedOrderCannotBeSilentlyRewritten() {
        for (ids in listOf(JSONArray().put("unknown"), JSONArray().put(12), JSONObject.NULL)) {
            val root = fixture("/same", "/same")
            root.getJSONObject("global").put("workspaceIds", ids)
            val original = root.toString()
            write(original)
            assertThrows(Exception::class.java) { heal() }
            assertEquals(original, registry.readText())
            assertTrue(backups().isEmpty())
        }
    }

    @Test
    fun invalidSessionsCannotBeCoercedOrDroppedDuringMerge() {
        for (bad in listOf(JSONObject.NULL, "s", JSONArray().put("ok").put(7), JSONArray().put(""))) {
            val root = fixture("/project", "/project")
            root.getJSONObject("tables").getJSONObject("workspaces").getJSONObject("w1")
                .put("sessionIds", bad)
            val original = root.toString()
            write(original)
            assertThrows(Exception::class.java) { heal() }
            assertEquals(original, registry.readText())
            assertTrue(backups().isEmpty())
        }
    }

    @Test
    fun onlyExistingBindTargetsAreTranslatedAndThenMergedInDisplayOrder() {
        val project = temp.newFolder("workspaces", "project")
        val root = fixture(project.absolutePath, "/ws/project", "/dsh/workspaces/project", "/home/project")
        root.getJSONObject("global").put("workspaceIds", JSONArray("""["w2","w0","w1"]"""))
            .put("pinnedSessionIds", JSONArray().put("s1"))
            .put("archivedSessionIds", JSONArray().put("archived"))
        val rows = root.getJSONObject("tables").getJSONObject("workspaces")
        rows.getJSONObject("w2").put("custom", true)
        rows.getJSONObject("w1").put("title", "project")
        val original = root.toString(2) + "\r\n"
        write(original)
        assertTrue(heal() > 0)
        assertArrayEquals(original.toByteArray(), backups().single().readBytes())
        val result = JSONObject(registry.readText())
        val global = result.getJSONObject("global")
        assertEquals("""["w2","w3"]""", global.getJSONArray("workspaceIds").toString())
        assertEquals("""["s1"]""", global.getJSONArray("pinnedSessionIds").toString())
        assertEquals("""["archived"]""", global.getJSONArray("archivedSessionIds").toString())
        val kept = result.getJSONObject("tables").getJSONObject("workspaces")
        assertEquals(2, kept.length())
        assertTrue(kept.getJSONObject("w2").getBoolean("custom"))
        assertEquals("project", kept.getJSONObject("w2").getString("title"))
        assertEquals(project.absolutePath, kept.getJSONObject("w2").getString("path"))
        assertEquals("""["s2","s0","s1"]""", kept.getJSONObject("w2").getJSONArray("sessionIds").toString())
        assertEquals("/home/project", kept.getJSONObject("w3").getString("path"))
        assertFalse(kept.getJSONObject("w3").has("title"))
        val once = registry.readBytes()
        assertEquals(0, heal())
        assertArrayEquals(once, registry.readBytes())
        assertEquals(1, backups().size)
    }

    @Test
    fun unresolvedPathsAreNeverCreatedOrMatchedByBasename() {
        temp.newFolder("workspaces", "project")
        temp.newFile("workspaces/file")
        val original = fixture(
            "/root/project", "/unmounted/project", "/ws/sub/project", "/ws/file",
            "/dsh/missing", "/eng/missing", "/ws/../project",
        ).toString()
        write(original)
        assertEquals(0, heal())
        assertEquals(original, registry.readText())
        assertFalse(File(workspaces, "sub").exists())
        assertFalse(File(temp.root, "missing").exists())
        assertFalse(File(temp.root, "engine").exists())
        assertTrue(backups().isEmpty())
    }

    @Test
    fun refuseToOverwriteAnInterveningUpdate() {
        temp.newFolder("workspaces", "project")
        write(fixture("/ws/project").toString())
        val newer = fixture("/new").toString()
        assertThrows(Exception::class.java) {
            EngineConfig.healWorkspaceRegistry(registry) { path ->
                write(newer)
                mapGuest(path)
            }
        }
        assertEquals(newer, registry.readText())
    }
}
