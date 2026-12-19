package app.dsh.mobile

import app.dsh.mobile.engine.BootTrace
import app.dsh.mobile.engine.EngineModeSelector
import app.dsh.mobile.engine.EngineSupervisor
import app.dsh.mobile.engine.FullRepair
import app.dsh.mobile.engine.RuntimeInstaller
import app.dsh.mobile.engine.SelfCheck
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

internal class NativeDiagnosticsSettings(private val activity: NativeChatActivity) {
    private val app get() = activity.application as DshApp
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var closed = false

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        val write = when (call.method) {
            "diagnosticOverviewHealthCheck", "diagnosticOverviewStartup" -> false
            "diagnosticOverviewRepair", "diagnosticOverviewRestart" -> true
            else -> return false
        }
        if (closed) {
            result.error("diagnostic_overview_closed", null, null)
            return true
        }
        if (write && (call.arguments as? Map<*, *>)?.get("confirm") != true) {
            result.error("diagnostic_overview_confirmation_required", null, null)
            return true
        }
        try {
            io.execute {
                if (closed) return@execute
                val response = runCatching {
                    when (call.method) {
                        "diagnosticOverviewHealthCheck" -> healthReport(SelfCheck.run(app))
                        "diagnosticOverviewStartup" -> startup()
                        "diagnosticOverviewRepair" -> exclusiveMutation {
                            repair(call.argument<Boolean>("repairLinux") == true)
                        }
                        else -> exclusiveMutation(::restart)
                    }
                }
                activity.runOnUiThread {
                    if (closed) return@runOnUiThread
                    response.fold(result::success) { error ->
                        val failure = error as? DiagnosticFailure
                        result.error(
                            failure?.code ?: "diagnostic_overview_failed",
                            error.message,
                            failure?.let { mapOf("engineStopped" to it.engineStopped) },
                        )
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            result.error("diagnostic_overview_closed", null, null)
        }
        return true
    }

    private fun startup(): Map<String, Any?> {
        val snapshot = BootTrace.snapshot.value
        return mapOf(
            "stage" to snapshot.stage.name.lowercase(),
            "startedAt" to snapshot.startedAt,
            "elapsedMs" to snapshot.elapsedMs(),
            "running" to snapshot.running,
            "currentStep" to snapshot.currentStep,
            "runtimeReused" to snapshot.runtimeReused,
            "failure" to snapshot.failure,
            "installFraction" to snapshot.install.fraction?.toDouble(),
            "steps" to snapshot.steps.map {
                mapOf("key" to it.key, "durationMs" to it.durationMs, "atMs" to it.atMs)
            },
            "logTail" to BootTrace.readLogTail(app, 32 * 1024),
        )
    }

    private fun healthReport(report: SelfCheck.Report): Map<String, Any> = mapOf(
        "issues" to report.issues,
        "fixed" to report.fixed,
        "verified" to report.verified,
        "engineState" to report.engineState,
        "linuxEnabled" to EngineModeSelector.isLinuxEnabled(activity),
        "items" to report.items.map {
            mapOf("id" to it.id, "title" to it.title, "status" to it.status.name.lowercase(), "detail" to it.detail)
        },
    )

    private fun repair(repairLinux: Boolean): Map<String, Any?> {
        val supervisor = app.supervisor
        val state = supervisor.state.value
        checkEngineNotStarting(state)
        val report = try {
            FullRepair.run(app, includeReset = false, repairLinux = repairLinux)
        } catch (error: EngineSupervisor.MaintenanceStopException) {
            throw DiagnosticFailure(
                if (error.busy) "diagnostic_overview_engine_busy" else "diagnostic_overview_stop_failed",
                cause = error,
            )
        } catch (error: Exception) {
            throw DiagnosticFailure("diagnostic_overview_failed", supervisor.state.value == EngineSupervisor.State.Stopped, error)
        }
        return mapOf(
            "fixed" to report.fixed,
            "clean" to report.clean,
            "skipped" to report.skipped,
            "failed" to report.failed,
            "beforeIssues" to report.before?.issues,
            "beforeVerified" to report.before?.verified,
            "afterIssues" to report.after?.issues,
            "verified" to report.verified,
            "successful" to report.successful,
            "elapsedMs" to report.elapsedMs,
            "engineStopped" to (supervisor.state.value == EngineSupervisor.State.Stopped),
            "restartRequested" to report.restartRequested,
            "previousPluginIssues" to report.previousPluginIssues,
            "after" to report.after?.let(::healthReport),
            "restartNeeded" to report.restartNeeded,
            "steps" to report.steps.map {
                mapOf("id" to it.id, "title" to it.title, "status" to it.status.name.lowercase(), "detail" to it.detail)
            },
        )
    }

    private fun restart(): Boolean {
        val supervisor = app.supervisor
        val state = supervisor.state.value
        checkEngineNotStarting(state)
        when (state) {
            EngineSupervisor.State.Idle, EngineSupervisor.State.Stopped -> supervisor.start(app.appScope)
            else -> supervisor.restart()
        }
        return true
    }

    private fun checkEngineNotStarting(state: EngineSupervisor.State) {
        if (RuntimeInstaller.installing ||
            state is EngineSupervisor.State.Installing ||
            state == EngineSupervisor.State.Starting
        ) {
            throw DiagnosticFailure("diagnostic_overview_engine_busy")
        }
    }

    private fun <T> exclusiveMutation(operation: () -> T): T {
        if (!mutating.compareAndSet(false, true)) {
            throw DiagnosticFailure("diagnostic_overview_engine_busy")
        }
        return try {
            operation()
        } finally {
            mutating.set(false)
        }
    }

    /** Call from onDestroy. A running operation can finish, but its reply is discarded. */
    fun close() {
        closed = true
        io.shutdown()
    }

    private class DiagnosticFailure(
        val code: String,
        val engineStopped: Boolean = false,
        cause: Throwable? = null,
    ) : Exception(cause?.message, cause)

    private companion object {
        val mutating = AtomicBoolean()
    }
}
