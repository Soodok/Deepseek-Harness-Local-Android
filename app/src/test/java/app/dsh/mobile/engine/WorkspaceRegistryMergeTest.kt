package app.dsh.mobile.engine

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class WorkspaceRegistryMergeTest {
    private fun registry(vararg entries: Pair<String, List<String>>): JSONObject {
        val rows = JSONObject()
        for ((id, sessions) in entries) {
            rows.put(id, JSONObject()
                .put("title", id).put("path", "/$id")
                .put("sessionIds", JSONArray(sessions))
                .put("createdAt", "2026-12-16T00:00:00.000Z")
                .put("updatedAt", "2026-12-17T00:00:00.000Z"))
        }
        return JSONObject()
            .put("unit", JSONObject().put("name", "workspace").put("version", 2))
            .put("global", JSONObject().put("initialized", true)
                .put("workspaceIds", JSONArray(entries.map { it.first })))
            .put("tables", JSONObject().put("workspaces", rows))
    }

    private val JSONObject.global get() = getJSONObject("global")
    private val JSONObject.rows get() = getJSONObject("tables").getJSONObject("workspaces")
    private fun JSONObject.ids(field: String) = getJSONArray(field).let { a -> List(a.length(), a::getString) }
    private fun JSONObject.sessions(id: String) = rows.getJSONObject(id).ids("sessionIds")

    @Test fun missingRegistryGetsCompleteUnitAndGlobalState() {
        val backup = registry("project" to listOf("a", "b"))
        backup.global.put("defaultWorkspaceId", "project")
        val result = WorkspaceRegistryMerge.merge(null, backup.toString())
        assertEquals("workspace", result.getJSONObject("unit").getString("name"))
        assertEquals(2, result.getJSONObject("unit").getInt("version"))
        assertTrue(result.global.getBoolean("initialized"))
        assertEquals("project", result.global.getString("defaultWorkspaceId"))
        assertEquals(listOf("a", "b"), result.sessions("project"))
        assertTrue(result.global.ids("archivedSessionIds").isEmpty())
        assertTrue(result.global.ids("pinnedSessionIds").isEmpty())
    }

    @Test fun uninitializedSnapshotUsesDshDefaultsAndKeepsAnyExistingRows() {
        val local = registry("preexisting" to listOf("current")).put("global", JSONObject.NULL)
        val backup = registry("other" to listOf("a", "b"))
        backup.global.put("archivedSessionIds", JSONArray(listOf("a")))
            .put("pinnedSessionIds", JSONArray(listOf("b")))
        val result = WorkspaceRegistryMerge.merge(local.toString(), backup.toString())
        assertTrue(result.global.getBoolean("initialized"))
        assertEquals(listOf("preexisting", "other"), result.global.ids("workspaceIds"))
        assertEquals(listOf("current"), result.sessions("preexisting"))
        assertEquals(listOf("a"), result.global.ids("archivedSessionIds"))
        assertEquals(listOf("b"), result.global.ids("pinnedSessionIds"))
    }

    @Test fun oldAndroidPartialRegistryIsRepairedWithoutDiscardingLocalHistory() {
        val local = registry("project" to listOf("current"))
        local.remove("unit")
        local.global.remove("initialized")
        val backup = registry("project" to listOf("previous"))
        val result = WorkspaceRegistryMerge.merge(local.toString(), backup.toString())
        assertTrue(result.global.getBoolean("initialized"))
        assertEquals("workspace", result.getJSONObject("unit").getString("name"))
        assertEquals(listOf("current", "previous"), result.sessions("project"))
    }

    @Test fun localOwnershipAndOrderingWinOverConflictingOrRepeatedSessions() {
        val local = registry("project" to listOf("current"), "other" to listOf("moved"))
        local.rows.getJSONObject("project").put("title", "Local title")
        val backup = registry("project" to listOf("a", "b", "current", "moved"), "more" to listOf("a", "c"))
        backup.rows.getJSONObject("project").put("path", "/older")
        val result = WorkspaceRegistryMerge.merge(local.toString(), backup.toString())
        val repeated = WorkspaceRegistryMerge.merge(result.toString(), backup.toString())
        for (r in listOf(result, repeated)) {
            assertEquals(listOf("project", "other", "more"), r.global.ids("workspaceIds"))
            assertEquals("Local title", r.rows.getJSONObject("project").getString("title"))
            assertEquals("/project", r.rows.getJSONObject("project").getString("path"))
            assertEquals(listOf("current", "a", "b"), r.sessions("project"))
            assertEquals(listOf("moved"), r.sessions("other"))
            assertEquals(listOf("c"), r.sessions("more"))
        }
    }

    @Test fun archiveAndPinAreImportedWithoutOverridingAnOppositeLocalFlag() {
        val local = registry("local" to listOf("p", "q"))
        local.global.put("pinnedSessionIds", JSONArray(listOf("p")))
            .put("archivedSessionIds", JSONArray(listOf("q")))
        val backup = registry("old" to listOf("a", "b", "c"))
        backup.global.put("pinnedSessionIds", JSONArray(listOf("a", "q", "c")))
            .put("archivedSessionIds", JSONArray(listOf("b", "p")))
        val result = WorkspaceRegistryMerge.merge(local.toString(), backup.toString())
        val repeated = WorkspaceRegistryMerge.merge(result.toString(), backup.toString())
        assertEquals(listOf("p", "a", "c"), repeated.global.ids("pinnedSessionIds"))
        assertEquals(listOf("q", "b"), repeated.global.ids("archivedSessionIds"))
        assertEquals(listOf("a", "b", "c"), repeated.sessions("old"))
    }

    @Test fun samePathDifferentIdsAreMergedBeforeAnyStartupRepair() {
        val local = registry("project" to listOf("current"))
        val backup = registry("other" to listOf("old"))
        backup.rows.getJSONObject("other").put("path", "/project")
        val result = WorkspaceRegistryMerge.merge(local.toString(), backup.toString())
        assertEquals(listOf("project"), result.global.ids("workspaceIds"))
        assertFalse(result.rows.has("other"))
        assertEquals(listOf("current", "old"), result.sessions("project"))
    }

    @Test fun interruptedBackupCannotRemoveLocalWorkspaceOfTheSameId() {
        val local = registry("project" to listOf("current"))
        val backup = registry("project" to listOf("deleted"))
        backup.global.put("workspaceIds", JSONArray())
            .put("pendingMutation", JSONObject().put("operation", "delete").put("workspaceId", "project"))
        val result = WorkspaceRegistryMerge.merge(local.toString(), backup.toString())
        assertEquals(listOf("current"), result.sessions("project"))
        assertFalse(result.global.has("pendingMutation"))
    }

    @Test fun malformedOrIncompatibleInputIsRejectedInsteadOfReplacingTheRegistry() {
        val good = registry("project" to listOf("current")).toString()
        val foreign = registry().also { it.getJSONObject("unit").put("name", "other") }
        val future = registry().also { it.getJSONObject("unit").put("version", 3) }
        val broken = registry("old" to listOf("a")).also { it.rows.getJSONObject("old").remove("path") }
        val dangling = registry().also { it.global.put("workspaceIds", JSONArray(listOf("missing"))) }
        for (invalid in listOf(foreign.toString(), future.toString(), broken.toString(), dangling.toString(), "{")) {
            assertThrows(Exception::class.java) { WorkspaceRegistryMerge.merge(good, invalid) }
            assertThrows(Exception::class.java) { WorkspaceRegistryMerge.merge(invalid, good) }
        }
    }
}
