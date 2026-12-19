package app.dsh.mobile.engine

import java.io.File
import java.io.IOException
import java.nio.file.Files

/**
 * One snapshot per operation. The first restored file can change EngineConfig.workspaces(),
 * so never ask it to choose a directory again in the middle of an import.
 */
internal class BackupLayout(
    home: File,
    storage: File,
    appExternal: File?,
    activeWorkspaceRoot: File,
) {
    companion object {
        const val REGISTRY = "storages/workspace.json"
        const val DEFAULT = "deepseek-harness/default-workspace"
        const val DOWNLOAD = "Download/DSH MOBILE"
        private val drive = Regex("^[A-Za-z]:")
    }

    private val home = home.canonicalFile
    private val storageRoot = storage.canonicalFile
    private val externalRoots = listOfNotNull(
        File(storageRoot, "Documents/dshdata"),
        appExternal?.canonicalFile?.resolve("dshdata"),
    )
    val sessions = managedRoot("sessions")
    val workspaces = managedRoot("workspaces")

    // WebView downloads also live in DSH MOBILE. Only the default project belongs in the ZIP.
    private val publicDefault = if (activeWorkspaceRoot == File(storage, DOWNLOAD)) {
        checked(File(storageRoot, "$DOWNLOAD/$DEFAULT"))
    } else null

    val registry: File get() = checked(File(home, REGISTRY))
    val exportRoots: Map<String, File> get() = mapOf(
        "sessions" to sessions,
        if (publicDefault != null) "workspaces/$DEFAULT" to publicDefault else "workspaces" to workspaces,
    )

    /** Only the two links installed by EngineConfig are allowed to cross the private boundary. */
    private fun managedRoot(name: String): File {
        val local = File(home, name)
        if (!Files.isSymbolicLink(local.toPath())) return checked(local)
        val target = local.canonicalFile
        if (!target.isDirectory || externalRoots.none { File(it, name) == target }) {
            throw IOException("Missing or untrusted backup root: $name")
        }
        return target
    }

    private fun checked(file: File): File {
        if (Files.isSymbolicLink(file.toPath()) || file.canonicalFile != file) {
            throw IOException("Unexpected symbolic link in backup path: $file")
        }
        return file
    }

    // When a legacy ZIP contains other projects keep the entire tree together, since DSH
    // switches back to the legacy root as soon as it has content.
    fun usePublicDefault(names: Sequence<String>): Boolean = publicDefault != null &&
        names.none { it.startsWith("workspaces/") && !it.startsWith("workspaces/$DEFAULT/") }

    fun resolveInside(name: String, usePublicDefault: Boolean): File? {
        if ('\u0000' in name || '\\' in name) return null
        if (name == REGISTRY) return registry
        val prefix = when {
            name.startsWith("sessions/") -> "sessions/"
            usePublicDefault && name.startsWith("workspaces/$DEFAULT/") -> "workspaces/$DEFAULT/"
            name.startsWith("workspaces/") -> "workspaces/"
            else -> return null
        }
        val root = when (prefix) {
            "sessions/" -> sessions
            "workspaces/" -> workspaces
            else -> publicDefault ?: return null
        }
        val relative = name.substring(prefix.length)
        if (relative.isEmpty() || drive.containsMatchIn(relative)) return null
        var dest = root
        for (part in relative.split('/')) {
            if (part.isEmpty() || part == "." || part == "..") return null
            dest = File(dest, part)
            // canonicalFile alone does not identify dangling links.
            if (Files.isSymbolicLink(dest.toPath())) return null
        }
        return dest.takeIf { it.canonicalFile == it }
    }
}
