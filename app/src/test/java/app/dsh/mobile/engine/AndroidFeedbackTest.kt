package app.dsh.mobile.engine

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.util.concurrent.*
import java.util.concurrent.atomic.AtomicInteger

class AndroidFeedbackTest {
    @Test fun diffResetDiscardsPreviousScreen() {
        val baseline = ScreenDiffBaseline()
        val empty = emptySet<String>() to emptySet<String>()
        assertEquals(empty, baseline.update(setOf("a"), false))
        assertEquals(setOf("b") to setOf("a"), baseline.update(setOf("b"), false))
        assertEquals(empty, baseline.update(setOf("c"), true))
        assertEquals(setOf("d") to emptySet<String>(), baseline.update(setOf("c", "d"), false))
    }

    @Test fun catalogExamplesDecodeAsRealSteps() {
        val batch = EndpointCatalog.all().single { it.id == "batch" }
        val body = JSONObject(requireNotNull(batch.body))
        assertEquals("tap", BatchContract.decode(body).single()["type"])
        val example = JSONObject(batch.examples.first().substringAfter("'").substringBeforeLast("'"))
        assertEquals("back", BatchContract.decode(example).single()["action"])
    }

    @Test fun probeFailureIsNotPermissionDenial() {
        assertEquals("probe_timeout", ChannelState.probe(50) { Thread.sleep(5000); "ready" })
        assertEquals("probe_failed", ChannelState.probe(500) { error("binder") })
        assertEquals("not_authorized", ChannelState.probe(500) { "not_authorized" })
    }

    @Test fun rejectedGesturesCannotMaskRealTouches() {
        val ledger = TouchLedger()
        assertFalse(ledger.dispatch(101) { false })
        assertThrows(IllegalStateException::class.java) { ledger.dispatch(102) { error("failed") } }
        assertEquals(0, ledger.count())
        ledger.touch(103)
        assertTrue(ledger.interfered(100))
    }

    @Test fun pausedDuringLookupStopsBeforeWriting() {
        var paused = false
        var writes = 0
        val step = mapOf("type" to "input", "text" to "test")
        val result = BatchRunner.run(listOf(step), stop = { if (paused) "paused" else null },
            verify = { _, _, _, _ -> false }, execute = { _, _, guard ->
                paused = true
                guard()
                writes++
                true
            }).single()
        assertEquals("paused", result.stopReason)
        assertEquals(0, writes)
    }

    @Test fun blockedReaderIsClosedAfterProcessExit() {
        val closed = CountDownLatch(1)
        val stuck = object : java.io.InputStream() {
            override fun read(): Int { closed.await(4, TimeUnit.SECONDS); return -1 }
            override fun close() { closed.countDown() }
        }
        val result = CommandReceipt.collect(1500) {
            CommandStreams({ stuck }, { ByteArrayInputStream(byteArrayOf()) }, { 0 }, {})
        }
        assertTrue(closed.await(1, TimeUnit.SECONDS))
        assertFalse(result.complete)
        assertFalse(result.json().getBoolean("ok"))
    }

    @Test fun nestedSteps() {
        val body = JSONObject("""{"steps":[{"type":"tap","idempotent":true,"retry":{"times":2},"assert":{"text":"done","gone":false}}]}""")
        val step = BatchContract.decode(body).single()
        assertEquals("done", (step["assert"] as Map<*, *>)["text"])
        assertEquals(2, BatchContract.retries(step))
        assertEquals(0, BatchContract.retries(step - "idempotent"))
        assertTrue(BatchContract.budget(listOf(step), 2000) >= 15000L)
    }

    @Test fun malformedStepsFailBeforeDispatch() {
        for (bad in listOf(""""assert":true""", """"assert":{}""", """"retry":{"times":1.5}""", """"assert":{"text":"ok","gone":"false"}""", """"expectPkg":null""")) {
            val e = assertThrows(IllegalArgumentException::class.java) {
                BatchContract.decode(JSONObject("""{"steps":[{"type":"tap",$bad}]}"""))
            }
            assertTrue(e.message!!.contains("steps[0]"))
        }
    }

    @Test fun timedOutMutationNeverReplays() {
        val pool = Executors.newSingleThreadExecutor()
        val calls = AtomicInteger()
        try {
            pool.submit {}.get()
            val result = BatchContract.once(pool, 150) { calls.incrementAndGet(); Thread.sleep(3000) }
            assertNull(result)
            pool.submit {}.get(1, TimeUnit.SECONDS)
            assertEquals(1, calls.get())
        } finally { pool.shutdownNow() }
    }

    @Test fun touchClassificationIsStable() {
        val t = TouchLedger()
        t.expect(101); t.touch(120)
        repeat(3) { assertFalse(t.interfered(100)) }
        t.touch(150); t.expect(151); t.touch(155)
        repeat(3) { assertTrue(t.interfered(100)) }
        assertFalse(t.interfered(150))
        t.expect(200); t.touch(3000)
        assertTrue(t.interfered(200))
    }

    @Test fun unknownScreenDoesNotProveAbsence() {
        assertFalse(BatchContract.matches(null, true))
        assertFalse(BatchContract.matches(null, false))
        assertTrue(BatchContract.matches(false, true))
        assertTrue(BatchContract.matches(true, false))
    }

    private fun runCommand(code: Int, delay: Long = 0, stderr: Int = 0, timeout: Long = 2000): CommandReceipt =
        CommandReceipt.collect(timeout) {
            CommandStreams({ ByteArrayInputStream("partial".toByteArray()) },
                { ByteArrayInputStream(ByteArray(stderr) { 65 }) },
                { Thread.sleep(delay); code }, {})
        }

    @Test fun actualExitAndTruncation() {
        val failed = runCommand(7).json()
        assertFalse(failed.getBoolean("ok")); assertFalse(failed.getBoolean("exit_ok"))
        assertEquals(7, failed.getInt("exit_code")); assertEquals(7, CommandReceipt.cliCode(failed.toString()))
        val huge = runCommand(0, stderr = 500000).json()
        assertTrue(huge.getBoolean("exit_ok")); assertTrue(huge.getBoolean("truncated"))
        assertEquals(262144, huge.getString("output").length)
        assertFalse(huge.getBoolean("output_complete"))
        assertEquals(0, CommandReceipt.cliCode(runCommand(0).json().toString()))
    }

    @Test fun slowAndBrokenCommandsNeverSucceed() {
        val partial = runCommand(0, delay = 2000, timeout = 200).json()
        assertTrue(partial.getBoolean("timed_out")); assertTrue(partial.isNull("exit_code"))
        assertEquals("partial", partial.getString("output")); assertEquals(124, CommandReceipt.cliCode(partial.toString()))
        val broken = CommandReceipt.collect(500) { error("start failed") }.json()
        assertFalse(broken.getBoolean("ok")); assertEquals(125, CommandReceipt.cliCode(broken.toString()))
        assertEquals(125, CommandReceipt.cliCode("{}"))
    }

    private val retryPlan = BatchContract.decode(JSONObject("""{"steps":[
        {"type":"tap","text":"test","idempotent":true,"retry":{"times":2,"backoffMs":1},"assert":{"text":"done"}},
        {"type":"key","action":"back"}]}"""))

    @Test fun takeoverBetweenStepsStopsBeforeDispatch() {
        var calls = 0
        var stopped = false
        val result = BatchRunner.run(retryPlan, stop = { if (stopped) "user_interference" else null },
            after = { stopped = true }, verify = { _, _, _, _ -> true }, execute = { _, _, _ -> calls++; true })
        assertEquals(1, calls)
        assertEquals(listOf(true, false), result.map { it.attempted })
        assertTrue(result[0].ok && result[0].asserted == true)
        assertEquals("user_interference", result[1].stopReason)
    }

    @Test fun takeoverInBackoffNeverReplays() {
        var stopped = false
        var calls = 0
        val result = BatchRunner.run(retryPlan, stop = { if (stopped) "user_interference" else null },
            pause = { _, _ -> stopped = true }, verify = { _, _, _, _ -> false },
            execute = { _, _, _ -> calls++; true }).single()
        assertEquals(1, calls)
        assertEquals(0, result.retries)
        assertTrue(result.attempted)
        assertEquals("user_interference", result.stopReason)
    }

    @Test fun onlyExplicitlyIdempotentActionsCanRepeat() {
        for (safe in listOf(false, true)) {
            var calls = 0
            val result = BatchRunner.run(listOf(retryPlan.first() + ("idempotent" to safe)),
                verify = { _, _, _, _ -> calls == 2 }, execute = { _, _, _ -> calls++; true }).single()
            assertEquals(if (safe) 2 else 1, calls)
            assertEquals(safe, result.ok)
            assertEquals(safe, result.asserted)
            assertEquals(calls - 1, result.retries)
        }
    }

    @Test fun expiredBatchCannotStart() {
        val result = BatchRunner.run(retryPlan, deadline = System.nanoTime() - 1,
            verify = { _, _, _, _ -> error("unexpected assertion") },
            execute = { _, _, _ -> error("unexpected action") }).single()
        assertFalse(result.attempted)
        assertEquals("timeout", result.stopReason)
    }

    @Test fun deniedStatusIsNotFalse() {
        val unavailable = JSONObject()
        assertSame(JSONObject.NULL, statusValue(unavailable, "bt") { throw SecurityException() })
        assertEquals("permission_denied", unavailable.getString("bt"))
        assertEquals(false, statusValue(unavailable, "wifi") { false })
        assertFalse(unavailable.has("wifi"))
    }

    @Test fun httpExitCodeUsesStructuredOk() {
        assertEquals(0, BatchContract.cliCode("{\"ok\":true}"))
        assertEquals(1, BatchContract.cliCode("{\"ok\":false}"))
        assertEquals(125, BatchContract.cliCode("{\"output\":\"exit_code:0\"}"))
        assertEquals(125, BatchContract.cliCode("not-json"))
    }

    @Test fun statusDoesNotInventAvailability() {
        assertEquals("disabled", ChannelState.shizuku(false, true, true))
        assertEquals("offline", ChannelState.shizuku(true, false, true))
        assertEquals("not_authorized", ChannelState.shizuku(true, true, false))
        assertEquals("ready", ChannelState.shizuku(true, true, true))
    }
}
