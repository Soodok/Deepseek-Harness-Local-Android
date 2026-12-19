package app.dsh.mobile.engine

import org.json.JSONObject
import java.io.InputStream
import java.util.concurrent.*
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

internal class CommandStreams(
    val stdout: () -> InputStream,
    val stderr: () -> InputStream,
    val waitForExit: () -> Int,
    val destroy: () -> Unit,
)

internal data class CommandReceipt(
    val exitCode: Int?, val timedOut: Boolean, val output: String, val truncated: Boolean,
    val complete: Boolean, val elapsedMs: Long, val error: String?,
) {
    fun json(): JSONObject = JSONObject().apply {
        put("channel", "shizuku")
        put("ok", exitCode == 0 && !timedOut && error == null)
        put("exit_ok", exitCode == 0 && !timedOut)
        put("exit_code", exitCode ?: JSONObject.NULL)
        put("timed_out", timedOut)
        put("elapsed_ms", elapsedMs)
        put("output", output)
        put("truncated", truncated)
        put("output_complete", complete && !truncated)
        if (error != null) put("error", error)
        if (timedOut || exitCode == null) put("hint", "Check current state before retrying. Side effects may already have occurred.")
    }

    companion object {
        private const val LIMIT = 262_144
        // No queue: a blocked binder must not start a stale command later.
        private val workers = ThreadPoolExecutor(0, 12, 30, TimeUnit.SECONDS, SynchronousQueue(),
            ThreadFactory { r -> Thread(r, "dsh-shz").apply { isDaemon = true } })
        private val slots = Semaphore(3)
        // A hung waitFor or pipe read must not occupy the destroy executor.
        private val cleanup = ThreadPoolExecutor(3, 3, 30, TimeUnit.SECONDS, ArrayBlockingQueue(12),
            ThreadFactory { r -> Thread(r, "dsh-shz-cleanup").apply { isDaemon = true } })

        private class Drain {
            val stream = AtomicReference<InputStream?>()
            @Volatile var task: Future<*>? = null
            val stopped = AtomicBoolean()

            fun cancel() {
                stopped.set(true)
                task?.cancel(true)
                stream.getAndSet(null)?.let { source -> runCatching { source.close() } }
            }
        }

        fun cliCode(body: String): Int = runCatching {
            val obj = JSONObject(body)
            val code = obj.optInt("exit_code", -1)
            when {
                obj.optBoolean("timed_out") -> 124
                code in 1..255 -> code
                code == 0 && obj.optBoolean("ok") -> 0
                else -> 125
            }
        }.getOrDefault(125)

        fun collect(timeoutMs: Long, start: () -> CommandStreams): CommandReceipt {
            if (!slots.tryAcquire()) return CommandReceipt(null, false, "", false, false, 0, "busy")
            val t0 = System.nanoTime()
            val end = t0 + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
            val buffer = StringBuilder()
            val clipped = AtomicBoolean()
            val cancelled = AtomicBoolean()
            val live = AtomicReference<CommandStreams?>()
            val readFailure = AtomicBoolean()
            val exit = AtomicReference<Int?>()
            val done = CountDownLatch(1)
            val failure = AtomicReference<String?>()
            val stdout = Drain()
            val stderr = Drain()
            fun drain(pipe: Drain, open: () -> InputStream) = workers.submit {
                try {
                    val source = open()
                    pipe.stream.set(source)
                    source.bufferedReader().use { input ->
                        val chars = CharArray(4096)
                        while (!pipe.stopped.get()) {
                            val count = input.read(chars)
                            if (count < 0) break
                            synchronized(buffer) {
                                val keep = minOf(count, LIMIT - buffer.length)
                                buffer.append(chars, 0, keep)
                                if (keep < count) clipped.set(true)
                            }
                        }
                    }
                } catch (_: Exception) { readFailure.set(true) }
                finally { pipe.stream.set(null) }
            }.also { pipe.task = it }
            fun terminate() {
                val proc = live.getAndSet(null) ?: return
                runCatching { proc.destroy() }
            }
            try {
                workers.execute {
                    try {
                        if (cancelled.get() || System.nanoTime() >= end) return@execute
                        val proc = start()
                        live.set(proc)
                        if (cancelled.get()) { terminate(); return@execute }
                        val out = drain(stdout, proc.stdout)
                        val err = drain(stderr, proc.stderr)
                        exit.set(proc.waitForExit())
                        live.set(null)
                        val flushEnd = minOf(end, System.nanoTime() + 300_000_000L)
                        for (reader in listOf(out, err)) {
                            try { reader.get(maxOf(0L, flushEnd - System.nanoTime()), TimeUnit.NANOSECONDS) }
                            catch (_: TimeoutException) { readFailure.set(true) }
                        }
                    } catch (e: Exception) {
                        failure.set(if (e is RejectedExecutionException) "busy" else "process_error")
                    } finally {
                        if (readFailure.get() || failure.get() != null || cancelled.get()) {
                            stdout.cancel()
                            stderr.cancel()
                            terminate()
                        }
                        slots.release()
                        done.countDown()
                    }
                }
            } catch (_: RejectedExecutionException) {
                slots.release()
                return CommandReceipt(null, false, "", false, false, 0, "busy")
            }
            val finished = try { done.await(maxOf(0L, end - System.nanoTime()), TimeUnit.NANOSECONDS) }
            catch (_: InterruptedException) { Thread.currentThread().interrupt(); false }
            val code = exit.get()
            if (!finished) {
                cancelled.set(true)
                try {
                    cleanup.execute { terminate() }
                } catch (_: RejectedExecutionException) {
                    failure.set("cleanup_busy")
                }
                stdout.cancel()
                stderr.cancel()
            }
            val timedOut = !finished && code == null
            val error = when {
                timedOut -> "timeout"
                failure.get() != null -> failure.get()
                code == null -> "exit_unknown"
                code != 0 -> "nonzero_exit"
                readFailure.get() || !finished -> "output_incomplete"
                else -> null
            }
            val output = synchronized(buffer) { buffer.toString().dropLastWhile { it.isHighSurrogate() } }
            return CommandReceipt(code, timedOut, output, clipped.get(),
                finished && !readFailure.get() && code != null, (System.nanoTime() - t0) / 1_000_000, error)
        }
    }
}
