package app.dsh.mobile

import android.content.Context

/**
 * 引导页里做的、要在引导结束后才生效的选择。
 *
 * 单独成文件而不是塞进 MainActivity：引导只负责写，MainActivity / 引擎监督器只负责读，
 * 两边都不需要知道对方的细节。
 */
object OnboardingChoices {
    private const val PREFS = "onboarding_choices"
    private const val KEY_PREFER_NATIVE = "prefer_native_ui"
    private const val KEY_MODEL_SETUP = "model_setup_once"
    /** 旧版本写的布尔标记（「引擎就绪后打开一次设置」）；读到就按「登录」处理一次 */
    private const val KEY_OPEN_MODELS_LEGACY = "open_models_once"

    /** 待写入引擎凭据库的 DeepSeek key：单独一个文件，写进引擎后整个删掉 */
    private const val SECRET_PREFS = "onboarding_pending_secret"
    private const val KEY_PENDING_DEEPSEEK = "deepseek_api_key"

    /**
     * 模型怎么接（2026-12 用户要求三选一 + 稍后）：
     *  · LOGIN —— 登录 DeepSeek 账号：引擎就绪后直接调引擎登录接口、跳浏览器官网授权
     *    （[app.dsh.mobile.engine.DeepSeekSignIn]），不经过任何设置页；
     *  · KEY   —— 直接填 DeepSeek API key：引导里收下，引擎启动前写进凭据库，就绪后直接能聊；
     *  · OTHER —— 其他服务商：原生界面打开「模型配置」页；网页界面给一次提示（网页设置没有可直达的地址）；
     *  · LATER —— 稍后：什么都不做。
     */
    enum class ModelSetup { LOGIN, KEY, OTHER, LATER }

    /** 冷启动后是否直接进原生对话界面（否则留在网页界面）。 */
    fun preferNativeUi(ctx: Context): Boolean =
        prefs(ctx).getBoolean(KEY_PREFER_NATIVE, false)

    fun setPreferNativeUi(ctx: Context, on: Boolean) {
        prefs(ctx).edit().putBoolean(KEY_PREFER_NATIVE, on).apply()
    }

    /** 记下引导里的模型选择；引擎第一次就绪时由 MainActivity 执行一次。 */
    fun setModelSetup(ctx: Context, choice: ModelSetup) {
        prefs(ctx).edit().remove(KEY_OPEN_MODELS_LEGACY).putString(KEY_MODEL_SETUP, choice.name).apply()
    }

    /**
     * 读出并清掉「引擎就绪后要做的那一件事」：只生效一次，避免每次启动都弹登录 / 跳设置。
     * 旧版本留下的布尔标记按 LOGIN 处理。
     */
    fun consumeModelSetup(ctx: Context): ModelSetup? {
        val p = prefs(ctx)
        val choice = p.getString(KEY_MODEL_SETUP, null)
            ?.let { name -> ModelSetup.values().firstOrNull { it.name == name } }
            ?: if (p.getBoolean(KEY_OPEN_MODELS_LEGACY, false)) ModelSetup.LOGIN else null
        if (p.contains(KEY_MODEL_SETUP) || p.contains(KEY_OPEN_MODELS_LEGACY)) {
            p.edit().remove(KEY_MODEL_SETUP).remove(KEY_OPEN_MODELS_LEGACY).apply()
        }
        return choice
    }

    /**
     * 暂存引导里填的 DeepSeek key，等引擎下一次启动前由 [app.dsh.mobile.engine.PendingCredential]
     * 写进 `$DSH_HOME/.credentials.yaml`。为什么不当场写：引导时运行时可能还没解压完、DSH_HOME
     * 不一定存在；而引擎运行中改这个文件，既会和它的原子写锁抢，它内存里的凭据也不会刷新。
     */
    fun setPendingDeepSeekKey(ctx: Context, key: String) {
        // commit 而不是 apply：紧接着就要进主界面启动引擎，异步落盘可能还没写完就被读
        secret(ctx).edit().putString(KEY_PENDING_DEEPSEEK, key.trim()).commit()
    }

    fun pendingDeepSeekKey(ctx: Context): String? =
        secret(ctx).getString(KEY_PENDING_DEEPSEEK, null)?.takeIf { it.isNotBlank() }

    /** 写进凭据库后（或确认写不进去后）删掉暂存：key 不在两处长期并存 */
    fun clearPendingDeepSeekKey(ctx: Context) {
        secret(ctx).edit().clear().commit()
        runCatching { ctx.deleteSharedPreferences(SECRET_PREFS) }
    }

    /**
     * key 的基本形状检查：去掉首尾空白后 8–256 个可见 ASCII 字符、中间无空格。
     * 不强求 `sk-` 前缀：DeepSeek 以后换前缀时不该把正确的 key 拦在门外，
     * 真正对不对由第一次对话验证。
     */
    fun looksLikeApiKey(raw: String): Boolean {
        val k = raw.trim()
        return k.length in 8..256 && k.all { it.code in 0x21..0x7E }
    }

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private fun secret(ctx: Context) = ctx.getSharedPreferences(SECRET_PREFS, Context.MODE_PRIVATE)
}
