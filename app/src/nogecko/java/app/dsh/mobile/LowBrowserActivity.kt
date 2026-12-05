package app.dsh.mobile

import android.app.Activity
import android.os.Bundle
import android.widget.TextView

/**
 * 标准包里的占位实现。
 *
 * AndroidManifest 无条件声明了 LowBrowserActivity（这样切换 -PwithGecko 时不用改清单），
 * 但标准包没有 GeckoView 依赖，所以这里放一个同名空壳：被误启动时明确告诉用户
 * 「这个包不含内置内核」，而不是 NoClassDefFoundError 崩掉。
 */
class LowBrowserActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(
            TextView(this).apply {
                text = getString(R.string.low_browser_unavailable)
                setPadding(48, 96, 48, 48)
            },
        )
    }
}
