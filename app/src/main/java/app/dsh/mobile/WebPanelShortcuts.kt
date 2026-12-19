package app.dsh.mobile

import org.json.JSONArray

/** Only IDs seen in the current Web document can be sent back for navigation. */
internal class WebPanelShortcuts {
    private var epoch: String? = null
    private var serial = 0L
    private var ids = emptySet<String>()

    fun invalidate() {
        epoch = null
        ids = emptySet()
        serial++
    }

    fun begin(host: String): Long {
        invalidate()
        epoch = host
        return serial
    }

    fun publish(request: Long, host: String?, raw: String?): List<Map<String, Any>> {
        if (request != serial || host == null || host != epoch) return emptyList()
        val rows = decode(raw)
        ids = rows.mapTo(mutableSetOf()) { it.getValue("id") as String }
        return rows
    }

    fun allows(host: String?, id: String): Boolean =
        host != null && host == epoch && id in ids

    companion object {
        private val identifier = Regex("""[A-Za-z0-9_@][A-Za-z0-9_.@:-]{0,127}""")

        fun isValidId(id: String): Boolean = identifier.matches(id)

        fun decode(raw: String?): List<Map<String, Any>> {
            if (raw == null || raw.length > 131072) return emptyList()
            val entries = runCatching { JSONArray(raw) }.getOrNull() ?: return emptyList()
            val seen = mutableSetOf<String>()
            return buildList {
                for (i in 0 until minOf(entries.length(), 128)) {
                    val row = entries.optJSONObject(i) ?: continue
                    val id = row.opt("id") as? String ?: continue
                    val label = (row.opt("label") as? String)?.trim() ?: continue
                    val order = row.opt("order") as? Int ?: continue
                    if (label.length !in 1..240 || label.any { it.isISOControl() }) continue
                    if (!isValidId(id) || !seen.add(id)) continue
                    add(mapOf("id" to id, "label" to label, "order" to order))
                }
            }
        }
    }
}
