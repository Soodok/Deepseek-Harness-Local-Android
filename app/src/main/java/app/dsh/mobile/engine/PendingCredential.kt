package app.dsh.mobile.engine

import android.content.Context
import android.system.Os
import android.util.Log
import app.dsh.mobile.OnboardingChoices
import java.io.File

/**
 * 把引导里填的 DeepSeek API key 写进引擎的凭据库（2026-12）。
 *
 * ## 为什么在这里写、怎么写
 * 引擎默认的 DeepSeek 服务商（`@deepseek-ai/dsh-llm-deepseek-api-key`，config `apiKeyEnv:
 * DEEPSEEK_API_KEY`）从凭据库的 `refs.DEEPSEEK_API_KEY` 取 key；网页「模型」页写的也是这一项。
 * 凭据库是 `$DSH_HOME/.credentials.yaml`，格式由 `dsh-credentials-local` 定义：
 * ```yaml
 * version: 1
 * refs:
 *   DEEPSEEK_API_KEY: "sk-…"
 * records: …
 * ```
 * 引擎运行时会持有它的写锁、并把内容读进内存 —— 所以只在**引擎启动前**（监督器的预检窗口，
 * 外加端口探测确认引擎没在跑）合并这一项；不经过引擎 RPC，是因为 Kotlin 侧没有 RPC 客户端，
 * 而这一项在引擎启动时就会被读到，效果相同。
 *
 * ## 安全边界
 *  · 只动 `refs` 里的 `DEEPSEEK_API_KEY` 一行，其余内容（含注释、records）逐行原样保留；
 *  · 认不出的结构（没有 `version: 1`、行内写法的 refs、多行值）一律不动，key 留在暂存里，
 *    日志只记原因 —— 写坏凭据库会让引擎整个起不来（「config corrupt」），比没写更糟；
 *  · 先写同目录临时文件、chmod 600、再改名：引擎要求这个文件只有属主可读，否则拒绝启动；
 *  · 日志里永远不出现 key 的值。
 */
object PendingCredential {

    private const val TAG = "PendingCredential"
    const val REF = "DEEPSEEK_API_KEY"
    private const val MODE_OWNER_RW = 0x180 // 0600

    enum class Result { NOTHING, WRITTEN, ENGINE_RUNNING, LOCKED, UNSUPPORTED, FAILED }

    /**
     * 有暂存的 key 就合并进凭据库。[engineRunning] 为 true 时什么都不做（留到下次启动前）。
     * 写成功后删掉暂存；其余情况保留暂存，下次启动再试。
     */
    fun apply(ctx: Context, engineRunning: () -> Boolean): Result = synchronized(OnboardingChoices) {
        val key = runCatching { OnboardingChoices.pendingDeepSeekKey(ctx) }
            .getOrElse { return Result.FAILED } ?: return Result.NOTHING
        if (!OnboardingChoices.looksLikeApiKey(key)) return Result.FAILED
        if (engineRunning()) return Result.ENGINE_RUNNING.also { Log.i(TAG, "engine running; key kept for next start") }
        val file = CredentialProbe.credFile(ctx)
        if (File(file.path + ".lock").exists()) {
            Log.w(TAG, "credentials lock present; key kept for next start")
            return Result.LOCKED
        }
        runCatching {
            val current = if (file.isFile) file.readText() else null
            val merged = merge(current, key)
            if (merged == null) {
                Log.w(TAG, "credentials layout not recognised; left untouched, key kept")
                return Result.UNSUPPORTED
            }
            file.parentFile?.mkdirs()
            val tmp = File.createTempFile(".credentials.yaml.onboarding-", ".tmp", file.parentFile)
            try {
                Os.chmod(tmp.path, MODE_OWNER_RW)
                tmp.outputStream().use {
                    it.write(merged.toByteArray())
                    it.fd.sync()
                }
                check(tmp.renameTo(file))
            } finally {
                if (tmp.exists()) tmp.delete()
            }
            OnboardingChoices.clearPendingDeepSeekKey(ctx)
            Log.i(TAG, "DeepSeek key stored under refs.$REF")
            Result.WRITTEN
        }.getOrElse {
            Log.w(TAG, "write failed: ${it.javaClass.simpleName}")
            Result.FAILED
        }
    }

    /**
     * 把 `refs.DEEPSEEK_API_KEY` 设为 [key]，返回新全文；认不出的结构返回 null。
     * 纯函数，便于探针 / 单测直接喂文本。
     */
    fun merge(current: String?, key: String): String? {
        val value = quote(key.trim())
        if (current == null || current.isBlank()) {
            return "version: 1\nrefs:\n  $REF: $value\n"
        }
        val lines = current.split("\n").toMutableList()
        fun topLevel(line: String) = line.isNotEmpty() && !line[0].isWhitespace() && !line.startsWith("#")
        val versionOk = lines.any { topLevel(it) && VERSION_1.matches(it) }
        if (!versionOk) return null

        val refsAt = lines.indexOfFirst { topLevel(it) && it.startsWith("refs:") }
        if (refsAt < 0) {
            val body = current.trimEnd('\n')
            return "$body\nrefs:\n  $REF: $value\n"
        }
        // 行内写法（refs: {} / refs: {A: b}）不做改写：那需要真正的 YAML 编辑器
        if (!REFS_HEADER.matches(lines[refsAt])) return null

        var end = refsAt + 1
        while (end < lines.size && !topLevel(lines[end])) end++
        val block = (refsAt + 1 until end)
        val indent = block.map { lines[it] }
            .firstOrNull { it.isNotBlank() && !it.trimStart().startsWith("#") }
            ?.let { it.substring(0, it.length - it.trimStart().length) }
            ?: "  "
        val hit = block.firstOrNull { i ->
            val l = lines[i]
            l.startsWith(indent) && !l.startsWith("$indent ") &&
                l.trimStart().substringBefore(":").trim().trim('"', '\'') == REF && l.contains(":")
        }
        if (hit != null) {
            val after = lines[hit].substringAfter(":").trim()
            // 块标量（| / >）或下一行更深缩进（多行值）：不认识，别动
            if (after.startsWith("|") || after.startsWith(">")) return null
            val next = lines.getOrNull(hit + 1)
            if (next != null && hit + 1 < end && next.isNotBlank() && next.startsWith("$indent ")) return null
            lines[hit] = "$indent$REF: $value"
        } else {
            lines.add(refsAt + 1, "$indent$REF: $value")
        }
        return lines.joinToString("\n").let { if (it.endsWith("\n")) it else "$it\n" }
    }

    /** YAML 双引号字符串；key 只含可见 ASCII，需要转义的只有反斜杠和双引号 */
    private fun quote(s: String): String =
        "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

    private val VERSION_1 = Regex("""^version:\s*1\s*(#.*)?$""")
    private val REFS_HEADER = Regex("""^refs:\s*(#.*)?$""")
}
