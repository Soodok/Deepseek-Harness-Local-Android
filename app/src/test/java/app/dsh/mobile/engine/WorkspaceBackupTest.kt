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
import java.util.zip.ZipFile

class WorkspaceBackupTest {
    @get:Rule val tmp = TemporaryFolder()

    private val home get() = tmp.root.resolve("files/dsh-home")
    private val native get() = home.parentFile.resolve("native-workspaces")
    private val storage get() = tmp.root.resolve("sdcard")
    private val legacy get() = home.resolve("workspaces")
    private val downloads get() = storage.resolve(BackupLayout.DOWNLOAD)
    private val default get() = downloads.resolve(BackupLayout.DEFAULT)
    private fun plan(vararg granted: File) = WorkspaceBackup(home, storage, legacy, granted.map { it.path }.toSet())
    private fun File.dir() = apply { mkdirs() }

    private fun registry(vararg paths: Pair<String, File>): String {
        val table = JSONObject()
        for ((id, dir) in paths) {
            table.put(id, JSONObject().put("title", id).put("path", dir.path).put("createdAt", "c")
                .put("updatedAt", "u").put("sessionIds", JSONArray()))
        }
        return JSONObject().put("tables", JSONObject().put("workspaces", table))
            .put("global", JSONObject().put("workspaceIds", JSONArray(paths.map { it.first }))).toString()
    }

    private fun String?.path(id: String) = JSONObject(requireNotNull(this)).getJSONObject("tables")
        .getJSONObject("workspaces").getJSONObject(id).getString("path")

    @Test fun privateAndNestedProjectsMoveTogetherWithoutPackingSiblingDirectories() {
        val src = native.resolve("原生 项目").dir()
        val nested = src.resolve("nested/empty").dir()
        native.resolve("unregistered").dir()
        val text = registry("nested" to nested, "outer" to src, "alias" to src)
        val roots = plan().exportRoots(text, false)
        assertEquals(listOf(src), roots.values.toList())
        val prefix = roots.keys.single() + "/"
        val other = tmp.root.resolve("other/files")
        val newHome = other.resolve("dsh-home")
        val moved = WorkspaceBackup(newHome, storage, newHome.resolve("workspaces"), emptySet())
            .restore(null, text, sequenceOf(prefix, prefix + "nested/empty/"))
        val expected = other.resolve("native-workspaces/原生 项目")
        assertEquals(expected, moved.resolve(prefix))
        assertEquals(expected.path, moved.registry.path("outer"))
        assertEquals(expected.path, moved.registry.path("alias"))
        assertEquals(expected.resolve("nested/empty").path, moved.registry.path("nested"))
    }

    @Test fun sharedRestoreRequiresLocalGrantAndKeepsProjectsWithTheSameNameDistinct() {
        val a = storage.resolve("Documents/code").dir()
        val b = storage.resolve("Download/DSH MOBILE/deepseek-harness/code").dir()
        val text = registry("a" to a, "b" to b)
        assertTrue(plan().exportRoots(text, false).isEmpty())
        val roots = plan(a, b).exportRoots(text, false)
        val names = roots.keys.map { "$it/" }
        val sameDevice = plan(a, b).restore(text, text, names.asSequence())
        for ((prefix, source) in roots) assertEquals(source, sameDevice.resolve("$prefix/"))
        val restored = plan().restore(text, text, names.asSequence())
        val merged = WorkspaceRegistryMerge.merge(restored.local, restored.registry!!).toString()
        val again = plan().restore(merged, text, names.asSequence())
        assertEquals(2, names.map { restored.resolve(it) }.distinct().size)
        for ((id, dir) in listOf("a" to a, "b" to b)) {
            val prefix = roots.entries.single { it.value == dir }.key + "/"
            val fallback = requireNotNull(restored.resolve(prefix))
            assertTrue(fallback.toPath().startsWith(native.toPath()))
            assertEquals(fallback.path, merged.path(id))
            assertEquals(fallback, again.resolve(prefix))
            fallback.dir()
        }
        assertEquals(2, plan().exportRoots(merged, false).size)
    }

    @Test fun movedLocalWorkspaceOfTheSameIdReceivesItsFiles() {
        val old = native.resolve("old").dir()
        val local = native.resolve("renamed").dir()
        val incoming = registry("project" to old)
        val prefix = plan().exportRoots(incoming, false).keys.single() + "/"
        val mapped = plan().restore(registry("project" to local), incoming, sequenceOf(prefix))
        assertEquals(local.resolve("note"), mapped.resolve(prefix + "note"))
        assertEquals(local.path, mapped.registry.path("project"))
    }

    @Test fun protectsStorageContainersAndRejectsTraversalUnknownProjectsAndLinks() {
        val rejected = listOf(storage, downloads, storage.resolve("Android/data/app"),
            storage.resolve("download/dsh mobile"), storage.resolve("DOWNLOAD"),
            storage.resolve("Documents"), storage.resolve("Documents/dshdata/sessions"), home.resolve("profiles"))
        val dirs = rejected.mapIndexed { i, file -> i.toString() to file.dir() }
        assertTrue(plan().exportRoots(registry(*dirs.toTypedArray()), false).isEmpty())
        for (entry in dirs) {
            assertThrows(IOException::class.java) { plan(entry.second).exportRoots(registry(entry), false) }
        }
        val project = native.resolve("my-project").dir()
        val text = registry("../../untrusted" to project)
        val prefix = plan().exportRoots(text, false).keys.single() + "/"
        assertFalse(prefix.contains(".."))
        val restored = plan().restore(null, text, sequenceOf(prefix))
        assertNull(plan().restore(null, null, sequenceOf(prefix)).resolve(prefix + "file"))
        assertNull(restored.resolve(prefix.dropLast(1)))
        for (s in listOf("C:/locked", "../secret", "/absolute", "x/../y", "x\\y", "x//y", "x\u0000y")) {
            assertNull(s, restored.resolve(prefix + s))
        }
        val outside = tmp.newFolder()
        assertEquals(project.resolve("dir/file"), restored.resolve(prefix + "dir/file"))
        Files.createSymbolicLink(project.resolve("dir").toPath(), outside.toPath())
        assertNull(restored.resolve(prefix + "dir/file"))
        val broken = native.resolve("broken")
        Files.createSymbolicLink(broken.toPath(), outside.resolve("dangling").toPath())
        assertThrows(IOException::class.java) { plan().exportRoots(registry("bad" to broken), false) }
    }

    @Test fun publicDefaultCanCoexistWithLegacyEvenWithoutARegistry() {
        legacy.resolve("empty").dir()
        default.dir()
        val roots = plan().exportRoots(null, true)
        assertEquals(default, roots.getValue(WorkspaceBackup.PUBLIC.dropLast(1)))
        val restored = plan().restore(null, null, sequenceOf(WorkspaceBackup.PUBLIC))
        assertEquals(default, restored.resolve(WorkspaceBackup.PUBLIC))
        assertNull(restored.registry)
        assertTrue(plan().exportRoots(null, false).isEmpty())
    }

    @Test fun twoDefaultsStayDistinctWhenSharedStorageIsUnavailable() {
        val other = legacy.resolve(BackupLayout.DEFAULT)
        val text = registry("public" to default, "old" to other)
        val names = sequenceOf("workspaces/${BackupLayout.DEFAULT}/note", WorkspaceBackup.PUBLIC + "note")
        val mapped = WorkspaceBackup(home, storage, legacy, emptySet(), publicAvailable = false)
            .restore(null, text, names)
        val publicCopy = requireNotNull(mapped.resolve(WorkspaceBackup.PUBLIC + "note"))
        assertTrue(publicCopy.toPath().startsWith(native.toPath()))
        assertEquals(publicCopy.parent, mapped.registry.path("public"))
        assertEquals(other.path, mapped.registry.path("old"))
    }

    @Test fun expiredGrantBlocksExportOnlyForSelectedWorkspaces() {
        val selected = storage.resolve("Documents/UserProject").dir()
        val layout = BackupLayout(home, storage, null, legacy,
            BackupWorkspaceGrants(expired = setOf(selected.path)))
        assertThrows(IOException::class.java) { layout.exportRoots(registry("shared" to selected)) }
        layout.exportRoots(registry("other" to native.resolve("private").dir()))
    }

    @Test fun olderDefaultArchiveMovesToPublicWithTheRegisteredPath() {
        val src = File("/old/files/dsh-home/workspaces/${BackupLayout.DEFAULT}")
        val text = registry("old" to src)
        val restored = plan().restore(null, text,
            sequenceOf("workspaces/${BackupLayout.DEFAULT}/test.txt"), usePublicDefault = true)
        assertEquals(default.path, restored.registry.path("old"))
    }

    @Test fun sameIdWithAnotherUnapprovedLocalDirectoryFailsBeforeMerging() {
        val source = storage.resolve("Documents/Project").dir()
        val text = registry("p" to source)
        val entry = plan(source).exportRoots(text, false).keys.single() + "/note"
        val local = registry("p" to storage.resolve("Documents/LocalProject").dir())
        assertThrows(IOException::class.java) { plan().restore(local, text, sequenceOf(entry)) }
    }

    @Test fun exportInsideGrantedProjectExcludesOnlyTheOutputZip() {
        val project = storage.resolve("Documents/Project").dir()
        val layout = BackupLayout(home, storage, null, legacy, BackupWorkspaceGrants(setOf(project.path)))
        layout.registry.parentFile.mkdirs()
        layout.registry.writeText(registry("p" to project))
        val zip = project.resolve("backup.zip")
        project.resolve("other").dir().resolve(zip.name).writeText("keep me")
        val summary = zip.outputStream().use {
            DataExport.exportTo(layout, it, "app", "engine", outputFile = zip)
        }
        assertEquals(1, summary.workspaceFiles)
        ZipFile(zip).use { z ->
            val copy = z.entries().asSequence().single { it.name.endsWith("/backup.zip") }
            assertTrue(copy.name.endsWith("/other/backup.zip"))
            assertEquals("keep me", z.getInputStream(copy).bufferedReader().use { it.readText() })
        }
    }

    @Test fun changedWorkspaceDestinationAbortsBeforeRegistryAndTitleWritesAndAllowsRetry() {
        val layout = BackupLayout(home, storage, null, legacy)
        val source = native.resolve("source").dir()
        source.resolve("note").writeText("saved")
        layout.registry.parentFile.mkdirs()
        layout.registry.writeText(registry("p" to source))
        // An unrelated session supplies a real title checkpoint without requiring Node to move a header.
        layout.sessions.resolve("_no-cwd/s").dir().resolve("session.v4.jsonl.zstd").writeBytes(testSessionFrame(
            """{"type":"session","id":"s","version":4,"createdAt":1,"isSeeded":false,"delegationDepth":0}""" + "\n"))
        val title = home.resolve("storages/session_projcache/sessions/s.json")
        assertTrue(SessionListCache.put(home, "s", """{"version":7,"record":{
            "identity":{"formatVersion":4,"createdAt":1},"rows":{"title":{"ver":1,"seq":0,"val":"Saved"}}}}"""))
        val zip = tmp.newFile()
        assertEquals(1, zip.outputStream().use { DataExport.exportTo(layout, it, "app", "engine") }.titleFiles)
        assertTrue(title.delete())

        val a = native.resolve("A").dir()
        val b = native.resolve("B").dir()
        val latest = registry("p" to b)
        layout.registry.writeText(registry("p" to a))
        assertThrows(IOException::class.java) {
            DataExport.importFrom(layout, zip, onProgress = { done, _ ->
                if (done == 1) layout.registry.writeText(latest)
            })
        }
        assertEquals(latest, layout.registry.readText())
        assertFalse(a.resolve("note").exists())
        assertFalse(b.resolve("note").exists())
        assertFalse(title.exists())
        val retry = DataExport.importFrom(layout, zip)
        assertEquals(b.path, layout.registry.readText().path("p"))
        assertEquals("saved", b.resolve("note").readText())
        assertEquals(1, retry.titleFiles)
    }

    @Test fun mixedArchiveRoundTripIncludesAllRootsAndEmptyProjectsOnce() {
        val selected = storage.resolve("Documents/UserProject").dir()
        val privateDir = native.resolve("MyProject").dir()
        val empty = native.resolve("Empty").dir()
        val old = legacy.resolve("old").dir()
        val dirs = listOf(default.dir(), old, privateDir, selected)
        val files = dirs.map { it.resolve("note.txt").apply { writeText(it.name) } }
        val nested = privateDir.resolve("nested").dir()
        selected.resolve("empty").dir()
        downloads.resolve("unrelated.txt").writeText("outside")
        val layout = BackupLayout(home, storage, null, legacy, BackupWorkspaceGrants(setOf(selected.path)),
            publicAvailable = true)
        layout.registry.parentFile.mkdirs()
        layout.registry.writeText(registry("pub" to default, "private" to privateDir, "shared" to selected,
            "old" to old, "sub" to nested, "empty" to empty))
        val zip = tmp.newFile()
        val summary = zip.outputStream().use { DataExport.exportTo(layout, it, "app", "engine") }
        assertEquals(4, summary.workspaceFiles)
        ZipFile(zip).use { z ->
            val entries = z.entries().asSequence().map { it.name }.toList()
            assertEquals(4, entries.count { it.endsWith("/note.txt") })
            assertFalse(entries.any { it.endsWith("unrelated.txt") })
        }
        for (file in files) assertTrue(file.delete())
        assertTrue(empty.delete() && nested.delete() && selected.resolve("empty").delete())
        assertTrue(layout.registry.delete())
        val result = DataExport.importFrom(layout, zip)
        assertEquals(4, result.workspaceFiles)
        assertTrue(result.skipped.isEmpty())
        for (file in files) assertEquals(file.parentFile.name, file.readText())
        assertTrue(empty.isDirectory && nested.isDirectory && selected.resolve("empty").isDirectory)
        files.last().writeText("new content")
        assertEquals(4, DataExport.importFrom(layout, zip).overwritten)
        assertEquals("new content", files.last().readText())
    }
}
