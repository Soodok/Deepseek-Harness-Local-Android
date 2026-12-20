package app.dsh.mobile.engine

import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.nio.file.Files

class SelectedAttachmentsTest {
    @get:Rule val tmp = TemporaryFolder()
    private val home get() = tmp.root.canonicalFile
    private val a = "af".repeat(32)
    private val b = "09".repeat(32)

    private fun node(): File {
        val runtime = System.getenv("PATH").orEmpty().split(File.pathSeparator)
            .map { File(it, "node") }.firstOrNull { it.canExecute() }
        assumeTrue("requires a host Node runtime", runtime != null)
        return requireNotNull(runtime).canonicalFile
    }

    @Test fun emptyInputNeedsNoDecoderButRealLogsMustNotSilentlyLoseReferences() {
        assertTrue(SelectedAttachments.collect(emptyList(), null, null).isEmpty())
        val log = home.resolve("session.v4.jsonl").apply { writeText("{}\n") }
        assertThrows(IOException::class.java) { SelectedAttachments.collect(listOf(log), null, home) }
    }

    @Test fun readsSplitReferencesAndOnlySelectedLogs() {
        val runtime = node()
        val first = home.resolve("selected one.jsonl").apply {
            writeText("{\"text\":\"" + "x".repeat(65519) + "sha256:${a.uppercase()}\"}\n")
        }
        val second = home.resolve("项目.jsonl").apply {
            writeText("""{"path":"attachments\/v1\/files\/09\/$b\/report.pdf","id":"sha256:$a"}""" + "\n")
        }
        home.resolve("other.jsonl").writeText("""{"id":"sha256:${"c".repeat(64)}"}""" + "\n")
        assertEquals(setOf(a, b), SelectedAttachments.collect(listOf(first, second), runtime, home))
        val link = home.resolve("link.jsonl")
        Files.createSymbolicLink(link.toPath(), first.toPath())
        assertThrows(IOException::class.java) { SelectedAttachments.collect(listOf(link), runtime, home) }
        second.writeText("{\"id\":\"sha256:")
        assertThrows(IOException::class.java) { SelectedAttachments.collect(listOf(first, second), runtime, home) }
        assertTrue(home.list()!!.none { it.startsWith("dsh-refs-") })
    }

    @Test fun readsMultipleZstdFramesAndRejectsPartialData() {
        val runtime = node()
        val version = ProcessBuilder(runtime.path, "-p", "process.versions.node").start()
            .inputStream.bufferedReader().use { it.readLine() }.split('.').map { it.toInt() }
        assumeTrue("requires multi-frame support", version[0] > 24 || version[0] == 24 && version[1] >= 24)
        val log = home.resolve("session.v4.jsonl.zstd")
        log.outputStream().use { out ->
            for (line in listOf("{\"attachmentId\":\"sha256:$a\"}\n", "{\"path\":\"attachments/v1/objects/09/$b\"}\n")) {
                val bytes = line.toByteArray()
                val block = bytes.size * 8 + 1
                out.write(byteArrayOf(0x28, 0xb5.toByte(), 0x2f, 0xfd.toByte(), 0x20, bytes.size.toByte(),
                    block.toByte(), (block shr 8).toByte(), 0))
                out.write(bytes)
            }
        }
        assertEquals(setOf(a, b), SelectedAttachments.collect(listOf(log), runtime, home))
        log.writeBytes(log.readBytes().dropLast(1).toByteArray())
        assertThrows(IOException::class.java) { SelectedAttachments.collect(listOf(log), runtime, home) }
        assertTrue(home.list()!!.none { it.startsWith("dsh-refs-") })
    }
}
