package app.dsh.mobile

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.util.Log
import app.dsh.mobile.engine.EngineConfig
import app.dsh.mobile.engine.EngineModeSelector
import app.dsh.mobile.engine.LinuxEngineLauncher
import app.dsh.mobile.engine.LinuxEnvironmentManager
import app.dsh.mobile.engine.LinuxRootfsCatalog
import app.dsh.mobile.engine.RuntimeModeAuthority
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 独立 Flutter 聊天入口。只桥接引擎状态和 WebView 回退，不复制 WebUI 会话文件解析。
 */
class NativeChatActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var shareChannel: MethodChannel? = null
    private var workspaceBridge: app.dsh.mobile.workspace.NativeWorkspaceBridge? = null
    private val maintenanceSettings = NativeMaintenanceSettings(this)
    private val storeSettings by lazy { NativeStoreSettings(this) }
    private val petSettings = NativePetSettings(this)
    private val systemPermissions = NativeSystemPermissions(this)
    private val connectionSettings = NativeConnectionSettings(this)
    private val diagnosticsSettings = NativeDiagnosticsSettings(this)
    private val updateSettings = NativeUpdateSettings(this)
    private val personalSettings = NativePersonalSettings(this)
    private val appearanceExtras = NativeAppearanceExtras(this)
    private val accessibilitySettings = NativeAccessibilitySettings(this)
    private val advancedMaintenance = NativeAdvancedMaintenance(this)
    private val draftIo = java.util.concurrent.Executors.newSingleThreadExecutor()

    /**
     * 运行模式切换的串行执行器。
     *
     * 切换要跑 [app.dsh.mobile.engine.EngineModeSelector.resolve]，而它会走
     * LinuxEngineLauncher.readiness() —— 里面做 SELinux 哨兵、写 distro 配置、
     * 装兼容 shim，实测十几到几十毫秒不等。放主线程会卡掉一帧，所以整段
     * （判定 → 落偏好 → 权威回读 → 请求重启）都在这里串行跑。
     */
    private val runtimeIo = java.util.concurrent.Executors.newSingleThreadExecutor()

    /**
     * 是否有一次切换正在执行。
     *
     * 面板上两个模式项都在同一帧可点，双击会并发两次「落偏好 + 重启引擎」，
     * 后者把前者的重启掐掉。这里用「不排队、直接回 busy」的语义：并发的第二次
     * 调用拿到的是一份如实说「正在切换」的回执，而不是排一次队再重启一遍。
     */
    @Volatile private var runtimeSwitching = false
    private data class LinuxInstallProgress(val id: String, val phase: String)
    @Volatile private var linuxInstallProgress: LinuxInstallProgress? = null

    /**
     * 「偏好已切、引擎还没重启」的待生效目标（wire）。
     *
     * 面板说「成功」指的是**权威判定**已经切过去了；引擎进程仍在用旧模式跑，
     * 直到用户点重启才开始用新模式 spawn。这个标记只作说明，不做动作 ——
     * 由 engineInfo() 在检测到 webUrl 换了一代（重启必然换 token）时清掉。
     */
    @Volatile private var pendingRuntimeTarget: String? = null
    @Volatile private var pendingRuntimeUrl: String = ""

    /**
     * 当前这个原生会话对应的 DSH 会话标识。
     *
     * 由 Flutter 侧在真正打开某个会话时经 [CHANNEL] 的 `setSession` 上报，
     * 不在这里猜：会话身份只有引擎与工作区知道。切回 Web 时把它带回去，
     * 让 Web 打开同一个会话，而不是"最近的一个"。
     */
    private var sessionId: String? = null
    private var settingsEntry = false

    override fun getBackgroundMode(): FlutterActivityLaunchConfigs.BackgroundMode =
        FlutterActivityLaunchConfigs.BackgroundMode.transparent

    override fun getRenderMode(): RenderMode = RenderMode.texture

    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private var pendingFirstFrame = false
    private var firstFrameDrawn = false
    private var windowFocused = false
    private var announced = false
    private var backdropView: android.widget.ImageView? = null
    private var backdropPath: String? = null
    private var backdropManager: android.view.WindowManager? = null
    private var backdropReleased = false
    private var launchFailed = false
    private var lastRootBackAt = 0L
    private val readyTimeout = Runnable { failLaunch("content-ready-timeout") }

    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        firstFrameDrawn = true
        announceVisibleOnce()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        windowFocused = hasFocus
        if (hasFocus) {
            configureEdgeToEdge()
            announceVisibleOnce()
        }
    }

    /** First-frame notifications are telemetry, never permission to remove the cover. */
    private fun announceVisibleOnce() {
        if (announced || !firstFrameDrawn || !windowFocused) return
        announced = true
        val target = channel
        if (target == null) pendingFirstFrame = true
        else target.invokeMethod("firstFrameShown", null)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Flutter can ask for these during super.onCreate/configureFlutterEngine.
        sessionId = if (savedInstanceState?.containsKey(EXTRA_SESSION_ID) == true) {
            savedInstanceState.getString(EXTRA_SESSION_ID)
        } else {
            intent?.getStringExtra(EXTRA_SESSION_ID)?.takeIf { it.isNotBlank() }
        }
        settingsEntry = savedInstanceState?.getBoolean(EXTRA_SETTINGS_ENTRY)
            ?: intent?.hasExtra(EXTRA_INITIAL_SETTINGS)
            ?: false
        backdropPath = intent?.getStringExtra(EXTRA_BACKDROP)?.takeIf { it.isNotBlank() }
        super.onCreate(savedInstanceState)
        publishSessionResult()
        configureEdgeToEdge()
        backdropPath?.let {
            handler.postDelayed(readyTimeout, BACKDROP_READY_TIMEOUT_MS)
            attachBackdrop(it)
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString(EXTRA_SESSION_ID, sessionId)
        outState.putBoolean(EXTRA_SETTINGS_ENTRY, settingsEntry)
    }

    override fun onResume() {
        super.onResume()
        if (!settingsEntry) {
            liveChat = java.lang.ref.WeakReference(this)
            sharedLaunch.ready()
            sessionId?.let { rememberNativeSession(it) }
        }
        connectionSettings.onResume()
        configureEdgeToEdge()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == ACTION_SHARED_DRAFT) shareChannel?.invokeMethod("reveal", null)
    }

    // Flutter has already offered Back to the drawer, dialogs and nested routes.
    // Finishing this root activity would reveal the WebView underneath it.
    override fun popSystemNavigator(): Boolean {
        if (settingsEntry || intent.action == ACTION_SHARED_DRAFT || launchFailed) {
            return super.popSystemNavigator()
        }
        val now = android.os.SystemClock.elapsedRealtime()
        if (lastRootBackAt > 0 && now - lastRootBackAt < 2_000L) {
            lastRootBackAt = 0L
            moveTaskToBack(true)
        } else {
            lastRootBackAt = now
            com.google.android.material.snackbar.Snackbar.make(
                findViewById<android.view.View>(android.R.id.content),
                R.string.back_exit_hint,
                com.google.android.material.snackbar.Snackbar.LENGTH_SHORT,
            ).show()
        }
        return true
    }

    override fun onPause() {
        lastRootBackAt = 0L
        connectionSettings.onPause()
        super.onPause()
    }

    @Suppress("DEPRECATION")
    private fun configureEdgeToEdge() {
        // Keep the same window rectangle before and after the Flutter handoff.
        // Insets remain available to Flutter; Android does not also inset its root.
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(false)
        }
        window.decorView.systemUiVisibility = window.decorView.systemUiVisibility or
            android.view.View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
            android.view.View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
            android.view.View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
        window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_TRANSLUCENT_STATUS or
            android.view.WindowManager.LayoutParams.FLAG_TRANSLUCENT_NAVIGATION)
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
        window.statusBarColor = android.graphics.Color.TRANSPARENT
        window.navigationBarColor = android.graphics.Color.TRANSPARENT
        if (android.os.Build.VERSION.SDK_INT >= 28) {
            window.navigationBarDividerColor = android.graphics.Color.TRANSPARENT
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    android.view.WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
        if (android.os.Build.VERSION.SDK_INT >= 29) {
            window.isStatusBarContrastEnforced = false
            window.isNavigationBarContrastEnforced = false
        }
    }

    /** The panel holds the captured Web frame until Flutter explicitly owns it. */
    private fun attachBackdrop(path: String) {
        val bitmap = runCatching { android.graphics.BitmapFactory.decodeFile(path) }.getOrNull()
        if (bitmap == null) {
            handler.post { failLaunch("backdrop-decode-failed") }
            return
        }
        val image = android.widget.ImageView(this).apply {
            scaleType = android.widget.ImageView.ScaleType.CENTER_CROP
            setImageBitmap(bitmap)
            setBackgroundColor(android.graphics.Color.TRANSPARENT)
        }
        val lp = android.view.WindowManager.LayoutParams(
            android.view.WindowManager.LayoutParams.MATCH_PARENT,
            android.view.WindowManager.LayoutParams.MATCH_PARENT,
            android.view.WindowManager.LayoutParams.TYPE_APPLICATION_PANEL,
            android.view.WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                android.view.WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE,
            android.graphics.PixelFormat.TRANSLUCENT,
        )
        lp.gravity = android.view.Gravity.TOP or android.view.Gravity.START
        // PixelCopy captured the full window; fitting the panel to system bars crops it.
        if (android.os.Build.VERSION.SDK_INT >= 30) lp.setFitInsetsTypes(0)
        if (android.os.Build.VERSION.SDK_INT >= 28) {
            lp.layoutInDisplayCutoutMode =
                android.view.WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        // The token is not available until the decor has attached. A queued add
        // must never resurrect a cover after an earlier release or failure.
        window.decorView.post {
            if (isFinishing || isDestroyed || backdropReleased || launchFailed) {
                image.setImageDrawable(null)
                return@post
            }
            lp.token = window.decorView.windowToken
            val manager = getSystemService(android.content.Context.WINDOW_SERVICE) as android.view.WindowManager
            val added = runCatching { manager.addView(image, lp) }
                .onFailure { logFade("backdrop overlay add failed: " + it) }
                .isSuccess
            if (!added) {
                image.setImageDrawable(null)
                failLaunch("backdrop-attach-failed")
                return@post
            }
            backdropView = image
            backdropManager = manager
            logFade("backdrop overlay attached: " + bitmap.width + "x" + bitmap.height)
        }
    }

    /** Return true only once the panel has actually been removed. */
    private fun releaseBackdrop(): Boolean {
        if (isFinishing || isDestroyed || launchFailed) return false
        if (!removeBackdrop()) return false
        backdropReleased = true
        handler.removeCallbacks(readyTimeout)
        logFade("backdrop released by flutter")
        app.dsh.mobile.update.AppUpdateScheduler.onStartupUiReady(this)
        return true
    }

    private fun removeBackdrop(): Boolean {
        val image = backdropView ?: return true
        val manager = backdropManager ?: return false
        val removed = runCatching { manager.removeViewImmediate(image) }
            .onFailure { logFade("backdrop remove failed: " + it) }
            .isSuccess
        if (!removed) return false
        // Do not recycle: a queued draw can still reference the BitmapDrawable.
        image.setImageDrawable(null)
        backdropView = null
        backdropManager = null
        return true
    }

    /** A timeout or explicit error returns to Web; it never reveals a placeholder. */
    private fun failLaunch(reason: String): Boolean {
        if (launchFailed || isFinishing || isDestroyed) return false
        launchFailed = true
        handler.removeCallbacks(readyTimeout)
        logFade("launch handoff failed: " + reason)
        runCatching { openWebFallback() }
            .onFailure { logFade("Web fallback failed: " + it) }
        removeBackdrop()
        finish()
        return true
    }

    /** Read the already captured file; the panel may still be queued for attachment. */
    private fun backdropPng(): ByteArray? {
        val path = backdropPath ?: return null
        val bytes = runCatching { java.io.File(path).readBytes() }.getOrNull()
        if (bytes == null || bytes.isEmpty()) {
            handler.post { failLaunch("backdrop-read-failed") }
            return null
        }
        return bytes
    }

    private fun logFade(message: String) {
        android.util.Log.i("NativeChatFade", message)
    }

    /**
     * 待保存的分享文本。用户先在系统文件选择器里定好位置，回调里才写入，
     * 不用应用自己的目录冒充"下载"。
     */
    private var pendingSaveText: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        shareChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL).also { shares ->
            shares.setMethodCallHandler { call, result ->
                val sid = call.argument<String>("sessionId")
                val id = call.argument<String>("id")
                if (sid.isNullOrBlank() || sid.length > 256 || (call.method == "list" && sid != sessionId)) {
                    result.error("share/session-changed", "The open conversation changed", null)
                    return@setMethodCallHandler
                }
                val method = call.method
                if (method !in setOf("list", "confirm", "remove")) {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val root = java.io.File(noBackupFilesDir, "shared-drafts")
                draftIo.execute {
                    val answer = runCatching {
                        when (method) {
                            "list" -> SharedDraftFiles.list(root, sid).map {
                                mapOf("id" to it.id, "path" to it.file.absolutePath, "name" to it.file.name,
                                    "size" to it.file.length(), "confirmed" to it.confirmed)
                            }
                            "confirm" -> SharedDraftFiles.confirm(root, sid, id)
                            else -> SharedDraftFiles.remove(root, sid, id)
                        }
                    }
                    handler.post {
                        answer.fold({ result.success(it) }, { result.error("share/io", "Failed to access shared draft", null) })
                    }
                }
            }
        }
        workspaceBridge?.close()
        workspaceBridge = app.dsh.mobile.workspace.NativeWorkspaceBridge(
            this, flutterEngine.dartExecutor.binaryMessenger,
        ) { supervisorOrNull()?.nativeWorkspaceScope() }
        channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL,
        ).also { methodChannel ->
            methodChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "readHubDevices" -> {
                        result.success(getSharedPreferences("native_hub_devices", MODE_PRIVATE).all)
                    }
                    "saveHubDevices" -> {
                        val devices = call.argument<Map<String, String>>("devices")
                        if (devices == null || devices.any { (origin, name) ->
                                origin.length > 512 || name.length > 256 || origin.contains('?') ||
                                    origin.contains('@') || origin.contains('#')
                            }) {
                            result.success(false)
                        } else {
                            val editor = getSharedPreferences("native_hub_devices", MODE_PRIVATE).edit().clear()
                            devices.forEach { (origin, name) -> editor.putString(origin, name) }
                            editor.apply()
                            result.success(true)
                        }
                    }
                    "queuedPrompt" -> {
                        draftIo.execute {
                            val answer = runCatching { NativePromptOutbox.run(noBackupFilesDir, call) }
                            handler.post {
                                answer.fold(
                                    { result.success(it) },
                                    { result.error("outbox/io", "Could not access the local outbox", null) },
                                )
                            }
                        }
                    }
                    "readSessionDraft", "writeSessionDraft" -> {
                        val id = call.argument<String>("id")
                        val text = call.argument<String>("text")
                        val writing = call.method == "writeSessionDraft"
                        if (id.isNullOrBlank() || id.length > 256 || (writing && (text == null || text.length > 1048576))) {
                            result.error("draft/invalid", "Invalid session draft", null)
                        } else {
                            // Keep missing-selection notices out of the text draft namespace.
                            // No attachment bytes, filenames or access paths are persisted here.
                            val marker = call.argument<Boolean>("attachmentMarker") == true
                            val prefs = getSharedPreferences(
                                if (marker) "native_chat_attachment_markers" else "native_chat_drafts",
                                MODE_PRIVATE,
                            )
                            draftIo.execute {
                                val value: Any? = runCatching {
                                    if (!writing) prefs.getString(id, null)
                                    else prefs.edit().apply {
                                        if (text.isNullOrEmpty()) remove(id)
                                        else putString(id, if (marker) "1" else text)
                                    }.commit()
                                }.getOrElse { if (writing) false else if (marker) "1" else null }
                                handler.post { result.success(value) }
                            }
                        }
                    }
                    "readDefaultWorkspace", "writeDefaultWorkspace", "clearDefaultWorkspace" -> {
                        val domain = call.argument<String>("domain")
                        val generation = call.argument<String>("generation")
                        val scope = supervisorOrNull()?.nativeWorkspaceScope()
                        if (scope == null || !scope.matches(domain, generation)) {
                            result.error("workspace/scope-unknown", "Running local Host data domain is unknown or changed", null)
                        } else {
                            val writing = call.method == "writeDefaultWorkspace"
                            val clearing = call.method == "clearDefaultWorkspace"
                            val target = call.argument<Map<String, Any?>>("target")
                            val validTarget = target != null && (
                                (target.size == 1 && target["home"] == true) ||
                                (target.size == 2 && (target["workspaceId"] as? String)?.isNotBlank() == true &&
                                    (target["path"] as? String)?.let { path ->
                                        path.startsWith("/") && path.none { it.code < 32 || it.code == 127 }
                                    } == true)
                                )
                            if (writing && !validTarget) {
                                result.error("workspace/invalid", "Invalid native default workspace target", null)
                            } else {
                                val queued = runCatching {
                                    runtimeIo.execute {
                                        val value = runCatching {
                                            check(supervisorOrNull()?.nativeWorkspaceScope() == scope)
                                            val prefs = getSharedPreferences("native_chat_ui", MODE_PRIVATE)
                                            val key = "defaultWorkspace.v1." + scope.domain
                                            if (writing) {
                                                val encoded = org.json.JSONObject(target!!).toString()
                                                val committed = prefs.edit().putString(key, encoded).commit()
                                                committed && prefs.getString(key, null) == encoded &&
                                                    supervisorOrNull()?.nativeWorkspaceScope() == scope
                                            } else if (clearing) {
                                                val committed = prefs.edit().remove(key).commit()
                                                committed && !prefs.contains(key) &&
                                                    supervisorOrNull()?.nativeWorkspaceScope() == scope
                                            } else {
                                                val stored = prefs.getString(key, null)
                                                val decoded = stored?.let { org.json.JSONObject(it) }
                                                val wire = decoded?.let { json ->
                                                    json.keys().asSequence().associateWith { json.get(it) }
                                                }
                                                check(supervisorOrNull()?.nativeWorkspaceScope() == scope)
                                                mapOf("domain" to scope.domain, "generation" to scope.generation, "target" to wire)
                                            }
                                        }
                                        handler.post {
                                            value.fold(
                                                onSuccess = { result.success(it) },
                                                onFailure = { result.error("workspace/preference-failed", "Native workspace preference unavailable", null) },
                                            )
                                        }
                                    }
                                }.isSuccess
                                if (!queued) result.error("workspace/preference-failed", "Native workspace preference executor unavailable", null)
                            }
                        }
                    }
                    "readAppearance" -> {
                        val prefs = getSharedPreferences("native_chat_ui", MODE_PRIVATE)
                        val uiPrefs = getSharedPreferences(DshApp.PREFS_UI, MODE_PRIVATE)
                        val legacyMode = prefs.getString("mode", null)
                        val savedMode = uiPrefs.getString("theme_mode", null)
                        val mode = savedMode
                            ?: legacyMode?.takeIf { it in setOf("system", "light", "dark") }
                            ?: ThemeMode.DARK.key
                        if (savedMode == null && mode == legacyMode) {
                            uiPrefs.edit().putString("theme_mode", mode).apply()
                        }
                        result.success(mapOf(
                            "mode" to mode,
                            "mood" to prefs.getString("mood", "mist"),
                            "sessionSidebarOpen" to prefs.getBoolean("sessionSidebarOpen", true),
                            "headerSymbols" to prefs.getBoolean("headerSymbols", false),
                            "headerCards" to prefs.getString("headerCards", null),
                            // Android 12+ wallpaper accent for the 「跟随壁纸」 palette.
                            "systemAccent" to systemAccentHex(),
                        ))
                    }
                    "writeSessionSidebar" -> {
                        val open = call.argument<Boolean>("open")
                        if (open == null) {
                            result.success(false)
                        } else {
                            val prefs = getSharedPreferences("native_chat_ui", MODE_PRIVATE)
                            val committed = prefs.edit().putBoolean("sessionSidebarOpen", open).commit()
                            result.success(committed && prefs.getBoolean("sessionSidebarOpen", !open) == open)
                        }
                    }
                    "writeHeaderSymbols" -> {
                        val symbols = call.argument<Boolean>("symbols")
                        if (symbols == null) {
                            result.success(false)
                        } else {
                            val prefs = getSharedPreferences("native_chat_ui", MODE_PRIVATE)
                            val committed = prefs.edit().putBoolean("headerSymbols", symbols).commit()
                            result.success(committed && prefs.getBoolean("headerSymbols", !symbols) == symbols)
                        }
                    }
                    "writeHeaderCards" -> {
                        // The header card layout as JSON; Flutter validates its content.
                        val json = call.argument<String>("json")
                        if (json == null || json.length > 65536) {
                            result.success(false)
                        } else {
                            val prefs = getSharedPreferences("native_chat_ui", MODE_PRIVATE)
                            val committed = prefs.edit().putString("headerCards", json).commit()
                            result.success(committed && prefs.getString("headerCards", null) == json)
                        }
                    }
                    "readCachedAccountProfile", "writeCachedAccountProfile" -> {
                        val writing = call.method == "writeCachedAccountProfile"
                        val arguments = call.arguments
                        draftIo.execute {
                            val value = runCatching { cachedAccountProfile(writing, arguments) }
                                .getOrElse { if (writing) false else null }
                            handler.post { result.success(value) }
                        }
                    }
                    "readModelPartnersAdDismissed" -> {
                        result.success(
                            mapOf(
                                "dismissed" to getSharedPreferences("native_chat_ui", MODE_PRIVATE)
                                    .getBoolean("modelPartnersAdDismissed", false),
                            ),
                        )
                    }
                    "writeModelPartnersAdDismissed" -> {
                        val dismissed = call.argument<Boolean>("dismissed")
                        if (dismissed == null) {
                            result.success(false)
                        } else {
                            val prefs = getSharedPreferences("native_chat_ui", MODE_PRIVATE)
                            val committed = prefs.edit()
                                .putBoolean("modelPartnersAdDismissed", dismissed)
                                .commit()
                            result.success(
                                committed &&
                                    prefs.getBoolean("modelPartnersAdDismissed", !dismissed) == dismissed,
                            )
                        }
                    }
                    "readLocale" -> result.success(LocaleHelper.get(this@NativeChatActivity))
                    "writeLocale" -> {
                        val language = call.argument<String>("language")
                        if (language in LocaleHelper.SUPPORTED && language != null) {
                            result.success(LocaleHelper.set(this, language))
                        } else {
                            result.success(false)
                        }
                    }
                    "consumeFirstFrame" -> {
                        // Dart 侧订阅前先问一句：首帧是不是已经显示过了？
                        val already = pendingFirstFrame || announced
                        pendingFirstFrame = false
                        result.success(already)
                    }
                    "consumeInitialSettings" -> {
                        result.success(
                            mapOf(
                                "destination" to intent.getStringExtra(EXTRA_INITIAL_SETTINGS),
                                "query" to intent.getStringExtra(EXTRA_INITIAL_SETTINGS_QUERY),
                            ),
                        )
                        if (intent.hasExtra(EXTRA_INITIAL_SETTINGS)) settingsEntry = true
                        intent.removeExtra(EXTRA_INITIAL_SETTINGS)
                        intent.removeExtra(EXTRA_INITIAL_SETTINGS_QUERY)
                    }
                    "writeAppearance" -> {
                        val mode = call.argument<String>("mode")
                        val mood = call.argument<String>("mood")
                        // Every DshMood name (flutter_ui/lib/src/theme/dsh_theme.dart);
                        // flutter_ui/test/appearance_allowlist_test.dart checks the list.
                        if (mode !in setOf("system", "light", "dark") || mood !in setOf("mist", "sand", "sage", "plum", "system", "gblue", "ggreen", "gneutral", "mono")) {
                            result.error("appearance/invalid", "Unknown appearance value", null)
                        } else {
                            val uiPrefs = getSharedPreferences(DshApp.PREFS_UI, MODE_PRIVATE)
                            val prefs = getSharedPreferences("native_chat_ui", MODE_PRIVATE)
                            val modeSaved = uiPrefs.edit().putString("theme_mode", mode).commit()
                            val moodSaved = prefs.edit().putString("mood", mood).commit()
                            result.success(
                                modeSaved && moodSaved &&
                                    uiPrefs.getString("theme_mode", null) == mode &&
                                    prefs.getString("mood", null) == mood,
                            )
                        }
                    }
                    "readSettingsIndexLayout" -> result.success(SettingsLayoutMode.current(this).id)
                    "writeSettingsIndexLayout" -> {
                        val id = call.argument<String>("layout")
                        val layout = SettingsLayoutMode.entries.firstOrNull { it.id == id }
                        if (layout == null) {
                            result.success(false)
                        } else {
                            result.success(SettingsLayoutMode.set(this, layout))
                        }
                    }
                    "readDisplaySize" -> result.success(DisplaySize.get(this).wire)
                    "writeDisplaySize" -> {
                        val wire = call.argument<String>("size")
                        val size = DisplaySize.Size.entries.firstOrNull { it.wire == wire }
                        if (size == null) {
                            result.error("display/invalid", "Unknown display size", null)
                        } else {
                            result.success(DisplaySize.set(this, size))
                        }
                    }
                    "engineInfo" -> result.success(engineInfo())
                    "linuxSettingsSnapshot" -> result.success(linuxSettingsSnapshot())
                    "linuxInstallProgress" -> result.success(linuxInstallProgress?.let {
                        mapOf("id" to it.id, "phase" to it.phase)
                    })
                    "installLinuxEnvironment" -> {
                        installLinuxEnvironment(call.argument<String>("id"), result)
                    }
                    "restartLinuxEngine" -> {
                        val supervisor = supervisorOrNull()
                        val settings = linuxSettingsSnapshot()
                        val accepted = !runtimeSwitching &&
                            supervisor != null &&
                            (pendingRuntimeTarget != null || settings["restartPending"] == true ||
                                (settings["linuxEnabled"] == true && settings["engineState"] == "stopped"))
                        if (accepted) {
                            val engine = checkNotNull(supervisor)
                            if (settings["engineState"] == "stopped") {
                                engine.start((application as DshApp).appScope)
                            } else {
                                engine.restart()
                            }
                        }
                        result.success(accepted)
                    }
                    "webUrl" -> result.success(supervisorOrNull()?.webUrl().orEmpty())
                    "engineState" -> result.success(engineState())
                    // 面板内切换运行模式：先落偏好，再由 EngineModeSelector.resolve()
                    // 做权威判定，readback 与目标不一致就回滚 —— 绝不把「写进去了」
                    // 当成「切成功了」。见 RuntimeModeAuthority 的注释。
                    "selectRuntimeMode" -> {
                        val target = call.argument<String>("mode")
                        switchRuntimeMode(target, result)
                    }
                    "openSshManager" -> { openSshManager(call.argument<String>("platform")); result.success(true) }
                    "openResource" -> {
                        val uri = call.argument<String>("uri")?.let { android.net.Uri.parse(it) }
                        val allowed = uri != null && uri.scheme in setOf("http", "https") && !uri.host.isNullOrEmpty() && uri.userInfo.isNullOrEmpty()
                        result.success(allowed && runCatching { startActivity(Intent(Intent.ACTION_VIEW, uri)) }.isSuccess)
                    }
                    "shareText" -> result.success(shareText(call.argument<String>("text"), call.argument<String>("subject")))
                    "openFile" -> result.success(
                        app.dsh.mobile.engine.OpenBridge(applicationContext).open(
                            call.argument<String>("path"),
                            call.argument<String>("mime"),
                        ),
                    )
                    "editWorkspaceFile" -> editWorkspaceFile(call, result)
                    "shareFile" -> result.success(
                        app.dsh.mobile.engine.OpenBridge(applicationContext).share(
                            call.argument<String>("path"),
                            call.argument<String>("mime"),
                        ),
                    )
                    "openFileBytes", "shareFileBytes" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        val name = call.argument<String>("name")
                        val mime = call.argument<String>("mime")
                        if (bytes == null || name == null) {
                            result.success(false)
                        } else {
                            val share = call.method == "shareFileBytes"
                            Thread({
                                val file = runCatching {
                                    app.dsh.mobile.engine.DeliveredFileCache.stage(
                                        java.io.File(cacheDir, "shared/deliveries"), name, bytes,
                                    )
                                }.getOrNull()
                                runOnUiThread {
                                    if (isFinishing || isDestroyed || file == null) {
                                        result.success(false)
                                    } else {
                                        val bridge = app.dsh.mobile.engine.OpenBridge(applicationContext)
                                        result.success(if (share) bridge.share(file.absolutePath, mime)
                                            else bridge.open(file.absolutePath, mime))
                                    }
                                }
                            }, "dsh-file-share").start()
                        }
                    }
                    "saveText" -> result.success(saveText(call.argument<String>("text"), call.argument<String>("suggestedName")))
                    // 首屏会话：从 Web 切过来时带进来的那个；没有就为 null，
                    // Flutter 会按引擎自己的目录决定打开哪一个。
                    "initialSession" -> {
                        val hint = if (sessionId == null && intent.action == ACTION_SHARED_DRAFT)
                            getSharedPreferences(SHARE_PREFS, MODE_PRIVATE).getString("last", null) else null
                        result.success(if (hint != null) mapOf("preferred" to hint) else sessionId)
                    }
                    // Flutter 真正打开会话后上报，供"切回 Web"带回同一会话。
                    "setSession" -> {
                        sessionId = call.argument<String>("sessionId")?.takeIf { it.isNotBlank() }
                        if (!settingsEntry) sessionId?.let { rememberNativeSession(it) }
                        publishSessionResult()
                        val selected = sessionId
                        draftIo.execute {
                            val pending = selected != null && runCatching {
                                SharedDraftFiles.hasFiles(java.io.File(noBackupFilesDir, "shared-drafts"), selected)
                            }.getOrDefault(true)
                            handler.post { result.success(if (pending) mapOf("sharedFiles" to selected) else true) }
                        }
                    }
                    "backdropImage" -> {
                        val bytes = backdropPng()
                        logFade("backdrop png requested, bytes=" + (bytes?.size ?: -1))
                        result.success(bytes)
                    }
                    "releaseBackdrop" -> result.success(releaseBackdrop())
                    "nativeContentReady" -> {
                        if (backdropPath == null && !isFinishing && !isDestroyed && !launchFailed) {
                            app.dsh.mobile.update.AppUpdateScheduler.onStartupUiReady(this)
                        }
                        result.success(true)
                    }
                    "launchFadeFailed" -> result.success(
                        failLaunch(call.argument<String>("reason") ?: "content-failed"),
                    )
                    "listWebPanelShortcuts" -> panelRequest(null, result)
                    "readWebPanelLayout" -> {
                        val prefs = getSharedPreferences("native_chat_ui", MODE_PRIVATE)
                        result.success(mapOf(
                            "collapsed" to prefs.getBoolean("webPanelsCollapsed", false),
                            "ids" to prefs.getString("webPanelOrder", null).orEmpty()
                                .split(',').filter(String::isNotBlank),
                        ))
                    }
                    "writeWebPanelLayout" -> {
                        val ids = call.argument<List<*>>("ids")
                        val collapsed = call.argument<Boolean>("collapsed")
                        if (collapsed == null || ids == null || ids.size > 128 ||
                            ids.any { it !is String || !WebPanelShortcuts.isValidId(it) }
                        ) {
                            result.success(false)
                        } else {
                            getSharedPreferences("native_chat_ui", MODE_PRIVATE).edit()
                                .putBoolean("webPanelsCollapsed", collapsed)
                                .putString("webPanelOrder", ids.distinct().joinToString(","))
                                .apply()
                            result.success(true)
                        }
                    }
                    "openWebPanelShortcut" -> {
                        val id = (call.arguments as? Map<*, *>)?.get("id") as? String
                        if (id.isNullOrBlank()) result.success(false) else panelRequest(id, result)
                    }
                    "openWebFallback" -> {
                        OnboardingChoices.setPreferNativeUi(this, false)
                        openWebFallback()
                        result.success(true)
                    }
                    else -> {
                        val handled = when {
                            call.method.startsWith("store") -> storeSettings.handle(call, result)
                            call.method.startsWith("pet") -> petSettings.handle(call, result)
                            call.method.startsWith("systemPermission") -> systemPermissions.handle(call, result)
                            call.method.startsWith("connectionSettings") -> connectionSettings.handle(call, result)
                            call.method.startsWith("diagnosticOverview") -> diagnosticsSettings.handle(call, result)
                            call.method.startsWith("update") -> updateSettings.handle(call, result)
                            call.method.startsWith("personalSettings") -> personalSettings.handle(call, result)
                            call.method.startsWith("appearanceExtras") -> appearanceExtras.handle(call, result)
                            call.method.startsWith("accessibilitySettings") -> accessibilitySettings.handle(call, result)
                            call.method.startsWith("advancedMaintenance") -> advancedMaintenance.handle(call, result)
                            else -> maintenanceSettings.handle(call, result)
                        }
                        if (!handled) result.notImplemented()
                    }
                }
            }
        }
    }

    /** 文件选择器的结果：拿到 Uri 才写，取消就丢弃待存文本。 */
    @Deprecated("FlutterActivity extends android.app.Activity; results arrive through this callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (workspaceBridge?.onActivityResult(requestCode, resultCode, data) == true) return
        if (maintenanceSettings.onActivityResult(requestCode, resultCode, data)) return
        if (advancedMaintenance.onActivityResult(requestCode, resultCode, data)) return
        if (petSettings.onActivityResult(requestCode, resultCode, data)) return
        if (appearanceExtras.onActivityResult(requestCode, resultCode, data)) return
        if (requestCode == REQUEST_SAVE_TEXT) {
            val text = pendingSaveText
            pendingSaveText = null
            val uri = data?.data
            if (resultCode != Activity.RESULT_OK || uri == null || text == null) return
            val ok = runCatching {
                contentResolver.openOutputStream(uri, "w")?.use { out ->
                    out.write(text.toByteArray(Charsets.UTF_8))
                    out.flush()
                } ?: error("output stream unavailable")
            }.isSuccess
            android.widget.Toast.makeText(
                this,
                if (ok) "Saved" else "Save failed. Try another location.",
                android.widget.Toast.LENGTH_LONG,
            ).show()
            return
        }
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        if (liveChat?.get() === this) liveChat = null
        shareChannel?.setMethodCallHandler(null)
        workspaceBridge?.close()
        workspaceBridge = null
        maintenanceSettings.close()
        petSettings.close()
        systemPermissions.close()
        connectionSettings.close()
        diagnosticsSettings.close()
        personalSettings.close()
        appearanceExtras.close()
        accessibilitySettings.close()
        advancedMaintenance.close()
        draftIo.shutdown()
        runtimeIo.shutdown()
        handler.removeCallbacksAndMessages(null)
        backdropReleased = true
        removeBackdrop()
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (!systemPermissions.onRequestPermissionsResult(requestCode)) {
            super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        workspaceBridge?.close()
        workspaceBridge = null
        channel?.setMethodCallHandler(null)
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /** 纯文本分享面板；返回是否真的弹出了选择器。 */
    private fun shareText(text: String?, subject: String?): Boolean {
        if (text.isNullOrBlank()) return false
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
            subject?.takeIf { it.isNotBlank() }?.let { putExtra(Intent.EXTRA_SUBJECT, it) }
        }
        return runCatching {
            startActivity(Intent.createChooser(intent, "Share conversation"))
            true
        }.getOrDefault(false)
    }

    private fun cachedAccountProfile(writing: Boolean, arguments: Any?): Any? {
        val prefs = getSharedPreferences("native_chat_account", MODE_PRIVATE)
        val limits = mapOf("id" to 256, "displayName" to 256, "email" to 512, "avatarUrl" to 2048)
        if (!writing) {
            if (!prefs.contains("id") || !prefs.contains("displayName")) return null
            return limits.keys.associateWith { prefs.getString(it, "") }
        }
        if (arguments == null) {
            return prefs.edit().clear().commit() && prefs.all.isEmpty()
        }
        val profile = arguments as? Map<*, *> ?: return false
        val values = limits.mapValues { (key, maxLength) ->
            val value = profile[key] as? String ?: return false
            if (value.length > maxLength) return false
            value
        }
        if (values.getValue("id").isBlank() || values.getValue("displayName").isBlank()) return false
        if (values.all { (key, value) -> prefs.getString(key, null) == value }) return true
        val editor = prefs.edit()
        values.forEach { (key, value) -> editor.putString(key, value) }
        return editor.commit() && values.all { (key, value) -> prefs.getString(key, null) == value }
    }

    private fun editWorkspaceFile(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        val host = supervisorOrNull()?.nativeHostSnapshot()
        val scope = host?.workspaceScope
        val requestedSession = call.argument<String>("sessionId")
        val root = call.argument<String>("workspaceRoot")?.let(::absoluteEditorPath)
        val target = call.argument<String>("path")?.let(::absoluteEditorPath)
        val directories = workspaceBridge
        if (scope == null || !scope.matches(call.argument("domain"), call.argument("generation")) ||
            requestedSession.isNullOrBlank() || requestedSession != sessionId || root == null || target == null
        ) {
            result.success(false)
            return
        }
        val queued = runCatching {
            runtimeIo.execute {
                val file = runCatching {
                    val linux = host.linuxFamily != null
                    fun local(path: java.io.File): java.io.File =
                        if (linux) LinuxEngineLauncher.get(this).hostPathOf(path.path)
                            ?.let { java.io.File(it) } ?: path else path
                    val localRoot = local(root)
                    val localTarget = local(target)
                    val workspace = localRoot.canonicalFile
                    val legacyRoot = EngineConfig.legacyWorkspacesRoot(this)
                    val managedRoots = listOfNotNull(
                        filesDir,
                        EngineConfig.workspaces(this),
                        EngineConfig.publicFilesRoot(this),
                        legacyRoot,
                    )
                    val managed = managedRoots.any { workspace.toPath().startsWith(it.canonicalFile.toPath()) }
                    if (managed || directories?.containsRegisteredSharedDirectory(scope, workspace) == true) {
                        WorkspaceTextEdit.resolve(workspace, localTarget) ?: legacyRoot?.let {
                            WorkspaceTextEdit.resolveHomeWorkspace(localRoot, localTarget, EngineConfig.dshHome(this), it)
                        }
                    } else null
                }.getOrNull()
                runOnUiThread {
                    val opened = file != null && !isFinishing && !isDestroyed &&
                        requestedSession == sessionId && supervisorOrNull()?.nativeWorkspaceScope() == scope &&
                        runCatching {
                            startActivity(Intent(this, FileEditorActivity::class.java)
                                .putExtra(FileEditorActivity.EXTRA_PATH, file.target.path)
                                .putExtra(FileEditorActivity.EXTRA_WORKSPACE_ROOT, file.root.path))
                        }.isSuccess
                    result.success(opened)
                }
            }
        }.isSuccess
        if (!queued) result.success(false)
    }

    private fun absoluteEditorPath(path: String): java.io.File? =
        path.takeIf { it.startsWith("/") && it.none { c -> c.code < 32 || c.code == 127 } &&
            it.split('/').none { part -> part == ".." } }?.let { java.io.File(it) }

    /** 让用户用系统文件选择器保存纯文本；回调里才写文件。 */
    private fun saveText(text: String?, suggestedName: String?): Boolean {
        if (text.isNullOrBlank()) return false
        pendingSaveText = text
        val name = suggestedName?.takeIf { it.isNotBlank() } ?: "dsh-conversation.txt"
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "text/plain"
            putExtra(Intent.EXTRA_TITLE, name)
        }
        return runCatching {
            startActivityForResult(intent, REQUEST_SAVE_TEXT)
            true
        }.getOrElse {
            pendingSaveText = null
            false
        }
    }

    private fun supervisorOrNull(): app.dsh.mobile.engine.EngineSupervisor? =
        (application as? DshApp)?.let { app ->
            runCatching { app.supervisor }.getOrNull()
        }

    /**
     * 判定结果转 wire 值。与 Flutter 侧 [HostInfo.runtimeMode] 的判据一一对应 ——
     * 两边都改才叫改，只改一边会让面板显示「未知环境」。
     */
    private fun runtimeWire(mode: app.dsh.mobile.engine.EngineModeSelector.Mode): String =
        when (mode) {
            app.dsh.mobile.engine.EngineModeSelector.Mode.NATIVE -> "native"
            app.dsh.mobile.engine.EngineModeSelector.Mode.LINUX -> "linux"
            app.dsh.mobile.engine.EngineModeSelector.Mode.NATIVE_FALLBACK -> "native_fallback"
        }

    /**
     * 当前**判定**值；未判定时是 "unknown"（面板显示「检测中」）。
     *
     * ⚠️ 不能只读 lastMode：EngineModeSelector.resolve() 在「Linux 已关闭」这条
     * 快路径上会在 resolveEarly 里提前返回，**不刷新 lastMode** —— 于是同进程内
     * 从 Linux 切回原生之后，lastMode 仍停在 LINUX（上一次判定留下的），而引擎
     * 下次 spawn 实际会走原生。直接透出 lastMode 就会让面板说「没切过去」。
     *
     * 这里按偏好归一：偏好关 ⇒ 判定恒为原生（这是 resolve() 自己的语义）；
     * 偏好开 ⇒ lastMode 才是真判定（LINUX / NATIVE_FALLBACK）。
     */
    private fun currentRuntimeWire(): String {
        if (!app.dsh.mobile.engine.EngineModeSelector.resolved) return "unknown"
        if (!app.dsh.mobile.engine.EngineModeSelector.isLinuxEnabled(this)) return "native"
        return runtimeWire(app.dsh.mobile.engine.EngineModeSelector.lastMode)
    }

    private fun engineInfo(): Map<String, Any> {
        val supervisor = supervisorOrNull()
        val hostSnapshot = supervisor?.nativeHostSnapshot()
        val webUrl = hostSnapshot?.webUrl.orEmpty()
        val distro = app.dsh.mobile.engine.EngineModeSelector.lastDistro
        val workspaceScope = hostSnapshot?.workspaceScope
        // 新启动的引擎会发布带新 token 的地址；地址为空时仍需保留重试入口。
        if (pendingRuntimeTarget != null && webUrl.isNotEmpty() && webUrl != pendingRuntimeUrl) {
            pendingRuntimeTarget = null
            pendingRuntimeUrl = ""
        }
        return mapOf(
            "webUrl" to webUrl,
            "available" to (hostSnapshot?.available == true),
            "state" to (hostSnapshot?.state?.diagnosticState() ?: "uninitialized"),
            "runtimeMode" to currentRuntimeWire(),
            "runtimeResolved" to app.dsh.mobile.engine.EngineModeSelector.resolved,
            "runtimeReason" to app.dsh.mobile.engine.EngineModeSelector.lastReason,
            "distro" to distro,
            "runtimeRestartPending" to (pendingRuntimeTarget != null),
            "workspaceDomain" to workspaceScope?.domain.orEmpty(),
            "workspaceGeneration" to workspaceScope?.generation.orEmpty(),
        )
    }

    private fun linuxSettingsSnapshot(): Map<String, Any> {
        val env = LinuxEnvironmentManager.get(this)
        val launcher = LinuxEngineLauncher.get(this)
        val active = env.activeOption()
        val activeId = if (active.family == LinuxRootfsCatalog.Family.UBUNTU) "ubuntu" else "alpine"
        val options = listOf("ubuntu", "alpine").map { id ->
            val option = linuxSettingsOption(id, active, env)
            val status = runCatching { env.status(option) }.getOrNull()
            val deployed = status?.state == LinuxEnvironmentManager.State.READY
            val reason = if (deployed) launcher.missingRuntimeDependency(option) else null
            val state = if (reason != null) {
                "incomplete"
            } else {
                status?.state?.name?.lowercase() ?: "unknown"
            }
            mapOf(
                "id" to id,
                "name" to if (id == "ubuntu") "Ubuntu" else "Alpine",
                "version" to option.versionLabel,
                "state" to state,
                "deployed" to deployed,
                "reason" to reason.orEmpty(),
            )
        }
        val host = supervisorOrNull()?.nativeHostSnapshot()
        val enabled = EngineModeSelector.isLinuxEnabled(this)
        val running = host?.available == true && host.linuxFamily == active.family
        val engineState = when {
            running -> "ready"
            host?.state is app.dsh.mobile.engine.EngineSupervisor.State.Starting ||
                host?.state is app.dsh.mobile.engine.EngineSupervisor.State.Installing ||
                host?.state is app.dsh.mobile.engine.EngineSupervisor.State.Backoff -> "starting"
            host?.state is app.dsh.mobile.engine.EngineSupervisor.State.Failed -> "failed"
            host?.available == true -> "different"
            else -> "stopped"
        }
        return mapOf(
            "active" to activeId,
            "linuxEnabled" to enabled,
            "restartPending" to (enabled && engineState in setOf("different", "failed")),
            "engineState" to engineState,
            "options" to options,
        )
    }

    private fun linuxSettingsOption(
        id: String,
        active: LinuxRootfsCatalog.Option,
        env: LinuxEnvironmentManager,
    ): LinuxRootfsCatalog.Option {
        val ubuntu = LinuxRootfsCatalog.Family.UBUNTU
        if (id == "ubuntu") return if (active.family == ubuntu) active else LinuxRootfsCatalog.byFamily(ubuntu)
        if (active.family != ubuntu) return active
        val alpine = LinuxRootfsCatalog.byFamily(LinuxRootfsCatalog.Family.ALPINE)
        val legacy = LinuxRootfsCatalog.byFamily(LinuxRootfsCatalog.Family.ALPINE_EDGE)
        if (!env.isDeployed(legacy)) return alpine
        val launcher = LinuxEngineLauncher.get(this)
        fun ready(option: LinuxRootfsCatalog.Option) =
            env.status(option).state == LinuxEnvironmentManager.State.READY &&
                launcher.missingRuntimeDependency(option) == null
        return if (!env.isDeployed(alpine) || (ready(legacy) && !ready(alpine))) legacy else alpine
    }

    private fun installLinuxEnvironment(rawId: String?, result: MethodChannel.Result) {
        val id = rawId?.takeIf { it == "alpine" || it == "ubuntu" }
        if (id == null) {
            result.error("linux/invalid", "Unknown Linux environment", null)
            return
        }
        if (runtimeSwitching) {
            result.success(mapOf("ok" to false, "reason" to "busy"))
            return
        }
        runtimeSwitching = true
        linuxInstallProgress = LinuxInstallProgress(id, "preparing")
        val queued = runCatching {
            runtimeIo.execute {
                var restartUrl = ""
                val outcome = runCatching {
                    val env = LinuxEnvironmentManager.get(this)
                    val previous = env.activeOption()
                    val target = linuxSettingsOption(id, previous, env)
                    prepareLinuxEnvironment(env, target) { phase ->
                        linuxInstallProgress = LinuxInstallProgress(id, phase)
                    }
                    val port = runtimePort()
                    val previousMode = currentRuntimeWire()
                    val previouslyEnabled = port.isLinuxEnabled()
                    val bootUrl = supervisorOrNull()?.webUrl().orEmpty()
                    val changedDistro = target.family != previous.family
                    var applied = false
                    try {
                        if (changedDistro) LinuxRootfsCatalog.setActiveExact(this, target.family, target.flavor)
                        val receipt = RuntimeModeAuthority.select(RuntimeModeAuthority.Target.LINUX, port, previousMode)
                        check(receipt.ok) { receipt.reason }
                        applied = true
                        if (changedDistro || receipt.restartRequired) restartUrl = bootUrl
                    } finally {
                        if (!applied) {
                            if (changedDistro) LinuxRootfsCatalog.setActiveExact(this, previous.family, previous.flavor)
                            if (port.isLinuxEnabled() != previouslyEnabled) port.setLinuxEnabled(previouslyEnabled)
                            port.resolve()
                        }
                    }
                    mapOf("ok" to true, "active" to id)
                }.getOrElse {
                    Log.w("NativeChat", "Linux environment setup failed for $id", it)
                    mapOf("ok" to false, "reason" to "install-failed")
                }
                handler.post {
                    linuxInstallProgress = null
                    runtimeSwitching = false
                    if (restartUrl.isNotEmpty()) {
                        pendingRuntimeTarget = "linux"
                        pendingRuntimeUrl = restartUrl
                    }
                    result.success(outcome)
                }
            }
        }.isSuccess
        if (!queued) {
            linuxInstallProgress = null
            runtimeSwitching = false
            result.success(mapOf("ok" to false, "reason" to "unavailable"))
        }
    }

    private fun prepareLinuxEnvironment(
        env: LinuxEnvironmentManager,
        target: LinuxRootfsCatalog.Option,
        reportPhase: (String) -> Unit,
    ) {
        val launcher = LinuxEngineLauncher.get(this)
        val initial = launcher.readiness(target)
        if (initial is LinuxEngineLauncher.Readiness.Ready) return
        val runner = EngineConfig.deployLinuxRunner(this)
        check(runner != null && EngineConfig.isFixedBaseLinuxRunner(runner)) { "Linux runner unavailable" }
        check(!env.runtimeInUse(target)) { "Linux runtime in use" }
        val deployed = env.ensureDeployed(target, onPhase = { reportPhase(it.wire) })
        check(deployed.state == LinuxEnvironmentManager.State.READY) { deployed.detail }
        reportPhase("preparing")
        check(env.repairRuntimeDependencies(target)) { "Linux dependencies incomplete" }
        reportPhase("checking")
        check(launcher.readiness(target) is LinuxEngineLauncher.Readiness.Ready) { "Linux environment incomplete" }
    }

    /**
     * 面板内切换运行模式的宿主实现。
     *
     * 只走 [RuntimeModeAuthority] 那条「先验 → 落偏好 → 权威回读 → 不一致回滚」的路径；
     * 不重启引擎、不起停止进程、不碰 su —— 重启是用户显式动作。
     * readiness() 会做几十毫秒的静态探测与幂等自愈，所以整段放到 [runtimeIo]。
     */
    private fun switchRuntimeMode(rawTarget: String?, result: MethodChannel.Result) {
        val requested = app.dsh.mobile.engine.RuntimeModeAuthority.Target.fromWire(rawTarget)
        if (requested == null) {
            result.error("runtime/invalid", "Unknown runtime mode", null)
            return
        }
        val previous = currentRuntimeWire()
        if (runtimeSwitching) {
            result.success(
                app.dsh.mobile.engine.RuntimeModeAuthority.Receipt(
                    ok = false,
                    target = requested.wire,
                    applied = previous,
                    previous = previous,
                    restartRequired = false,
                    reason = "busy",
                ).toWire(),
            )
            return
        }
        runtimeSwitching = true
        val bootUrlAtSwitch = supervisorOrNull()?.webUrl().orEmpty()
        // 执行器可能已随 Activity 关闭（RejectedExecutionException）：那样必须
        // 立刻解开锁并如实回失败，不能留一个「永远在切换中」的面板。
        val queued = runCatching {
            runtimeIo.execute {
                val receipt = try {
                    app.dsh.mobile.engine.RuntimeModeAuthority.select(
                        requested,
                        runtimePort(),
                        previous,
                    )
                } catch (t: Throwable) {
                    app.dsh.mobile.engine.RuntimeModeAuthority.Receipt(
                        ok = false,
                        target = requested.wire,
                        applied = currentRuntimeWire(),
                        previous = previous,
                        restartRequired = false,
                        reason = t.message ?: (t::class.simpleName ?: "unknown error"),
                    )
                }
                handler.post {
                    // 锁在**回执送达**的同一刻解开，而不是算完就解：否则两次点击
                    // 之间存在「算完了但界面还没收到」的窗口，第二次点击会在旧回执
                    // 尚未生效时又改一次偏好 —— 面板显示的成功就属于两次里较晚的那次。
                    runtimeSwitching = false
                    // 「重启后才生效」只在引擎**正在跑**时才成立；没在跑时下次启动
                    // 自然按新偏好 spawn，挂个待生效标记只会让面板一直挂着假提醒。
                    if (receipt.ok && receipt.restartRequired && bootUrlAtSwitch.isNotEmpty()) {
                        pendingRuntimeTarget = receipt.applied
                        pendingRuntimeUrl = bootUrlAtSwitch
                    }
                    result.success(receipt.toWire())
                }
            }
        }.isSuccess
        if (!queued) {
            // 执行器已随 Activity 关闭：如实回失败，并把锁解开，
            // 绝不留一个「永远在切换中」的面板。
            runtimeSwitching = false
            result.success(
                app.dsh.mobile.engine.RuntimeModeAuthority.Receipt(
                    ok = false,
                    target = requested.wire,
                    applied = previous,
                    previous = previous,
                    restartRequired = false,
                    reason = "unavailable",
                ).toWire(),
            )
        }
    }

    /** [app.dsh.mobile.engine.RuntimeModeAuthority.Port] 的真实实现。 */
    private fun runtimePort(): app.dsh.mobile.engine.RuntimeModeAuthority.Port =
        object : app.dsh.mobile.engine.RuntimeModeAuthority.Port {
            override fun isLinuxEnabled(): Boolean =
                app.dsh.mobile.engine.EngineModeSelector.isLinuxEnabled(this@NativeChatActivity)

            override fun setLinuxEnabled(on: Boolean) =
                app.dsh.mobile.engine.EngineModeSelector.setLinuxEnabled(
                    this@NativeChatActivity,
                    on,
                )

            override fun resolve(): String = runtimeWire(
                app.dsh.mobile.engine.EngineModeSelector.resolve(this@NativeChatActivity),
            )

            override fun lastReason(): String =
                app.dsh.mobile.engine.EngineModeSelector.lastReason

            /**
             * 与 LinuxActivity.toggleEngineMode 同一套判据（end-to-end readiness，
             * 不是「rootfs 目录存在」那种半判据），失败原因原样上交，由面板显示。
             */
            override fun linuxUnavailableReason(): String? =
                when (
                    val r = app.dsh.mobile.engine.LinuxEngineLauncher
                        .get(this@NativeChatActivity)
                        .readiness()
                ) {
                    is app.dsh.mobile.engine.LinuxEngineLauncher.Readiness.Ready -> null
                    is app.dsh.mobile.engine.LinuxEngineLauncher.Readiness.NeedsDeploy ->
                        "needs-deploy"
                    is app.dsh.mobile.engine.LinuxEngineLauncher.Readiness.NeedsPackages -> r.reason
                    is app.dsh.mobile.engine.LinuxEngineLauncher.Readiness.Unavailable -> r.reason
                }
        }

    private fun engineState(supervisor: app.dsh.mobile.engine.EngineSupervisor? = supervisorOrNull()): String =
        supervisor?.state?.value?.let { it::class.simpleName ?: "unknown" } ?: "uninitialized"

    /** SSH workspace routing is owned by the Web shell; no native deep link is verified. */
    private fun openSshManager(@Suppress("UNUSED_PARAMETER") platform: String?) {
        openWebFallback()
    }

    private fun panelRequest(id: String?, result: MethodChannel.Result) {
        val host = MainActivity.panelHost(taskId)
        val session = sessionId
        fun current() = !settingsEntry && !isFinishing && !isDestroyed && returnsToWeb() &&
            MainActivity.panelHost(taskId) === host && liveChat?.get() === this &&
            (id == null || (session != null && session == sessionId && hasWindowFocus()))
        if (host == null || !current()) {
            result.success(if (id == null) emptyList<Any>() else false)
            return
        }
        host.requestPanel(id, session, ::current) { value ->
            result.success(value)
            if (value == true) {
                // Temporary release path: the host WebView already selected the
                // real plugin panel, so return to it instead of leaving a second
                // partial panel implementation mounted in the native chat. Do
                // not publish the session result: that would navigate away from
                // the panel just selected in the existing WebView.
                returnToWebPluginPanel()
            }
        }
    }

    internal fun openRemoteHub(page: String) {
        val destination = Intent().putExtra(MainActivity.EXTRA_HUB_PAGE, page)
        if (returnsToWeb()) {
            setResult(RESULT_OK, destination)
            finish()
        } else {
            startActivity(destination.setClass(this, MainActivity::class.java)
                .setAction(MainActivity.ACTION_OPEN_REMOTE_HUB)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP))
        }
    }

    /** Return to the selected plugin panel without replaying the native session handoff. */
    private fun returnToWebPluginPanel() {
        if (returnsToWeb()) {
            setResult(RESULT_CANCELED)
            finish()
        } else {
            openWebFallback()
        }
    }

    /** 切回 Web 主界面，并把当前会话一并交回去。 */
    private fun openWebFallback() {
        if (returnsToWeb()) {
            publishSessionResult()
            finish()
        } else {
            startActivity(Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            })
        }
    }

    // Let Flutter handle nested Back routes; Android delivers this result only on Activity exit.
    private fun returnsToWeb(): Boolean = callingActivity?.className == MainActivity::class.java.name

    private fun publishSessionResult() {
        if (!returnsToWeb()) return
        val selected = sessionId
        if (selected == null || launchFailed) {
            setResult(RESULT_CANCELED)
        } else {
            setResult(RESULT_OK, Intent().putExtra(EXTRA_SESSION_ID, selected))
        }
    }

    private fun rememberNativeSession(id: String) {
        getSharedPreferences(SHARE_PREFS, MODE_PRIVATE).edit().putString("last", id).apply()
    }


    /**
     * Android 12+ 壁纸主色（Material You 的 system_accent1_600），以 `#RRGGBB`
     * 交给 Flutter 作为「跟随壁纸」配色的种子；更早的系统返回 null，Flutter
     * 侧据此回落到默认配色。
     */
    private fun systemAccentHex(): String? {
        if (android.os.Build.VERSION.SDK_INT < 31) return null
        return runCatching {
            val color = getColor(android.R.color.system_accent1_600)
            String.format("#%06X", color and 0xFFFFFF)
        }.getOrNull()
    }

    companion object {
        const val ACTION_SHARED_DRAFT = "app.dsh.mobile.action.SHARED_DRAFT"
        private const val SHARE_PREFS = "native_chat_drafts_meta"
        private const val SHARE_CHANNEL = "app.dsh.mobile/shared_draft"
        private var liveChat: java.lang.ref.WeakReference<NativeChatActivity>? = null
        private val sharedLaunch = SharedDraftLaunch()

        private fun live() = liveChat?.get()?.takeUnless { it.isFinishing || it.isDestroyed }
        fun sharedDraftSession(): String? = live()?.sessionId
        fun prefersNativeShare(context: android.content.Context): Boolean =
            live() != null || context.getSharedPreferences(SHARE_PREFS, MODE_PRIVATE).contains("last")

        fun returnedToWeb(context: android.content.Context) {
            sharedLaunch.ready()
            val prefs = context.getSharedPreferences(SHARE_PREFS, MODE_PRIVATE)
            if (prefs.contains("last")) prefs.edit().remove("last").apply()
        }

        const val EXTRA_SHARE_BATCH = "app.dsh.mobile.extra.SHARE_BATCH"
        fun openSharedDraft(from: Activity, batch: String) {
            val target = when (sharedLaunch.request(batch, live() != null)) {
                SharedDraftLaunch.Target.MAIN -> MainActivity::class.java
                SharedDraftLaunch.Target.CHAT -> NativeChatActivity::class.java
                else -> return
            }
            try {
                from.startActivity(Intent(from, target).apply {
                    action = ACTION_SHARED_DRAFT
                    putExtra(EXTRA_SHARE_BATCH, batch)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                })
            } catch (error: RuntimeException) {
                sharedLaunch.failed(batch)
                throw error
            }
        }
        const val CHANNEL = "app.dsh.mobile/native_chat"
        const val EXTRA_INITIAL_SETTINGS = "app.dsh.mobile.extra.INITIAL_SETTINGS"
        const val EXTRA_INITIAL_SETTINGS_QUERY = "app.dsh.mobile.extra.INITIAL_SETTINGS_QUERY"
        const val EXTRA_SETTINGS_ENTRY = "app.dsh.mobile.extra.SETTINGS_ENTRY"

        fun settingsIntent(context: android.content.Context, destination: String, query: String? = null) =
            Intent(context, NativeChatActivity::class.java).apply {
                setAction("app.dsh.mobile.settings.$destination")
                putExtra(EXTRA_INITIAL_SETTINGS, destination)
                putExtra(EXTRA_SETTINGS_ENTRY, true)
                query?.let { putExtra(EXTRA_INITIAL_SETTINGS_QUERY, it) }
            }

        /** Last-resort failure deadline; never interpreted as content-ready. */
        private const val BACKDROP_READY_TIMEOUT_MS = 45000L

        /**
         * 主界面拍下的入场底图（PNG 绝对路径）。
         *
         * 传路径不传 Bitmap：整屏 1080×2340 的 Bitmap 过 Intent 会撞
         * TransactionTooLargeException，而 PNG 只有一两百 KB。
         */
        const val EXTRA_BACKDROP = "app.dsh.mobile.extra.BACKDROP"
        private const val REQUEST_SAVE_TEXT = 5071

        /** 两个方向共用的会话承接 extra：Web→原生带进来，原生→Web 带回去。 */
        const val EXTRA_SESSION_ID = "app.dsh.mobile.extra.SESSION_ID"
    }
}
