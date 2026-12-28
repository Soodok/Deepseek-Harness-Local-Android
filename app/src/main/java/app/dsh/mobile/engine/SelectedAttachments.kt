package app.dsh.mobile.engine

import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

/** Only partial backups need to inspect logs. Never silently include the entire shared store
 * or return a partial set when the bundled decoder can't finish a selected log. */
internal object SelectedAttachments {
    private val digest = Regex("[0-9a-f]{64}")

    fun collect(logs: List<File>, node: File?, cacheDir: File?): Set<String> {
        if (logs.isEmpty()) return emptySet()
        if (node == null || !node.isFile || !node.canExecute() || cacheDir == null || !cacheDir.isDirectory) {
            throw IOException("Engine runtime required to select attachments")
        }
        val root = node.absoluteFile.parentFile?.parentFile ?: throw IOException("Invalid engine path")
        val requests = File.createTempFile("dsh-refs-", ".in", cacheDir)
        try {
            requests.bufferedWriter().use { out ->
                for (file in logs) {
                    if (!file.isFile || file.canonicalFile != file) throw IOException("Invalid session path")
                    out.appendLine(JSONObject.quote(file.path))
                }
            }
            val result = File.createTempFile("dsh-refs-", ".out", cacheDir)
            try {
                val builder = ProcessBuilder(node.path, "--max-old-space-size=96", "--input-type=module", "-e", SCRIPT)
                    .directory(cacheDir).redirectInput(requests).redirectOutput(result).redirectError(File("/dev/null"))
                builder.environment().apply {
                    put("LD_LIBRARY_PATH", "$root/lib:$root/usr/lib")
                    put("HOME", cacheDir.path)
                    put("TMPDIR", cacheDir.path)
                    root.resolve("etc/tls/openssl.cnf").takeIf { it.isFile }?.let { put("OPENSSL_CONF", it.path) }
                }
                val process = builder.start()
                try {
                    if (!process.waitFor(10, TimeUnit.MINUTES) || process.exitValue() != 0) {
                        throw IOException("Cannot scan selected session attachments")
                    }
                } finally {
                    if (process.isAlive) process.destroyForcibly()
                }
                val found = mutableSetOf<String>()
                var complete = false
                result.forEachLine { line ->
                    when {
                        complete -> throw IOException("Unexpected attachment scan output")
                        line == "done ${logs.size}" -> complete = true
                        digest.matches(line) -> found.add(line)
                        else -> throw IOException("Invalid attachment scan output")
                    }
                }
                if (!complete) throw IOException("Incomplete attachment scan")
                return found
            } finally {
                result.delete()
            }
        } finally {
            requests.delete()
        }
    }

    // Scan across chunk and Zstd frame boundaries. Retain more than the longest supported
    // reference, including JSON-escaped slashes. A complete JSONL log ends in a newline.
    private const val SCRIPT = """
import fs from 'node:fs';
import zlib from 'node:zlib';
import { pipeline } from 'node:stream/promises';
import { createInterface } from 'node:readline';
function check(ok) { if (!ok) throw Error('incomplete attachment scan'); }
function emit(value) { check(fs.writeSync(1, value + '\n') === value.length + 1); }
const refs = /(?:sha256:|attachments\/v1\/(?:files|objects|file-objects)\/[a-f0-9]{2}\/)([a-f0-9]{64})(?=[^a-f0-9])/gi;
async function scan(file) {
  const stat = fs.lstatSync(file);
  check(stat.isFile() && stat.size > 0 && fs.realpathSync(file) === file);
  const decoder = file.endsWith('.zstd') && zlib.createZstdDecompress({
    params: { [zlib.constants.ZSTD_d_windowLogMax]: 25 }
  });
  const input = fs.createReadStream(file, { flags: fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW });
  await pipeline(input, ...(decoder ? [decoder] : []), async chunks => {
    const utf8 = new TextDecoder('utf-8', { fatal: true });
    let tail = '';
    for await (const chunk of chunks) {
      const data = tail + utf8.decode(chunk, { stream: true });
      for (const match of data.replaceAll('\\/', '/').matchAll(refs)) emit(match[1].toLowerCase());
      tail = data.slice(-160);
    }
    check(!utf8.decode() && tail.endsWith('\n'));
  });
  const after = fs.lstatSync(file);
  check(input.bytesRead === stat.size && (!decoder || decoder.bytesWritten === stat.size) &&
    after.ino === stat.ino && after.size === stat.size && after.mtimeMs === stat.mtimeMs);
}
let count = 0;
for await (const row of createInterface({ input: process.stdin })) {
  await scan(JSON.parse(row));
  count++;
}
emit('done ' + count);
"""
}
