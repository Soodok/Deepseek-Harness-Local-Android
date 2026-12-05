package app.dsh.mobile

import android.app.Activity
import android.os.Bundle
import android.util.Log
import android.view.Gravity
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import kotlinx.coroutines.launch
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension
import org.mozilla.geckoview.GeckoSession
import org.mozilla.geckoview.GeckoView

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

    /** 页面侧桥消息。全部在后台线程处理，避免 base64 落盘卡住 UI 线程。 */
    private val bridgeDelegate = object : WebExtension.MessageDelegate {
        /**
         * connectNative 走的是 Port，不是 onMessage —— 页面里 content.js 用的是
         * browser.runtime.connectNative('dsh')，所以消息全部从这里进来。
         * 只实现 onMessage 的话表现是「扩展装上了但一条消息都收不到」。
         */
        override fun onConnect(port: WebExtension.Port) {
            Log.i(TAG, "bridge port connected: ${port.name}")
            port.setDelegate(object : WebExtension.PortDelegate {
                override fun onPortMessage(message: Any, source: WebExtension.Port) {
                    if (source === port) handleBridgeMessage(message)
                }

                override fun onDisconnect(source: WebExtension.Port) {
                    Log.i(TAG, "bridge port disconnected")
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
            val json = message as? org.json.JSONObject ?: return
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
                "hello" -> Log.i(
                    TAG,
                    "bridge ready: downloader=${json.optBoolean("hasDownloader")}" +
                        " clipboard=${json.optBoolean("hasClipboard")}" +
                        " open=${json.optBoolean("hasOpen")}" +
                        " back=${json.optBoolean("hasBack")} url=${json.optString("url")}",
                )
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

        runtime = GeckoRuntime.create(applicationContext)
        session = GeckoSession().also { it.open(runtime) }
        browser.setSession(session)

        // 原生桥：页面侧由 assets/web-integration/content.js 提供与 WebView 同名的
        // window.DshAndroidDownloader / Clipboard / Open / Back，原生侧在这里收消息。
        // 名称 "dsh" 必须和 content.js 里的 connectNative('dsh') 一致。
        val controller = runtime.webExtensionController
        controller.ensureBuiltIn("resource://android/assets/web-integration/", EXTENSION_ID)
            .accept({ extension ->
                if (extension != null) {
                    // setMessageDelegate 在 WebExtension 上，不在 controller 上
                    extension.setMessageDelegate(bridgeDelegate, NATIVE_APP_NAME)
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
                Log.i(TAG, "title: $title")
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

        val app = application as DshApp
        // 与标准包同一条启动链：监督器起引擎，健康后才有带 token 的地址。
        app.supervisor.start(app.appScope)
        // 用 Application 的协程域而不是 lifecycleScope：本 Activity 没有引入
        // lifecycle-runtime-ktx，而且引擎监督器本来就比任何 Activity 活得久 ——
        // 旋转/重建时收集不该断掉，断掉就永远等不到 Healthy。
        // 所有 UI 与 GeckoSession 操作都切回主线程，GeckoSession 不是线程安全的。
        app.appScope.launch {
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
    }

    /** 把监督器状态翻成人话；不暴露内部类名给用户。 */
    private fun describe(state: app.dsh.mobile.engine.EngineSupervisor.State): String = when (state) {
        is app.dsh.mobile.engine.EngineSupervisor.State.Failed ->
            getString(R.string.low_browser_engine_failed, state.reason)
        else -> getString(R.string.low_browser_booting)
    }

    override fun onDestroy() {
        runCatching { session.close() }
        super.onDestroy()
    }

    private companion object {
        const val TAG = "LowBrowser"
        const val EXTENSION_ID = "dsh-bridge@dsh.mobile"
        const val NATIVE_APP_NAME = "dsh"
    }
}
