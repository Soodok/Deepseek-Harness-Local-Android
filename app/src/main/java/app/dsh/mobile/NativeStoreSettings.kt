package app.dsh.mobile

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import app.dsh.mobile.engine.EngineConfig
import app.dsh.mobile.engine.EngineModeSelector
import app.dsh.mobile.engine.EntryState
import app.dsh.mobile.engine.ExtensionManager
import app.dsh.mobile.engine.ExtensionVersionPlan
import app.dsh.mobile.engine.LinuxEnvironmentManager
import app.dsh.mobile.engine.LinuxExtensionBridge
import app.dsh.mobile.engine.LinuxPackageManager
import app.dsh.mobile.engine.LinuxRootfsCatalog
import app.dsh.mobile.engine.NativePluginCheck
import app.dsh.mobile.engine.PluginCenter
import app.dsh.mobile.engine.PluginKillSwitch
import app.dsh.mobile.engine.PluginMarket
import app.dsh.mobile.engine.Privilege
import app.dsh.mobile.engine.VersionPresence
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

class NativeStoreSettings(activity: NativeChatActivity) {
    private val app = activity.application as DshApp
    private val ctx: Context = app
    private val manager get() = app.extensionManager
    private val confirmations = linkedMapOf<String, Confirmation>()
    @Volatile private var catalog: List<PluginMarket.Entry>? = null
    @Volatile private var checkedVersions: Map<String, PluginMarket.Entry> = emptyMap()

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        when (call.method) {
            "storePluginList" -> respond(result) { pluginList(args) }
            "storePluginTasks" -> result.success(pluginTasks.toMap())
            "storePluginAction" -> respond(result) { pluginAction(request(call.method, args), args) }
            "storeExtensionList" -> respond(result) { extensionList() }
            "storeExtensionCheck" -> respond(result) { extensionCheck() }
            "storeExtensionTasks" -> respond(result) { extensionTasks(linuxTarget()) }
            "storeExtensionAction" -> respond(result) { extensionAction(request(call.method, args), args) }
            else -> return false
        }
        return true
    }

    private fun respond(result: MethodChannel.Result, work: suspend () -> Any) {
        storeIo.launch {
            val outcome = runCatching { work() }
            main.post {
                outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("store/failed", it.message ?: "Store operation failed", null) },
                )
            }
        }
    }

    private data class Request(val method: String, val id: String, val action: String, val version: String?)
    private data class Confirmation(
        val request: Request,
        val expires: Long,
        val run: suspend () -> Map<String, Any?>,
    )

    private fun request(method: String, args: Map<*, *>) = Request(
        method,
        args["id"] as? String ?: error("Missing store item ID"),
        args["action"] as? String ?: error("Missing store action"),
        args["version"]?.let { it as? String ?: error("Invalid version") },
    )

    private fun confirm(
        request: Request,
        title: String,
        message: String,
        label: String,
        run: suspend () -> Map<String, Any?>,
    ): Map<String, Any?> {
        val token = UUID.randomUUID().toString()
        synchronized(confirmations) {
            val now = SystemClock.elapsedRealtime()
            confirmations.values.removeAll { it.expires <= now || it.request == request }
            if (confirmations.size >= 32) confirmations.remove(confirmations.keys.first())
            confirmations[token] = Confirmation(request, now + 300_000, run)
        }
        return mapOf(
            "confirmation" to mapOf("token" to token, "title" to title, "message" to message, "label" to label),
        )
    }

    private suspend fun accept(request: Request, args: Map<*, *>): Map<String, Any?>? {
        val raw = args["token"] ?: return null
        val token = raw as? String ?: return failure("Invalid confirmation")
        val confirmation = synchronized(confirmations) {
            val pending = confirmations[token]
            if (pending?.request != request) null else confirmations.remove(token)
        }
        if (confirmation == null || confirmation.expires <= SystemClock.elapsedRealtime()) {
            return failure("This confirmation expired. Try the action again.")
        }
        return confirmation.run()
    }

    private suspend fun pluginList(args: Map<*, *>): Map<String, Any?> {
        val installedOnly = args["installed"] == true
        val query = (args["query"] as? String).orEmpty().trim().take(256)
        val category = (args["category"] as? String).orEmpty()
        val sort = when (args["sort"]) {
            "NAME_DESC" -> PluginMarket.Sort.NAME_DESC
            "RECENT" -> PluginMarket.Sort.RECENT
            else -> PluginMarket.Sort.NAME_ASC
        }
        val specs = PluginCenter.installedSpecs(ctx)
        val actual = PluginCenter.installedVersions(ctx)
        val locale = LocaleHelper.wrap(ctx)
        val chinese = LocaleHelper.get(ctx) == "zh"
        val recovery = PluginKillSwitch.status(ctx)
        val (entries, catalogError) = marketCatalog(args["refresh"] == true)
        val (items, issue) = if (installedOnly) {
            val checkUpdates = args["checkUpdates"] == true
            val (installed, error) = suspendCancellableCoroutine<Pair<List<PluginMarket.Entry>, String?>> { next ->
                PluginMarket.installed(ctx, checkUpdates) { values, problem -> next.resume(values to problem) }
            }
            if (checkUpdates) checkedVersions = installed.associateBy { it.pkg }
            val catalogById = entries.associateBy { it.pkg }
            installed.map { entry ->
                val current = checkedVersions[entry.pkg]?.copy(installedVer = entry.installedVer) ?: entry
                catalogById[entry.pkg]?.let { metadata ->
                    metadata.copy(
                        desc = metadata.desc.ifBlank { current.desc },
                        installedVer = current.installedVer,
                        version = current.version,
                        unpackedSize = current.unpackedSize.takeIf { it > 0L } ?: metadata.unpackedSize,
                    )
                } ?: current
            } to error
        } else {
            val visible = entries.asSequence().filter { item ->
                category.isEmpty() || item.category == category
            }.filter { item ->
                query.isEmpty() || sequenceOf(item.pkg, item.name, item.desc, item.descEn, item.author)
                    .any { it.contains(query, ignoreCase = true) }
            }.map { item ->
                val installed = actual[item.pkg]
                val checked = checkedVersions[item.pkg]?.version?.takeIf { installed != null }
                item.copy(installedVer = installed, version = checked ?: item.version)
            }.toList()
            visible to catalogError
        }
        return mapOf(
            "categories" to PluginMarket.categories(locale).map { (id, label) ->
                mapOf("id" to id, "label" to label)
            },
            "items" to PluginMarket.sort(items, sort).map { item ->
                val protected = item.builtin || isAppBundled(specs[item.pkg])
                val direct = specs[item.pkg]?.let(PluginCenter::isLocalOrDirectSpec) == true
                val canToggle = item.isInstalled && recovery.active && item.pkg in recovery.disabled
                mapOf(
                    "id" to item.pkg,
                    "name" to item.name,
                    "description" to item.descFor(chinese),
                    "category" to item.category,
                    "author" to item.author,
                    "repository" to item.repo,
                    "homepage" to item.homepage,
                    "size" to PluginMarket.humanSize(item.unpackedSize),
                    "updatedAt" to item.updatedAt,
                    "builtin" to protected,
                    "version" to item.version.takeUnless { protected },
                    "installed" to (item.isInstalled || protected),
                    "installedVersion" to item.installedVer,
                    "status" to when {
                        protected -> locale.getString(R.string.plugin_installed)
                        canToggle && item.pkg !in recovery.allow ->
                            locale.getString(R.string.plugin_kill_disable_one_toast, item.name)
                        else -> null
                    },
                    "actions" to buildList {
                        if (!protected) {
                            if (!item.isInstalled) add("install")
                            else {
                                if (item.hasUpdate && !direct && exactVersion.matches(item.version)) add("update")
                                add("remove")
                            }
                        }
                        if (canToggle) add(if (item.pkg in recovery.allow) "disablePlugin" else "enablePlugin")
                    },
                )
            },
            "error" to issue,
            "tasks" to pluginTasks.toMap(),
            "recovery" to if (recovery.active) locale.getString(R.string.plugin_kill_banner) else null,
        )
    }

    private suspend fun marketCatalog(refresh: Boolean): Pair<List<PluginMarket.Entry>, String?> {
        if (!refresh) catalog?.let { return it to null }
        // Browse the local catalog without per-package registry probes on each search keystroke.
        val (rows, issue) = suspendCancellableCoroutine<Pair<List<PluginMarket.Entry>, String?>> { next ->
            PluginMarket.browse(ctx, "", "", emptyMap(), checkCompat = false) { values, error ->
                next.resume(values to error)
            }
        }
        if (issue == null) catalog = rows
        return rows to issue
    }

    private suspend fun pluginAction(request: Request, args: Map<*, *>): Map<String, Any?> {
        accept(request, args)?.let { return it }
        val (_, id, action, version) = request
        val locale = LocaleHelper.wrap(ctx)
        if (action == "restorePlugins" && id.isEmpty() && version == null) {
            val status = PluginKillSwitch.status(ctx)
            if (!status.active) return failure("Plugins are no longer disabled.")
            val disabled = status.disabled
            return confirm(
                request,
                locale.getString(R.string.plugin_kill_restore_title),
                locale.getString(R.string.plugin_kill_restore_body, disabled.size, disabled.joinToString("\n")),
                locale.getString(R.string.setting_plugin_kill_restore),
            ) {
                if (PluginKillSwitch.status(ctx).disabled != disabled || !PluginKillSwitch.isActive(ctx)) {
                    failure("The recovery state changed. Refresh and retry.")
                } else pluginRecovery { PluginKillSwitch.requestEnable(ctx) }
            }
        }
        require(id.length <= 214 && npmName.matches(id)) { "Invalid npm package name" }
        require(if (action == "update") version != null && exactVersion.matches(version) else version == null) {
            "Invalid plugin version"
        }
        return when (action) {
            "enablePlugin" -> pluginRecovery { PluginKillSwitch.requestEnableOne(ctx, id) }
            "disablePlugin" -> pluginRecovery { PluginKillSwitch.requestDisableOne(ctx, id) }
            "remove" -> pluginGuard(request)?.let(::failure) ?: confirm(
                request,
                locale.getString(R.string.plugin_uninstall),
                id,
                locale.getString(R.string.plugin_uninstall),
            ) {
                runPlugin(request, locale.getString(R.string.plugin_uninstalling)) {
                    val (ok, error) = suspendCancellableCoroutine<Pair<Boolean, String>> { next ->
                        PluginCenter.uninstall(ctx, id) { done, message -> next.resume(done to message) }
                    }
                    if (ok) success else failure(error)
                }
            }
            "install", "update" -> runPlugin(request, locale.getString(R.string.plugin_checking)) {
                val spec = if (version == null) id else "$id@$version"
                val check = runCatching { NativePluginCheck.check(spec) }.getOrElse {
                    NativePluginCheck.Result.Unknown(it.message ?: "Compatibility check failed")
                }
                val warning = when (check) {
                    NativePluginCheck.Result.PureJs -> null
                    is NativePluginCheck.Result.Risk -> locale.getString(R.string.plugin_native_title) to
                        locale.getString(R.string.plugin_native_body, check.reasons.joinToString("\n"))
                    is NativePluginCheck.Result.Unknown -> locale.getString(R.string.plugin_check_unknown_title) to
                        locale.getString(R.string.plugin_check_unknown_body, check.reason)
                    is NativePluginCheck.Result.EngineTooOld -> locale.getString(R.string.plugin_compat_engine_old) to
                        locale.getString(R.string.plugin_engine_too_old_body, check.required, check.bundled)
                }
                if (warning == null) installPlugin(request, spec, locale)
                else confirm(request, warning.first, warning.second, locale.getString(R.string.plugin_install_anyway)) {
                    runPlugin(request, locale.getString(R.string.plugin_installing)) {
                        installPlugin(request, spec, locale)
                    }
                }
            }
            else -> failure("Unknown plugin action")
        }
    }

    private fun pluginGuard(request: Request): String? {
        val id = request.id
        val spec = PluginCenter.installedSpecs(ctx)[id]
        if (isAppBundled(spec) || catalog.orEmpty().any { it.pkg == id && it.builtin }) {
            return "Built-in plugins cannot be changed here."
        }
        val installed = PluginCenter.installedVersions(ctx)[id]
        return when (request.action) {
            "install" -> if (installed != null) "Plugin is already installed." else null
            "remove" -> if (installed == null) "Plugin is no longer installed." else null
            "update" -> when {
                spec?.let(PluginCenter::isLocalOrDirectSpec) == true ->
                    "This plugin uses a local or direct source."
                installed == null || !EngineConfig.semverGreater(checkNotNull(request.version), installed) ->
                    "This version is no longer an update."
                else -> null
            }
            else -> null
        }
    }

    private suspend fun runPlugin(
        request: Request,
        stage: String,
        run: suspend () -> Map<String, Any?>,
    ): Map<String, Any?> {
        val id = request.id
        if (pluginTasks.putIfAbsent(id, running(stage)) != null) return failure("Plugin is already busy.")
        try {
            pluginGuard(request)?.let { return failure(it) }
            return run()
        } finally {
            pluginTasks.remove(id)
        }
    }

    private suspend fun installPlugin(request: Request, spec: String, locale: Context): Map<String, Any?> {
        pluginTasks[request.id] = running(locale.getString(R.string.plugin_installing))
        val (ok, message) = suspendCancellableCoroutine<Pair<Boolean, String>> { next ->
            PluginCenter.install(ctx, spec) { done, output -> next.resume(done to output) }
        }
        if (ok) return success
        val scripts = message.takeIf { it.startsWith("ignored-builds:") }
            ?.substringAfter(':')?.split(',')?.map(String::trim)
            ?.filter { it.length <= 214 && npmName.matches(it) }.orEmpty()
        if (scripts.isNotEmpty()) {
            return confirm(
                request,
                locale.getString(R.string.plugin_build_pending_title),
                locale.getString(R.string.plugin_build_pending_body, scripts.joinToString("\n")),
                locale.getString(R.string.plugin_build_approve),
            ) {
                runPlugin(request, locale.getString(R.string.plugin_installing)) {
                    if (!PluginCenter.approveBuilds(ctx, scripts)) {
                        failure(locale.getString(R.string.plugin_build_approve_failed))
                    } else {
                        val (installed, output) = suspendCancellableCoroutine<Pair<Boolean, String>> { next ->
                            PluginCenter.install(ctx, spec) { done, details -> next.resume(done to details) }
                        }
                        if (installed) success else failure(output)
                    }
                }
            }
        }
        val rejection = PluginCenter.parseEngineRejection(ctx, request.id, message)
        val version = rejection?.version
        if (rejection?.pkg == request.id && version != null && exactVersion.matches(version) &&
            (request.version == null || request.version == version)
        ) {
            return confirm(
                request,
                locale.getString(R.string.plugin_engine_old_title),
                rejection.userMessage(locale),
                locale.getString(R.string.plugin_engine_old_force),
            ) {
                runPlugin(request, locale.getString(R.string.plugin_installing)) {
                    val (installed, output) = suspendCancellableCoroutine<Pair<Boolean, String>> { next ->
                        PluginCenter.forceInstallWithExemption(ctx, "${request.id}@$version", version) { done, details ->
                            next.resume(done to details)
                        }
                    }
                    if (installed) success else failure(output)
                }
            }
        }
        return failure(message)
    }

    private fun pluginRecovery(work: () -> PluginKillSwitch.Outcome): Map<String, Any?> {
        val result = work()
        if (!result.ok) return failure(result.message)
        main.post { app.supervisor.restart() }
        return success
    }

    private fun extensionTasks(linux: LinuxTarget?): Map<String, Map<String, Any?>> = buildMap {
        manager.tasks.value.forEach { (id, task) ->
            put(
                id,
                mapOf(
                    "state" to task.state.name.lowercase(),
                    "progress" to task.progress.toDouble(),
                    "stage" to task.stage,
                    "error" to task.error,
                ),
            )
        }
        if (linux != null) {
            linuxTasks.forEach { (key, task) ->
                if (key.first == linux) put(key.second, task)
            }
        }
    }

    private fun extensionList(): Map<String, Any?> {
        val locale = LocaleHelper.wrap(ctx)
        val linux = linuxTarget()
        val have = if (linux == null) emptyMap() else readLinuxPackages(linux)
        val root = Privilege.rootAvailableMinimal()
        val tasks = extensionTasks(linux).toMutableMap()
        return mapOf(
            "mode" to (linux?.let { LinuxExtensionBridge.label(it.family) } ?: "Termux"),
            "tasks" to tasks,
            "items" to manager.loadCatalog().map { extension ->
                val usesLinux = linux != null && extension.apkUrl.isBlank()
                if (!usesLinux && manager.isInstalling(extension.id) &&
                    tasks[extension.id]?.get("state") !in setOf("queued", "running")
                ) {
                    tasks[extension.id] = running(locale.getString(R.string.ext_state_installing))
                }
                val status = if (usesLinux) {
                    linuxExtensionRow(extension, checkNotNull(linux), have, locale)
                } else {
                    nativeExtensionRow(extension, locale)
                }
                val rootHint = if (extension.rootOnly && !root) {
                    locale.getString(R.string.ext_state_needs_root)
                } else null
                val notes = listOfNotNull(status["note"] as? String, rootHint)
                mapOf(
                    "id" to extension.id,
                    "name" to extension.name,
                    "description" to extension.desc,
                    "category" to extension.category,
                ) +
                    status + mapOf("note" to notes.joinToString("\n"))
            },
        )
    }

    private fun nativeExtensionRow(extension: ExtensionManager.Extension, locale: Context): Map<String, Any?> {
        val state = manager.state(extension.id)
        val installed = state != ExtensionManager.ExtState.NOT_DOWNLOADED
        val apk = extension.apkUrl.isNotBlank()
        val status = when {
            extension.linuxOnly -> R.string.ext_state_linux_only
            !installed -> R.string.ext_state_none
            apk -> R.string.ext_linux_state_installed
            state == ExtensionManager.ExtState.ACTIVATED -> R.string.ext_state_activated
            else -> R.string.ext_state_downloaded
        }
        return mapOf(
            "installed" to installed,
            "status" to locale.getString(status),
            "installedVersion" to if (installed) manager.installedVersion(extension.id) else null,
            "note" to if (manager.needsRestart(extension.id)) {
                locale.getString(
                    if (state == ExtensionManager.ExtState.ACTIVATED) R.string.ext_activate_toast
                    else R.string.ext_deactivate_toast,
                )
            } else null,
            "actions" to when {
                extension.linuxOnly -> emptyList()
                !installed -> listOf("install")
                apk -> listOf("reinstall")
                state == ExtensionManager.ExtState.ACTIVATED -> listOf("deactivate", "reinstall", "remove")
                else -> listOf("activate", "reinstall", "remove")
            },
        )
    }

    private fun linuxExtensionRow(
        extension: ExtensionManager.Extension,
        linux: LinuxTarget,
        have: Map<String, String>,
        locale: Context,
    ): Map<String, Any?> {
        val inventory = inventory(extension, linux, have)
        val selected = selectedVersion(extension, linux, inventory)
        val installed = ExtensionVersionPlan.installed(inventory, selected)
        val state = ExtensionVersionPlan.state(inventory)
        val unavailable = LinuxExtensionBridge.unavailableReason(extension, linux.family)
        val highlighted = if (installed == null) selected else ExtensionVersionPlan.highlight(inventory, selected)
        return mapOf(
            "installed" to (state != EntryState.NONE),
            "status" to locale.getString(
                when {
                    unavailable != null -> R.string.ext_linux_state_unavailable
                    state == EntryState.COMPLETE -> R.string.ext_linux_state_installed
                    state == EntryState.PARTIAL -> R.string.ext_linux_state_partial
                    else -> R.string.ext_linux_state_none
                },
            ),
            "installedVersion" to (installed ?: inventory.firstOrNull { it.touched })
                ?.packages?.firstNotNullOfOrNull { have[it] },
            "note" to (unavailable?.let { locale.getString(R.string.ext_linux_unavailable, it) }
                ?: LinuxExtensionBridge.partialNote(extension, linux.family)
                    ?.let { locale.getString(R.string.ext_linux_partial_tag, it) }),
            "actions" to when {
                unavailable != null -> emptyList()
                state == EntryState.COMPLETE -> listOf("reinstall", "remove")
                state == EntryState.PARTIAL -> listOf("install", "remove")
                else -> listOf("install")
            },
            "selectedVersion" to highlighted.orEmpty(),
            "versions" to if (unavailable == null && extension.versions.isNotEmpty()) inventory.map { version ->
                mapOf(
                    "id" to version.versionId.orEmpty(),
                    "label" to (extension.versions.firstOrNull { it.id == version.versionId }?.label
                        ?: locale.getString(R.string.ext_version_default)),
                    "installed" to version.complete,
                )
            } else emptyList(),
        )
    }

    private suspend fun extensionAction(request: Request, args: Map<*, *>): Map<String, Any?> {
        accept(request, args)?.let { return it }
        if (request.action == "installMissing" && request.id.isEmpty() && request.version == null) {
            return confirmMissingExtensions(request)
        }
        val extension = manager.loadCatalog().find { it.id == request.id }
            ?: return failure("Unknown extension")
        if (extensionBusy(extension.id)) return failure("Extension is already busy.")
        val locale = LocaleHelper.wrap(ctx)
        val linux = linuxTarget()
        return if (linux != null && extension.apkUrl.isBlank()) {
            linuxExtensionAction(request, extension, linux, locale)
        } else {
            nativeExtensionAction(request, extension, locale, linux)
        }
    }

    private fun extensionBusy(id: String): Boolean =
        manager.isInstalling(id) || when (manager.tasks.value[id]?.state) {
            ExtensionManager.TaskState.QUEUED, ExtensionManager.TaskState.RUNNING -> true
            else -> false
        }

    private fun extensionCheck(): Map<String, Any?> {
        val locale = LocaleHelper.wrap(ctx)
        val linux = linuxTarget()
        val entries = manager.loadCatalog().filter { linux != null || !it.linuxOnly }
        val installedApks = entries.count { extension ->
            extension.apkUrl.isNotBlank() && manager.state(extension.id) != ExtensionManager.ExtState.NOT_DOWNLOADED
        }
        val issues = mutableListOf<String>()
        val installed = if (linux == null) {
            val nativeIds = entries.filter { it.apkUrl.isBlank() }.mapTo(hashSetOf()) { it.id }
            val health = manager.checkHealth().filter { it.installed && it.id in nativeIds }
            health.filterNot { it.ok }.forEach { issues += "${it.name}: ${it.reason()}" }
            installedApks + health.size
        } else {
            val have = readLinuxPackages(linux)
            installedApks + entries.count { extension ->
                if (extension.apkUrl.isNotBlank() ||
                    LinuxExtensionBridge.unavailableReason(extension, linux.family) != null
                ) return@count false
                val versions = inventory(extension, linux, have)
                val state = ExtensionVersionPlan.state(versions)
                if (state == EntryState.PARTIAL) {
                    val selected = selectedVersion(extension, linux, versions)
                    val touched = versions.firstOrNull { it.touched && it.versionId == selected }
                        ?: versions.first { it.touched }
                    val missing = touched.packages.filterNot(have::containsKey).joinToString(", ")
                    val reason = locale.getString(R.string.ext_linux_partial_tag, missing)
                    issues += "${extension.name}: $reason"
                }
                state != EntryState.NONE
            }
        }
        check(linuxTarget() == linux) { "The runtime changed. Refresh and retry." }
        val message = when {
            installed == 0 -> locale.getString(
                if (linux == null) R.string.ext_check_none else R.string.ext_linux_check_none,
            )
            issues.isEmpty() -> locale.getString(R.string.ext_check_all_ok, installed)
            else -> locale.getString(
                if (linux == null) R.string.ext_check_summary else R.string.ext_linux_check_summary,
                installed, installed - issues.size, issues.size, issues.joinToString("\n"),
            )
        }
        return mapOf("title" to locale.getString(R.string.ext_check_title), "message" to message)
    }

    private data class ExtensionInstallCandidate(
        val extension: ExtensionManager.Extension,
        val target: VersionPresence? = null,
    )

    private fun missingExtensions(linux: LinuxTarget?): List<ExtensionInstallCandidate> {
        check(linuxTarget() == linux) { "The runtime changed. Refresh and retry." }
        val have = linux?.let(::readLinuxPackages).orEmpty()
        val root = Privilege.rootAvailableMinimal()
        return manager.loadCatalog().mapNotNull { extension ->
            // These entries can require a separate system installer or an individual warning.
            if (extension.apkUrl.isNotBlank() || (extension.rootOnly && !root) || extensionBusy(extension.id)) {
                return@mapNotNull null
            }
            if (linux == null) {
                return@mapNotNull if (!extension.linuxOnly &&
                    manager.state(extension.id) == ExtensionManager.ExtState.NOT_DOWNLOADED
                ) ExtensionInstallCandidate(extension) else null
            }
            if (LinuxExtensionBridge.unavailableReason(extension, linux.family) != null ||
                LinuxExtensionBridge.partialNote(extension, linux.family) != null
            ) return@mapNotNull null
            val versions = inventory(extension, linux, have)
            if (ExtensionVersionPlan.state(versions) != EntryState.NONE) return@mapNotNull null
            val selected = selectedVersion(extension, linux, versions)
            versions.firstOrNull { it.versionId == selected }?.let { ExtensionInstallCandidate(extension, it) }
        }
    }

    private fun confirmMissingExtensions(request: Request): Map<String, Any?> {
        val linux = linuxTarget()
        if (linux != null && linuxBusy.get()) return failure("Another container package operation is running.")
        val candidates = missingExtensions(linux)
        if (candidates.isEmpty()) return success + mapOf("empty" to true)
        val locale = LocaleHelper.wrap(ctx)
        val items = candidates.joinToString("\n") { candidate ->
            val packages = candidate.target?.packages?.joinToString(", ")
            if (packages == null) candidate.extension.name else "${candidate.extension.name} ($packages)"
        }
        val message = if (linux == null) {
            locale.getString(R.string.ext_install_all_msg, candidates.size) + "\n\n" + items
        } else {
            LinuxExtensionBridge.label(linux.family) + "\n\n" + items
        }
        return confirm(
            request, locale.getString(R.string.ext_install_all_title), message,
            locale.getString(R.string.ext_install_all_go),
        ) {
            if (linux == null) {
                if (missingExtensions(null) != candidates) failure("The install list changed. Review it and retry.")
                else enqueueMissingExtensions(candidates, locale)
            } else {
                installMissingLinuxExtensions(linux, candidates, locale)
            }
        }
    }

    private fun enqueueMissingExtensions(
        candidates: List<ExtensionInstallCandidate>,
        locale: Context,
    ): Map<String, Any?> {
        val errors = mutableListOf<String>()
        val queued = candidates.count { (extension) ->
            runCatching {
                check(linuxTarget() == null) { "The runtime changed. Refresh and retry." }
                check(!extensionBusy(extension.id) &&
                    manager.state(extension.id) == ExtensionManager.ExtState.NOT_DOWNLOADED
                ) { "Extension state changed. Refresh and retry." }
                manager.enqueue(extension)
            }.onFailure { errors += "${extension.name}: ${it.message.orEmpty()}" }.isSuccess
        }
        val details = errors.joinToString("\n")
        if (queued == 0) return failure(details)
        val notice = listOf(locale.getString(R.string.ext_install_all_started, queued), details)
            .filter(String::isNotBlank).joinToString("\n\n")
        return success + mapOf("notice" to notice)
    }

    private fun installMissingLinuxExtensions(
        linux: LinuxTarget,
        candidates: List<ExtensionInstallCandidate>,
        locale: Context,
    ): Map<String, Any?> {
        if (!linuxBusy.compareAndSet(false, true)) return failure("Another container package operation is running.")
        val taskKeys = candidates.map { linux to it.extension.id }
        try {
            if (missingExtensions(linux) != candidates) {
                return failure("The install list changed. Review it and retry.")
            }
            val packages = candidates.flatMap { checkNotNull(it.target).packages }.distinct()
            val stage = locale.getString(R.string.ext_linux_installing_all, packages.size)
            taskKeys.forEach { linuxTasks[it] = running(stage) }
            val onLine: (String) -> Unit = { line ->
                if (line.isNotBlank()) taskKeys.forEach { linuxTasks[it] = running(line.take(400)) }
            }
            check(linuxTarget() == linux) { "The active container changed. Refresh and retry." }
            val result = LinuxPackageManager(ctx).install(packages, onLine = onLine)
            if (!result.ok) return failure(result.rawOutput.takeLast(8_000))
            val names = candidates.joinToString(", ") { it.extension.name }
            return success + mapOf("notice" to locale.getString(R.string.ext_linux_install_done, names))
        } finally {
            taskKeys.forEach { key ->
                if (linuxTasks[key]?.get("state") == "running") linuxTasks.remove(key)
            }
            linuxBusy.set(false)
        }
    }

    private fun nativeExtensionAction(
        request: Request,
        extension: ExtensionManager.Extension,
        locale: Context,
        target: LinuxTarget?,
    ): Map<String, Any?> {
        val id = extension.id
        val state = manager.state(id)
        val installed = state != ExtensionManager.ExtState.NOT_DOWNLOADED
        val apk = extension.apkUrl.isNotBlank()
        if (request.version != null || extension.linuxOnly) return failure("Extension is unavailable in this mode.")
        fun apply(): Map<String, Any?> {
            if (linuxTarget() != target || manager.state(id) != state || manager.isInstalling(id) ||
                manager.tasks.value[id]?.state in setOf(ExtensionManager.TaskState.QUEUED, ExtensionManager.TaskState.RUNNING)
            ) return failure("Extension state changed. Refresh and retry.")
            when (request.action) {
                "install", "reinstall" -> manager.enqueue(extension)
                "activate" -> manager.activate(id)
                "deactivate" -> manager.deactivate(id)
                "remove" -> {
                    manager.remove(id)
                    if (manager.state(id) != ExtensionManager.ExtState.NOT_DOWNLOADED) {
                        return failure("Extension files could not be removed.")
                    }
                }
            }
            return success
        }
        return when (request.action) {
            "install" -> when {
                installed -> failure("Extension is already installed.")
                extension.rootOnly && !Privilege.rootAvailableMinimal() -> confirm(
                    request, extension.name, locale.getString(R.string.ext_state_needs_root_hint),
                    locale.getString(R.string.ext_linux_action_install),
                ) { apply() }
                else -> apply()
            }
            "reinstall" -> if (!installed) failure("Extension is not installed.") else confirm(
                request, locale.getString(R.string.ext_reinstall_title),
                locale.getString(R.string.ext_reinstall_msg, extension.name, extension.packages.joinToString(" + ")),
                locale.getString(R.string.ext_dialog_reinstall),
            ) { apply() }
            "activate" -> if (!apk && state == ExtensionManager.ExtState.DOWNLOADED) apply()
                else failure("Extension is not ready for activation.")
            "deactivate" -> if (!apk && state == ExtensionManager.ExtState.ACTIVATED) apply()
                else failure("Extension is not active.")
            "remove" -> if (!installed || apk) failure("Extension cannot be removed here.") else confirm(
                request, locale.getString(R.string.ext_uninstall_title),
                locale.getString(R.string.ext_uninstall_msg, extension.name),
                locale.getString(R.string.ext_dialog_uninstall),
            ) { apply() }
            else -> failure("Unknown extension action")
        }
    }

    private suspend fun linuxExtensionAction(
        request: Request,
        extension: ExtensionManager.Extension,
        linux: LinuxTarget,
        locale: Context,
    ): Map<String, Any?> {
        if (linuxBusy.get()) return failure("Another container package operation is running.")
        if (LinuxExtensionBridge.unavailableReason(extension, linux.family) != null) {
            return failure("Extension is unavailable in this container.")
        }
        val have = readLinuxPackages(linux)
        val inventory = inventory(extension, linux, have)
        val selected = selectedVersion(extension, linux, inventory)
        val installed = ExtensionVersionPlan.installed(inventory, selected)
        val present = installed ?: inventory.firstOrNull { it.versionId == selected && it.touched }
            ?: inventory.firstOrNull { it.touched }
        val id = extension.id
        return when (request.action) {
            "selectVersion" -> {
                val option = inventory.firstOrNull { it.versionId.orEmpty() == request.version }
                    ?: return failure("Unknown extension version")
                if (installed == null || option.complete) {
                    versionPrefs().edit().putString(id, option.versionId.orEmpty()).apply()
                    success
                } else confirm(
                    request, extension.name,
                    locale.getString(
                        R.string.ext_version_switch_msg,
                        option.packages.joinToString(" "),
                        installed.packages.joinToString(" "),
                    ),
                    locale.getString(R.string.ext_version_switch_go, installed.packages.joinToString(" ")),
                ) {
                    changeLinuxPackages(extension, linux, installed, true, locale).also { result ->
                        if (result["ok"] == true) {
                            versionPrefs().edit().putString(id, option.versionId.orEmpty()).apply()
                        }
                    }
                }
            }
            "remove" -> {
                val target = present ?: return failure("Extension is not installed.")
                confirm(
                    request, locale.getString(R.string.ext_uninstall_title),
                    locale.getString(R.string.ext_linux_uninstall_msg, target.packages.joinToString(" ")),
                    locale.getString(R.string.ext_dialog_uninstall),
                ) { changeLinuxPackages(extension, linux, target, true, locale) }
            }
            "install", "reinstall" -> {
                val target = if (request.action == "reinstall") present
                    else inventory.firstOrNull { it.versionId == selected }
                if (target == null) return failure("Extension version is unavailable.")
                val missing = LinuxExtensionBridge.partialNote(extension, linux.family)
                val warning = buildList {
                    if (request.action == "reinstall") {
                        add(locale.getString(R.string.ext_linux_reinstall_msg, extension.name, target.packages.joinToString(" ")))
                    }
                    if (extension.rootOnly && !Privilege.rootAvailableMinimal()) {
                        add(locale.getString(R.string.ext_state_needs_root_hint))
                    }
                    if (missing != null) add(locale.getString(R.string.ext_linux_partial_note, missing))
                }
                if (warning.isEmpty()) changeLinuxPackages(extension, linux, target, false, locale)
                else confirm(
                    request, extension.name, warning.joinToString("\n\n"),
                    locale.getString(
                        if (request.action == "reinstall") R.string.ext_dialog_reinstall
                        else R.string.ext_linux_action_install,
                    ),
                ) { changeLinuxPackages(extension, linux, target, false, locale) }
            }
            else -> failure("Unknown container extension action")
        }
    }

    private fun changeLinuxPackages(
        extension: ExtensionManager.Extension,
        linux: LinuxTarget,
        target: VersionPresence,
        remove: Boolean,
        locale: Context,
    ): Map<String, Any?> {
        if (!linuxBusy.compareAndSet(false, true)) return failure("Another container package operation is running.")
        val taskKey = linux to extension.id
        try {
            if (linuxTarget() != linux) return failure("The active container changed. Refresh and retry.")
            val have = readLinuxPackages(linux)
            if (remove && target.packages.none(have::containsKey)) return failure("Packages are no longer installed.")
            if (!remove && ExtensionVersionPlan.switchBlocked(inventory(extension, linux, have), target.packages)) {
                return failure("Remove the installed version before installing a different one.")
            }
            linuxTasks[taskKey] = running(
                if (remove) locale.getString(R.string.ext_linux_removing, extension.name)
                else locale.getString(R.string.ext_linux_installing, extension.name, target.packages.joinToString(" ")),
            )
            val onLine: (String) -> Unit = { line ->
                if (line.isNotBlank()) linuxTasks[taskKey] = running(line.take(400))
            }
            val result = if (remove) LinuxExtensionBridge.remove(ctx, extension, target.versionId, onLine)
                else LinuxExtensionBridge.install(ctx, extension, target.versionId, onLine)
            if (!result.ok) {
                val detail = result.rawOutput.takeLast(8_000)
                linuxTasks[taskKey] = mapOf("state" to "failed", "error" to detail)
                return failure(detail)
            }
            linuxTasks.remove(taskKey)
            return success
        } finally {
            if (linuxTasks[taskKey]?.get("state") == "running") linuxTasks.remove(taskKey)
            linuxBusy.set(false)
        }
    }

    private data class LinuxTarget(val family: LinuxRootfsCatalog.Family)

    private fun linuxTarget(): LinuxTarget? = if (EngineModeSelector.isLinuxEnabled(ctx)) {
        LinuxTarget(LinuxEnvironmentManager.get(ctx).activeOption().family)
    } else null

    private fun readLinuxPackages(target: LinuxTarget): Map<String, String> {
        // The shared package manager's inventory cache is not keyed by distro.
        val packages = LinuxPackageManager(ctx).installed()
        check(linuxTarget() == target) { "The active container changed. Refresh and retry." }
        check(packages.isNotEmpty()) { "The container package inventory is unavailable." }
        return packages
    }

    private fun inventory(
        extension: ExtensionManager.Extension,
        linux: LinuxTarget,
        have: Map<String, String>,
    ) = LinuxExtensionBridge.inventory(ctx, extension, have, linux.family)

    private fun selectedVersion(
        extension: ExtensionManager.Extension,
        linux: LinuxTarget,
        inventory: List<VersionPresence>,
    ): String? {
        val saved = versionPrefs().getString(extension.id, null)?.takeIf(String::isNotEmpty)
        return saved?.takeIf { version ->
            inventory.any { it.versionId == version } &&
                !LinuxExtensionBridge.resolvePackages(extension, version, linux.family).isNullOrEmpty()
        }
    }

    private fun versionPrefs() = ctx.getSharedPreferences("ext_versions", Context.MODE_PRIVATE)

    private companion object {
        val storeIo = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        val main = Handler(Looper.getMainLooper())
        val pluginTasks = ConcurrentHashMap<String, Map<String, Any?>>()
        val linuxTasks = ConcurrentHashMap<Pair<LinuxTarget, String>, Map<String, Any?>>()
        val linuxBusy = AtomicBoolean(false)
        val npmName = Regex("""(?:@[a-zA-Z0-9][a-zA-Z0-9._~-]*/)?[a-zA-Z0-9][a-zA-Z0-9._~-]*""")
        val exactVersion = Regex("""\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?""")
        val success = mapOf("ok" to true)
        fun isAppBundled(spec: String?) =
            spec != null && spec.startsWith("file:") && "/plugin-staging/" in spec
        fun failure(error: String) = mapOf("error" to error.ifBlank { "Store operation failed" })
        fun running(stage: String) = mapOf("state" to "running", "stage" to stage)
    }
}
