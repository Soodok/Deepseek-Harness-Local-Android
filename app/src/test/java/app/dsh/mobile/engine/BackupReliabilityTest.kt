package app.dsh.mobile.engine

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.FilterOutputStream
import java.io.IOException
import java.nio.file.FileAlreadyExistsException
import java.util.zip.ZipFile

class BackupReliabilityTest {
    @get:Rule val tmp = TemporaryFolder()

    @Test fun relocatedRegistryAndTitlesUseTheSameRootAsChatCleanup() {
        val home = tmp.newFolder().canonicalFile
        val active = home.resolve("custom/json").apply { mkdirs() }
        home.resolve(ChatStorage.MARKER).writeText("""{"version":1,"path":"custom/json"}""")
        val layout = BackupLayout(home, tmp.newFolder(), null, home.resolve("workspaces"))
        val registry = """{"tables":{"workspaces":{}}}"""
        active.resolve("workspace.json").writeText(registry)
        home.resolve("storages/workspace.json").apply { parentFile!!.mkdirs(); writeText("stale") }
        val log = home.resolve("sessions/project/live/session.v4.jsonl.zstd")
        log.parentFile!!.mkdirs()
        log.writeBytes(testSessionFrame("live\n"))
        val title = """{"version":7,"record":{"identity":{"formatVersion":4,"createdAt":1,"cwd":"/tmp"},
            "rows":{"title":{"ver":1,"seq":0,"val":"visible"}}}}"""
        assertTrue(SessionListCache.put(home, "live", title))
        assertTrue(active.resolve("session_projcache/sessions/live.json").isFile)
        val archive = tmp.newFile()
        archive.outputStream().use { DataExport.exportTo(layout, it, "test", "test") }
        ZipFile(archive).use { zip ->
            assertEquals(registry, zip.getInputStream(zip.getEntry(BackupLayout.REGISTRY)).reader().readText())
            assertNotNull(zip.getEntry("storages/session_projcache/sessions/live.json"))
        }
        assertEquals("stale", home.resolve("storages/workspace.json").readText())
        home.resolve(ChatStorage.MARKER).writeText("""{"version":1,"path":"storages"}""")
        assertThrows(IOException::class.java) { layout.registry }
    }

    @Test fun legacyDeletedChatsAreNotRestoredFromOlderArchives() {
        val home = tmp.newFolder().canonicalFile
        val layout = BackupLayout(home, tmp.newFolder(), null, home.resolve("workspaces"))
        val archive = tmp.newFile()
        val deleted = "sessions/.trash-old/gone/session.v4.jsonl.zstd"
        java.util.zip.ZipOutputStream(archive.outputStream()).use {
            it.putNextEntry(java.util.zip.ZipEntry(deleted))
            it.write(testSessionFrame("deleted\n"))
            it.closeEntry()
        }
        assertEquals(0, DataExport.importFrom(layout, archive).sessionFiles)
        assertFalse(home.resolve(deleted).exists())
    }

    @Test fun skipOnlyTopLevelSessionTrashIncludingItsListCache() {
        val home = tmp.newFolder().canonicalFile
        val layout = BackupLayout(home, tmp.newFolder(), null, home.resolve("workspaces"))
        val deleted = "sessions/.trash-20261220-all/gone/session.v4.jsonl.zstd"
        val kept = "sessions/project/live/session.v4.jsonl.zstd"
        val note = "workspaces/project/.trash-personal/notes.txt"
        fun put(path: String, data: ByteArray) {
            home.resolve(path).apply { parentFile!!.mkdirs(); writeBytes(data) }
        }
        put(deleted, testSessionFrame("deleted\n"))
        put(kept, testSessionFrame("live\n"))
        put(note, "note".toByteArray())
        assertTrue(SessionListCache.put(home, "gone", """{"version":7,"record":{
            "identity":{"formatVersion":4,"createdAt":1,"cwd":"/tmp"},
            "rows":{"title":{"ver":1,"seq":0,"val":"deleted"}}}}"""))
        val archive = tmp.newFile()
        val result = archive.outputStream().use { DataExport.exportTo(layout, it, "test", "test") }
        assertEquals(1, result.sessionFiles)
        assertEquals(0, result.titleFiles)
        ZipFile(archive).use { zip ->
            assertFalse(zip.entries().asSequence().any { it.name.startsWith("sessions/.trash-") })
            assertNull(zip.getEntry("storages/session_projcache/sessions/gone.json"))
            assertNotNull(zip.getEntry(kept))
            assertNotNull(zip.getEntry(note))
        }
        assertTrue(home.resolve(deleted).isFile)
    }

    @Test fun failureReportedByCloseDoesNotBlockRetry() {
        val dest = File(tmp.root, "new")
        val error = assertThrows(IOException::class.java) {
            DataExport.writeNewFile(dest, create = { file ->
                object : FilterOutputStream(file.outputStream()) {
                    override fun close() {
                        super.close()
                        throw IOException("close failed")
                    }
                }
            }) { it.write(5) }
        }
        assertEquals("close failed", error.message)
        assertFalse(dest.exists())
        DataExport.writeNewFile(dest) { it.write(6) }
        assertArrayEquals(byteArrayOf(6), dest.readBytes())
    }

    @Test fun writeFailureRemovesOnlyOurFileAndNeverAnExistingDestination() {
        val dest = File(tmp.root, "new")
        assertThrows(IOException::class.java) {
            DataExport.writeNewFile(dest) { it.write(1); throw IOException("write failed") }
        }
        assertFalse(dest.exists())
        dest.writeText("local")
        assertThrows(FileAlreadyExistsException::class.java) {
            DataExport.writeNewFile(dest) { fail("must not overwrite existing data") }
        }
        assertEquals("local", dest.readText())
    }
}
