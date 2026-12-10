package app.dsh.mobile.ui

import android.content.Context
import android.util.AttributeSet
import android.view.View
import android.view.ViewGroup

/**
 * 弹窗底部的按钮行：放得下就横排靠右（主按钮在最右），放不下就竖排铺满宽度（主按钮在最上）。
 *
 * 为什么不用 LinearLayout：横排放不下时 LinearLayout 只会把按钮压扁、文字截断，
 * 「GET FULL PACKAGE INSTEAD」这种长按钮在旧弹窗里就是这么挤成两行的。
 * 这里先按自然宽度量一遍，总宽超出才整体换成竖排，两种排法各自对称。
 *
 * 子 View 的添加顺序 = 横排时从左到右的顺序；调用方把主按钮放在最后。
 */
class DshActionRow @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
) : ViewGroup(context, attrs) {

    /** 按钮之间的间距（横排是水平间距，竖排是垂直间距）。 */
    var gap: Int = 0
        set(value) {
            field = value
            requestLayout()
        }

    private var stacked = false

    private fun visibleChildren(): List<View> =
        (0 until childCount).map { getChildAt(it) }.filter { it.visibility != GONE }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val available = MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight
        val kids = visibleChildren()
        val loose = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        kids.forEach { it.measure(loose, loose) }
        val rowWidth = kids.sumOf { it.measuredWidth } + gap * (kids.size - 1).coerceAtLeast(0)
        stacked = rowWidth > available

        val height = if (stacked) {
            val exact = MeasureSpec.makeMeasureSpec(available.coerceAtLeast(0), MeasureSpec.EXACTLY)
            kids.forEach { it.measure(exact, loose) }
            kids.sumOf { it.measuredHeight } + gap * (kids.size - 1).coerceAtLeast(0)
        } else {
            kids.maxOfOrNull { it.measuredHeight } ?: 0
        }
        setMeasuredDimension(
            MeasureSpec.getSize(widthMeasureSpec),
            resolveSize(height + paddingTop + paddingBottom, heightMeasureSpec),
        )
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val kids = visibleChildren()
        if (stacked) {
            // 竖排：主按钮（最后添加的）放最上面，拇指最先够到
            var y = paddingTop
            kids.asReversed().forEach { v ->
                v.layout(paddingLeft, y, paddingLeft + v.measuredWidth, y + v.measuredHeight)
                y += v.measuredHeight + gap
            }
            return
        }
        // 横排：整体靠行尾；RTL 语言下行尾在左边，顺序同步镜像
        val rtl = layoutDirection == LAYOUT_DIRECTION_RTL
        val rowHeight = measuredHeight - paddingTop - paddingBottom
        if (rtl) {
            var x = paddingLeft
            kids.asReversed().forEach { v ->
                val top = paddingTop + (rowHeight - v.measuredHeight) / 2
                v.layout(x, top, x + v.measuredWidth, top + v.measuredHeight)
                x += v.measuredWidth + gap
            }
        } else {
            var x = width - paddingRight
            kids.asReversed().forEach { v ->
                val top = paddingTop + (rowHeight - v.measuredHeight) / 2
                v.layout(x - v.measuredWidth, top, x, top + v.measuredHeight)
                x -= v.measuredWidth + gap
            }
        }
    }
}
