package app.dsh.mobile.ui

import android.content.Context
import android.util.AttributeSet
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ScrollView
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 把唯一的子视图整体缩小到一屏装得下（最多缩到 [MIN_SCALE]），给新手引导这类
 * 「一页讲完」的页面用。
 *
 * 为什么需要：真机把系统「显示大小」或字体调大后，同一页在模拟器一屏放得下，
 * 到了真机就要上下滑。这里先按原尺寸量内容；放不下时按比例整体缩小 —— 字、间距、
 * 图标一起缩，相当于只对这一页把显示大小调小一档；排版宽度按缩放后的逻辑宽度
 * 重新计算，视觉上仍铺满整宽。缩到下限仍放不下时，剩余部分照常滚动。
 * 内容变化（例如展开密钥面板）会触发重新测量，自动重新适配。
 *
 * 点按、读屏都跟着缩放后的位置走（缩放用的是视图自身的变换矩阵）。
 *
 * 两种放法：
 * - 作为 `fillViewport` ScrollView 的唯一子视图：放得下时与 fillViewport 一样撑满一屏
 *   （封面靠它把内容放在屏幕中部）；
 * - 放在 FrameLayout 里（宽高 match_parent）：放得下时按子视图的 layout_gravity 摆放。
 */
class FitScaleLayout @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
) : FrameLayout(context, attrs) {

    /** 当前缩放比例：1 表示原尺寸。 */
    var scale = 1f
        private set

    private val content: View?
        get() = if (childCount > 0) getChildAt(0).takeIf { it.visibility != View.GONE } else null

    private val inFillScroll: Boolean
        get() = (parent as? ScrollView)?.isFillViewport == true

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val child = content
        if (child == null) {
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            return
        }
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val heightMode = MeasureSpec.getMode(heightMeasureSpec)
        if (heightMode == MeasureSpec.UNSPECIFIED) {
            val natural = measureAt(child, width, 1f)
            scale = 1f
            // 在 fillViewport 的 ScrollView 里先报 0 高：ScrollView 随后会用一屏的
            // 确切高度再量一次，这时才知道能放多高。
            setMeasuredDimension(width, if (inFillScroll) 0 else natural)
            return
        }
        val room = MeasureSpec.getSize(heightMeasureSpec)
        var s = 1f
        var natural = measureAt(child, width, s)
        if (room > 0 && natural > room) {
            s = (room.toFloat() / natural).coerceIn(MIN_SCALE, 1f)
            natural = measureAt(child, width, s)
            // 变宽之后行数通常只少不多；万一仍超出（且没到下限），再按实际收一次
            if (natural * s > room && s > MIN_SCALE) {
                s = (room.toFloat() / natural).coerceIn(MIN_SCALE, s)
                natural = measureAt(child, width, s)
            }
        }
        scale = s
        val visual = ceil(natural * s).toInt()
        if (s == 1f && inFillScroll && natural < room) {
            // 与 fillViewport 一致：内容列撑满一屏
            val lp = child.layoutParams as FrameLayout.LayoutParams
            child.measure(
                MeasureSpec.makeMeasureSpec(child.measuredWidth, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(
                    max(0, room - lp.topMargin - lp.bottomMargin),
                    MeasureSpec.EXACTLY,
                ),
            )
        }
        val height = when {
            // 缩到下限仍放不下：报实际高度，让外层 ScrollView 滚动余下部分
            inFillScroll -> max(room, visual)
            heightMode == MeasureSpec.AT_MOST -> min(room, visual)
            else -> room
        }
        setMeasuredDimension(width, height)
    }

    /** 以缩放 [s] 量子视图：排版宽度是可用宽度 / s，高度不限。返回含外边距的高度。 */
    private fun measureAt(child: View, width: Int, s: Float): Int {
        val lp = child.layoutParams as FrameLayout.LayoutParams
        val avail = max(0, (width / s).roundToInt() - lp.leftMargin - lp.rightMargin)
        val widthSpec = if (lp.width == ViewGroup.LayoutParams.WRAP_CONTENT) {
            MeasureSpec.makeMeasureSpec(avail, MeasureSpec.AT_MOST)
        } else {
            MeasureSpec.makeMeasureSpec(avail, MeasureSpec.EXACTLY)
        }
        child.measure(widthSpec, MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
        return child.measuredHeight + lp.topMargin + lp.bottomMargin
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val child = content ?: return
        val lp = child.layoutParams as FrameLayout.LayoutParams
        val s = scale
        val boxW = right - left
        val boxH = bottom - top
        val visualW = (child.measuredWidth + lp.leftMargin + lp.rightMargin) * s
        val visualH = (child.measuredHeight + lp.topMargin + lp.bottomMargin) * s
        val gravity = if (lp.gravity == FrameLayout.LayoutParams.UNSPECIFIED_GRAVITY) Gravity.TOP or Gravity.START else lp.gravity
        val dx = when (Gravity.getAbsoluteGravity(gravity, layoutDirection) and Gravity.HORIZONTAL_GRAVITY_MASK) {
            Gravity.CENTER_HORIZONTAL -> (boxW - visualW) / 2f
            Gravity.RIGHT -> boxW - visualW
            else -> 0f
        }.coerceAtLeast(0f)
        val dy = when (gravity and Gravity.VERTICAL_GRAVITY_MASK) {
            Gravity.CENTER_VERTICAL -> (boxH - visualH) / 2f
            Gravity.BOTTOM -> boxH - visualH
            else -> 0f
        }.coerceAtLeast(0f)
        val x = (dx + lp.leftMargin * s).roundToInt()
        val y = (dy + lp.topMargin * s).roundToInt()
        child.layout(x, y, x + child.measuredWidth, y + child.measuredHeight)
        child.pivotX = 0f
        child.pivotY = 0f
        child.scaleX = s
        child.scaleY = s
    }

    companion object {
        /** 最多缩到 80%：再小正文就不好读了，余下的交给滚动。 */
        const val MIN_SCALE = 0.8f
    }
}
