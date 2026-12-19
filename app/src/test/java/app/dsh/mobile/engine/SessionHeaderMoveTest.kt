package app.dsh.mobile.engine

import app.dsh.mobile.engine.SessionHeaderMove.Move
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

class SessionHeaderMoveTest {
    @get:Rule val tmp = TemporaryFolder()
    private val cache by lazy { tmp.newFolder() }
    private val node by lazy {
        val file = System.getenv("PATH").orEmpty().split(File.pathSeparator)
            .map { File(it, "node") }.firstOrNull { it.canExecute() }
        assumeTrue("requires host Node", file != null)
        requireNotNull(file).canonicalFile
    }
    private val path = "sessions/old/a/session.v4.jsonl"
    private val move = Move("a", "/old", "/private/新 工作区")
    private val line = """{"type":"session","version":4,"id":"a","createdAt":10,"cwd":"/old","isSeeded":true,"delegationDepth":1,"parentSession":"parent","origin":"side","agentPreset":"/old"}""" + "\n"
    private val event = """{"type":"session/title","seq":0,"data":{"title":"/old"}}""" + "\n"

    private fun archive(vararg entries: Pair<String, ByteArray>): ZipFile {
        val file = tmp.newFile()
        ZipOutputStream(file.outputStream()).use { zip ->
            for ((name, bytes) in entries) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(bytes)
                zip.closeEntry()
            }
        }
        return ZipFile(file)
    }

    private fun zstd(bytes: ByteArray, decode: Boolean = false): ByteArray {
        val op = if (decode) "zstdDecompressSync(b)" else
            "zstdCompressSync(b, {params:{[z.constants.ZSTD_c_checksumFlag]:1}})"
        val script = "const z=require('node:zlib'),b=require('node:fs').readFileSync(0);" +
            "if(!z.zstdCompressSync)process.exit(2);process.stdout.write(z.$op)"
        val process = ProcessBuilder(node.path, "-e", script).start()
        process.outputStream.use { it.write(bytes) }
        val result = process.inputStream.use { it.readBytes() }
        assumeTrue("requires Node with Zstandard", process.waitFor() != 2)
        assertEquals(0, process.exitValue())
        return result
    }

    private fun verify(bytes: ByteArray) {
        val h = JSONObject(bytes.decodeToString())
        assertEquals(10, bytes.last().toInt())
        assertEquals(move.to, h.getString("cwd"))
        assertEquals("/old", h.getString("agentPreset"))
        assertEquals("parent", h.getString("parentSession"))
        assertEquals("side", h.getString("origin"))
        assertTrue(h.getBoolean("isSeeded"))
    }

    @Test fun mixedBatchReplacesOnlyTheHeaderAndKeepsChecksums() {
        val header = zstd(line.toByteArray())
        val body = zstd(event.toByteArray())
        val other = path.replace("/a/", "/b/")
        val plain = line.replace("\"a\"", "\"b\"").toByteArray()
        archive("$path.zstd" to header + body, other to plain + event.toByteArray()).use { zip ->
            val moves = mapOf(other to move.copy(id = "b"), "$path.zstd" to move)
            val patches = SessionHeaderMove.prepare(zip, moves, node, cache)
            val compressed = patches.getValue("$path.zstd")
            val original = zip.getInputStream(zip.getEntry("$path.zstd")).use { it.readBytes() }
            assertArrayEquals(body, original.copyOfRange(compressed.skip, original.size))
            assertTrue(compressed.bytes[4].toInt() and 4 != 0)
            verify(zstd(compressed.bytes, decode = true))
            assertEquals(plain.size, patches.getValue(other).skip)
            verify(patches.getValue(other).bytes)
        }
        assertTrue(cache.list()!!.isEmpty())
    }

    @Test fun invalidOrMismatchedHeaderRejectsWholeBatchAndCleansUp() {
        val good = line.toByteArray()
        val other = path.replace("/a/", "/b/")
        val second = line.replace("\"a\"", "\"b\"")
        val moves = mapOf(path to move, other to move.copy(id = "b"))
        for (bad in listOf(line, second.replace("/old", "/elsewhere"), second.dropLast(1), "garbage\n")) {
            archive(path to good, other to bad.toByteArray()).use { zip ->
                assertThrows(IOException::class.java) {
                    SessionHeaderMove.prepare(zip, moves, node, cache)
                }
            }
            assertTrue(cache.list()!!.isEmpty())
        }
    }

    @Test fun rejectsTruncatedCorruptOrMultiRecordFirstFrame() {
        val frame = zstd(line.toByteArray())
        val corrupt = frame.clone().apply { this[lastIndex] = (last().toInt() xor 1).toByte() }
        for (bad in listOf(frame.dropLast(1).toByteArray(), corrupt, zstd((line + event).toByteArray()))) {
            archive("$path.zstd" to bad).use { zip ->
                assertThrows(IOException::class.java) {
                    SessionHeaderMove.prepare(zip, mapOf("$path.zstd" to move), node, cache)
                }
            }
            assertTrue(cache.list()!!.isEmpty())
        }
    }

    @Test fun requiresRuntimeOnlyForMovesAndBoundsHeaderReads() {
        archive(path to ByteArray(65537)).use { zip ->
            assertTrue(SessionHeaderMove.prepare(zip, emptyMap(), null, null).isEmpty())
            assertThrows(IOException::class.java) { SessionHeaderMove.prepare(zip, mapOf(path to move), null, cache) }
            assertThrows(IOException::class.java) { SessionHeaderMove.prepare(zip, mapOf(path to move), node, cache) }
        }
        assertTrue(cache.list()!!.isEmpty())
    }
}
