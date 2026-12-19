package app.dsh.mobile

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.widget.TextViewCompat
import com.google.android.material.R as MaterialR
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.card.MaterialCardView
import com.google.android.material.color.MaterialColors
import com.google.android.material.divider.MaterialDivider
import com.google.android.material.imageview.ShapeableImageView
import com.google.android.material.materialswitch.MaterialSwitch
import com.google.android.material.shape.MaterialShapeDrawable
import com.google.android.material.shape.ShapeAppearanceModel

/**
 * 设置体系统一外观（v1.9.0）。
 *
 * ## 为什么不逐页重写 25 个布局
 *
 * 设置体系有 21 个 Activity / 25 个布局，历史样式分三批演进：一批用
 * `@dimen/md3_card_radius`（20dp 无描边）、一批用 `?attr/dshCardRadius`
 * （18dp 带 1dp 描边）、还有一批直接 `android:textSize="15sp"`。逐页重写会制造
 * 25 份「差不多但不完全一样」的 XML，也容易在并行改动里丢掉某个 id。
 *
 * 所以把**外观归一**做成一次运行时整形：布局只保留「有哪些行、写什么字」，
 * 形状/间距/字级/图标底座由本文件按 Material 3 Expressive 的官方令牌统一施加。
 * 21 个页面共用同一函数、同一套令牌，因此必然同脸；以后新增设置页只要调用
 * [apply] 一次就自动合规。
 *
 * ## 分段列表（用户确认方案 A）
 *
 * 每个分组内的设置行改成 **segmented list**：一行一张小卡、行间 2dp 背景间隙、
 * 圆角按位置取**官方形状表**：
 *   · 首行 `ShapeAppearance.Material3.ListItem.First`  = 上 shapeCornerSizeLarge / 下 ExtraSmall
 *   · 中间 `ShapeAppearance.Material3.ListItem.Middle` = shapeCornerSizeExtraSmall
 *   · 末行 `ShapeAppearance.Material3.ListItem.Last`   = 上 ExtraSmall / 下 shapeCornerSizeLarge
 *   · 单行 `ShapeAppearance.Material3.ListItem.Single` = shapeCornerSizeLarge
 *
 * 这四张表来自 material 1.14.0 的 `res/values/values.xml`，是 M3 segmented list
 * 的官方实现本体（不是自创数字）；圆角大小随主题的 `shapeCornerSizeLarge`
 * （M3E = 16dp）/ `shapeCornerSizeExtraSmall`（= 4dp）走，主题升级自动跟随。
 *
 * 分段列表**不再画分隔线**：官方口径是行间 2dp 间隙承担分隔。这正是用户说的
 * 「有的页面中间用横线、有的没有」的根因 —— 现在统一为「没有线，只有间隙 + 圆角」。
 */
object SettingUi {

    /** 行间间隙：M3 segmented list 的官方取值 2dp。 */
    private const val SEGMENT_GAP_DP = 2

    private const val ICON_CHIP_DP = 40
    private const val ICON_CHIP_INSET_DP = 8
    private const val ICON_CHIP_RADIUS_DP = 8

    private const val ROW_PADDING_H_DP = 16
    private const val ROW_PADDING_V_DP = 12
    private const val ROW_ICON_GAP_DP = 16

    /** 前置条件未满足的行：M3 禁用态不透明度。 */
    private const val DISABLED_ALPHA = 0.38f

    /** 行尾取值最多占行宽的几分之一。 */
    private const val TRAILING_MAX_FRACTION = 3
    private const val ROW_MIN_HEIGHT_ONE_LINE_DP = 56
    private const val ROW_MIN_HEIGHT_TWO_LINE_DP = 72

    /** 入口：对一个设置页的内容根做归一。幂等，可重复调用（onResume 再调也安全）。 */
    fun apply(root: View) {
        if (root !is ViewGroup) return
        val ctx = root.context
        unifyToolbars(root, ctx)
        unifyContentPadding(root, ctx)
        val cards = ArrayList<MaterialCardView>()
        walk(root) { v -> if (v is MaterialCardView) cards.add(v) }
        cards.forEach { card ->
            if (canSegment(card)) segment(card, ctx) else unifyPlainCard(card, ctx)
        }
        unifyRows(root, ctx)
        unifySectionHeaders(root, ctx)
        unifySwitches(root, ctx)
    }

    // ------------------------------------------------------------------ 顶栏

    /**
     * 顶栏统一：标题 `?attr/textAppearanceTitleLarge`（M3E small app bar 的 title
     * 宏就是它）、副标题 LabelMedium、导航图标 `colorOnSurfaceVariant`。
     * 旧页面的 `ImageView id=btnBack` 补成 48dp 触控区。
     */
    private fun unifyToolbars(root: ViewGroup, ctx: Context) {
        walk(root) { v ->
            when {
                v is MaterialToolbar -> {
                    val texts = (0 until v.childCount).map { v.getChildAt(it) }.filterIsInstance<TextView>()
                    texts.getOrNull(0)?.let {
                        TextViewCompat.setTextAppearance(it, MaterialR.style.TextAppearance_Material3_TitleLarge)
                        it.setTextColor(MaterialColors.getColor(it, MaterialR.attr.colorOnSurface, Color.BLACK))
                    }
                    texts.getOrNull(1)?.let {
                        TextViewCompat.setTextAppearance(it, MaterialR.style.TextAppearance_Material3_LabelMedium)
                        it.setTextColor(
                            MaterialColors.getColor(it, MaterialR.attr.colorOnSurfaceVariant, Color.GRAY),
                        )
                    }
                    v.navigationIcon?.mutate()?.setTint(
                        MaterialColors.getColor(v, MaterialR.attr.colorOnSurfaceVariant, Color.GRAY),
                    )
                }
                v is ImageView && v.id == R.id.btnBack -> {
                    v.layoutParams?.let { lp ->
                        lp.width = dp(ctx, 48)
                        lp.height = dp(ctx, 48)
                        v.layoutParams = lp
                    }
                    val pad = dp(ctx, 12)
                    v.setPadding(pad, pad, pad, pad)
                    v.imageTintList = ColorStateList.valueOf(
                        MaterialColors.getColor(v, MaterialR.attr.colorOnSurfaceVariant, Color.GRAY),
                    )
                }
            }
        }
    }

    // -------------------------------------------------------------- 内容留白

    /** 内容区统一：左右 16dp、底部 32dp（M3 页边距）。 */
    private fun unifyContentPadding(root: ViewGroup, ctx: Context) {
        walk(root) { v ->
            if (v is MaxWidthLinearLayout) {
                v.setPadding(dp(ctx, 16), v.paddingTop, dp(ctx, 16), dp(ctx, 32))
            }
        }
    }

    // ------------------------------------------------------- 分组卡 → 分段列表

    /** 可分段：卡片内是一个垂直容器，且容器里有 ≥1 个「设置行」。 */
    private fun canSegment(card: MaterialCardView): Boolean {
        val container = card.getChildAt(0) as? LinearLayout ?: return false
        if (container.orientation != LinearLayout.VERTICAL) return false
        return rowsOf(container).isNotEmpty()
    }

    private fun rowsOf(container: LinearLayout): List<LinearLayout> {
        val rows = ArrayList<LinearLayout>()
        for (i in 0 until container.childCount) {
            val child = container.getChildAt(i)
            if (child !is LinearLayout) continue
            if (child.orientation != LinearLayout.HORIZONTAL) continue
            if (child.isClickable || isRowId(child)) rows.add(child)
        }
        return rows
    }

    /**
     * 把一个分组拆成分段列表：container(透明) → [行卡(row)]，行卡之间 2dp。
     *
     * 行本体（带 row* id 的 LinearLayout）原样保留，只换父容器 —— 各页的
     * `findViewById<LinearLayout>(R.id.rowX)`、点击监听、状态刷新因此完全不受影响。
     */
    private fun segment(card: MaterialCardView, ctx: Context) {
        if (card.getTag(R.id.setting_segmented_tag) == true) return
        val container = card.getChildAt(0) as? LinearLayout ?: return
        val rows = rowsOf(container)
        if (rows.isEmpty()) return

        // 组内分隔线全部移除：分段列表用间隙分隔，不再画线。
        for (i in container.childCount - 1 downTo 0) {
            if (container.getChildAt(i) is MaterialDivider) container.removeViewAt(i)
        }

        val total = rows.size
        rows.forEachIndexed { index, row ->
            container.removeView(row)
            val rowCard = MaterialCardView(ctx).apply {
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { bottomMargin = dp(ctx, SEGMENT_GAP_DP) }
                setCardElevation(0f)
                strokeWidth = 0
                setCardBackgroundColor(
                    MaterialColors.getColor(this, MaterialR.attr.colorSurfaceContainerLow, Color.WHITE),
                )
                shapeAppearanceModel = segmentShape(ctx, index, total)
                isClickable = false
                isFocusable = false
                clipToOutline = true
            }
            // FrameLayout 的 addView 会接受 ViewGroup.LayoutParams 并包成自己的类型；
            // 但显式给 FrameLayout.LayoutParams 更稳（避免某些 ROM 的 addView 校验路径差异）。
            rowCard.addView(
                row,
                android.widget.FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ),
            )
            container.addView(rowCard)
        }

        (container.getChildAt(container.childCount - 1) as? MaterialCardView)?.let { last ->
            (last.layoutParams as? LinearLayout.LayoutParams)?.bottomMargin = 0
            last.layoutParams = last.layoutParams
        }

        // 外层卡片退成透明容器：背景/描边/圆角全部交还被拆出来的分段行卡。
        card.setCardElevation(0f)
        card.strokeWidth = 0
        card.setCardBackgroundColor(Color.TRANSPARENT)
        card.shapeAppearanceModel = ShapeAppearanceModel.builder().setAllCornerSizes(0f).build()
        card.isClickable = false
        card.isFocusable = false
        card.setTag(R.id.setting_segmented_tag, true)
    }

    /**
     * 位置 → 官方形状表（material 1.14.0 的 `ShapeAppearance.Material3.ListItem.*`）。
     * 「首大圆角 / 中小圆角 / 末大圆角」就是这四张表的定义，圆角值取自主题令牌。
     */
    private fun segmentShape(ctx: Context, index: Int, total: Int): ShapeAppearanceModel {
        val style = when {
            total == 1 -> MaterialR.style.ShapeAppearance_Material3_ListItem_Single
            index == 0 -> MaterialR.style.ShapeAppearance_Material3_ListItem_First
            index == total - 1 -> MaterialR.style.ShapeAppearance_Material3_ListItem_Last
            else -> MaterialR.style.ShapeAppearance_Material3_ListItem_Middle
        }
        return ShapeAppearanceModel.builder(ctx, style, 0).build()
    }

    /** 非分组的普通卡片：统一面/描边/圆角（官方 outlined card 口径）。 */
    private fun unifyPlainCard(card: MaterialCardView, ctx: Context) {
        if (card.getTag(R.id.setting_segmented_tag) == true) return
        card.setCardElevation(0f)
        card.strokeWidth = dp(ctx, 1)
        card.strokeColor = MaterialColors.getColor(card, MaterialR.attr.colorOutlineVariant, Color.GRAY)
        card.setCardBackgroundColor(
            MaterialColors.getColor(card, MaterialR.attr.colorSurfaceContainerLow, Color.WHITE),
        )
        card.shapeAppearanceModel = ShapeAppearanceModel
            .builder(ctx, null, 0, MaterialR.style.ShapeAppearance_Material3_Corner_Large)
            .build()
        card.clipToOutline = true
    }

    // -------------------------------------------------------------- 行内归一

    /**
     * 行内统一：
     *   · 内边距 16dp / 12dp；行高 56（只有标题）或 72（带副标题）
     *   · 图标与文字间距 16dp；副标题与标题 2dp
     *   · leading 图标 → 40dp 图标底座，目录使用分类色，其他页面跟随主题
     *   · trailing 箭头 → 24dp、`colorOnSurfaceVariant`
     *   · 文本 → `textAppearanceBodyLarge` / `BodyMedium`，不再写死 sp
     */
    private fun unifyRows(root: ViewGroup, ctx: Context) {
        walk(root) { v ->
            if (v !is LinearLayout || v.orientation != LinearLayout.HORIZONTAL) return@walk
            if (!v.isClickable && !isRowId(v)) return@walk
            if (v.getTag(R.id.setting_row_tag) == true) return@walk

            v.setPadding(
                dp(ctx, ROW_PADDING_H_DP), dp(ctx, ROW_PADDING_V_DP),
                dp(ctx, ROW_PADDING_H_DP), dp(ctx, ROW_PADDING_V_DP),
            )

            val textCol = textColumnOf(v)
            val twoLine = textCol != null && textViewCount(textCol) >= 2
            v.minimumHeight = dp(ctx, if (twoLine) ROW_MIN_HEIGHT_TWO_LINE_DP else ROW_MIN_HEIGHT_ONE_LINE_DP)

            (v.getChildAt(0) as? ImageView)?.let { restyleIcon(it, ctx) }

            // 行尾取值：文字列之后、箭头之前的直接子 TextView
            val colIndex = textCol?.let { v.indexOfChild(it) } ?: -1
            if (colIndex >= 0) {
                for (i in colIndex + 1 until v.childCount) {
                    val child = v.getChildAt(i)
                    // 只整形「取值」：id 以 btn 开头的 TextView 是行内动作（「检查」「重启」），
                    // 它们在布局里有自己的主色 / 错误色，不能被刷成取值的灰色（维护页实测）。
                    if (child is TextView && child !is android.widget.Button && !isActionText(child)) {
                        restyleTrailingValue(child, v, ctx)
                    }
                }
            }

            // trailing：最后一个无 id 的 ImageView 视为箭头
            (v.getChildAt(v.childCount - 1) as? ImageView)?.let { chevron ->
                if (chevron.id == View.NO_ID) {
                    chevron.layoutParams?.let { lp ->
                        lp.width = dp(ctx, 24)
                        lp.height = dp(ctx, 24)
                        chevron.layoutParams = lp
                    }
                    chevron.imageTintList = ColorStateList.valueOf(
                        MaterialColors.getColor(v, MaterialR.attr.colorOnSurfaceVariant, Color.GRAY),
                    )
                }
            }

            textCol?.let { col ->
                (col.getChildAt(0) as? TextView)?.let {
                    TextViewCompat.setTextAppearance(it, MaterialR.style.TextAppearance_Material3_BodyLarge)
                    it.setTextColor(MaterialColors.getColor(it, MaterialR.attr.colorOnSurface, Color.BLACK))
                }
                (col.getChildAt(1) as? TextView)?.let {
                    TextViewCompat.setTextAppearance(it, MaterialR.style.TextAppearance_Material3_BodyMedium)
                    it.setTextColor(
                        MaterialColors.getColor(it, MaterialR.attr.colorOnSurfaceVariant, Color.GRAY),
                    )
                    (it.layoutParams as? LinearLayout.LayoutParams)?.let { lp ->
                        lp.topMargin = dp(ctx, 2)
                        it.layoutParams = lp
                    }
                }
                (col.layoutParams as? LinearLayout.LayoutParams)?.let { lp ->
                    lp.marginStart = dp(ctx, ROW_ICON_GAP_DP)
                    col.layoutParams = lp
                }
            }
            v.setTag(R.id.setting_row_tag, true)
        }
    }

    /**
     * 行首图标块：40dp 圆角方块、24dp 图标、四周各 8dp 留白，圆角取 `?attr/dshIconChipRadius`。
     *
     * ## ShapeableImageView 要单独处理
     * 设置主页的图标是 ShapeableImageView + 圆形 shapeAppearanceOverlay。它会把**形状缩进
     * padding 里**再裁剪：40dp 的块减去两边 8dp，只剩一个 24dp 的圆，图标再把这个圆塞满 ——
     * 这就是主页图标「溢出底色、比二级页大一圈」的根因（模拟器截图实测）。
     * 这里把 padding 清零、改用 contentPadding 留白，并把形状换成与普通 ImageView 相同的
     * 圆角方块，主页与二级页就是同一张脸。
     */
    private fun restyleIcon(icon: ImageView, ctx: Context) {
        icon.layoutParams?.let { lp ->
            lp.width = dp(ctx, ICON_CHIP_DP)
            lp.height = dp(ctx, ICON_CHIP_DP)
            icon.layoutParams = lp
        }
        val inset = dp(ctx, ICON_CHIP_INSET_DP)
        val radius = chipRadius(ctx)
        if (icon is ShapeableImageView) {
            // 注意：ShapeableImageView 的 getPaddingXxx() 会把 contentPadding 也算进去，
            // 形状照样缩进 —— 所以 padding / contentPadding 都清零，让形状铺满 40dp，
            // 留白改由 InsetDrawable 包在图片本身上（模拟器实测 contentPadding 方案仍是 24dp 小块）。
            icon.setPadding(0, 0, 0, 0)
            icon.setContentPadding(0, 0, 0, 0)
            icon.shapeAppearanceModel = ShapeAppearanceModel.builder().setAllCornerSizes(radius).build()
            icon.drawable?.takeIf { it !is android.graphics.drawable.InsetDrawable }?.let {
                icon.setImageDrawable(android.graphics.drawable.InsetDrawable(it, inset))
            }
        } else {
            icon.setPadding(inset, inset, inset, inset)
        }
        icon.scaleType = ImageView.ScaleType.FIT_CENTER
        val category = when ((icon.parent as? View)?.id) {
            R.id.rowAppearance, R.id.rowPlugins, R.id.rowReport -> R.color.md3_tint_2 to R.color.accent_alt
            R.id.rowExt, R.id.rowPermEngine, R.id.rowPermCaps, R.id.rowUpdate,
            R.id.rowUserPrompt -> R.color.md3_tint_4 to R.color.success
            R.id.rowBackup, R.id.rowLinux, R.id.rowFilesDir -> R.color.md3_tint_5 to R.color.warning
            R.id.rowPreferNative, R.id.rowLanWeb, R.id.rowRemoteAccess, R.id.rowPeerSync,
            R.id.rowMaintenance, R.id.rowLanguage, R.id.rowA11y -> R.color.md3_tint_1 to R.color.accent
            R.id.rowAbout, R.id.rowDeveloperOptions -> R.color.md3_tint_6 to R.color.text_secondary
            else -> null
        }
        icon.background = MaterialShapeDrawable(
            ShapeAppearanceModel.builder()
                .setAllCornerSizes(radius)
                .build(),
        ).apply {
            setFillColor(
                ColorStateList.valueOf(
                    category?.let { ctx.getColor(it.first) }
                        ?: MaterialColors.getColor(ctx, MaterialR.attr.colorPrimaryContainer, Color.WHITE),
                ),
            )
        }
        icon.imageTintList = ColorStateList.valueOf(
            category?.let { ctx.getColor(it.second) }
                ?: MaterialColors.getColor(ctx, MaterialR.attr.colorOnPrimaryContainer, Color.BLACK),
        )
    }

    /** 图标块圆角：主题令牌 `?attr/dshIconChipRadius`，取不到时用 M3E Small 档。 */
    private fun chipRadius(ctx: Context): Float {
        val tv = android.util.TypedValue()
        return if (ctx.theme.resolveAttribute(R.attr.dshIconChipRadius, tv, true)) {
            tv.getDimension(ctx.resources.displayMetrics)
        } else {
            dp(ctx, ICON_CHIP_RADIUS_DP).toFloat()
        }
    }

    /**
     * 行尾取值（「深色」「竖屏」「未部署」这类）：单行、靠右、最宽占行的三分之一，过长省略。
     *
     * 不限宽时，取值会按自身长度把中间的标题/副标题列挤窄，副标题被迫折成四五行，
     * 取值和多行副标题上下对不齐（外观页「横屏模式 / 竖屏」实测）。
     */
    private fun restyleTrailingValue(value: TextView, row: LinearLayout, ctx: Context) {
        value.maxLines = 1
        value.ellipsize = android.text.TextUtils.TruncateAt.END
        value.gravity = android.view.Gravity.END or android.view.Gravity.CENTER_VERTICAL
        TextViewCompat.setTextAppearance(value, MaterialR.style.TextAppearance_Material3_BodyMedium)
        value.setTextColor(MaterialColors.getColor(value, MaterialR.attr.colorOnSurfaceVariant, Color.GRAY))
        val rowWidth = row.width.takeIf { it > 0 } ?: ctx.resources.displayMetrics.widthPixels
        value.maxWidth = rowWidth / TRAILING_MAX_FRACTION
        (value.layoutParams as? LinearLayout.LayoutParams)?.let { lp ->
            lp.marginStart = dp(ctx, 8)
            value.layoutParams = lp
        }
    }

    private fun isActionText(v: View): Boolean =
        v.id != View.NO_ID && runCatching { v.resources.getResourceEntryName(v.id) }.getOrNull()?.startsWith("btn") == true

    private fun textColumnOf(row: LinearLayout): LinearLayout? {
        for (i in 0 until row.childCount) {
            val child = row.getChildAt(i)
            if (child is LinearLayout && child.orientation == LinearLayout.VERTICAL &&
                textViewCount(child) >= 1
            ) {
                return child
            }
        }
        return null
    }

    private fun textViewCount(group: ViewGroup): Int {
        var n = 0
        for (i in 0 until group.childCount) {
            val child = group.getChildAt(i)
            if (child is TextView) n++ else if (child is ViewGroup) n += textViewCount(child)
        }
        return n
    }

    // -------------------------------------------------------------- 分区标题

    /**
     * 分区标题：`textAppearanceTitleSmall` + `colorPrimary`，上 24dp / 下 8dp。
     *
     * 识别判据不靠字号（历史页面 12/14/20sp 都有），而靠结构：
     * 「无 id、宽度 match_parent、且同层的兄弟里有 MaterialCardView」——
     * 只有页内的分组标题满足这一条，正文与卡片内文字都不会被误判。
     */
    private fun unifySectionHeaders(root: ViewGroup, ctx: Context) {
        walk(root) { v ->
            if (v !is TextView || v.id != View.NO_ID) return@walk
            val lp = v.layoutParams as? LinearLayout.LayoutParams ?: return@walk
            if (lp.width != LinearLayout.LayoutParams.MATCH_PARENT) return@walk
            val parent = v.parent as? LinearLayout ?: return@walk
            var hasCardSibling = false
            for (i in 0 until parent.childCount) {
                if (parent.getChildAt(i) is MaterialCardView) { hasCardSibling = true; break }
            }
            if (!hasCardSibling) return@walk
            // colorPrimary 是 **appcompat** 的属性（Material 只提供 colorPrimaryContainer 等
            // 容器角色）。写成 MaterialR.attr.colorPrimary 会 Unresolved reference —— CI
            // 第三轮就是这样红的，所以这里显式指向 appcompat R。
            TextViewCompat.setTextAppearance(v, MaterialR.style.TextAppearance_Material3_TitleSmall)
            v.setTextColor(MaterialColors.getColor(v, androidx.appcompat.R.attr.colorPrimary, Color.BLUE))
            lp.topMargin = dp(ctx, 24)
            lp.bottomMargin = dp(ctx, 8)
            v.layoutParams = lp
        }
    }

    // -------------------------------------------------------------- 开关

    private fun unifySwitches(root: ViewGroup, ctx: Context) {
        walk(root) { v ->
            if (v is MaterialSwitch) {
                (v.layoutParams as? LinearLayout.LayoutParams)?.let { lp ->
                    lp.marginStart = dp(ctx, 8)
                    v.layoutParams = lp
                }
            }
        }
    }


    // -------------------------------------------------- 外部调用方的安全入口

    /**
     * 找一行所在的**分组容器**（垂直 LinearLayout）。
     *
     * 为什么外部代码不能再写 `row.parent as LinearLayout`：整形之后每一行都被包进
     * 一张行卡（MaterialCardView = FrameLayout 系），parent 已经不是 LinearLayout，
     * 那个 cast 会直接抛 ClassCastException（真机实测：打开设置页即崩，
     * SettingsActivity 的语言行就是这一处）。
     *
     * 返回规则：
     *   · 已分段：行 → 行卡(MaterialCardView) → 分组容器，取后者；
     *   · 未分段：行的 parent 本身就是容器，直接用。
     * 一路向上找「垂直排列的 LinearLayout」，找不到返回 null（调用方必须容忍）。
     */
    /**
     * 行的「可用 / 前置条件未满足」两态：不满足时图标、文字、箭头一起降到 38% 不透明度
     * （M3 的禁用态取值），但行**仍可点** —— 点了由页面弹窗说明缺什么、给出去处理的入口。
     * 取代原来「行看着正常、点了才弹一句 Toast」的做法（设置页核查）。
     */
    fun setRowAvailable(row: View?, available: Boolean) {
        val group = row as? ViewGroup ?: return
        val alpha = if (available) 1f else DISABLED_ALPHA
        for (i in 0 until group.childCount) group.getChildAt(i).alpha = alpha
        androidx.core.view.ViewCompat.setStateDescription(
            row, if (available) null else row.context.getString(R.string.setting_row_unavailable),
        )
    }

    fun rowContainer(row: View): LinearLayout? {
        var p: View? = row.parent as? View
        while (p != null) {
            if (p is LinearLayout && p.orientation == LinearLayout.VERTICAL) return p
            p = p.parent as? View
        }
        return null
    }

    /**
     * 在分组容器里「紧跟这一行」的位置插入一个 View（行内展开面板用）。
     *
     * 已分段时行被行卡包住，面板若插进行卡的 FrameLayout 会与行重叠；
     * 所以锚点取行卡（容器 → 行卡的下一层就是这张卡），保证面板落在两张卡之间、
     * 与行的圆角/间隙保持一致。
     */
    fun insertBelow(row: View, panel: View) {
        val container = rowContainer(row) ?: return
        val anchor = anchorOf(row, container)
        val index = container.indexOfChild(anchor)
        container.addView(
            panel,
            if (index >= 0) index + 1 else container.childCount,
            container.rowParams(),
        )
    }

    /** 已经被整形过的行，其「容器里的直接子节点」是行卡；否则就是行本身。 */
    fun anchorOf(row: View, container: LinearLayout): View {
        var v: View = row
        while (true) {
            val parent = v.parent as? View ?: return v
            if (parent === container) return v
            v = parent
        }
    }

    /**
     * 给行设置宽高。**必须按 parent 的类型生成 LayoutParams**：
     * 已分段时 parent 是 FrameLayout 系的 MaterialCardView，若塞进
     * LinearLayout.LayoutParams，FrameLayout.onMeasure 的强转会抛 CCE。
     */
    fun setRowSize(row: View, width: Int, height: Int) {
        val parent = row.parent as? ViewGroup ?: return
        row.layoutParams = containerParamsFor(parent, width, height)
    }

    private fun ViewGroup.rowParams(): ViewGroup.LayoutParams =
        containerParamsFor(this, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)

    private fun containerParamsFor(parent: ViewGroup, width: Int, height: Int): ViewGroup.LayoutParams =
        when (parent) {
            is LinearLayout -> LinearLayout.LayoutParams(width, height)
            is android.widget.FrameLayout -> android.widget.FrameLayout.LayoutParams(width, height)
            else -> ViewGroup.LayoutParams(width, height)
        }

    // -------------------------------------------------------------- 工具

    private fun isRowId(view: View): Boolean =
        view.id != View.NO_ID &&
            runCatching { view.resources.getResourceEntryName(view.id).startsWith("row") }
                .getOrDefault(false)

    private fun walk(group: ViewGroup, visit: (View) -> Unit) {
        for (i in 0 until group.childCount) {
            val child = group.getChildAt(i)
            visit(child)
            if (child is ViewGroup) walk(child, visit)
        }
    }

    private fun dp(ctx: Context, value: Int): Int =
        (value * ctx.resources.displayMetrics.density).toInt()
}
