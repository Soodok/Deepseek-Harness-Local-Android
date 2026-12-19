package app.dsh.mobile.engine

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import java.security.MessageDigest

internal object StagedArchive {
    fun restore(
        staged: File,
        sha256: String?,
        verifyExisting: Boolean,
        open: () -> InputStream,
    ): Boolean {
        if (!verifyExisting && staged.isFile && staged.length() > 0L) return false

        val path = staged.toPath()
        if (!Files.notExists(path, NOFOLLOW_LINKS) && !Files.isRegularFile(path, NOFOLLOW_LINKS)) {
            throw IOException("Not a regular staged archive: $staged")
        }
        // Legacy bundles may omit the digest. Use the APK bytes as the reference in that case.
        val expected = sha256 ?: open().use { digest(it) }
        if (staged.length() > 0L && staged.inputStream().use { digest(it) }.equals(expected, ignoreCase = true)) {
            return false
        }
        Files.createDirectories(path.parent)
        replacePluginFileAtomically(staged) { temp ->
            open().use { input -> temp.outputStream().use { output -> input.copyTo(output) } }
            if (temp.length() == 0L || !temp.inputStream().use { digest(it) }.equals(expected, ignoreCase = true)) {
                throw IOException("Empty archive or SHA-256 mismatch: ${staged.name}")
            }
        }
        return true
    }

    private fun digest(input: InputStream): String {
        val hash = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(buffer)
            if (n < 0) break
            hash.update(buffer, 0, n)
        }
        return hash.digest().joinToString("") { "%02x".format(it) }
    }
}

/** Never remove a live pnpm input before its replacement is ready. */
internal fun replacePluginFileAtomically(target: File, write: (File) -> Unit) {
    val path = target.toPath()
    val temp = Files.createTempFile(path.parent, ".dsh-plugin-", ".tmp")
    try {
        write(temp.toFile())
        Files.move(temp, path, ATOMIC_MOVE, REPLACE_EXISTING)
    } finally {
        Files.deleteIfExists(temp)
    }
}
