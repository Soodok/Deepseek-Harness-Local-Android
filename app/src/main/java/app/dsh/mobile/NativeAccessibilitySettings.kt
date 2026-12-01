package app.dsh.mobile

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import app.dsh.mobile.engine.CloudAsr
import app.dsh.mobile.engine.EdgeTts
import app.dsh.mobile.engine.TtsManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import java.util.concurrent.Executors

internal class NativeAccessibilitySettings(private val activity: NativeChatActivity) {
    private val context get() = activity.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var closed = false

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (!call.method.startsWith(PREFIX)) return false
        val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
        when (call.method.removePrefix(PREFIX)) {
            "Snapshot" -> respond(result) { snapshot() }
            "OpenAndroid" -> respond(result) {
                activity.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                true
            }
            "SetService" -> respond(result) {
                val enabled = args.requiredBoolean("enabled")
                if (!A11ySwitch.granted(context)) fail("unauthorized", "Service changes require Android consent")
                val written = if (enabled) A11ySwitch.add(context) else A11ySwitch.remove(context)
                val matched = if (enabled) configured() else !A11ySwitch.listed(context)
                if (!written || !matched) fail("failed", "Could not change the accessibility service")
                snapshot()
            }
            "SetOverlay" -> setOverlay(args, result)
            "SetTouchMarkers" -> respond(result) {
                DshApp.setTouchMarkersEnabled(context, args.requiredBoolean("enabled"))
                snapshot()
            }
            "MemorySnapshot" -> background(result) { memorySnapshot() }
            "MemoryDetail" -> background(result) { memoryDetail(args) }
            "MemoryUpdate" -> background(result) { updateMemory(args) }
            "VoiceSnapshot" -> background(result) { voiceSnapshot() }
            "VoiceCompanion" -> respond(result) {
                openVoiceCompanion(args.optionalString("action") ?: fail("invalid", "Missing voice companion action"))
            }
            "VoiceUpdate" -> background(result) {
                updateVoice(args)
                voiceSnapshot()
            }
            "VoicePreview" -> background(result) {
                if (call.arguments != null) fail("invalid", "The preview takes no arguments")
                val sample = localizedContext().getString(R.string.tts_test_text)
                val playback = TtsManager.speak(context, sample, flush = false)
                playback.startsWith("speaking") || playback.startsWith("edge tts speaking")
            }
            else -> return false
        }
        return true
    }

    fun close() {
        closed = true
        io.shutdown()
    }

    private fun configured(): Boolean = A11ySwitch.listed(context) &&
        Settings.Secure.getInt(context.contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, 0) == 1

    private fun setOverlay(args: Map<*, *>, result: MethodChannel.Result) {
        runCatching {
            checkAttached()
            val shown = args.requiredBoolean("enabled")
            val service = DshAccessibilityService.instance
                ?: fail("service_required", "The accessibility service is disconnected")
            if (shown != StatusOverlay.isShown()) {
                if (shown) StatusOverlay.showForWork(service) else StatusOverlay.hide(service)
            }
            shown
        }.fold(
            onSuccess = { shown ->
                // The overlay queues its window changes on the main looper.
                main.post {
                    respond(result) {
                        if (shown != StatusOverlay.isShown()) fail("failed", "The overlay did not change")
                        snapshot()
                    }
                }
            },
            onFailure = { finish(result, Result.failure(it)) },
        )
    }

    private fun snapshot(): Map<String, Any> {
        val enabled = configured()
        val connected = A11ySwitch.bound()
        return mapOf(
            "service" to when {
                connected -> "connected"
                enabled -> "waiting"
                else -> "disabled"
            },
            "serviceEnabled" to enabled,
            "directToggle" to A11ySwitch.granted(context),
            "touchMarkers" to DshApp.touchMarkersEnabled(context),
            "overlayShown" to (connected && StatusOverlay.isShown()),
            "safety" to localizedContext().getString(R.string.a11y_safety_body),
        )
    }

    private fun memorySnapshot(): Map<String, Any> {
        val stats = memoryReply(MemoryBridge.get("/memory/v2/stats"))
        val list = memoryReply(MemoryBridge.get("/memory/v2/list")).getJSONArray("entries")
        val byPkg = stats.optJSONObject("byPkg")
        return mapOf(
            "recordEnabled" to stats.optBoolean("recordEnabled", true),
            "autoLearn" to stats.optBoolean("autoLearn", true),
            "total" to list.length(),
            "pending" to stats.optInt("pending"),
            "hitRate" to (byPkg?.optJSONObject(context.packageName)?.optDouble("hitRate", 0.0) ?: 0.0),
            "entries" to list.objects().map { it.memoryRow(it.optInt("steps")) },
        )
    }

    private fun memoryDetail(args: Map<*, *>): Map<String, Any> {
        val id = (args["id"] as? String)?.takeIf { it.isNotBlank() && it.length <= 256 }
            ?: fail("invalid", "A memory identifier is required")
        val data = memoryReply(MemoryBridge.get("/memory/v2/get?id=" + Uri.encode(id)))
        val steps = data.getJSONArray("steps")
        return data.memoryRow(steps.length()) + mapOf(
            "actions" to steps.objects().map { step ->
                mapOf("action" to step.optString("action"), "target" to step.optString("targetText"))
            },
        )
    }

    private fun updateMemory(args: Map<*, *>): Map<String, Boolean> {
        val key = args.keys.singleOrNull()
        if (key != "recordEnabled" && key != "autoLearn") fail("invalid", "Choose a memory preference")
        val field = key as String
        val data = memoryReply(
            MemoryBridge.post("/memory/v2/config", JSONObject().put(field, args.requiredBoolean(field)).toString()),
        )
        return mapOf("recordEnabled" to data.getBoolean("recordEnabled"), "autoLearn" to data.getBoolean("autoLearn"))
    }

    private fun memoryReply(reply: MemoryBridge.Reply): JSONObject {
        if (reply.unreachable) fail("memory_offline", "The memory bridge is unavailable")
        if (!reply.ok) fail("memory_failed", "The memory operation failed")
        return reply.json ?: fail("memory_failed", "The memory response is unavailable")
    }

    private fun JSONArray.objects(): List<JSONObject> = (0 until length()).mapNotNull { optJSONObject(it) }

    private fun JSONObject.memoryRow(steps: Int): Map<String, Any> = mapOf(
        "id" to optString("id"),
        "pkg" to optString("pkg"),
        "title" to optString("title"),
        "intent" to optString("intent"),
        "state" to optString("state"),
        "pending" to optBoolean("pending"),
        "hits" to optInt("hits"),
        "misses" to optInt("misses"),
        "steps" to steps,
    )

    private fun voiceSnapshot(): Map<String, Any> {
        val localized = localizedContext()
        val pluginStatus = voiceCompanionStatus()
        return mapOf(
            "mode" to when (AsrManager.voiceMode(context)) {
                AsrManager.VoiceMode.LEGACY -> "legacy"
                AsrManager.VoiceMode.SYSTEM -> "local"
                AsrManager.VoiceMode.API -> "cloud"
            },
            "cloudEndpoint" to CloudAsr.endpoint(context),
            "cloudModel" to CloudAsr.model(context),
            "cloudKeyConfigured" to CloudAsr.isConfigured(context),
            "pluginInstalled" to (pluginStatus != "missing"),
            "pluginStatus" to pluginStatus,
            "preferredRecognizer" to if (AsrManager.preferredComponent(context) == asrPlugin) "plugin" else "system",
            "ttsEnabled" to EdgeTts.enabled(context),
            "ttsVoice" to EdgeTts.voice(context),
            "ttsRate" to EdgeTts.rate(context),
            "voices" to EdgeTts.VOICES.map { (id, label) -> mapOf("id" to id, "label" to localized.getString(label)) },
        )
    }

    @Suppress("DEPRECATION")
    private fun voiceCompanionStatus(): String {
        val version = runCatching {
            context.packageManager.getPackageInfo(AsrManager.PLUGIN_PKG, 0).versionCode
        }.getOrNull() ?: return "missing"
        return if (version >= AsrManager.PLUGIN_ACTIONS_MIN_VERSION_CODE) "ready" else "outdated"
    }

    private fun openVoiceCompanion(action: String): Boolean {
        val intent = if (action == "release") {
            Intent(Intent.ACTION_VIEW, Uri.parse(AsrManager.PLUGIN_RELEASE_PAGE))
        } else {
            val companionAction = when (action) {
                "configure" -> "app.dsh.asr.OPEN"
                "default" -> "app.dsh.asr.SET_DEFAULT"
                "check" -> "app.dsh.asr.CHECK"
                else -> fail("invalid", "Unknown voice companion action")
            }
            if (voiceCompanionStatus() != "ready") fail("invalid", "Voice companion is unavailable")
            Intent(companionAction).setPackage(AsrManager.PLUGIN_PKG)
        }
        return runCatching { activity.startActivity(intent) }.isSuccess
    }

    private fun updateVoice(args: Map<*, *>) {
        if (args.isEmpty() || !voiceFields.containsAll(args.keys)) fail("invalid", "Unknown voice setting")
        val mode = args.optionalString("mode")
        if (mode != null && mode != "local" && mode != "cloud") fail("invalid", "Unknown recognition mode")
        val recognizer = args.optionalString("preferredRecognizer")
        if (recognizer != null && recognizer != "system" && !(recognizer == "plugin" && AsrManager.isPluginInstalled(context))) {
            fail("invalid", "The selected recognizer is unavailable")
        }
        val endpoint = args.optionalString("cloudEndpoint")
        val model = args.optionalString("cloudModel")
        val key = args.optionalString("cloudApiKey")
        val ttsEnabled = if (args.containsKey("ttsEnabled")) args.requiredBoolean("ttsEnabled") else null
        val voice = args.optionalString("ttsVoice")
        val rate = args.optionalString("ttsRate")
        if (voice != null && EdgeTts.VOICES.none { it.first == voice }) fail("invalid", "Unknown voice")
        if (rate != null && rate !in rates) fail("invalid", "Unknown voice rate")

        if (endpoint != null || model != null || key != null) {
            CloudAsr.save(
                context,
                endpoint ?: CloudAsr.endpoint(context),
                model ?: CloudAsr.model(context),
                key ?: CloudAsr.apiKey(context),
            )
        }
        if (recognizer != null) AsrManager.setPreferredComponent(context, asrPlugin.takeIf { recognizer == "plugin" })
        if (ttsEnabled != null || voice != null || rate != null) {
            EdgeTts.save(context, ttsEnabled ?: EdgeTts.enabled(context), voice ?: EdgeTts.voice(context), rate ?: EdgeTts.rate(context))
        }
        // The legacy automatic mode remains untouched until the user explicitly selects a channel.
        if (mode != null) {
            context.getSharedPreferences("dsh_voice_mode", Context.MODE_PRIVATE)
                .edit().putBoolean("local_first", mode == "local").apply()
        }
    }

    private fun localizedContext(): Context {
        val configuration = Configuration(context.resources.configuration).apply {
            setLocale(Locale.forLanguageTag(LocaleHelper.get(context)))
        }
        return context.createConfigurationContext(configuration)
    }

    private fun Map<*, *>.requiredBoolean(key: String): Boolean =
        this[key] as? Boolean ?: fail("invalid", "A setting state is required")

    private fun Map<*, *>.optionalString(key: String): String? =
        if (!containsKey(key)) null
        else (this[key] as? String)?.takeIf { it.length <= 8192 } ?: fail("invalid", "Invalid voice setting")

    private fun respond(result: MethodChannel.Result, block: () -> Any) {
        finish(result, runCatching { checkAttached().let { block() } })
    }

    private fun background(result: MethodChannel.Result, block: () -> Any) {
        if (closed) {
            result.error("closed", "Accessibility settings are detached", null)
            return
        }
        io.execute {
            val outcome = runCatching {
                checkAttached()
                block()
            }
            main.post { finish(result, outcome) }
        }
    }

    private fun finish(result: MethodChannel.Result, outcome: Result<Any>) {
        if (closed) {
            result.error("closed", "Accessibility settings are detached", null)
            return
        }
        outcome.fold(
            onSuccess = result::success,
            onFailure = {
                val failure = it as? SettingsFailure
                result.error(failure?.code ?: "failed", failure?.message ?: "Accessibility settings operation failed", null)
            },
        )
    }

    private fun checkAttached() {
        if (closed) fail("closed", "Accessibility settings are detached")
    }

    private fun fail(code: String, message: String): Nothing = throw SettingsFailure(code, message)

    private class SettingsFailure(val code: String, message: String) : Exception(message)

    private companion object {
        const val PREFIX = "accessibilitySettings"
        val asrPlugin = "${AsrManager.PLUGIN_PKG}/${AsrManager.PLUGIN_SERVICE}"
        val rates = setOf("-20%", "-10%", "+0%", "+10%", "+20%", "+30%")
        val voiceFields = setOf(
            "mode", "preferredRecognizer", "cloudEndpoint", "cloudModel", "cloudApiKey",
            "ttsEnabled", "ttsVoice", "ttsRate",
        )
    }
}
