package app.dsh.mobile.engine

import android.content.Context
import org.json.JSONObject

internal object BackupPreferences {
    const val ENTRY = "app-preferences.json"
    const val MAX_BYTES = 32 * 1024

    private fun oneOf(vararg values: String): (Any?) -> Boolean = { it is String && it in values }
    private val boolean: (Any?) -> Boolean = { it is Boolean }
    private val theme = oneOf("system", "light", "dark")

    // Only portable presentation settings. These stores also hold credentials and device state.
    private val allowed = mapOf(
        "native_chat_ui" to mapOf(
            "mode" to theme,
            // Every DshMood name; flutter_ui/test/appearance_allowlist_test.dart checks the list.
            "mood" to oneOf("mist", "sand", "sage", "plum", "system", "gblue", "ggreen", "gneutral", "mono"),
            "displaySize" to oneOf("compact", "standard", "relaxed"),
        ),
        "app_locale" to mapOf("locale" to oneOf("en", "de", "zh", "pt", "th", "ru")),
        "dsh_ui_prefs" to mapOf(
            "settings_layout" to oneOf("list", "grid", "collapse", "card"),
            "theme_palette" to oneOf("system", "blue", "teal", "violet", "amber"),
        ),
        "dsh_ui" to mapOf(
            "theme_mode" to theme,
            "page_scale" to { value -> value is Int && value in 50..150 },
            "orientation" to oneOf("auto", "portrait", "landscape"),
            "settings_follow_orientation" to boolean,
            "immersive_statusbar" to boolean,
            "immersive_navbar" to boolean,
            "official_mobile_ui" to boolean,
        ),
    )

    fun encode(read: (String) -> Map<String, *>): JSONObject = JSONObject().apply {
        for ((store, rules) in allowed) {
            val values = read(store)
            val output = JSONObject()
            for ((key, valid) in rules) {
                val value = values[key]
                if (valid(value)) output.put(key, value)
            }
            if (output.length() > 0) put(store, output)
        }
    }

    fun decode(bytes: ByteArray): Map<String, Map<String, Any>> {
        val root = JSONObject(bytes.toString(Charsets.UTF_8))
        return buildMap {
            for ((store, rules) in allowed) {
                val values = root.optJSONObject(store) ?: continue
                val accepted = buildMap<String, Any> {
                    for ((key, valid) in rules) {
                        val value = values.opt(key) ?: continue
                        if (valid(value)) put(key, value)
                    }
                }
                if (accepted.isNotEmpty()) put(store, accepted)
            }
        }
    }

    fun restore(ctx: Context, restored: Map<String, Map<String, Any>>): Int =
        merge(restored, { ctx.getSharedPreferences(it, Context.MODE_PRIVATE).all }) { store, missing ->
            val editor = ctx.getSharedPreferences(store, Context.MODE_PRIVATE).edit()
            for ((key, value) in missing) {
                when (value) {
                    is String -> editor.putString(key, value)
                    is Boolean -> editor.putBoolean(key, value)
                    is Int -> editor.putInt(key, value)
                }
            }
            if (!editor.commit()) throw DataExport.ImportException("could not save app preferences")
        }

    fun merge(
        restored: Map<String, Map<String, Any>>,
        read: (String) -> Map<String, *>,
        write: (String, Map<String, Any>) -> Unit,
    ): Int = restored.entries.sumOf { (store, values) ->
        val existing = read(store)
        val missing = values.filterKeys { it !in existing }
        if (missing.isNotEmpty()) write(store, missing)
        missing.size
    }
}
