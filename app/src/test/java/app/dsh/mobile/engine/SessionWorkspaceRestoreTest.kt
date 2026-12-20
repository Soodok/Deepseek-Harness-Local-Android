package app.dsh.mobile.engine

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException

class SessionWorkspaceRestoreTest {
    @get:Rule val tmp = TemporaryFolder()

    private val id = "f472d4c5-af16-47b4-b7dc-6c24dd4e5671"
    private val source get() = tmp.root.canonicalFile.resolve("old")
    private val project get() = source.resolve("sdcard/Documents/项目 A")
    private val target get() = tmp.root.canonicalFile.resolve("new")
    private val destination by lazy {
        val home = target.resolve("files/dsh-home")
        BackupLayout(home, target.resolve("sdcard"), null, home.resolve("workspaces"))
    }

    // DSH projectKey for these absolute paths, independent of the importer's mapping.
    private fun log(layout: BackupLayout, cwd: File): File {
        val key = cwd.path.trimStart('/').replace('/', '-').replace(Regex("[^A-Za-z0-9._-]")) {
            "~%04X".format(it.value.single().code)
        }
        return layout.sessions.resolve("--${key.take(251)}--/$id/session.v4.jsonl.zstd")
    }

    private fun cache(layout: BackupLayout) = layout.home.resolve("storages/session_projcache/sessions/$id.json")
    private val body get() = """
        {"type":"turn/start","seq":0,"time":11,"data":{"turn":1}}
        {"type":"user/message","seq":1,"time":12,"data":{"id":"m1","role":"user","source":{"kind":"user"},"content":[{"type":"text","text":${JSONObject.quote(project.path)}}]},"surfaceOp":"append"}
        {"type":"turn/end","seq":2,"time":13,"data":{"turn":1,"reason":{"kind":"completed"}}}
        {"type":"session/title","seq":3,"time":14,"data":{"title":"原标题","messageSeqs":[],"source":{"kind":"user"}}}
    """.trimIndent() + "\n"

    private fun backup(): File {
        val home = source.resolve("files/dsh-home")
        val layout = BackupLayout(home, source.resolve("sdcard"), null, home.resolve("workspaces"),
            grants = BackupWorkspaceGrants(setOf(project.path)))
        project.mkdirs()
        project.resolve("note").writeText("saved")
        val cwd = JSONObject.quote(project.path)
        layout.registry.parentFile.mkdirs()
        layout.registry.writeText("""{"unit":{"name":"workspace","version":2},
            "global":{"initialized":true,"workspaceIds":["demo"]},
            "tables":{"workspaces":{"demo":{"path":$cwd,"title":"项目 A","sessionIds":["$id"],
                "createdAt":"2026-01-01T09:00:00Z","updatedAt":"2026-01-01T10:00:00Z"}}}}""")
        log(layout, project).apply {
            parentFile.mkdirs()
            writeBytes(testSessionFrame("""{"type":"session","version":4,"id":"$id","createdAt":10,"cwd":$cwd,"isSeeded":false,"delegationDepth":0}""" + "\n") + testSessionFrame(body))
        }
        cache(layout).apply {
            parentFile.mkdirs()
            writeText("""{"version":7,"record":{
                "identity":{"formatVersion":4,"createdAt":10,"cwd":$cwd,"isSeeded":false,"inheritedEventCount":0},
                "rows":{"title":{"ver":1,"seq":3,"val":"原标题"},
                    "sessionListMetadata":{"ver":1,"seq":3,"val":{"blank":false,"lastPromptAt":12}}}}}""")
        }
        val zip = tmp.newFile()
        val summary = zip.outputStream().use { DataExport.exportTo(layout, it, "app", "engine") }
        assertEquals(1, summary.titleFiles)
        assertTrue(source.deleteRecursively())
        return zip
    }

    @Test fun missingGrantMovesTheSessionAndTitleWithItsWorkspaceOnlyOnce() {
        val node = System.getenv("PATH").orEmpty().split(File.pathSeparator)
            .map { File(it, "node") }.firstOrNull { it.canExecute() }
        assumeTrue("requires a host Node runtime", node != null)
        assumeTrue("requires Node with Zstandard", ProcessBuilder(requireNotNull(node).path, "-e",
            "process.exit(require('node:zlib').zstdDecompressSync ? 0 : 1)").start().waitFor() == 0)
        val zip = backup()
        fun restore() = DataExport.importFrom(destination, zip,
            node = requireNotNull(node).canonicalFile, cacheDir = tmp.root)
        val result = restore()
        assertEquals(1, result.sessionFiles)
        assertEquals(1, result.titleFiles)
        val row = JSONObject(destination.registry.readText()).getJSONObject("tables")
            .getJSONObject("workspaces").getJSONObject("demo")
        assertEquals(id, row.getJSONArray("sessionIds").getString(0))
        val moved = File(row.getString("path"))
        assertTrue(moved.toPath().startsWith(target.resolve("files/native-workspaces").toPath()))
        val note = moved.resolve("note")
        assertEquals("saved", note.readText())
        val log = log(destination, moved)
        val bytes = log.readBytes()
        val compressedBody = testSessionFrame(body)
        val start = bytes.size - compressedBody.size
        val decode = ProcessBuilder(requireNotNull(node).path, "-e",
            "process.stdout.write(require('node:zlib').zstdDecompressSync(require('node:fs').readFileSync(0)))").start()
        decode.outputStream.use { it.write(bytes, 0, start) }
        val text = decode.inputStream.bufferedReader().use { it.readText() }
        assertEquals(0, decode.waitFor())
        val header = JSONObject(text)
        assertEquals(id, header.getString("id"))
        assertEquals(moved.path, header.getString("cwd"))
        assertArrayEquals(compressedBody, bytes.copyOfRange(start, bytes.size))
        val cache = cache(destination)
        val record = JSONObject(cache.readText()).getJSONObject("record")
        assertEquals(moved.path, record.getJSONObject("identity").getString("cwd"))
        assertEquals("原标题", record.getJSONObject("rows").getJSONObject("title").getString("val"))

        val localLog = bytes.copyOf(start) + testSessionFrame(body.replace("原标题", "本机标题"))
        val localCache = cache.readText().replace("原标题", "本机标题")
        note.writeText("local")
        log.writeBytes(localLog)
        cache.writeText(localCache)
        val again = restore()
        assertEquals(0, again.workspaceFiles)
        assertEquals(0, again.sessionFiles)
        assertEquals(0, again.titleFiles)
        assertEquals("local", note.readText())
        assertArrayEquals(localLog, log.readBytes())
        assertEquals(localCache, cache.readText())
        assertEquals(listOf(log), destination.sessions.walkTopDown().filter { it.isFile }.toList())
        assertFalse(source.exists())
        // After moving, the archive header is no longer byte-identical to the installed log.
        // Only the local log knows the user's current title.
        assertTrue(cache.delete())
        val recovered = DataExport.importFrom(destination, zip,
            rebuild = { SessionListRebuild.rebuild(requireNotNull(node), destination.home, tmp.root, it) },
            node = node, cacheDir = tmp.root)
        assertEquals(1, recovered.titleFiles)
        assertTrue(cache.readText().contains("本机标题"))
    }

    @Test fun missingRuntimeFailsBeforeWritingAnyDestinationFiles() {
        val zip = backup()
        val failure = assertThrows(IOException::class.java) {
            DataExport.importFrom(destination, zip, node = tmp.root.resolve("missing-node"), cacheDir = tmp.root)
        }
        assertTrue(failure.message.orEmpty().contains("runtime", ignoreCase = true))
        assertFalse(target.exists())
        assertFalse(source.exists())
    }
}
