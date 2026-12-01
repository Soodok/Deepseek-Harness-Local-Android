package app.dsh.mobile

import android.os.SystemClock
import android.util.Log
import app.dsh.mobile.update.ApkInstaller
import app.dsh.mobile.update.AppUpdateBus
import app.dsh.mobile.update.AppUpdateChecker
import app.dsh.mobile.update.AppUpdateDownloadService
import app.dsh.mobile.update.AppUpdatePrefs
import app.dsh.mobile.update.AppUpdateScheduler
import app.dsh.mobile.update.NetworkState
import app.dsh.mobile.update.Phase
import app.dsh.mobile.update.RuntimePhase
import app.dsh.mobile.update.RuntimeUpdateBus
import app.dsh.mobile.update.RuntimeUpdateService
import app.dsh.mobile.update.UpdateDialogs
import app.dsh.mobile.update.UpdateInfo
import app.dsh.mobile.update.UpdateState
import app.dsh.mobile.update.UpdateTasks
import app.dsh.mobile.update.textRes
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale

internal class NativeUpdateSettings(private val activity: NativeChatActivity) {
    private val context get() = activity.applicationContext
    private val installedCode by lazy { AppUpdateChecker.runtimeEnv(context).versionCode }
    private val installedName by lazy {
        activity.packageManager.getPackageInfo(activity.packageName, 0).versionName.orEmpty()
    }

    @Volatile
    private var startGuardUntil = 0L

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        try {
            when (call.method) {
                "updateSnapshot" -> background(result, ::snapshot)
                "updateCheck" -> result.success(startTask {
                    AppUpdateScheduler.checkNow(context)
                    true
                })
                "updateDownload" -> result.success(download(call))
                "updateInstall" -> result.success(install(call.argument<Int>("versionCode")))
                "updateDeleteApk" -> background(result) { deleteApk(call.argument<Int>("versionCode")) }
                "updateRuntime" -> result.success(startTask { RuntimeUpdateService.start(activity) })
                "updateSetPreference" -> result.success(setPreference(call))
                "updateIgnore" -> result.success(ignore(call.argument<Int>("versionCode")))
                "updateClearIgnored" -> {
                    AppUpdatePrefs.clearIgnored(context)
                    result.success(OK)
                }
                "updateOpenRelease" -> {
                    UpdateDialogs.openReleasePage(activity, AppUpdateBus.state.value.info)
                    result.success(OK)
                }
                else -> return false
            }
        } catch (error: Exception) {
            fail(result, error)
        }
        return true
    }

    private fun snapshot(): Map<String, Any?> {
        val state = AppUpdateBus.state.value
        val runtime = RuntimeUpdateBus.state.value
        val downloadedCode = downloadedCode()
        val info = candidate(state)
        val choices = state.choices.filter { it.versionCode > installedCode }
        val phase = when {
            state.phase == Phase.DOWNLOADED && downloadedCode == null ->
                if (info == null) Phase.IDLE else Phase.AVAILABLE
            state.phase == Phase.IDLE && downloadedCode != null -> Phase.DOWNLOADED
            state.phase == Phase.IDLE && info != null -> Phase.AVAILABLE
            else -> state.phase
        }
        val ignoredCode = AppUpdatePrefs.ignoredVersionCode(context)
        return mapOf(
            "busy" to busy(),
            "requiresMeteredConsent" to requiresMeteredConsent(),
            "app" to mapOf(
                "phase" to phase.name.lowercase(Locale.ROOT),
                "versionCode" to installedCode,
                "versionName" to installedName,
                "lastCheckAt" to AppUpdatePrefs.lastCheckAt(context),
                "progress" to state.progress,
                "viaProxy" to state.viaProxy,
                "info" to info?.let(::packageSnapshot),
                "choices" to choices.map(::packageSnapshot),
                "downloadedVersionCode" to downloadedCode,
                "downloadedVersionName" to info?.takeIf { it.versionCode == downloadedCode }?.versionName,
                "error" to when (phase) {
                    Phase.UNAVAILABLE -> activity.getString(state.failure.textRes())
                    Phase.FAILED -> state.message
                    else -> null
                },
            ),
            "runtime" to mapOf(
                "phase" to runtime.phase.name.lowercase(Locale.ROOT),
                "installedVersion" to AppUpdateChecker.installedRuntime(context)?.version,
                "version" to runtime.version,
                "progress" to runtime.progress,
                "error" to runtime.message.takeIf { runtime.phase == RuntimePhase.FAILED },
            ),
            "preferences" to mapOf(
                "autoCheck" to AppUpdatePrefs.autoCheck(context),
                "wifiOnly" to AppUpdatePrefs.wifiOnly(context),
                "proxyFallback" to AppUpdatePrefs.proxyFallback(context),
                "packageStrategy" to AppUpdatePrefs.packageStrategy(context),
                "ignoredVersionCode" to ignoredCode,
                "ignoredVersionName" to info?.takeIf { it.versionCode == ignoredCode }?.versionName,
            ),
        )
    }

    private fun packageSnapshot(info: UpdateInfo) = mapOf(
        "versionCode" to info.versionCode,
        "versionName" to info.versionName,
        "packageMode" to info.asset.packageMode,
        "sizeMb" to info.sizeMb,
        "runtimeVersion" to info.asset.runtimeVersion,
        "runtimePrepare" to info.runtimePrepare,
    )

    private fun candidate(state: UpdateState): UpdateInfo? {
        val info = state.info ?: when (state.phase) {
            Phase.IDLE, Phase.DOWNLOADED, Phase.FAILED -> AppUpdatePrefs.pending(context)
            else -> null
        }
        return info?.takeIf { it.versionCode > installedCode }
    }

    private fun downloadedCode(): Int? = AppUpdatePrefs.downloadedCode(context)
        .takeIf { it > installedCode && AppUpdatePrefs.downloadedApk(context) != null }

    private fun requiresMeteredConsent(): Boolean =
        AppUpdatePrefs.wifiOnly(context) && !NetworkState.isUnmetered(context)

    private fun busy() = SystemClock.elapsedRealtime() < startGuardUntil ||
        UpdateTasks.isBusy() || AppUpdateBus.state.value.phase.busy

    private fun startTask(start: () -> Boolean): String {
        if (busy()) return BUSY
        if (!start()) return if (busy()) BUSY else UNAVAILABLE
        // The existing scheduler/services publish their running phase asynchronously.
        startGuardUntil = SystemClock.elapsedRealtime() + 1_000L
        return OK
    }

    private fun download(call: MethodCall): String {
        if (busy()) return BUSY
        val version = call.argument<Int>("versionCode") ?: return STALE
        val mode = call.argument<String>("packageMode") ?: return STALE
        val state = AppUpdateBus.state.value
        val choices = when (state.phase) {
            Phase.NEEDS_CHOICE -> state.choices
            Phase.IDLE, Phase.AVAILABLE, Phase.DOWNLOADED, Phase.CANCELLED, Phase.FAILED ->
                listOfNotNull(candidate(state))
            else -> emptyList()
        }
        val info = choices.firstOrNull {
            it.versionCode > installedCode && it.versionCode == version && it.asset.packageMode == mode
        } ?: return STALE
        if (downloadedCode() == version) return STALE
        if (requiresMeteredConsent() && call.argument<Boolean>("allowMetered") != true) {
            return "confirmMetered"
        }
        val started = startTask { AppUpdateDownloadService.start(activity, info) }
        if (started == OK) {
            if (state.phase == Phase.NEEDS_CHOICE) {
                AppUpdatePrefs.setModeChoiceCode(context, version)
                AppUpdatePrefs.setChosenPackage(context, mode)
            }
            AppUpdatePrefs.setPromptedCode(context, version)
        }
        return started
    }

    private fun install(version: Int?): String {
        if (busy()) return BUSY
        if (version == null || downloadedCode() != version) return STALE
        if (!ApkInstaller.canRequestInstall(activity)) {
            ApkInstaller.openInstallPermission(activity)
            return "permissionRequired"
        }
        UpdateDialogs.startInstall(activity)
        return OK
    }

    private fun deleteApk(version: Int?): String {
        if (busy() || !UpdateTasks.acquire(UpdateTasks.Task.APK_DOWNLOAD)) return BUSY
        try {
            if (version == null || downloadedCode() != version) return STALE
            val state = AppUpdateBus.state.value
            val info = candidate(state)
            AppUpdatePrefs.deleteDownloaded(context)
            if (state.phase == Phase.DOWNLOADED || state.phase == Phase.FAILED) {
                AppUpdateBus.set(
                    UpdateState.of(if (info == null) Phase.IDLE else Phase.AVAILABLE, info = info),
                )
            }
            return OK
        } finally {
            UpdateTasks.release(UpdateTasks.Task.APK_DOWNLOAD)
        }
    }

    private fun ignore(version: Int?): String {
        if (busy()) return BUSY
        val state = AppUpdateBus.state.value
        if (version == null || candidate(state)?.versionCode != version ||
            state.phase !in setOf(Phase.IDLE, Phase.AVAILABLE, Phase.CANCELLED, Phase.FAILED)
        ) return STALE
        AppUpdatePrefs.setIgnoredVersionCode(context, version)
        return OK
    }

    private fun setPreference(call: MethodCall): String {
        val value = call.argument<Any>("value")
        when (call.argument<String>("key")) {
            "autoCheck" -> AppUpdatePrefs.setAutoCheck(context, value as? Boolean ?: return STALE)
            "wifiOnly" -> AppUpdatePrefs.setWifiOnly(context, value as? Boolean ?: return STALE)
            "proxyFallback" -> AppUpdatePrefs.setProxyFallback(context, value as? Boolean ?: return STALE)
            "packageStrategy" -> {
                val strategy = value as? String ?: return STALE
                if (strategy != AppUpdatePrefs.STRATEGY_AUTO && strategy != AppUpdatePrefs.STRATEGY_KEEP) {
                    return STALE
                }
                AppUpdatePrefs.setPackageStrategy(context, strategy)
            }
            else -> return STALE
        }
        return OK
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        CoroutineScope(Dispatchers.Main.immediate).launch {
            try {
                result.success(withContext(Dispatchers.IO) { work() })
            } catch (error: Exception) {
                fail(result, error)
            }
        }
    }

    private fun fail(result: MethodChannel.Result, error: Exception) {
        Log.w("NativeUpdateSettings", "Update settings request failed", error)
        result.error("update_error", "Update settings unavailable", null)
    }

    private companion object {
        const val OK = "ok"
        const val BUSY = "busy"
        const val STALE = "stale"
        const val UNAVAILABLE = "unavailable"
    }
}
