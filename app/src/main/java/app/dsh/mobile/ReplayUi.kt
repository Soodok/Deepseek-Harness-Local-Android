package app.dsh.mobile

import org.json.JSONObject

internal object ReplayUi {
    data class OverlayControls(val showResume: Boolean, val canToggle: Boolean)

    fun overlayControls(task: PhoneTask): OverlayControls {
        val snapshot = task.snapshot()
        val resume = !snapshot.allowed || snapshot.stopped
        return OverlayControls(resume, !resume || snapshot.callsInFlight == 0)
    }

    fun toggleOperations(task: PhoneTask, resume: Boolean) = task.changeAllowed(resume, fromOverlay = true)

    fun justNow(timestamp: Long, now: Long) = timestamp > 0 && now >= timestamp && now - timestamp < 60_000L

    fun relativeTime(ctx: android.content.Context, timestamp: Long): CharSequence {
        val now = System.currentTimeMillis()
        return if (justNow(timestamp, now)) ctx.getString(R.string.fb_just_now)
        else android.text.format.DateUtils.getRelativeTimeSpanString(timestamp, now, 60_000L)
    }

    fun stats(ctx: android.content.Context, steps: Int, hits: Int): String {
        val reuses = ctx.resources.getQuantityString(R.plurals.fb_reuse_count, hits, hits)
        return ctx.resources.getQuantityString(R.plurals.fb_step_stats, steps, steps, reuses)
    }

    fun outcome(decision: String, verified: Boolean, code: String): Int = when {
        decision == "ok" -> if (verified) R.string.fb_verified else R.string.fb_attempt
        code.isNotBlank() && code != "completed" -> reason(code)
        decision == "refused" -> R.string.fb_not_run
        decision == "unknown" -> R.string.fb_unknown
        else -> R.string.fb_failed
    }

    fun summary(o: JSONObject): Int = when (o.opt("ok")) {
        true -> if (o.opt("verified") == true && !o.optBoolean("fallback")) R.string.fb_verified else R.string.fb_attempt
        false -> reason(o.optString("reason"))
        else -> R.string.fb_unknown
    }

    fun reason(code: String): Int = when (code.substringBefore(":")) {
        "anchor-mismatch", "no-anchor" -> R.string.fb_anchor
        "verify-failed", "assertion_failed" -> R.string.fb_verify_failed
        "protected-page", "protected_page" -> R.string.fb_protected
        "pkg-changed", "pkg-mismatch", "foreground_changed" -> R.string.fb_changed
        "interrupted", "stopped", "aborted" -> R.string.fb_stopped
        "user_interference" -> R.string.fb_interference
        "paused" -> R.string.overlay_allow_ai_off_short
        "timeout", "budget" -> R.string.fb_timeout
        "disabled" -> R.string.mem_badge_disabled
        else -> R.string.fb_failed
    }

    fun action(type: String) = when (type) {
        "tap", "tap_id", "tap_text", "long_press" -> R.string.a11y_action_tap
        "input" -> R.string.a11y_action_input
        "key", "launch" -> R.string.a11y_action_key
        "swipe", "scroll", "scroll_find" -> R.string.a11y_action_swipe
        "wait", "idle", "sleep" -> R.string.fb_wait
        else -> R.string.overlay_state_working
    }
}
