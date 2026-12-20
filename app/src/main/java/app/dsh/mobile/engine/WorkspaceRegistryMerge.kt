package app.dsh.mobile.engine

import org.json.JSONArray
import org.json.JSONObject

/** Combine the two DSH workspace snapshots entirely in memory before the importer writes anything. */
internal object WorkspaceRegistryMerge {
    fun merge(localText: String?, backupText: String): JSONObject {
        val sources = listOfNotNull(localText, backupText).map { text ->
            val root = JSONObject(text)
            // dsh-storage-json may persist rows before initializing the global slot.
            if (root.has("unit") && root.isNull("global")) {
                root.put("global", JSONObject().put("initialized", false).put("workspaceIds", JSONArray()))
            }
            root
        }
        val current = sources.first()
        val global = current.getJSONObject("global")
        val workspaces = JSONObject()
        val order = linkedSetOf<String>()
        val claimed = hashSetOf<String>()
        val archived = linkedSetOf<String>()
        val pinned = linkedSetOf<String>()
        var initialized = false

        // Old Android restores could omit the unit and initialized fields. Repair those,
        // but never reinterpret an explicitly different domain or schema version as ours.
        for (root in sources) {
            if (root.has("unit")) {
                val unit = root.getJSONObject("unit")
                require(unit.opt("name") == "workspace" && (unit.opt("version") as? Number)?.toDouble() == 2.0) {
                    "Unsupported workspace registry"
                }
            }
            val state = root.getJSONObject("global")
            val ready = if (state.has("initialized")) state.get("initialized") else true
            require(ready is Boolean) { "Invalid workspace initialization state" }
            initialized = initialized || ready
            if (state.has("defaultWorkspaceId")) {
                val id = state.get("defaultWorkspaceId")
                require(id is String) { "Invalid default workspace" }
                if (!global.has("defaultWorkspaceId")) global.put("defaultWorkspaceId", id)
            }

            val tables = root.getJSONObject("tables")
            val records = if (tables.has("workspaces")) tables.getJSONObject("workspaces") else JSONObject()
            val ids = state.ids("workspaceIds").toMutableSet()
            // A snapshot taken between DSH's two writes may contain a provisional row.
            // Follow WorkspaceRegistry.recoverPendingMutation before combining the two orders.
            if (state.has("pendingMutation")) {
                val pending = state.getJSONObject("pendingMutation")
                val id = pending.get("workspaceId")
                require(id is String && id !in ids && pending.opt("operation") in listOf("create", "delete")) {
                    "Invalid pending workspace mutation"
                }
                records.remove(id)
                state.remove("pendingMutation")
            }
            ids.addAll(records.keys().asSequence())
            for (id in ids) {
                val row = records.getJSONObject(id)
                require(id.isNotBlank() && row.opt("path") is String && row.optString("path").isNotBlank() &&
                    row.opt("title") is String && row.opt("createdAt") is String && row.opt("updatedAt") is String
                ) { "Invalid workspace record" }
                // Local metadata and display order win. Each session may belong to only
                // one workspace, even if it moved between the backup and the restore.
                val sessions = row.ids("sessionIds")
                if (order.add(id)) workspaces.put(id, row.put("sessionIds", JSONArray()))
                val destination = workspaces.getJSONObject(id).getJSONArray("sessionIds")
                for (session in sessions) if (claimed.add(session)) destination.put(session)
            }

            // The archive keeps its membership slot. Pins and archive are mutually exclusive.
            if (state.has("archivedSessionIds")) {
                for (id in state.ids("archivedSessionIds")) if (id !in pinned) archived.add(id)
            }
            if (state.has("pinnedSessionIds")) {
                for (id in state.ids("pinnedSessionIds")) if (id !in archived) pinned.add(id)
            }
        }

        if (!current.has("unit")) current.put("unit", JSONObject().put("name", "workspace").put("version", 2))
        current.getJSONObject("tables").put("workspaces", workspaces)
        global.put("initialized", initialized)
        global.put("workspaceIds", JSONArray(order))
        global.put("archivedSessionIds", JSONArray(archived))
        global.put("pinnedSessionIds", JSONArray(pinned))
        WorkspaceRegistryDedupe.apply(current)
        return current
    }

    private fun JSONObject.ids(key: String): List<String> {
        val array = getJSONArray(key)
        return List(array.length()) { i ->
            val id = array.get(i)
            require(id is String && id.isNotBlank()) { "Invalid ID in $key" }
            id
        }
    }
}
