package app.dsh.mobile.ui

import android.content.Context
import android.util.AttributeSet
import android.view.View
import android.view.ViewGroup

/**
 * 居中的流式布局：子 View 按顺序排，一行放不下就换行，**每一行各自水平居中**。
 *
 * 为什么不用 ChipGroup：它的多行是靠左流式排，完成页的胶囊第二行会歪到一边；
 * 改成单行 + 横向滚动又会在德语、俄语这类长文案下把第三个胶囊截掉（模拟器实测）。
 */
class CenteredFlowLayout @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
) : ViewGroup(context, attrs) {

    /** 同一行内子 View 的水平间距。 */
    var hGap: Int = 0
        set(value) {
            field = value
            requestLayout()
        }

    /** 行与行之间的垂直间距。 */
    var vGap: Int = 0
        set(value) {
            field = value
            requestLayout()
        }

    /** 每一行的子 View 下标区间与行宽、行高，onMeasure 算好给 onLayout 用。 */
    private class Row(val from: Int, val to: Int, val width: Int, val height: Int)

    private val rows = ArrayList<Row>()

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val maxWidth = MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight
        val childSpec = MeasureSpec.makeMeasureSpec(maxWidth.coerceAtLeast(0), MeasureSpec.AT_MOST)
        rows.clear()
        var start = 0
        var rowWidth = 0
        var rowHeight = 0
        var widest = 0
        for (i in 0 until childCount) {
            val c = getChildAt(i)
            if (c.visibility == View.GONE) continue
            c.measure(childSpec, MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
            val add = if (rowWidth == 0) c.measuredWidth else hGap + c.measuredWidth
            if (rowWidth > 0 && rowWidth + add > maxWidth) {
                rows.add(Row(start, i, rowWidth, rowHeight))
                widest = maxOf(widest, rowWidth)
                start = i
                rowWidth = c.measuredWidth
                rowHeight = c.measuredHeight
            } else {
                rowWidth += add
                rowHeight = maxOf(rowHeight, c.measuredHeight)
            }
        }
        if (rowWidth > 0) {
            rows.add(Row(start, childCount, rowWidth, rowHeight))
            widest = maxOf(widest, rowWidth)
        }
        val height = rows.sumOf { it.height } + vGap * (rows.size - 1).coerceAtLeast(0)
        val wMode = MeasureSpec.getMode(widthMeasureSpec)
        val width = if (wMode == MeasureSpec.EXACTLY) MeasureSpec.getSize(widthMeasureSpec)
        else widest + paddingLeft + paddingRight
        setMeasuredDimension(width, resolveSize(height + paddingTop + paddingBottom, heightMeasureSpec))
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val inner = width - paddingLeft - paddingRight
        var y = paddingTop
        rows.forEach { row ->
            var x = paddingLeft + (inner - row.width) / 2
            for (i in row.from until row.to) {
                val c = getChildAt(i)
                if (c.visibility == View.GONE) continue
                val top = y + (row.height - c.measuredHeight) / 2
                c.layout(x, top, x + c.measuredWidth, top + c.measuredHeight)
                x += c.measuredWidth + hGap
            }
            y += row.height + vGap
        }
    }
}
