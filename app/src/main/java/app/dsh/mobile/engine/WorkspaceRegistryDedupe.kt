package app.dsh.mobile.engine

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.file.Files

/** 备份导入和启动修复共用同一个工作区合并规则。调用方在全部修复完成后一次写盘。 */
internal object WorkspaceRegistryDedupe {

    fun heal(
        registry: File,
        validateJson: (String) -> Unit = {},
        mapGuest: (String) -> String?,
    ): Int {
        val file = registry.toPath()
        val noFollow = java.nio.file.LinkOption.NOFOLLOW_LINKS
        if (Files.notExists(file, noFollow)) return 0
        check(Files.isRegularFile(file, noFollow)) { "Workspace registry is not a readable regular file" }
        val original = Files.readAllBytes(file)
        val text = original.decodeToString(throwOnInvalidSequence = true)
        val changed: Int
        val updated = try {
            validateJson(text)
            val input = org.json.JSONTokener(text)
            val root = input.nextValue() as? JSONObject
                ?: error("Invalid workspace registry: expected an object")
            check('\u0000' !in text && input.nextClean() == '\u0000') { "Trailing data in workspace registry" }
            changed = healPaths(root, mapGuest)
            if (changed == 0) return 0
            (root.toString(2) + "\n").encodeToByteArray(throwOnInvalidSequence = true)
        } catch (e: org.json.JSONException) {
            // Android JSONException.message 可能包含整份注册表，不能直接进入修复报告。
            throw IllegalArgumentException("Invalid workspace registry JSON or schema", e)
        }

        val parent = requireNotNull(registry.parentFile)
        fun writeSynced(target: File, bytes: ByteArray) {
            target.outputStream().use { out ->
                out.write(bytes)
                out.fd.sync()
            }
        }
        val backup = File.createTempFile("workspace.json.before-heal-", ".bak", parent)
        try {
            writeSynced(backup, original)
        } catch (e: Exception) {
            backup.delete()
            throw e
        }
        val tmp = File.createTempFile(".workspace.json.", ".tmp", parent)
        try {
            writeSynced(tmp, updated)
            check(Files.isRegularFile(file, noFollow) && original.contentEquals(Files.readAllBytes(file))) {
                "Workspace registry changed during repair"
            }
            Files.move(
                tmp.toPath(), file,
                java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                java.nio.file.StandardCopyOption.REPLACE_EXISTING,
            )
        } finally {
            tmp.delete()
        }
        return changed
    }

    internal fun healPaths(root: JSONObject, mapGuest: (String) -> String?): Int {
        var changed = 0
        val tables = root.getJSONObject("tables").getJSONObject("workspaces")
        for (id in tables.keys()) {
            val ws = tables.getJSONObject(id)
            val path = ws.opt("path")
            check(id.isNotBlank() && path is String && path.isNotBlank() && '\u0000' !in path) {
                "Invalid workspace id or path"
            }
            val bound = if (GuestPaths.isGuest(path)) mapGuest(path) else null
            val mapped = bound?.takeIf { File(it).isDirectory }
                ?: migratedDefault(path, bound, mapGuest)
                ?: continue
            if (mapped == path) continue
            ws.put("path", mapped)
            changed++
        }
        // /ws/X、/dsh/workspaces/X 和宿主路径可能在映射后才相同。
        return changed + apply(root)
    }

    // 只迁移已消失的受管默认项目。不得按末级目录名猜测，也不能跟随项目内部的软链。
    private fun migratedDefault(path: String, bound: String?, mapGuest: (String) -> String?): String? {
        if (GuestPaths.absolute(path) != path.trimEnd('/') || !isManagedDefault(path)) return null
        val old = File(bound ?: path)
        if (!Files.notExists(old.toPath(), java.nio.file.LinkOption.NOFOLLOW_LINKS)) return null
        val active = File(mapGuest("/ws") ?: return null).canonicalFile
        val project = File(active, BackupLayout.DEFAULT)
        return project.takeIf { it.isDirectory && it.canonicalFile == it }?.absolutePath
    }

    private fun isManagedDefault(path: String): Boolean {
        val suffix = "/${BackupLayout.DEFAULT}"
        val dir = path.trimEnd('/')
        if (!dir.endsWith(suffix)) return false
        val root = dir.removeSuffix(suffix)
        return root == "/dsh/workspaces" || root.endsWith("/${BackupLayout.DOWNLOAD}") ||
            root.endsWith("/dsh-home/workspaces") || root.endsWith("/dshdata/workspaces")
    }

    /**
     * 把「同一个 path 被多个 workspace 认领」的表合并掉。
     *
     * 只改内存里的 [root]，不写文件 —— 写与备份由调用方统一做（它已经
     * 有一次原子写，不要写两遍）。返回改动条数（0 = 本来干净）。
     *
     * 先校验全部记录再执行 [WorkspaceDedupe] 的计划。字段类型错误时整次中止，
     * 不能把读不出来的会话当成空数组再删掉原记录。
     */
    fun apply(root: JSONObject): Int {
        val tables = root.getJSONObject("tables").getJSONObject("workspaces")
        fun ids(obj: JSONObject, key: String): List<String> {
            val arr = obj.getJSONArray(key)
            return List(arr.length()) { i ->
                val value = arr.get(i)
                check(value is String && value.isNotBlank()) { "Invalid $key entry at $i" }
                value
            }
        }

        val global = root.getJSONObject("global")
        val order = ids(global, "workspaceIds")
        check(order.all { tables.has(it) }) { "Workspace order references a missing record" }
        val records = ArrayList<WorkspaceDedupe.Record>(tables.length())
        for (id in tables.keys()) {
            val ws = tables.getJSONObject(id)
            fun field(key: String): String {
                if (!ws.has(key)) return ""
                return ws.get(key) as? String ?: error("Invalid workspace $key")
            }
            records += WorkspaceDedupe.Record(
                id = id,
                path = ws.getString("path"),
                title = field("title"),
                sessionIds = ids(ws, "sessionIds"),
                createdAt = field("createdAt"),
                updatedAt = field("updatedAt"),
            )
        }

        val plan = WorkspaceDedupe.plan(order, records)
        if (!plan.changed && plan.order == order) return 0
        val winners = plan.merges.mapTo(mutableSetOf()) { it.winner }
        for (r in plan.keep) {
            if (r.id !in winners) continue
            val ws = tables.getJSONObject(r.id)
            if (r.title.isNotBlank()) ws.put("title", r.title)
            ws.put("sessionIds", JSONArray(r.sessionIds))
            if (r.createdAt.isNotBlank()) ws.put("createdAt", r.createdAt)
            if (r.updatedAt.isNotBlank()) ws.put("updatedAt", r.updatedAt)
        }
        for (m in plan.merges) {
            tables.remove(m.loser)
            if (global.opt("defaultWorkspaceId") == m.loser) global.put("defaultWorkspaceId", m.winner)
        }
        global.put("workspaceIds", JSONArray(plan.order))
        return plan.merges.size.coerceAtLeast(1)
    }
}
