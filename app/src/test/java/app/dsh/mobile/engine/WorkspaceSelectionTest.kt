package app.dsh.mobile.engine

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.util.zip.ZipFile

class WorkspaceSelectionTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun newLayout(name: String): BackupLayout {
        val root = tmp.root.canonicalFile.resolve(name)
        val home = root.resolve("files/dsh-home")
        return BackupLayout(home, root.resolve("storage"), null, home.resolve("workspaces"))
    }

    private fun File.save(bytes: ByteArray) {
        parentFile!!.mkdirs()
        writeBytes(bytes)
    }

    private fun logPath(dir: File, id: String): String {
        val key = dir.path.trimStart('/').replace('/', '-').replace(Regex("[^A-Za-z0-9._-]")) {
            "~%04X".format(it.value.single().code)
        }
        return "sessions/--${key.take(251)}--/$id/session.v4.jsonl.zstd"
    }

    private fun title(id: String) = "storages/session_projcache/sessions/$id.json"

    private fun session(layout: BackupLayout, dir: File, id: String, digest: String) {
        val path = JSONObject.quote(dir.path)
        val header = """{"type":"session","version":4,"id":"$id","createdAt":1,"cwd":$path,"isSeeded":false,"delegationDepth":0}"""
        val event = """{"type":"user/message","seq":0,"time":2,"data":{"source":{"kind":"user"},
            "content":[{"type":"file","attachment":{"attachmentId":"sha256:$digest","name":"note.txt"}}]}}""".replace("\n", "")
        layout.home.resolve(logPath(dir, id)).save(testSessionFrame("$header\n") + testSessionFrame("$event\n"))
        assertTrue(SessionListCache.put(layout.home, id, """{"version":7,"record":{
            "identity":{"formatVersion":4,"createdAt":1,"cwd":$path},
            "rows":{"title":{"ver":1,"seq":0,"val":"Title $id"}}}}"""))
    }

    private fun checkRegistry(text: String, child: File) {
        val root = JSONObject(text)
        val global = root.getJSONObject("global")
        assertEquals("""["child"]""", global.getJSONArray("workspaceIds").toString())
        assertEquals("""["keep1"]""", global.getJSONArray("pinnedSessionIds").toString())
        assertEquals("""["keep2"]""", global.getJSONArray("archivedSessionIds").toString())
        assertFalse(global.has("defaultWorkspaceId"))
        val rows = root.getJSONObject("tables").getJSONObject("workspaces")
        assertEquals(1, rows.length())
        val row = rows.getJSONObject("child")
        assertEquals(child.path, row.getString("path"))
        assertEquals("""["keep1","keep2"]""", row.getJSONArray("sessionIds").toString())
    }

    @Test fun nestedPrivateProjectRestoresAloneWithItsOwnConversationsTitlesAndAttachments() {
        val node = System.getenv("PATH").orEmpty().split(File.pathSeparator)
            .map { File(it, "node") }.firstOrNull { it.canExecute() }
        assumeTrue("requires a host Node runtime", node != null)
        val runtime = requireNotNull(node).canonicalFile
        val version = ProcessBuilder(runtime.path, "-p", "process.versions.node").start()
            .inputStream.bufferedReader().use { it.readLine() }.split('.').map { it.toInt() }
        assumeTrue("requires multi-frame Zstd", version[0] > 24 || version[0] == 24 && version[1] >= 24)

        val layout = newLayout("source")
        val destination = newLayout("restored")
        val parent = layout.home.parentFile!!.resolve("native-workspaces/parent")
        val child = parent.resolve("child")
        child.mkdirs()
        parent.resolve("private.txt").writeText("excluded")
        child.resolve("readme.txt").writeText("included")
        layout.registry.parentFile!!.mkdirs()
        layout.registry.writeText("""{"unit":{"name":"workspace","version":2},
            "global":{"initialized":true,"workspaceIds":["parent","child"],"defaultWorkspaceId":"parent",
                "pinnedSessionIds":["skip1","keep1"],"archivedSessionIds":["keep2","skip2"]},
            "tables":{"workspaces":{
                "parent":{"title":"Parent","path":${JSONObject.quote(parent.path)},"createdAt":"c","updatedAt":"u","sessionIds":["skip1","skip2"]},
                "child":{"title":"Child","path":${JSONObject.quote(child.path)},"createdAt":"c","updatedAt":"u","sessionIds":["keep1","keep2"]}}}}""")
        val keep = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        val skip = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        val selectedFiles = listOf("attachments/v1/file-objects/ba/$keep", "attachments/v1/files/ba/$keep/note.txt")
        val otherFiles = listOf("attachments/v1/file-objects/2c/$skip", "attachments/v1/files/2c/$skip/note.txt")
        for (name in selectedFiles) layout.home.resolve(name).save("abc".toByteArray())
        for (name in otherFiles) layout.home.resolve(name).save("hello".toByteArray())
        for (id in listOf("keep1", "keep2")) session(layout, child, id, keep)
        for (id in listOf("skip1", "skip2")) session(layout, parent, id, skip)

        val choices = DataExport.workspaceChoices(layout).map { it.id }.toSet()
        assertEquals(setOf(parent.path, child.path), choices)
        val zip = tmp.newFile()
        val summary = zip.outputStream().use { out ->
            DataExport.exportTo(layout, out, "app", "engine",
                request = WorkspaceExportRequest(setOf(child.path), choices, false),
                node = runtime, cacheDir = tmp.root)
        }
        assertEquals(2, summary.sessionFiles)
        assertEquals(2, summary.titleFiles)
        assertEquals(2, summary.attachmentFiles)
        assertEquals(1, summary.workspaceFiles)
        ZipFile(zip).use { z ->
            val names = z.entries().asSequence().map { it.name }.toSet()
            // The private-project key must encode "child", not its deselected ancestor.
            assertTrue("workspace-projects/private/Y2hpbGQ/readme.txt" in names)
            assertFalse(names.any { it.endsWith("/private.txt") || "skip1" in it || "skip2" in it })
            assertTrue(names.containsAll(selectedFiles))
            assertTrue(otherFiles.none { it in names })
            for (id in listOf("keep1", "keep2")) {
                assertTrue(logPath(child, id) in names)
                assertTrue(title(id) in names)
            }
            val registry = z.getInputStream(z.getEntry(BackupLayout.REGISTRY)).bufferedReader().use { it.readText() }
            checkRegistry(registry, child)
        }

        val result = DataExport.importFrom(destination, zip, node = runtime, cacheDir = tmp.root)
        assertTrue(result.skipped.isEmpty())
        assertEquals(2, result.sessionFiles)
        assertEquals(2, result.titleFiles)
        assertEquals(2, result.attachmentFiles)
        val moved = destination.home.parentFile!!.resolve("native-workspaces/parent/child")
        checkRegistry(destination.registry.readText(), moved)
        assertEquals("included", moved.resolve("readme.txt").readText())
        assertFalse(moved.parentFile!!.resolve("private.txt").exists())
        for (id in listOf("keep1", "keep2")) {
            assertTrue(destination.home.resolve(logPath(moved, id)).isFile)
            assertTrue(destination.home.resolve(title(id)).readText().contains("Title $id"))
        }
        for (name in selectedFiles) assertEquals("abc", destination.home.resolve(name).readText())
        for (name in otherFiles) assertFalse(destination.home.resolve(name).exists())
    }

    @Test fun selectiveExportPrunesUnregisteredLegacyFoldersNestedProjectsAndLooseFiles() {
        val home = tmp.newFolder().canonicalFile
        val legacy = home.resolve("workspaces")
        val layout = BackupLayout(home, tmp.newFolder(), null, legacy)
        val outer = legacy.resolve("alpha")
        val nested = outer.resolve("sub")
        val other = legacy.resolve("beta")
        for (dir in listOf(nested, outer, other, legacy)) {
            dir.mkdirs()
            dir.resolve("file").writeText(dir.name)
        }
        home.resolve("sessions").mkdirs()
        home.resolve("sessions/keep").writeText("chat")
        val row = JSONObject().put("title", "Nested").put("path", "/ws/alpha/sub")
        layout.registry.parentFile.mkdirs()
        layout.registry.writeText(JSONObject().put("tables",
            JSONObject().put("workspaces", JSONObject().put("p", row))).toString())
        val all = DataExport.workspaceChoices(layout)
        assertEquals(4, all.size)
        assertEquals("Nested", all.single { it.path == nested.path }.label)
        fun files(selected: Set<String>?, allChats: Boolean = true): Set<String> {
            val zip = tmp.newFile()
            zip.outputStream().use { DataExport.exportTo(layout, it, "app", "engine", request = selected?.let { ids ->
                WorkspaceExportRequest(ids, all.map { it.id }.toSet(), allChats = allChats)
            }) }
            return ZipFile(zip).use { z ->
                assertNotNull(z.getEntry(BackupLayout.REGISTRY))
                assertNotNull(z.getEntry("sessions/keep"))
                z.entries().asSequence().filter { !it.isDirectory && it.name.startsWith("workspaces/") }
                    .map { it.name }.toSet()
            }
        }
        assertEquals(files(null), files(all.map { it.id }.toSet(), allChats = false))
        assertEquals(setOf("workspaces/alpha/file"), files(setOf(outer.path)))
        assertEquals(setOf("workspaces/alpha/sub/file"), files(setOf(nested.path)))
        assertEquals(setOf("workspaces/file"), files(setOf("${legacy.path}/*")))
        assertTrue(files(emptySet()).isEmpty())
        assertThrows(IOException::class.java) { files(emptySet(), allChats = false) }
        assertThrows(IOException::class.java) { files(setOf(home.path)) }
        // An excluded nested project cannot silently turn into part of its selected parent.
        layout.registry.writeText("""{"tables":{"workspaces":{}}}""")
        assertThrows(IOException::class.java) { files(setOf(outer.path)) }
    }

    @Test fun pickerAndExportUseTheSameStrictRegistryValidation() {
        val home = tmp.newFolder().canonicalFile
        val layout = BackupLayout(home, tmp.newFolder(), null, home.resolve("workspaces"),
            validateRegistry = { throw IllegalArgumentException("invalid registry") })
        layout.registry.parentFile!!.mkdirs()
        layout.registry.writeText("""{"tables":{"workspaces":{}}}""")
        assertThrows(DataExport.ExportException::class.java) { DataExport.workspaceChoices(layout) }
        val zip = tmp.newFile()
        assertThrows(DataExport.ExportException::class.java) {
            zip.outputStream().use { out ->
                DataExport.exportTo(layout, out, "app", "engine",
                    request = WorkspaceExportRequest(emptySet(), emptySet(), false))
            }
        }
        assertEquals(0L, zip.length())
    }

    @Test fun expiredGrantMayBeDeselectedButDoesNotBecomeAnExportRoot() {
        val home = tmp.newFolder().canonicalFile
        val storage = tmp.newFolder().canonicalFile
        val expired = storage.resolve("Documents/expired")
        val legacy = home.resolve("workspaces")
        val active = legacy.resolve("active")
        active.resolve("selected.txt").save("keep".toByteArray())
        expired.resolve("denied.txt").save("skip".toByteArray())
        val layout = BackupLayout(home, storage, null, legacy, BackupWorkspaceGrants(expired = setOf(expired.path)))
        layout.registry.parentFile!!.mkdirs()
        layout.registry.writeText("""{"global":{"workspaceIds":["lost"]},"tables":{"workspaces":{
            "lost":{"title":"Lost","sessionIds":[],"path":${JSONObject.quote(expired.path)}}}}}""")
        val all = DataExport.workspaceChoices(layout).map { it.id }.toSet()
        assertEquals(setOf(active.path, expired.path), all)
        val zip = tmp.newFile()
        fun export(selected: Set<String>) = zip.outputStream().use { out ->
            DataExport.exportTo(layout, out, "app", "engine", request = WorkspaceExportRequest(selected, all, false))
        }
        assertThrows(IOException::class.java) { export(all) }
        assertEquals(1, export(setOf(active.path)).workspaceFiles)
        ZipFile(zip).use { z ->
            assertNotNull(z.getEntry("workspaces/active/selected.txt"))
            assertFalse(z.entries().asSequence().any { it.name.endsWith("denied.txt") })
        }
    }
}
