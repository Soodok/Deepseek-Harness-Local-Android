package app.dsh.mobile

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import app.dsh.mobile.service.EngineService
import app.dsh.mobile.pet.PetLines
import app.dsh.mobile.pet.PetOverlayService
import app.dsh.mobile.pet.PetPack
import app.dsh.mobile.pet.PetPackDownloadBus
import app.dsh.mobile.pet.PetPackDownloadService
import app.dsh.mobile.pet.PetPackErrors
import app.dsh.mobile.pet.PetPackIndexClient
import app.dsh.mobile.pet.PetPackInstaller
import app.dsh.mobile.pet.PetPackPhase
import app.dsh.mobile.pet.PetPackSummary
import app.dsh.mobile.pet.PetPackTask
import app.dsh.mobile.pet.PetPluginDetector
import app.dsh.mobile.pet.PetPrefs
import app.dsh.mobile.pet.PetStatusBus
import app.dsh.mobile.pet.RemotePack
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.URI

/**
 * Flutter-facing desktop pet settings.
 *
 * The class owns business operations and file-picker continuations. The host
 * Activity only needs to forward method calls and activity results.
 */
@Suppress("DEPRECATION")
class NativePetSettings(private val activity: NativeChatActivity) {

    private enum class Picker(val code: Int) {
        PACK_IMPORT(6081),
        LINES_IMPORT(6082),
        LINES_EXPORT(6083),
    }

    private data class PendingPicker(
        val picker: Picker,
        val result: MethodChannel.Result,
    )

    private class PetFailure(val code: String, message: String) : Exception(message)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var pendingPicker: PendingPicker? = null
    private var remotePacks: Map<String, RemotePack> = emptyMap()
    @Volatile private var importProgress: Int? = null
    private var preparedPacks = false

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "petSettingsSnapshot" -> reply(result) { io { snapshot() } }
            "petListPacks" -> reply(result) {
                val prepare = !preparedPacks && !packBusy()
                val packs = io {
                    if (prepare) PetPack.ensureHeavy(activity)
                    PetPack.listInstalled(activity, withSizes = true).map(::packMap)
                }
                if (prepare) preparedPacks = true
                packs
            }
            "petSetEnabled" -> setEnabled(call, result)
            "petOpenOverlayPermission" -> reply(result) { openOverlayPermission() }
            "petRestartEngine" -> reply(result) {
                requireConfirmation(call)
                (activity.application as DshApp).supervisor.restart()
                true
            }
            "petSetSize" -> reply(result) {
                val size = number(call, "sizeDp")
                if (size !in PetPrefs.MIN_SIZE_DP.toLong()..PetPrefs.MAX_SIZE_DP.toLong()) {
                    fail("invalid", "Pet size is out of range")
                }
                PetPrefs.setSizeDp(activity, size.toInt())
                PetOverlayService.reload(activity)
                true
            }
            "petSetSound" -> reply(result) {
                PetPrefs.setSoundEnabled(activity, bool(call, "enabled"))
                true
            }
            "petShowTestBubble" -> reply(result) {
                if (!PetOverlayService.isRunning()) fail("not-running", "The desktop pet is not running")
                PetOverlayService.showTestBubble(activity.getString(R.string.pet_test_bubble_text))
                true
            }
            "petSelectPack" -> reply(result) {
                requirePackIdle()
                val id = installedPack(call)
                PetPrefs.setPackId(activity, id)
                PetOverlayService.reload(activity)
                true
            }
            "petDeletePack" -> reply(result) { deletePack(call) }
            "petSetIndexUrl" -> reply(result) { setIndexUrl(call) }
            "petFetchPacks" -> fetchPacks(result)
            "petDownloadPack" -> reply(result) { downloadPack(call) }
            "petCancelDownload" -> reply(result) {
                if (PetPackDownloadBus.state.value.phase != PetPackPhase.DOWNLOADING) {
                    fail("not-downloading", "There is no download to cancel")
                }
                PetPackDownloadBus.requestCancel()
                true
            }
            "petClearDownload" -> reply(result) {
                requirePackIdle()
                PetPackDownloadBus.clear()
                true
            }
            "petImportPack" -> openPackPicker(result)
            "petExportLines" -> exportLines(result)
            "petImportLines" -> importLines(call, result)
            "petListLines" -> reply(result) { io { listLines() } }
            "petReadLines" -> reply(result) { io { lineMap(validCategory(call)) } }
            "petSaveLines" -> reply(result) { io { saveLines(call) } }
            "petResetLines" -> reply(result) { io { resetLines(call) } }
            "petResetAllLines" -> reply(result) {
                requireConfirmation(call)
                io {
                    PetLines.resetAll(activity)
                    if (PetLines.dir(activity).exists()) fail("lines", "Could not restore all built-in lines")
                }
                true
            }
            else -> return false
        }
        return true
    }

    /**
     * Forward the host Activity's legacy result callback here before it calls
     * super. Returns true when this request belongs to a pet picker.
     */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        val picker = Picker.entries.firstOrNull { it.code == requestCode } ?: return false
        val pending = pendingPicker?.takeIf { it.picker == picker } ?: return true
        pendingPicker = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            pending.result.success(null)
            return true
        }
        when (pending.picker) {
            Picker.PACK_IMPORT -> importPack(uri, pending.result)
            Picker.LINES_IMPORT -> reply(pending.result) { io { importLinesFrom(uri) } }
            Picker.LINES_EXPORT -> reply(pending.result) { io { exportLinesTo(uri) } }
        }
        return true
    }

    fun close() {
        pendingPicker = null
        scope.cancel()
    }

    private fun snapshot(): Map<String, Any?> {
        val plugin = PetPluginDetector.detect(activity)
        val task = PetPackDownloadBus.state.value
        val status = PetStatusBus.state.value
        val size = PetPrefs.sizeDp(activity)
        val bridge = when {
            plugin.bridgeReady -> "ready"
            plugin.bridgeInstalled && !plugin.bridgeVersionOk -> "outdated"
            plugin.bridgeInstalled -> "disabled"
            plugin.webPetInstalled -> "web-only"
            else -> "missing"
        }
        return mapOf(
            "enabled" to PetPrefs.enabled(activity),
            "running" to PetOverlayService.isRunning(),
            "engineRunning" to EngineService.isRunning(),
            "permission" to Settings.canDrawOverlays(activity),
            "bridge" to bridge,
            "bridgeVersion" to plugin.bridgeVersion,
            "packReady" to PetPluginDetector.packReady(activity),
            "sizeDp" to size,
            "sizes" to (PetPrefs.SIZE_LEVELS.toList() + size).distinct().sorted(),
            "soundEnabled" to PetPrefs.soundEnabled(activity),
            "linesCount" to PetLines.totalCount(activity),
            "indexUrl" to PetPrefs.packIndexUrl(activity),
            "task" to (importProgress?.let {
                mapOf("phase" to "importing", "percent" to it)
            } ?: taskMap(task)),
            "status" to mapOf(
                "listening" to status.listening,
                "connected" to status.connected,
                "bridgeMissing" to status.bridgeMissing,
                "error" to status.lastError,
            ),
        )
    }

    private fun setEnabled(call: MethodCall, result: MethodChannel.Result) = reply(result) {
        if (!bool(call, "enabled")) {
            PetOverlayService.stop(activity)
        } else {
            if (!io { PetPluginDetector.canEnable(activity) }) {
                fail("gate", "Check that overlay permission, the bridge plugin and an animation pack are ready")
            }
            if (!PetOverlayService.isRunning()) {
                val wasEnabled = PetPrefs.enabled(activity)
                PetPrefs.setEnabled(activity, true)
                try {
                    PetOverlayService.start(activity)
                } catch (error: Exception) {
                    PetPrefs.setEnabled(activity, wasEnabled)
                    fail("start", "Could not start the desktop pet")
                }
            } else {
                PetPrefs.setEnabled(activity, true)
            }
        }
        true
    }

    private fun openOverlayPermission(): Boolean {
        activity.startActivity(
            Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:${activity.packageName}"),
            ),
        )
        return true
    }

    private fun packBusy(): Boolean =
        importProgress != null || PetPackDownloadBus.state.value.running

    private fun requirePackIdle() {
        if (packBusy()) fail("busy", "Wait for the current animation pack task to finish")
    }

    private fun installedPack(call: MethodCall): String {
        val id = text(call, "id")
        if (PetPrefs.safeId(id) != id || !PetPrefs.hasPack(activity, id)) {
            fail("pack", "Animation pack does not exist")
        }
        return id
    }

    private suspend fun deletePack(call: MethodCall): Boolean {
        requireConfirmation(call)
        requirePackIdle()
        val id = installedPack(call)
        val installedAt = number(call, "installedAt")
        io {
            if (PetPrefs.packDir(activity, id).lastModified() != installedAt) {
                fail("pack-changed", "The animation pack changed. Refresh and confirm again.")
            }
            if (!PetPrefs.removePack(activity, id)) fail("delete", "Could not delete the animation pack")
        }
        if (PetPrefs.packId(activity) == null) PetOverlayService.stop(activity)
        else PetOverlayService.reload(activity)
        return true
    }

    private fun setIndexUrl(call: MethodCall): Boolean {
        val url = text(call, "url").trim()
        if (url.isNotEmpty()) {
            val parsed = runCatching { URI(url) }.getOrNull()
            if (parsed?.host.isNullOrBlank() ||
                parsed?.scheme?.lowercase() !in listOf("http", "https") ||
                parsed?.rawUserInfo != null
            ) fail("index", "Enter a valid HTTP or HTTPS index URL")
        }
        PetPrefs.setPackIndexUrl(activity, url)
        remotePacks = emptyMap()
        return true
    }

    private fun fetchPacks(result: MethodChannel.Result) = reply(result) {
        val url = PetPrefs.packIndexUrl(activity)
        val index = io { PetPackIndexClient.fetch(activity, url) }
        if (url != PetPrefs.packIndexUrl(activity)) fail("index", "The index URL changed. Reload.")
        remotePacks = index.packs.associateBy { it.id }
        index.packs.map(::remotePackMap)
    }

    private fun downloadPack(call: MethodCall): Boolean {
        requirePackIdle()
        val pack = remotePacks[text(call, "id")] ?: fail("index", "The animation pack index expired. Reload.")
        if (!PetPackDownloadService.start(activity, pack)) fail("busy", "Another animation pack task is already running")
        return true
    }

    private fun openPackPicker(result: MethodChannel.Result) {
        if (packBusy()) {
            result.error("pet/busy", "Wait for the current animation pack task to finish", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/zip")
            .putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf("application/zip", "application/x-zip-compressed", "application/octet-stream"),
            )
        launchPicker(Picker.PACK_IMPORT, result, intent)
    }

    private fun importPack(uri: Uri, result: MethodChannel.Result) {
        if (packBusy()) {
            result.error("pet/busy", "Wait for the current animation pack task to finish", null)
            return
        }
        importProgress = 0
        PetPackInstaller.install(
            activity,
            uri,
            onProgress = { percent -> scope.launch { importProgress = percent } },
            onDone = { imported ->
                if (imported.ok) PetOverlayService.reload(activity.applicationContext)
                reply(result) {
                    importProgress = null
                    if (!imported.ok) {
                        fail(imported.code, packImportError(imported.code, imported.message.orEmpty()))
                    }
                    true
                }
            },
        )
    }

    private fun packImportError(code: String, detail: String): String = when (code) {
        PetPackErrors.APK -> activity.getString(R.string.pet_pack_err_apk)
        PetPackErrors.NOT_ZIP -> activity.getString(R.string.pet_pack_err_not_zip)
        PetPackErrors.OPEN_FAILED -> activity.getString(R.string.pet_pack_err_open)
        PetPackErrors.UNSAFE_PATH -> activity.getString(R.string.pet_pack_err_unsafe)
        PetPackErrors.NO_CONFIG -> activity.getString(R.string.pet_pack_err_no_config)
        PetPackErrors.BAD_CONFIG -> activity.getString(R.string.pet_pack_err_bad_config)
        PetPackErrors.NO_WEBP -> activity.getString(R.string.pet_pack_err_no_webp)
        PetPackErrors.BAD_WEBP -> activity.getString(R.string.pet_pack_err_bad_webp, detail)
        PetPackErrors.MISSING_ANIM -> activity.getString(R.string.pet_pack_err_missing_anim, detail)
        PetPackErrors.TOO_MANY_ENTRIES -> activity.getString(R.string.pet_pack_err_too_many)
        PetPackErrors.ENTRY_TOO_LARGE, PetPackErrors.TOO_LARGE -> activity.getString(R.string.pet_pack_err_too_large)
        PetPackErrors.NO_SPACE -> activity.getString(R.string.pet_pack_err_no_space)
        PetPackErrors.BUSY -> activity.getString(R.string.pet_pack_err_busy)
        PetPackErrors.ENCRYPTED -> activity.getString(R.string.pet_pack_err_encrypted)
        else -> "Could not import the animation pack"
    }

    private fun exportLines(result: MethodChannel.Result) {
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/json")
            .putExtra(Intent.EXTRA_TITLE, "pet-lines.json")
        launchPicker(Picker.LINES_EXPORT, result, intent)
    }

    private fun importLines(call: MethodCall, result: MethodChannel.Result) {
        if (call.argument<Any?>("confirmed") != true) {
            result.error("pet/confirmation", "Confirmation is required to import the lines library", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
        launchPicker(Picker.LINES_IMPORT, result, intent)
    }

    private fun importLinesFrom(uri: Uri): Int {
        val text = activity.contentResolver.openInputStream(uri)?.use { input ->
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                if (output.size() + count > MAX_LINES_BYTES) fail("lines", "The lines file exceeds 1 MB")
                output.write(buffer, 0, count)
            }
            output.toString(Charsets.UTF_8.name())
        } ?: fail("lines", "Could not read the lines file")
        val saved = PetLines.importJson(activity, text)
        if (saved == 0) fail("lines", "The file contains no importable line categories")
        return saved
    }

    private fun exportLinesTo(uri: Uri): Boolean {
        val bytes = PetLines.exportJson(activity).toByteArray(Charsets.UTF_8)
        activity.contentResolver.openOutputStream(uri, "wt")?.use { it.write(bytes) }
            ?: fail("lines", "Could not write the lines file")
        return true
    }

    private fun listLines(): List<Map<String, Any?>> = PetLines.CATEGORIES.map { category ->
        mapOf(
            "id" to category.id,
            "title" to activity.getString(category.titleRes),
            "count" to PetLines.lines(activity, category.id).size,
            "customized" to hasOverride(category.id),
        )
    }

    private fun hasOverride(id: String): Boolean = File(PetLines.dir(activity), "$id.txt").isFile

    private fun lineMap(id: String): Map<String, Any?> = mapOf(
        "text" to PetLines.lines(activity, id).joinToString("\n"),
        "customized" to hasOverride(id),
    )

    private fun saveLines(call: MethodCall): Map<String, Any?> {
        val id = validCategory(call)
        val value = text(call, "text")
        if (value.isBlank()) fail("lines", "Enter at least one line, or restore the built-in lines")
        if (value.toByteArray(Charsets.UTF_8).size > MAX_LINES_BYTES) fail("lines", "Lines exceed 1 MB")
        PetLines.save(activity, id, value.lines())
        return lineMap(id)
    }

    private fun resetLines(call: MethodCall): Map<String, Any?> {
        requireConfirmation(call)
        val id = validCategory(call)
        if (hasOverride(id) && !PetLines.resetCategory(activity, id)) fail("lines", "Could not restore the built-in lines")
        return lineMap(id)
    }

    private fun validCategory(call: MethodCall): String =
        text(call, "id").takeIf { id -> PetLines.CATEGORIES.any { it.id == id } }
            ?: fail("invalid", "Unknown line category")

    private fun requireConfirmation(call: MethodCall) {
        if (call.argument<Any?>("confirmed") != true) fail("confirmation", "Confirmation is required")
    }

    private fun launchPicker(
        picker: Picker,
        result: MethodChannel.Result,
        intent: Intent,
    ) {
        if (pendingPicker != null) {
            result.error("pet/picker-busy", "Another file picker is already open", null)
            return
        }
        pendingPicker = PendingPicker(picker, result)
        try {
            activity.startActivityForResult(intent, picker.code)
        } catch (error: Exception) {
            pendingPicker = null
            result.error("pet/picker", "Could not open the system file picker", null)
        }
    }

    private fun reply(result: MethodChannel.Result, block: suspend () -> Any?) {
        scope.launch {
            try {
                result.success(block())
            } catch (error: CancellationException) {
                throw error
            } catch (error: PetFailure) {
                result.error("pet/${error.code}", error.message, null)
            } catch (error: Exception) {
                android.util.Log.w("NativePetSettings", "Pet settings operation failed", error)
                result.error("pet/io", "Pet settings operation failed. Try again.", null)
            }
        }
    }

    private suspend fun <T> io(block: () -> T): T = withContext(Dispatchers.IO) { block() }

    private fun fail(code: String, message: String): Nothing = throw PetFailure(code, message)

    private fun text(call: MethodCall, key: String): String =
        call.argument<Any?>(key) as? String ?: fail("invalid", "Missing $key")

    private fun bool(call: MethodCall, key: String): Boolean =
        call.argument<Any?>(key) as? Boolean ?: fail("invalid", "Missing $key")

    private fun number(call: MethodCall, key: String): Long = when (val value = call.argument<Any?>(key)) {
        is Int -> value.toLong()
        is Long -> value
        else -> fail("invalid", "Missing $key")
    }

    private fun packMap(pack: PetPackSummary): Map<String, Any?> = mapOf(
        "id" to pack.id,
        "name" to pack.name,
        "animations" to pack.animations,
        "hasFont" to pack.hasFont,
        "bytes" to pack.bytes,
        "current" to pack.current,
        "installedAt" to pack.installedAt,
    )

    private fun remotePackMap(pack: RemotePack): Map<String, Any?> = mapOf(
        "id" to pack.id,
        "name" to pack.name,
        "resolution" to pack.resolution,
        "animations" to pack.animations,
        "size" to pack.size,
    )

    private fun taskMap(task: PetPackTask): Map<String, Any?> = mapOf(
        "phase" to task.phase.name.lowercase(),
        "name" to task.packName,
        "percent" to task.percent,
        "error" to task.error,
        "viaProxy" to task.source?.viaProxy,
        "cancelling" to (task.running && PetPackDownloadBus.isCancelled()),
    )

    companion object {
        private const val MAX_LINES_BYTES = 1024 * 1024
    }
}
