// 视觉规范：仓库根目录 VISUAL_SPEC.md。新弹窗一律用本类，不再新增 MaterialAlertDialogBuilder；
// 改完跑 node --test app/src/test/visual-spec-guard.mjs。
package app.dsh.mobile.ui

import android.animation.ValueAnimator
import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.content.ContextWrapper
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.text.method.ScrollingMovementMethod
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import androidx.core.graphics.ColorUtils
import app.dsh.mobile.AccentTint
import app.dsh.mobile.R
import com.google.android.material.button.MaterialButton
import com.google.android.material.card.MaterialCardView
import com.google.android.material.color.MaterialColors
import com.google.android.material.textview.MaterialTextView

/**
 * 选择列表的滚动容器：高不超过 [maxHeight]，避免小屏上末尾选项被弹窗窗口裁掉。
 * 仅把测量高度限制在 maxHeight，子项仍按完整内容测量，ScrollView 才能真的滚动。
 */
private class DshChoiceScrollView(context: Context, private val maxHeight: Int) : ScrollView(context) {
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val limit = View.MeasureSpec.makeMeasureSpec(
            maxHeight.coerceAtLeast(0),
            View.MeasureSpec.AT_MOST,
        )
        super.onMeasure(widthMeasureSpec, limit)
    }
}

/**
 * Android 端的「玻璃弹窗」——与 Flutter 端 `DshDialog` / `DshConfirm` 同一套结构与数字：
 *
 *  · 面板最宽 360dp，四周留 24dp，圆角 = `?attr/dshDialogRadius`（对应 radius.lg = 28）；
 *  · 面板内边距 20dp：可选图标块 → 标题（粗体）→ 8dp → 正文 → 20dp → 按钮行；
 *  · 按钮行靠右，取消在左、主操作在右；主操作是实心按钮，destructive 时用错误色；
 *    放不下时整行换成竖排（见 [DshActionRow]），不会把长按钮挤成两行；
 *  · 背后是遮罩 + 模糊：浅色遮罩 28%、深色 50%（同 `DshDialog.scrimOf`）。
 *
 * ## 降级（集中在这里，调用方不用管）
 * 系统关掉动画、API < 31、或系统禁用了跨窗口模糊（省电模式、部分 ROM）时：
 * 不开背景模糊，面板改成不透明的 `?attr/dshDialogBg`。半透明面板只在真的有模糊垫底时才用，
 * 否则背后的页面内容会透上来，正文就读不清了。
 *
 * ## 用法（与 MaterialAlertDialogBuilder 对齐，迁移时逐行替换即可）
 * ```
 * DshDialog(this)
 *     .icon(R.drawable.ic_root_shell)
 *     .title(R.string.xxx_title)
 *     .message(getString(R.string.xxx_body))
 *     .negative(getString(R.string.action_cancel)) { … }
 *     .positive(getString(R.string.xxx_ok), destructive = true) { … }
 *     .show()
 * ```
 * 只换「标题 + 正文 + 按钮」这一类确认框；单选列表、自定义表单仍走
 * `MaterialAlertDialogBuilder`（主题层已统一为 M3E 样式）。
 */
class DshDialog(private val ctx: Context) {

    private class Action(
        val label: CharSequence,
        val kind: Kind,
        val dismiss: Boolean,
        val run: (() -> Unit)?,
    )

    private enum class Kind { POSITIVE, POSITIVE_DESTRUCTIVE, NEGATIVE, NEUTRAL }

    @DrawableRes private var iconRes: Int = 0
    private var title: CharSequence? = null
    private var message: CharSequence? = null
    private var body: View? = null
    private var positive: Action? = null
    private var negative: Action? = null
    private var neutral: Action? = null
    private var cancelable = true
    private var onDismiss: (() -> Unit)? = null
    private var onCancel: (() -> Unit)? = null

    private var choiceLabels: List<CharSequence> = emptyList()
    private var choiceChecked = -1
    private var onPick: ((Int) -> Unit)? = null

    fun icon(@DrawableRes res: Int) = apply { iconRes = res }
    fun title(text: CharSequence) = apply { title = text }
    fun title(@StringRes res: Int) = apply { title = ctx.getString(res) }
    fun message(text: CharSequence) = apply { message = text }
    fun message(@StringRes res: Int) = apply { message = ctx.getString(res) }

    /** 正文下方的额外内容（小表单、文件列表等）。 */
    fun body(view: View) = apply { body = view }

    fun positive(
        label: CharSequence,
        destructive: Boolean = false,
        dismiss: Boolean = true,
        action: (() -> Unit)? = null,
    ) = apply {
        positive = Action(label, if (destructive) Kind.POSITIVE_DESTRUCTIVE else Kind.POSITIVE, dismiss, action)
    }

    fun positive(@StringRes label: Int, destructive: Boolean = false, action: (() -> Unit)? = null) =
        positive(ctx.getString(label), destructive, true, action)

    fun negative(label: CharSequence, action: (() -> Unit)? = null) = apply {
        negative = Action(label, Kind.NEGATIVE, true, action)
    }

    fun negative(@StringRes label: Int, action: (() -> Unit)? = null) =
        negative(ctx.getString(label), action)

    /** 第三个按钮。`dismiss = false` 时点了不关弹窗（例如「先去下载完整包」）。 */
    fun neutral(label: CharSequence, dismiss: Boolean = true, action: (() -> Unit)? = null) = apply {
        neutral = Action(label, Kind.NEUTRAL, dismiss, action)
    }

    fun neutral(@StringRes label: Int, dismiss: Boolean = true, action: (() -> Unit)? = null) =
        neutral(ctx.getString(label), dismiss, action)

    /**
     * 单选列表：每项一行（单选钮 + 文字），当前项铺强调色浅底；点一项即选中并关闭。
     * 取代 MaterialAlertDialogBuilder.setSingleChoiceItems —— 那个是 Material 默认样式，
     * 和统一弹窗的圆角、配色、按钮排布都不是一套（设置页核查实测）。
     */
    fun choices(labels: List<CharSequence>, checked: Int, onPick: (Int) -> Unit) = apply {
        choiceLabels = labels
        choiceChecked = checked
        this.onPick = onPick
    }

    /** false：返回键、点外部都关不掉，只能点按钮。 */
    fun cancelable(value: Boolean) = apply { cancelable = value }

    fun onDismiss(action: () -> Unit) = apply { onDismiss = action }

    /** 返回键 / 点外部取消时（不是点按钮）。开关类确认框用它把开关拨回去。 */
    fun onCancel(action: () -> Unit) = apply { onCancel = action }

    fun show(): Dialog = create().also { it.show() }

    fun create(): Dialog {
        // 关闭 = 原地溶解：面板、背景模糊与压暗一起淡出，再真正关闭窗口。
        // 旧实现先只收模糊、面板保持不透明，关窗时再套系统的「缩小 + 淡出」，
        // 看起来是缩回去、最后一下突然没了；且淡出途中再调一次 dismiss()
        // （按钮先 dismiss 再执行的动作里又关一次）会跳过动画当场消失。
        val dialog = object : Dialog(ctx) {
            var settle: ((Boolean, () -> Unit) -> Unit)? = null
            var closing = false
            override fun dismiss() {
                val animateOut = settle
                val host = activityOf(ctx)
                val hostGone = host != null && (host.isFinishing || host.isDestroyed)
                if (animateOut == null || !isShowing || hostGone) {
                    super.dismiss()
                    return
                }
                // 已在淡出：交给动画收尾，不要当场关掉
                if (closing) return
                closing = true
                animateOut(false) {
                    // Activity 在淡出期间 recreate/销毁：窗口已经没了，不再碰 Window。
                    val h = activityOf(ctx)
                    val gone = h != null && (h.isFinishing || h.isDestroyed)
                    if (!gone && isShowing) runCatching { super.dismiss() }
                }
            }

            // 淡出途中不再接受点按（避免连点触发第二次操作）
            override fun dispatchTouchEvent(ev: MotionEvent): Boolean =
                if (closing) true else super.dispatchTouchEvent(ev)
        }
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)
        dialog.setCancelable(cancelable)
        dialog.setCanceledOnTouchOutside(cancelable)
        onCancel?.let { cb -> dialog.setOnCancelListener { cb() } }

        // 色值一律从弹窗自己的上下文取（它包着 Activity 主题 + 配色 overlay）
        val c = dialog.context
        val glass = glassAvailable(c)

        val card = MaterialCardView(c).apply {
            radius = dimenAttr(c, R.attr.dshDialogRadius)
            // 玻璃态不要阴影：面板半透明时，阴影的内框会透出来，成了面板里一块发白的矩形
            // （浅色主题模拟器实测）。玻璃态的层次靠背景模糊 + 细描边；不透明面板才用阴影托起。
            cardElevation = if (glass) 0f else dp(c, CARD_ELEVATION_DP).toFloat()
            strokeWidth = dimenAttr(c, R.attr.dshCardStroke).toInt().coerceAtLeast(1)
            strokeColor = MaterialColors.getColor(this, com.google.android.material.R.attr.colorOutlineVariant)
            val opaque = MaterialColors.getColor(this, R.attr.dshDialogBg)
            setCardBackgroundColor(
                if (glass) ColorUtils.setAlphaComponent(opaque, (GLASS_FILL_ALPHA * 255).toInt()) else opaque,
            )
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        val pad = dp(c, PANEL_PADDING_DP)
        val column = LinearLayout(c).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(pad, pad, pad, pad)
        }

        if (iconRes != 0) {
            val chip = FrameLayout(c).apply {
                setBackgroundResource(R.drawable.bg_ob_icon_chip)
                layoutParams = LinearLayout.LayoutParams(dp(c, ICON_CHIP_DP), dp(c, ICON_CHIP_DP))
                    .apply { bottomMargin = dp(c, 16) }
            }
            chip.addView(ImageView(c).apply {
                setImageResource(iconRes)
                imageTintList = ColorStateList.valueOf(
                    MaterialColors.getColor(this, com.google.android.material.R.attr.colorOnPrimaryContainer),
                )
                layoutParams = FrameLayout.LayoutParams(dp(c, ICON_DP), dp(c, ICON_DP), Gravity.CENTER)
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            })
            column.addView(chip)
        }

        title?.let { t ->
            column.addView(MaterialTextView(c).apply {
                text = t
                setTextAppearance(styleAttr(c, com.google.android.material.R.attr.textAppearanceTitleLarge))
                setTypeface(typeface, Typeface.BOLD)
                setTextColor(MaterialColors.getColor(this, com.google.android.material.R.attr.colorOnSurface))
                isFocusable = true
                androidx.core.view.ViewCompat.setAccessibilityHeading(this, true)
            })
        }
        message?.let { m ->
            column.addView(MaterialTextView(c).apply {
                text = m
                setTextAppearance(styleAttr(c, com.google.android.material.R.attr.textAppearanceBodyMedium))
                setTextColor(MaterialColors.getColor(this, com.google.android.material.R.attr.colorOnSurfaceVariant))
                // 正文过长（降级服务清单、Root 风险说明）时在正文内滚动，按钮始终留在屏幕里
                maxLines = MESSAGE_MAX_LINES
                isVerticalScrollBarEnabled = true
                movementMethod = ScrollingMovementMethod()
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = if (title != null) dp(c, 8) else 0 }
            })
        }
        body?.let { b ->
            (b.parent as? ViewGroup)?.removeView(b)
            column.addView(b, LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(c, 12) })
        }

        if (choiceLabels.isNotEmpty()) column.addView(choiceScroll(c, dialog))

        val row = DshActionRow(c).apply {
            gap = dp(c, 8)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(c, 20) }
        }
        // 横排顺序：次要（中性）→ 取消 → 主操作；主操作永远在行尾
        listOfNotNull(neutral, negative, positive).forEach { a -> row.addView(button(c, dialog, a)) }
        if (row.childCount > 0) column.addView(row)

        card.addView(column)
        val frame = FrameLayout(c).apply {
            val m = dp(c, OUTER_MARGIN_DP)
            setPadding(m, m, m, m)
            clipToPadding = false
            addView(card)
        }
        dialog.setContentView(frame)

        dialog.window?.let { w ->
            w.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            // 进场轻弹、退场只淡出（不缩小），见 res/anim/dsh_dialog_*.xml
            w.setWindowAnimations(R.style.Animation_Dsh_Dialog)
            val screen = c.resources.displayMetrics.widthPixels
            val width = minOf(screen, dp(c, MAX_PANEL_DP + OUTER_MARGIN_DP * 2))
            w.setLayout(width, ViewGroup.LayoutParams.WRAP_CONTENT)
            w.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            w.setDimAmount(0f)
            if (glass && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                w.addFlags(WindowManager.LayoutParams.FLAG_BLUR_BEHIND)
                w.attributes = w.attributes.apply { blurBehindRadius = 0 }
            }
        }
        // 背景模糊与压暗随弹窗一起渐入（旧实现在窗口淡入时一次性设满半径，
        // 模糊像套滤镜一样一下子出现）。退出时反向收回，再关闭窗口。
        val targetDim = if (isLight(c)) SCRIM_LIGHT else SCRIM_DARK
        val targetBlur = if (glass && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            dimenAttr(c, R.attr.dshDialogBlur).toInt()
        } else 0
        var animator: ValueAnimator? = null
        fun applyFraction(f: Float) {
            val w = dialog.window ?: return
            val host = activityOf(ctx)
            if (host != null && (host.isFinishing || host.isDestroyed)) return
            if (!dialog.isShowing) return
            runCatching {
                w.attributes = w.attributes.apply {
                    dimAmount = targetDim * f
                    if (targetBlur > 0 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        blurBehindRadius = (targetBlur * f).toInt()
                    }
                }
            }
        }
        fun settle(show: Boolean, end: () -> Unit) {
            animator?.cancel()
            // Activity 正在重建/销毁时窗口随时会失效：结束动画，不再继续改 Window。
            val host = activityOf(ctx)
            val hostGone = host != null && (host.isFinishing || host.isDestroyed)
            if (hostGone) {
                end()
                return
            }
            if (!ValueAnimator.areAnimatorsEnabled()) {
                applyFraction(if (show) 1f else 0f)
                end()
                return
            }
            if (!show) {
                // 面板与背景同一刻开始淡出，先快后慢；面板略早到 0，关窗那一帧已看不见
                frame.animate().cancel()
                frame.animate()
                    .alpha(0f)
                    .setDuration(PANEL_EXIT_MS)
                    .setInterpolator(android.view.animation.DecelerateInterpolator(1.5f))
                    .start()
            }
            val from = dialog.window?.attributes?.dimAmount?.div(targetDim)?.coerceIn(0f, 1f)
                ?: if (show) 0f else 1f
            animator = ValueAnimator.ofFloat(from, if (show) 1f else 0f).apply {
                duration = if (show) ENTER_MS else EXIT_MS
                // 进退都用减速曲线：退场若用加速曲线，前段几乎不动、最后突然消失
                interpolator = android.view.animation.DecelerateInterpolator(1.5f)
                addUpdateListener { applyFraction(it.animatedValue as Float) }
                addListener(object : android.animation.AnimatorListenerAdapter() {
                    private var cancelled = false
                    override fun onAnimationCancel(a: android.animation.Animator) { cancelled = true }
                    override fun onAnimationEnd(a: android.animation.Animator) { if (!cancelled) end() }
                })
                start()
            }
        }
        dialog.settle = ::settle
        // Activity 销毁时系统会直接撤掉弹窗窗口：停掉仍在跑的 ValueAnimator，
        // 避免动画回调继续访问已失效的 Window。onDismiss 回调仍只触发一次。
        dialog.setOnDismissListener {
            animator?.cancel()
            onDismiss?.invoke()
        }
        dialog.setOnShowListener {
            AccentTint.apply(dialog.window?.decorView)
            // show() 之后同一帧就 dismiss() 时，进场回调晚于退场到达：
            // 不能再把退场动画取消掉，否则弹窗卡在看不见又没关的状态
            if (!dialog.closing) settle(true) {}
        }
        return dialog
    }

    private fun choiceScroll(c: Context, dialog: Dialog): View {
        // 小屏或无障碍大字号下，选项列表可能比可用高度还高；限制最高为屏高的
        // 60%（至少保留标题与按钮区），超出部分在列表内滚动，末尾选项不会够不到。
        val metrics = c.resources.displayMetrics
        val limit = (metrics.heightPixels * CHOICE_LIST_MAX_SCREEN_FRACTION).toInt()
        val top = dp(c, if (title != null || message != null) 12 else 0)
        val list = choiceList(c, dialog).apply {
            // ScrollView 是 FrameLayout：子视图不能用 LinearLayout.LayoutParams，
            // 否则 onMeasure 里的 FrameLayout.LayoutParams 强转会抛 ClassCastException。
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        return DshChoiceScrollView(c, limit).apply {
            isVerticalScrollBarEnabled = true
            clipToPadding = false
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = top }
            addView(list)
        }
    }

    private fun choiceList(c: Context, dialog: Dialog): View {
        val list = LinearLayout(c).apply {
            orientation = LinearLayout.VERTICAL
        }
        val radius = dimenAttr(c, R.attr.dshControlRadius)
        choiceLabels.forEachIndexed { i, label ->
            val selected = i == choiceChecked
            val row = LinearLayout(c).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = dp(c, CHOICE_ROW_DP)
                setPaddingRelative(dp(c, 4), 0, dp(c, 12), 0)
                isClickable = true
                isFocusable = true
                val highlight = MaterialColors.getColor(c, androidx.appcompat.R.attr.colorControlHighlight, Color.GRAY)
                val selectedFill = MaterialColors.getColor(c, R.attr.dshAccentSoft, Color.GRAY)
                background = android.graphics.drawable.RippleDrawable(
                    ColorStateList.valueOf(highlight),
                    if (selected) android.graphics.drawable.GradientDrawable().apply {
                        setColor(selectedFill)
                        setCornerRadius(radius)
                    } else null,
                    android.graphics.drawable.GradientDrawable().apply {
                        setColor(Color.WHITE)
                        setCornerRadius(radius)
                    },
                )
                contentDescription = label
                setOnClickListener {
                    dialog.dismiss()
                    onPick?.invoke(i)
                }
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { if (i > 0) topMargin = dp(c, 2) }
            }
            // checked < 0：这是「选一项去打开」的动作列表（如配置文件），不是「选一项存下来」，
            // 不画单选钮（空心圆会让人以为要先选再确认），行尾放箭头表示点了会进去。
            val pickMode = choiceChecked >= 0
            if (pickMode) {
                row.addView(com.google.android.material.radiobutton.MaterialRadioButton(c).apply {
                    isChecked = selected
                    isClickable = false
                    isFocusable = false
                    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                })
            }
            row.addView(MaterialTextView(c).apply {
                text = label
                setTextAppearance(styleAttr(c, com.google.android.material.R.attr.textAppearanceBodyLarge))
                setTextColor(MaterialColors.getColor(this, com.google.android.material.R.attr.colorOnSurface))
                if (selected) setTypeface(typeface, Typeface.BOLD)
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                    .apply { if (!pickMode) marginStart = dp(c, 12) }
            })
            if (!pickMode) {
                row.addView(ImageView(c).apply {
                    setImageResource(R.drawable.ic_chevron)
                    imageTintList = ColorStateList.valueOf(
                        MaterialColors.getColor(this, com.google.android.material.R.attr.colorOnSurfaceVariant),
                    )
                    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                    layoutParams = LinearLayout.LayoutParams(dp(c, 20), dp(c, 20))
                })
            }
            list.addView(row)
        }
        return list
    }

    private fun button(c: Context, dialog: Dialog, a: Action): MaterialButton {
        val primary = a.kind == Kind.POSITIVE || a.kind == Kind.POSITIVE_DESTRUCTIVE
        val b = if (primary) {
            MaterialButton(c)
        } else {
            MaterialButton(c, null, androidx.appcompat.R.attr.borderlessButtonStyle)
        }
        b.text = a.label
        b.isAllCaps = false
        b.minHeight = dp(c, BUTTON_MIN_HEIGHT_DP)
        b.cornerRadius = dimenAttr(c, R.attr.dshButtonRadius).toInt()
        if (a.kind == Kind.POSITIVE_DESTRUCTIVE) {
            b.backgroundTintList = ColorStateList.valueOf(
                MaterialColors.getColor(b, androidx.appcompat.R.attr.colorError),
            )
            b.setTextColor(MaterialColors.getColor(b, com.google.android.material.R.attr.colorOnError))
        }
        b.setOnClickListener {
            if (a.dismiss) dialog.dismiss()
            a.run?.invoke()
        }
        return b
    }

    companion object {
        private const val MAX_PANEL_DP = 360
        private const val OUTER_MARGIN_DP = 24
        private const val PANEL_PADDING_DP = 20
        private const val ICON_CHIP_DP = 40
        private const val ICON_DP = 24
        private const val CARD_ELEVATION_DP = 8
        private const val BUTTON_MIN_HEIGHT_DP = 48
        private const val MESSAGE_MAX_LINES = 14
        private const val CHOICE_ROW_DP = 52

        /** 选项列表最多占屏高的比例；其余留给标题、正文与按钮。 */
        private const val CHOICE_LIST_MAX_SCREEN_FRACTION = 0.6f

        /** 有模糊垫底时面板的不透明度：再低正文就和背后的模糊色块抢对比度。 */
        private const val GLASS_FILL_ALPHA = 0.82f

        /** 遮罩浓度，同 Flutter `DshDialog.scrimOf`：深色主题要更浓才压得住。 */
        private const val ENTER_MS = 360L
        private const val EXIT_MS = 200L
        private const val PANEL_EXIT_MS = 160L
        private const val SCRIM_LIGHT = 0.28f
        private const val SCRIM_DARK = 0.5f

        /**
         * 能不能用玻璃效果：系统开着动画、API ≥ 31、且系统允许跨窗口模糊。
         * 任一不满足就回到不透明面板（「关闭动画时模糊变成不透明底」由这里统一保证）。
         */
        fun glassAvailable(c: Context): Boolean {
            if (!ValueAnimator.areAnimatorsEnabled()) return false
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return false
            val wm = c.getSystemService(WindowManager::class.java) ?: return false
            return wm.isCrossWindowBlurEnabled
        }

        /** 按主题实际的表面色判断深浅：本应用的深浅色由 ThemeManager 管，不一定跟系统 uiMode 一致。 */
        private fun isLight(c: Context): Boolean = MaterialColors.isColorLight(
            MaterialColors.getColor(c, com.google.android.material.R.attr.colorSurface, Color.WHITE),
        )

        /** 弹窗所在的 Activity（上下文可能被 ContextThemeWrapper 包了几层）。 */
        private fun activityOf(c: Context): Activity? {
            var cur: Context? = c
            while (cur != null) {
                if (cur is Activity) return cur
                cur = (cur as? ContextWrapper)?.baseContext
            }
            return null
        }

        private fun dp(c: Context, v: Int): Int = (v * c.resources.displayMetrics.density).toInt()

        private fun dimenAttr(c: Context, attr: Int): Float = TypedValue().let {
            if (c.theme.resolveAttribute(attr, it, true)) it.getDimension(c.resources.displayMetrics) else 0f
        }

        private fun styleAttr(c: Context, attr: Int): Int = TypedValue().let {
            c.theme.resolveAttribute(attr, it, true)
            it.resourceId
        }
    }
}
