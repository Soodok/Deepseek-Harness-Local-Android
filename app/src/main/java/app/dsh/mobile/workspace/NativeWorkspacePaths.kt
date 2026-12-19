package app.dsh.mobile.workspace

import java.io.File
import java.nio.file.Files
import java.util.UUID

/** Directory selection never grants additional OS or engine permissions. */
class NativeWorkspacePaths(private val privateRoot: File) {
    fun listPrivate(path: String = privateRoot.path): List<File> {
        val dir = privateDirectory(path, probe = false)
        val files = dir.listFiles() ?: error("Could not list the app-private directory")
        return files.filter { candidate ->
            runCatching { privateDirectory(candidate.path, probe = false) }.isSuccess
        }.sortedBy { it.name.lowercase() }
    }

    fun selectPrivate(path: String): File = privateDirectory(path, probe = true)

    /** Only app-owned selections are revalidated here; legacy Host paths keep their existing contract. */
    fun validateRegistered(path: String, hasSharedRecord: Boolean, sharedUri: String?,
        validateShared: (String, String) -> Unit): Boolean {
        if (hasSharedRecord) {
            require(!sharedUri.isNullOrBlank()) { "The system directory grant record is no longer valid. Select it again." }
            validateShared(path, sharedUri)
        } else if (isPrivateWorkspacePath(path)) {
            selectPrivate(path)
        }
        return true
    }

    private fun isPrivateWorkspacePath(path: String): Boolean {
        if (!File(path).isAbsolute) return false
        val raw = File(path).absoluteFile.toPath().normalize().toFile()
        val base = privateRoot.absoluteFile.toPath().normalize().toFile()
        return inside(base, raw) || inside(privateRoot.canonicalFile, raw.canonicalFile)
    }

    fun createPrivate(parentPath: String, name: String): File {
        require(name.isNotBlank() && name.trim() == name && name.length <= 128 &&
            name != "." && name != ".." && name.none { it == '/' || it == '\\' || it.code < 32 || it.code == 127 }) {
            "Enter a valid folder name without path separators"
        }
        val parent = privateDirectory(parentPath, probe = true)
        val target = File(parent, name)
        require(!Files.exists(target.toPath(), java.nio.file.LinkOption.NOFOLLOW_LINKS)) { "A folder with the same name already exists" }
        check(target.mkdir()) { "Could not create the app-private folder" }
        return privateDirectory(target.path, probe = true)
    }

    private fun privateDirectory(path: String, probe: Boolean): File {
        require(path.isNotBlank() && File(path).isAbsolute && path.none { it.code < 32 || it.code == 127 }) {
            "The directory must be an accessible absolute file path"
        }
        check(!Files.isSymbolicLink(privateRoot.toPath())) { "The app-private workspace root cannot be a symbolic link" }
        val base = privateRoot.canonicalFile
        val raw = File(path).absoluteFile.toPath().normalize().toFile()
        require(inside(base, raw) && !symlinkBelow(base, raw)) { "The directory is outside the app-private workspace" }
        val dir = raw.canonicalFile
        require(inside(base, dir) && dir.isDirectory) { "The selected app-private directory does not exist or is unreachable" }
        check(dir.list() != null && (!probe || isDirUsable(dir))) { "The selected app-private directory is not readable/writable" }
        return dir
    }

    companion object {
        /** DocumentsContract tree IDs are decoded by Android before this method. */
        fun sharedDirectory(authority: String, documentId: String, storageRoot: File): File {
            require(authority == "com.android.externalstorage.documents") {
                "This document provider exposes only a URI and cannot be accessed directly by the engine. Choose phone internal shared storage."
            }
            require(documentId.startsWith("primary:")) { "The engine cannot resolve the real file path of this storage volume" }
            val relative = documentId.removePrefix("primary:")
            val parts = relative.split('/')
            require(relative.isNotEmpty() && parts.none { it.isEmpty() || it == "." || it == ".." ||
                it.any { c -> c == '\\' || c.code < 32 || c.code == 127 } }) { "Invalid shared directory document ID" }
            require(parts.first().lowercase() != "android") { "Cannot use another app's Android sandbox directory" }
            val base = storageRoot.canonicalFile
            val raw = File(base, relative)
            require(inside(base, raw) && !symlinkBelow(base, raw)) { "Shared directory escapes the storage boundary" }
            val dir = raw.canonicalFile
            require(inside(base, dir) && dir.isDirectory) { "The selected shared directory does not exist or is unreachable" }
            check(isDirUsable(dir)) { "The system granted this URI, but the engine cannot directly read/write the directory" }
            return dir
        }

        fun isDirUsable(dir: File): Boolean = runCatching {
            check(dir.isDirectory && dir.list() != null)
            val probe = File(dir, ".dsh-workspace-probe-" + UUID.randomUUID())
            try {
                java.io.FileOutputStream(probe).use { out -> out.write(byteArrayOf(68, 83, 72)); out.fd.sync() }
                check(probe.readBytes().contentEquals(byteArrayOf(68, 83, 72)))
                check(dir.list()?.contains(probe.name) == true)
            } finally {
                check(!probe.exists() || probe.delete()) { "Could not clean up the workspace probe file" }
            }
            true
        }.getOrDefault(false)

        private fun inside(base: File, child: File): Boolean =
            child.path == base.path || child.path.startsWith(base.path + File.separator)

        private fun symlinkBelow(base: File, child: File): Boolean {
            if (Files.isSymbolicLink(base.toPath())) return true
            var cursor = child
            while (cursor.path != base.path) {
                if (Files.isSymbolicLink(cursor.toPath())) return true
                cursor = cursor.parentFile ?: return true
            }
            return false
        }
    }
}

/** Activity-local selection identity; no grant or preference is written by choosing alone. */
internal class NativeWorkspaceSelections {
    data class Choice(val domain: String, val generation: String, val path: String,
        val kind: String, val uri: String? = null, val persistable: Boolean = false)

    private var ticket = 0L
    private var selected: Choice? = null
    private var closed = false

    @Synchronized fun begin(): Long {
        check(!closed) { "Directory selection is closed" }
        selected = null
        return ++ticket
    }

    @Synchronized fun select(request: Long, choice: Choice): Choice {
        check(!closed && request == ticket) { "Directory selection changed. Select again." }
        selected = choice
        return choice
    }

    @Synchronized fun matching(domain: String, generation: String, path: String,
        kind: String, uri: String?): Choice? = selected?.takeIf {
        !closed && it.domain == domain && it.generation == generation &&
            it.path == path && it.kind == kind && it.uri == uri
    }

    @Synchronized fun commit(choice: Choice, isCurrent: () -> Boolean,
        write: (() -> Unit) -> Unit, rollback: () -> Unit) {
        fun guard() {
            check(!closed && selected === choice && isCurrent()) { "The local engine or directory selection changed. Select again." }
        }
        guard()
        try {
            write(::guard)
            guard()
        } catch (failure: Throwable) {
            runCatching { rollback() }.exceptionOrNull()?.let(failure::addSuppressed)
            throw failure
        }
    }

    @Synchronized fun close() {
        closed = true
        selected = null
        ticket++
    }
}

