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
