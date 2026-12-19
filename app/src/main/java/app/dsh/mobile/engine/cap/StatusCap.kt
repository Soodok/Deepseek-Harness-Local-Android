package app.dsh.mobile.engine.cap

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Environment
import android.os.StatFs
import android.provider.Settings
import app.dsh.mobile.engine.CapabilityGate
import app.dsh.mobile.engine.ChannelState
import app.dsh.mobile.engine.Privilege
import app.dsh.mobile.engine.statusValue
import app.dsh.mobile.DshAccessibilityService
import org.json.JSONObject

/** Read-only device status snapshot. */
object StatusCap {
    fun ping(ctx: Context): Pair<Int, String> {
        CapabilityGate.audit(ctx, "dev.ping")
        return 200 to JSONObject()
            .put("ok", true)
            .put("service", "device-capabilities")
            .put("capabilities", CapabilityGate.snapshot(ctx))
            .toString()
    }

    fun status(ctx: Context): Pair<Int, String> {
        if (!CapabilityGate.can(ctx, CapabilityGate.STATUS)) {
            return 403 to JSONObject().put("ok", false).put("error", "capability disabled").put("capability", CapabilityGate.STATUS).toString()
        }
        CapabilityGate.audit(ctx, "dev.status")
        val missing = JSONObject()
        fun value(key: String, read: () -> Any?) = statusValue(missing, key, read)
        fun gated(key: String, cap: String, read: () -> Any?): Any {
            if (!CapabilityGate.enabled(ctx, cap)) {
                missing.put(key, "disabled")
                return JSONObject.NULL
            }
            return value(key) {
                if (!CapabilityGate.permissionAvailable(ctx, cap)) throw SecurityException()
                read()
            }
        }
        val battery = value("battery") {
            val intent = ctx.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return@value null
            fun extra(key: String) = if (intent.hasExtra(key)) intent.getIntExtra(key, 0) else null
            val level = extra(BatteryManager.EXTRA_LEVEL)
            val scale = extra(BatteryManager.EXTRA_SCALE)
            JSONObject()
                .put("level", value("battery.level") {
                    if (scale != null && scale > 0 && level != null && level in 0..scale) level * 100 / scale else null
                })
                .put("charging", value("battery.charging") {
                    when (extra(BatteryManager.EXTRA_STATUS)) {
                        BatteryManager.BATTERY_STATUS_FULL, BatteryManager.BATTERY_STATUS_CHARGING -> true
                        BatteryManager.BATTERY_STATUS_DISCHARGING, BatteryManager.BATTERY_STATUS_NOT_CHARGING -> false
                        else -> null
                    }
                })
                .put("temperature", value("battery.temperature") { extra(BatteryManager.EXTRA_TEMPERATURE)?.div(10.0) })
                .put("health", batteryHealth(extra(BatteryManager.EXTRA_HEALTH) ?: 0))
        }
        val network = value("network") {
            val cm = ctx.getSystemService(ConnectivityManager::class.java) ?: return@value null
            val active = cm.activeNetwork
            val caps = active?.let { cm.getNetworkCapabilities(it) ?: return@value null }
            val type = when {
                caps == null -> "none"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                else -> "other"
            }
            val net = JSONObject().put("type", type).put("connected", active != null)
                .put("validated", caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true)
            if (type == "wifi") net.put("wifi", gated("network.wifi", CapabilityGate.WIFI) {
                val info = ctx.applicationContext.getSystemService(WifiManager::class.java)?.connectionInfo ?: return@gated null
                JSONObject()
                    .put("ssid", value("network.wifi.ssid") { info.ssid?.trim('"')?.takeUnless { it.isBlank() || it == "<unknown ssid>" } })
                    .put("rssi", value("network.wifi.rssi") { info.rssi.takeIf { it > -127 } })
                    .put("link_speed_mbps", value("network.wifi.link_speed_mbps") { info.linkSpeed.takeIf { it >= 0 } })
                    .put("ip", value("network.wifi.ip") {
                        info.ipAddress.takeIf { it != 0 }?.let { ip -> (0..3).joinToString(".") { ((ip ushr (it * 8)) and 255).toString() } }
                    })
            })
            net
        }
        val svc = DshAccessibilityService.instance
        val foreground = JSONObject().put("source", "accessibility")
        val pkg = value("foreground.package") { svc?.foregroundPackage()?.takeIf { it.isNotBlank() } }
        foreground.put("package", pkg).put("available", pkg is String)
        if (pkg is String) foreground.put("label", value("foreground.label") {
            ctx.packageManager.getApplicationLabel(ctx.packageManager.getApplicationInfo(pkg, 0)).toString()
        })
        val shizukuState = ChannelState.current(ctx)
        val channels = JSONObject()
            .put("mode", Privilege.getMode(ctx).name)
            .put("accessibility_connected", svc != null)
            .put("root", when {
                !CapabilityGate.enabled(ctx, CapabilityGate.ROOT) -> "disabled"
                !CapabilityGate.can(ctx, CapabilityGate.ROOT) -> "not_in_root_mode"
                else -> "configured_unverified"
            })
            .put("shizuku", shizukuState)
        val audio = ctx.getSystemService(AudioManager::class.java)
        val ringer = value("audio.ringer_mode") {
            when (audio?.ringerMode) {
                AudioManager.RINGER_MODE_SILENT -> "silent"
                AudioManager.RINGER_MODE_VIBRATE -> "vibrate"
                AudioManager.RINGER_MODE_NORMAL -> "normal"
                else -> null
            }
        }
        missing.put("bluetooth.connected", "not_queried")
        return 200 to JSONObject()
            .put("ok", true)
            .put("channels", channels)
            .put("battery", battery)
            .put("screen", JSONObject()
                .put("on", value("screen.on") { ctx.getSystemService(android.os.PowerManager::class.java)?.isInteractive })
                .put("brightness", value("screen.brightness") { Settings.System.getInt(ctx.contentResolver, Settings.System.SCREEN_BRIGHTNESS) })
                .put("timeout_ms", value("screen.timeout_ms") { Settings.System.getInt(ctx.contentResolver, Settings.System.SCREEN_OFF_TIMEOUT) })
                .put("orientation", value("screen.orientation") {
                    when (ctx.resources.configuration.orientation) {
                        android.content.res.Configuration.ORIENTATION_LANDSCAPE -> "landscape"
                        android.content.res.Configuration.ORIENTATION_PORTRAIT -> "portrait"
                        else -> null
                    }
                })
                .put("keyboard_visible", value("screen.keyboard_visible") {
                    svc?.windows?.takeIf { it.isNotEmpty() }?.any { it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_INPUT_METHOD }
                }))
            .put("audio", JSONObject()
                .put("music_volume", value("audio.music_volume") { audio?.getStreamVolume(AudioManager.STREAM_MUSIC) })
                .put("music_max", value("audio.music_max") { audio?.getStreamMaxVolume(AudioManager.STREAM_MUSIC) })
                .put("ringer_mode", ringer)
                .put("dnd", value("audio.dnd") { Settings.Global.getInt(ctx.contentResolver, "zen_mode") != 0 })
                .put("ringer_silent", value("audio.ringer_silent") { (ringer as? String)?.let { it == "silent" } }))
            .put("network", network)
            .put("bluetooth", JSONObject().put("enabled", gated("bluetooth.enabled", CapabilityGate.BT) {
                android.bluetooth.BluetoothAdapter.getDefaultAdapter()?.isEnabled
            }).put("connected", JSONObject.NULL))
            .put("storage", value("storage") {
                val stat = StatFs(Environment.getDataDirectory().path)
                JSONObject().put("internal_free_mb", stat.availableBytes / 1_000_000)
                    .put("internal_total_mb", stat.totalBytes / 1_000_000)
            })
            .put("memory", value("memory") {
                val am = ctx.getSystemService(ActivityManager::class.java) ?: return@value null
                val mem = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
                JSONObject().put("avail_mb", mem.availMem / 1_000_000).put("total_mb", mem.totalMem / 1_000_000)
            })
            .put("foreground", foreground)
            .put("capabilities", value("capabilities") { CapabilityGate.snapshot(ctx, shizukuState) })
            .put("unavailable", missing)
            .toString()
    }

    private fun batteryHealth(value: Int): String = when (value) {
        BatteryManager.BATTERY_HEALTH_GOOD -> "good"
        BatteryManager.BATTERY_HEALTH_OVERHEAT -> "overheat"
        BatteryManager.BATTERY_HEALTH_DEAD -> "dead"
        BatteryManager.BATTERY_HEALTH_OVER_VOLTAGE -> "over_voltage"
        BatteryManager.BATTERY_HEALTH_COLD -> "cold"
        else -> "unknown"
    }
}
