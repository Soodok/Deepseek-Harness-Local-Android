package app.dsh.mobile

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import app.dsh.mobile.engine.CapabilityGate
import app.dsh.mobile.engine.EdgeTts
import app.dsh.mobile.engine.PermGrant
import app.dsh.mobile.engine.PrivMode
import app.dsh.mobile.engine.Privilege
import app.dsh.mobile.engine.TtsManager
import app.dsh.mobile.engine.cap.DeviceNotificationListener
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import rikka.shizuku.Shizuku
import java.util.Locale
import java.util.concurrent.Executors

internal class NativeSystemPermissions(private val activity: NativeChatActivity) {
    private val context get() = activity.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var closed = false

    private var runtimeRequest: Pair<String, MethodChannel.Result>? = null
    private var shizukuRequest: MethodChannel.Result? = null
    private val shizukuTimeout = Runnable { finishShizuku(granted = null) }
    private val shizukuListener = Shizuku.OnRequestPermissionResultListener { requestCode, grant ->
        if (requestCode == REQUEST_SHIZUKU) {
            main.post { finishShizuku(grant == PackageManager.PERMISSION_GRANTED) }
        }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in methods) return false
        if (closed) {
            result.error("closed", "System permissions are no longer attached", null)
            return true
        }
        val args = call.arguments as? Map<*, *>
        when (call.method) {
            "systemPermissionSnapshot" -> background(result) { snapshot(args?.get("engineOnly") == true) }
            "systemPermissionOpenSettings" -> openSettings(args?.get("target") as? String, result)
            "systemPermissionRequestRuntime" -> requestRuntime(args?.get("target") as? String, result)
            "systemPermissionSetMode" -> setMode(args?.get("mode") as? String, args?.get("confirmed") == true, result)
            "systemPermissionRequestShizuku" -> requestShizuku(result)
            "systemPermissionTtsPreview" -> {
                if (call.arguments != null) {
                    result.error("invalid", "The speech preview takes no arguments", null)
                } else {
                    background(result) { previewSpeech() }
                }
            }
            "systemPermissionSetCapability" -> background(result) {
                val id = args?.get("id") as? String
                val enabled = args?.get("enabled") as? Boolean
                val spec = capabilities[id] ?: fail("invalid", "Unknown device capability")
                setCapability(spec, enabled ?: fail("invalid", "A capability state is required"))
            }
            "systemPermissionDeclared" -> background(result) {
                PermGrant.declaredPermissions(context).distinct().sorted().map {
                    mapOf("name" to it, "granted" to granted(it))
                }
            }
            "systemPermissionChangeDeclared" -> background(result) {
                val name = args?.get("name") as? String
                val desired = args?.get("granted") as? Boolean
                if (name == null || desired == null || args["confirmed"] != true) {
                    fail("invalid", "A declared permission, desired state and confirmation are required")
                }
                changeDeclared(name, desired)
            }
            "systemPermissionGrantAll" -> background(result) {
                if (args?.get("confirmed") != true) fail("invalid", "Confirmation is required")
                if (!PermGrant.progress(context).running) {
                    requirePrivilegedChannel()
                    if (PermGrant.startAsync(context, force = true).channelMissing) {
                        fail("no_channel", "No authorized Android privilege channel")
                    }
                }
                batchProgress()
            }
            "systemPermissionGrantProgress" -> background(result) { batchProgress() }
        }
        return true
    }

    fun onRequestPermissionsResult(requestCode: Int): Boolean {
        if (requestCode != REQUEST_RUNTIME) return false
        val (target, result) = runtimeRequest ?: return false
        runtimeRequest = null
        runCatching { androidGranted(target) }.fold(
            onSuccess = { result.success(it) },
            onFailure = { result.error("failed", "Could not read the permission result", null) },
        )
        return true
    }

    fun close() {
        if (closed) return
        closed = true
        runtimeRequest?.second?.error("closed", "Activity detached during the permission request", null)
        runtimeRequest = null
        finishShizuku(granted = null)
        io.shutdown()
    }

    private fun snapshot(engineOnly: Boolean): Map<String, Any> {
        val rootDetected = Privilege.rootAvailableMinimal()
        val shizuku = when {
            !Privilege.shizukuServerRunning() -> "unavailable"
            Privilege.shizukuGranted() -> "granted"
            else -> "requestable"
        }
        return buildMap {
            put("mode", Privilege.getMode(context).name.lowercase())
            put("rootDetected", rootDetected)
            put("shizuku", shizuku)
            if (!engineOnly) {
                val permissions = PermGrant.declaredPermissions(context).distinct()
                put("accessibility", accessibilityState())
                put("declared", permissions.size)
                put("granted", permissions.count(::granted))
                put("batch", batchProgress())
                put("ttsEngineCount", TtsManager.engineCount(context))
                put("android", androidTargets.map { id ->
                    mapOf("id" to id, "granted" to androidGranted(id), "runtime" to runtimePermissions(id).isNotEmpty())
                })
                put("capabilities", capabilitySnapshot())
            }
        }
    }

    private fun localizedContext(): Context {
        val config = Configuration(context.resources.configuration).apply {
            setLocale(Locale.forLanguageTag(LocaleHelper.get(context)))
        }
        return context.createConfigurationContext(config)
    }

    private fun previewSpeech(): Boolean {
        if (TtsManager.engineCount(context) == 0) return false
        val local = LocalSpeechContext(context)
        if (EdgeTts.enabled(local)) return false
        val sample = localizedContext().getString(R.string.tts_test_sample)
        return TtsManager.speak(local, sample, flush = false).startsWith("speaking")
    }

    private fun setCapability(spec: Capability, enabled: Boolean): Boolean {
        if (enabled && !spec.allowEnable) {
            fail("unavailable", "This page can only revoke the capability")
        }
        if (enabled && !CapabilityGate.permissionAvailable(context, spec.id)) {
            fail("unavailable", "The Android permission required by this capability is not granted")
        }
        CapabilityGate.setEnabled(context, spec.id, enabled)
        return CapabilityGate.enabled(context, spec.id) == enabled
    }

    private fun capabilitySnapshot(): List<Map<String, Any?>> {
        val labels = localizedContext()
        return capabilities.values.map { spec ->
            mapOf(
                "id" to spec.id,
                "title" to labels.getString(spec.title),
                "description" to labels.getString(spec.description),
                "enabled" to CapabilityGate.enabled(context, spec.id),
                "available" to CapabilityGate.permissionAvailable(context, spec.id),
                "allowEnable" to spec.allowEnable,
                "deployed" to if (spec.id == CapabilityGate.LINUX) CapabilityGate.linuxReady(context) else null,
                "target" to spec.target,
                "runtime" to runtimePermissions(spec.target).isNotEmpty(),
            )
        }
    }

    private fun accessibilityState(): String {
        if (DshAccessibilityService.isEnabled()) return "connected"
        val configured = Settings.Secure.getInt(
            context.contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, 0,
        ) == 1 && enabledService(
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
            ComponentName(context, DshAccessibilityService::class.java),
        )
        return if (configured) "waiting" else "disabled"
    }

    private fun enabledService(key: String, component: ComponentName): Boolean =
        Settings.Secure.getString(context.contentResolver, key).orEmpty()
            .split(':').any { ComponentName.unflattenFromString(it) == component }

    private fun androidGranted(id: String): Boolean = when (id) {
        "storage" -> if (Build.VERSION.SDK_INT >= 30) Environment.isExternalStorageManager()
            else granted(Manifest.permission.WRITE_EXTERNAL_STORAGE)
        "notifications" -> context.getSystemService(NotificationManager::class.java).areNotificationsEnabled()
        "location" -> runtimePermissions(id).any(::granted)
        "bluetooth" -> if (Build.VERSION.SDK_INT >= 31) runtimePermissions(id).all(::granted)
            else granted(Manifest.permission.BLUETOOTH)
        "notificationAccess" -> enabledService(
            "enabled_notification_listeners", ComponentName(context, DeviceNotificationListener::class.java),
        )
        "installApps" -> context.packageManager.canRequestPackageInstalls()
        "exactAlarms" -> Build.VERSION.SDK_INT < 31 ||
            context.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()
        else -> runtimePermissions(id).let { it.isNotEmpty() && it.all(::granted) }
    }

    private fun granted(permission: String): Boolean =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun runtimePermissions(id: String?): List<String> = when (id) {
        "microphone" -> listOf(Manifest.permission.RECORD_AUDIO)
        "camera" -> listOf(Manifest.permission.CAMERA)
        "location" -> listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        "bluetooth" -> if (Build.VERSION.SDK_INT >= 31) listOf(
            Manifest.permission.BLUETOOTH_CONNECT,
            Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.BLUETOOTH_ADVERTISE,
        ) else emptyList()
        else -> emptyList()
    }

    private fun requestRuntime(target: String?, result: MethodChannel.Result) {
        val permissions = runtimePermissions(target)
        if (target == null || permissions.isEmpty()) {
            result.error("invalid", "Unknown Android runtime permission", null)
            return
        }
        if (runtimeRequest != null || shizukuRequest != null) {
            result.error("busy", "Another permission request is in progress", null)
            return
        }
        if (androidGranted(target)) {
            result.success(true)
            return
        }
        runtimeRequest = target to result
        runCatching { activity.requestPermissions(permissions.toTypedArray(), REQUEST_RUNTIME) }
            .onFailure {
                runtimeRequest = null
                result.error("failed", "Could not request Android permission", null)
            }
    }

    private fun openSettings(target: String?, result: MethodChannel.Result) {
        val appUri = Uri.fromParts("package", activity.packageName, null)
        val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, appUri)
        val intents = when (target) {
            "accessibility" -> listOf(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            "storage" -> if (Build.VERSION.SDK_INT >= 30) listOf(
                Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, appUri),
                Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
            ) else listOf(details)
            "notifications" -> listOf(
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName),
                details,
            )
            "notificationAccess" -> listOf(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
            "installApps" -> listOf(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, appUri))
            "exactAlarms" -> if (Build.VERSION.SDK_INT >= 31) listOf(
                Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, appUri),
            ) else listOf(details)
            "app", "microphone", "camera", "location", "bluetooth" -> listOf(details)
            else -> {
                result.error("invalid", "Unknown Android settings destination", null)
                return
            }
        }
        result.success(intents.any { runCatching { activity.startActivity(it) }.isSuccess })
    }

    private fun requestShizuku(result: MethodChannel.Result) {
        if (shizukuRequest != null || runtimeRequest != null) {
            result.error("busy", "Another permission request is in progress", null)
            return
        }
        if (Privilege.shizukuUsable()) {
            result.success(true)
            return
        }
        if (!Privilege.shizukuServerRunning()) {
            result.error("unavailable", "Shizuku is not running", null)
            return
        }
        shizukuRequest = result
        runCatching {
            Shizuku.addRequestPermissionResultListener(shizukuListener)
            Shizuku.requestPermission(REQUEST_SHIZUKU)
            main.postDelayed(shizukuTimeout, 120_000)
        }.onFailure { finishShizuku(granted = null) }
    }

    private fun finishShizuku(granted: Boolean?) {
        val result = shizukuRequest ?: return
        shizukuRequest = null
        main.removeCallbacks(shizukuTimeout)
        Shizuku.removeRequestPermissionResultListener(shizukuListener)
        if (granted == null) {
            result.error(if (closed) "closed" else "unavailable", "Shizuku consent result unavailable", null)
        } else {
            Privilege.markShizukuDenied(context, !granted)
            result.success(granted && Privilege.shizukuUsable())
        }
    }

    private fun setMode(value: String?, confirmed: Boolean, result: MethodChannel.Result) {
        val mode = when (value) {
            "normal" -> PrivMode.NORMAL
            "shizuku" -> PrivMode.SHIZUKU
            "root" -> PrivMode.ROOT
            else -> {
                result.error("invalid", "Unknown engine permission mode", null)
                return
            }
        }
        if (mode == Privilege.getMode(context)) {
            result.success(true)
            return
        }
        val allowed = when (mode) {
            PrivMode.NORMAL -> true
            PrivMode.SHIZUKU -> Privilege.shizukuUsable()
            PrivMode.ROOT -> confirmed && Privilege.rootAvailableMinimal()
        }
        if (!allowed) {
            result.error("unavailable", "Engine permission mode prerequisites are not met", null)
            return
        }
        val app = activity.application as DshApp
        Privilege.setMode(context, mode)
        app.supervisor.restart()
        result.success(true)
    }

    private fun changeDeclared(name: String, desired: Boolean): Boolean {
        // The shell verb and package are fixed, and the only input must be a declared identifier.
        if (!permissionName.matches(name) || name !in PermGrant.declaredPermissions(context)) {
            fail("invalid", "Permission is not declared by this app")
        }
        if (granted(name) == desired) return true
        if (PermGrant.progress(context).running) fail("busy", "The bulk grant is running")
        requirePrivilegedChannel()
        val verb = if (desired) "grant" else "revoke"
        Privilege.runPrivileged(context, "pm $verb ${context.packageName} $name")
            ?: fail("no_channel", "No authorized Android privilege channel")
        return granted(name) == desired
    }

    private fun requirePrivilegedChannel() {
        if (!Privilege.shizukuUsable() && !Privilege.rootAvailableMinimal()) {
            fail("no_channel", "No authorized Android privilege channel")
        }
    }

    private fun batchProgress(): Map<String, Any> = PermGrant.progress(context).let {
        mapOf(
            "running" to it.running, "done" to it.done, "total" to it.total,
            "lastGranted" to it.lastGranted, "lastFailed" to it.lastFailed,
        )
    }

    private fun background(result: MethodChannel.Result, block: () -> Any) {
        io.execute {
            val outcome = runCatching {
                if (closed) fail("closed", "System permissions are no longer attached")
                block()
            }
            main.post {
                outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = {
                        val failure = it as? PermissionFailure
                        result.error(failure?.code ?: "failed", failure?.message ?: "System permission operation failed", null)
                    },
                )
            }
        }
    }

    private fun fail(code: String, message: String): Nothing = throw PermissionFailure(code, message)

    private class PermissionFailure(val code: String, message: String) : Exception(message)

    // The preview uses the system engine while leaving the stored cloud TTS preference intact.
    private class LocalSpeechContext(context: Context) : ContextWrapper(context) {
        override fun getApplicationContext(): Context = this

        override fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
            val prefs = super.getSharedPreferences(name, mode)
            if (name != "edge_tts") return prefs
            return object : SharedPreferences by prefs {
                override fun getBoolean(key: String, defValue: Boolean): Boolean =
                    if (key == "enabled") false else prefs.getBoolean(key, defValue)
            }
        }
    }

    private data class Capability(
        val id: String,
        val title: Int,
        val description: Int,
        val target: String? = null,
        val allowEnable: Boolean = true,
    )

    private companion object {
        const val REQUEST_RUNTIME = 5311
        const val REQUEST_SHIZUKU = 5312
        val permissionName = Regex("[A-Za-z][A-Za-z0-9_.]*")
        val androidTargets = listOf(
            "storage", "notifications", "microphone", "camera", "location", "bluetooth",
            "notificationAccess", "installApps", "exactAlarms",
        )
        val capabilities = listOf(
            Capability(CapabilityGate.STATUS, R.string.setting_cap_status, R.string.setting_cap_status_sub),
            Capability(CapabilityGate.SENSOR, R.string.setting_cap_sensor, R.string.setting_cap_sensor_sub),
            Capability(CapabilityGate.NOTIFY, R.string.setting_cap_notify, R.string.setting_cap_notify_sub, "notifications"),
            Capability(CapabilityGate.NOTIFY_READ, R.string.setting_cap_notify_read, R.string.setting_cap_notify_read_sub, "notificationAccess"),
            Capability(CapabilityGate.NOTIFY_ACTION, R.string.setting_cap_notify_action, R.string.setting_cap_notify_action_sub, "notificationAccess"),
            Capability(CapabilityGate.MEDIA, R.string.setting_cap_media, R.string.setting_cap_media_sub, "notificationAccess"),
            Capability(CapabilityGate.CONTROL, R.string.setting_cap_control, R.string.setting_cap_control_sub),
            Capability(CapabilityGate.SCHED, R.string.setting_cap_sched, R.string.setting_cap_sched_sub, "exactAlarms"),
            Capability(CapabilityGate.WIFI, R.string.setting_cap_wifi, R.string.setting_cap_wifi_sub),
            Capability(CapabilityGate.BT, R.string.setting_cap_bt, R.string.setting_cap_bt_sub),
            Capability(CapabilityGate.CLIPBOARD, R.string.setting_cap_clip, R.string.setting_cap_clip_sub),
            Capability(CapabilityGate.PERSONAL_CALENDAR, R.string.setting_cap_personal_calendar, R.string.setting_cap_personal_calendar_sub, "app"),
            Capability(CapabilityGate.PERSONAL_CONTACTS, R.string.setting_cap_personal_contacts, R.string.setting_cap_personal_contacts_sub, "app"),
            Capability(CapabilityGate.PERSONAL_SMS, R.string.setting_cap_personal_sms, R.string.setting_cap_personal_sms_sub, "app"),
            Capability(CapabilityGate.PERSONAL_CALLS, R.string.setting_cap_personal_calls, R.string.setting_cap_personal_calls_sub, "app"),
            Capability(CapabilityGate.SCREEN_CAPTURE, R.string.setting_cap_screen_capture, R.string.setting_cap_screen_capture_sub),
            Capability(CapabilityGate.HID, R.string.setting_cap_hid, R.string.setting_cap_hid_sub),
            Capability(CapabilityGate.RF, R.string.setting_cap_rf, R.string.setting_cap_rf_sub),
            Capability(CapabilityGate.NET, R.string.setting_cap_net, R.string.setting_cap_net_sub),
            Capability(CapabilityGate.ROOT, R.string.setting_cap_root, R.string.setting_cap_root_sub),
            Capability(CapabilityGate.APPDATA, R.string.setting_cap_appdata, R.string.setting_cap_appdata_sub),
            Capability(CapabilityGate.SHIZUKU, R.string.setting_cap_shizuku, R.string.setting_cap_shizuku_sub),
            Capability(CapabilityGate.INPUTWATCH, R.string.setting_cap_inputwatch, R.string.setting_cap_inputwatch_sub),
            Capability(CapabilityGate.KEYWATCH, R.string.setting_cap_keywatch, R.string.setting_cap_keywatch_sub),
            Capability(CapabilityGate.PACKAGES, R.string.setting_cap_packages, R.string.setting_cap_packages_sub),
            Capability(CapabilityGate.LOCATION, R.string.setting_cap_location, R.string.setting_cap_location_sub, "location"),
            Capability(CapabilityGate.CAMERA, R.string.setting_cap_camera, R.string.setting_cap_camera_sub, "camera"),
            Capability(CapabilityGate.VSCREEN, R.string.setting_cap_vscreen, R.string.setting_cap_vscreen_sub, allowEnable = false),
            Capability(CapabilityGate.LINUX, R.string.setting_cap_linux, R.string.setting_cap_linux_sub, allowEnable = false),
        ).associateBy { it.id }
        val methods = setOf(
            "systemPermissionSnapshot", "systemPermissionOpenSettings", "systemPermissionRequestRuntime",
            "systemPermissionSetMode", "systemPermissionRequestShizuku", "systemPermissionDeclared",
            "systemPermissionChangeDeclared", "systemPermissionGrantAll", "systemPermissionGrantProgress",
            "systemPermissionSetCapability", "systemPermissionTtsPreview",
        )
    }
}
