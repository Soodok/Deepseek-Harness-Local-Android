package app.dsh.mobile

import android.content.Context
import android.content.res.Configuration
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * 应用内「显示大小」：紧凑 90% / 标准 100% / 宽松 110%。
 *
 * 与 Flutter 设置（个性化主题 → 显示大小）是同一项、同一份存储
 * （`native_chat_ui` / `displaySize`，见 NativeChatActivity 的 read/writeDisplaySize），
 * 两边任一处改了，另一边下次打开时跟着变。
 *
 * 原生页面的做法：把 Activity 的 densityDpi 乘上系数（[wrap]），dp 与 sp 一起缩放，
 * 布局、文字、图标、弹窗同步变化；不写系统设置，也不影响其他应用。
 * 系统字体大小仍然叠加生效。
 */
object DisplaySize {
    private const val PREFS = "native_chat_ui"
    private const val KEY = "displaySize"

    enum class Size(val wire: String, val factor: Float) {
        COMPACT("compact", 0.9f),
        STANDARD("standard", 1f),
        RELAXED("relaxed", 1.1f),
    }

    /** 首次使用紧凑布局；尊重已保存的档位。 */
    fun get(ctx: Context): Size {
        val raw = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null)
            ?: return Size.COMPACT
        return Size.entries.firstOrNull { it.wire == raw } ?: Size.STANDARD
    }

    fun set(ctx: Context, size: Size): Boolean =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, size.wire).commit()

    /** 按当前显示大小换算 [base] 的密度；标准大小原样返回。 */
    fun wrap(base: Context): Context {
        val factor = get(base).factor
        if (abs(factor - 1f) < 0.001f) return base
        val config = Configuration(base.resources.configuration)
        if (config.densityDpi == Configuration.DENSITY_DPI_UNDEFINED) return base
        config.densityDpi = (config.densityDpi * factor).roundToInt()
        // 可用宽高按新密度换算，布局里的尺寸限定与「一屏能放多少」都按实际空间判断
        if (config.screenWidthDp != Configuration.SCREEN_WIDTH_DP_UNDEFINED) {
            config.screenWidthDp = (config.screenWidthDp / factor).roundToInt()
        }
        if (config.screenHeightDp != Configuration.SCREEN_HEIGHT_DP_UNDEFINED) {
            config.screenHeightDp = (config.screenHeightDp / factor).roundToInt()
        }
        // 不要把 smallestScreenWidthDp 也乘上缩放系数：它是设备分级（平板/折叠屏）
        // 的稳定判据，OrientationPrefs 用它决定大屏是否跟随旋转。若随显示大小
        // 一起缩放，平板在「宽松 110%」下会被误判成手机并被锁成竖屏。
        return base.createConfigurationContext(config)
    }
}
