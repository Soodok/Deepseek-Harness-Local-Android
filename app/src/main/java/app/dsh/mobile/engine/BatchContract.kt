package app.dsh.mobile.engine

import org.json.JSONObject
import java.util.concurrent.*

internal object BatchContract {
    private fun fields(obj: JSONObject) = obj.keys().asSequence().associateWith { obj.get(it) }

    fun decode(body: JSONObject): List<Map<String, Any?>> {
        val steps = requireNotNull(body.optJSONArray("steps")) { "missing steps array" }
        require(steps.length() in 1..50) { "steps must contain 1..50 items" }
        for (flag in listOf("abortOnInterference", "stopOnError")) {
            require(!body.has(flag) || body.opt(flag) is Boolean) { "$flag must be boolean" }
        }
        return (0 until steps.length()).map { index ->
            val path = "steps[$index]"
            val obj = requireNotNull(steps.optJSONObject(index)) { "$path must be an object" }
            val step = fields(obj).toMutableMap()
            require(!(step["type"] as? String).isNullOrBlank()) { "$path.type required" }
            for (name in listOf("optional", "idempotent", "gone")) {
                require(name !in step || step[name] is Boolean) { "$path.$name must be boolean" }
            }
            for (key in listOf("expectPkg", "rid")) {
                require(key !in step || !(step[key] as? String).isNullOrBlank()) { "$path.$key must be a nonempty string" }
            }
            for (name in listOf("assert", "retry")) {
                if (!obj.has(name)) continue
                val cfg = fields(requireNotNull(obj.optJSONObject(name)) { "$path.$name must be an object" })
                fun integer(key: String, range: LongRange) {
                    if (key !in cfg) return
                    val n = cfg[key] as? Number
                    require(n != null && n.toDouble() == n.toLong().toDouble() && n.toLong() in range) {
                        "$path.$name.$key must be an integer in $range"
                    }
                }
                if (name == "assert") {
                    require(!((cfg["text"] ?: cfg["query"]) as? String).isNullOrBlank()) { "$path.assert.text required" }
                    require("gone" !in cfg || cfg["gone"] is Boolean) { "$path.assert.gone must be boolean" }
                    integer("timeoutMs", 200L..15_000L)
                } else {
                    require("times" in cfg) { "$path.retry.times required" }
                    integer("times", 0L..5L)
                    integer("backoffMs", 0L..5_000L)
                }
                step[name] = cfg
            }
            step
        }
    }

    fun retries(step: Map<String, Any?>): Int {
        if (step["idempotent"] != true) return 0
        val retry = step["retry"] as? Map<*, *> ?: return 0
        return ((retry["times"] as? Number)?.toInt() ?: 0).coerceIn(0, 5)
    }

    fun budget(steps: List<Map<String, Any?>>, settleMs: Long): Long = (5_000L + steps.sumOf { step ->
        val retry = step["retry"] as? Map<*, *>
        val post = step["assert"] as? Map<*, *>
        val verify = if (post == null) 0L else (post["timeoutMs"] as? Number)?.toLong() ?: 3000L
        val delay = (retry?.get("backoffMs") as? Number)?.toLong() ?: 400L
        val wait = when (step["type"]) {
            "sleep" -> (step["ms"] as? Number)?.toLong()?.coerceIn(0, 10000) ?: 500L
            "wait", "idle" -> (step["timeoutMs"] as? Number)?.toLong()?.coerceIn(0, 60000) ?: 5000L
            "scroll_find" -> ((step["maxSwipes"] ?: step["max"]) as? Number)?.toLong()?.coerceIn(1, 30)?.times(900L) ?: 7200L
            else -> 0L
        }
        val n = retries(step)
        settleMs + (1 + n) * (1500L + verify + wait) + n * delay
    }).coerceAtMost(600_000L)

    fun cliCode(json: String): Int = runCatching {
        when (JSONObject(json).opt("ok")) {
            true -> 0
            false -> 1
            else -> 125
        }
    }.getOrDefault(125)

    fun matches(found: Boolean?, gone: Boolean) = found != null && found != gone

    fun <T> once(pool: ExecutorService, ms: Long, block: () -> T): Result<T>? {
        val future = pool.submit(Callable { block() })
        return try { Result.success(future.get(ms, TimeUnit.MILLISECONDS)) }
        catch (_: TimeoutException) { future.cancel(true); null }
        catch (e: InterruptedException) { future.cancel(true); Thread.currentThread().interrupt(); Result.failure(e) }
        catch (e: ExecutionException) { Result.failure(e.cause ?: e) }
    }
}

/** One baseline per service, never shared between service instances. */
internal class ScreenDiffBaseline {
    private var previous: Set<String>? = null

    fun update(now: Set<String>, reset: Boolean): Pair<Set<String>, Set<String>> {
        val old = previous
        previous = now
        if (reset || old == null) return emptySet<String>() to emptySet()
        return (now - old) to (old - now)
    }
}

/** Classify each event at arrival. Queries must not consume touch credits. */
internal class TouchLedger {
    private class Credit(val at: Long)
    private val pending = java.util.ArrayDeque<Credit>()
    private var external = 0L
    @Synchronized private fun register(at: Long): Credit {
        if (pending.size >= 64) pending.removeFirst()
        return Credit(at).also { pending.addLast(it) }
    }
    fun expect(at: Long) { register(at) }

    fun dispatch(at: Long, send: () -> Boolean): Boolean {
        val credit = register(at)
        var accepted = false
        try {
            accepted = send()
            return accepted
        } finally {
            if (!accepted) synchronized(this) { pending.remove(credit) }
        }
    }
    @Synchronized fun touch(at: Long) {
        while (pending.isNotEmpty() && at - pending.first.at > 750L) pending.removeFirst()
        if (pending.isNotEmpty() && pending.first.at <= at) pending.removeFirst() else external = at
    }
    @Synchronized fun interfered(since: Long) = external > since
    @Synchronized fun count() = pending.size
}

internal object ChannelState {
    private val probes = ThreadPoolExecutor(0, 2, 30, TimeUnit.SECONDS, SynchronousQueue(),
        ThreadFactory { r -> Thread(r, "dsh-shz-status").apply { isDaemon = true } })

    fun probe(timeoutMs: Long, read: () -> String): String = try {
        BatchContract.once(probes, timeoutMs, read)?.getOrDefault("probe_failed") ?: "probe_timeout"
    } catch (_: RejectedExecutionException) {
        "probe_busy"
    }

    fun current(ctx: android.content.Context): String {
        if (!CapabilityGate.enabled(ctx, CapabilityGate.SHIZUKU)) return "disabled"
        return probe(800L) {
            val running = rikka.shizuku.Shizuku.pingBinder()
            val granted = running && rikka.shizuku.Shizuku.checkSelfPermission() ==
                android.content.pm.PackageManager.PERMISSION_GRANTED
            shizuku(true, running, granted)
        }
    }

    fun shizuku(enabled: Boolean, running: Boolean, granted: Boolean) = when {
        !enabled -> "disabled"
        !running -> "offline"
        !granted -> "not_authorized"
        else -> "ready"
    }
}
