package app.dsh.mobile.engine

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LinuxDnsWatchdogTest {
    private val proxy = LinuxDnsProxy

    @After fun stop() = proxy.stop()

    @Test fun staleProbeCannotPublishADeadPort() {
        val port = proxy.start()
        assertTrue(port > 0)
        val last = proxy.javaClass.getDeclaredField("lastProbeOkAt").apply { isAccessible = true }
            .get(proxy) as java.util.concurrent.atomic.AtomicLong
        last.set(System.currentTimeMillis() - 61_000L)
        assertEquals(0, proxy.currentPort())
        proxy.watchdogTick({ true }) { error("healthy listener must not be replaced") }
        assertEquals(port, proxy.currentPort())
    }

    @Test fun nextTickRetriesWithoutExternalStartAndKeepsPublishedPort() {
        val original = proxy.start()
        assertTrue(original > 0)
        var retries = 0
        fun tick() = proxy.watchdogTick({ false }) {
            if (++retries == 1) 0 else proxy.start()
        }

        tick()
        assertEquals(0, retries)
        tick()
        assertEquals(1, retries)
        assertEquals(0, proxy.currentPort())
        tick()
        assertEquals(2, retries)
        // A tick must retry immediately, even if the OS has not released the old sockets yet.
        val deadline = System.nanoTime() + 2_000_000_000L
        while (proxy.currentPort() == 0 && System.nanoTime() < deadline) {
            Thread.sleep(10)
            val before = retries
            tick()
            assertEquals(before + 1, retries)
        }
        assertEquals(original, proxy.currentPort())
        val recovered = retries
        tick()
        assertEquals(recovered, retries)
    }

    @Test fun stopCancelsOutstandingRetry() {
        assertTrue(proxy.start() > 0)
        var retries = 0
        fun tick() = proxy.watchdogTick({ false }) { retries++; 0 }
        repeat(2) { tick() }
        assertEquals(1, retries)
        proxy.stop()
        repeat(2) { tick() }
        assertEquals(1, retries)
        assertEquals(0, proxy.currentPort())
    }

    @Test fun oldProbeDoesNotCountAgainstRestartedListener() {
        assertTrue(proxy.start() > 0)
        var retries = 0
        var restarted = 0
        proxy.watchdogTick({
            proxy.stop()
            restarted = proxy.start()
            false
        }) { retries++; 0 }
        assertTrue(restarted > 0)
        proxy.watchdogTick({ false }) { retries++; 0 }
        assertEquals(0, retries)
        assertEquals(restarted, proxy.currentPort())
    }
}
