package app.dsh.mobile

import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING

internal class WorkspaceTextEdit private constructor(val root: File, val target: File) {
    companion object {
        private const val MAX_BYTES = 1_000_000

        fun resolve(root: File, target: File): WorkspaceTextEdit? = runCatching {
            val workspace = root.canonicalFile
            val file = target.canonicalFile
            if (workspace.isDirectory && file != workspace && file.toPath().startsWith(workspace.toPath()) &&
                file.isFile && file.canRead() && file.canWrite() && file.parentFile?.canWrite() == true &&
                file.length() <= MAX_BYTES
            ) WorkspaceTextEdit(workspace, file) else null
        }.getOrNull()

        fun resolveHomeWorkspace(root: File, target: File, home: File, managedRoot: File): WorkspaceTextEdit? =
            runCatching {
                val canonicalHome = home.canonicalFile
                if (root.canonicalFile != canonicalHome) return@runCatching null
                val destination = managedRoot.canonicalFile
                if (canonicalHome.resolve("workspaces").canonicalFile != destination) return@runCatching null
                val relative = root.toPath().normalize().relativize(target.toPath().normalize())
                if (!relative.startsWith("workspaces")) return@runCatching null
                resolve(destination, canonicalHome.resolve(relative.toString()))
            }.getOrNull()
    }

    private fun checkTarget() {
        if (root.canonicalFile != root || target.canonicalFile != target ||
            resolve(root, target) == null
        ) throw IOException("Workspace file is unavailable")
    }

    fun read(): String {
        checkTarget()
        val data = ByteArray((target.length() + 1).coerceAtMost(MAX_BYTES + 1L).toInt())
        val length = target.inputStream().use { input ->
            var offset = 0
            while (offset < data.size) {
                val count = input.read(data, offset, data.size - offset)
                if (count == -1) break
                offset += count
            }
            offset
        }
        if (length == data.size || (0 until length).any { data[it] == 0.toByte() }) {
            throw IOException("Invalid or changing text file")
        }
        return Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(data, 0, length)).toString()
    }

    fun save(expectedText: String, text: String) {
        val bytes = text.toByteArray(Charsets.UTF_8)
        if (bytes.size > MAX_BYTES) throw IOException("Text exceeds 1 MB")
        checkTarget()
        val path = target.toPath()
        val temp = Files.createTempFile(path.parent, ".dsh-edit-", ".tmp")
        try {
            Files.write(temp, bytes)
            runCatching { Files.setPosixFilePermissions(temp, Files.getPosixFilePermissions(path)) }
            if (read() != expectedText) throw WorkspaceTextChanged()
            Files.move(temp, path, ATOMIC_MOVE, REPLACE_EXISTING)
        } finally {
            Files.deleteIfExists(temp)
        }
    }
}

internal class WorkspaceTextChanged : IOException()
