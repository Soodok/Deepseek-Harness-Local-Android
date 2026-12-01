package app.dsh.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assume.assumeNoException
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.IOException
import java.nio.file.Files

class WorkspaceTextEditTest {
    @get:Rule val temp = TemporaryFolder()

    @Test
    fun savesTheOriginalAndRefusesAStaleEdit() {
        val root = temp.newFolder("work").canonicalFile
        val file = root.resolve("note.txt").apply { writeText("before\r\n") }
        val edit = checkNotNull(WorkspaceTextEdit.resolve(root, file))
        val original = edit.read()
        assertEquals("before\r\n", original)
        file.writeText("changed by another process")
        assertThrows(IOException::class.java) { edit.save(original, "my draft") }
        assertEquals("changed by another process", file.readText())
        edit.save(edit.read(), "my draft")
        assertEquals("my draft", file.readText())
        assertEquals(listOf("note.txt"), root.list()!!.toList())
    }

    @Test
    fun rejectsOutsideFilesAndBinaryContent() {
        val root = temp.newFolder("work")
        val outside = temp.newFolder("workspace").resolve("outside.txt").apply { writeText("outside") }
        assertNull(WorkspaceTextEdit.resolve(root, outside))
        val binary = root.resolve("binary.txt").apply { writeBytes(byteArrayOf(0, 1)) }
        val edit = checkNotNull(WorkspaceTextEdit.resolve(root, binary))
        assertThrows(IOException::class.java) { edit.read() }
    }

    @Test
    fun homeCanEditThroughTheAppManagedWorkspaceLinkOnly() {
        val home = temp.newFolder("home")
        val external = temp.newFolder("managed")
        val outside = temp.newFolder("unmanaged")
        val file = external.resolve("note.txt").apply { writeText("before") }
        val alias = home.resolve("workspaces")
        try {
            Files.createSymbolicLink(alias.toPath(), external.toPath())
            Files.createSymbolicLink(external.resolve("escape").toPath(), outside.toPath())
        } catch (e: IOException) {
            assumeNoException(e)
        }
        outside.resolve("note.txt").writeText("outside")

        val edit = checkNotNull(WorkspaceTextEdit.resolveHomeWorkspace(
            home, alias.resolve("note.txt"), home, external,
        ))
        edit.save(edit.read(), "after")
        assertEquals("after", file.readText())
        assertNull(WorkspaceTextEdit.resolveHomeWorkspace(
            home, alias.resolve("escape/note.txt"), home, external,
        ))
        assertNull(WorkspaceTextEdit.resolveHomeWorkspace(
            home, alias.resolve("note.txt"), home, outside,
        ))
    }
}
