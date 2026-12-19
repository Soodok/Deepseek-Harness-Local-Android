package app.dsh.mobile.engine

import android.content.Context
import android.net.Uri
import app.dsh.mobile.DshApp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.io.File
import java.net.URI
import java.net.URLDecoder
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** Login for a prepared runtime with no running chat engine. No browser cookies cross this boundary. */
object StandaloneSignIn {
    enum class Result { STORED, EXISTING, BUSY, NOT_READY, CANCELLED, EXPIRED, FAILED }

    suspend fun signIn(
        context: Context,
        locale: String,
        version: String,
        openBrowser: (Uri) -> Boolean,
    ): Result = withContext(Dispatchers.IO) {
        val app = context.applicationContext as DshApp
        try {
            app.supervisor.whileEngineIdle {
                val root = EngineConfig.engineRoot(app)
                val node = EngineConfig.nodeBin(app)
                if (!node.canExecute() || !EngineConfig.dshEntry(app).isFile) {
                    return@whileEngineIdle Result.NOT_READY
                }
                val source = app.assets.open("standalone-sign-in.mjs").bufferedReader().use { it.readText() }
                val builder = ProcessBuilder(node.path, "--input-type=module", "--eval", source, locale, version)
                    .directory(root.resolve("lib"))
                    .redirectError(ProcessBuilder.Redirect.to(File("/dev/null")))
                // Do not inherit the chat profile, third-party plugins, bridge secrets or NODE_OPTIONS.
                builder.environment().apply {
                    clear()
                    put("LD_LIBRARY_PATH", "${root.resolve("lib")}:${root.resolve("usr/lib")}")
                    put("HOME", app.filesDir.path)
                    put("DSH_HOME", EngineConfig.dshHome(app).absolutePath)
                    put("TMPDIR", app.cacheDir.path)
                    root.resolve("etc/tls/openssl.cnf").takeIf(File::isFile)?.let { put("OPENSSL_CONF", it.path) }
                    root.resolve("etc/tls/cert.pem").takeIf(File::isFile)?.let { put("SSL_CERT_FILE", it.path) }
                }
                runHelper(builder.start()) { url ->
                    withContext(Dispatchers.Main.immediate) { openBrowser(Uri.parse(url)) }
                }
            } ?: Result.BUSY
        } catch (e: CancellationException) {
            // A competing engine start cancels only the idle lease, not the caller.
            currentCoroutineContext().ensureActive()
            Result.BUSY
        } catch (_: Exception) {
            Result.FAILED
        }
    }

    internal suspend fun runHelper(process: Process, openBrowser: suspend (String) -> Boolean): Result {
        val events = Channel<String>(2)
        try {
            thread(isDaemon = true, name = "onboarding-account-result") {
                try {
                    process.inputStream.bufferedReader().useLines { lines ->
                        for (line in lines) if (!events.trySend(line).isSuccess) break
                    }
                } catch (_: java.io.IOException) {
                    // A cancelled attempt closes the pipe.
                } finally {
                    events.close()
                }
            }
            suspend fun receive(): JSONObject? = events.receiveCatching().getOrNull()?.let { JSONObject(it) }
            var event = withTimeoutOrNull(30_000) { receive() } ?: return Result.FAILED
            if (event.optString("type") == "browser") {
                val url = event.optString("url")
                if (!validDestination(url) || !openBrowser(url)) return Result.FAILED
                event = withTimeoutOrNull(305_000) { receive() ?: JSONObject() } ?: return Result.EXPIRED
            }
            return when (event.optString("type")) {
                "stored" -> Result.STORED
                "existing" -> Result.EXISTING
                "expired" -> Result.EXPIRED
                "cancelled" -> Result.CANCELLED
                else -> Result.FAILED
            }
        } finally {
            events.cancel()
            // EOF asks the provider to cancel, or finish a commit already in progress.
            runCatching { process.outputStream.close() }
            if (!process.waitFor(3, TimeUnit.SECONDS)) {
                process.destroyForcibly()
                process.waitFor(1, TimeUnit.SECONDS)
            }
            runCatching { process.inputStream.close() }
        }
    }

    internal fun validDestination(raw: String): Boolean = runCatching {
        val url = URI(raw)
        url.scheme == "https" && url.rawAuthority == "platform.deepseek.com" &&
            url.rawPath == "/dsh/authorize" && url.fragment == null &&
            url.rawQuery.orEmpty().split('&').none {
                URLDecoder.decode(it.substringBefore('='), "UTF-8").contains("token", ignoreCase = true)
            }
    }.getOrDefault(false)
}
