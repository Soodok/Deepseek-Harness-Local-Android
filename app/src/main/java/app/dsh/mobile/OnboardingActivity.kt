package app.dsh.mobile

import android.animation.TimeInterpolator
import android.animation.ValueAnimator
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.view.animation.AnimationUtils
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import android.widget.Toast
import app.dsh.mobile.engine.CapabilityGate
import app.dsh.mobile.engine.PrivMode
import app.dsh.mobile.engine.Privilege
import app.dsh.mobile.engine.RuntimeInstaller
import com.google.android.material.card.MaterialCardView
import com.google.android.material.color.MaterialColors
import com.google.android.material.materialswitch.MaterialSwitch
import com.google.android.material.motion.MotionUtils
import com.google.android.material.radiobutton.MaterialRadioButton
import com.google.android.material.textview.MaterialTextView

/**
 * 首次启动引导（v3：九页砍成四页）。
 *
 * ## 四页 = 1 封面 + 3 步
 *  0. 欢迎（封面，不计步；后台解压进度胶囊在这一页）
 *  1. 权限：运行模式（普通 / Shizuku / Root）+ 一键开启推荐能力
 *  2. 模型与 API：引导结束后直接去配置，还是以后再说
 *  3. 选择界面并完成：原生界面 / 网页界面 + 运行环境状态
 *
 * ## 为什么砍掉语言、方向、主题、配色、屏幕五页
 *  这些都有合理默认值（语言跟随系统、主题跟随系统……），设置页里随时能改。
 *  放在首启流程里只会拉长到用户第一次能用上的时间。
 *  这里**不写**这些偏好：不写就一直跟随默认/系统，比引导里替用户「定死」更好。
 *
 * ## 为什么模型页不直接填 API Key
 *  Key 存在引擎里，引导阶段引擎还没启动，存不进去。所以这一步只记下用户的选择，
 *  引擎就绪后由 MainActivity 打开原生设置的「模型配置」页（见 [OnboardingChoices]）。
 *
 * ## 保留下来的既有行为（不要退化）
 *  · Root 双警告：选 Root 后两次确认才落库；任一取消都回落普通并完成引导；
 *  · 能力检测在后台线程：probeRoot 最坏试 3 种 su 语法 × 2s 超时，主线程会 ANR；
 *  · 返回键 = 退一页，封面页以当前选择完成引导，绝不卡死；
 *  · 页码与已选项用 savedInstanceState 保住；
 *  · 不设 requestedOrientation（会落在正在销毁的窗口上被丢弃）。
 *
 * ## 视觉
 *  每页页头一个浅底圆形大图标；选项卡选中时描边加粗、铺强调色浅底，
 *  推荐项带「推荐」角标。界面的默认选择之后可在 设置 → 个性化 里改。
 *
 * ## 设计令牌
 *  字号、颜色、圆角全部走主题属性（布局里的 ?attr/textAppearance*、?attr/dsh*）；
 *  动画时长与曲线取 Material 的 motionDuration* / motionEasing* 主题属性，
 *  系统关掉动画时由 [motionMs] 统一归零。
 */
class OnboardingActivity : ThemedActivity() {

    /** 页面下标。封面不计步，步数只算 1..3。 */
    private val pageIds = listOf(
        R.id.pageWelcome,
        R.id.pagePermissions,
        R.id.pageModel,
        R.id.pageInterface,
    )

    private var page = 0

    private var selectedPriv: PrivMode = PrivMode.NORMAL
    private var enableRecommended = false
    private var openModelsAfter = true
    private var preferNative = true

    /** 运行环境四态：欢迎页胶囊与最后一页状态卡共用的唯一权威状态。 */
    private enum class RtState { PREPARING, READY, FAILED, LITE }

    @Volatile private var rtState: RtState = RtState.PREPARING
    @Volatile private var rtPct: Int = 0

    private var doneRuntimeStatus: TextView? = null
    private var doneRuntimeBar: ProgressBar? = null
    private var doneRuntimeSub: TextView? = null
    private var welcomePill: LinearLayout? = null
    private var welcomePillText: TextView? = null
    private var welcomePillSpinner: ProgressBar? = null
    private val runtimeHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val runtimeObserver = object : Runnable {
        override fun run() {
            if (isFinishing || isDestroyed) return
            val state = PrefetchResult.state ?: RtState.PREPARING
            val pct = PrefetchResult.pct
            if (state != rtState || pct != rtPct) renderRuntime(state, pct)
            if (state == RtState.PREPARING) runtimeHandler.postDelayed(this, RUNTIME_POLL_MS)
        }
    }

    private lateinit var pages: List<View>
    private lateinit var progress: ProgressBar
    private lateinit var stepHint: TextView
    private lateinit var btnBack: Button
    private lateinit var btnNext: Button
    private lateinit var swRecommended: MaterialSwitch

    private val privCards = mutableListOf<MaterialCardView>()
    private val modelCards = mutableListOf<MaterialCardView>()
    private val uiCards = mutableListOf<MaterialCardView>()

    /** Shizuku 授权结果监听（requestPermission 异步回调） */
    private val shizukuPermListener =
        rikka.shizuku.Shizuku.OnRequestPermissionResultListener { requestCode, grantResult ->
            if (requestCode == SHIZUKU_REQ) {
                Privilege.markShizukuDenied(
                    this,
                    grantResult != android.content.pm.PackageManager.PERMISSION_GRANTED,
                )
                refreshShizukuStatus()
            }
        }

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.wrap(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_onboarding)

        rikka.shizuku.Shizuku.addRequestPermissionResultListener(shizukuPermListener)

        page = savedInstanceState?.getInt(KEY_PAGE) ?: 0
        selectedPriv = savedInstanceState?.getString(KEY_PRIV)
            ?.let { runCatching { PrivMode.valueOf(it) }.getOrNull() } ?: PrivMode.NORMAL
        enableRecommended = savedInstanceState?.getBoolean(KEY_RECOMMENDED)
            ?: RECOMMENDED_CAPS.all { CapabilityGate.enabled(this, it) }
        openModelsAfter = savedInstanceState?.getBoolean(KEY_OPEN_MODELS) ?: true
        preferNative = savedInstanceState?.getBoolean(KEY_PREFER_NATIVE) ?: true

        progress = findViewById(R.id.stepProgress)
        stepHint = findViewById(R.id.txtStepHint)
        btnBack = findViewById(R.id.btnBack)
        btnNext = findViewById(R.id.btnNext)
        swRecommended = findViewById(R.id.swRecommended)
        pages = pageIds.map { findViewById(it) }
        // 进度只算 3 步：封面不计入
        progress.max = pages.size - 1

        buildWelcomeRows()
        buildPrivCards()
        buildRecommendedSwitch()
        buildModelCards()
        buildInterfaceCards()

        btnBack.setOnClickListener { goTo(page - 1) }
        btnNext.setOnClickListener {
            if (page == pages.size - 1) finishOnboarding() else goTo(page + 1)
        }

        // 不要在 onCreate 里同步探测 su：最坏要试 3 种 su 语法 × 2s 超时，
        // 实测直接把首屏卡到 ANR。交给后台线程，结果回主线程再应用。
        probeCapabilities()
        refreshShizukuStatus()

        // 用户在引导里停留的这十几秒足够解压 runtime.zip，点「完成」后引擎只需启动。
        doneRuntimeStatus = findViewById(R.id.txtDoneRuntime)
        doneRuntimeBar = findViewById(R.id.pbDoneRuntime)
        doneRuntimeSub = findViewById(R.id.txtDoneRuntimeSub)
        welcomePill = findViewById(R.id.welcomePill)
        welcomePillText = findViewById(R.id.txtWelcomePill)
        welcomePillSpinner = findViewById(R.id.pbWelcomePill)
        startRuntimePrefetch()

        goTo(page, animate = false)
    }

    // ================= 分页 =================

    private fun goTo(index: Int, animate: Boolean = true) {
        if (index !in pages.indices) return
        val previous = page
        page = index
        pages.forEachIndexed { i, v -> v.visibility = if (i == index) View.VISIBLE else View.GONE }
        if (animate) animateStep(previous, index)

        val stepCount = pages.size - 1
        progress.progress = index
        progress.visibility = if (index == 0) View.INVISIBLE else View.VISIBLE
        if (index != 0) stepHint.text = getString(R.string.ob_wizard_step_fmt, index, stepCount)

        // 首页不显示「上一步」：用 GONE 而不是 INVISIBLE，否则它仍占着
        // layout_weight 的宽度，右侧按钮会被挤到屏幕中间（v1.5.x 实测偏右 400px）。
        btnBack.visibility = if (index == 0) View.GONE else View.VISIBLE
        syncCoverStatus()
        btnNext.setText(
            when (index) {
                0 -> R.string.ob_wizard_welcome_start
                pages.size - 1 -> R.string.ob_wizard_start // 随后由 refreshDoneCta 按运行环境细化
                else -> R.string.ob_wizard_next
            },
        )
        refreshDoneCta()
        refreshSelection()
    }

    /**
     * 页间转场：旧页淡出，新页带一点横向位移淡入。
     *
     * 时长与曲线取主题的 Material motion 属性；系统关掉动画时 [motionMs] 返回 0，
     * 转场直接落定，不会出现半透明的中间帧。
     */
    private fun animateStep(previous: Int, next: Int) {
        if (previous == next) return
        val dir = if (next > previous) 1 else -1
        val shift = dp(STEP_SHIFT_DP).toFloat() * dir
        val exitMs = motionMs(com.google.android.material.R.attr.motionDurationShort4)
        val enterMs = motionMs(com.google.android.material.R.attr.motionDurationMedium2)

        pages.getOrNull(previous)?.let { outgoing ->
            outgoing.animate().cancel()
            outgoing.animate().alpha(0f).translationX(-shift)
                .setDuration(exitMs)
                .setInterpolator(motionEasing(com.google.android.material.R.attr.motionEasingEmphasizedAccelerateInterpolator))
                .start()
        }
        pages.getOrNull(next)?.let { incoming ->
            incoming.animate().cancel()
            if (enterMs == 0L) {
                incoming.alpha = 1f
                incoming.translationX = 0f
                return
            }
            incoming.alpha = 0f
            incoming.translationX = shift
            incoming.animate().alpha(1f).translationX(0f)
                .setDuration(enterMs)
                .setInterpolator(motionEasing(com.google.android.material.R.attr.motionEasingEmphasizedDecelerateInterpolator))
                .start()
        }
    }

    /** 主题里的动画时长；系统关闭动画时统一为 0。 */
    private fun motionMs(attr: Int): Long {
        if (!ValueAnimator.areAnimatorsEnabled()) return 0L
        return MotionUtils.resolveThemeDuration(
            this, attr, resources.getInteger(android.R.integer.config_mediumAnimTime),
        ).toLong()
    }

    private fun motionEasing(attr: Int): TimeInterpolator = MotionUtils.resolveThemeInterpolator(
        this, attr, AnimationUtils.loadInterpolator(this, android.R.interpolator.fast_out_slow_in),
    )

    // ================= 卡片 =================

    /**
     * 通用单选卡片：图标底块 + 标题（可带「推荐」角标）+ 副标题 + 右侧单选钮。
     *
     * 选中态由 [markCard] 统一着色：描边换成主色并加粗一倍、底色换成强调色浅底、
     * 图标换成主色。只靠单选钮的小圆点，用户很难一眼看出选了哪张。
     * 颜色全部取主题属性；状态切换是瞬时的，不涉及动画，关闭动画时无需特殊处理。
     * 读屏按单选钮朗读。
     */
    private fun optionCard(
        container: LinearLayout,
        title: String,
        subtitle: String?,
        iconRes: Int,
        recommended: Boolean = false,
        onClick: () -> Unit,
    ): MaterialCardView {
        val card = MaterialCardView(this).apply {
            isClickable = true
            isFocusable = true
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(12) }
            radius = themeDimen(R.attr.dshCardRadius)
            cardElevation = 0f
            val badge = if (recommended) getString(R.string.ob_badge_recommended) else null
            contentDescription = listOfNotNull(title, badge, subtitle?.takeIf { it.isNotBlank() })
                .joinToString(", ")
            setAccessibilityDelegate(object : View.AccessibilityDelegate() {
                override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                    super.onInitializeAccessibilityNodeInfo(host, info)
                    info.className = android.widget.RadioButton::class.java.name
                    info.isCheckable = true
                    info.isChecked = host.isSelected
                }
            })
        }
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPaddingRelative(dp(16), dp(16), dp(8), dp(16))
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        val iconBox = FrameLayout(this).apply {
            tag = TAG_ICON_BOX
            setBackgroundResource(R.drawable.bg_ob_icon_chip)
            layoutParams = LinearLayout.LayoutParams(dp(40), dp(40)).apply { marginEnd = dp(16) }
        }
        iconBox.addView(ImageView(this).apply {
            tag = TAG_ICON
            setImageResource(iconRes)
            layoutParams = FrameLayout.LayoutParams(dp(24), dp(24), Gravity.CENTER)
        })
        row.addView(iconBox)
        val textCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val titleRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        titleRow.addView(MaterialTextView(this).apply {
            text = title
            setTextAppearance(themeStyle(com.google.android.material.R.attr.textAppearanceTitleMedium))
            setTextColor(MaterialColors.getColor(this, com.google.android.material.R.attr.colorOnSurface))
            // 标题吃掉剩余宽度、角标靠右：长标题（德语、俄语）会换行而不是把角标挤没
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        })
        if (recommended) {
            titleRow.addView(MaterialTextView(this).apply {
                text = getString(R.string.ob_badge_recommended)
                setBackgroundResource(R.drawable.bg_ob_pill)
                setPaddingRelative(dp(8), dp(2), dp(8), dp(2))
                setTextAppearance(themeStyle(com.google.android.material.R.attr.textAppearanceLabelSmall))
                setTextColor(MaterialColors.getColor(this, com.google.android.material.R.attr.colorOnPrimaryContainer))
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { marginStart = dp(8) }
            })
        }
        textCol.addView(titleRow)
        if (!subtitle.isNullOrBlank()) {
            textCol.addView(MaterialTextView(this).apply {
                text = subtitle
                setTextAppearance(themeStyle(com.google.android.material.R.attr.textAppearanceBodyMedium))
                setTextColor(MaterialColors.getColor(this, com.google.android.material.R.attr.colorOnSurfaceVariant))
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = dp(2) }
            })
        }
        row.addView(textCol)
        row.addView(MaterialRadioButton(this).apply {
            tag = TAG_RADIO
            isClickable = false
            isFocusable = false
        })
        card.addView(row)
        card.setOnClickListener { onClick() }
        container.addView(card)
        markCard(card, false)
        return card
    }

    /** 选项卡选中态着色：颜色全部取主题属性，描边粗细取卡片描边令牌。 */
    private fun markCard(card: MaterialCardView, active: Boolean) {
        val stroke = themeDimen(R.attr.dshCardStroke).toInt().coerceAtLeast(1)
        card.isSelected = active
        card.strokeWidth = if (active) stroke * 2 else stroke
        card.strokeColor = MaterialColors.getColor(
            card,
            if (active) androidx.appcompat.R.attr.colorPrimary
            else com.google.android.material.R.attr.colorOutlineVariant,
        )
        card.setCardBackgroundColor(
            if (active) dshColor(R.attr.dshAccentSoft, R.color.accent_soft)
            else MaterialColors.getColor(card, com.google.android.material.R.attr.colorSurfaceContainerLow),
        )
        card.findViewWithTag<MaterialRadioButton>(TAG_RADIO)?.isChecked = active
        card.findViewWithTag<ImageView>(TAG_ICON)?.setColorFilter(
            MaterialColors.getColor(
                card,
                if (active) androidx.appcompat.R.attr.colorPrimary
                else com.google.android.material.R.attr.colorOnSurfaceVariant,
            ),
        )
        // 选中后图标底块与卡片同为浅底，会糊成一片：改成卡片面色，让图标块仍然看得出来
        card.findViewWithTag<View>(TAG_ICON_BOX)?.background?.mutate()?.let { bg ->
            if (bg is android.graphics.drawable.GradientDrawable) {
                bg.setColor(
                    if (active) MaterialColors.getColor(card, com.google.android.material.R.attr.colorSurface)
                    else dshColor(R.attr.dshAccentSoft, R.color.accent_soft),
                )
            }
        }
    }

    /** 统一重算所有卡片的选中态（改任一项都调它）。 */
    private fun refreshSelection() {
        privCards.forEachIndexed { i, c -> markCard(c, i == privIndexOf(selectedPriv)) }
        modelCards.forEachIndexed { i, c -> markCard(c, (i == 0) == openModelsAfter) }
        uiCards.forEachIndexed { i, c -> markCard(c, (i == 0) == preferNative) }
    }

    private fun privIndexOf(m: PrivMode) = when (m) {
        PrivMode.NORMAL -> 0
        PrivMode.SHIZUKU -> 1
        PrivMode.ROOT -> 2
    }

    // ================= 第 0 页：欢迎 =================

    /** 欢迎页三行能力：从原来五行里留下最能说明「这是什么」的三条。 */
    private fun buildWelcomeRows() {
        val box = findViewById<LinearLayout>(R.id.welcomeRows)
        box.removeAllViews()
        listOf(
            R.drawable.ic_terminal to (R.string.ob_wizard_welcome_f2 to R.string.ob_wizard_welcome_f2_sub),
            R.drawable.ic_ext_archivers to (R.string.ob_wizard_welcome_f3 to R.string.ob_wizard_welcome_f3_sub),
            R.drawable.ic_touch to (R.string.ob_wizard_welcome_f4 to R.string.ob_wizard_welcome_f4_sub),
        ).forEach { (icon, texts) ->
            val (titleRes, subRes) = texts
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(16), dp(12), dp(16), dp(12))
            }
            val iconBox = FrameLayout(this).apply {
                setBackgroundResource(R.drawable.bg_ob_icon_chip)
                layoutParams = LinearLayout.LayoutParams(dp(32), dp(32)).apply { marginEnd = dp(12) }
            }
            iconBox.addView(ImageView(this).apply {
                setImageResource(icon)
                setColorFilter(MaterialColors.getColor(this, androidx.appcompat.R.attr.colorPrimary))
                layoutParams = FrameLayout.LayoutParams(dp(16), dp(16), Gravity.CENTER)
            })
            row.addView(iconBox)
            val col = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            }
            col.addView(MaterialTextView(this).apply {
                text = getString(titleRes)
                setTextAppearance(themeStyle(com.google.android.material.R.attr.textAppearanceTitleSmall))
                setTextColor(dshColor(R.attr.dshTextPrimary, R.color.text_primary))
            })
            col.addView(MaterialTextView(this).apply {
                text = getString(subRes)
                setTextAppearance(themeStyle(com.google.android.material.R.attr.textAppearanceBodySmall))
                setTextColor(dshColor(R.attr.dshTextSecondary, R.color.text_secondary))
            })
            row.addView(col)
            box.addView(row)
        }
    }

    // ================= 第 1 页：权限 =================

    private fun buildPrivCards() {
        val box = findViewById<LinearLayout>(R.id.privContainer)
        privCards.clear()
        listOf(
            Triple(PrivMode.NORMAL, R.string.ob_priv_normal, R.string.ob_priv_normal_desc),
            Triple(PrivMode.SHIZUKU, R.string.ob_priv_shizuku, R.string.ob_priv_shizuku_desc),
            Triple(PrivMode.ROOT, R.string.ob_priv_root, R.string.ob_priv_root_desc),
        ).forEach { (mode, titleRes, descRes) ->
            val icon = when (mode) {
                PrivMode.NORMAL -> R.drawable.ic_shield
                PrivMode.SHIZUKU -> R.drawable.ic_shizuku
                PrivMode.ROOT -> R.drawable.ic_root_shell
            }
            privCards.add(
                optionCard(box, getString(titleRes), getString(descRes), icon, recommended = mode == PrivMode.NORMAL) {
                    if (mode == PrivMode.ROOT && !rootAvailable) {
                        // 无 su 时不接受选择，直接说明原因（比置灰更好懂）
                        Toast.makeText(this, R.string.ob_priv_root_gray_hint, Toast.LENGTH_SHORT).show()
                        return@optionCard
                    }
                    selectedPriv = mode
                    if (mode == PrivMode.SHIZUKU) maybeRequestShizuku()
                    refreshSelection()
                },
            )
        }
    }

    /**
     * 「开启推荐能力」开关：只**增加**推荐的 6 项只读能力，不关掉用户已开的任何一项。
     * 选择在完成引导时才落库，中途返回不会留下半套状态。
     * 逐项开关不在引导里展开，放在 设置 → 权限管理。
     */
    private fun buildRecommendedSwitch() {
        swRecommended.isChecked = enableRecommended
        swRecommended.setOnCheckedChangeListener { _, checked -> enableRecommended = checked }
        findViewById<View>(R.id.rowRecommended).setOnClickListener { swRecommended.toggle() }
    }

    // ================= 第 2 页：模型与 API =================

    private fun buildModelCards() {
        val box = findViewById<LinearLayout>(R.id.modelContainer)
        modelCards.clear()
        modelCards.add(
            optionCard(box, getString(R.string.ob_model_now), getString(R.string.ob_model_now_desc), R.drawable.ic_key, recommended = true) {
                openModelsAfter = true
                refreshSelection()
            },
        )
        modelCards.add(
            optionCard(box, getString(R.string.ob_model_later), getString(R.string.ob_model_later_desc), R.drawable.ic_settings) {
                openModelsAfter = false
                refreshSelection()
            },
        )
    }

    // ================= 第 3 页：界面与完成 =================

    private fun buildInterfaceCards() {
        val box = findViewById<LinearLayout>(R.id.uiContainer)
        uiCards.clear()
        uiCards.add(
            optionCard(box, getString(R.string.ob_ui_native), getString(R.string.ob_ui_native_desc), R.drawable.ic_native_chat, recommended = true) {
                preferNative = true
                refreshSelection()
            },
        )
        uiCards.add(
            optionCard(box, getString(R.string.ob_ui_web), getString(R.string.ob_ui_web_desc), R.drawable.ic_globe) {
                preferNative = false
                refreshSelection()
            },
        )
    }

    /**
     * 最后一页主按钮文案按运行环境四态切换。
     * ready→「进入应用，继续配置」，preparing→「先进去，后台继续」，
     * failed→「进入维护里重试」，lite→「进入应用 · 需要时下载」。
     */
    private fun refreshDoneCta() {
        if (page != pages.size - 1) return
        btnNext.setText(
            when (rtState) {
                RtState.READY -> R.string.ob_done_cta_ready
                RtState.PREPARING -> R.string.ob_done_cta_preparing
                RtState.FAILED -> R.string.ob_done_cta_failed
                RtState.LITE -> R.string.ob_done_cta_lite
            },
        )
    }

    // ================= 能力检测 =================

    /** su 可用性缓存：探测一次，点击 Root 卡片时不再同步跑 su（主线程不能阻塞）。 */
    @Volatile private var rootAvailable = false

    /** Root 双确认弹窗进行中：避免 Back / 重复点击再触发一次落库。 */
    private var rootConfirmPending = false

    private fun probeCapabilities() {
        val v = findViewById<TextView>(R.id.capRoot)
        v.text = getString(R.string.ob_cap_root_checking)
        v.setTextColor(dshColor(R.attr.dshTextSecondary, R.color.text_secondary))
        Thread({
            val hasRoot = Privilege.probe(this).hasRoot
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                v.text = getString(
                    if (hasRoot) R.string.ob_cap_root_present else R.string.ob_cap_root_absent,
                )
                v.setTextColor(
                    if (hasRoot) dshColor(R.attr.dshSuccess, R.color.success)
                    else dshColor(R.attr.dshWarning, R.color.warning),
                )
                applyRootAvailability(hasRoot)
            }
        }, "probe-root").apply { isDaemon = true }.start()
    }

    private fun applyRootAvailability(rootOk: Boolean) {
        rootAvailable = rootOk
        if (!rootOk && selectedPriv == PrivMode.ROOT) selectedPriv = PrivMode.NORMAL
        refreshSelection()
    }

    private fun refreshShizukuStatus() {
        val v = findViewById<TextView>(R.id.capShizuku)
        when {
            Privilege.shizukuUsable() -> {
                v.text = getString(R.string.ob_cap_shizuku_present)
                v.setTextColor(dshColor(R.attr.dshSuccess, R.color.success))
                v.setOnClickListener(null)
            }
            Privilege.shizukuServerRunning() -> {
                // 不在此自动请求：用户拒绝后回调会回到这里形成死循环（历史教训）。
                // 显式入口是「选中 Shizuku 卡片」→ maybeRequestShizuku()
                v.text = getString(R.string.ob_cap_shizuku_request)
                v.setTextColor(dshColor(R.attr.dshWarning, R.color.warning))
                v.isClickable = true
                v.setOnClickListener {
                    Privilege.requestShizukuPermission(SHIZUKU_REQ, this, explicit = true)
                }
            }
            else -> {
                v.text = getString(R.string.ob_cap_shizuku_absent)
                v.setTextColor(dshColor(R.attr.dshWarning, R.color.warning))
                v.setOnClickListener(null)
            }
        }
    }

    private fun maybeRequestShizuku() {
        if (Privilege.shizukuServerRunning() && !Privilege.shizukuGranted()) {
            Privilege.requestShizukuPermission(SHIZUKU_REQ, this, explicit = true)
        }
    }

    // ================= 生命周期 =================

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putInt(KEY_PAGE, page)
        outState.putString(KEY_PRIV, selectedPriv.name)
        outState.putBoolean(KEY_RECOMMENDED, enableRecommended)
        outState.putBoolean(KEY_OPEN_MODELS, openModelsAfter)
        outState.putBoolean(KEY_PREFER_NATIVE, preferNative)
        super.onSaveInstanceState(outState)
    }

    override fun onDestroy() {
        runtimeHandler.removeCallbacks(runtimeObserver)
        rikka.shizuku.Shizuku.removeRequestPermissionResultListener(shizukuPermListener)
        super.onDestroy()
    }

    /**
     * 返回键：退一步，封面页才完成引导。
     *
     * 封面页仍然直接走完成出口 —— 历史 bug 是「按返回键卡在引导页出不去」，
     * 这里不能改成 finish() 或什么都不做。
     */
    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (page > 0) {
            goTo(page - 1)
            return
        }
        // 封面页按返回也走统一出口：Root 模式下同样要过两次确认。
        finishOnboarding()
    }

    // ================= 运行环境预取 =================

    /**
     * 启动页预取运行环境（v1.7.10）。
     *
     * 完整包：引导页一出现就在后台解压，最后一页显示「正在解压 42% / 已就绪」。
     * 精简包（noruntime）：**不预取**。APK 里没有 runtime.zip，下载必须由用户
     * 在完成引导后显式确认（MainActivity.showRuntimeSetupDialog）。
     *
     * 解压与 EngineSupervisor 共用 RuntimeInstaller.INSTALL_LOCK：若用户很快点完，
     * 引擎启动会等这把锁，不会重复解压。
     */
    private fun startRuntimePrefetch() {
        val installer = RuntimeInstaller(applicationContext)
        val needsDownload = runCatching { installer.needsRuntimeDownload() }.getOrDefault(false)
        if (needsDownload) {
            renderRuntime(RtState.LITE, 0)
            return
        }

        // recreate 会重建 Activity，但解压任务属于进程级：先接上已有结果，
        // 不要从 0% 重来，更不要并发再起一份解压。
        val known = PrefetchResult.state
        renderRuntime(known ?: RtState.PREPARING, PrefetchResult.pct)
        if (known == null && PrefetchResult.thread?.isAlive != true) {
            val t = Thread({
                var failed = false
                runCatching {
                    installer.ensureInstalled(
                        onProgress = { p ->
                            PrefetchResult.pct = (p * 100f).toInt().coerceIn(0, 100)
                        },
                    )
                }.onFailure { failed = true }
                PrefetchResult.pct = if (failed) 0 else 100
                PrefetchResult.state = if (failed) RtState.FAILED else RtState.READY
            }, "onboarding-runtime-prefetch")
            t.isDaemon = true
            PrefetchResult.thread = t
            t.start()
        }
        if (known == null) runtimeHandler.post(runtimeObserver)
    }

    /** 预取任务属于进程而非 Activity：recreate 后新实例要能接上同一份进度。 */
    private object PrefetchResult {
        @Volatile var state: RtState? = null
        @Volatile var pct: Int = 0
        @Volatile var thread: Thread? = null
    }

    /**
     * 运行环境四态的唯一渲染入口。
     *
     * 欢迎页胶囊与最后一页状态卡都从这里取，避免两处各算一套导致
     * 「胶囊 12% / 完成页 63%」这类假数据。
     */
    private fun renderRuntime(state: RtState, pct: Int) {
        rtState = state
        rtPct = pct
        val titleRes = when (state) {
            RtState.PREPARING -> if (pct >= 100) R.string.ob_rt_ready else R.string.ob_rt_pct
            RtState.READY -> R.string.ob_rt_ready
            RtState.FAILED -> R.string.ob_rt_failed
            RtState.LITE -> R.string.ob_rt_download
        }
        val subRes = when (state) {
            RtState.PREPARING -> R.string.ob_done_rt_sub_preparing
            RtState.READY -> R.string.ob_done_rt_sub_ready
            RtState.FAILED -> R.string.ob_done_rt_sub_failed
            RtState.LITE -> R.string.ob_done_rt_sub_lite
        }
        // 100% 也算终态：解压回调会先报满再落到 READY，若这里继续按 PREPARING 走
        // 就能拍出「正在解压… 100%」还带转圈的画面，看上去像卡在最后一格。
        val settling = state == RtState.PREPARING && pct < 100

        doneRuntimeStatus?.apply {
            text = if (settling) getString(titleRes, pct) else getString(titleRes)
            setTextColor(
                if (state == RtState.FAILED) dshColor(R.attr.dshDanger, R.color.danger)
                else dshColor(R.attr.dshTextPrimary, R.color.text_primary),
            )
        }
        doneRuntimeSub?.text = getString(subRes)
        doneRuntimeBar?.apply {
            visibility = if (state == RtState.PREPARING) View.VISIBLE else View.GONE
            progress = pct
        }
        // 朗读源只留一处：内层 TextView 的 text + POLITE liveRegion。
        // 不要再给容器补 contentDescription，否则 TalkBack 会把同一句话读两遍。
        welcomePillText?.apply {
            text = if (settling) getString(R.string.ob_rt_pct, pct) else getString(titleRes)
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        // 进度不能每 1% 都念一遍：只在四分之一档与终态播报。
        if (page == 0) announceRuntimeMilestone(state, pct)
        // 只有「还在解压」才转圈：就绪/失败/需下载都是终态。
        welcomePillSpinner?.visibility = if (settling) View.VISIBLE else View.GONE
        syncCoverStatus()
        refreshDoneCta()
    }

    /** 上一次播报过的档位（0/25/50/75/100），避免重复念同一句话。 */
    private var announcedMilestone: Int = -1

    private fun announceRuntimeMilestone(state: RtState, pct: Int) {
        val milestone = when {
            state != RtState.PREPARING -> 100
            pct >= 100 -> 100
            pct >= 75 -> 75
            pct >= 50 -> 50
            pct >= 25 -> 25
            else -> 0
        }
        if (milestone == announcedMilestone) return
        announcedMilestone = milestone
        val spoken = if (state == RtState.PREPARING && pct < 100) {
            getString(R.string.ob_rt_pct, pct)
        } else {
            getString(
                when (state) {
                    RtState.READY -> R.string.ob_rt_ready
                    RtState.FAILED -> R.string.ob_rt_failed
                    RtState.LITE -> R.string.ob_rt_download
                    RtState.PREPARING -> R.string.ob_rt_ready
                },
            )
        }
        welcomePill?.announceForAccessibility(spoken)
    }

    /**
     * 封面页眉只有胶囊这一行状态；离开封面页胶囊必须一起收起来，
     * 否则后台解压回调会在其他页的页眉上冒出「正在解压 63%」。
     */
    private fun syncCoverStatus() {
        val onCover = page == 0
        stepHint.visibility = if (onCover) View.GONE else View.VISIBLE
        welcomePill?.visibility = if (onCover) View.VISIBLE else View.GONE
    }

    // ================= 收尾 =================

    /**
     * 完成引导的**唯一**出口。
     *
     * 历史缺陷：Root 双确认只挂在「下一步」这一条路径上，系统 Back 会直接落库，
     * 「选 Root → 按 Back」可以完全绕过两次确认。现在所有出口都走这里。
     */
    private fun finishOnboarding() {
        if (rootConfirmPending) return // 防止 Back 在弹窗期间再触发一次
        if (selectedPriv == PrivMode.ROOT && rootAvailable) {
            rootConfirmPending = true
            warnRoot {
                warnRootAgain {
                    rootConfirmPending = false
                    commitNow()
                }
            }
        } else {
            // 无 su 时 Root 本就选不了；若状态残留则回落普通，不让它静默落库
            if (selectedPriv == PrivMode.ROOT) selectedPriv = PrivMode.NORMAL
            commitNow()
        }
    }

    private fun warnRoot(next: () -> Unit) {
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.ob_priv_root_warn_title))
            .setMessage(getString(R.string.ob_priv_root_warn))
            .setCancelable(false)
            .setPositiveButton(getString(R.string.ob_dialog_continue)) { _, _ -> next() }
            .setNegativeButton(getString(R.string.ob_dialog_cancel)) { _, _ ->
                // 取消 = 以普通模式继续并进主界面；不落 Root，也不卡在引导页
                rootConfirmPending = false
                selectedPriv = PrivMode.NORMAL
                commitNow()
            }
            .show()
    }

    private fun warnRootAgain(next: () -> Unit) {
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.ob_priv_root_warn2_title))
            .setMessage(
                getString(R.string.ob_priv_root_warn2) + "\n\n" +
                    getString(R.string.ob_priv_root_paths_warn),
            )
            .setCancelable(false)
            .setPositiveButton(getString(R.string.ob_dialog_continue)) { _, _ -> next() }
            .setNegativeButton(getString(R.string.ob_dialog_cancel)) { _, _ ->
                rootConfirmPending = false
                selectedPriv = PrivMode.NORMAL
                commitNow()
            }
            .show()
    }

    /** 真正落库并进主界面。**不要**从任何出口直接调用，一律走 [finishOnboarding]。 */
    private fun commitNow() {
        Privilege.setMode(this, selectedPriv)
        if (enableRecommended) {
            RECOMMENDED_CAPS.forEach { CapabilityGate.setEnabled(this, it, true) }
        }
        OnboardingChoices.setPreferNativeUi(this, preferNative)
        OnboardingChoices.setOpenModelsOnce(this, openModelsAfter)
        Privilege.markOnboarded(this)

        startActivity(Intent(this, MainActivity::class.java))
        finish()
    }

    // ================= 小工具 =================

    private fun themeStyle(attr: Int): Int = TypedValue().let {
        theme.resolveAttribute(attr, it, true)
        it.resourceId
    }

    private fun themeDimen(attr: Int): Float = TypedValue().let {
        if (theme.resolveAttribute(attr, it, true)) it.getDimension(resources.displayMetrics) else 0f
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private companion object {
        const val SHIZUKU_REQ = 4201
        const val KEY_PAGE = "ob_page"
        const val KEY_PRIV = "ob_priv"
        const val KEY_RECOMMENDED = "ob_recommended"
        const val KEY_OPEN_MODELS = "ob_open_models"
        const val KEY_PREFER_NATIVE = "ob_prefer_native"

        const val TAG_RADIO = "ob_radio"
        const val TAG_ICON = "ob_icon"
        const val TAG_ICON_BOX = "ob_icon_box"

        /** 新页进场的横向位移（距离，不是时长）。 */
        const val STEP_SHIFT_DP = 16

        /** 轮询后台解压进度的间隔；不是动画，不随「移除动画」变化。 */
        const val RUNTIME_POLL_MS = 250L

        /**
         * 「推荐能力」只开这些：全是**只读**、不代用户对外发言的能力。
         *
         * 刻意排除 notify_read / notify_action / personal_sms /
         * personal_calls / inputwatch / keywatch / appdata / root —— 那些是
         * 「看你在干什么」或「代你说话」，必须在设置页逐项确认。
         */
        val RECOMMENDED_CAPS = listOf(
            CapabilityGate.STATUS,
            CapabilityGate.SENSOR,
            CapabilityGate.CLIPBOARD,
            CapabilityGate.CONTROL,
            CapabilityGate.SCHED,
            CapabilityGate.NOTIFY,
        )
    }
}
