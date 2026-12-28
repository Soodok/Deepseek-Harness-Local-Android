package app.dsh.mobile.engine

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.BasicFileAttributes
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 对话删除（v1.6.17，用户需求：「在维护与高级里加一个删除对话内容的新功能，
 * 允许在里面直接让用户删对话，或者一键清空所有对话记录」）。
 *
 * ## 硬约束：不许影响启动速度
 *
 * 用户明确要求「不要启动时读取，一定不要让任何事情影响启动速度」。
 * 因此本类是**纯懒加载**：
 *
 * · 没有任何 `init` 块、没有 `object` 初始化时的工作、没有后台线程自启；
 * · [list] 只在用户点「选择对话」时调一次，且必须在后台线程；
 * · 启动路径（`EngineSupervisor` / `MainActivity` / `DshApp`）**完全不引用本类**。
 *
 * 这一点由探针 `_test_chat_wiper.py` 反向锁定：把本类加进任何启动路径即变红。
 *
 * ## 为什么必须「先停引擎，再删」
 *
 * 引擎把 `storages/workspace.json` 当**独占文件**：启动时读一次进内存，之后每次
 * 变更整份写回，既不监视文件也不比对时间戳。所以运行期删掉会话文件后，引擎
 * 内存里仍持有那些 sessionId，下一次任何变更都会把整份注册表写回去 —— 于是
 * 列表里出现一堆打不开的幽灵条目。`ChatRecovery` 踩过同一个坑（见其注释里
 * 「13:04 写进 7 个工作区，13:07 被回落成 1 个」）。
 *
 * 所以流程固定为：**停引擎 → 删文件 + 清注册表 → 重启引擎**。调用方负责
 * 调用 `EngineSupervisor.stopForMaintenance()` 与 `allowStartAfterMaintenance()`。
 *
 * ## 安全边界
 *
 * 1. **删除前必备份**：`workspace.json` 拷一份带时间戳的副本到生效的登记目录，
 *    并把被删的会话文件**移动**（不是 unlink）到 `.trash-sessions/<时间戳>-<模式>-<随机标识>/`
 *    下，保留 [TRASH_KEEP_DAYS] 天。删错了还能捞回来。
 * 2. **只删会话本体，不碰工作区**：工作区条目（用户手建的目录）保留，只把
 *    `sessionIds` 里对应项摘掉。清空全部时同理 —— 工作区壳还在，只是没有对话。
 * 3. **归档表也要清**：`global.archivedSessionIds` 里残留的 id 一并摘掉，
 *    否则「已归档」列表里会留下点进去空白的条目。
 * 4. **原子写回**：临时文件 + rename，避免半截 JSON 让引擎彻底读不了注册表。
 */
object ChatWiper {

    private const val TAG = "ChatWiper"
    private const val SESSIONS = "sessions"
    private const val SESSION_FILE = "session.v4.jsonl.zstd"

    /** 回收站保留天数；超过则由 [purgeTrash] 清掉。 */
    const val TRASH_KEEP_DAYS = 7

    /** 回收站目录名前缀。**列表遍历必须排除它**，否则删掉的对话会重新出现。 */
    internal const val TRASH_PREFIX = ".trash-"

    /**
     * 列表里的一个会话。
     *
     * 只带 UI 需要的字段 —— 标题来自投影缓存（明文 JSON），**不解压会话本体**，
     * 否则几百个会话要起几百个 node 进程，点一下按钮等几十秒。
     */
    data class Item(
        val sessionId: String,
        /** 会话文件或目录（删除时用；可能为 null 表示只有注册表条目、文件已丢） */
        val file: File?,
        val title: String,
        val cwd: String,
        val updatedAt: Long,
        val bytes: Long,
        val archived: Boolean,
    )

    /** 扫描结果。 */
    data class Snapshot(
        val items: List<Item>,
        val totalBytes: Long,
        /** 注册表里登记了、但磁盘上找不到文件的「幽灵」会话数 */
        val ghosts: Int,
    )

    /**
     * 枚举全部会话（含已归档）。
     *
     * **必须在后台线程调用**（会遍历目录 + 读投影缓存）。
     */
    fun list(ctx: Context): Snapshot = list(EngineConfig.dshHome(ctx), EngineConfig::validateWorkspaceRegistryJson)

    internal fun list(home: File, validate: (String) -> Unit = {}): Snapshot {
        val registry = ChatStorage.registry(home)
        val root = readRegistry(registry, validate)?.json
        val registered = registeredIds(root)
        val archived = archivedIds(root)
        val cache = File(registry.parentFile, "session_projcache/sessions")
        val out = ArrayList<Item>()
        val files = scan(home)
        val ghosts = registered - files.keys
        for (id in files.keys + ghosts) {
            val log = files[id]?.firstOrNull()?.log
            val meta = metaOf(cache, id)
            out += Item(
                sessionId = id,
                file = log,
                title = meta.first,
                cwd = meta.second,
                updatedAt = log?.lastModified() ?: 0L,
                bytes = log?.length() ?: 0L,
                archived = id in archived,
            )
        }

        val sorted = out.sortedByDescending { it.updatedAt }
        Log.i(TAG, "list: items=${sorted.size} ghosts=${ghosts.size}")
        return Snapshot(sorted, sorted.sumOf { it.bytes }, ghosts.size)
    }

    /**
     * 删除指定会话。
     *
     * @param ids 要删的 sessionId
     * @return 实际删除条数
     */
    fun delete(ctx: Context, ids: Collection<String>): Int {
        if (ids.isEmpty()) return 0
        return run(ctx, ids.toSet(), "delete")
    }

    /**
     * 清空全部会话（保留工作区壳与本类不认识的其它文件）。
     *
     * @return 实际清掉的会话数
     */
    fun clearAll(ctx: Context): Int {
        val all = list(ctx).items.map { it.sessionId }.toSet()
        return clearAllIds(ctx, all)
    }

    /**
     * 清空指定 id 集合（调用方已扫过列表，避免二次 IO）。
     *
     * 与 [delete] 的区别只在回收站目录名与日志标记（`-clear-all`），
     * 便于事后从磁盘上区分「用户一个个勾着删」和「一键全清」。
     */
    fun clearAllIds(ctx: Context, ids: Collection<String>): Int {
        if (ids.isEmpty()) return 0
        return run(ctx, ids.toSet(), "clear-all")
    }

    /**
     * 清掉超过 [TRASH_KEEP_DAYS] 天的回收站目录。
     *
     * @return 清掉的目录数
     */
    fun purgeTrash(ctx: Context): Int {
        val home = EngineConfig.dshHome(ctx)
        // 先自愈：把旧版建在 sessions/ 里的回收站迁出去，否则引擎仍会判会话日志损坏。
        SessionTrash.migrateLegacy(home)
        return SessionTrash.purge(home, TRASH_KEEP_DAYS)
    }

    // ── 内部 ────────────────────────────────────────────────────────────────

    private data class Entry(val source: File, val log: File)

    // Only the top-level sessions link may point at shared storage. A failed
    // directory listing is not evidence that all registered chats are missing.
    private fun scan(home: File): Map<String, List<Entry>> {
        val sessions = File(home, SESSIONS)
        if (Files.notExists(sessions.toPath(), NOFOLLOW_LINKS)) return emptyMap()
        val result = linkedMapOf<String, MutableList<Entry>>()
        fun add(id: String, source: File, log: File) {
            result.getOrPut(id) { mutableListOf() }.add(Entry(source, log))
        }
        fun list(dir: File) = dir.listFiles() ?: throw IOException("Cannot list session directory")
        // File.isDirectory() also returns false on access errors. An unknown entry
        // must not turn a registered log into a ghost when the volume goes offline.
        fun attributes(file: File) = Files.readAttributes(file.toPath(), BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        fun inspect(child: File) {
            val attr = attributes(child)
            if (attr.isSymbolicLink) throw IOException("Unexpected session link")
            if (attr.isRegularFile && (child.name.endsWith(".jsonl") || child.name.endsWith(".jsonl.zstd"))) {
                add(child.name.removeSuffix(".zstd").removeSuffix(".jsonl"), child, child)
            } else if (attr.isDirectory) {
                val current = File(child, SESSION_FILE)
                val log = if (Files.notExists(current.toPath(), NOFOLLOW_LINKS)) {
                    // A legacy generation is still on disk, never a registry-only entry.
                    list(child).firstOrNull { ChatStorage.isGeneration(it.name) } ?: return
                } else current
                if (!Files.isRegularFile(log.toPath(), NOFOLLOW_LINKS)) throw IOException("Invalid session log")
                val id = ChatStorage.sessionId(child.name) ?: throw IOException("Invalid session directory")
                add(id, child, log)
            }
        }
        list(sessions).forEach { top ->
            if (top.name.startsWith(TRASH_PREFIX)) return@forEach
            val attr = attributes(top)
            if (attr.isSymbolicLink) throw IOException("Unexpected project link")
            if (attr.isDirectory) list(top).forEach { inspect(it) } else inspect(top)
        }
        return result
    }

    private fun run(ctx: Context, ids: Set<String>, mode: String): Int =
        wipe(EngineConfig.dshHome(ctx), ids, mode, validate = EngineConfig::validateWorkspaceRegistryJson)

    /** Caller stops the engine before taking this fresh, complete snapshot. */
    internal fun wipe(
        home: File,
        ids: Set<String>,
        mode: String,
        validate: (String) -> Unit = {},
        write: (File, JSONObject) -> Unit = ::writeAtomically,
        move: (File, File) -> Boolean = SessionTrash::move,
    ): Int {
        val registryFile = ChatStorage.registry(home)
        val registry = readRegistry(registryFile, validate)
        val root = registry?.json
        val files = scan(home)
        val registered = registeredIds(root)
        val selected = ids.intersect(registered)
        if (selected.isNotEmpty() && registry != null) backupRegistry(registryFile, registry.bytes)
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val trash = SessionTrash.newDir(home, stamp, mode)
        // A selected registry-only entry has no file to move. Duplicate logs
        // for a single id are ambiguous and must remain untouched.
        val removed = (selected - files.keys).toMutableSet()
        val transfers = mutableListOf<Pair<File, File>>()
        for (id in ids) {
            val entry = files[id]?.singleOrNull() ?: continue
            val source = entry.source
            val dest = File(trash, source.name)
            val moved = runCatching {
                (trash.mkdirs() || Files.isDirectory(trash.toPath(), NOFOLLOW_LINKS)) &&
                    move(source, dest) && Files.notExists(source.toPath(), NOFOLLOW_LINKS) &&
                    Files.exists(dest.toPath(), NOFOLLOW_LINKS)
            }.getOrElse {
                Log.w(TAG, "move to trash failed: ${it.message}")
                false
            }
            if (moved) {
                transfers.add(source to dest)
                removed += id
            }
        }

        try {
            if (removed.isNotEmpty()) {
                val unchanged = if (registry == null) Files.notExists(registryFile.toPath(), NOFOLLOW_LINKS)
                else Files.isRegularFile(registryFile.toPath(), NOFOLLOW_LINKS) &&
                    registry.bytes.contentEquals(registryFile.readBytes())
                if (!unchanged || ChatStorage.registry(home) != registryFile) {
                    throw IOException("Workspace registry changed while deleting chats")
                }
                if (registry != null && pruneRegistry(registry.json, removed) > 0) write(registryFile, registry.json)
            }
        } catch (failure: Exception) {
            // Do not leave active references pointing at trash after a failed commit.
            // A concurrent replacement must never be overwritten during rollback.
            for ((source, dest) in transfers.asReversed()) {
                runCatching {
                    if (!SessionTrash.move(dest, source)) throw IOException("Cannot restore session from trash")
                }.onFailure { failure.addSuppressed(it) }
            }
            throw failure
        }
        Log.i(TAG, "$mode: requested=${ids.size} removed=${removed.size} trash=${trash.name}")
        return removed.size
    }

    /** 从注册表里摘掉给定会话 id，返回摘掉的条目数。 */
    private fun pruneRegistry(root: JSONObject, ids: Set<String>): Int {
        var removed = 0
        val tables = root.optJSONObject("tables")?.optJSONObject("workspaces")
        if (tables != null) {
            for (wid in tables.keys().asSequence().toList()) {
                val ws = tables.optJSONObject(wid) ?: continue
                val arr = ws.optJSONArray("sessionIds") ?: continue
                val next = JSONArray()
                var changed = false
                for (i in 0 until arr.length()) {
                    val id = arr.optString(i)
                    if (id in ids) {
                        removed++
                        changed = true
                    } else {
                        next.put(id)
                    }
                }
                if (changed) {
                    ws.put("sessionIds", next)
                    ws.put("updatedAt", isoNow())
                }
            }
        }
        // 归档表与固定表也要清，否则「已归档」里留下点进去空白的条目
        for (key in listOf("archivedSessionIds", "pinnedSessionIds")) {
            val g = root.optJSONObject("global") ?: continue
            val arr = g.optJSONArray(key) ?: continue
            val next = JSONArray()
            var changed = false
            for (i in 0 until arr.length()) {
                val id = arr.optString(i)
                if (id in ids) {
                    removed++
                    changed = true
                } else {
                    next.put(id)
                }
            }
            if (changed) g.put(key, next)
        }
        return removed
    }

    private fun backupRegistry(file: File, bytes: ByteArray) {
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val backup = File.createTempFile("workspace.json.before-wipe-$stamp-", ".json", file.parentFile)
        try {
            backup.outputStream().use { output ->
                output.write(bytes)
                output.fd.sync()
            }
        } catch (failure: IOException) {
            backup.delete()
            throw failure
        }
    }

    private fun writeAtomically(file: File, root: JSONObject) {
        val tmp = File.createTempFile(".workspace.json.wipe-tmp-", ".json", file.parentFile)
        try {
            tmp.outputStream().use { out ->
                out.write((root.toString(2) + "\n").encodeToByteArray(throwOnInvalidSequence = true))
                out.fd.sync()
            }
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally {
            tmp.delete()
        }
    }

    private data class Registry(val bytes: ByteArray, val json: JSONObject)

    private fun readRegistry(file: File, validate: (String) -> Unit): Registry? {
        if (Files.notExists(file.toPath(), NOFOLLOW_LINKS)) return null
        if (!Files.isRegularFile(file.toPath(), NOFOLLOW_LINKS)) throw IOException("Invalid workspace registry")
        val bytes = file.readBytes()
        val text = bytes.decodeToString(throwOnInvalidSequence = true)
        validate(text)
        try {
            val root = JSONObject(text)
            if (root.has("unit")) {
                val unit = root.getJSONObject("unit")
                if (unit.opt("name") != "workspace" || (unit.opt("version") as? Number)?.toDouble() != 2.0) {
                    throw IOException("Unsupported workspace registry")
                }
            }
            val global = root.getJSONObject("global")
            if (global.has("pendingMutation")) throw IOException("Workspace registry has a pending change")
            fun checkIds(row: JSONObject, key: String) {
                val ids = row.getJSONArray(key)
                for (i in 0 until ids.length()) {
                    val id = ids.get(i)
                    if (id !is String || id.isBlank()) throw IOException("Invalid workspace session id")
                }
            }
            for (key in listOf("archivedSessionIds", "pinnedSessionIds")) {
                if (global.has(key)) checkIds(global, key)
            }
            val workspaces = root.getJSONObject("tables").getJSONObject("workspaces")
            for (key in workspaces.keys()) checkIds(workspaces.getJSONObject(key), "sessionIds")
            return Registry(bytes, root)
        } catch (_: org.json.JSONException) {
            throw IOException("Invalid workspace registry")
        }
    }

    private fun metaOf(cache: File, id: String): Pair<String, String> {
        if ('/' in id || '\u0000' in id) return id to ""
        val file = File(cache, "$id.json")
        if (!Files.isRegularFile(file.toPath(), NOFOLLOW_LINKS)) return id to ""
        return runCatching {
            val doc = JSONObject(file.readText())
            val record = doc.optJSONObject("record")
            val title = record?.optJSONObject("rows")?.optJSONObject("title")?.opt("val") as? String
                ?: sequenceOf("title", "name", "summary").mapNotNull { doc.opt(it) as? String }
                    .firstOrNull { it.isNotBlank() }
            val cwd = (record?.optJSONObject("identity") ?: doc).optString("cwd")
            (title?.takeIf { it.isNotBlank() } ?: id) to cwd
        }.getOrDefault(id to "")
    }

    private fun registeredIds(root: JSONObject?): Set<String> {
        if (root == null) return emptySet()
        val out = HashSet<String>()
        root.optJSONObject("tables")?.optJSONObject("workspaces")?.let { tables ->
            for (wid in tables.keys().asSequence().toList()) {
                val arr = tables.optJSONObject(wid)?.optJSONArray("sessionIds") ?: continue
                for (i in 0 until arr.length()) {
                    arr.optString(i).takeIf(String::isNotBlank)?.let(out::add)
                }
            }
        }
        for (key in listOf("archivedSessionIds", "pinnedSessionIds")) {
            val arr = root.optJSONObject("global")?.optJSONArray(key) ?: continue
            for (i in 0 until arr.length()) arr.optString(i).takeIf(String::isNotBlank)?.let(out::add)
        }
        return out
    }

    private fun archivedIds(root: JSONObject?): Set<String> {
        val arr = root?.optJSONObject("global")?.optJSONArray("archivedSessionIds")
            ?: return emptySet()
        val out = HashSet<String>()
        for (i in 0 until arr.length()) {
            arr.optString(i).takeIf(String::isNotBlank)?.let(out::add)
        }
        return out
    }

    private fun isoNow(): String =
        SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
            .apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }
            .format(Date())
}
