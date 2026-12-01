package app.dsh.mobile

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.util.Log
import app.dsh.mobile.engine.ChatWiper
import app.dsh.mobile.engine.EngineConfig
import app.dsh.mobile.engine.EngineSupervisor
import app.dsh.mobile.engine.HomeResetter
import app.dsh.mobile.engine.PluginKillSwitch
import app.dsh.mobile.engine.RuntimeInstaller
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.attribute.BasicFileAttributes
import java.nio.file.attribute.FileTime
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.ZipFile

internal class NativeAdvancedMaintenance(private val activity: NativeChatActivity) {
    private val app get() = activity.application as DshApp
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var closed = false
    private var pendingClean: PendingClean? = null

    private data class PendingClean(val mode: HomeResetter.Mode, val result: MethodChannel.Result)

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in METHODS) return false
        if (closed) {
            result.error("advanced_closed", null, null)
            return true
        }
        val args = call.arguments as? Map<*, *>
        when (call.method) {
            "advancedMaintenanceListChats" -> background(result) { chats(ChatWiper.list(app)) }
            "advancedMaintenanceDeleteChats" -> {
                val ids = strings(args?.get("ids"))
                if (args?.get("confirm") != true || ids.isNullOrEmpty()) {
                    result.error("advanced_confirmation_required", null, null)
                } else if (reserveMutation(result)) {
                    background(result, mutation = true) { deleteChats(ids) }
                }
            }
            "advancedMaintenanceClean" -> {
                val mode = when (args?.get("mode")) {
                    "deep" -> HomeResetter.Mode.DEEP
                    "reset" -> HomeResetter.Mode.RESET
                    else -> null
                }
                if (mode == null || args?.get("confirm") != true ||
                    (mode == HomeResetter.Mode.RESET && args?.get("confirmation") != "RESET")
                ) {
                    result.error("advanced_confirmation_required", null, null)
                } else if (reserveMutation(result)) {
                    pickBackup(mode, result)
                }
            }
            "advancedMaintenancePluginStatus" -> background(result) { pluginStatus() }
            "advancedMaintenanceSetPlugins" -> {
                val disable = args?.get("disable") as? Boolean
                val packages = strings(args?.get("packages"))
                if (args?.get("confirm") != true || disable == null || packages.isNullOrEmpty()) {
                    result.error("advanced_confirmation_required", null, null)
                } else if (reserveMutation(result)) {
                    background(result, mutation = true) { setPlugins(disable, packages) }
                }
            }
        }
        return true
    }

    private fun strings(value: Any?): Set<String>? {
        val list = value as? List<*> ?: return null
        if (list.any { it !is String || it.isBlank() }) return null
        return list.filterIsInstance<String>().toSet()
    }

    private fun chats(snapshot: ChatWiper.Snapshot): List<Map<String, Any>> =
        snapshot.items.map { item ->
            mapOf(
                "id" to item.sessionId,
                "title" to item.title,
                "cwd" to item.cwd,
                "archived" to item.archived,
                "missing" to (item.file == null),
            )
        }

    private fun deleteChats(ids: Set<String>): Map<String, Any> = withStoppedEngine {
        val before = ChatWiper.list(app)
        if (!before.items.mapTo(HashSet()) { it.sessionId }.containsAll(ids)) {
            throw Failure("advanced_chats_changed")
        }
        requireOpen()
        ChatWiper.delete(app, ids)
        val after = ChatWiper.list(app)
        val unremoved = after.items.count { it.sessionId in ids }
        // The backend count may include several registry references to one chat.
        mapOf("removed" to (ids.size - unremoved), "remaining" to chats(after))
    }

    @Suppress("DEPRECATION")
    private fun pickBackup(mode: HomeResetter.Mode, result: MethodChannel.Result) {
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val tag = if (mode == HomeResetter.Mode.DEEP) "clean" else "reset"
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/zip")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            .putExtra(Intent.EXTRA_TITLE, "dsh-home-before-$tag-$stamp.zip")
        pendingClean = PendingClean(mode, result)
        try {
            activity.startActivityForResult(intent, REQUEST_HOME_BACKUP)
        } catch (error: Exception) {
            pendingClean = null
            mutating.set(false)
            Log.w(TAG, "Unable to open the backup picker", error)
            result.error("advanced_picker_unavailable", null, null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_HOME_BACKUP) return false
        val pending = pendingClean ?: return true
        pendingClean = null
        val target = data?.data
        if (resultCode != Activity.RESULT_OK) {
            mutating.set(false)
            pending.result.success(mapOf("status" to "cancelled"))
        } else if (target?.scheme != "content") {
            mutating.set(false)
            pending.result.error("advanced_picker_unavailable", null, null)
        } else {
            background(pending.result, mutation = true) { clean(pending.mode, target) }
        }
        return true
    }

    private fun clean(mode: HomeResetter.Mode, target: Uri): Map<String, Any> = withStoppedEngine {
        try {
            saveVerifiedBackup(target)
        } catch (error: Exception) {
            throw Failure("advanced_backup_failed", error)
        }
        requireOpen()
        val result = HomeResetter.run(app, mode)
        mapOf(
            "status" to if (result.ok) "done" else "partial",
            "removedEntries" to result.removedEntries,
            "removedBytes" to result.removedBytes,
            "failures" to result.failures,
        )
    }

    private fun saveVerifiedBackup(target: Uri) {
        val root = EngineConfig.dshHome(app)
        val expected = backupEntries(root)
        val staged = File.createTempFile("advanced-home-", ".zip", app.cacheDir)
        try {
            HomeResetter.backupTo(app, staged.outputStream())
            verifyArchive(staged, expected)
            requireOpen()
            val resolver = app.contentResolver
            checkNotNull(resolver.openOutputStream(target, "wt")).use { output ->
                staged.inputStream().use { it.copyTo(output) }
            }
            val local = staged.inputStream().use(::digest)
            val saved = checkNotNull(resolver.openInputStream(target)).use(::digest)
            check(MessageDigest.isEqual(local, saved)) { "Saved backup differs from the verified ZIP" }
            check(backupEntries(root) == expected) { "Backup sources changed during export" }
        } finally {
            staged.delete()
        }
    }

    private data class BackupFile(val path: File, val size: Long, val modified: FileTime)

    private fun backupEntries(root: File): Map<String, BackupFile?> {
        val entries = LinkedHashMap<String, BackupFile?>()
        val ancestors = HashSet<File>()
        fun visit(file: File, path: String, depth: Int) {
            requireOpen()
            check(depth <= 128) { "Backup directory is too deeply nested" }
            val real = file.canonicalFile
            val attributes = Files.readAttributes(real.toPath(), BasicFileAttributes::class.java)
            when {
                attributes.isDirectory -> {
                    check(ancestors.add(real)) { "Backup directory contains a symbolic link cycle" }
                    entries["$path/"] = null
                    for (child in checkNotNull(real.listFiles())) visit(child, "$path/${child.name}", depth + 1)
                    ancestors.remove(real)
                }
                attributes.isRegularFile -> entries[path] =
                    BackupFile(real, attributes.size(), attributes.lastModifiedTime())
                else -> error("Backup contains an unsupported entry")
            }
        }
        for (file in checkNotNull(root.listFiles())) {
            if (HomeResetter.backupIncludes(file.name)) visit(file, file.name, 0)
        }
        return entries
    }

    private fun verifyArchive(staged: File, expected: Map<String, BackupFile?>) {
        // HomeResetter logs entry-level read failures, so a closed ZIP alone is insufficient.
        ZipFile(staged).use { zip ->
            val seen = HashSet<String>()
            for (entry in zip.entries()) {
                requireOpen()
                check(seen.add(entry.name) && entry.name in expected) { "Unexpected ZIP entry" }
                val source = expected[entry.name]
                if (source == null) {
                    check(entry.isDirectory && entry.size == 0L) { "Invalid ZIP directory" }
                } else {
                    check(!entry.isDirectory && entry.size == source.size) { "Incomplete ZIP entry" }
                    val written = zip.getInputStream(entry).use(::digest)
                    val original = source.path.inputStream().use(::digest)
                    check(MessageDigest.isEqual(written, original)) { "ZIP entry does not match its source" }
                }
            }
            check(seen == expected.keys) { "Missing ZIP entries" }
        }
    }

    private fun digest(input: InputStream): ByteArray {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        while (true) {
            requireOpen()
            val count = input.read(buffer)
            if (count < 0) return digest.digest()
            digest.update(buffer, 0, count)
        }
    }

    private fun <T> withStoppedEngine(operation: () -> T): T {
        if (RuntimeInstaller.installing) throw Failure("advanced_busy")
        val supervisor = app.supervisor
        val state = supervisor.state.value
        val resume = state is EngineSupervisor.State.Healthy || state is EngineSupervisor.State.SafeMode ||
            state is EngineSupervisor.State.Backoff
        var stopped = false
        try {
            return supervisor.withStoppedEngineForMaintenance {
                stopped = true
                requireOpen()
                if (RuntimeInstaller.installing) throw Failure("advanced_busy")
                operation()
            }
        } finally {
            if (stopped && resume && !supervisor.isUserStopped()) supervisor.start(app.appScope)
        }
    }

    private fun pluginStatus(): Map<String, Any> {
        val status = PluginKillSwitch.status(app)
        return mapOf(
            "active" to status.active,
            "restoring" to PluginKillSwitch.isRestoring(app),
            "packages" to if (status.active) status.disabled else status.thirdParty,
        )
    }

    private fun setPlugins(disable: Boolean, packages: Set<String>): Map<String, Boolean> {
        val supervisor = app.supervisor
        val state = supervisor.state.value
        if (RuntimeInstaller.installing || state == EngineSupervisor.State.Installing ||
            state == EngineSupervisor.State.Starting || state is EngineSupervisor.State.Backoff
        ) throw Failure("advanced_busy")
        val status = PluginKillSwitch.status(app)
        val affected = if (status.active) status.disabled else status.thirdParty
        if (PluginKillSwitch.isRestoring(app) || status.active == disable || affected.toSet() != packages) {
            throw Failure("advanced_plugins_changed")
        }
        requireOpen()
        val outcome = if (disable) PluginKillSwitch.requestDisable(app, "maintenance") else PluginKillSwitch.requestEnable(app)
        if (!outcome.ok) throw Failure("advanced_plugin_failed", IllegalStateException(outcome.message))
        when (state) {
            EngineSupervisor.State.Idle, EngineSupervisor.State.Stopped -> supervisor.start(app.appScope)
            else -> supervisor.restart()
        }
        return mapOf("restartRequested" to true)
    }

    private fun requireOpen() {
        if (closed) throw Failure("advanced_closed")
    }

    private fun reserveMutation(result: MethodChannel.Result): Boolean {
        if (mutating.compareAndSet(false, true)) return true
        result.error("advanced_busy", null, null)
        return false
    }

    private fun background(
        result: MethodChannel.Result,
        mutation: Boolean = false,
        operation: () -> Any,
    ) {
        try {
            io.execute {
                val response = try {
                    runCatching {
                        requireOpen()
                        operation()
                    }
                } finally {
                    if (mutation) mutating.set(false)
                }
                activity.runOnUiThread {
                    if (closed) return@runOnUiThread
                    response.fold(result::success) { error ->
                        val code = when (error) {
                            is Failure -> error.code
                            is EngineSupervisor.MaintenanceStopException ->
                                if (error.busy) "advanced_busy" else "advanced_stop_failed"
                            else -> "advanced_operation_failed"
                        }
                        Log.w(TAG, code, error)
                        result.error(code, null, null)
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            if (mutation) mutating.set(false)
            result.error("advanced_closed", null, null)
        }
    }

    fun close() {
        closed = true
        if (pendingClean != null) {
            pendingClean = null
            mutating.set(false)
        }
        io.shutdown()
    }

    private class Failure(val code: String, cause: Throwable? = null) : Exception(code, cause)

    private companion object {
        const val TAG = "AdvancedMaintenance"
        const val REQUEST_HOME_BACKUP = 5082
        val mutating = AtomicBoolean()
        val METHODS = setOf(
            "advancedMaintenanceListChats", "advancedMaintenanceDeleteChats", "advancedMaintenanceClean",
            "advancedMaintenancePluginStatus", "advancedMaintenanceSetPlugins",
        )
    }
}
