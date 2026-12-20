package app.dsh.mobile.engine

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.file.Files

class SessionListRebuildTest {
    @get:Rule val tmp = TemporaryFolder()

    private val home get() = tmp.root.canonicalFile
    private fun cache(id: String) = home.resolve("storages/session_projcache/sessions/$id.json")
    private fun log(id: String, suffix: String = "") =
        home.resolve("sessions/project with spaces/$id/session.v4.jsonl$suffix").apply { parentFile!!.mkdirs() }

    private fun node(): File {
        val node = System.getenv("PATH").orEmpty().split(File.pathSeparator)
            .map { File(it, "node") }.firstOrNull { it.canExecute() }
        assumeTrue("requires a host Node runtime", node != null)
        return requireNotNull(node).canonicalFile
    }

    private fun lines(id: String) = listOf(
        """{"type":"session","version":4,"id":"$id","createdAt":10,"cwd":"/project","isSeeded":false,"delegationDepth":0}""",
        """{"type":"turn/start","seq":0,"time":11,"data":{"turn":1}}""",
        """{"type":"user/message","seq":1,"time":12,"data":{"source":{"kind":"user"},"content":"private text"}}""",
        """{"type":"session/title","seq":2,"time":13,"data":{"title":"initial"}}""",
        """{"type":"session/title","seq":3,"time":14,"data":{"title":"新标题"}}""",
    ).map { "$it\n" }

    @Test fun plainLogRecoversLatestTitleAndSkipsInvalidNeighbors() {
        val good = log("plain").apply { writeText(lines("plain").joinToString("")) }
        val mismatch = log("renamed").apply { writeText(good.readText()) }
        val cut = log("torn").apply { writeText(lines("torn").joinToString("").dropLast(3)) }
        val alias = log("link").also { Files.createSymbolicLink(it.toPath(), good.toPath()) }
        val node = node()
        val logs = listOf(mismatch, cut, alias, good)
        assertEquals(0, SessionListRebuild.rebuild(home.resolve("no-node"), home, home, logs))
        assertEquals(1, SessionListRebuild.rebuild(node, home, home, logs))
        assertFalse(cache("renamed").exists() || cache("torn").exists() || cache("link").exists())
        val text = cache("plain").readText()
        assertFalse(text.contains("private text"))
        val record = JSONObject(text).getJSONObject("record")
        assertEquals("/project", record.getJSONObject("identity").getString("cwd"))
        val rows = record.getJSONObject("rows")
        assertEquals("新标题", rows.getJSONObject("title").getString("val"))
        assertEquals(3, rows.getJSONObject("title").getInt("seq"))
        val metadata = rows.getJSONObject("sessionListMetadata").getJSONObject("val")
        assertEquals(12, metadata.getInt("lastPromptAt"))
        assertFalse(metadata.getBoolean("blank"))
        cache("plain").writeText("local")
        assertEquals(0, SessionListRebuild.rebuild(node, home, home, logs))
        assertEquals("local", cache("plain").readText())
        assertTrue(home.list()!!.none { it.startsWith("dsh-") })
    }

    @Test fun replaysConcatenatedZstdFrames() {
        val node = node()
        val version = ProcessBuilder(node.path, "-p", "process.versions.node").start()
            .inputStream.bufferedReader().use { it.readLine() }.split('.').map { it.toInt() }
        assumeTrue("needs the bundled Node's multi-frame support",
            version[0] > 24 || version[0] == 24 && version[1] >= 24)
        val file = log("zipped", ".zstd")
        file.outputStream().use { out ->
            for (row in lines("zipped")) {
                // One single-segment Zstandard frame containing a raw block.
                val body = row.toByteArray()
                require(body.size < 256)
                val block = body.size * 8 + 1
                out.write(byteArrayOf(0x28, 0xb5.toByte(), 0x2f, 0xfd.toByte(), 0x20, body.size.toByte(),
                    block.toByte(), (block shr 8).toByte(), 0))
                out.write(body)
            }
        }
        assertEquals(1, SessionListRebuild.rebuild(node, home, home, listOf(file)))
        assertTrue(cache("zipped").readText().contains("新标题"))
    }
}
