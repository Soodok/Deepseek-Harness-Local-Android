package app.dsh.mobile.engine

import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS

/** Only the runtime's own marker can select a private storage directory.
 * Resolve every path component without traversing app-managed links or profile trees. */
internal object ChatStorage {
    const val MARKER = ".android-backup-storage.json"
    const val UNAVAILABLE = "Cannot locate private workspace storage. Start the engine and check storage-json.root."
    private val reserved = setOf("profiles", "workspaces", "sessions", "attachments", "cache",
        "node_modules", "plugin-sources", "extensions", "android-plugins", "dsh-runtimes")

    fun root(home: File): File {
        val base = home.canonicalFile
        val marker = base.resolve(MARKER)
        val path = when {
            Files.notExists(marker.toPath(), NOFOLLOW_LINKS) -> "storages" // pre-marker installation
            !Files.isRegularFile(marker.toPath(), NOFOLLOW_LINKS) || marker.length() !in 1L..16384L ->
                throw IOException(UNAVAILABLE)
            else -> {
                val meta = try { JSONObject(marker.readText()) } catch (_: Exception) { throw IOException(UNAVAILABLE) }
                if (meta.opt("version") != 1) throw IOException(UNAVAILABLE)
                meta.opt("path") as? String ?: throw IOException(UNAVAILABLE)
            }
        }
        var dir = base
        for (part in path.split('/')) {
            if (part.isBlank() || part.startsWith(".") || part in reserved ||
                part.any { it == '\\' || it == ':' || it.code < 32 || it.code == 127 }) throw IOException(UNAVAILABLE)
            dir = dir.resolve(part)
            if (Files.isSymbolicLink(dir.toPath()) || dir.canonicalFile != dir ||
                (dir.exists() && !dir.isDirectory)) throw IOException(UNAVAILABLE)
        }
        if (path != "storages" && !dir.isDirectory) throw IOException(UNAVAILABLE)
        return dir
    }

    fun registry(home: File): File {
        val file = root(home).resolve("workspace.json")
        if (Files.isSymbolicLink(file.toPath()) || file.canonicalFile != file) throw IOException(UNAVAILABLE)
        return file
    }

    private val generation = Regex("""session(?:\.v([1-9][0-9]*))?\.jsonl(\.zstd)?""")

    fun isGeneration(filename: String): Boolean {
        val match = generation.matchEntire(filename) ?: return false
        val version = match.groups[1]?.value ?: return true
        return (version.toLongOrNull() ?: Long.MAX_VALUE) <= 9_007_199_254_740_991L
    }

    /** DSH encodes UTF-16 code units, including each half of a supplementary character. */
    fun segment(id: String): String {
        if (id == "." || id == "..") return "~002E".repeat(id.length)
        return buildString {
            for (c in id) {
                if (c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' || c in "._-") append(c)
                else append('~').append(c.code.toString(16).uppercase().padStart(4, '0'))
            }
        }
    }

    private val escaped = Regex("~([0-9A-F]{4})")

    /** Only accept canonical names. The result is a registry key, never a path component. */
    fun sessionId(folder: String): String? {
        val id = escaped.replace(folder) { it.groupValues[1].toInt(16).toChar().toString() }
        return id.takeIf { it.isNotEmpty() && segment(it) == folder }
    }
}
