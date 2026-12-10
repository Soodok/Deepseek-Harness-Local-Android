package app.dsh.mobile

import android.content.Context

/**
 * 引导页里做的、要在引导结束后才生效的两个选择。
 *
 * 单独成文件而不是塞进 MainActivity：引导只负责写，MainActivity 只负责读，
 * 两边都不需要知道对方的细节。
 */
object OnboardingChoices {
    private const val PREFS = "onboarding_choices"
    private const val KEY_PREFER_NATIVE = "prefer_native_ui"
    private const val KEY_OPEN_MODELS = "open_models_once"

    /** 冷启动后是否直接进原生对话界面（否则留在网页界面）。 */
    fun preferNativeUi(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_PREFER_NATIVE, false)

    fun setPreferNativeUi(ctx: Context, on: Boolean) {
        prefs(ctx).edit().putBoolean(KEY_PREFER_NATIVE, on).apply()
    }

    /** 引导结束后第一次引擎就绪时，打开一次原生设置首页（DeepSeek 登录入口在那里）。 */
    fun setOpenModelsOnce(ctx: Context, on: Boolean) {
        prefs(ctx).edit().putBoolean(KEY_OPEN_MODELS, on).apply()
    }

    /** 读出并清掉「打开一次模型配置」标记：只生效一次，避免每次启动都跳设置页。 */
    fun consumeOpenModels(ctx: Context): Boolean {
        val p = prefs(ctx)
        if (!p.getBoolean(KEY_OPEN_MODELS, false)) return false
        p.edit().remove(KEY_OPEN_MODELS).apply()
        return true
    }

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
