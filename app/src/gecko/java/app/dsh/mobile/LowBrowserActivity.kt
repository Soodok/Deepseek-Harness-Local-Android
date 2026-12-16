package app.dsh.mobile

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.util.Log
import android.view.Gravity
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import app.dsh.mobile.engine.LocalPorts
import app.dsh.mobile.service.EngineService
import kotlinx.coroutines.launch
import org.mozilla.geckoview.AllowOrDeny
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension
import org.mozilla.geckoview.GeckoSession
import org.mozilla.geckoview.GeckoSession.PromptDelegate
import org.mozilla.geckoview.GeckoView
import org.mozilla.geckoview.WebRequestError

/**
 * 自带内核的网页宿主（-PwithGecko=true 时启用）。
 *
 * 移植自 DSH-APP/DSHA 的 low 变体思路（MIT）：内核只替换「网页宿主」这一层，
 * 引擎进程、运行时、数据目录与标准包完全相同 —— 换内核不代表换 DSH。
 *
 * ## 为什么需要它
 * 系统 WebView 由 OEM/Play 更新，停在旧版本的设备升不上去时，页面用到的
 * `:has()`（Chrome 105）、`color-mix()`（111）、`position-anchor`（125）
 * 会**静默降级**：能进去，但布局与浮层是错的。标准包对此的兜底是
 * 「升级 / 用系统浏览器打开」，而本 Activity 提供第三条：自带内核。
 *
 * ## 这一版的范围
 * 只做「把 DSH 的 WebUI 装进 Gecko 并跑起来」：引擎启动、健康后加载带 token
 * 的本地地址、标题/进度回调、错误提示与重试。**JS 桥还没接**（下载落盘、
 * 剪贴板、系统打开、返回栈），所以此版本对用户是不可用的半成品 —— 桥要按
 * DSHA 的 WebExtension + Port 方式补，见 assets/web-integration/manifest.json。
 */
class LowBrowserActivity : Activity() {

    private lateinit var session: GeckoSession
    private lateinit var browser: GeckoView
    private lateinit var runtime: GeckoRuntime
    private lateinit var status: TextView
    private var loadedUrl: String? = null

    /**
     * 文件选择器的挂起请求。
     *
     * GeckoView 的 onFilePrompt 要求返回一个「稍后才有结果」的 GeckoResult，
     * 所以不能让用户点选的这段时间被 GC —— 两个字段都必须在选完之后才清空。
     * 不接这个回调的表现是：聊天里点「上传附件」什么都不发生（页面以为用户取消了）。
     */
    private var filePrompt: PromptDelegate.FilePrompt? = null
    private var fileResult: GeckoResult<PromptDelegate.PromptResponse>? = null

    /**
     * 页面当前能不能后退。
     *
     * 不接 onBackPressed 的后果是实测过的：按系统返回键，Activity 直接 finish
     * 掉回桌面，用户以为「App 崩了」——DSH 的 WebUI 明明是能退一步的。
     * 这里用 Gecko 自己的历史状态，不猜页面语义。
     */
    private var canGoBack = false

    /** 监督器状态收集协程；onDestroy 必须取消（审查 2026-12-15：不取消会泄漏旧 Activity）。 */
    private var stateJob: kotlinx.coroutines.Job? = null

    /** 首次加载完成后把 Inbox 待交付文件注入输入框（Gecko 路径无 MainActivity.onPageFinished）。 */
    private var sharedInboxDelivered = false

    /**
     * 页面侧端口。返回键要向页面「问一句」：先让它关掉自己打开的浮层，
     * 关不掉再由宿主回退历史。没有这个引用就只能盲退，浮层会被历史回退盖住
     * ——用户看着像「返回键把对话框吃了」。
     */
    @Volatile private var pagePort: WebExtension.Port? = null

    /** 正在等页面回答「这个返回我处理了吗」。1200ms 拿不到答复就按未处理继续。 */
    private var backPending = false
    private var backSequence = 0

    /** 页面侧桥消息。全部在后台线程处理，避免 base64 落盘卡住 UI 线程。 */
    private val bridgeDelegate = object : WebExtension.MessageDelegate {
        /**
         * connectNative 走的是 Port，不是 onMessage —— 页面里 content.js 用的是
         * browser.runtime.connectNative('dsh')，所以消息全部从这里进来。
         * 只实现 onMessage 的话表现是「扩展装上了但一条消息都收不到」。
         */
        override fun onConnect(port: WebExtension.Port) {
            Log.i(TAG, "bridge port connected: ${port.name}")
            pagePort = port
            port.setDelegate(object : WebExtension.PortDelegate {
                override fun onPortMessage(message: Any, source: WebExtension.Port) {
                    // 不做 source === port 的身份判断：GeckoView 交回来的 Port 包装
                    // 不保证与 onConnect 里那个是同一个对象实例，用引用相等去过滤
                    // 会把**每一条**消息静默丢掉。只有一个端口，来源无需再鉴权。
                    Log.i(TAG, "port msg " + message?.javaClass?.simpleName + " " + message)
                    handleBridgeMessage(message)
                }

                override fun onDisconnect(source: WebExtension.Port) {
                    Log.i(TAG, "bridge port disconnected")
                    // 同样不做引用相等判断：包装不是同一实例，用 == 判会让引用永远不清。
                    pagePort = null
                }
            })
        }

        override fun onMessage(
            nativeApp: String,
            message: Any,
            sender: WebExtension.MessageSender,
        ): org.mozilla.geckoview.GeckoResult<Any?>? {
            handleBridgeMessage(message)
            // 桥是单向的（页面不等回复），返回 null 表示不需要回包。
            return null
        }
    }

    private fun handleBridgeMessage(message: Any) {
        // GeckoView 交过来的类型不一定是 JSONObject：port.postMessage 的对象在某些
        // 路径上是 JSON 文本，直接强转会把**每一条**消息静默丢掉 ——
        // 症状正是「端口连上了、页面也在发，但原生一条都没收到」。
        val json = when (message) {
            is org.json.JSONObject -> message
            is String -> runCatching { org.json.JSONObject(message) }.getOrNull()
            else -> runCatching { org.json.JSONObject(message.toString()) }.getOrNull()
        }
        if (json == null) {
            Log.w(TAG, "bridge message not JSON: " + message.javaClass.name + " " + message)
            return
        }
        Log.i(TAG, "bridge msg: " + json.optString("type"))
        when (json.optString("type")) {
                "download" -> Thread {
                    val result = runCatching {
                        app.dsh.mobile.engine.WebViewDownloader.saveBase64(
                            applicationContext,
                            json.optString("mime"),
                            json.optString("data"),
                            json.optString("name"),
                        )
                    }.getOrElse { it.message ?: "save failed" }
                    Log.i(TAG, "download result: $result")
                }.start()
                "copy" -> {
                    val text = json.optString("text")
                    val ok = runCatching {
                        val cm = getSystemService(android.content.ClipboardManager::class.java)
                        cm.setPrimaryClip(android.content.ClipData.newPlainText("text", text))
                        true
                    }.getOrDefault(false)
                    Log.i(TAG, "copy ok=$ok")
                }
                "open" -> {
                    val action = if (json.optString("action") == "share") {
                        android.content.Intent.ACTION_SEND
                    } else {
                        android.content.Intent.ACTION_VIEW
                    }
                    val ok = runCatching {
                        app.dsh.mobile.engine.OpenBridge(applicationContext)
                            .dispatchFromHost(action, json.optString("path"), json.optString("mime"))
                    }.getOrDefault(false)
                    Log.i(TAG, "open action=$action ok=$ok")
                }
                "backState" -> Log.i(TAG, "backState: ${json.optString("payload")}")
                // 页面回答了「这个返回我处理了吗」。id 必须与发起时一致 ——
                // 用户连按两次时，后一次请求会让前一次的答复失效。
                "back" -> {
                    if (!backPending || json.optInt("id") != backSequence) {
                        Log.i(TAG, "back reply ignored (stale): " + json)
                    } else {
                        backPending = false
                        val handled = json.optBoolean("handled")
                        Log.i(TAG, "back handled by page=" + handled)
                        if (!handled) historyBack()
                    }
                }
                "pageReady" -> {
                    Log.i(TAG, "page bridge ready: " + json)
                    // 首次就绪后把 Inbox 待交付文件经桥发给页面世界（Gecko 无 evaluateJs，
                    // 与 MainActivity.deliverInboxFiles 同一注入协议；审查 2026-12-15）。
                    if (!sharedInboxDelivered) deliverInboxWhenReady()
                }
                // 内容脚本活着。页面世界那一层是否可用看 pageReady，不看这里：
                // 内容脚本在隔离作用域，读 window.DshAndroid* 永远是 undefined。
                "hello" -> Log.i(TAG, "content script alive: " + json.optString("url"))
            }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val root = FrameLayout(this)
        browser = GeckoView(this)
        root.addView(
            browser,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )

        status = TextView(this).apply {
            text = getString(R.string.low_browser_booting)
            gravity = Gravity.CENTER
            setPadding(32, 32, 32, 32)
        }
        root.addView(
            status,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER,
            ),
        )
        setContentView(root)

        // ★必须用 getDefault 而不是 create：整个进程只允许一个 GeckoRuntime 实例。
        //   用 create 的话，Activity 被重建（旋转、返回栈恢复、崩溃重启）时必抛
        //   IllegalStateException: Only one GeckoRuntime instance is allowed，
        //   而且它抛在 onCreate 里 —— 表现就是「App 一进就闪退」。
        //   DSHA 用的也是 GeckoRuntime.getDefault(this)。
        runtime = GeckoRuntime.getDefault(applicationContext)
        session = GeckoSession().also { it.open(runtime) }
        browser.setSession(session)

        // 原生桥：页面侧由 assets/web-integration/content.js 提供与 WebView 同名的
        // window.DshAndroidDownloader / Clipboard / Open / Back，原生侧在这里收消息。
        // 名称 "dsh" 必须和 content.js 里的 connectNative('dsh') 一致。
        val controller = runtime.webExtensionController
        controller.ensureBuiltIn("resource://android/assets/web-integration/", EXTENSION_ID)
            .accept({ extension ->
                if (extension != null) {
                    // ★必须挂在 **session 级 controller** 上（DSHA 的做法）。
                    //   扩展级 extension.setMessageDelegate 能让 onConnect 触发 —— 端口能连上 ——
                    //   但页面后续 postMessage 的消息不会被派发到这里，表现为
                    //   「端口连上了、一条消息都收不到」。session 级才是消息的实际路由点。
                    session.webExtensionController
                        .setMessageDelegate(extension, bridgeDelegate, NATIVE_APP_NAME)
                    val md = extension.metaData
                    Log.i(
                        TAG,
                        "bridge extension ready: ${extension.id}" +
                            " name=${md?.name}" +
                            " origins=${md?.requiredOrigins?.joinToString(",")}" +
                            " perms=${md?.requiredPermissions?.joinToString(",")}",
                    )
                } else {
                    Log.w(TAG, "bridge extension not installed")
                }
            }, { e -> Log.w(TAG, "bridge extension failed: ${e?.message}") })

        session.contentDelegate = object : GeckoSession.ContentDelegate {
            override fun onTitleChange(s: GeckoSession, title: String?) {
                Log.i(TAG, "title: " + title)
            }

            /**
             * 内容进程崩溃 / 被回收：两者都不是「加载失败」，必须分别给话，
             * 而且都得让用户点一下重试 —— 停在白屏上用户只会以为 App 死了。
             */
            override fun onCrash(s: GeckoSession) {
                Log.w(TAG, "content process crashed")
                showRetry(getString(R.string.low_browser_crashed))
            }

            override fun onKill(s: GeckoSession) {
                Log.w(TAG, "content process killed")
                showRetry(getString(R.string.low_browser_killed))
            }
        }

        session.navigationDelegate = object : GeckoSession.NavigationDelegate {
            override fun onCanGoBack(s: GeckoSession, allowed: Boolean) {
                canGoBack = allowed
            }

            /**
             * 页面内的外站链接交给系统浏览器：Gecko 壳里没有我们的桥，也没有
             * DSH 的会话，留在壳里打开只会是一个转圈的白页。本机地址是 DSH 自己，必须放行。
             */
            override fun onLoadRequest(
                s: GeckoSession,
                request: GeckoSession.NavigationDelegate.LoadRequest,
            ): GeckoResult<AllowOrDeny> {
                val uri = request.uri
                if (isLocal(uri)) return GeckoResult.fromValue(AllowOrDeny.ALLOW)
                if (request.hasUserGesture) {
                    Log.i(TAG, "external link: " + uri)
                    runCatching {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(uri)))
                    }
                }
                return GeckoResult.fromValue(AllowOrDeny.DENY)
            }

            override fun onLoadError(
                s: GeckoSession,
                uri: String?,
                error: WebRequestError,
            ): GeckoResult<String>? {
                Log.w(TAG, "load error: " + error.code + " " + uri)
                showRetry(getString(R.string.low_browser_load_failed))
                return null
            }
        }

        session.promptDelegate = object : GeckoSession.PromptDelegate {
            /**
             * 聊天里的「上传附件」。GeckoView 不像 WebView 那样自带选择器，
             * 不实现这个回调，input type=file 点了没有任何反应。
             */
            override fun onFilePrompt(
                s: GeckoSession,
                prompt: PromptDelegate.FilePrompt,
            ): GeckoResult<PromptDelegate.PromptResponse> {
                if (prompt.type == PromptDelegate.FilePrompt.Type.FOLDER) {
                    // DSH 的附件都是单文件；让用户选目录只会是「选完没反应」。
                    return GeckoResult.fromValue(prompt.dismiss())
                }
                cancelFilePrompt()
                val result = GeckoResult<PromptDelegate.PromptResponse>()
                filePrompt = prompt
                fileResult = result
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("*/*")
                    .putExtra(
                        Intent.EXTRA_ALLOW_MULTIPLE,
                        prompt.type == PromptDelegate.FilePrompt.Type.MULTIPLE,
                    )
                prompt.mimeTypes?.takeIf { it.isNotEmpty() }?.let {
                    intent.putExtra(Intent.EXTRA_MIME_TYPES, it)
                }
                return try {
                    startActivityForResult(intent, REQUEST_FILE)
                    result
                } catch (e: RuntimeException) {
                    Log.w(TAG, "file picker unavailable: " + e.message)
                    cancelFilePrompt()
                    GeckoResult.fromValue(prompt.dismiss())
                }
            }
        }
        session.progressDelegate = object : GeckoSession.ProgressDelegate {
            override fun onPageStart(s: GeckoSession, url: String) {
                Log.i(TAG, "page start: $url")
            }

            override fun onPageStop(s: GeckoSession, success: Boolean) {
                Log.i(TAG, "page stop: success=$success")
                if (success) {
                    status.visibility = android.view.View.GONE
                } else {
                    status.text = getString(R.string.low_browser_load_failed)
                    status.visibility = android.view.View.VISIBLE
                }
            }
        }

        // 验收用：允许用 Intent 直接指一个页面（只在自家进程内启动，exported=false）。
        // 存在的意义是把「桥是否通」与「DSH 宿主是否起来」解耦 —— 宿主挂了也能单独验桥。
        // 仅 debug 构建接受这个入口：正式包只走监督器给的地址。
        // 仅 debug 构建接受测试入口；且只允许本机 loopback（审查 2026-12-15：
        // 原实现任意本地 App 可经 exported 的 MainActivity 转发 dsh_test_url 加载任意页面）。
        val testUrl = intent?.getStringExtra(EXTRA_TEST_URL)
            ?.takeIf { BuildConfig.DEBUG && isLocal(it) }
        if (!testUrl.isNullOrEmpty()) {
            Log.i(TAG, "test url: " + testUrl)
            loadedUrl = testUrl
            status.visibility = android.view.View.GONE
            session.loadUri(testUrl)
            return
        }

        val app = application as DshApp
        // 与标准包同一条启动链：监督器起引擎，健康后才有带 token 的地址。
        app.supervisor.start(app.appScope)
        // 前台服务（审查 2026-12-15）：MainActivity 的 HAS_GECKO 分支直接转交本宿主，
        // 绕过了 EngineService.start，导致后台无前台服务保活/通知。这里补上。
        runCatching { EngineService.start(applicationContext) }
        // 用 Application 的协程域收集，但把 Job 记下来在 onDestroy 取消（否则旧 Activity 泄漏）。
        stateJob = app.appScope.launch {
            app.supervisor.state.collect { state ->
                val url = app.supervisor.webUrl()
                runOnUiThread {
                    if (url.isNotEmpty() && url != loadedUrl) {
                        loadedUrl = url
                        Log.i(TAG, "loading $url")
                        status.visibility = android.view.View.GONE
                        session.loadUri(url)
                    } else if (url.isEmpty()) {
                        status.text = describe(state)
                        status.visibility = android.view.View.VISIBLE
                    }
                }
            }
        }
        // 分享到 DSH 的文件：在 pageReady（桥就绪）后经端口投递，见 handleBridgeMessage。
    }

    /** 把监督器状态翻成人话；不暴露内部类名给用户。 */
    private fun describe(state: app.dsh.mobile.engine.EngineSupervisor.State): String = when (state) {
        is app.dsh.mobile.engine.EngineSupervisor.State.Failed ->
            getString(R.string.low_browser_engine_failed, state.reason)
        else -> getString(R.string.low_browser_booting)
    }

    /**
     * 失败态统一入口：给一句话 + 一个可点的重试。
     *
     * 之前 onPageStop 失败时只把文案写上去，用户点它没反应 —— 在自带内核这条线上
     * 「白屏 + 一句死文案」和不做提示差不多，所以这里把点击也接上。
     */
    private fun showRetry(text: String) {
        status.text = text
        status.visibility = android.view.View.VISIBLE
        status.isClickable = true
        status.setOnClickListener {
            val url = loadedUrl
            if (url.isNullOrEmpty()) {
                finish()
            } else {
                status.visibility = android.view.View.GONE
                session.loadUri(url)
            }
        }
    }

    /** 把 Inbox 待交付的文件路径发给页面世界（Gecko 无 evaluateJavascript，
     *  经 WebExtension 端口投递，由 content/page-bridge 注入输入框；审查 2026-12-15）。 */
    private fun deliverInboxWhenReady() {
        window.decorView.postDelayed({
            if (isFinishing || isDestroyed) return@postDelayed
            val port = pagePort ?: return@postDelayed
            val files = Inbox.drain(applicationContext)
            if (files.isEmpty()) return@postDelayed
            val text = files.joinToString("\n") { "[received] $it" }
            val payload = org.json.JSONObject()
                .put("type", "inbox")
                .put("text", text)
            val sent = runCatching { port.postMessage(payload) }.isSuccess
            if (sent) sharedInboxDelivered = true
            Log.i(TAG, "inbox delivery -> sent=$sent (" + files.size + " file(s))")
        }, 1500L)
    }

    /** 只放行 DSH 自己的地址（同 host 且同引擎端口）；其余都按外站链接处理。
     *  审查 2026-12-15：原实现不限端口，任意本机端口页面都会拿到原生桥扩展。 */
    private fun isLocal(uri: String): Boolean {
        val parsed = runCatching { Uri.parse(uri) }.getOrNull() ?: return false
        val host = parsed.host ?: return false
        val port = parsed.port
        val allowedHost = host == "127.0.0.1" || host == "localhost" || host == "::1"
        return allowedHost && port > 0 &&
            port == LocalPorts.web
    }

    /** 放弃挂起的文件请求：必须 complete，否则页面会一直等这个 Promise。 */
    private fun cancelFilePrompt() {
        val prompt = filePrompt ?: return
        val result = fileResult
        filePrompt = null
        fileResult = null
        runCatching { result?.complete(prompt.dismiss()) }
    }

    @Deprecated("Activity 没有 registerForActivityResult，这里只能用旧接口")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST_FILE) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val prompt = filePrompt
        val result = fileResult
        filePrompt = null
        fileResult = null
        if (prompt == null || result == null) return

        val uris = ArrayList<Uri>()
        data?.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri)
        }
        if (uris.isEmpty()) data?.data?.let { uris.add(it) }
        if (resultCode != RESULT_OK || uris.isEmpty()) {
            result.complete(prompt.dismiss())
            return
        }
        // 拿持久读权限：上传后进程被杀、页面重建时，Uri 仍在但权限没了，
        // 表现是「附件在列表里但读不出内容」。拿不到也不算失败（可能本来就不支持）。
        uris.forEach {
            runCatching {
                contentResolver.takePersistableUriPermission(
                    it,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            }
        }
        result.complete(prompt.confirm(this, uris.toTypedArray()))
    }

    /**
     * 系统返回键：先退网页历史，退不动了才退出宿主。
     *
     * DSHA 在 low 变体里对「页面里还有浮层」做了额外处理（向页面发 Escape 让
     * React 自己关），那需要页面侧配合；这里先只做历史回退，行为明确、不会
     * 误关用户正在看的内容。
     */
    @Deprecated("Activity 未引入 onBackPressedDispatcher")
    override fun onBackPressed() {
        back()
    }

    /**
     * 返回键的完整语义，三级降级（与 DSHA 的 low 变体一致）：
     *
     *  1. 先问页面：它自己有没有开着浮层/对话框。页面回 handled=true 就到此为止 ——
     *     直接回退历史会把用户正在看的浮层一起盖掉，看着像「返回键把对话框吃了」。
     *  2. 页面说没处理、或 1200ms 内不答复（页面卡住/没装桥），就回退网页历史。
     *  3. 历史也退不动了，才退出宿主。
     *
     * 超时这条必须有：不设的话，页面一旦不回复，返回键就彻底失灵。
     */
    private fun back() {
        if (backPending) return
        val port = pagePort
        if (port == null) {
            historyBack()
            return
        }
        backPending = true
        val id = ++backSequence
        val sent = runCatching {
            port.postMessage(org.json.JSONObject().put("type", "back").put("id", id))
        }.isSuccess
        if (!sent) {
            backPending = false
            historyBack()
            return
        }
        // 页面不答复就别把返回键锁死：超时按「没处理」继续往下走。
        window.decorView.postDelayed({
            if (backPending && id == backSequence) {
                backPending = false
                Log.w(TAG, "back reply timeout, falling back to history")
                historyBack()
            }
        }, BACK_REPLY_TIMEOUT_MS)
    }

    private fun historyBack() {
        if (canGoBack) {
            runCatching { session.goBack() }
        } else {
            @Suppress("DEPRECATION")
            super.onBackPressed()
        }
    }

    override fun onPause() {
        // 与 DSHA 一致：退到后台就停内容进程的活动，省电也省内存；
        // 不 setActive(false) 的话，后台标签页的定时器/动画仍然跑。
        runCatching { session.setActive(false) }
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        runCatching { session.setActive(true) }
    }

    override fun onDestroy() {
        stateJob?.cancel()
        stateJob = null
        cancelFilePrompt()
        // 释放原生端口并断开内容脚本，避免旧页面继续持有桥（审查 2026-12-15）。
        runCatching { pagePort?.disconnect() }
        pagePort = null
        runCatching { session.close() }
        super.onDestroy()
    }

    private companion object {
        const val TAG = "LowBrowser"
        const val EXTENSION_ID = "dsh-bridge@dsh.mobile"
        const val NATIVE_APP_NAME = "dsh"
        const val EXTRA_TEST_URL = "dsh_test_url"
        /** 等页面回答「返回我处理了吗」的上限；超时即按未处理继续。 */
        const val BACK_REPLY_TIMEOUT_MS = 1200L
        const val REQUEST_FILE = 4101
    }
}
