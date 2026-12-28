package app.dsh.mobile.engine

import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import android.util.Log
import app.dsh.mobile.engine.BackupLayout.Companion.REGISTRY
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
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
 *   workspaces/...                 兼容旧包的工作区文件
 *   workspace-projects/...         已登记的私有、共享项目和与旧目录并存的公共默认项目
 *   attachments/v1/...             图片、文件对象和带原始文件名的副本
 *   storages/session_projcache/... 与会话对应的标题和列表元数据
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
    private fun layout(ctx: Context): BackupLayout {
        val storage = Environment.getExternalStorageDirectory()
        return BackupLayout(
            EngineConfig.dshHome(ctx), storage, ctx.getExternalFilesDir(null),
            EngineConfig.workspaces(ctx), BackupWorkspaceGrants.read(ctx, storage),
            publicAvailable = EngineConfig.publicFilesRoot(ctx) != null,
            validateRegistry = EngineConfig::validateWorkspaceRegistryJson,
        )
    }

    data class Summary(
        val sessionFiles: Int,
        val workspaceFiles: Int,
        val hasRegistry: Boolean,
        val preferenceCount: Int,
        val skippedLinks: Int,
        val bytes: Long,
        val attachmentFiles: Int,
        val titleFiles: Int,
    )

    class ExportException(message: String) : IOException(message)

    internal fun workspaceChoices(ctx: Context) = workspaceChoices(layout(ctx))

    internal fun workspaceChoices(layout: BackupLayout): List<WorkspaceChoice> {
        val text = readRegistry(layout, ::ExportException)
        val roots = layout.exportRoots(text, emptySet())
        return WorkspaceSelection(layout, roots, text, null).choices
    }

    /** The system picker creates the document before the scan, possibly in a selected project. */
    internal fun exportDocument(
        ctx: Context, uri: Uri, request: WorkspaceExportRequest?, onProgress: (Int, Int) -> Unit,
    ): Summary {
        // Only use a known provider's local document ID for exclusion. Never open that path.
        val output = when (uri.authority) {
            "com.android.externalstorage.documents" -> runCatching {
                val id = DocumentsContract.getDocumentId(uri)
                if (id.startsWith("primary:")) File(Environment.getExternalStorageDirectory(), id.removePrefix("primary:"))
                else null
            }.getOrNull()
            "com.android.providers.downloads.documents" -> runCatching {
                val id = DocumentsContract.getDocumentId(uri)
                if (id.startsWith("raw:/")) File(id.removePrefix("raw:")) else null
            }.getOrNull()
            else -> null
        }
        val out = ctx.contentResolver.openOutputStream(uri) ?: throw IOException("cannot open $uri")
        return out.use { export(ctx, it, output, request, onProgress) }
    }

    /**
     * 把用户数据写成 zip 到 [out]（调用方负责打开与关闭 [out]）。
     * 同步执行，调用方放到后台线程。
     *
     * @param onProgress 已写入文件数 / 文件总数；每个文件回调一次，UI 侧自行节流
     */
    fun export(
        ctx: Context,
        out: OutputStream,
        outputFile: File?,
        onProgress: (done: Int, total: Int) -> Unit = { _, _ -> },
    ): Summary = export(ctx, out, outputFile, null, onProgress)

    private fun export(
        ctx: Context,
        out: OutputStream,
        outputFile: File?,
        request: WorkspaceExportRequest?,
        onProgress: (done: Int, total: Int) -> Unit,
    ): Summary {
        return try {
            exportTo(
                layout(ctx), out, appVersion(ctx), engineVersion(ctx),
                readPreferences = { ctx.getSharedPreferences(it, Context.MODE_PRIVATE).all },
                onProgress = onProgress,
                outputFile = outputFile,
                request = request,
                node = EngineConfig.nodeBin(ctx), cacheDir = ctx.cacheDir,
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
        outputFile: File? = null,
        request: WorkspaceExportRequest? = null,
        node: File? = null,
        cacheDir: File? = null,
        trace: (String) -> Unit = {},
    ): Summary {
        // 1) 先列清单：总数驱动进度，计数写进 manifest。目录项以 "/" 结尾（保留空目录）。
        data class Entry(val name: String, val file: File)
        val entries = mutableListOf<Entry>()
        val counts = mutableMapOf<String, Int>()
        val destination = outputFile?.canonicalFile
        var skippedLinks = 0
        val registryText = readRegistry(layout, ::ExportException)
        val originalRoots = layout.exportRoots(registryText, request?.selected)
        val selection = request?.let {
            val current = WorkspaceSelection(layout, originalRoots, registryText, it.selected)
            if (current.choices.map { row -> row.id }.toSet() != it.candidates ||
                (it.scoped && it.selected.isEmpty())) {
                throw ExportException("Workspace selection changed before export; retry")
            }
            current
        }
        val snapshot = selection?.takeIf { request?.scoped == true }?.snapshot(registryText)
        val roots = if (snapshot == null) originalRoots else layout.projects.selectedRoots(originalRoots, snapshot.projects)
        val logStamps = mutableMapOf<File, Pair<Long, Long>>()
        // BackupLayout enumerates sessions first. Collect references once, before walking
        // the shared attachment store. An empty selection must never fall back to all.
        val selectedDigests by lazy {
            SelectedAttachments.collect(logStamps.keys.toList(), node, cacheDir)
        }
        for ((prefix, root) in roots) {
            val isProject = prefix.startsWith(WorkspaceBackup.PREFIX)
            val dir = if (isProject) "workspaces" else prefix.substringBefore('/')
            val attachment = dir == "attachments"
            val chats = dir == "sessions"
            val filter = selection.takeIf { dir == "workspaces" }
            if (filter != null && !filter.traverse(root)) continue
            // walkNoFollow 对列不出内容的目录是静默跳过的；导出不能接受「看似成功、其实缺数据」，
            // 所以悬空软链 / 读不了的目录在这里显式报错。
            if (EngineConfig.isSymbolicLink(root) && !root.exists()) {
                throw ExportException("$dir/ points to a missing location")
            }
            if (root.exists() && root.list() == null) throw ExportException("cannot list $dir/")
            if ((isProject || (prefix == "workspaces/${BackupLayout.DEFAULT}" && root.isDirectory)) &&
                filter?.include(root) != false) {
                entries += Entry("$prefix/", root)
            }
            var n = 0
            val complete = walkSelected(filter, snapshot?.sessions?.takeIf { chats },
                root,
                skipDir = {
                    it.name == "node_modules" ||
                        (prefix == "sessions" && it.parentFile == root && it.name.startsWith(ChatWiper.TRASH_PREFIX))
                },
            ) { f, link ->
                val relative = f.relativeTo(root).invariantSeparatorsPath
                val rel = "$prefix/$relative"
                if (chats && snapshot != null && !snapshot.includeSession(relative)) return@walkSelected
                when {
                    link -> skippedLinks++
                    f == destination -> Unit
                    f.isDirectory -> {
                        if (f.list() == null) throw ExportException("cannot list $rel/")
                        if (!attachment) entries += Entry("$rel/", f)
                    }
                    f.isFile -> {
                        if (attachment) {
                            val hash = BackupAttachments.digest(rel) ?: return@walkSelected
                            if (snapshot != null && hash !in selectedDigests) return@walkSelected
                        }
                        if (snapshot != null && chats && f.name.startsWith("session.") &&
                            (f.name.endsWith(".jsonl.zstd") || f.name.endsWith(".jsonl"))) {
                            logStamps[f] = f.length() to f.lastModified()
                        }
                        entries += Entry(rel, f)
                        n++
                    }
                }
                if (entries.size % 1024 == 0) BackupLimits.checkIndex(entries.size)
            }
            if (!complete) throw ExportException("too many entries under $dir/")
            counts[dir] = (counts[dir] ?: 0) + n
            trace(
                "scan $dir: $n file(s) (path=${root.absolutePath}, " +
                    "symlink=${EngineConfig.isSymbolicLink(root)})",
            )
        }
        if (registryText == null) trace("warning: $REGISTRY not found; exporting without the workspace registry")
        val titles = SessionListCache.export(layout.home, entries.asSequence().map { it.name to it.file })
        val preferences = BackupPreferences.encode(readPreferences)
        val preferenceCount = preferences.keys().asSequence().sumOf {
            preferences.getJSONObject(it).length()
        }
        val extra = titles.size + (if (preferenceCount > 0) 1 else 0) + (if (registryText != null) 1 else 0)
        val total = entries.count { !it.name.endsWith("/") } + extra
        BackupLimits.checkIndex(entries.size + extra + 1)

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
                    .put("attachments", counts["attachments"] ?: 0)
                    .put("sessionTitles", titles.size)
                    .put("workspaceRegistry", if (registryText != null) 1 else 0)
                    .put("appPreferences", preferenceCount),
            )
            .put("skippedSymlinks", skippedLinks)
            .put("workspaceFilesFiltered", request?.partial == true)
            .put("sessionsFiltered", snapshot != null)
            .put(
                "excluded",
                JSONArray(listOf("profiles/", "engine/extensions/", "node_modules/", "symlinks")),
            )

        // 2) 写包。会话文件本身已是 zstd 压缩，用最快档位即可。
        var done = 0
        var bytes = 0L
        // Check actual compressed bytes for local destinations. Remote document
        // providers enforce their own quotas and may not expose a local path.
        val directory = destination?.parentFile?.takeIf { it.isDirectory && it.canRead() }
        val available: (() -> Long)? = directory?.let { dir -> { dir.usableSpace } }
        val zip = ZipOutputStream(BackupLimits.ArchiveOutput(out, available).buffered(128 * 1024))
        zip.setLevel(Deflater.BEST_SPEED)
        val manifestBytes = manifest.toString(2).toByteArray(Charsets.UTF_8)
        zip.putNextEntry(ZipEntry("manifest.json"))
        zip.write(manifestBytes)
        zip.closeEntry()
        onProgress(0, total)
        fun reserve(size: Long) {
            bytes = BackupLimits.add(bytes, size)
        }
        fun writeJson(name: String, content: ByteArray) {
            reserve(content.size.toLong())
            zip.putNextEntry(ZipEntry(name))
            zip.write(content)
            zip.closeEntry()
            onProgress(++done, total)
        }
        if (preferenceCount > 0) writeJson(BackupPreferences.ENTRY, preferences.toString().toByteArray())
        for ((name, content) in titles) writeJson(name, content)
        val buffer = ByteArray(64 * 1024)
        for ((name, f) in entries) {
            zip.putNextEntry(ZipEntry(name).apply { time = f.lastModified() })
            if (!name.endsWith("/")) {
                try {
                    if (f.canonicalFile != f || EngineConfig.isSymbolicLink(f)) {
                        throw ExportException("source changed: $name")
                    }
                    f.inputStream().use { input ->
                        // 防止追着位于工作区中的输出 ZIP 无限读取。
                        var left = input.channel.size()
                        logStamps[f]?.let { stamp ->
                            if (stamp.first != left || stamp.second != f.lastModified()) {
                                throw ExportException("Session changed during export; retry")
                            }
                        }
                        reserve(left)
                        val digest = BackupAttachments.digest(name)
                        if (digest != null) {
                            BackupAttachments.verify(input, left, digest, buffer, zip)
                            return@use
                        }
                        while (left > 0) {
                            val n = input.read(buffer, 0, minOf(left, buffer.size.toLong()).toInt())
                            if (n < 0) throw ExportException("source truncated: $name")
                            zip.write(buffer, 0, n)
                            left -= n
                        }
                    }
                } catch (e: BackupSizeException) {
                    throw e
                } catch (e: IOException) {
                    throw ExportException("cannot read $name: ${e.message}")
                }
                onProgress(++done, total)
            }
            zip.closeEntry()
        }
        // 登记表由引擎原子替换。允许会话列表变化，但不能让新项目只进登记表、不进备份。
        val latest = readRegistry(layout, ::ExportException)
        if ((latest == null) != (registryText == null) || (latest != registryText &&
            (request?.partial == true || layout.exportRoots(latest, request?.selected) != originalRoots))) {
            throw ExportException("workspace selection changed during export; retry")
        }
        val archivedRegistry = if (snapshot != null) snapshot.registry else latest
        if (archivedRegistry != null) writeJson(REGISTRY, archivedRegistry.toByteArray())
        zip.finish()
        zip.flush()

        val summary = Summary(
            sessionFiles = counts["sessions"] ?: 0,
            workspaceFiles = counts["workspaces"] ?: 0,
            hasRegistry = registryText != null,
            attachmentFiles = counts["attachments"] ?: 0,
            titleFiles = titles.size,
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
        val attachmentFiles: Int,
        val titleFiles: Int,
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
     *  · **路径白名单**：仅恢复会话、列表摘要、附件、工作区、注册表和单独解析的应用偏好。
     *    其余（尤其 `profiles/`、`engine/`）即使出现在包里也跳过 —— 备份包里本不该有，
     *    出现了说明是构造的包，不能让它写进敏感位置；
     *  · **先全量校验再写入**：写文件前检查索引内存、大小溢出和可用空间。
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
                rebuild = { SessionListRebuild.run(ctx, it) },
                node = EngineConfig.nodeBin(ctx), cacheDir = ctx.cacheDir,
                onProgress = onProgress,
            )
            log(ctx, "import done: sessions=${sum.sessionFiles} workspaces=${sum.workspaceFiles} " +
                "attachments=${sum.attachmentFiles} titles=${sum.titleFiles} preferences=${sum.preferenceCount} overwritten=${sum.overwritten} skipped=${sum.skipped.size} registryChanged=${sum.registryChanged}")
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
        rebuild: ((List<File>) -> Int)? = null,
        node: File? = null,
        cacheDir: File? = null,
        onProgress: (Int, Int) -> Unit = { _, _ -> },
    ): ImportSummary {
        requireZipContainer(zip)
        var sessionFiles = 0
        var workspaceFiles = 0
        var attachmentFiles = 0
        var overwritten = 0
        val skipped = mutableListOf<String>()

        ZipFile(zip).use { zf ->
            BackupLimits.checkIndex(zf.size())
            val entries = zf.entries().asSequence().onEachIndexed { index, _ ->
                if (index % 1024 == 0) BackupLimits.checkIndex(zf.size())
            }.toList()
            val publicDefault = entries.none { it.name.startsWith(WorkspaceBackup.PUBLIC) } &&
                layout.usePublicDefault(entries.asSequence().filterNot { it.isDirectory }.map { it.name })

            // ① 全量校验路径、大小与登记文件。在第一份用户文件落盘前拒绝无效的登记。
            var totalUnpacked = 0L
            val seen = hashSetOf<String>()
            for (e in entries) {
                if (e.size < 0 || !seen.add(e.name)) {
                    throw ImportException("invalid size or duplicate entry: ${e.name}")
                }
                totalUnpacked = BackupLimits.add(totalUnpacked, e.size)
            }
            val preferences = zf.getEntry(BackupPreferences.ENTRY)?.let { readPreferences(zf, it) }.orEmpty()
            val incoming = zf.getEntry(REGISTRY)?.let { entry ->
                zf.getInputStream(entry).use { layout.readRegistry(it, entry.size, ::ImportException) }
            }
            val original = if (incoming != null) readRegistry(layout, ::ImportException) else null
            fun projects(local: String?) =
                layout.projects.restore(local, incoming, entries.asSequence().map { it.name }, publicDefault)
            val mapped = projects(original)
            fun checkedProjects(latest: String?): WorkspaceBackup.Restore {
                if (latest == original) return mapped
                val updated = projects(latest)
                if (!mapped.sameDestinations(updated)) {
                    throw ImportException("workspace location changed during restore; retry")
                }
                return updated
            }
            fun merge(mapping: WorkspaceBackup.Restore) = mapping.registry?.let {
                val text = WorkspaceRegistryMerge.merge(mapping.local, it).toString()
                if (text.toByteArray().size > MAX_REGISTRY_BYTES) throw ImportException("merged workspace registry too large")
                text
            }
            val merged = merge(mapped)
            val sessions = BackupSessionPaths(mapped.sessionMoves).apply { index(seen) }
            val moves = mutableMapOf<String, SessionHeaderMove.Move>()
            fun resolve(name: String): File? = when {
                name.startsWith(WorkspaceBackup.PREFIX) -> mapped.resolve(name)
                publicDefault && name == "workspaces/${BackupLayout.DEFAULT}/" -> layout.resolveInside(name, true)
                else -> layout.resolveInside(sessions.destination(name).removeSuffix("/"), publicDefault)
            }
            val plan = mutableListOf<Pair<ZipEntry, File>>()
            val buffer = ByteArray(64 * 1024)
            for (e in entries) {
                val name = e.name
                if (name == "manifest.json" || name == REGISTRY || name == BackupPreferences.ENTRY ||
                    SessionListCache.isEntry(name)) continue
                // 只为工作区保留空目录，避免空 sessions、附件和元数据目录扩大写入范围。
                if (e.isDirectory && !name.startsWith(WorkspaceBackup.PREFIX) &&
                    !(name.startsWith("workspaces/") && (!publicDefault || name.startsWith("workspaces/${BackupLayout.DEFAULT}/")))) continue
                val dest = resolve(name)
                when {
                    dest == null -> skipped += name
                    else -> {
                        BackupSessionFormat.checkEntry(zf, e, name)
                        val digest = BackupAttachments.digest(name)
                        if (digest != null) zf.getInputStream(e).use { BackupAttachments.verify(it, e.size, digest, buffer) }
                        sessions.move(name)?.let { move ->
                            val prior = layout.resolveInside(name, false)
                            if (prior != dest && prior?.exists() == true) {
                                throw ImportException("session already exists in its original workspace: ${move.id}")
                            }
                            if (!dest.exists()) moves[name] = move
                        }
                        plan += e to dest
                    }
                }
            }

            // The cached ZIP is already on disk. Only charge missing files, including
            // filesystem block rounding. Existing files will not be overwritten.
            if (cacheDir != null) {
                var missing = 0L
                for ((entry, dest) in plan) {
                    if (entry.isDirectory || dest.exists()) continue
                    val rounded = BackupLimits.add(entry.size, 4095) / 4096 * 4096
                    missing = BackupLimits.add(missing, rounded)
                }
                BackupLimits.checkSpace(missing, cacheDir.usableSpace)
            }
            val patches = SessionHeaderMove.prepare(zf, moves, node, cacheDir)
            // ② 写入（合并式，不覆盖已存在的本地文件）。落盘前再次检查路径。
            val logs = mutableMapOf<String, File>()
            val newlyRestored = mutableSetOf<String>()
            var done = 0
            val total = plan.count { !it.first.isDirectory }
            for ((entry, dest) in plan) {
                if (!entry.isDirectory) {
                    onProgress(++done, total)
                    // Preparing compressed session headers can take time. Recheck before writing data.
                    if (done == 1 && incoming != null) checkedProjects(readRegistry(layout, ::ImportException))
                }
                val name = entry.name
                if (resolve(name) != dest) throw ImportException("restore path changed: $name")
                if (entry.isDirectory) {
                    if (!dest.isDirectory && !dest.mkdirs()) throw ImportException("cannot restore directory: $name")
                    continue
                }
                val session = name.startsWith("sessions/")
                if (session) logs[name] = dest
                if (dest.exists()) { overwritten++; continue }
                dest.parentFile?.mkdirs()
                zf.getInputStream(entry).use { input ->
                    writeNewFile(dest) { output ->
                        var remaining = entry.size
                        patches[name]?.let { patch ->
                            DataInputStream(input).readFully(buffer, 0, patch.skip)
                            output.write(patch.bytes)
                            remaining -= patch.skip
                        }
                        while (remaining > 0) {
                            val n = input.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
                            if (n < 0) throw ImportException("source truncated: $name")
                            output.write(buffer, 0, n)
                            remaining -= n
                        }
                        if (input.read() != -1) throw ImportException("invalid entry size: $name")
                    }
                }
                when {
                    session -> { sessionFiles++; newlyRestored += name }
                    name.startsWith(BackupAttachments.PREFIX) -> {
                        // The engine treats content-addressed objects and aliases as immutable.
                        Files.setPosixFilePermissions(dest.toPath(), setOf(java.nio.file.attribute.PosixFilePermission.OWNER_READ))
                        attachmentFiles++
                    }
                    else -> workspaceFiles++
                }
            }

            // ③ 引擎仍可能在写本机登记。若已有更新，基于最新内容重新合并。
            val changed = if (merged != null) {
                val latest = readRegistry(layout, ::ImportException)
                val text = if (latest == original) merged else requireNotNull(merge(checkedProjects(latest)))
                val needsWrite = latest == null || JSONObject(latest).toString() != text
                if (needsWrite) writeRegistry(layout.registry, text)
                needsWrite
            } else false
            val titleFiles = SessionListCache.restore(layout.home, zf, logs, newlyRestored, mapped.sessionMoves, rebuild)
            val preferenceCount = if (preferences.isEmpty()) 0 else restorePreferences(preferences)
            return ImportSummary(
                sessionFiles, workspaceFiles, incoming != null, overwritten, skipped, changed, preferenceCount,
                attachmentFiles, titleFiles,
            )
        }
    }

    // A failed close may be the first indication of a full disk. Keep CREATE_NEW
    // outside the cleanup block: losing a create race must never delete the winner.
    internal fun writeNewFile(
        dest: File,
        create: (File) -> OutputStream = { Files.newOutputStream(it.toPath(), StandardOpenOption.CREATE_NEW) },
        write: (OutputStream) -> Unit,
    ) {
        val stream = create(dest)
        try {
            stream.use(write)
        } catch (error: IOException) {
            try {
                Files.deleteIfExists(dest.toPath())
            } catch (cleanup: IOException) {
                error.addSuppressed(cleanup)
            }
            throw error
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

    private fun readRegistry(layout: BackupLayout, failure: (String) -> IOException): String? =
        layout.registry.takeIf { it.exists() }?.inputStream()?.use { layout.readRegistry(it, it.channel.size(), failure) }

    // ZIP 声明的大小和本地文件快照都必须与实际读取的字节数一致。
    private fun BackupLayout.readRegistry(input: InputStream, size: Long, failure: (String) -> IOException): String {
        if (size !in 0L..MAX_REGISTRY_BYTES) throw failure("workspace registry too large")
        val bytes = ByteArray(size.toInt())
        DataInputStream(input).readFully(bytes)
        if (input.read() != -1) throw failure("invalid workspace registry size")
        // Android JSONObject silently replaces duplicate keys, including whole session lists.
        return try {
            bytes.decodeToString(throwOnInvalidSequence = true).also(validateRegistry)
        } catch (_: Exception) {
            throw failure("invalid workspace registry JSON")
        }
    }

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

    private const val MAX_REGISTRY_BYTES = 16L * 1024 * 1024
}
