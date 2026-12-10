package app.dsh.mobile.engine

import android.net.Uri
import android.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.TimeZone
import java.util.UUID

/**
 * 一键发起 DeepSeek 官方账号登录（2026-12，引导「登录 DeepSeek」用）。
 *
 * 与原生设置首页「登录 DeepSeek」走的是同一个引擎接口（`@deepseek-ai/dsh-api-account-controller`）：
 *  1. `GET  connect?token=<启动令牌>` 换一个 Peer Cookie（302 指向 api/remote.mux）；
 *  2. `POST api/account/getState` —— 已登录就不再发起；
 *  3. `POST api/account/startSignIn {client, callbackOrigin, loginSource}` 建一次登录尝试；
 *  4. 轮询 `account/getState`，等尝试进入 `waiting-browser`，取 `authorizeUrl` 交给浏览器。
 * 之后浏览器在官网授权完会回跳到引擎本机回调地址，由**引擎自己**换取并保存凭据 ——
 * 登录尝试的生命周期挂在引擎上，不依赖本客户端一直连着，所以这里拿到地址就可以返回。
 *
 * 为什么轮询而不是像 Flutter 那样订阅 `account/watch`：订阅要走 WebSocket 多路复用，
 * 而这里只需要等「授权地址出来」这一个时刻（通常 1–2 秒），HTTP 轮询足够，也不引入新依赖。
 *
 * 不跳设置页：用户可能用的是网页界面，被带进原生设置页既突兀、登录完也回不到原处。
 */
object DeepSeekSignIn {

    private const val TAG = "DeepSeekSignIn"
    private const val TIMEOUT_MS = 20_000
    private const val WAIT_BROWSER_MS = 30_000L
    private const val POLL_MS = 400L

    sealed interface Outcome {
        /** 授权地址已就绪：交给浏览器打开 */
        data class OpenBrowser(val url: Uri) : Outcome
        /** 已经登录过（凭据在库里），什么都不用做 */
        data object AlreadySignedIn : Outcome
        /** 发起失败：[reason] 只用于日志，不含令牌 / cookie */
        data class Failed(val reason: String) : Outcome
    }

    /**
     * @param webUrl 监督器给的带令牌 WebUI 地址（[EngineSupervisor.webUrl]）
     * @param locale 界面语言（zh / en …），决定官网授权页的语言
     * @param version 客户端版本号，引擎会作为 x-client-version 转给官网
     */
    suspend fun begin(webUrl: String, locale: String, version: String): Outcome = withContext(Dispatchers.IO) {
        runCatching { run(webUrl, locale, version) }.getOrElse {
            Log.w(TAG, "sign-in start failed: ${it.javaClass.simpleName}: ${redact(it.message, webUrl)}")
            Outcome.Failed(it.javaClass.simpleName)
        }
    }

    private suspend fun run(webUrl: String, locale: String, version: String): Outcome {
        val launch = URI(webUrl)
        require(launch.scheme == "http" && launch.host in LOOPBACK && launch.port > 0) { "not a loopback engine url" }
        val token = Uri.parse(webUrl).getQueryParameters("token").singleOrNull()?.takeIf { it.isNotEmpty() }
            ?: error("launch token missing")
        val base = launch.resolve("./")
        val origin = "http://${launch.host}:${launch.port}"
        val cookie = exchange(base, token)

        fun call(method: String, args: JSONObject): Any? = post(base, cookie, method, args)

        var state = call("account/getState", JSONObject()) as? JSONObject ?: error("bad state")
        if (state.optString("status") == "credential-stored") return Outcome.AlreadySignedIn

        val client = JSONObject()
            .put("version", version)
            .put("locale", locale)
            .put("timezoneOffsetSeconds", TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 1000)
        state = call(
            "account/startSignIn",
            JSONObject().put("client", client).put("callbackOrigin", origin).put("loginSource", "web"),
        ) as? JSONObject ?: error("bad start state")
        val attemptId = state.optJSONObject("attempt")?.optString("id")?.takeIf { it.isNotEmpty() }
            ?: error("no attempt id")

        val deadline = System.currentTimeMillis() + WAIT_BROWSER_MS
        while (true) {
            val attempt = state.optJSONObject("attempt")
            if (attempt != null && attempt.optString("id") == attemptId) {
                when (attempt.optString("phase")) {
                    "waiting-browser" -> {
                        val url = authorizeUrl(attempt, state) ?: error("invalid authorize url")
                        // 只记主机与路径：查询参数里有一次性的授权状态，不进日志
                        Log.i(TAG, "authorize page ready: ${url.host}${url.path}")
                        return Outcome.OpenBrowser(url)
                    }
                    "succeeded" -> return Outcome.AlreadySignedIn
                    "failed", "cancelled", "expired" -> return Outcome.Failed("phase-" + attempt.optString("phase"))
                }
            } else if (state.optString("status") == "credential-stored") {
                return Outcome.AlreadySignedIn
            }
            if (System.currentTimeMillis() > deadline) {
                // 等不到授权地址就撤掉这次尝试，别留一个悬空的登录在引擎里挡住下一次
                runCatching { call("account/cancelSignIn", JSONObject().put("attemptId", attemptId)) }
                return Outcome.Failed("timeout")
            }
            delay(POLL_MS)
            state = call("account/getState", JSONObject()) as? JSONObject ?: error("bad state")
        }
    }

    /**
     * 只放行官网自己的授权页：与 `links.usageUrl` 同源、路径是 `/dsh/authorize`、查询里不带 token。
     * 和 Flutter 端的校验一致 —— 引擎返回的地址若被篡改，不能把用户送去别的站点登录。
     */
    private fun authorizeUrl(attempt: JSONObject, state: JSONObject): Uri? {
        val raw = attempt.optString("authorizeUrl").takeIf { it.isNotEmpty() } ?: return null
        val usage = state.optJSONObject("links")?.optString("usageUrl")?.takeIf { it.isNotEmpty() } ?: return null
        val u = runCatching { URI(raw) }.getOrNull() ?: return null
        val p = runCatching { URI(usage) }.getOrNull() ?: return null
        if (u.scheme != "https" || u.scheme != p.scheme || u.authority != p.authority) return null
        if (u.path != "/dsh/authorize" || u.userInfo != null) return null
        val parsed = Uri.parse(raw)
        if (parsed.queryParameterNames.any { it.lowercase().contains("token") }) return null
        return parsed
    }

    private fun exchange(base: URI, token: String): String {
        val target = base.resolve("connect?token=" + URLEncoder.encode(token, "UTF-8") + "&interactions=answer")
        val conn = (URL(target.toString()).openConnection() as HttpURLConnection).apply {
            instanceFollowRedirects = false
            connectTimeout = TIMEOUT_MS
            readTimeout = TIMEOUT_MS
        }
        try {
            if (conn.responseCode != HttpURLConnection.HTTP_MOVED_TEMP) error("connect http ${conn.responseCode}")
            val location = conn.getHeaderField("Location") ?: error("connect without redirect")
            if (base.resolve("connect").resolve(location).path != base.resolve("api/remote.mux").path) {
                error("unexpected connect redirect")
            }
            val cookies = conn.headerFields.entries
                .filter { it.key.equals("Set-Cookie", ignoreCase = true) }
                .flatMap { it.value }
                .map { it.substringBefore(';').trim() }
                .filter { it.contains('=') }
            if (cookies.isEmpty()) error("no peer cookie")
            return cookies.joinToString("; ")
        } finally {
            runCatching { conn.inputStream.close() }
            conn.disconnect()
        }
    }

    private fun post(base: URI, cookie: String, method: String, args: JSONObject): Any? {
        val rpcId = "rpc-" + UUID.randomUUID()
        val body = JSONObject()
            .put("type", "client-request")
            .put("rpcId", rpcId)
            .put("method", method)
            .put("payload", JSONObject().put("args", args))
            .toString().toByteArray(Charsets.UTF_8)
        val conn = (URL(base.resolve("api/$method").toString()).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            instanceFollowRedirects = false
            connectTimeout = TIMEOUT_MS
            readTimeout = TIMEOUT_MS
            doOutput = true
            setRequestProperty("Content-Type", "application/json")
            setRequestProperty("Cookie", cookie)
        }
        try {
            conn.outputStream.use { it.write(body) }
            if (conn.responseCode !in 200..299) error("$method http ${conn.responseCode}")
            val text = conn.inputStream.use { it.readBytes().toString(Charsets.UTF_8) }
            val envelope = JSONObject(text)
            if (envelope.optString("type") != "server-response" || envelope.optString("rpcId") != rpcId) {
                error("$method bad envelope")
            }
            val result = envelope.optJSONObject("result") ?: error("$method no result")
            if (result.optBoolean("ok", false)) return result.opt("value")
            val code = result.optJSONObject("error")?.optString("code").orEmpty()
            error("$method failed $code")
        } finally {
            conn.disconnect()
        }
    }

    private fun redact(message: String?, webUrl: String): String {
        val token = Uri.parse(webUrl).getQueryParameter("token")
        return message.orEmpty().let { if (!token.isNullOrEmpty()) it.replace(token, "[redacted]") else it }
    }

    private val LOOPBACK = setOf("127.0.0.1", "localhost")
}
