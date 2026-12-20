package app.dsh.mobile.engine

import android.content.Context
import android.os.Environment
import android.provider.DocumentsContract
import java.io.File

/** Device permissions are local authority. Never restore a URI grant from a ZIP. */
internal class BackupWorkspaceGrants(
    val valid: Set<String> = emptySet(),
    val expired: Set<String> = emptySet(),
) {
    companion object {
        fun read(ctx: Context, storage: File): BackupWorkspaceGrants {
            val saved = ctx.getSharedPreferences("native_workspace_directories", Context.MODE_PRIVATE).all
            if (saved.isEmpty()) return BackupWorkspaceGrants()
            val granted = ctx.contentResolver.persistedUriPermissions
                .filter { it.isReadPermission && it.isWritePermission }.associateBy { it.uri.toString() }
            val valid = saved.keys.filterTo(mutableSetOf()) { path ->
                val uri = granted[saved[path] as? String ?: return@filterTo false]?.uri ?: return@filterTo false
                if (uri.scheme != "content" || uri.authority != "com.android.externalstorage.documents" ||
                    !DocumentsContract.isTreeUri(uri)) return@filterTo false
                val id = runCatching { DocumentsContract.getTreeDocumentId(uri) }.getOrNull() ?: return@filterTo false
                // Match the exact primary-volume selection remembered by NativeWorkspaceBridge.
                // No probe writes, including when the engine has broad file access.
                id.startsWith("primary:") &&
                    File(storage.canonicalFile, id.removePrefix("primary:")).path == path &&
                    File(path).let { it.isDirectory && it.canRead() && it.canWrite() && it.canonicalPath == path } &&
                    (android.os.Build.VERSION.SDK_INT < 30 || Environment.isExternalStorageManager())
            }
            return BackupWorkspaceGrants(valid, saved.keys - valid)
        }
    }
}
