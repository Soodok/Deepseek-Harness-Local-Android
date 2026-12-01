package app.dsh.mobile

import app.dsh.mobile.engine.LanWebProxy
import app.dsh.mobile.engine.RemoteAccess
import app.dsh.mobile.engine.RemoteAccessServer
import app.dsh.mobile.engine.RuntimeDownloadConfig
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.Executors

internal class NativeConnectionSettings(private val activity: NativeChatActivity) {
    private val context get() = activity.applicationContext
    private val io = Executors.newSingleThreadExecutor()
    private val pairingLock = Any()
    private var foreground = false
    private var ownedPairCode: String? = null
    private var closed = false
    private val deviceIds = mutableMapOf<String, String>()

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val operation: () -> Any? = when (call.method) {
            "connectionSettingsStatus" -> ::sharingStatus
            "connectionSettingsSetLan" -> { { setLan(enabled(args), args) } }
            "connectionSettingsTakeLanCode" -> ::takeLanCode
            "connectionSettingsSetRemote" -> { { setRemote(enabled(args), args) } }
            "connectionSettingsOpenPairing" -> ::openPairing
            "connectionSettingsPairingStatus" -> ::pairingStatus
            "connectionSettingsClosePairing" -> { { closePairing(); true } }
            "connectionSettingsRevokePair" -> { { revokePair(args) } }
            "connectionSettingsResetRemoteKey" -> { { resetRemoteKey(args) } }
            "connectionSettingsProxy" -> ::proxyStatus
            "connectionSettingsSetProxy" -> { { saveProxy(args) } }
            "connectionSettingsResetProxy" -> { { writeProxy(null) } }
            else -> return false
        }
        if (closed) {
            result.error("connection_settings_unavailable", null, null)
            return true
        }
        io.execute {
            val response = runCatching(operation)
            activity.runOnUiThread {
                response.fold(result::success) {
                    result.error((it as? SettingsFailure)?.code ?: "connection_settings_failed", null, null)
                }
            }
        }
        return true
    }

    fun onResume() {
        synchronized(pairingLock) { foreground = !closed }
    }

    fun onPause() {
        synchronized(pairingLock) {
            foreground = false
            closePairing()
        }
    }

    fun close() {
        if (closed) return
        closed = true
        onPause()
        io.shutdown()
    }

    private fun sharingStatus(): Map<String, Any> {
        val lanEnabled = DshApp.lanWebEnabled(context)
        val remoteEnabled = RemoteAccess.isEnabled(context)
        val pairs = if (remoteEnabled) RemoteAccess.pairs(context) else emptyList()
        // Keep stable revocation IDs within this delegate without sending or deriving them from keys.
        deviceIds.keys.retainAll(pairs.map { it.key }.toSet())
        return mapOf(
            "lanEnabled" to lanEnabled,
            "lanRunning" to LanWebProxy.isRunning(),
            "lanAddresses" to if (lanEnabled) urls(LanWebProxy.lanAddresses(), LanWebProxy.PORT) else emptyList(),
            "lanCodePending" to (lanEnabled && DshApp.lanWebPwPending(context)),
            "remoteEnabled" to remoteEnabled,
            "remoteRunning" to RemoteAccessServer.isRunning(),
            "remoteAddresses" to if (remoteEnabled) urls(RemoteAccess.lanAddresses(), RemoteAccessServer.PORT) else emptyList(),
            "maxPairs" to RemoteAccess.MAX_PAIRS,
            "pairs" to pairs.map { pair ->
                mapOf(
                    "id" to deviceIds.getOrPut(pair.key) { UUID.randomUUID().toString() },
                    "name" to pair.name,
                    "pairedAt" to pair.at,
                )
            },
        )
    }

    private fun setLan(enabled: Boolean, args: Map<*, *>): Map<String, Any> {
        if (enabled) {
            requireConsent(args)
            if (!DshApp.lanWebEnabled(context)) {
                val code = DshApp.regenerateLanWebPassword(context)
                DshApp.setLanWebEnabled(context, true)
                LanWebProxy.setContext(context)
                LanWebProxy.start(code)
            }
        } else {
            DshApp.setLanWebEnabled(context, false)
            LanWebProxy.setContext(context)
            LanWebProxy.stop()
        }
        return sharingStatus()
    }

    private fun takeLanCode(): Map<String, String?>? = synchronized(pairingLock) {
        if (!foreground || !DshApp.lanWebEnabled(context) || !DshApp.lanWebPwPending(context)) {
            return@synchronized null
        }
        val code = DshApp.lanWebPassword(context)
        DshApp.markLanWebPwShown(context)
        mapOf(
            "code" to code,
            "address" to LanWebProxy.lanAddress()?.let { "http://$it:${LanWebProxy.PORT}" },
        )
    }

    private fun setRemote(enabled: Boolean, args: Map<*, *>): Map<String, Any> {
        if (enabled) {
            requireConsent(args)
        } else {
            closePairing()
        }
        if (!enabled || !RemoteAccess.isEnabled(context)) {
            check(RemoteAccess.setEnabled(context, enabled))
        }
        return sharingStatus()
    }

    private fun openPairing(): Map<String, Any?> = synchronized(pairingLock) {
        if (!foreground || !RemoteAccess.isEnabled(context) || !RemoteAccessServer.isRunning()) {
            fail("pairing_unavailable")
        }
        if (RemoteAccess.pairs(context).size >= RemoteAccess.MAX_PAIRS) fail("pairing_limit")
        ownedPairCode = RemoteAccess.openPairWindow(context) ?: fail("pairing_unavailable")
        pairingStatus()
    }

    private fun pairingStatus(): Map<String, Any?> = synchronized(pairingLock) {
        val code = ownedPairCode?.takeIf {
            foreground && RemoteAccess.isEnabled(context) && RemoteAccessServer.isRunning() &&
                it == RemoteAccess.currentPairCode(context)
        }
        mapOf(
            "code" to code,
            "remainingSeconds" to if (code == null) 0
                else RemoteAccess.pairWindowRemainingSeconds(context).coerceAtLeast(1),
        )
    }

    private fun closePairing() {
        synchronized(pairingLock) {
            val code = ownedPairCode ?: return
            ownedPairCode = null
            if (code == RemoteAccess.currentPairCode(context)) RemoteAccess.closePairWindow(context)
        }
    }

    private fun revokePair(args: Map<*, *>): Map<String, Any> {
        requireConsent(args)
        val id = args["id"] as? String ?: fail("invalid_arguments")
        val key = deviceIds.entries.firstOrNull { it.value == id }?.key ?: fail("pair_not_found")
        if (!RemoteAccess.isEnabled(context) || RemoteAccess.pairs(context).none { it.key == key }) {
            fail("pair_not_found")
        }
        RemoteAccess.revokePair(context, key)
        return sharingStatus()
    }

    private fun resetRemoteKey(args: Map<*, *>): Map<String, Any> {
        requireConsent(args)
        if (!RemoteAccess.isEnabled(context)) fail("pairing_unavailable")
        closePairing()
        RemoteAccess.resetSecret(context)
        return sharingStatus()
    }

    private fun proxyStatus(): Map<String, Any> = mapOf(
        "proxy" to RuntimeDownloadConfig.proxy(context),
        "defaultProxy" to RuntimeDownloadConfig.DEFAULT_PROXY,
        "isDefault" to RuntimeDownloadConfig.isDefault(context),
    )

    private fun saveProxy(args: Map<*, *>): Map<String, Any> {
        val value = args["proxy"] as? String ?: fail("invalid_arguments")
        if (!RuntimeDownloadConfig.isValid(value)) fail("invalid_proxy")
        return writeProxy(value)
    }

    private fun writeProxy(value: String?): Map<String, Any> {
        RuntimeDownloadConfig.setProxy(context, value)
        return proxyStatus()
    }

    private fun urls(addresses: List<String>, port: Int): List<String> =
        addresses.map { "http://$it:$port" }

    private fun enabled(args: Map<*, *>): Boolean =
        args["enabled"] as? Boolean ?: fail("invalid_arguments")

    private fun requireConsent(args: Map<*, *>) {
        if (args["confirmed"] != true) fail("confirmation_required")
        synchronized(pairingLock) {
            if (!foreground) fail("connection_settings_unavailable")
        }
    }

    private fun fail(code: String): Nothing = throw SettingsFailure(code)

    private class SettingsFailure(val code: String) : Exception()
}
