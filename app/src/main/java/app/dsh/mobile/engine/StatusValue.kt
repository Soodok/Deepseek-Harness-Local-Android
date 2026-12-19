package app.dsh.mobile.engine

import org.json.JSONObject

/** Keep unavailable readings distinct from a measured zero or false. */
internal fun statusValue(unavailable: JSONObject, name: String, read: () -> Any?): Any {
    val reason = try {
        read()?.let { return it }
        "unavailable"
    } catch (_: SecurityException) {
        "permission_denied"
    } catch (_: Exception) {
        "read_failed"
    }
    unavailable.put(name, reason)
    return JSONObject.NULL
}
