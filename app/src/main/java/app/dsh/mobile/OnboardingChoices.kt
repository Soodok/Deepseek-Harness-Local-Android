package app.dsh.mobile

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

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
    private const val ENCRYPTED_KEY = "pending_key_v2"
    private const val KEYSTORE = "AndroidKeyStore"
    private const val CIPHER = "AES/GCM/NoPadding"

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
     * 读出「引擎就绪后要做的那一件事」，但**不清掉**。
     *
     * 为什么读和清要分开：beta.192–.194 是「读到就立刻清」。一键登录在引擎地址还没出来时
     * 静默 return，或在浏览器授权阶段失败时，这个选择就永久丢了 —— 下次启动不会再试，
     * 用户也没有任何入口重来（2026-12-11 真机反馈「登录没反应」的一半原因）。
     * 现在由调用方在**真正执行之后**调 [clearModelSetup]。
     */
    fun peekModelSetup(ctx: Context): ModelSetup? {
        val p = prefs(ctx)
        return p.getString(KEY_MODEL_SETUP, null)
            ?.let { name -> ModelSetup.values().firstOrNull { it.name == name } }
            ?: if (p.getBoolean(KEY_OPEN_MODELS_LEGACY, false)) ModelSetup.LOGIN else null
    }

    /** 执行完才清，确保一次引导只生效一次。 */
    fun clearModelSetup(ctx: Context) {
        prefs(ctx).edit().remove(KEY_MODEL_SETUP).remove(KEY_OPEN_MODELS_LEGACY).apply()
    }

    /** 读出并立即清掉；只在「读到就能确定执行完毕」的路径用，其余走 [peekModelSetup]。 */
    fun consumeModelSetup(ctx: Context): ModelSetup? =
        peekModelSetup(ctx)?.also { clearModelSetup(ctx) }

    /**
     * 暂存引导里填的 DeepSeek key，等引擎下一次启动前由 [app.dsh.mobile.engine.PendingCredential]
     * 写进 `$DSH_HOME/.credentials.yaml`。为什么不当场写：引导时运行时可能还没解压完、DSH_HOME
     * 不一定存在；而引擎运行中改这个文件，既会和它的原子写锁抢，它内存里的凭据也不会刷新。
     */
    @Synchronized
    fun setPendingDeepSeekKey(ctx: Context, key: String): Boolean {
        if (!looksLikeApiKey(key)) return false
        return runCatching {
            val cipher = Cipher.getInstance(CIPHER)
            cipher.init(Cipher.ENCRYPT_MODE, stagingKey(create = true))
            check(cipher.iv.size == 12)
            val encrypted = cipher.iv + cipher.doFinal(key.trim().toByteArray())
            secret(ctx).edit().remove(KEY_PENDING_DEEPSEEK)
                .putString(ENCRYPTED_KEY, Base64.getEncoder().encodeToString(encrypted)).commit()
        }.getOrDefault(false)
    }

    private fun stagingKey(create: Boolean): SecretKey {
        val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        (store.getKey(SECRET_PREFS, null) as? SecretKey)?.let { return it }
        check(create)
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(SECRET_PREFS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build(),
        )
        return generator.generateKey()
    }

    @Synchronized
    fun pendingDeepSeekKey(ctx: Context): String? {
        val prefs = secret(ctx)
        // Existing installs may still have a value queued by the previous version.
        val encoded = prefs.getString(ENCRYPTED_KEY, null)
            ?: return prefs.getString(KEY_PENDING_DEEPSEEK, null)?.takeIf { it.isNotBlank() }
        val raw = Base64.getDecoder().decode(encoded)
        val cipher = Cipher.getInstance(CIPHER)
        cipher.init(Cipher.DECRYPT_MODE, stagingKey(create = false), GCMParameterSpec(128, raw, 0, 12))
        return String(cipher.doFinal(raw, 12, raw.size - 12), Charsets.UTF_8)
    }

    /** 写进凭据库后（或确认写不进去后）删掉暂存：key 不在两处长期并存 */
    @Synchronized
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
