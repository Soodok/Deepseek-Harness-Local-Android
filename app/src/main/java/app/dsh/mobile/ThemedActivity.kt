package app.dsh.mobile

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.os.Bundle
import android.view.View
import android.view.ViewGroup

/** 原生壳主题：深色（默认）/ 浅色 / 跟随系统。WebView 由 dsh 自己管理，不在这里处理。 */
enum class ThemeMode(val key: String, val labelRes: Int) {
    DARK("dark", R.string.theme_dark),
    LIGHT("light", R.string.theme_light),
    SYSTEM("system", R.string.theme_system);

    companion object {
        fun fromKey(key: String?): ThemeMode =
            values().firstOrNull { it.key == key } ?: DARK
    }
}

object ThemePref {
    private const val KEY = "theme_mode"

    fun get(context: Context): ThemeMode =
        ThemeMode.fromKey(
            context.getSharedPreferences(DshApp.PREFS_UI, Context.MODE_PRIVATE)
                .getString(KEY, ThemeMode.DARK.key),
        )

    fun set(context: Context, mode: ThemeMode) {
        context.getSharedPreferences(DshApp.PREFS_UI, Context.MODE_PRIVATE)
            .edit().putString(KEY, mode.key).apply()
    }
}

object ThemeManager {
    /** 让 Activity 的 resources 按偏好选择 values / values-night。 */
    fun wrap(base: Context): Context {
        val mode = ThemePref.get(base)
        if (mode == ThemeMode.SYSTEM) return base
        val config = Configuration(base.resources.configuration)
        val night = if (mode == ThemeMode.DARK) {
            Configuration.UI_MODE_NIGHT_YES
        } else {
            Configuration.UI_MODE_NIGHT_NO
        }
        config.uiMode = (config.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or night
        return base.createConfigurationContext(config)
    }

    fun isDark(context: Context): Boolean =
        (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES

    /**
     * 应用此刻**实际生效**的明暗（v1.7.11）。
     *
     * 为什么不能直接用 [isDark]：它读的是 resources 的 uiMode，只有经过
     * [wrap] 的 Activity 才反映「外观主题」偏好。MainActivity 只包了 Locale
     * （WebView 自己管配色），它的 uiMode 是**系统**的值 —— 用户把 App 设成
     * 浅色、系统是深色时，灵动岛会错判成深色。所以这里偏好优先，SYSTEM 才看系统。
     */
    fun isDarkNow(context: Context): Boolean = when (ThemePref.get(context)) {
        ThemeMode.DARK -> true
        ThemeMode.LIGHT -> false
        ThemeMode.SYSTEM -> isDark(context)
    }

    /**
     * 把我们的主题偏好同步给 androidx.appcompat 的全局夜间模式。
     *
     * 为什么必须做：`md3Dialog()` 造出来的是 `androidx.appcompat.app.AlertDialog`，
     * 它的 AppCompatDelegate 在构造时会跑一次 `applyDayNight()`。本工程的 Activity
     * 是纯 `android.app.Activity`，没有 AppCompat 的本地夜间模式，于是 delegate 认为
     * 「跟随系统」——系统是白天时，它会把 **Activity 共享的那份 Resources** 的
     * uiMode 从 32 就地改成 16（`Resources.updateConfiguration`）。后果：
     *   · 弹窗容器取到 values/ 的 dialog_bg（白）与 text_primary（近黑），
     *     深色页面里就成了「深底浅字看不清」；
     *   · 该 Resources 是全局共享的，翻成白天后本页后续所有资源解析都错。
     * 实测证据：preCreate hostUi=32 → builderCreate hostUi=16（同一 Activity 实例）。
     *
     * 只要让 appcompat 的默认夜间模式与 ThemePref 一致，它 applyDayNight 算出来的
     * 值就与我们相同，updateConfiguration 不产生实际改动，链路自然消失。
     */
    fun syncAppCompatNight(context: Context) {
        val want = when (ThemePref.get(context)) {
            ThemeMode.DARK -> androidx.appcompat.app.AppCompatDelegate.MODE_NIGHT_YES
            ThemeMode.LIGHT -> androidx.appcompat.app.AppCompatDelegate.MODE_NIGHT_NO
            ThemeMode.SYSTEM -> androidx.appcompat.app.AppCompatDelegate.MODE_NIGHT_FOLLOW_SYSTEM
        }
        // 只在真的不一致时才设：setDefaultNightMode 会通知所有活跃 delegate，
        // 每次都调会让正在显示的弹窗跟着走一遍 applyDayNight。
        if (androidx.appcompat.app.AppCompatDelegate.getDefaultNightMode() != want) {
            androidx.appcompat.app.AppCompatDelegate.setDefaultNightMode(want)
        }
    }

    fun applyBars(activity: Activity) {
        val bg = barBackground(activity)
        activity.window.statusBarColor = bg
        activity.window.navigationBarColor = bg
        val lightSurface = androidx.core.graphics.ColorUtils.calculateLuminance(bg) > 0.5
        val controller = androidx.core.view.WindowInsetsControllerCompat(
            activity.window, activity.window.decorView,
        )
        controller.isAppearanceLightStatusBars = lightSurface
        controller.isAppearanceLightNavigationBars = lightSurface
    }

    /**
     * 系统栏底色 = 当前风格的页面底（`?attr/dshBg`）。
     *
     * 历史（v1.7.x 移植 PR #102）：那时 DYNAMIC 模式会在 onCreate 里注入
     * DynamicColors，它把 Monet 的 `colorSurface` 覆盖进主题，而 `@color/bg`
     * 是资源解析期定型的静态值，于是系统栏与页面底不同色，切页会闪一下旧色。
     * 当时的解法是「DYNAMIC 时读 colorSurface」。
     *
     * ★ v1.8.1：我们**不再注入 DynamicColors**（它改 Resources 配置，会触发第二次
     * relaunch —— 见 [ThemedActivity.onCreate] 的说明），因此主题里的 colorSurface
     * 恒等于我们自己的 md3_surface（卡片色，比页面底更白），拿它当系统栏会
     * 出现一条色带。所以这里无条件读 dshBg —— 它本来就是「当前风格的页面底」，
     * 风格切换时自动跟着变，也不受强调色来源影响。
     */
    private fun barBackground(activity: Activity): Int =
        activity.dshColor(R.attr.dshBg, R.color.bg)
}

fun IslandPalette.themed(context: Context): IslandPalette.Colors {
    fun role(attr: Int) = com.google.android.material.color.MaterialColors.getColor(context, attr, "IslandPalette")
    val panel = role(com.google.android.material.R.attr.colorSurfaceContainerHigh)
    val onSurface = role(com.google.android.material.R.attr.colorOnSurface)
    val onVariant = role(com.google.android.material.R.attr.colorOnSurfaceVariant)
    val primary = role(androidx.appcompat.R.attr.colorPrimary)
    val tertiary = role(com.google.android.material.R.attr.colorTertiary)
    val base = of(ThemeManager.isDark(context))
    return base.copy(
        panel = panel,
        handle = panel,
        title = onSurface,
        body = onSurface,
        muted = onVariant,
        accent = primary,
        divider = role(com.google.android.material.R.attr.colorOutlineVariant),
        dot = primary,
        ok = tertiary,
        okSoft = androidx.core.graphics.ColorUtils.setAlphaComponent(tertiary, 31),
        warn = role(androidx.appcompat.R.attr.colorError),
    )
}

/** 所有原生 Activity 的基类：attachBaseContext 里应用主题，onCreate 里统一系统栏。 */
open class ThemedActivity : Activity() {

    /**
     * 页面内的状态提示（「已保存」「失败」之类），统一用 Snackbar（L17）：贴在页面底部、
     * 跟随主题配色，读屏器也会播报。页面已经在关闭时退回 Toast，免得提示随页面一起消失。
     */
    protected fun notice(message: CharSequence, long: Boolean = false) {
        val root = findViewById<View>(android.R.id.content)
        if (isFinishing || isDestroyed || root == null) {
            android.widget.Toast.makeText(
                this, message,
                if (long) android.widget.Toast.LENGTH_LONG else android.widget.Toast.LENGTH_SHORT,
            ).show()
            return
        }
        com.google.android.material.snackbar.Snackbar.make(
            root, message,
            if (long) com.google.android.material.snackbar.Snackbar.LENGTH_LONG
            else com.google.android.material.snackbar.Snackbar.LENGTH_SHORT,
        ).show()
    }

    protected fun notice(@androidx.annotation.StringRes message: Int, long: Boolean = false) =
        notice(getText(message), long)

    protected fun md3Dialog(): com.google.android.material.dialog.MaterialAlertDialogBuilder =
        TintedMaterialDialogBuilder(this)

    /**
     * MaterialAlertDialogBuilder 的子类，只为在 show 前给弹窗上强调色。
     *
     * 为什么用子类而不是要求每个调用点自己加 `setOnShowListener`：
     * 全仓 `md3Dialog()` 有 11 处调用、散落在 6 个文件，逐处补既容易漏，
     * 又会跟并行改动的会话冲突。这里改一处，所有调用点自动生效，
     * 且返回类型仍是 MaterialAlertDialogBuilder，调用点无需任何改动。
     */
    class TintedMaterialDialogBuilder(private val host: Context) :
        com.google.android.material.dialog.MaterialAlertDialogBuilder(host) {

        override fun show(): androidx.appcompat.app.AlertDialog {
            val dialog = create()
            dialog.setOnShowListener {
                AccentTint.apply(dialog.window?.decorView)
            }
            dialog.show()
            return dialog
        }
    }

    /**
     * 弹窗统一入口（v1.8.1 起**不再**在 show 之后换背景）。
     *
     * 以前这里在 setOnShowListener 里做
     * `window?.setBackgroundDrawableResource(R.drawable.bg_dialog_rounded)`。
     * 那是窗口 attach 之后才改背景：Material 原本的窗口背景是
     * `MaterialDialogs.insetDrawable(MaterialShapeDrawable, backgroundInsets)`（带 inset），
     * 换成不含 inset 的纯 shape 后背景可绘制区从「窗口内缩一圈」变成「整个窗口」，
     * 面板在首帧之后突然变大。真机逐帧实测面板高度 49px → 174px（归一化 190 高），
     * 就是「先在上面闪一下，然后再归位到中间」。
     *
     * 现在容器色/圆角/inset 全部由主题 `ThemeOverlay.Dsh.MaterialAlertDialog`
     * → `DshMaterialAlertDialog` 在 builder 构造期读定，首帧即终态。
     * 这里只保留强调色铺色（那是运行时按用户选色，主题层做不到）。
     */
    protected fun com.google.android.material.dialog.MaterialAlertDialogBuilder.showMd3(): androidx.appcompat.app.AlertDialog =
        create().apply {
            setOnShowListener { AccentTint.apply(window?.decorView) }
        }.also { it.show() }

    /**
     * 把当前强调色铺到对话框上（v1.7.9）。
     *
     * 对话框是**独立窗口**，不在 Activity 的视图树里，[AccentTint.apply] 遍历
     * Activity 内容时够不到它 —— 所以每个弹窗在 show 之后必须自己调一次。
     * 统一走本方法或 [showMd3]，不要各自实现。
     */
    protected fun <T : android.app.Dialog> T.tintAccent(): T = apply {
        setOnShowListener { AccentTint.apply(window?.decorView) }
    }
    /**
     * 是否跟随应用内「显示大小」（[DisplaySize]）。默认跟随；网页壳与终端
     * 有各自的缩放（网页内容、终端字号），只缩外层控件会大小不一，所以关掉。
     */
    protected open val followsDisplaySize: Boolean get() = true

    /** 本页创建时用的显示大小；回到前台发现已被改过就重建，返回栈里的页面也跟上。 */
    private var createdDisplaySize: DisplaySize.Size? = null

    override fun attachBaseContext(newBase: Context) {
        val themed = ThemeManager.wrap(newBase)
        if (followsDisplaySize) createdDisplaySize = DisplaySize.get(newBase)
        super.attachBaseContext(if (followsDisplaySize) DisplaySize.wrap(themed) else themed)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Theme.Dsh is set by the manifest; keep the official DynamicColors overlay
        // installed before onCreate. Only a selected preset supplies another overlay.
        ThemeManager.syncAppCompatNight(this)
        val paletteOverlay = ThemeAccent.overlayRes(this)
        if (paletteOverlay != 0) theme.applyStyle(paletteOverlay, true)
        super.onCreate(savedInstanceState)
        ThemeManager.applyBars(this)
    }


    // ================= 设置页自定义背景图 =================

    /**
     * 本 Activity 是否使用「设置页背景图」（外观与显示 → 设置页背景图）。
     *
     * 默认 false：主界面、终端、文件编辑器等不属于设置体系的页面保持原样。
     * 设置体系内的页面（设置主页与各二级页）覆盖为 true，从而整条设置路径
     * 都能看到同一张背景图 —— 而不是只有点进设置的那一屏有。
     */
    protected open val usesSettingsBackground: Boolean get() = false

    override fun setContentView(layoutResID: Int) {
        super.setContentView(layoutResID)
        applySettingSkin()
        applySettingsBackground()
        applyAccentTint()
    }

    override fun setContentView(view: View) {
        super.setContentView(view)
        applySettingSkin()
        applySettingsBackground()
        applyAccentTint()
    }

    /**
     * 设置体系统一外观（v1.9.0）。
     *
     * 只有设置体系内的页面（[usesSettingsBackground] = true，即设置主页与全部二级页）
     * 才施加：分段列表、行高与内边距、图标底座、字级、顶栏字级，一次归一到
     * Material 3 Expressive 的同一套令牌（见 [SettingUi]）。
     *
     * 必须在 applySettingsBackground 之后：背景图会把卡片压成半透明，
     * 而分段列表会把外层分组卡换成透明容器、把每一行换成独立小卡。
     */
    protected fun applySettingSkin() {
        if (!usesSettingsBackground) return
        val content = findViewById<ViewGroup>(android.R.id.content) ?: return
        val root = content.getChildAt(0) as? View ?: return
        SettingUi.apply(root)
    }

    override fun onResume() {
        super.onResume()
        val created = createdDisplaySize
        if (created != null && DisplaySize.get(this) != created) {
            recreate()
            return
        }
        // 从外观页选完图返回时立即生效，不需要用户手动刷新
        if (usesSettingsBackground) applySettingsBackground()
        // 强调色可能在别的页面被改过（主题页重建的只是它自己），
        // 回本页时重新铺一次；未改色时是幂等的空操作。
        applyAccentTint()
    }

    /**
     * 把用户选的强调色铺到当前页（v1.7.9）。
     *
     * 旧控件仍使用静态 `@color/accent`；在视图树挂好后补上兼容着色。
     * Material 语义角色和 dsh 别名已经由主题覆盖层解析。
     *
     * 为什么要 `post`：setContentView 返回时子 View 的 tint / textColor 可能还没
     * 最终确定（Material 控件在 onAttachedToWindow 里补样式），立刻遍历会漏。
     */
    protected fun applyAccentTint() {
        val decor = runCatching { window?.decorView }.getOrNull() ?: return
        decor.post { runCatching { AccentTint.apply(decor) } }
    }



    /**
     * 把用户选的背景图铺到当前页内容根上，并把分组卡片降到半透明 ——
     * 否则卡片不透明会把图挡得只剩卡片缝隙。
     *
     * 幂等：每次都按当前偏好重算。未设置（或用户刚点「移除」）时还原成页面
     * 原本的背景与卡片不透明度，不会残留旧图。
     *
     * 原始值存在 WeakHashMap 而不是 View.setTag：`setTag(Object)` 只有一个槽，
     * 同一 View 上如果再存别的标记会互相覆盖；用 Map 更安全且不影响 View 本身。
     */
    protected fun applySettingsBackground() {
        if (!usesSettingsBackground) return
        val content = findViewById<ViewGroup>(android.R.id.content) ?: return
        val root = content.getChildAt(0) as? View ?: return

        val originalBg = originalBackgrounds.getOrPut(root) { root.background }

        val file = CustomVisualPref.settingsBgFile(this)
        if (file == null) {
            if (root.background !== originalBg) root.background = originalBg
            restoreCardOpacity(root)
            return
        }
        // 真高斯模糊 + 缓存：同一张图同一强度只算一次，否则每次 onResume
        // 都要跑一遍逐像素卷积，切页面会明显卡。
        val shown = ImageFx.cachedBlur(
            this,
            file,
            // 存的是档位百分比，这里换算成卷积强度（ImageFx 内部仍按强度计算）
            CustomVisualPref.blurStrengthOf(CustomVisualPref.settingsBgBlur(this)),
        ) ?: return
        // 注意：apply { } 里的 this 是 BitmapDrawable，不是 Activity ——
        // 需要 Context 的调用必须提前算好，否则会把 Drawable 当 Context 传进去。
        val bgAlpha = ImageFx.alphaOf(CustomVisualPref.settingsBgAlpha(this))
        root.background = android.graphics.drawable.BitmapDrawable(resources, shown).apply {
            // FILL：等比放大铺满、居中裁切，不拉伸变形
            gravity = android.view.Gravity.FILL
            alpha = bgAlpha
        }
        dimCards(root)
    }

    /** 卡片降透明度，让背景图透上来（86% 下深色正文仍清晰）。 */
    private fun dimCards(root: View) {
        // 系数从写死 0.86 改为用户可调（外观页「控件不透明度」）：
        // 背景图色调各不相同，固定值总有人看不清。
        val pct = CustomVisualPref.settingsBgControlAlpha(this)
        eachView(root) { v ->
            // 必须 mutate() 后再改色：同一份 android:background 资源常被多个 View
            // 共享同一个 GradientDrawable 实例，直接 setColor 会连带压暗别的页面。
            if (v is com.google.android.material.card.MaterialCardView) {
                val current = v.cardBackgroundColor?.defaultColor ?: return@eachView
                val original = originalCardColors.getOrPut(v) { current }
                val a = android.graphics.Color.alpha(original) * pct / 100
                v.setCardBackgroundColor(
                    android.content.res.ColorStateList.valueOf(
                        android.graphics.Color.argb(
                            a,
                            android.graphics.Color.red(original),
                            android.graphics.Color.green(original),
                            android.graphics.Color.blue(original),
                        ),
                    ),
                )
                return@eachView
            }
            val bg = v.background?.mutate()
            if (bg is android.graphics.drawable.GradientDrawable) {
                val current = runCatching { bg.color?.defaultColor }.getOrNull() ?: return@eachView
                // 必须以**原始色**为基准计算：若拿当前色再乘一次系数，
                // 每调一次滑块 alpha 就再缩一次，越调越淡（真机反馈「不生效」）。
                val original = originalCardColors.getOrPut(v) { current }
                val a = android.graphics.Color.alpha(original) * pct / 100
                bg.setColor(
                    android.graphics.Color.argb(
                        a,
                        android.graphics.Color.red(original),
                        android.graphics.Color.green(original),
                        android.graphics.Color.blue(original),
                    ),
                )
                v.background = bg
            }
        }
    }

    /** 复原卡片原来的不透明度（移除背景图后调用）。 */
    private fun restoreCardOpacity(root: View) {
        eachView(root) { v ->
            val saved = originalCardColors.remove(v) ?: return@eachView
            if (v is com.google.android.material.card.MaterialCardView) {
                v.setCardBackgroundColor(android.content.res.ColorStateList.valueOf(saved))
                return@eachView
            }
            val bg = v.background?.mutate()
            if (bg is android.graphics.drawable.GradientDrawable) {
                bg.setColor(saved)
                v.background = bg
            }
        }
    }

    private fun eachView(v: View, visit: (View) -> Unit) {
        visit(v)
        if (v is ViewGroup) {
            for (i in 0 until v.childCount) eachView(v.getChildAt(i), visit)
        }
    }

    private companion object {
        /** 背景图启用时卡片的不透明度 */
        const val CARD_ALPHA_ON_BG = 0.86f
    }

    /** 内容根原始背景（首次应用前记下） */
    private val originalBackgrounds =
        java.util.WeakHashMap<View, android.graphics.drawable.Drawable?>()

    /** 卡片原始底色（首次压暗前记下） */
    private val originalCardColors = java.util.WeakHashMap<View, Int>()
}
