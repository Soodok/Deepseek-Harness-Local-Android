package app.dsh.mobile.engine

import java.io.DataInputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipFile

/** Match the Android JSONL backend's project/session layout before committing a restore. */
internal object BackupSessionFormat {
    const val ERROR = "incompatible_session_format"
    private const val ZSTD_MAGIC = 0x28B52FFD
    private val generation = Regex("""session(?:\.v([1-9][0-9]*))?\.jsonl(\.zstd)?""")

    fun checkEntry(zip: ZipFile, entry: ZipEntry, path: String) {
        if (!path.startsWith("sessions/") || entry.isDirectory) return
        val parts = path.split('/', limit = 5)
        // The engine rejects legacy flat logs in a project, even compressed ones.
        if (parts.size == 3 && (path.endsWith(".jsonl") || path.endsWith(".jsonl.zstd"))) {
            throw DataExport.ImportException(ERROR)
        }
        if (parts.size < 4) return
        val match = generation.matchEntire(parts[3]) ?: return
        // The reader recognises session.jsonl and canonical positive JS safe integers.
        val version = match.groups[1]?.value
        if (version != null && (version.toLongOrNull() ?: Long.MAX_VALUE) > 9_007_199_254_740_991L) return

        // One plain generation can break the entire store. A child of a log would
        // create a directory with the same reserved name. Renaming a log is unsafe too.
        if (match.groups[2] == null || parts.size != 4 || entry.size < 9 ||
            zip.getInputStream(entry).use { DataInputStream(it).readInt() } != ZSTD_MAGIC) {
            throw DataExport.ImportException(ERROR)
        }
    }
}
