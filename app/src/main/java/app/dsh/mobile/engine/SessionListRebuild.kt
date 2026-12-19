package app.dsh.mobile.engine

import android.content.Context
import org.json.JSONObject
import java.io.File
import java.util.concurrent.TimeUnit

/** Older archives have no list projections. Replay only the two summary rows, from
 * the selected local logs, in one bounded process. An absent runtime or an invalid
 * log can delay a title until the session opens, but must never abort a restore. */
internal object SessionListRebuild {
    fun run(ctx: Context, logs: List<File>): Int = try {
        rebuild(EngineConfig.nodeBin(ctx), EngineConfig.dshHome(ctx).canonicalFile, ctx.cacheDir, logs)
    } catch (_: Exception) {
        0
    }

    internal fun rebuild(node: File, home: File, cacheDir: File, logs: List<File>): Int {
        if (logs.isEmpty() || !node.canExecute()) return 0
        // File redirection keeps waitFor's timeout effective even if a decoder hangs.
        val requests = File.createTempFile("dsh-logs-", ".tmp", cacheDir)
        var restored = 0
        try {
            requests.bufferedWriter().use { out ->
                logs.forEachIndexed { index, file ->
                    if (file.name != "session.v4.jsonl.zstd" && file.name != "session.v4.jsonl") return@forEachIndexed
                    if (file.isFile && file.canonicalFile == file) {
                        out.appendLine("[$index," + JSONObject.quote(file.path) + "]")
                    }
                }
            }
            if (requests.length() == 0L) return 0
            val summaries = File.createTempFile("dsh-titles-", ".tmp", cacheDir)
            try {
                val pb = ProcessBuilder(node.path, "--max-old-space-size=96", "--input-type=module", "-e", SCRIPT)
                    .redirectInput(requests).redirectOutput(summaries).redirectError(File("/dev/null"))
                val root = node.parentFile?.parentFile ?: return 0
                pb.environment().apply {
                    put("LD_LIBRARY_PATH", "$root/lib:$root/usr/lib")
                    put("HOME", home.path)
                    put("TMPDIR", cacheDir.path)
                    root.resolve("etc/tls/openssl.cnf").takeIf { it.isFile }?.let { put("OPENSSL_CONF", it.path) }
                }
                val process = pb.start()
                try {
                    process.waitFor(60, TimeUnit.SECONDS)
                } finally {
                    if (process.isAlive) process.destroyForcibly()
                }
                // Each complete line is independent, including those before a timeout.
                summaries.forEachLine { row ->
                    val index = row.substringBefore('\t').toIntOrNull() ?: return@forEachLine
                    val id = logs.getOrNull(index)?.parentFile?.name ?: return@forEachLine
                    if (SessionListCache.put(home, id, row.substringAfter('\t'))) restored++
                }
            } finally {
                summaries.delete()
            }
        } finally {
            requests.delete()
        }
        return restored
    }

    // The bundled Node 24.24 stream decodes concatenated frames. Refuse partial
    // reads on older decoders, and never send a message body to the Android heap.
    private const val SCRIPT = """
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { pipeline } from 'node:stream/promises';
import { createInterface } from 'node:readline';
const MB = 1024 * 1024;
function check(ok) { if (!ok) throw Error('invalid session'); }
async function project(file) {
  const stat = fs.lstatSync(file);
  check(stat.isFile() && stat.size <= 256 * MB && fs.realpathSync(file) === file);
  const id = path.basename(path.dirname(file));
  const compressed = file.endsWith('.zstd');
  const decoder = compressed && zlib.createZstdDecompress({
    params: { [zlib.constants.ZSTD_d_windowLogMax]: 25 }
  });
  let header, inherited, title = null, seq = -1;
  const metadata = { blank: true, lastPromptAt: null };
  function accept(line) {
    check(line.length <= 4 * MB);
    const e = JSON.parse(line);
    if (!header) {
      check(e.type === 'session' && e.version === 4 && e.id === id &&
        Number.isSafeInteger(e.createdAt) && e.createdAt >= 0 && typeof e.isSeeded === 'boolean' &&
        (e.cwd === undefined || (typeof e.cwd === 'string' && e.cwd.length <= 4096 && path.isAbsolute(e.cwd))));
      header = e;
      return;
    }
    check(e.seq === ++seq && typeof e.type === 'string');
    if (e.type === 'session/title') {
      check(typeof e.data.title === 'string' && e.data.title.length <= 4096);
      title = e.data.title;
    }
    if (e.type === 'session/end-seed' && e.data.inherited === true) inherited = seq;
    if (e.type === 'turn/start') metadata.blank = false;
    if (e.type === 'user/message' && e.data.source?.kind === 'user') {
      check(Number.isFinite(e.time));
      metadata.lastPromptAt = e.time;
    }
  }
  const input = fs.createReadStream(file, { flags: fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW });
  await pipeline(input, ...(compressed ? [decoder] : []), async chunks => {
    const utf8 = new TextDecoder('utf-8', { fatal: true });
    let tail = '', bytes = 0;
    for await (const chunk of chunks) {
      bytes += chunk.length;
      check(bytes <= 512 * MB);
      const lines = (tail + utf8.decode(chunk, { stream: true })).split('\n');
      tail = lines.pop();
      check(tail.length <= 4 * MB);
      for (const line of lines) accept(line);
    }
    check(!tail && !utf8.decode());
  });
  check(header && header.isSeeded === (inherited !== undefined) &&
    input.bytesRead === stat.size && (!compressed || decoder.bytesWritten === stat.size));
  const identity = { formatVersion: 4, createdAt: header.createdAt, cwd: header.cwd,
    isSeeded: header.isSeeded, inheritedEventCount: inherited ?? 0 };
  const row = val => ({ ver: 1, seq, val });
  return { version: 7, record: { identity, rows: { title: row(title), sessionListMetadata: row(metadata) } } };
}
let output = 0;
for await (const line of createInterface({ input: process.stdin })) {
  try {
    const [index, file] = JSON.parse(line);
    const result = index + '\t' + JSON.stringify(await project(file)) + '\n';
    output += Buffer.byteLength(result);
    if (output > 16 * MB) break;
    fs.writeSync(1, result);
  } catch { /* Skip only this corrupt or unsupported log. */ }
}
"""
}
