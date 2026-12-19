package app.dsh.mobile.engine

import app.dsh.mobile.DshAccessibilityService.StepResult

/** Shared production sequence. Only device I/O and pacing are supplied by the service. */
internal object BatchRunner {
    fun run(
        steps: List<Map<String, Any?>>,
        stopOnError: Boolean = true,
        deadline: Long = Long.MAX_VALUE,
        stop: () -> String? = { null },
        blocked: (Map<String, Any?>) -> String? = { null },
        before: () -> Unit = {},
        progress: (Int, Int, String) -> Unit = { _, _, _ -> },
        after: (Int) -> Unit = {},
        pause: (Long, () -> Unit) -> Unit = ::batchPause,
        settle: (() -> Unit) -> Boolean = { true },
        verify: (String, Boolean, Long, () -> Unit) -> Boolean,
        execute: (Map<String, Any?>, () -> Unit, () -> Unit) -> Boolean,
    ): List<StepResult> {
        val results = mutableListOf<StepResult>()
        fun checkStop() {
            if (System.nanoTime() >= deadline) throw BatchStop("timeout")
            if (Thread.currentThread().isInterrupted) throw BatchStop("interrupted")
            stop()?.let { throw BatchStop(it) }
        }
        steps.forEachIndexed { i, step ->
            val type = (step["type"] as? String).orEmpty()
            val assertion = step["assert"] as? Map<*, *>
            val retry = step["retry"] as? Map<*, *>
            val backoff = ((retry?.get("backoffMs") as? Number)?.toLong() ?: 400L).coerceIn(0L, 5000L)
            var attempted = false
            var retries = 0
            var asserted: Boolean? = null
            var ok = false
            var detail = ""
            fun guard() {
                checkStop()
                blocked(step)?.let { throw BatchStop(it) }
                checkStop()
            }
            try {
                checkStop()
                progress(i, steps.size, type)
                before()
                for (attempt in 0..BatchContract.retries(step)) {
                    if (attempt > 0) pause(backoff, ::checkStop)
                    guard()
                    retries = attempt
                    attempted = true
                    asserted = null
                    ok = execute(step, ::checkStop, ::guard)
                    detail = if (ok) "" else when (type) {
                        "tap" -> "no matching node or tap rejected; refresh screen"
                        "input" -> "no editable field focused or input rejected"
                        "key" -> "unknown or rejected action; use action or key"
                        "scroll_find" -> "not found after scrolling or tap rejected"
                        "idle", "wait" -> "condition not met or screen unavailable"
                        "swipe", "long_press" -> "gesture rejected; check coordinates"
                        else -> "unknown step type: $type"
                    }
                    checkStop()
                    if (ok && assertion != null) {
                        val text = (assertion["text"] ?: assertion["query"]) as String
                        val timeout = (assertion["timeoutMs"] as? Number)?.toLong() ?: 3000L
                        asserted = verify(text, assertion["gone"] == true, timeout, ::checkStop)
                        ok = asserted == true
                        if (!ok) detail = "assert failed or screen unavailable; verify before retrying"
                    }
                    if (ok) break
                }
                if (!ok && retry != null && step["idempotent"] != true) detail += " | retry skipped: not idempotent"
                if (ok && asserted == null && type in setOf("tap", "long_press", "swipe", "input")) {
                    if (!settle(::checkStop)) detail = "dispatched; stability unconfirmed"
                }
                checkStop()
            } catch (e: BatchStop) {
                results.add(StepResult(i, type, false, "aborted: ${e.message}", retries, asserted, attempted, e.reason))
                return results
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                results.add(StepResult(i, type, false, "aborted: interrupted", retries, asserted, attempted, "interrupted"))
                return results
            } catch (e: Exception) {
                results.add(StepResult(i, type, false, e.message.orEmpty(), retries, asserted, attempted, "execution_error"))
                return results
            }
            val reason = when {
                ok -> null
                asserted == false -> "assertion_failed"
                else -> "step_failed"
            }
            results.add(StepResult(i, type, ok, detail, retries, asserted, stopReason = reason))
            if (!ok && step["optional"] != true && stopOnError) return results
            runCatching { after(i) }
        }
        return results
    }

    private class BatchStop(val reason: String, message: String = reason) : Exception(message)

    fun batchPause(ms: Long, checkStop: () -> Unit) {
        val end = System.nanoTime() + ms * 1_000_000L
        while (true) {
            checkStop()
            val left = end - System.nanoTime()
            if (left <= 0L) return
            Thread.sleep((left / 1_000_000L).coerceIn(1L, 100L))
        }
    }
}
