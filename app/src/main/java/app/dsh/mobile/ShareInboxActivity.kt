package app.dsh.mobile

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import android.util.Log
import app.dsh.mobile.engine.EngineConfig
import java.io.File

/**
 * 接住「用 DSH Mobile 打开 / 分享到 DSH Mobile」进来的文件。
 *
 * ## 解决什么
 * 此前 App 只有 LAUNCHER 入口，`SEND` / `VIEW` / `SEND_MULTIPLE` /
 * `PROCESS_TEXT` 四个 intent-filter **一个都没有**。用户在微信里点一个
 * PDF「用其他应用打开」，或者长按文件「分享」，列表里根本不会出现我们 ——
 * 文件没法流进来，只能靠用户自己先存到手机再让 AI 去找。
 *
 * ## 做法
 * 这是一个**无界面**的转发 Activity：
 * 1. 把 `content://` 流复制进 App 私有目录 `files/inbox/`（外部 URI 的
 *    授权是临时的，复制一份才不会被回收；同时避免 WebView 侧再去拿权限）。
 * 2. 把落地路径写进一个待消费队列 `files/inbox/pending.json`。
 * 3. 拉起 [MainActivity]，由它把路径注入 WebUI 输入框。
 *
 * ## 为什么不用 `android:launchMode` 的 singleTop 直接复用 MainActivity
 * MainActivity 承载 WebView、启动引擎、管理遮罩，承担「接收文件」会把
 * 生命周期搅乱；而且用户可能在我们**没启动**的时候点文件进来，那时
 * MainActivity 还在冷启动、WebView 还没加载完，直接给它塞文件必然丢。
 * 所以先把文件落到磁盘，MainActivity 在 `onPageFinished` 之后自己来取。
 *
 * ## 不去重、不覆盖
 * 同名文件加时间戳后缀。用户连着分享三个 `report.pdf` 不能只剩一个。
 */
class ShareInboxActivity : Activity() {
    private lateinit var batch: String
    private var native = false
    private var owner: String? = null
    private var forwarded = false
    private var resumed = false
    private var copy: java.util.concurrent.CompletableFuture<Boolean>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        batch = savedInstanceState?.getString(STATE_BATCH) ?: SharedDraftFiles.newBatch()
        forwarded = savedInstanceState?.getBoolean("forwarded") == true
        if (forwarded) { finish(); return }
        val uris = collectUris(intent)
        val sharing = intent?.action == Intent.ACTION_SEND || intent?.action == Intent.ACTION_SEND_MULTIPLE
        if (uris.isEmpty()) {
            Log.w(TAG, "no uri in intent action=${intent?.action}")
            finish()
            return
        }
        native = savedInstanceState?.getBoolean("native") ?: (sharing && NativeChatActivity.prefersNativeShare(this))
        owner = if (savedInstanceState == null) NativeChatActivity.sharedDraftSession()
                else savedInstanceState.getString("owner")
        @Suppress("UNCHECKED_CAST")
        val retained = lastNonConfigurationInstance as? java.util.concurrent.CompletableFuture<Boolean>
        val result = retained ?: java.util.concurrent.CompletableFuture<Boolean>()
        copy = result
        result.thenRun { runOnUiThread { forwardIfReady() } }
        if (retained == null) {
            Thread {
                result.complete(runCatching {
                    if (native) {
                        require(uris.size <= 5)
                        val sources = uris.map { uri ->
                            require(canImport(uri))
                            SharedDraftFiles.Source(resolveName(uri)) { contentResolver.openInputStream(uri) }
                        }
                        SharedDraftFiles.stage(File(noBackupFilesDir, "shared-drafts"), batch, owner, sources)
                    } else {
                        val saved = ArrayList<String>(uris.size)
                        synchronized(webCopies) {
                            for (uri in uris) {
                                val file = runCatching { if (canImport(uri)) copyIn(uri) else null }.getOrNull()
                                if (file != null) saved.add(file.absolutePath)
                            }
                            appendPending(saved)
                        }
                        require(saved.isNotEmpty())
                    }
                }.isSuccess)
            }.start()
        }
    }

    override fun onRetainNonConfigurationInstance(): Any? = copy

    override fun onSaveInstanceState(state: Bundle) {
        super.onSaveInstanceState(state)
        state.putString(STATE_BATCH, batch)
        state.putString("owner", owner)
        state.putBoolean("native", native)
        state.putBoolean("forwarded", forwarded)
    }

    override fun onPostResume() {
        super.onPostResume()
        resumed = true
        forwardIfReady()
    }

    override fun onPause() {
        resumed = false
        super.onPause()
    }

    private fun forwardIfReady() {
        val result = copy ?: return
        if (!result.isDone || !resumed || forwarded || isFinishing || isDestroyed) return
        forwarded = true
        try {
            if (result.join()) {
                if (native) NativeChatActivity.openSharedDraft(this, batch)
                else startActivity(Intent(this, MainActivity::class.java).apply {
                    action = ACTION_WEB_INBOX
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                })
            } else {
                android.widget.Toast.makeText(this, R.string.share_draft_failed, android.widget.Toast.LENGTH_LONG).show()
            }
        } finally {
            finish()
        }
    }

    /** 从 intent 里收集所有可能的文件 URI（SEND / VIEW / SEND_MULTIPLE 形态不同）。 */
    private fun collectUris(intent: Intent?): List<Uri> {
        intent ?: return emptyList()
        val out = ArrayList<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { out.add(it) }
                // 有些 App（尤其国产 IM）不给 EXTRA_STREAM，而是把 uri 放在 data 里
                intent.data?.let { if (it !in out) out.add(it) }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { out.addAll(it) }
            }
            Intent.ACTION_VIEW -> intent.data?.let { out.add(it) }
            else -> intent.data?.let { out.add(it) }
        }
        intent.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { if (it !in out) out.add(it) }
        }
        return out.distinct().filter { it.scheme == "content" || it.scheme == "file" }
    }

    private fun canImport(uri: Uri): Boolean {
        if (uri.scheme == "file") {
            val path = File(uri.path ?: return false).canonicalFile.toPath()
            val external = android.os.Environment.getExternalStorageDirectory().canonicalFile.toPath()
            return path.startsWith(external) && !path.startsWith(external.resolve("Android"))
        }
        val authority = uri.authority ?: return false
        if ('@' in authority) return false
        val provider = packageManager.resolveContentProvider(authority, 0)
        if (provider?.applicationInfo?.uid == applicationInfo.uid) return false
        val granted = checkUriPermission(uri, android.os.Process.myPid(), android.os.Process.myUid(),
            Intent.FLAG_GRANT_READ_URI_PERMISSION) == android.content.pm.PackageManager.PERMISSION_GRANTED
        return granted || (provider?.exported == true && provider.readPermission == null && provider.pathPermissions.isNullOrEmpty())
    }

    /**
     * 把外部 URI 复制进 `files/inbox/`。
     *
     * 文件名优先用 content resolver 的 `OpenableColumns.DISPLAY_NAME`（微信/
     * 文件管理器都会填），拿不到再从路径末段猜，都没有就叫 `shared-<时间戳>`。
     * 一律清洗掉路径分隔符与 `..`，避免外部输入构造出目录穿越。
     */
    private fun copyIn(uri: Uri): File? {
        val dir = EngineConfig.inboxDir(this)
        val name = resolveName(uri)
        val target = uniqueFile(dir, name)
        val input = contentResolver.openInputStream(uri) ?: return null
        return try {
            input.use { src -> target.outputStream().use { dst -> src.copyTo(dst, 64 * 1024) } }
            target.takeIf { it.length() > 0 }
        } catch (e: Exception) {
            runCatching { target.delete() }
            throw e
        }
    }

    private fun resolveName(uri: Uri): String {
        val fromResolver = runCatching {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
        }.getOrNull()
        val raw = fromResolver?.takeIf { it.isNotBlank() }
            ?: uri.lastPathSegment?.substringAfterLast('/')
            ?: "shared-${System.currentTimeMillis()}"
        return sanitize(raw)
    }

    /** 去掉路径分隔符、控制字符与前导点，防止 `../../` 之类穿越到别处。 */
    private fun sanitize(name: String): String {
        val cleaned = name
            .replace('/', '_')
            .replace('\\', '_')
            .filter { it.code >= 0x20 }
            .trim()
            .trimStart('.')
        return cleaned.ifBlank { "shared-${System.currentTimeMillis()}" }.take(120)
    }

    /** 同名不覆盖：`a.pdf` → `a-1720000000000.pdf`。 */
    private fun uniqueFile(dir: File, name: String): File {
        val first = File(dir, name)
        if (!first.exists()) return first
        val dot = name.lastIndexOf('.')
        val stem = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""
        return File(dir, "$stem-${System.currentTimeMillis()}$ext")
    }

    /**
     * 追加到待消费队列。
     *
     * 用 JSON 数组而不是「一个文件一行」：文件名可能含换行（少见但合法），
     * 行格式会坏掉。队列由 [Inbox] 在读的时候原子替换（写临时文件 + rename）。
     */
    private fun appendPending(paths: List<String>) {
        if (paths.isEmpty()) return
        synchronized(Inbox) {
            val prev = Inbox.pending(this)
            Inbox.writePending(this, prev + paths)
        }
    }

    companion object {
        private const val STATE_BATCH = "share.batch"
        private val webCopies = Any()
        const val ACTION_WEB_INBOX = "app.dsh.mobile.action.WEB_INBOX"
        private const val TAG = "ShareInbox"
    }
}
