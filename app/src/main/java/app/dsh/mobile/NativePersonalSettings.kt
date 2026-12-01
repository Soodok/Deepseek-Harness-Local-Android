package app.dsh.mobile

import app.dsh.mobile.engine.AgentContextSeed
import app.dsh.mobile.engine.EngineConfig
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

internal class NativePersonalSettings(private val activity: NativeChatActivity) {
    private val context get() = activity.applicationContext
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var closed = false

    // Only the executor accesses the snapshot, so two sends cannot consume it.
    private var pendingFeedback: FeedbackPreview? = null

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "personalSettingsReadInstructions" -> background(result) {
                readInstructions()
            }
            "personalSettingsSaveInstructions" -> background(result) {
                val original = requireNotNull(call.argument<String>("original"))
                val text = requireNotNull(call.argument<String>("text")).trim()
                if (readInstructions() != original) throw Failure("instructions_conflict")
                if (USER_SECTION_BEGIN in text || USER_SECTION_END in text) {
                    throw Failure("instructions_invalid")
                }
                AgentContextSeed.writeUserSection(context, text.ifEmpty { null })
                readInstructions().also {
                    if (it != text) throw Failure("instructions_save_failed")
                }
            }
            "personalSettingsPreviewFeedback" -> background(result) {
                previewFeedback(call)
            }
            "personalSettingsSendFeedback" -> background(result) {
                val preview = pendingFeedback
                if (preview == null || preview.id != call.argument<String>("id")) {
                    throw Failure("report_preview_expired")
                }
                ReportBundle.post(preview.draft).also { pendingFeedback = null }
            }
            "personalSettingsDiscardFeedback" -> background(result) {
                if (pendingFeedback?.id == call.argument<String>("id")) pendingFeedback = null
                null
            }
            "personalSettingsDeveloperEnabled" -> background(result) {
                DeveloperModePrefs.isEnabled(context)
            }
            "personalSettingsDisableDeveloper" -> background(result) {
                DeveloperModePrefs.setEnabled(context, false)
                DeveloperModePrefs.isEnabled(context)
            }
            else -> return false
        }
        return true
    }

    private fun readInstructions(): String {
        val file = File(EngineConfig.dshHome(context), "AGENTS.md")
        check(!file.exists() || (file.isFile && file.canRead()))
        return AgentContextSeed.readUserSection(context).orEmpty()
    }

    private fun previewFeedback(call: MethodCall): Map<String, String> {
        pendingFeedback = null
        val title = ReportBundle.redact(call.argument<String>("title").orEmpty())
        val body = ReportBundle.redact(call.argument<String>("body").orEmpty())
        val contact = ReportBundle.redact(call.argument<String>("contact").orEmpty())
        require(title.isNotBlank() || body.isNotBlank())
        val draft = ReportBundle.collect(
            ctx = context,
            title = title,
            body = body,
            contact = contact,
            attachLogs = call.argument<Boolean>("attachLogs") == true,
            attachDevice = call.argument<Boolean>("attachDevice") == true,
        )
        val preview = FeedbackPreview(UUID.randomUUID().toString(), draft)
        pendingFeedback = preview
        return mapOf(
            "id" to preview.id,
            "text" to draft.preview(),
            "installId" to draft.installId,
        )
    }

    private fun background(result: MethodChannel.Result, operation: () -> Any?) {
        if (closed) {
            result.error("personal_settings_closed", null, null)
            return
        }
        io.execute {
            if (closed) return@execute
            val outcome = runCatching(operation)
            activity.runOnUiThread {
                if (closed) return@runOnUiThread
                outcome.fold(result::success) { error ->
                    result.error((error as? Failure)?.code ?: "personal_settings_failed", null, null)
                }
            }
        }
    }

    fun close() {
        if (closed) return
        closed = true
        io.execute { pendingFeedback = null }
        io.shutdown()
    }

    private data class FeedbackPreview(val id: String, val draft: ReportBundle.Draft)
    private class Failure(val code: String) : IllegalStateException()

    private companion object {
        const val USER_SECTION_BEGIN = "<!-- >>> user instructions (app never edits below) >>> -->"
        const val USER_SECTION_END = "<!-- <<< user instructions <<< -->"
    }
}
