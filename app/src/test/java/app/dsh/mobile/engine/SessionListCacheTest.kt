package app.dsh.mobile.engine

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

class SessionListCacheTest {
    @get:Rule val tmp = TemporaryFolder()
    private val home get() = tmp.root.canonicalFile
    private fun cache(id: String) = "storages/session_projcache/sessions/$id.json"
    private fun log(id: String) = "sessions/--dir--/$id/session.v4.jsonl.zstd"
    private fun file(name: String, text: String) =
        home.resolve(name).apply { parentFile.mkdirs(); writeText(text) }

    private val checkpoint = """{"version":7,"record":{
        "identity":{"formatVersion":4,"createdAt":1797678802822,"cwd":"/dir",
                    "isSeeded":false,"inheritedEventCount":0,"extra":"private"},
        "rows":{"sessionListMetadata":{"ver":1,"seq":3,"val":{
                    "blank":false,"lastPromptAt":1797678802875,"extra":"private"}},
                "title":{"ver":1,"seq":3,"val":"复测标题甲","extra":"private"},
                "permissions":{"ver":1,"seq":3,"val":"private"}}
        }}"""

    private fun archive(vararg entries: Pair<String, String>): ZipFile {
        val out = tmp.newFile()
        ZipOutputStream(out.outputStream()).use { zip ->
            for ((name, body) in entries) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(body.toByteArray())
                zip.closeEntry()
            }
        }
        return ZipFile(out)
    }

    private fun assertFiltered(text: String) {
        assertFalse(text.contains("private"))
        val record = JSONObject(text).getJSONObject("record")
        assertEquals(1797678802822L, record.getJSONObject("identity").getLong("createdAt"))
        val rows = record.getJSONObject("rows")
        assertEquals(2, rows.length())
        assertEquals("复测标题甲", rows.getJSONObject("title").getString("val"))
        val metadata = rows.getJSONObject("sessionListMetadata").getJSONObject("val")
        assertFalse(metadata.getBoolean("blank"))
        assertEquals(1797678802875L, metadata.getLong("lastPromptAt"))
    }

    @Test fun exportsOnlyCurrentMatchingCheckpointsAndRemovesUnrelatedState() {
        val logs = listOf("test_19", "stale", "broken", "link").associate {
            log(it) to file(log(it), "log")
        }
        file(cache("test_19"), checkpoint)
        file(cache("not-in-archive"), checkpoint)
        assertTrue(file(cache("stale"), checkpoint).setLastModified(1000))
        file(cache("broken"), "{")
        Files.createSymbolicLink(home.resolve(cache("link")).toPath(), home.resolve(cache("test_19")).toPath())
        val snapshot = SessionListCache.export(home, logs.asSequence().map { it.toPair() })
        assertEquals(setOf(cache("test_19")), snapshot.keys)
        assertFiltered(snapshot.getValue(cache("test_19")).toString(Charsets.UTF_8))
    }

    @Test fun repeatImportRepairsMissingCacheOnlyWhenLocalLogStillMatches() {
        val logs = listOf("same", "changed", "local").associate {
            log(it) to file(log(it), if (it == "changed") "new" else "old")
        }
        val existing = file(cache("local"), "local title")
        val entries = logs.keys.map { it to "old" } +
            listOf("same", "changed", "local", "orphan").map { cache(it) to checkpoint }
        archive(*entries.toTypedArray()).use { zip ->
            assertEquals(1, SessionListCache.restore(home, zip, logs, emptySet()))
            assertEquals(0, SessionListCache.restore(home, zip, logs, emptySet()))
        }
        assertFiltered(home.resolve(cache("same")).readText())
        assertEquals("local title", existing.readText())
        assertFalse(home.resolve(cache("orphan")).exists())
        assertFalse(home.resolve(cache("changed")).exists())
    }

    @Test fun missingAndIncompatibleCheckpointsRebuildFromSafeInstalledLogsOnly() {
        val logs = listOf("old", "incompatible", "ready").associate { log(it) to file(log(it), "log") }
        val link = home.resolve(log("link"))
        link.parentFile.mkdirs()
        Files.createSymbolicLink(link.toPath(), logs.getValue(log("old")).toPath())
        val all = logs + (log("link") to link)
        archive(cache("incompatible") to checkpoint.replace("\"version\":7", "\"version\":99"),
            cache("ready") to checkpoint).use { zip ->
            val count = SessionListCache.restore(home, zip, all, all.keys) { missing ->
                assertEquals(listOf("old", "incompatible"), missing.map { it.parentFile.name })
                missing.count { SessionListCache.put(home, it.parentFile.name, checkpoint) }
            }
            assertEquals(3, count)
        }
        for (id in listOf("old", "incompatible", "ready")) assertFiltered(home.resolve(cache(id)).readText())
        assertFalse(home.resolve(cache("link")).exists())
    }

    @Test fun refusesUnsafeCacheKeysAndRedirectedParents() {
        assertTrue(SessionListCache.isEntry(cache("test-19")))
        for (id in listOf("..", "../key", "dir/key", "bad\\key", "a.json.bak")) {
            assertFalse(SessionListCache.isEntry(cache(id)))
            assertFalse(SessionListCache.put(home, id, checkpoint))
        }
        val other = tmp.newFolder()
        Files.createSymbolicLink(home.resolve("storages").toPath(), other.toPath())
        assertFalse(SessionListCache.put(home, "test", checkpoint))
        assertTrue(other.list()!!.isEmpty())
    }
}
