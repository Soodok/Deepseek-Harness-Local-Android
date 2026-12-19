package app.dsh.mobile

import android.content.Context
import android.content.SharedPreferences
import android.content.res.Resources
import java.util.Locale

/**
 * 应用内语言设置：首次使用系统语言，未支持的语言和旧值回退至英语。
 */
object LocaleHelper {
    private const val PREFS = "app_locale"
    private const val KEY = "locale"

    const val DEFAULT = "en"
    // v1.4.29（issue #46）：新增葡语（巴西）；v1.5.0-beta：新增泰语
    // v1.7.4：新增俄语（ru）
    const val TRADITIONAL_CHINESE = "zh-TW"
    val SUPPORTED = listOf("en", "de", "zh", TRADITIONAL_CHINESE, "pt", "th", "ru")

    fun get(ctx: Context): String {
        val preferences = prefs(ctx)
        val saved = preferences.getString(KEY, null)
        val systemLocale = if (saved == null) Resources.getSystem().configuration.locales[0] else null
        return resolveLanguage(saved, systemLocale)
    }

    internal fun resolveLanguage(saved: String?, systemLocale: Locale?): String {
        val code = saved ?: when {
            systemLocale == null -> DEFAULT
            systemLocale.language == "zh" &&
                (systemLocale.script == "Hant" ||
                    (systemLocale.country == "TW" && systemLocale.script != "Hans")) ->
                TRADITIONAL_CHINESE
            else -> systemLocale.language
        }
        return if (code in SUPPORTED) code else DEFAULT
    }

    internal fun resourceLocale(code: String): Locale =
        if (code == "zh") Locale.SIMPLIFIED_CHINESE else Locale.forLanguageTag(code)

    fun set(ctx: Context, value: String): Boolean {
        if (value !in SUPPORTED) return false
        val preferences = prefs(ctx)
        return preferences.edit().putString(KEY, value).commit() &&
            preferences.getString(KEY, null) == value
    }

    private fun prefs(ctx: Context): SharedPreferences =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** 包装 Context：按设置覆盖 locale。 */
    fun wrap(ctx: Context): Context {
        val locale = resourceLocale(get(ctx))
        Locale.setDefault(locale)
        val config = android.content.res.Configuration(ctx.resources.configuration)
        config.setLocale(locale)
        return ctx.createConfigurationContext(config)
    }
}
