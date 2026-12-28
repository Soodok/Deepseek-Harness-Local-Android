package app.dsh.mobile.engine

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.nio.file.Files

class ChatWiperTest {
    @get:Rule val temp = TemporaryFolder()
    private val home get() = temp.root.canonicalFile
    private val stale get() = home.resolve("storages/workspace.json")
    private fun File.save(content: String) = apply {
        parentFile!!.mkdirs()
        writeText(content)
    }

    private fun log(id: String, project: String = "--one--") =
        home.resolve("sessions/$project/${ChatStorage.segment(id)}/session.v4.jsonl.zstd").save(id)

    private fun ids(root: JSONObject, key: String): List<String> {
        val array = root.getJSONArray(key)
        return List(array.length()) { array.getString(it) }
    }

    private fun registry(vararg ids: String): String {
        val list = JSONArray(ids.toList())
        return """{"unit":{"name":"workspace","version":2},
            "global":{"workspaceIds":["w"],"initialized":true,"pinnedSessionIds":$list,"archivedSessionIds":$list},
            "tables":{"workspaces":{"w":{"title":"One","path":"/one","createdAt":"c","updatedAt":"u","sessionIds":$list}}}}"""
    }

    @Test fun partialFailureKeepsAllReferencesAndOnlyExplicitlySelectedGhostsAreRemoved() {
        home.resolve(ChatStorage.MARKER).save("""{"version":1,"path":"custom/json"}""")
        val id = "中文:/路径"
        val original = registry(id, "blocked", "gone", "unselected")
        val active = home.resolve("custom/json/workspace.json").save(original)
        stale.save(registry("stale"))
        home.resolve("custom/json/session_projcache/sessions/blocked.json").save("""{"title":"Active"}""")
        home.resolve("storages/session_projcache/sessions/blocked.json").save("""{"title":"Stale"}""")
        val moved = log(id)
        val blocked = log("blocked")
        val snapshot = ChatWiper.list(home)
        assertEquals(2, snapshot.ghosts)
        assertEquals(4, snapshot.items.size)
        assertEquals("Active", snapshot.items.single { it.sessionId == "blocked" }.title)
        assertEquals(moved, snapshot.items.single { it.sessionId == id }.file)
        assertEquals(2, ChatWiper.wipe(home, setOf(id, "blocked", "gone", "unknown"), "delete") { src, dest ->
            if (src.name == "blocked") throw IOException("injected move failure")
            SessionTrash.move(src, dest)
        })
        assertFalse(moved.exists())
        assertEquals(id, SessionTrash.root(home).walkTopDown().single { it.isFile }.readText())
        assertEquals("blocked", blocked.readText())
        assertEquals(registry("stale"), stale.readText())
        assertEquals(original, active.parentFile!!.listFiles()!!.single { it.name.startsWith("workspace.json.before-wipe-") }.readText())
        val root = JSONObject(active.readText())
        val row = root.getJSONObject("tables").getJSONObject("workspaces").getJSONObject("w")
        val remaining = listOf("blocked", "unselected")
        assertEquals(remaining, ids(row, "sessionIds"))
        for (key in listOf("archivedSessionIds", "pinnedSessionIds")) {
            assertEquals(remaining, ids(root.getJSONObject("global"), key))
        }
        assertEquals(remaining.toSet(), ChatWiper.list(home).items.map { it.sessionId }.toSet())
    }

    @Test fun failedRegistryCommitReturnsFilesAndKeepsTheOriginalIndex() {
        val original = registry("active")
        stale.save(original)
        val active = log("active")
        assertThrows(IOException::class.java) {
            ChatWiper.wipe(home, setOf("active"), "delete", write = { _, _ ->
                assertFalse(active.exists())
                throw IOException("injected commit failure")
            })
        }
        assertEquals(original, stale.readText())
        assertEquals("active", active.readText())
    }

    @Test fun ambiguousOrUnmovedFilesDoNotCountAsDeleted() {
        val original = registry("same", "other")
        stale.save(original)
        val a = log("same")
        val b = log("same", "--two--")
        val c = log("other")
        assertEquals(0, ChatWiper.wipe(home, setOf("same", "other"), "delete") { _, _ -> true })
        assertEquals(original, stale.readText())
        assertTrue(listOf(a, b, c).all { it.isFile })
    }

    @Test fun brokenStorageOrOfflineSessionsNeverFallBackToRegistryOnlyRemoval() {
        val original = registry("active")
        stale.save(original)
        val marker = home.resolve(ChatStorage.MARKER).save("invalid")
        assertThrows(IOException::class.java) { ChatWiper.wipe(home, setOf("active"), "delete") }
        assertTrue(marker.delete())
        Files.createSymbolicLink(home.resolve("sessions").toPath(), home.resolve("offline").toPath())
        assertThrows(IOException::class.java) { ChatWiper.wipe(home, setOf("active"), "delete") }
        assertEquals(original, stale.readText())
    }

    @Test fun unmarkedHomeUsesTheDefaultRegistryAndCountsEachSessionOnce() {
        stale.save(registry("keep", "active"))
        val active = log("active")
        val keep = log("keep")
        assertEquals(1, ChatWiper.wipe(home, setOf("active"), "delete"))
        assertFalse(active.exists())
        assertTrue(keep.exists())
        assertEquals(listOf("keep"), ChatWiper.list(home).items.map { it.sessionId })
    }

    @Test fun storageMarkerChangingMidWipeRestoresTheOriginalLog() {
        val original = registry("active")
        stale.save(original)
        val other = home.resolve("custom/workspace.json").save(registry("other"))
        val before = log("active")
        assertThrows(IOException::class.java) {
            ChatWiper.wipe(home, setOf("active"), "delete") { source, dest ->
                home.resolve(ChatStorage.MARKER).save("""{"version":1,"path":"custom"}""")
                SessionTrash.move(source, dest)
            }
        }
        assertEquals(original, stale.readText())
        assertEquals(registry("other"), other.readText())
        assertEquals("active", before.readText())
    }

    @Test fun changedRegistryIsNeverOverwrittenAndSessionReturnsToItsFolder() {
        stale.save(registry("active"))
        val before = log("active")
        val changed = registry("active", "new")
        assertThrows(IOException::class.java) {
            ChatWiper.wipe(home, setOf("active"), "clear-all") { source, dest ->
                stale.writeText(changed)
                SessionTrash.move(source, dest)
            }
        }
        assertEquals(changed, stale.readText())
        assertEquals("active", before.readText())
    }

    @Test fun invalidRegistryIsRejectedBeforeAnyLogMoves() {
        val before = log("active")
        stale.save(registry("active"))
        assertThrows(IllegalArgumentException::class.java) {
            ChatWiper.wipe(home, setOf("active"), "delete", validate = { throw IllegalArgumentException() })
        }
        stale.save(registry("active").replace("sessionIds", "invalid"))
        assertThrows(IOException::class.java) {
            ChatWiper.wipe(home, setOf("active"), "delete")
        }
        assertEquals("active", before.readText())
        assertFalse(SessionTrash.root(home).exists())
    }

    @Test fun interruptedLegacyMigrationFillsMissingFilesBeforeRemovingTheSource() {
        val old = home.resolve("sessions/.trash-old")
        val dest = SessionTrash.root(home).resolve(old.name)
        old.resolve("a/log").save("one")
        old.resolve("b/log").save("two")
        dest.resolve("a/log").save("one")
        assertEquals(1, SessionTrash.migrateLegacy(home))
        assertFalse(old.exists())
        assertEquals("one", dest.resolve("a/log").readText())
        assertEquals("two", dest.resolve("b/log").readText())
        assertEquals(0, SessionTrash.migrateLegacy(home))
    }

    @Test fun equalSizeDifferentContentsPreserveBothSnapshots() {
        val old = home.resolve("sessions/.trash-conflict")
        val dest = SessionTrash.root(home).resolve(old.name)
        old.resolve("a/log").save("abc")
        dest.resolve("a/log").save("xyz")
        assertEquals(1, SessionTrash.migrateLegacy(home))
        assertEquals("xyz", dest.resolve("a/log").readText())
        assertEquals(setOf("abc", "xyz"), SessionTrash.root(home).walkTopDown().filter { it.isFile }
            .map { it.readText() }.toSet())
        assertFalse(old.exists())
    }
}
