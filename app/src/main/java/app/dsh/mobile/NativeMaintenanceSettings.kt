package app.dsh.mobile

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.provider.DocumentsContract
import android.os.SystemClock
import app.dsh.mobile.engine.BackupLimits
import app.dsh.mobile.engine.BackupSizeException
import app.dsh.mobile.engine.ChatImportLayer
import app.dsh.mobile.engine.ChatRecovery
import app.dsh.mobile.engine.DataExport
import app.dsh.mobile.engine.EngineConfig
import app.dsh.mobile.engine.OpenBridge
import app.dsh.mobile.engine.RepoConfig
import app.dsh.mobile.engine.WorkspaceExportRequest
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import org.json.JSONObject

internal class NativeMaintenanceSettings(private val activity: NativeChatActivity) {
    private val app get() = activity.application as DshApp
    private val io = Executors.newSingleThreadExecutor()
    private val workspacePicker = WorkspaceExportPicker(activity)
    private data class PendingPick(
        val action: String,
        val result: MethodChannel.Result,
        val selected: WorkspaceExportRequest? = null,
    )
    private var picker: PendingPick? = null
    private var recovery: List<ChatRecovery.Orphan>? = null
    private var versionTaps = 0
    private var firstVersionTap = 0L
    private val launcherIcon: ByteArray? by lazy { readLauncherIcon() }
    @Volatile private var progress: Map<String, Int>? = null

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "diagnosticsLog" -> background(result) {
                val file = logFile(call)
                val tail = if (!file.isFile) "" else RandomAccessFile(file, "r").use { stream ->
                    val size = stream.length()
                    val count = minOf(size, 256L * 1024).toInt()
                    val bytes = ByteArray(count)
                    stream.seek(size - count)
                    stream.readFully(bytes)
                    bytes.toString(Charsets.UTF_8)
                }
                mapOf("text" to tail, "size" to file.length(), "path" to file.absolutePath)
            }
            "diagnosticsShare" -> {
                val file = logFile(call)
                background(result, onSuccess = { copy ->
                    val staged = copy as? File
                    result.success(staged != null && OpenBridge(activity).share(staged.absolutePath, "text/plain"))
                }) {
                    if (!file.isFile) null else File(activity.cacheDir, "shared/${file.name}").also {
                        it.parentFile?.mkdirs()
                        file.copyTo(it, overwrite = true)
                    }
                }
            }
            "backupInfo" -> background(result) {
                mapOf(
                    "configurations" to listOf("workspace", "plugins").filter { configFile(it).isFile },
                    "workspacePath" to EngineConfig.workspaces(activity).absolutePath,
                    "chatImportAvailable" to File(EngineConfig.engineRoot(activity), ChatImportLayer.PLUGIN_ENTRY).isFile,
                    "chatImportEnabled" to DshApp.chatImportEnabled(activity),
                )
            }
            "backupPick" -> pick(call.argument<String>("action"), result)
            "backupProgress" -> result.success(progress)
            "backupScan" -> background(result) {
                recovery = null
                val orphans = ChatRecovery.scan(activity).orphans
                recovery = orphans
                orphans.size
            }
            "backupRecover" -> background(result) {
                val orphans = checkNotNull(recovery)
                recovery = null
                if (orphans.isEmpty()) 0 else withEngineStopped { ChatRecovery.recover(activity, orphans) }
            }
            "backupReadConfig" -> background(result) { readConfig(configFile(call.argument<String>("id"))) }
            "backupConfigPath" -> background(result) { configFile(call.argument<String>("id")).absolutePath }
            "backupWriteConfig" -> background(result) {
                val file = configFile(call.argument<String>("id"))
                val original = checkNotNull(call.argument<String>("original"))
                val text = checkNotNull(call.argument<String>("text"))
                require(text.toByteArray(Charsets.UTF_8).size <= MAX_CONFIG_BYTES)
                JSONObject(text)
                withEngineStopped {
                    check(readConfig(file) == original) { "Configuration changed. Reload it before saving." }
                    val temp = File.createTempFile(".dsh-config-", ".tmp", file.parentFile)
                    try {
                        temp.writeText(text, Charsets.UTF_8)
                        Files.setPosixFilePermissions(temp.toPath(), Files.getPosixFilePermissions(file.toPath()))
                        Files.copy(file.toPath(), File(file.parentFile, ".${file.name}.dsh-backup").toPath(),
                            StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.COPY_ATTRIBUTES)
                        Files.move(temp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
                    } finally {
                        temp.delete()
                    }
                }
                true
            }
            "backupSetChatImport" -> background(result) {
                val enabled = checkNotNull(call.argument<Boolean>("enabled"))
                check(File(EngineConfig.engineRoot(activity), ChatImportLayer.PLUGIN_ENTRY).isFile)
                val previous = DshApp.chatImportEnabled(activity)
                DshApp.setChatImportEnabled(activity, enabled)
                try {
                    EngineConfig.ensureChatImportLayer(activity)
                } catch (error: Exception) {
                    DshApp.setChatImportEnabled(activity, previous)
                    throw error
                }
                DshApp.chatImportEnabled(activity)
            }
            "backupRestart" -> {
                app.supervisor.restart()
                result.success(true)
            }
            "aboutInfo" -> result.success(mapOf(
                "version" to activity.packageManager.getPackageInfo(activity.packageName, 0).versionName,
                "launcherIcon" to launcherIcon,
                "repository" to RepoConfig.REPO,
                "fork" to RepoConfig.IS_FORK,
                "qq" to activity.getString(R.string.about_qq_group_id),
                "telegram" to activity.getString(R.string.about_telegram_url),
                "reportDisabled" to ReportConsentGate.permanentlyDisabled(activity),
                "developerEnabled" to DeveloperModePrefs.isEnabled(activity),
                "contributors" to RepoCredits.CONTRIBUTORS.toList(),
                "projects" to RepoCredits.REPOS.map {
                    mapOf("name" to it.name, "url" to it.url, "category" to it.category.name.lowercase())
                },
            ))
            "aboutSetReportDisabled" -> {
                val disabled = call.argument<Boolean>("disabled") ?: return false
                ReportConsentGate.setPermanentlyDisabled(activity, disabled)
                result.success(ReportConsentGate.permanentlyDisabled(activity))
            }
            "aboutTapVersion" -> {
                val now = SystemClock.elapsedRealtime()
                if (now - firstVersionTap > 5_000L) versionTaps = 0
                if (versionTaps == 0) firstVersionTap = now
                val unlocked = !DeveloperModePrefs.isEnabled(activity) && ++versionTaps >= 7
                if (unlocked) DeveloperModePrefs.setEnabled(activity, true)
                result.success(unlocked)
            }
            "aboutOpenQq" -> result.success(runCatching {
                activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(
                    "mqqapi://card/show_pslcard?src_type=internal&version=1&card_type=group&uin=1128769016",
                )))
            }.isSuccess)
            else -> return false
        }
        return true
    }

    private fun readLauncherIcon(): ByteArray? = runCatching {
        val icon = activity.getDrawable(activity.applicationInfo.icon) ?: return null
        val size = 240
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        try {
            icon.setBounds(0, 0, size, size)
            icon.draw(Canvas(bitmap))
            ByteArrayOutputStream().use { output ->
                check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, output))
                output.toByteArray()
            }
        } finally {
            bitmap.recycle()
        }
    }.getOrNull()

    private fun logFile(call: MethodCall): File {
        val name = when (call.argument<String>("id")) {
            "engine" -> "engine.log"
            "boot" -> "boot.log"
            else -> error("Unknown log")
        }
        return File(EngineConfig.engineRoot(activity), name)
    }

    private fun configFile(id: String?): File {
        val relative = when (id) {
            "workspace" -> "storages/workspace.json"
            "plugins" -> "profiles/web/package.json"
            else -> error("Unknown configuration")
        }
        val home = EngineConfig.dshHome(activity).canonicalFile
        val file = File(home, relative)
        check(file.absoluteFile == file.canonicalFile) { "Configuration link is not supported" }
        return file
    }

    private fun readConfig(file: File): String {
        check(file.isFile && file.length() <= MAX_CONFIG_BYTES) { "Configuration unavailable" }
        val bytes = file.inputStream().use { input ->
            val buffer = ByteArray(MAX_CONFIG_BYTES + 1)
            var count = 0
            while (count < buffer.size) {
                val read = input.read(buffer, count, buffer.size - count)
                if (read < 0) break
                count += read
            }
            check(count <= MAX_CONFIG_BYTES) { "Configuration exceeds the editing limit" }
            buffer.copyOf(count)
        }
        return Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString()
    }

    private fun <T> withEngineStopped(operation: () -> T): T {
        val supervisor = app.supervisor
        val resume = !supervisor.isUserStopped()
        var stopped = false
        try {
            return supervisor.withStoppedEngineForMaintenance {
                stopped = true
                operation()
            }
        } finally {
            if (stopped && resume) supervisor.start(app.appScope)
        }
    }

    @Suppress("DEPRECATION")
    private fun pick(action: String?, result: MethodChannel.Result) {
        if (action !in setOf("export", "import") || picker != null || workspacePicker.busy) {
            result.error("backup_unavailable", null, null)
            return
        }
        checkNotNull(action)
        picker = PendingPick(action, result)
        fun launch(selected: WorkspaceExportRequest?) {
            val intent = Intent(if (action == "export") Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType("application/zip")
            if (action == "export") {
                val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
                intent.putExtra(Intent.EXTRA_TITLE, "dsh-backup-$stamp.zip")
            }
            picker = PendingPick(action, result, selected)
            runCatching { activity.startActivityForResult(intent, REQUEST_BACKUP) }.onFailure {
                picker = null
                result.error("backup_picker", null, null)
            }
        }
        if (action == "export") {
            workspacePicker.show(
                onFailure = { error ->
                    picker = null
                    result.error("settings_operation_failed", error.message, null)
                },
                onCancel = {
                    picker = null
                    result.success(mapOf("status" to "cancelled"))
                },
                onConfirm = ::launch,
            )
        } else {
            launch(null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_BACKUP) return false
        val (action, result, selected) = picker ?: return true
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || (action == "export" && selected == null)) {
            picker = null
            result.success(mapOf("status" to "cancelled"))
            return true
        }
        background(result, finished = { picker = null }) {
            progress = mapOf("done" to 0, "total" to 0)
            try {
                if (action == "export") export(uri, checkNotNull(selected)) else restore(uri)
            } finally {
                progress = null
            }
        }
        return true
    }

    private fun export(uri: Uri, selected: WorkspaceExportRequest): Map<String, Any> = try {
        val summary = DataExport.exportDocument(activity, uri, selected, ::updateProgress)
        mapOf("status" to "done", "sessions" to summary.sessionFiles, "workspaces" to summary.workspaceFiles,
            "attachmentFiles" to summary.attachmentFiles, "titleFiles" to summary.titleFiles,
            "registry" to summary.hasRegistry, "preferences" to summary.preferenceCount)
    } catch (error: Exception) {
        runCatching { DocumentsContract.deleteDocument(activity.contentResolver, uri) }
        throw error
    }

    private fun restore(uri: Uri): Map<String, Any> {
        val temp = File.createTempFile("restore-", ".zip", activity.cacheDir)
        try {
            checkNotNull(activity.contentResolver.openInputStream(uri)).use { input ->
                BackupLimits.cache(input, temp)
            }
            val summary = withEngineStopped { DataExport.import(activity, temp, ::updateProgress) }
            return mapOf("status" to "done", "sessions" to summary.sessionFiles, "workspaces" to summary.workspaceFiles,
                "attachmentFiles" to summary.attachmentFiles, "titleFiles" to summary.titleFiles,
                "kept" to summary.overwritten, "preferences" to summary.preferenceCount,
                "registryChanged" to summary.registryChanged, "skipped" to summary.skipped.size)
        } finally {
            temp.delete()
        }
    }

    private fun updateProgress(done: Int, total: Int) {
        progress = mapOf("done" to done, "total" to total)
    }

    private fun background(
        result: MethodChannel.Result,
        onSuccess: (Any?) -> Unit = result::success,
        finished: () -> Unit = {},
        operation: () -> Any?,
    ) {
        io.execute {
            val response = runCatching(operation)
            activity.runOnUiThread {
                finished()
                response.fold(onSuccess) { error ->
                    val message = (error as? BackupSizeException)?.reason ?: error.message
                    result.error("settings_operation_failed", message, null)
                }
            }
        }
    }

    fun close() {
        workspacePicker.close()
        picker = null
        io.shutdown()
    }

    private companion object {
        const val REQUEST_BACKUP = 5081
        const val MAX_CONFIG_BYTES = 1_000_000
    }
}
