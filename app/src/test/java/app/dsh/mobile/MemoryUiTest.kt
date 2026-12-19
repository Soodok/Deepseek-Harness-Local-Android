package app.dsh.mobile

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class MemoryUiTest {
    @Test fun stopExposesResumeAndNeverReactivatesTheStaleOwner() {
        val task = PhoneTask(clock = { 1_000L })
        assertNull(task.begin())
        val old = task.owner()
        task.callStarted()
        assertTrue(ReplayUi.overlayControls(task).canToggle)
        task.stop()
        val stopping = ReplayUi.overlayControls(task)
        assertTrue(stopping.showResume)
        assertFalse(stopping.canToggle)
        assertFalse(ReplayUi.toggleOperations(task, stopping.showResume))
        assertTrue(task.isStopped())
        task.callEnded(old)
        val ready = ReplayUi.overlayControls(task)
        assertTrue(ready.showResume)
        assertTrue(ready.canToggle)
        assertTrue(ReplayUi.toggleOperations(task, ready.showResume))
        assertFalse(task.isStopped())
        assertFalse(task.isCurrent(old))
        assertEquals(PhoneTask.State.IDLE, task.snapshot().state)
        assertNull(task.begin())
        assertNotEquals(old.lifecycle, task.owner().lifecycle)
    }

    @Test fun expiredStopHoldStillWaitsForInFlightActionAndInvalidatesStaleButton() {
        var now = 1_000L
        val task = PhoneTask(clock = { now })
        assertNull(task.begin())
        val old = task.owner()
        task.callStarted()
        task.stop()
        now += task.stopHoldMs + 1L
        assertFalse(task.isCurrent(old))
        assertNotNull(task.interruptReason())
        assertFalse(task.awaitResume(1L))
        assertNotNull(task.begin())
        val stopping = ReplayUi.overlayControls(task)
        assertTrue(stopping.showResume)
        assertFalse(stopping.canToggle)
        assertFalse(ReplayUi.toggleOperations(task, stopping.showResume))
        assertTrue(task.isAllowed())
        task.callEnded(old)
        assertFalse(task.isCurrent(old))
        assertEquals(PhoneTask.State.IDLE, task.snapshot().state)
        assertFalse(ReplayUi.toggleOperations(task, stopping.showResume))
        val ready = ReplayUi.overlayControls(task)
        assertFalse(ready.showResume)
        assertTrue(ready.canToggle)
        assertNull(task.begin())
        assertNotEquals(old.lifecycle, task.owner().lifecycle)
    }

    @Test fun pauseStillWorksDuringAnActionAndStaleResumeNeverPauses() {
        var now = 1_000L
        val task = PhoneTask(clock = { now })
        assertNull(task.begin())
        task.callStarted()
        assertTrue(ReplayUi.toggleOperations(task, false))
        assertFalse(task.isAllowed())
        assertFalse(ReplayUi.toggleOperations(task, true))
        task.callEnded()
        assertTrue(ReplayUi.toggleOperations(task, true))
        task.stop()
        now += task.stopHoldMs
        assertFalse(ReplayUi.toggleOperations(task, true))
        assertTrue(task.isAllowed())
        assertFalse(ReplayUi.overlayControls(task).showResume)
    }

    @Test fun retryExtendsOnlyTheTimedHoldAndAllStoppedCallsMustReturn() {
        var now = 1_000L
        val task = PhoneTask(clock = { now })
        assertNull(task.begin())
        val old = task.owner()
        task.callStarted()
        task.callStarted()
        task.stop()
        now += task.stopHoldMs - 1
        assertNotNull(task.begin())
        now += task.stopHoldMs - 1
        assertTrue(task.isStopped())
        task.callEnded(old)
        now++
        assertTrue(task.isStopped())
        assertTrue(task.snapshot().stopped)
        assertNotNull(task.begin())
        assertFalse(ReplayUi.overlayControls(task).canToggle)
        task.callEnded(old)
        assertNull(task.begin())
        assertFalse(task.isCurrent(old))
        assertFalse(task.isStopped())
    }

    @Test fun finishingTheReportCannotReleaseAnOutstandingStoppedCall() {
        var now = 1_000L
        val task = PhoneTask(clock = { now })
        assertNull(task.begin())
        task.callStarted()
        task.stop()
        task.finish()
        now += task.stopHoldMs
        assertNotNull(task.interruptReason())
        task.setAllowed(true)
        assertFalse(task.awaitResume(0L))
        assertNotNull(task.begin())
        task.callEnded()
        assertNull(task.interruptReason())
        assertNull(task.begin())
    }

    @Test fun clearingTheHoldStillWaitsForTheStoppedCallThenStartsFresh() {
        val task = PhoneTask(clock = { 1_000L })
        assertNull(task.begin())
        val old = task.owner()
        task.callStarted()
        task.stop()
        task.clearStop()
        assertTrue(task.isStopped())
        assertNotNull(task.begin())
        task.callEnded(old)
        assertNull(task.begin())
        assertTrue(task.snapshot().active)
        assertNotEquals(old.taskId, task.owner().taskId)
    }

    @Test fun justNowHasStrictOneMinuteBoundary() {
        assertTrue(ReplayUi.justNow(1, 60_000))
        assertFalse(ReplayUi.justNow(1, 60_001))
        assertFalse(ReplayUi.justNow(0, 60_000))
        assertFalse(ReplayUi.justNow(70, 69))
    }

    @Test fun overlayShowsOutcomeAndNeverCallsAnInterruptionDone() {
        assertEquals(R.string.fb_interference, ReplayUi.outcome("refused", false, "user_interference"))
        assertEquals(R.string.fb_timeout, ReplayUi.outcome("unknown", false, "timeout"))
        assertEquals(R.string.fb_attempt, ReplayUi.outcome("ok", false, "completed"))
        assertEquals(R.string.fb_verified, ReplayUi.outcome("ok", true, "completed"))
    }
    @Test fun filtersRespectDisabledAndSearch() {
        val row = MemoryEntryAdapter.Row("id", "com.Example", "Weather", "forecast", "disabled", true, 7, 0, 2, 0L)
        assertTrue(row.matches("example", 4))
        assertTrue(row.matches("fore", 0))
        assertFalse(row.matches("Weather", 2))
        assertFalse(row.matches("other", 0))
    }

    @Test fun replaySummaryNeedsAnExplicitVerdict() {
        assertEquals(R.string.fb_unknown, ReplayUi.summary(JSONObject()))
        assertEquals(R.string.fb_attempt, ReplayUi.summary(JSONObject("""{"ok":true}""")))
        assertEquals(R.string.fb_verified, ReplayUi.summary(JSONObject("""{"ok":true,"verified":true}""")))
        assertEquals(R.string.fb_anchor, ReplayUi.summary(JSONObject("""{"ok":false,"reason":"anchor-mismatch: hidden"}""")))
        assertEquals(R.string.fb_stopped, ReplayUi.summary(JSONObject("""{"ok":false,"reason":"interrupted"}""")))
    }
}
