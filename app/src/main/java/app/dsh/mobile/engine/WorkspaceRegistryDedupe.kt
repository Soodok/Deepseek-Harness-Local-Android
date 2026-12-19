package app.dsh.mobile.engine

import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** 备份导入和启动修复共用同一个工作区合并规则。调用方在全部修复完成后一次写盘。 */
internal object WorkspaceRegistryDedupe {

    /**
     * 先合并原有的重复路径，再修复失效路径。迁移和容器路径翻译可能使不同记录
     * 指向同一目录，必须在本轮写盘前再次合并，否则 DSH 首次读取就会拒绝这张表。
     * @return 被合并的条目数与重指的路径数之和。零表示无需写盘。
     */
    fun healPaths(
        root: JSONObject,
        wsRoot: File,
        guestToHost: (String) -> String?,
        activeWorkspaceRoot: () -> File = { wsRoot },
        info: (String) -> Unit = {},
        warn: (String) -> Unit = {},
    ): Int {
        val tables = root.optJSONObject("tables")?.optJSONObject("workspaces") ?: return 0
        val merged = apply(root, warn)
        var repointed = 0
        for (id in tables.keys()) {
            val ws = tables.optJSONObject(id) ?: continue
            val path = ws.optString("path").takeIf(String::isNotBlank) ?: continue
            if (File(path).isDirectory) continue

            // 容器路径先按挂载表翻译，避免把 /dsh/workspaces 拼成 workspaces/workspaces。
            val oldDefault = isManagedDefault(path)
            val guestHost = if (oldDefault) null else guestToHost(path)
            if (guestHost != null && guestHost != path) {
                val dir = File(guestHost)
                if (dir.isDirectory || runCatching { dir.mkdirs() }.getOrDefault(false)) {
                    ws.put("path", dir.absolutePath)
                    repointed++
                    info("workspace $id guest path mapped: $path -> ${dir.absolutePath}")
                    continue
                }
                warn("workspace $id guest path $path -> ${dir.absolutePath} unusable; trying basename")
            }

            val name = File(path).name.takeIf(String::isNotBlank) ?: continue
            // 默认项目嵌套在 deepseek-harness 下。仅在旧目录消失且新目录已存在时重指，
            // 避免创建空目录，或误选工作区根下恰好同名的用户项目。
            val replacement = if (oldDefault) {
                if (File(path).exists()) continue
                runCatching {
                    val project = File(activeWorkspaceRoot().canonicalFile, BackupLayout.DEFAULT)
                    project.takeIf { it.canonicalFile == it }
                }.getOrNull() ?: continue
            } else File(wsRoot, name)
            if (!replacement.isDirectory) {
                warn("workspace $id path missing, no replacement '$name'; left as-is")
                continue
            }
            ws.put("path", replacement.absolutePath)
            repointed++
            info("workspace $id repointed: $path -> ${replacement.absolutePath}")
        }

        if (repointed == 0) return merged
        return merged + repointed + apply(root, warn)
    }

    private fun isManagedDefault(path: String): Boolean {
        val suffix = "/${BackupLayout.DEFAULT}"
        val dir = path.trimEnd('/')
        if (!dir.endsWith(suffix)) return false
        val root = dir.removeSuffix(suffix)
        return root == "/dsh/workspaces" || root.endsWith("/${BackupLayout.DOWNLOAD}") ||
            root.endsWith("/dsh-home/workspaces") || root.endsWith("/dshdata/workspaces")
    }

    /** 只合并 tables.workspaces，保留其他表、非冲突记录和工作区额外字段。 */
    fun apply(root: JSONObject, warn: (String) -> Unit = {}): Int {
        val tables = root.optJSONObject("tables")?.optJSONObject("workspaces") ?: return 0
        if (tables.length() < 2) return 0
        val global = root.optJSONObject("global") ?: return 0
        val order = global.optJSONArray("workspaceIds").ids()
        val records = ArrayList<WorkspaceDedupe.Record>(tables.length())
        for (id in tables.keys()) {
            val ws = tables.optJSONObject(id) ?: continue
            val path = ws.optString("path").takeIf(String::isNotBlank) ?: continue
            records += WorkspaceDedupe.Record(
                id = id,
                path = path,
                title = ws.optString("title"),
                sessionIds = ws.optJSONArray("sessionIds").ids(),
                createdAt = ws.optString("createdAt"),
                updatedAt = ws.optString("updatedAt"),
            )
        }

        val plan = WorkspaceDedupe.plan(order, records)
        if (!plan.changed) return 0

        val winners = plan.merges.mapTo(mutableSetOf()) { it.winner }
        for (r in plan.keep) {
            if (r.id !in winners) continue
            val ws = tables.getJSONObject(r.id)
            ws.put("title", r.title)
            ws.put("sessionIds", JSONArray(r.sessionIds))
            if (r.createdAt.isNotBlank()) ws.put("createdAt", r.createdAt)
            if (r.updatedAt.isNotBlank()) ws.put("updatedAt", r.updatedAt)
        }
        for (m in plan.merges) {
            tables.remove(m.loser)
            if (global.optString("defaultWorkspaceId") == m.loser) {
                global.put("defaultWorkspaceId", m.winner)
            }
            warn("workspace ${m.loser} merged into ${m.winner} (same path '${m.path}')")
        }
        global.put("workspaceIds", JSONArray(plan.order))
        return plan.merges.size
    }

    private fun JSONArray?.ids(): List<String> {
        if (this == null) return emptyList()
        return (0 until length()).mapNotNull { optString(it).takeIf(String::isNotBlank) }
    }
}
