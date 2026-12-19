package app.dsh.mobile.engine

import java.io.IOException
import java.util.concurrent.CancellationException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class EngineModeSelectorTest {
    private val selector = EngineModeSelector
    private val ready = LinuxEngineLauncher.Readiness.Ready(
        LinuxEnvironmentManager.Status(LinuxEnvironmentManager.State.READY), "Ubuntu",
    )

    @Test
    fun disablingAfterLinuxPublishesNativeWithoutProbing() {
        selector.resolve(true) { ready }
        assertEquals("Ubuntu", selector.lastDistro)
        val mode = selector.resolve(false) { error("unexpected probe") }
        assertEquals(EngineModeSelector.Mode.NATIVE, mode)
        assertEquals(mode, selector.lastMode)
        assertEquals("", selector.lastDistro)
        assertTrue(selector.resolved)
    }

    @Test
    fun fallbackClearsDistroAndSuccessfulRetryClearsReason() {
        selector.resolve(true) { ready }
        val mode = selector.resolve(true) { LinuxEngineLauncher.Readiness.NeedsPackages("missing node") }
        assertEquals(EngineModeSelector.Mode.NATIVE_FALLBACK, mode)
        assertEquals(mode, selector.lastMode)
        assertEquals("missing node", selector.lastReason)
        assertEquals("", selector.lastDistro)
        selector.resolve(true) { ready }
        assertEquals("", selector.lastReason)
        assertEquals(EngineModeSelector.Mode.LINUX, selector.lastMode)
    }

    @Test
    fun unreadableMarkerFallsBackWithoutPublishingPrivatePaths() {
        val mode = selector.resolve(true) { throw IOException("/private/path") }
        assertEquals(EngineModeSelector.Mode.NATIVE_FALLBACK, mode)
        assertTrue(selector.lastReason.contains("IOException"))
        assertTrue("/private/path" !in selector.lastReason)
    }

    @Test(expected = CancellationException::class)
    fun cancellationIsNotAReadinessFailure() {
        selector.resolve(true) { throw CancellationException() }
    }
}
