package app.dsh.mobile.engine

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.file.Files

class WorkspaceRegistryDedupeTest {
    @get:Rule val temp = TemporaryFolder()

    private val home get() = temp.root.resolve("dsh-home")
    private val workspaces get() = home.resolve("workspaces")

    private fun registry(vararg rows: Pair<String, String>): JSONObject {
        val workspaces = JSONObject()
        for ((id, path) in rows) {
            workspaces.put(id, JSONObject()
                .put("path", path)
                .put("title", id)
                .put("sessionIds", JSONArray(listOf("session-$id")))
                .put("createdAt", "2026-12-12T00:00:00Z")
                .put("updatedAt", "2026-12-13T00:00:00Z"))
        }
        return JSONObject()
            .put("unit", JSONObject().put("name", "workspace").put("version", 2))
            .put("global", JSONObject().put("initialized", true)
                .put("workspaceIds", JSONArray(rows.map { it.first })))
            .put("tables", JSONObject().put("workspaces", workspaces))
    }

    private fun heal(root: JSONObject, active: File = workspaces): Int = WorkspaceRegistryDedupe.healPaths(
        root,
        mapGuest = { path -> GuestPaths.toHost(path, home, active, temp.root.resolve("engine")) },
    )

    @Test fun guestAliasesMergeWithTheLocalDirectoryOnFirstRepair() {
        val project = workspaces.resolve("project")
        assertTrue(project.mkdirs())
        val root = registry(
            "local" to project.absolutePath,
            "guest" to "/dsh/workspaces/project",
            "moved" to "/ws/project",
        )
        val global = root.getJSONObject("global")
        global.put("defaultWorkspaceId", "moved")
        global.put("pinnedSessionIds", JSONArray(listOf("session-guest")))
        val records = root.getJSONObject("tables").getJSONObject("workspaces")
        records.getJSONObject("local").put("extra", "keep")
        records.getJSONObject("moved").put("createdAt", "2026-01-01T00:00:00Z")

        assertEquals(4, heal(root)) // two new paths and two merged entries
        assertEquals(1, records.length())
        val local = records.getJSONObject("local")
        assertEquals(project.absolutePath, local.getString("path"))
        assertEquals("local", local.getString("title"))
        assertEquals("keep", local.getString("extra"))
        assertEquals("2026-01-01T00:00:00Z", local.getString("createdAt"))
        assertEquals("""["session-local","session-guest","session-moved"]""", local.getJSONArray("sessionIds").toString())
        assertEquals("""["local"]""", global.getJSONArray("workspaceIds").toString())
        assertEquals("local", global.getString("defaultWorkspaceId"))
        assertEquals("""["session-guest"]""", global.getJSONArray("pinnedSessionIds").toString())
        val repaired = root.toString()
        assertEquals(0, heal(root))
        assertEquals(repaired, root.toString())
    }

    @Test fun existingDuplicatesStillMergeInDisplayOrder() {
        val project = workspaces.resolve("project")
        assertTrue(project.mkdirs())
        val root = registry("second" to project.absolutePath, "first" to project.absolutePath)
        val global = root.getJSONObject("global")
        global.put("workspaceIds", JSONArray(listOf("first", "second")))
        assertEquals(1, heal(root))
        assertEquals("""["first"]""", global.getJSONArray("workspaceIds").toString())
        val first = root.getJSONObject("tables").getJSONObject("workspaces").getJSONObject("first")
        assertEquals("""["session-first","session-second"]""", first.getJSONArray("sessionIds").toString())
        assertEquals(0, heal(root))
    }

    @Test fun sameBasenameDoesNotMoveAnExistingDirectoryAndUnknownPathsAreUntouched() {
        val a = workspaces.resolve("project")
        val b = temp.root.resolve("elsewhere/project")
        assertTrue(a.mkdirs())
        assertTrue(b.mkdirs())
        val root = registry(
            "local" to a.absolutePath,
            "other" to b.absolutePath,
            "missing" to temp.root.resolve("old/device/project").absolutePath,
            "unknown" to temp.root.resolve("gone/no-replacement").absolutePath,
        )
        val before = root.toString()
        assertEquals(0, heal(root))
        assertEquals(before, root.toString())
    }

    @Test fun missingLegacyDefaultMovesToExistingPublicDefaultAndMerges() {
        val active = temp.root.resolve(BackupLayout.DOWNLOAD)
        val project = active.resolve(BackupLayout.DEFAULT)
        assertTrue(project.mkdirs())
        val root = registry(
            "local" to project.canonicalPath,
            "legacy" to workspaces.resolve(BackupLayout.DEFAULT).absolutePath,
            "guest" to "/dsh/workspaces/${BackupLayout.DEFAULT}",
            "bind" to "/ws/${BackupLayout.DEFAULT}",
        )
        assertEquals(6, heal(root, active))
        val records = root.getJSONObject("tables").getJSONObject("workspaces")
        assertEquals(1, records.length())
        assertEquals(4, records.getJSONObject("local").getJSONArray("sessionIds").length())
        assertTrue(!workspaces.exists())
        assertEquals(0, heal(root, active))
    }

    @Test fun missingDownloadDefaultOnlyUsesTheNestedLegacyProjectWhenPresent() {
        val old = temp.root.resolve(BackupLayout.DOWNLOAD).resolve(BackupLayout.DEFAULT)
        val target = workspaces.resolve(BackupLayout.DEFAULT)
        val root = registry("old" to old.absolutePath)
        val record = root.getJSONObject("tables").getJSONObject("workspaces").getJSONObject("old")
        assertTrue(workspaces.resolve("default-workspace").mkdirs())
        assertEquals(0, heal(root))
        assertTrue(!target.exists())
        assertTrue(target.mkdirs())
        assertEquals(1, heal(root))
        assertEquals(target.canonicalPath, record.getString("path"))
    }

    @Test fun migratedDefaultRejectsAnEscapingSymlinkAndParentTraversal() {
        val target = workspaces.resolve(BackupLayout.DEFAULT)
        val outside = temp.newFolder("outside")
        assertTrue(target.parentFile!!.mkdirs())
        Files.createSymbolicLink(target.toPath(), outside.toPath())
        val old = temp.root.resolve(BackupLayout.DOWNLOAD).resolve(BackupLayout.DEFAULT)
        val root = registry("old" to old.absolutePath)
        assertEquals(0, heal(root))
        assertTrue(target.delete())
        assertTrue(target.mkdir())
        val ambiguous = registry("old" to "/unknown/../${BackupLayout.DOWNLOAD}/${BackupLayout.DEFAULT}")
        assertEquals(0, heal(ambiguous))
    }

    @Test fun existingDefaultAndUnrelatedNestedProjectsAreNotRetargeted() {
        val old = temp.root.resolve(BackupLayout.DOWNLOAD).resolve(BackupLayout.DEFAULT)
        assertTrue(old.mkdirs())
        assertTrue(workspaces.resolve(BackupLayout.DEFAULT).mkdirs())
        val other = temp.root.resolve("personal").resolve(BackupLayout.DEFAULT)
        val root = registry("old" to old.absolutePath, "other" to other.absolutePath)
        val before = root.toString()
        assertEquals(0, heal(root))
        assertEquals(before, root.toString())
    }
}
