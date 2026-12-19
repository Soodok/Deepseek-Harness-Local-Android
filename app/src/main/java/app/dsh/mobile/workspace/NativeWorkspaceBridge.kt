package app.dsh.mobile.workspace

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import app.dsh.mobile.engine.NativeWorkspaceScope
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.file.Files
import java.util.concurrent.Executors

/** Local directory picker only; Host session/create remains the workspace registry authority. */
class NativeWorkspaceBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
    private val currentScope: () -> NativeWorkspaceScope?,
) {
    private val channel = MethodChannel(messenger, "app.dsh.mobile/native_workspace")
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var closed = false
    private data class PendingPick(val scope: NativeWorkspaceScope, val result: MethodChannel.Result, val ticket: Long)
    private var pending: PendingPick? = null
    private val selections = NativeWorkspaceSelections()
    private val preferences by lazy { activity.getSharedPreferences("native_workspace_directories", Activity.MODE_PRIVATE) }
    private val root get() = File(activity.filesDir, "native-workspaces")

    init { channel.setMethodCallHandler(::handle) }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val scope = currentScope()
        if (closed || scope == null || !scope.matches(call.argument("domain"), call.argument("generation"))) {
            result.error("workspace/scope-unknown", "The local engine changed. Reopen directory selection.", null)
            return
        }
        when (call.method) {
            "listPrivateWorkspaces" -> run(scope, result) {
                val base = privateRoot()
                val path = call.argument<String>("path") ?: base.path
                val selected = NativeWorkspacePaths(base).selectPrivate(path)
                receipt(scope) + mapOf("root" to base.path, "path" to selected.path,
                    "directories" to NativeWorkspacePaths(base).listPrivate(selected.path).map {
                        mapOf("path" to it.path, "name" to it.name)
                    })
            }
            "createPrivateWorkspace" -> choosePrivate(scope, result) {
                val base = privateRoot()
                val parent = call.argument<String>("parent") ?: base.path
                val name = call.argument<String>("name") ?: error("Folder name is empty")
                NativeWorkspacePaths(base).createPrivate(parent, name)
            }
            "selectPrivateWorkspace" -> choosePrivate(scope, result) {
                val path = call.argument<String>("path") ?: error("No directory selected")
                NativeWorkspacePaths(privateRoot()).selectPrivate(path)
            }
            "validateWorkspaceDirectory" -> run(scope, result) {
                val path = call.argument<String>("path") ?: error("No directory selected")
                when (call.argument<String>("kind")) {
                    "private" -> directory(scope, NativeWorkspacePaths(privateRoot()).selectPrivate(path), "private")
                    "shared" -> {
                        val uri = Uri.parse(call.argument<String>("uri") ?: error("The system directory grant is no longer valid"))
                        directory(scope, validateShared(scope, path, uri, allowTemporary = true), "shared", uri)
                    }
                    else -> error("Invalid directory type")
                }
            }
            "rememberWorkspaceDirectory" -> {
                val path = call.argument<String>("path").orEmpty()
                val kind = call.argument<String>("kind").orEmpty()
                val uri = call.argument<String>("uri")
                // Capture identity before IO: a later identical re-selection is still a different choice.
                val choice = selections.matching(scope.domain, scope.generation, path, kind, uri)
                if (choice == null) {
                    result.error("workspace/unreachable", "This directory was not selected in the current picker session. Select it again.", null)
                } else run(scope, result,
                    complete = { selected: NativeWorkspaceSelections.Choice -> remember(scope, selected) }) {
                    when (kind) {
                        "private" -> NativeWorkspacePaths(privateRoot()).selectPrivate(path)
                        "shared" -> validateShared(scope, path, Uri.parse(uri ?: error("The system directory grant is no longer valid")), allowTemporary = true)
                        else -> error("Invalid directory type")
                    }
                    choice
                }
            }
            "validateRegisteredWorkspaceDirectory" -> run(scope, result) {
                val path = call.argument<String>("path") ?: error("Workspace directory is empty")
                val hasRecord = preferences.contains(path)
                NativeWorkspacePaths(root).validateRegistered(path, hasRecord,
                    if (hasRecord) preferences.getString(path, null) else null) { registeredPath, uri ->
                    validateShared(scope, registeredPath, Uri.parse(uri), allowTemporary = false)
                }
            }
            "pickSharedWorkspace" -> {
                if (pending != null) {
                    result.error("workspace/busy", "The system directory picker is already open", null)
                    return
                }
                pending = PendingPick(scope, result, selections.begin())
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
                }
                @Suppress("DEPRECATION")
                val opened = runCatching { activity.startActivityForResult(intent, REQUEST_TREE) }
                if (opened.isFailure) {
                    pending = null
                    result.error("workspace/picker-unavailable", "The system directory picker is unavailable", null)
                }
            }

            else -> result.notImplemented()
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_TREE) return false
        val pick = pending ?: return true
        pending = null
        val scope = pick.scope
        val result = pick.result
        val uri = data?.data
        if (closed || currentScope() != scope) {
            result.error("workspace/scope-unknown", "The local engine changed. Select the directory again.", null)
            return true
        }
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return true
        }
        run(scope, result, complete = { choice: NativeWorkspaceSelections.Choice ->
            selections.select(pick.ticket, choice)
            directory(scope, File(choice.path), "shared", uri)
        }) {
            val flags = data.flags
            check((flags and REQUIRED_GRANTS) == REQUIRED_GRANTS && hasTemporaryGrant(uri)) { "The system did not grant read/write access to this directory" }
            // Keep only the Activity grant until Flutter confirms Host registration.
            val mapped = sharedDirectory(uri)
            NativeWorkspaceSelections.Choice(scope.domain, scope.generation, mapped.absolutePath, "shared",
                uri.toString(), (flags and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION) != 0)
        }
        return true
    }


    private fun sharedDirectory(uri: Uri): File {
        check(uri.scheme == "content" && DocumentsContract.isTreeUri(uri)) { "The system returned an invalid directory URI" }
        val directAccess = if (Build.VERSION.SDK_INT >= 30) Environment.isExternalStorageManager()
            else activity.checkSelfPermission(android.Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED &&
                activity.checkSelfPermission(android.Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        check(directAccess) { "The engine has no direct file access to shared storage. Grant storage permission in Permissions, or choose an app-private directory." }
        return try {
            NativeWorkspacePaths.sharedDirectory(uri.authority.orEmpty(),
                DocumentsContract.getTreeDocumentId(uri), Environment.getExternalStorageDirectory())
        } catch (failure: Exception) {
            throw IllegalStateException("Shared directory is unreachable: " + failure.message + ". Grant storage permission in Permissions, or choose an app-private directory.", failure)
        }
    }

    private fun hasTemporaryGrant(uri: Uri): Boolean = activity.checkUriPermission(uri,
        android.os.Process.myPid(), android.os.Process.myUid(), REQUIRED_GRANTS) == PackageManager.PERMISSION_GRANTED

    private fun persistedFlags(uri: Uri): Int = activity.contentResolver.persistedUriPermissions
        .filter { it.uri == uri }.fold(0) { flags, grant -> flags or
            (if (grant.isReadPermission) Intent.FLAG_GRANT_READ_URI_PERMISSION else 0) or
            (if (grant.isWritePermission) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0) }

    internal fun containsRegisteredSharedDirectory(scope: NativeWorkspaceScope, root: File): Boolean =
        preferences.all.any { (path, value) ->
            val uri = (value as? String)?.let(Uri::parse) ?: return@any false
            if (!root.toPath().startsWith(File(path).toPath())) return@any false
            runCatching {
                root.toPath().startsWith(
                    validateShared(scope, path, uri, allowTemporary = false).canonicalFile.toPath(),
                )
            }.getOrDefault(false)
        }

    private fun validateShared(scope: NativeWorkspaceScope, path: String, uri: Uri,
        allowTemporary: Boolean): File {
        val selected = selections.matching(scope.domain, scope.generation, path, "shared", uri.toString())
        val temporary = allowTemporary && selected != null && hasTemporaryGrant(uri)
        val remembered = preferences.contains(path) && preferences.getString(path, null) == uri.toString() &&
            (persistedFlags(uri) and REQUIRED_GRANTS) == REQUIRED_GRANTS
        check(temporary || remembered) { "The system directory grant expired. Select it again, grant storage permission in Permissions, or choose an app-private directory." }
        val mapped = sharedDirectory(uri)
        check(mapped.absolutePath == path) { "The shared directory path does not match the grant. Select it again." }
        return mapped
    }

    private fun choosePrivate(scope: NativeWorkspaceScope, result: MethodChannel.Result, action: () -> File) {
        val ticket = selections.begin()
        run(scope, result, complete = { choice: NativeWorkspaceSelections.Choice ->
            selections.select(ticket, choice)
            directory(scope, File(choice.path), "private")
        }) {
            val mapped = action()
            NativeWorkspaceSelections.Choice(scope.domain, scope.generation, mapped.absolutePath, "private")
        }
    }

    /** Called only after Flutter confirms both Host registration and the workspace stream. */
    private fun remember(scope: NativeWorkspaceScope, choice: NativeWorkspaceSelections.Choice): Boolean {
        val uri = choice.uri?.let(Uri::parse)
        val previous = if (uri != null) preferences.getString(choice.path, null) else null
        val addedFlags = if (uri != null) REQUIRED_GRANTS and persistedFlags(uri).inv() else 0
        var grantAttempted = false
        var recordAttempted = false
        selections.commit(choice, { !closed && currentScope() == scope }, { guard ->
            if (uri != null) {
                check(choice.kind == "shared" && hasTemporaryGrant(uri)) { "This system directory grant expired. Select it again." }
                check(sharedDirectory(uri).absolutePath == choice.path) { "The shared directory path does not match the grant. Select it again." }
                guard()
                if (addedFlags != 0) {
                    check(choice.persistable) { "The system did not provide a persistable directory grant. Select it again." }
                    grantAttempted = true
                    activity.contentResolver.takePersistableUriPermission(uri, REQUIRED_GRANTS)
                }
                guard()
                check((persistedFlags(uri) and REQUIRED_GRANTS) == REQUIRED_GRANTS) { "The system did not persist read/write access to the directory. Select it again." }
                guard()
                recordAttempted = true
                check(preferences.edit().putString(choice.path, uri.toString()).commit()) { "Could not save the workspace grant record. Try again." }
            }
        }, {
            try {
                if (recordAttempted) {
                    val editor = preferences.edit()
                    if (previous == null) editor.remove(choice.path) else editor.putString(choice.path, previous)
                    check(editor.commit()) { "Could not roll back the workspace grant record" }
                }
            } finally {
                if (grantAttempted && uri != null && addedFlags != 0) {
                    activity.contentResolver.releasePersistableUriPermission(uri, addedFlags)
                }
            }
        })
        return true
    }


    private fun privateRoot(): File {
        val target = root
        check(!Files.isSymbolicLink(target.toPath())) { "The app-private workspace root cannot be a symbolic link" }
        check(target.isDirectory || target.mkdir()) { "The app-private workspace root is unavailable" }
        check(target.canonicalFile.parentFile == activity.filesDir.canonicalFile) { "App-private workspace root is outside the expected boundary" }
        return target.canonicalFile
    }

    private fun directory(scope: NativeWorkspaceScope, mapped: File, kind: String, uri: Uri? = null): Map<String, Any> =
        receipt(scope) + mapOf("path" to mapped.absolutePath, "name" to mapped.name, "kind" to kind) +
            (uri?.let { mapOf("uri" to it.toString()) } ?: emptyMap())

    private fun receipt(scope: NativeWorkspaceScope): Map<String, Any> =
        mapOf("domain" to scope.domain, "generation" to scope.generation)

    private fun <T> run(scope: NativeWorkspaceScope, result: MethodChannel.Result,
        complete: (T) -> Any? = { it }, action: () -> T) {
        val queued = runCatching {
            io.execute {
                val value = runCatching {
                    check(!closed && currentScope() == scope) { "The local engine changed. Select the directory again." }
                    val answer = action()
                    check(!closed && currentScope() == scope) { "The local engine changed. Select the directory again." }
                    answer
                }
                main.post {
                    if (!closed) {
                        val delivered = value.mapCatching {
                            check(!closed && currentScope() == scope) { "The local engine changed. Select the directory again." }
                            complete(it)
                        }
                        delivered.fold(result::success) {
                            result.error("workspace/unreachable", it.message ?: "The selected directory is unreachable", null)
                        }
                    }
                }
            }
        }.isSuccess
        if (!queued) result.error("workspace/unavailable", "Directory service is closed. Try again.", null)
    }


    fun close() {
        if (closed) return
        closed = true
        selections.close()
        pending?.result?.error("workspace/cancelled", "Directory selection is closed", null)
        pending = null
        channel.setMethodCallHandler(null)
        io.shutdown()
    }

    companion object {
        const val REQUEST_TREE = 0x4457
        private const val REQUIRED_GRANTS = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    }
}
