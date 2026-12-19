package app.dsh.mobile.engine

import org.json.JSONArray
import org.json.JSONObject

/** Request arguments describe intent. Only the response can establish the outcome. */
internal data class ActionFeedback(val decision: String, val verified: Boolean, val reason: String = "") {
    fun canLearn(successfulSteps: Int) = successfulSteps >= 2 && verified && decision == "ok"

    companion object {
        fun parse(http: Int, response: String): ActionFeedback {
            val obj = runCatching { JSONObject(response) }.getOrNull()
            val reason = obj?.optString("terminationReason").orEmpty().ifBlank {
                obj?.optString("reason").orEmpty().substringBefore(':')
            }
            val interrupted = reason in setOf("paused", "aborted", "user_interference", "interrupted", "stopped") ||
                obj?.optBoolean("userInterference") == true || obj?.optBoolean("stopped") == true
            if (interrupted || http == 409 || http == 403) return ActionFeedback("refused", false, reason)
            if (http == 504 || reason == "timeout" || obj?.optBoolean("timed_out") == true) return ActionFeedback("unknown", false, "timeout")
            if (http !in 200..299 || obj?.opt("ok") == false) return ActionFeedback("error", false, reason)
            if (obj == null || obj.opt("ok") != true) return ActionFeedback("unknown", false)
            val steps = obj.optJSONArray("steps")
            val verified = when {
                obj.optBoolean("optimisticPass") || obj.optBoolean("fallback") -> false
                obj.has("verified") && obj.opt("verified") != true -> false
                obj.has("memoryId") -> obj.opt("verified") == true && steps != null &&
                    loopVerified(steps, allowSkipped = true)
                steps != null -> loopVerified(steps)
                else -> obj.opt("verified") == true
            }
            return ActionFeedback("ok", verified, reason)
        }

        // The current app and a changed postcondition must both match. Checked states
        // retain their v:/o: prefix, so a label alone cannot prove a toggle changed.
        fun replayProof(expected: List<String>, before: Set<String>, after: Set<String>): Boolean {
            if (before.isEmpty() || after.isEmpty()) return false
            val wanted = expected.map { it.trim() }.filter { it.isNotBlank() }
            val packages = wanted.filter { it.startsWith("pkg:") }
            if (!after.containsAll(packages)) return false
            if (packages.isEmpty() && before.filter { it.startsWith("pkg:") }.any { it !in after }) return false
            // A compact node may expose a plain label as d:<contentDescription>.
            // Match that alias on both sides so a change of representation alone
            // cannot verify an action. Keep state, package and input markers distinct.
            fun present(label: String, screen: Set<String>): Boolean {
                if (label in screen) return true
                if (label.startsWith("v:") || label.startsWith("o:") || label.startsWith("p:")) return false
                val plain = label.removePrefix("d:")
                if (plain.isBlank() || plain.startsWith("pkg:") || plain.startsWith("v:") ||
                    plain.startsWith("o:") || plain.startsWith("p:")) return false
                return if (label == plain) "d:$plain" in screen else plain in screen
            }
            val changed = wanted.filter { !it.startsWith("pkg:") && !present(it, before) }
            return changed.isNotEmpty() && changed.all { present(it, after) }
        }

        fun reusable(entry: MemoryEntry, currentVersion: String, now: Long): Boolean {
            if (entry.pending || !entry.isActive() || entry.misses > 0) return false
            if (currentVersion.isBlank() || currentVersion != entry.appVersion) return false
            val last = maxOf(entry.createdAt, entry.lastUsed)
            return last > 0 && now - last in 0L..(90L * 86_400_000L)
        }

        fun loopVerified(steps: JSONArray): Boolean = loopVerified(steps, allowSkipped = false)

        private fun loopVerified(steps: JSONArray, allowSkipped: Boolean): Boolean {
            if (steps.length() == 0) return false
            for (i in 0 until steps.length()) {
                val step = steps.optJSONObject(i) ?: return false
                if (step.optBoolean("optimisticPass") || step.opt("ok") == false || step.opt("attempted") == false) return false
                if (step.opt("asserted") == false) return false
                val status = step.optString("status")
                if (allowSkipped && status == "skipped" && i < steps.length() - 1) continue
                if (status.isNotEmpty() && status != "ok") return false
                if (step.opt("ok") != true && status != "ok") return false
                if (i == steps.length() - 1 && step.opt("verified") != true) return false
            }
            return true
        }

        fun failureCode(reason: String) = when (val key = reason.substringBefore(':')) {
            "anchor-mismatch", "verify-failed", "no-anchor", "unsupported", "action-failed" -> key
            else -> ""
        }

        fun penalize(reason: String) = failureCode(reason).isNotEmpty()
    }
}
