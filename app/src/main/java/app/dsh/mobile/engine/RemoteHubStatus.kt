package app.dsh.mobile.engine

import android.content.Context
import app.dsh.mobile.DshApp
import org.json.JSONObject
import java.io.File

internal object RemoteHubStatus {
    fun readHost(ctx: Context): JSONObject? = runCatching {
        val file = File(EngineConfig.dshHome(ctx), "remote-hub/host-status.json")
        if (file.length() in 1..65536) JSONObject(file.readText()) else null
    }.getOrNull()

    fun read(ctx: Context): Map<String, Any> {
        val engine = (ctx.applicationContext as DshApp).supervisor
        val plugins = ProfilePluginProvisioner
        val pending = plugins.hasPendingRemoteHubChange(ctx)
        return snapshot(
            plugins.remoteHubVersion(ctx),
            if (pending) DshApp.remoteHubEnabled(ctx) else plugins.isRemoteHubEnabled(ctx),
            pending, PluginKillSwitch.isBusy(ctx) || engine.state.value is EngineSupervisor.State.SafeMode,
            engine.state.value is EngineSupervisor.State.Healthy, engine.hubStatusBeforeBoot, readHost(ctx),
        )
    }

    fun snapshot(version: String, enabled: Boolean, pending: Boolean, blocked: Boolean,
                 healthy: Boolean, previousInstance: String?, host: JSONObject?): Map<String, Any> {
        val port = host?.optJSONObject("guard")?.optInt("port") ?: 0
        val instance = host?.optString("instanceId")
        val running = healthy && !blocked && version.isNotEmpty() && !instance.isNullOrBlank() &&
            instance != previousInstance && host.optString("phase") == "running" && port in 1..65535
        return mapOf(
            "enabled" to enabled, "pending" to pending, "blocked" to blocked,
            "installed" to version.isNotEmpty(), "version" to version, "running" to running,
            "port" to if (running) port else 0,
            "lan" to (running && host.optString("network") == "lan"),
            "devices" to if (running) host.optInt("devices").coerceAtLeast(0) else 0,
        )
    }
}
