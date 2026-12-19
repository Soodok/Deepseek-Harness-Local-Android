package app.dsh.mobile.engine

import android.content.Context
import android.os.Environment
import android.util.Log
import app.dsh.mobile.engine.BackupLayout.Companion.REGISTRY
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.util.zip.Deflater
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

/**
 * 用户数据备份与合并恢复。
 *
 * ## 包里有什么
 *   manifest.json                  schemaVersion / 版本号 / 导出时间 / 各目录文件数
 *   sessions/...                   对话（dsh-home/sessions，通常是指向公开目录的软链）
 *   workspaces/...                 工作区文件
 *   app-preferences.json           可迁移的界面偏好（白名单）
 *   storages/workspace.json        工作区注册表 —— 漏了它，恢复后会话文件在、列表里没有
 *
 * ## 刻意不包含
 *   · profiles/（API key、登录态）：zip 会被随手转发，凭据不能默认进包；
 *   · engine/extensions/：体积大、可重装；
 *   · node_modules/：可由包管理器重建，且动辄数万文件；
 *   · 软链：只记录跳过数量，绝不跟随（防把链指向的外部内容打进包）。
 *
 * ## 失败策略
 * 任何一个文件读不出来就整体失败并抛出，由调用方删掉半成品 —— 宁可让用户看到
 * 「导出失败：<路径>」，也不能给出一个「看起来成功、其实缺东西」的备份。
 * 每一步都写进 engine.log（前缀 `[export]`），用户反馈时导出日志即可定位。
 *
 * 只读操作：不停引擎、不改任何文件。引擎运行中追加写入的会话，导出的是当时的快照。
 */
object DataExport {

    const val SCHEMA_VERSION = 2

    private const val TAG = "DataExport"
    private fun layout(ctx: Context) = BackupLayout(
        EngineConfig.dshHome(ctx),
        Environment.getExternalStorageDirectory(),
        ctx.getExternalFilesDir(null),
        EngineConfig.workspaces(ctx),
    )

    data class Summary(
        val sessionFiles: Int,
        val workspaceFiles: Int,
        val hasRegistry: Boolean,
        val preferenceCount: Int,
        val skippedLinks: Int,
        val bytes: Long,
    )

    class ExportException(message: String) : IOException(message)

    /**
     * 把用户数据写成 zip 到 [out]（调用方负责打开与关闭 [out]）。
     * 同步执行，调用方放到后台线程。
     *
     * @param onProgress 已写入文件数 / 文件总数；每个文件回调一次，UI 侧自行节流
     */
    fun export(
        ctx: Context,
        out: OutputStream,
        onProgress: (done: Int, total: Int) -> Unit = { _, _ -> },
    ): Summary {
        return try {
            exportTo(
                layout(ctx), out, appVersion(ctx), engineVersion(ctx),
                readPreferences = { ctx.getSharedPreferences(it, Context.MODE_PRIVATE).all },
                onProgress = onProgress,
                trace = { log(ctx, it) },
            )
        } catch (e: Throwable) {
            log(ctx, "FAILED: ${e.javaClass.simpleName}: ${e.message}")
            throw e
        }
    }

    internal fun exportTo(
        layout: BackupLayout,
        out: OutputStream,
        appVersion: String,
        engineVersion: String,
        readPreferences: (String) -> Map<String, *> = { emptyMap<String, Any>() },
        onProgress: (Int, Int) -> Unit = { _, _ -> },
        trace: (String) -> Unit = {},
    ): Summary {
        // 1) 先列清单：总数驱动进度，计数写进 manifest。目录项以 "/" 结尾（保留空目录）。
        data class Entry(val name: String, val file: File)
        val entries = mutableListOf<Entry>()
        val counts = mutableMapOf<String, Int>()
        var skippedLinks = 0
        for ((prefix, root) in layout.exportRoots) {
            val dir = prefix.substringBefore('/')
            // walkNoFollow 对列不出内容的目录是静默跳过的；导出不能接受「看似成功、其实缺数据」，
            // 所以悬空软链 / 读不了的目录在这里显式报错。
            if (EngineConfig.isSymbolicLink(root) && !root.exists()) {
                throw ExportException("$dir/ points to a missing location")
            }
            if (root.exists() && root.list() == null) throw ExportException("cannot list $dir/")
            var n = 0
            val complete = EngineConfig.walkNoFollow(
                root,
                skipDir = { it.name == "node_modules" },
            ) { f, link ->
                val rel = "$prefix/" + f.relativeTo(root).invariantSeparatorsPath
                when {
                    link -> skippedLinks++
                    f.isDirectory -> {
                        if (f.list() == null) throw ExportException("cannot list $rel/")
                        entries += Entry("$rel/", f)
                    }
                    f.isFile -> { entries += Entry(rel, f); n++ }
                }
            }
            if (!complete) throw ExportException("too many entries under $dir/")
            counts[dir] = n
            trace(
                "scan $dir: $n file(s) (path=${root.absolutePath}, " +
                    "symlink=${EngineConfig.isSymbolicLink(root)})",
            )
        }
        val registry = layout.registry.takeIf { it.isFile }
        if (registry != null) {
            entries += Entry(REGISTRY, registry)
        } else {
            trace("warning: $REGISTRY not found; exporting without the workspace registry")
        }
        val preferences = BackupPreferences.encode(readPreferences)
        val preferenceCount = preferences.keys().asSequence().sumOf {
            preferences.getJSONObject(it).length()
        }
        val total = entries.count { !it.name.endsWith("/") } + if (preferenceCount > 0) 1 else 0

        val manifest = JSONObject()
            .put("schemaVersion", SCHEMA_VERSION)
            .put("appVersion", appVersion)
            .put("engineVersion", engineVersion)
            .put("exportedAt", java.time.Instant.now().toString())
            .put(
                "counts",
                JSONObject()
                    .put("sessions", counts["sessions"] ?: 0)
                    .put("workspaces", counts["workspaces"] ?: 0)
                    .put("workspaceRegistry", if (registry != null) 1 else 0)
                    .put("appPreferences", preferenceCount),
            )
            .put("skippedSymlinks", skippedLinks)
            .put(
                "excluded",
                JSONArray(listOf("profiles/", "engine/extensions/", "node_modules/", "symlinks")),
            )

        // 2) 写包。会话文件本身已是 zstd 压缩，用最快档位即可。
        var done = 0
        var bytes = 0L
        val zip = ZipOutputStream(out.buffered())
        zip.setLevel(Deflater.BEST_SPEED)
        zip.putNextEntry(ZipEntry("manifest.json"))
        zip.write(manifest.toString(2).toByteArray(Charsets.UTF_8))
        zip.closeEntry()
        onProgress(0, total)
        if (preferenceCount > 0) {
            val preferenceBytes = preferences.toString().toByteArray(Charsets.UTF_8)
            zip.putNextEntry(ZipEntry(BackupPreferences.ENTRY))
            zip.write(preferenceBytes)
            zip.closeEntry()
            bytes += preferenceBytes.size
            onProgress(++done, total)
        }
        val buffer = ByteArray(64 * 1024)
        for ((name, f) in entries) {
            zip.putNextEntry(ZipEntry(name).apply { time = f.lastModified() })
            if (!name.endsWith("/")) {
                try {
                    if (f.canonicalFile != f || EngineConfig.isSymbolicLink(f)) {
                        throw ExportException("source changed: $name")
                    }
                    f.inputStream().use { input ->
                        // 引擎可能在扫描后原子替换注册表。以已打开的文件为准，
                        // 只取一次长度，防止追着位于工作区中的输出 ZIP 无限读取。
                        var left = input.channel.size()
                        while (left > 0) {
                            val n = input.read(buffer, 0, minOf(left, buffer.size.toLong()).toInt())
                            if (n < 0) throw ExportException("source truncated: $name")
                            zip.write(buffer, 0, n)
                            left -= n
                            bytes += n
                        }
                    }
                } catch (e: IOException) {
                    throw ExportException("cannot read $name: ${e.message}")
                }
                onProgress(++done, total)
            }
            zip.closeEntry()
        }
        zip.finish()
        zip.flush()

        val summary = Summary(
            sessionFiles = counts["sessions"] ?: 0,
            workspaceFiles = counts["workspaces"] ?: 0,
            hasRegistry = registry != null,
            preferenceCount = preferenceCount,
            skippedLinks = skippedLinks,
            bytes = bytes,
        )
        trace("done: $summary")
        return summary
    }

    private fun appVersion(ctx: Context): String = runCatching {
        ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName
    }.getOrNull() ?: "?"

    /** 上游 dsh 包版本（如 0.2.1-rc.2）；运行时未安装时为 "?"。 */
    private fun engineVersion(ctx: Context): String = runCatching {
        val pkg = File(EngineConfig.engineRoot(ctx), "lib/node_modules/@deepseek-ai/dsh/package.json")
        JSONObject(pkg.readText()).getString("version")
    }.getOrNull() ?: "?"

    private fun log(ctx: Context, msg: String) {
        Log.i(TAG, msg)
        EngineLog.append(File(EngineConfig.engineRoot(ctx), "engine.log"), "[export] $msg\n")
    }

    // ══════════════════════════════════════════════════════════════════════
    // 导入（v1.4.29，issue #31 第二步）
    // ══════════════════════════════════════════════════════════════════════

    /** 导入结果：写入了多少文件、跳过了多少同名文件、忽略了哪些条目 */
    data class ImportSummary(
        val sessionFiles: Int,
        val workspaceFiles: Int,
        val hasRegistry: Boolean,
        val overwritten: Int,
        val skipped: List<String>,
        val registryChanged: Boolean,
        val preferenceCount: Int,
    )

    class ImportException(message: String) : IOException(message)

    /**
     * 从 zip 恢复用户数据（**合并式**，不是覆盖式）。
     *
     * ## 为什么是合并而不是替换
     *
     * 用户要的是「换手机后把旧数据带过来」。如果整目录替换，备份之后新产生的
     * 会话就没了 —— 那比不恢复更糟。所以：
     *  · 目标已有同名文件 → **跳过**（保留现有），计数报给 UI；
     *  · 只写入目标不存在的文件。
     *
     * 例外是注册表 `storages/workspace.json`：必须**合并**而不是跳过，否则恢复出来的
     * 会话文件在磁盘上、但列表里看不见（v1.4.6 踩过：用户看到「已恢复 N 个」，
     * 重启后一个都没有）。按 workspaceIds 取并集处理。
     *
     * ## 安全
     *
     *  · **zip-slip 防护**：条目必须落在选定的数据根目录内，禁止跨越子级软链接；绝对路径、`..`、
     *    Windows 盘符一律拒绝；
     *  · **路径白名单**：只接受会话、工作区、注册表和单独解析的应用偏好。
     *    其余（尤其 `profiles/`、`engine/`）即使出现在包里也跳过 —— 备份包里本不该有，
     *    出现了说明是构造的包，不能让它写进敏感位置；
     *  · **先全量校验再写入**：条目数 / 单条目 / 总量都有上限，超限直接失败，
     *    不会先写一半再报错。
     *
     * 同步执行，调用方放后台线程。
     */
    fun import(
        ctx: Context,
        zip: File,
        onProgress: (done: Int, total: Int) -> Unit = { _, _ -> },
    ): ImportSummary {
        try {
            val sum = importFrom(
                layout(ctx), zip,
                restorePreferences = { BackupPreferences.restore(ctx, it) },
                onProgress = onProgress,
            )
            log(ctx, "import done: sessions=${sum.sessionFiles} workspaces=${sum.workspaceFiles} " +
                "preferences=${sum.preferenceCount} overwritten=${sum.overwritten} skipped=${sum.skipped.size} registryChanged=${sum.registryChanged}")
            return sum
        } catch (e: Exception) {
            log(ctx, "import FAILED: ${e.javaClass.simpleName}: ${e.message}")
            // 加密 zip：JDK 只会抛 "encrypted ZIP entry not supported"，
            // 换成稳定原因码，UI 侧好映射成本地化文案。
            if (e.message.orEmpty().contains("encrypted", ignoreCase = true)) {
                throw ImportException("encrypted_zip")
            }
            throw e
        }
    }

    internal fun importFrom(
        layout: BackupLayout,
        zip: File,
        restorePreferences: (Map<String, Map<String, Any>>) -> Int = { 0 },
        onProgress: (Int, Int) -> Unit = { _, _ -> },
    ): ImportSummary {
        requireZipContainer(zip)
        var sessionFiles = 0
        var workspaceFiles = 0
        var overwritten = 0
        val skipped = mutableListOf<String>()

        ZipFile(zip).use { zf ->
            if (zf.size() > MAX_ENTRIES) {
                throw ImportException("archive has ${zf.size()} entries (limit $MAX_ENTRIES)")
            }
            val files = zf.entries().asSequence().filterNot { it.isDirectory }.toList()
            val publicDefault = layout.usePublicDefault(files.asSequence().map { it.name.replace('\\', '/') })

            // ① 全量校验路径、大小与登记文件。在第一份用户文件落盘前拒绝无效的登记。
            val plan = mutableListOf<Pair<ZipEntry, File>>()
            var totalUnpacked = 0L
            var registryEntry: ZipEntry? = null
            var preferenceEntry: ZipEntry? = null
            for (e in files) {
                val name = e.name.replace('\\', '/')
                if (e.size < 0 || e.size > MAX_ENTRY_BYTES) {
                    throw ImportException("invalid entry size: $name")
                }
                totalUnpacked += e.size
                if (totalUnpacked > MAX_TOTAL_BYTES) {
                    throw ImportException("archive too large when unpacked (limit ${MAX_TOTAL_BYTES / 1048576}MB)")
                }
                if (name == "manifest.json") continue
                if (name == BackupPreferences.ENTRY) {
                    if (preferenceEntry != null) throw ImportException("duplicate app preferences")
                    preferenceEntry = e
                    continue
                }
                val dest = layout.resolveInside(name, publicDefault)
                when {
                    dest == null -> skipped += name
                    name == REGISTRY -> {
                        if (registryEntry != null) throw ImportException("duplicate $REGISTRY")
                        registryEntry = e
                    }
                    else -> plan += e to dest
                }
            }
            val preferences = preferenceEntry?.let { readPreferences(zf, it) }.orEmpty()
            val incoming = registryEntry?.let { entry ->
                zf.getInputStream(entry).bufferedReader(Charsets.UTF_8).use { it.readText() }
            }
            val original = if (incoming != null) readRegistry(layout) else null
            val merged = incoming?.let { WorkspaceRegistryMerge.merge(original, it) }

            // ② 写入（合并式，不覆盖已存在的本地文件）。落盘前再次检查路径。
            var done = 0
            for ((entry, dest) in plan) {
                onProgress(++done, plan.size)
                val name = entry.name.replace('\\', '/')
                if (layout.resolveInside(name, publicDefault) != dest) {
                    throw ImportException("restore path changed: $name")
                }
                if (dest.exists()) { overwritten++; continue }
                dest.parentFile?.mkdirs()
                zf.getInputStream(entry).use { input ->
                    Files.newOutputStream(dest.toPath(), StandardOpenOption.CREATE_NEW).use { output ->
                        input.copyTo(output, 64 * 1024)
                    }
                }
                if (name.startsWith("sessions/")) sessionFiles++ else workspaceFiles++
            }

            // ③ 引擎仍可能在写本机登记。若已有更新，基于最新内容重新合并。
            val changed = if (incoming != null && merged != null) {
                val latest = readRegistry(layout)
                val result = if (latest == original) merged else WorkspaceRegistryMerge.merge(latest, incoming)
                val text = result.toString()
                val needsWrite = latest == null || JSONObject(latest).toString() != text
                if (needsWrite) writeRegistry(layout.registry, text)
                needsWrite
            } else false
            val preferenceCount = if (preferences.isEmpty()) 0 else restorePreferences(preferences)
            return ImportSummary(
                sessionFiles, workspaceFiles, incoming != null, overwritten, skipped, changed, preferenceCount,
            )
        }
    }

    private fun readPreferences(zip: ZipFile, entry: ZipEntry): Map<String, Map<String, Any>> {
        if (entry.size !in 0L..BackupPreferences.MAX_BYTES.toLong()) {
            throw ImportException("app preferences too large")
        }
        val bytes = ByteArray(entry.size.toInt())
        DataInputStream(zip.getInputStream(entry)).use {
            it.readFully(bytes)
            if (it.read() != -1) throw ImportException("invalid app preferences size")
        }
        return try {
            BackupPreferences.decode(bytes)
        } catch (_: JSONException) {
            throw ImportException("invalid app preferences")
        }
    }

    private fun readRegistry(layout: BackupLayout): String? =
        layout.registry.takeIf { it.exists() }?.readText()

    private fun writeRegistry(target: File, text: String) {
        val dir = requireNotNull(target.parentFile)
        dir.mkdirs()
        val tmp = File.createTempFile(".workspace-", ".tmp", dir)
        try {
            tmp.writeText(text)
            Files.move(tmp.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally {
            tmp.delete()
        }
    }

    /**
     * 备份包必须是 zip 容器。先验 PK 签名：用户很容易选到 .rar / .7z / 图片，
     * 直接丢给 ZipFile 只会抛 "zip END header not found" 这类底层错误。
     */
    private fun requireZipContainer(zip: File) {
        val head = ByteArray(4)
        val n = runCatching { zip.inputStream().use { it.read(head) } }.getOrDefault(0)
        val ok = n == 4 && head[0] == 'P'.code.toByte() && head[1] == 'K'.code.toByte() &&
            ((head[2] == 3.toByte() && head[3] == 4.toByte()) ||
                (head[2] == 5.toByte() && head[3] == 6.toByte()) ||
                (head[2] == 7.toByte() && head[3] == 8.toByte()))
        if (!ok) throw ImportException("not_a_zip")
    }

    private const val MAX_ENTRIES = 200_000
    private const val MAX_ENTRY_BYTES = 256L * 1024 * 1024
    private const val MAX_TOTAL_BYTES = 2L * 1024 * 1024 * 1024
}
