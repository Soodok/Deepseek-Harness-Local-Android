package app.dsh.mobile.engine

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest

/** DSH local attachment store. Files require both the immutable object and its named alias. */
internal object BackupAttachments {
    const val PREFIX = "attachments/v1/"
    val roots = listOf("objects", "file-objects", "files").map { PREFIX + it }
    private val sha = Regex("[0-9a-f]{64}")

    fun digest(name: String): String? {
        if (!name.startsWith(PREFIX)) return null
        val parts = name.removePrefix(PREFIX).split('/', limit = 5)
        when (parts.first()) {
            "objects", "file-objects" -> if (parts.size != 3) return null
            "files" -> if (parts.size != 4 || parts.last() in listOf("", ".", "..") ||
                parts.last().any { it == '\\' || it.code < 32 || it.code == 127 }) return null
            else -> return null
        }
        return parts[2].takeIf { sha.matches(it) && it.take(2) == parts[1] }
    }

    /** Verify before restore, or hash the exact bytes being written to the ZIP during export. */
    fun verify(input: InputStream, size: Long, expected: String, buffer: ByteArray, output: OutputStream? = null) {
        val hash = MessageDigest.getInstance("SHA-256")
        var remaining = size
        while (remaining > 0) {
            val n = input.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
            if (n < 0) throw IOException("Truncated attachment: $expected")
            hash.update(buffer, 0, n)
            output?.write(buffer, 0, n)
            remaining -= n
        }
        val digest = hash.digest()
        if (input.read() != -1 || digest.indices.any { i ->
                (digest[i].toInt() and 255) != expected.substring(i * 2, i * 2 + 2).toInt(16)
            }) throw IOException("Invalid attachment: $expected")
    }
}
