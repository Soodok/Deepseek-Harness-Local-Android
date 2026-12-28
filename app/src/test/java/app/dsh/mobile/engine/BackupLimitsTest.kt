package app.dsh.mobile.engine

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

class BackupLimitsTest {
    @get:Rule val tmp = TemporaryFolder()
    private val gib = 1024L * 1024 * 1024

    @Test fun noFixedByteCeilingAndNoSignedWraparound() {
        assertEquals(52 * gib, BackupLimits.add(20 * gib, 32 * gib))
        assertThrows(IOException::class.java) { BackupLimits.add(Long.MAX_VALUE, 1) }
        assertThrows(IOException::class.java) { BackupLimits.add(0L, -1) }
    }

    @Test fun indexBudgetFollowsHeapInsteadOfEnforcingAnEntryCount() {
        BackupLimits.checkIndex(200_001, available = gib)
        val error = assertThrows(BackupSizeException::class.java) {
            BackupLimits.checkIndex(20_000, available = 17L * 1024 * 1024)
        }
        assertEquals("backup_memory", error.reason)
    }

    @Test fun archiveChecksSpaceWhileStreaming() {
        val out = ByteArrayOutputStream()
        var available = gib
        val stream = BackupLimits.ArchiveOutput(out) { available }
        stream.write(ByteArray(8 * 1024 * 1024))
        available = 1024
        assertEquals("backup_space", assertThrows(BackupSizeException::class.java) { stream.write(1) }.reason)
        assertEquals(8 * 1024 * 1024, out.size())
    }

    @Test fun smallFinalWriteMayUseTheLastBytesAboveTheReserve() {
        val out = ByteArrayOutputStream()
        val reserve = 64L * 1024 * 1024
        val stream = BackupLimits.ArchiveOutput(out) { reserve + 3 - out.size() }
        stream.write(byteArrayOf(1, 2))
        stream.write(3)
        assertEquals("backup_space", assertThrows(BackupSizeException::class.java) { stream.write(4) }.reason)
        assertArrayEquals(byteArrayOf(1, 2, 3), out.toByteArray())
    }

    @Test fun workspaceFileLargerThan256MiBRoundTripsWithoutLoadingItIntoMemory() {
        val source = tmp.newFolder()
        val target = tmp.newFolder()
        val storage = tmp.newFolder()
        fun layout(home: File) = BackupLayout(home, storage, null, home.resolve("workspaces"))
        val path = "workspaces/project/large.bin"
        val file = source.resolve(path)
        file.parentFile!!.mkdirs()
        val size = 256L * 1024 * 1024 + 1
        RandomAccessFile(file, "rw").use {
            it.write(1)
            it.seek(size - 1)
            it.write(42)
        }
        val zip = tmp.newFile()
        zip.outputStream().use { DataExport.exportTo(layout(source), it, "app", "engine") }
        ZipFile(zip).use { assertEquals(size, it.getEntry(path).size) }
        assertEquals(1, DataExport.importFrom(layout(target), zip, cacheDir = tmp.root).workspaceFiles)
        RandomAccessFile(target.resolve(path), "r").use {
            assertEquals(size, it.length())
            assertEquals(1, it.read())
            it.seek(size - 1)
            assertEquals(42, it.read())
        }
    }

    @Test fun rejectInsufficientSpaceBeforeExtractingFirstFile() {
        val home = tmp.newFolder()
        val root = home.resolve("workspaces")
        val dirs = BackupLayout(home, tmp.newFolder(), null, root)
        val zip = tmp.newFile()
        ZipOutputStream(zip.outputStream()).use { out ->
            out.putNextEntry(ZipEntry("workspaces/test"))
            out.write(42)
            out.closeEntry()
        }
        val lowSpace = object : File(tmp.root.path) { override fun getUsableSpace() = 1024L }
        val error = assertThrows(BackupSizeException::class.java) {
            DataExport.importFrom(dirs, zip, cacheDir = lowSpace)
        }
        assertEquals("backup_space", error.reason)
        assertFalse(root.exists())
    }

    @Test fun restoreChargesOnlyFilesThatWillBeWritten() {
        val home = tmp.newFolder()
        val root = home.resolve("workspaces").apply { mkdirs() }
        root.resolve("local").writeText("keep")
        val zip = tmp.newFile()
        ZipOutputStream(zip.outputStream()).use { out ->
            for (name in listOf("local", "new")) {
                out.putNextEntry(ZipEntry("workspaces/$name"))
                out.write(42)
                out.closeEntry()
            }
        }
        // The archive is already cached. Only one new file needs a filesystem block.
        val cache = object : File(tmp.root.path) {
            override fun getUsableSpace() = 64L * 1024 * 1024 + 4096
        }
        val result = DataExport.importFrom(BackupLayout(home, tmp.newFolder(), null, root), zip, cacheDir = cache)
        assertEquals(1, result.workspaceFiles)
        assertEquals(1, result.overwritten)
        assertEquals("keep", root.resolve("local").readText())
        assertArrayEquals(byteArrayOf(42), root.resolve("new").readBytes())
    }
}
