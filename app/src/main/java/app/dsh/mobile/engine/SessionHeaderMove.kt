package app.dsh.mobile.engine

import org.json.JSONArray
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.util.Base64
import java.util.concurrent.TimeUnit
import java.util.zip.ZipFile

/** Preflight only. Patch the independent v4 header, never replay or re-encode events. */
internal object SessionHeaderMove {
    data class Move(val id: String, val from: String, val to: String)
    data class Patch(val skip: Int, val bytes: ByteArray)

    private const val MAX_HEADER = 64 * 1024
    private const val MAX_BATCH = 16 * 1024 * 1024

    fun prepare(zip: ZipFile, moves: Map<String, Move>, node: File?, cacheDir: File?): Map<String, Patch> {
        if (moves.isEmpty()) return emptyMap()
        if (node == null || !node.isFile || !node.canExecute() || cacheDir == null || !cacheDir.isDirectory) {
            throw IOException("Engine runtime required to relocate sessions")
        }
        val requests = File.createTempFile("dsh-move-", ".in", cacheDir)
        try {
            val skips = linkedMapOf<String, Int>()
            val buffer = ByteArray(MAX_HEADER)
            var budget = MAX_BATCH
            requests.outputStream().buffered().use { out ->
                for ((name, move) in moves) {
                    val entry = zip.getEntry(name) ?: throw IOException("Missing session log")
                    val compressed = name.endsWith(".zstd")
                    val size = DataInputStream(zip.getInputStream(entry).buffered()).use {
                        readHeader(it, buffer, compressed)
                    }
                    if (size > entry.size) throw IOException("Invalid session log size")
                    val row = JSONArray().put(move.id).put(move.from).put(move.to).put(compressed)
                        .put(Base64.getEncoder().encodeToString(buffer.copyOf(size))).toString().toByteArray()
                    budget -= row.size + 1
                    if (budget < 0) throw IOException("Session header batch too large")
                    out.write(row)
                    out.write(10)
                    skips[name] = size
                }
            }
            val result = File.createTempFile("dsh-move-", ".out", cacheDir)
            try {
                runBatch(node, cacheDir, requests, result)
                if (result.length() > MAX_BATCH) throw IOException("Session header batch too large")
                // One length-prefixed reply per request, in the same order. Reject partial batches.
                return DataInputStream(result.inputStream().buffered()).use { input ->
                    skips.mapValues { (_, skip) ->
                        val size = input.readInt()
                        if (size !in 1..MAX_HEADER) throw IOException("Invalid session header size")
                        Patch(skip, ByteArray(size).also { input.readFully(it) })
                    }.also { if (input.read() != -1) throw IOException("Unexpected session header data") }
                }
            } finally {
                result.delete()
            }
        } finally {
            requests.delete()
        }
    }

    // Same frame boundaries as ZstdTail. A magic sequence inside a block is just data.
    private fun readHeader(input: DataInputStream, bytes: ByteArray, compressed: Boolean): Int {
        var offset = 0
        fun take(count: Int): Int {
            val start = offset
            if (count > bytes.size - start) throw IOException("Session header too large")
            input.readFully(bytes, start, count)
            offset += count
            return start
        }
        if (!compressed) {
            while (bytes[take(1)] != 10.toByte()) { /* through the first LF */ }
            return offset
        }
        fun byte() = bytes[take(1)].toInt() and 255
        if (byte() != 0x28 || byte() != 0xb5 || byte() != 0x2f || byte() != 0xfd) {
            throw IOException("Invalid Zstandard session header")
        }
        val flags = byte()
        if (flags and 24 != 0) throw IOException("Invalid Zstandard frame flags")
        val single = flags and 32 != 0
        if (!single) take(1) // window descriptor
        val dictionary = flags and 3
        take(if (dictionary == 3) 4 else dictionary)
        val sizeFlag = flags ushr 6
        if (single || sizeFlag != 0) take(1 shl sizeFlag)
        do {
            val block = byte() or (byte() shl 8) or (byte() shl 16)
            val type = (block ushr 1) and 3
            if (type == 3) throw IOException("Invalid Zstandard block")
            take(if (type == 1) 1 else block ushr 3) // RLE stores one byte
        } while (block and 1 == 0)
        if (flags and 4 != 0) take(4) // content checksum
        return offset
    }

    private fun runBatch(node: File, cacheDir: File, requests: File, result: File) {
        val root = node.absoluteFile.parentFile?.parentFile ?: throw IOException("Invalid engine path")
        val pb = ProcessBuilder(node.absolutePath, "--max-old-space-size=64", "--input-type=module", "-e", SCRIPT)
            .directory(cacheDir).redirectInput(requests).redirectOutput(result).redirectError(File("/dev/null"))
        pb.environment().apply {
            put("LD_LIBRARY_PATH", "$root/lib:$root/usr/lib")
            put("HOME", cacheDir.absolutePath)
            put("TMPDIR", cacheDir.absolutePath)
            root.resolve("etc/tls/openssl.cnf").takeIf { it.isFile }?.let { put("OPENSSL_CONF", it.path) }
        }
        val process = pb.start()
        try {
            if (!process.waitFor(60, TimeUnit.SECONDS)) throw IOException("Session relocation timed out")
            if (process.exitValue() != 0) throw IOException("Cannot relocate invalid or mismatched session header")
        } finally {
            if (process.isAlive) process.destroyForcibly()
        }
    }

    private const val SCRIPT = """
import fs from 'node:fs';
import zlib from 'node:zlib';
import { createInterface } from 'node:readline';
const utf8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
const fields = new Set(['type','version','id','createdAt','cwd','parentSession','isSeeded','origin','delegationDepth','agentPreset']);
const natural = n => Number.isSafeInteger(n) && n >= 0 && !Object.is(n, -0);
function check(ok) { if (!ok) throw Error('invalid session header'); }
let decoded = 0, total = 0;
for await (const line of createInterface({ input: process.stdin })) {
  const [id, from, to, compressed, data] = JSON.parse(line);
  const raw = Buffer.from(data, 'base64');
  const bytes = compressed ? zlib.zstdDecompressSync(raw, {
    maxOutputLength: $MAX_HEADER, params: { [zlib.constants.ZSTD_d_windowLogMax]: 23 }
  }) : raw;
  decoded += bytes.length;
  check(decoded <= $MAX_BATCH && bytes.length && bytes.indexOf(10) === bytes.length - 1);
  const h = JSON.parse(utf8.decode(bytes));
  check(h.type === 'session' && h.version === 4 && h.id === id && h.cwd === from &&
    from.startsWith('/') && to.startsWith('/') && Object.keys(h).every(k => fields.has(k)) &&
    natural(h.createdAt) && natural(h.delegationDepth) && typeof h.isSeeded === 'boolean' &&
    (h.parentSession === undefined || typeof h.parentSession === 'string') &&
    (h.agentPreset === undefined || typeof h.agentPreset === 'string') &&
    [undefined,'subagent','side','rewind'].includes(h.origin));
  h.cwd = to;
  const moved = Buffer.from(JSON.stringify(h) + '\n');
  check(moved.length <= $MAX_HEADER);
  const result = compressed ? zlib.zstdCompressSync(moved, {
    params: { [zlib.constants.ZSTD_c_checksumFlag]: 1 }
  }) : moved;
  total += 4 + result.length;
  check(total <= $MAX_BATCH && result.length <= $MAX_HEADER);
  const length = Buffer.alloc(4);
  length.writeUInt32BE(result.length);
  check(fs.writeSync(1, length) === length.length && fs.writeSync(1, result) === result.length);
}
"""
}
