package app.dsh.mobile.engine

import org.junit.Assert.*
import org.junit.Test

class RepairHealthTest {
    @Test fun failedPluginWithNoMissingServiceHasANonzeroWarningAndNoAutomaticRestart() {
        val health = PluginRecovery.Health(false, emptyList(), listOf(
            PluginRecovery.FailedEntry("extra", ""),
            PluginRecovery.FailedEntry("extra", ""),
        ), emptyList())
        val warning = requireNotNull(health.degradation())
        assertEquals(listOf("extra"), warning.findings)
        assertFalse(health.canAutoRecover)
        assertNull(health.copy(timedOut = true).degradation())
        assertNull(health.copy(failedEntries = emptyList()).degradation())
    }

    @Test fun liveHostNeverDiagnosesItsOwnListenerAsAPortConflict() {
        for (state in listOf(
            EngineSupervisor.State.Healthy(3080, "local"),
            EngineSupervisor.State.SafeMode(3080, "local"),
        )) {
            val result = EngineTriage.forState(state) { error("must not inspect stale boot errors") }
            assertEquals("healthy", result.cause.id)
            assertFalse(result.fixes.any { it.kind == EngineTriage.Fix.Kind.RECLAIM_PORT })
        }
    }

    @Test fun degradedLiveHostOnlyOffersNondestructiveActions() {
        val state = EngineSupervisor.State.Healthy(3080, "local",
            degraded = EngineSupervisor.State.Degraded(emptyList(), listOf("plugin-a")))
        val result = EngineTriage.forState(state) { error("must not diagnose boot failure") }
        assertEquals(EngineTriage.Cause.PLUGIN_INACTIVE, result.cause)
        assertTrue(result.evidence.any { "plugin-a" in it })
        assertEquals(listOf(EngineTriage.Fix.Kind.RUN_SELF_CHECK), result.fixes.map { it.kind })
    }

    @Test fun quarantineRequiresUnambiguousEvidence() {
        val failed = PluginRecovery.FailedEntry("a", "plugin/a")
        val rows = mapOf("one" to setOf("a" to "plugin/a"), "two" to setOf("a" to "plugin/b"))
        assertEquals("one", PluginRecovery.matchBundle(rows, listOf(failed)))
        assertNull(PluginRecovery.matchBundle(rows, listOf(failed.copy(name = ""))))
        assertNull(PluginRecovery.matchBundle(rows, listOf(failed.copy(name = "plugin/c"))))
        assertNull(PluginRecovery.matchBundle(rows, listOf(failed, failed.copy(name = "plugin/b"))))
    }

    private fun issue(id: String) = SelfCheck.Item(id, id, SelfCheck.Item.Status.WARN)
    private fun result(vararg items: SelfCheck.Item) = SelfCheck.Report(items.toList(), 0, 1)
    private fun report(after: SelfCheck.Report?, status: FullRepair.Status = FullRepair.Status.CLEAN) =
        FullRepair.Report(null, listOf(FullRepair.Step("test", "test", status)), after, false, 0, 1)

    @Test fun optionalWarningIsNotAFatalBootFailure() {
        val warning = EngineTriage.diagnose(EngineTriage.Facts(logTail = "dsh: warning: 1 entry did not activate"))
        assertNotEquals(EngineTriage.Cause.PLUGIN_INACTIVE, warning.cause)
        val fatal = EngineTriage.diagnose(EngineTriage.Facts(logTail = "startup failed: 1 required plugin did not activate"))
        assertEquals(EngineTriage.Cause.PLUGIN_INACTIVE, fatal.cause)
    }

    @Test fun missingOptionalSshDoesNotSuggestReinstallingTheEngine() {
        val diagnosis = EngineTriage.diagnose(EngineTriage.Facts(selfCheck = result(issue("runtime.ssh"))))
        assertFalse(diagnosis.fixes.any { it.kind == EngineTriage.Fix.Kind.REINSTALL_RUNTIME })
    }

    @Test fun failedRecheckIsNeverClean() {
        assertFalse(report(null).allClean)
        assertFalse(report(result()).allClean)
        assertFalse(report(result(issue("profile"))).allClean)
        assertFalse(report(result(SelfCheck.Item("runtime.entry", "entry", SelfCheck.Item.Status.OK))).allClean)
        val healthy = result(SelfCheck.Item("plugins.live", "plugins", SelfCheck.Item.Status.OK))
        assertTrue(report(healthy).allClean)
        assertTrue(report(healthy).copy(previousPluginIssues = listOf("old")).successful)
        assertFalse(report(healthy, FullRepair.Status.SKIPPED).successful)
    }

    @Test fun stoppedOrIncompleteProbeCannotConfirmRecovery() {
        val state = EngineSupervisor.State.Healthy(3080, "local", bootId = "a")
        val ok = PluginRecovery.Health(true, emptyList(), emptyList(), emptyList())
        for (item in listOf(
            SelfCheck.livePluginItem(EngineSupervisor.State.Stopped, null),
            SelfCheck.livePluginItem(state, null),
            SelfCheck.livePluginItem(state, ok.copy(timedOut = true)),
            SelfCheck.livePluginItem(state, ok.copy(ok = false)),
        )) {
            assertEquals(SelfCheck.Item.Status.UNVERIFIED, item.status)
            assertFalse(report(result(item)).verified)
        }
        assertEquals(SelfCheck.Item.Status.OK, SelfCheck.livePluginItem(state, ok).status)
        assertEquals(SelfCheck.Item.Status.WARN, SelfCheck.livePluginItem(
            EngineSupervisor.State.SafeMode(3080, "local", bootId = "a"), ok).status)
        assertEquals(SelfCheck.Item.Status.FAIL, SelfCheck.livePluginItem(
            EngineSupervisor.State.Failed("boot failed"), null).status)
    }
}
