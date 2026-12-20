package app.dsh.mobile.engine

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

class BackupLayoutTest {
    @get:Rule val tmp = TemporaryFolder()

    private val storage get() = tmp.root.resolve("storage")
    private val appExternal get() = tmp.root.resolve("appExternal")
    private val downloads get() = storage.resolve("Download/DSH MOBILE")
    private val default get() = downloads.resolve(BackupLayout.DEFAULT)
    private val home get() = tmp.root.resolve("home").apply { mkdirs() }
    private val legacy get() = home.resolve("workspaces")

    private fun layout(active: File = legacy) = BackupLayout(home, storage, appExternal, active,
        validateRegistry = ::validateRegistryFixture)
    private fun File.put(text: String) = apply { parentFile.mkdirs(); writeText(text) }
    private fun link(path: File, to: File) {
        path.parentFile.mkdirs()
        Files.createSymbolicLink(path.toPath(), to.toPath())
    }

    private fun archive(vararg data: Pair<String, String>): File = tmp.newFile().also { file ->
        ZipOutputStream(file.outputStream()).use { z ->
            for ((entry, content) in data) {
                z.putNextEntry(ZipEntry(entry))
                z.write(content.toByteArray())
                z.closeEntry()
            }
        }
    }

    private fun export(dirs: BackupLayout): File = tmp.newFile().also { file ->
        file.outputStream().use { DataExport.exportTo(dirs, it, "test", "test") }
    }

    @Test fun registryReplacedAfterScanIsExportedAsACompleteFile() {
        val dirs = layout()
        val initial = """{"global":{"workspaceIds":[]},"tables":{"workspaces":{}}}"""
        val updated = """{"global":{"workspaceIds":[],"initialized":true},"tables":{"workspaces":{}}}"""
        val file = dirs.registry.put(initial)
        val zip = tmp.newFile()
        zip.outputStream().use {
            DataExport.exportTo(dirs, it, "test", "test", onProgress = { done, _ ->
                if (done == 0) {
                    val next = file.resolveSibling("new.json").put(updated)
                    Files.move(next.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE,
                        StandardCopyOption.REPLACE_EXISTING)
                }
            })
        }
        ZipFile(zip).use { z ->
            val stored = z.getInputStream(z.getEntry(BackupLayout.REGISTRY)).bufferedReader().use { it.readText() }
            assertEquals(updated, stored)
        }
        assertTrue(file.delete())
        assertTrue(DataExport.importFrom(dirs, zip).registryChanged)
    }

    @Test fun externalRootsRoundTripWithoutOverwritingLocalFiles() {
        val docs = storage.resolve("Documents/dshdata/sessions").apply { mkdirs() }
        val ws = appExternal.resolve("dshdata/workspaces").apply { mkdirs() }
        link(home.resolve("sessions"), docs)
        link(legacy, ws)
        val body = testSessionFrame("body")
        val a = docs.resolve("project/a/session.v4.jsonl.zstd").apply {
            parentFile.mkdirs()
            writeBytes(body)
        }
        val b = ws.resolve("p/note.md").put("project")
        val zip = export(layout())
        assertTrue(a.delete() && b.delete())
        val result = DataExport.importFrom(layout(), zip)
        assertEquals(1, result.sessionFiles)
        assertEquals(1, result.workspaceFiles)
        assertTrue(result.skipped.isEmpty())
        assertArrayEquals(body, a.readBytes())
        assertEquals("project", b.readText())
        b.writeText("local")
        assertEquals(2, DataExport.importFrom(layout(), zip).overwritten)
        assertEquals("local", b.readText())
    }

    @Test fun publicDefaultIncludesOnlyProjectAndRestoresToActiveDirectory() {
        downloads.resolve("unrelated.pdf").put("private")
        downloads.resolve("deepseek-harness/other.txt").put("other")
        default.resolve("node_modules/pkg/index.js").put("rebuild")
        val doc = default.resolve("notes/abc.md").put("hello")
        link(default.resolve("link"), downloads.resolve("unrelated.pdf"))
        val zip = export(layout(downloads))
        ZipFile(zip).use { z ->
            val names = z.entries().asSequence().filterNot { it.isDirectory }.map { it.name }.toList()
            assertEquals(listOf("manifest.json", "workspaces/${BackupLayout.DEFAULT}/notes/abc.md"), names)
            val m = JSONObject(z.getInputStream(z.getEntry("manifest.json")).bufferedReader().use { it.readText() })
            assertEquals(1, m.getJSONObject("counts").getInt("workspaces"))
        }
        assertTrue(doc.delete())
        assertEquals(1, DataExport.importFrom(layout(downloads), zip).workspaceFiles)
        assertEquals("hello", doc.readText())
        assertFalse(legacy.exists())
        // No shared storage access on another device: retain the same relative path.
        DataExport.importFrom(layout(), zip)
        assertEquals("hello", legacy.resolve("${BackupLayout.DEFAULT}/notes/abc.md").readText())
    }

    @Test fun legacyArchiveStaysTogetherAndCannotWriteArbitraryDownloads() {
        val zip = archive(
            "workspaces/${BackupLayout.DEFAULT}/old" to "project",
            "workspaces/other/doc" to "second",
            "workspaces/unrelated.pdf" to "never a public download",
        )
        val result = DataExport.importFrom(layout(downloads), zip)
        assertEquals(3, result.workspaceFiles)
        assertEquals("project", legacy.resolve("${BackupLayout.DEFAULT}/old").readText())
        assertFalse(downloads.exists())
    }

    @Test fun rejectsUntrustedBrokenAndCrossedRootLinks() {
        val root = home.resolve("sessions")
        for (target in listOf(tmp.newFolder(), storage.resolve("Documents/dshdata/workspaces").apply { mkdirs() },
                appExternal.resolve("dshdata/sessions"))) {
            link(root, target)
            assertThrows(IOException::class.java) { layout() }
            Files.delete(root.toPath())
        }
        link(home.resolve("storages"), tmp.newFolder())
        assertThrows(IOException::class.java) { layout().registry }
    }

    @Test fun doesNotFollowNestedLinksOrTraverseOutOfApprovedTree() {
        val outside = tmp.newFolder()
        link(legacy.resolve("alias"), outside)
        link(legacy.resolve("leaf"), outside.resolve("not-yet-created"))
        val zip = archive(
            "workspaces/alias/a" to "x", "workspaces/leaf" to "x",
            "sessions/../profiles/key" to "x", "workspaces/..\\sessions/bad" to "x",
            "profiles/key" to "x", "/sessions/root" to "x", "sessions/C:/x" to "x",
            "sessions/good" to "expected",
        )
        val result = DataExport.importFrom(layout(), zip)
        assertEquals(7, result.skipped.size)
        assertTrue(outside.list()!!.isEmpty())
        assertFalse(home.resolve("profiles/key").exists())
        assertEquals("expected", home.resolve("sessions/good").readText())
    }

    @Test fun invalidRegistryFailsBeforeWritingAndKeepsOriginal() {
        val before = layout().registry.put("invalid-local")
        val zip = archive("sessions/new" to "body", BackupLayout.REGISTRY to "{}")
        assertThrows(Exception::class.java) { DataExport.importFrom(layout(), zip) }
        assertFalse(home.resolve("sessions/new").exists())
        assertEquals("invalid-local", before.readText())
    }

    private fun rejectDuplicateRegistryKey(duplicateInBackup: Boolean) {
        val valid = """{"global":{"workspaceIds":[]},"tables":{"workspaces":{}}}"""
        val duplicate = """{"global":{"workspaceIds":["lost"]},${valid.drop(1)}"""
        val original = if (duplicateInBackup) valid else duplicate
        val dirs = layout()
        val before = dirs.registry.put(original)
        val zip = archive("sessions/new" to "body",
            BackupLayout.REGISTRY to if (duplicateInBackup) duplicate else valid)
        val error = assertThrows(DataExport.ImportException::class.java) { DataExport.importFrom(dirs, zip) }
        assertEquals("invalid workspace registry JSON", error.message)
        assertFalse(home.resolve("sessions/new").exists())
        assertEquals(original, before.readText())
    }

    @Test fun duplicateBackupRegistryKeyCannotDiscardHistory() = rejectDuplicateRegistryKey(true)
    @Test fun duplicateLocalRegistryKeyCannotDiscardHistory() = rejectDuplicateRegistryKey(false)

    @Test fun registryOnlyRestoreRepairsMissingUnitAndSignalsRestartOnce() {
        val json = """{"global":{"workspaceIds":[]},"tables":{"workspaces":{}}}"""
        val zip = archive(BackupLayout.REGISTRY to json)
        assertTrue(DataExport.importFrom(layout(), zip).registryChanged)
        assertEquals("workspace", JSONObject(layout().registry.readText()).getJSONObject("unit").getString("name"))
        assertFalse(DataExport.importFrom(layout(), zip).registryChanged)
    }

    @Test fun pathRecheckedAfterPreflight() {
        val zip = archive("workspaces/p/file" to "body")
        val outside = tmp.newFolder()
        val dirs = layout()
        assertThrows(IOException::class.java) {
            DataExport.importFrom(dirs, zip) { _, _ -> link(legacy.resolve("p"), outside) }
        }
        assertFalse(outside.resolve("file").exists())
    }
}
