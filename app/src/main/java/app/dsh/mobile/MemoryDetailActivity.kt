package app.dsh.mobile

import android.graphics.BitmapFactory
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject
import java.net.URLEncoder
import java.util.concurrent.Executors

/**
 * 记忆详情（M8）：逐步列出 action / targetText，底部四个动作键。
 *
 * ## 四个键各自打哪个端点
 * - 标注 → POST /memory/v2/label {id,intent,title}：把派生签名换成一句人话，
 *   换完才能被语义检索到（自动学习只能给 `pkg: 首步 -> 末步` 这种替身）。
 * - 删除 → POST /memory/v2/delete?id=
 * - 禁用/启用 → POST /memory/v2/state {id,state}：disabled 是**负样本**，
 *   重放永远拒绝它（MemoryReplay.Reason.DISABLED），不是"暂时不看"。
 * - 试跑 → POST /memory/run {id}：真在屏幕上点一遍，逐条回 status
 *   （ok / anchor-mismatch / verify-failed / skipped / blocked）。成功 hits++、
 *   真失效 misses++，所以这一键同时是「校正统计口径」的手动入口。
 *
 * ## 为什么详情是独立 Activity
 * 与列表页同样的理由（见 MemoryPanelActivity 头注释）：项目内页面一律 Activity；
 * 且试跑要占用整屏几十秒并会真的操作界面，塞进对话框很难看清每步 status。
 */
class MemoryDetailActivity : ThemedActivity() {

    /** 属于设置体系：启用「设置页背景图」。 */
    override val usesSettingsBackground: Boolean get() = true

    private lateinit var txtTitle: TextView
    private lateinit var txtSub: TextView
    private lateinit var txtState: TextView
    private lateinit var boxSteps: LinearLayout
    private lateinit var txtRun: TextView
    private lateinit var btnToggle: TextView
    private lateinit var btnTry: TextView
    private lateinit var imgStrip: android.widget.ImageView
    private lateinit var scrollShots: android.widget.HorizontalScrollView
    private lateinit var txtShotsTitle: TextView
    private lateinit var txtShotsHint: TextView

    /** 拼图位图：点开大图时复用，避免再解码一次（一张 1000px 宽的图解码要几十毫秒）。 */
    private var stripBmp: android.graphics.Bitmap? = null

    private val io = Executors.newSingleThreadExecutor { r ->
        Thread(r, "mem-detail-io").apply { isDaemon = true }
    }
    private val ui = Handler(Looper.getMainLooper())

    private var memId = ""
    private var state = MemoryEntryAdapter.STATE_ACTIVE
    private var pending = false
    private var pkg = ""
    private var steps = 0
    private var hits = 0
    private var misses = 0
    private var intentText = ""

    /** 试跑正在跑：防止连点把同一条记忆并行点两遍。 */
    private var running = false

    /**
     * 跟随 App 内的语言设置。
     *
     * 为什么必须重写：ThemedActivity 只包了主题，语言包装在 SettingsActivity 里是**单独**做的。
     * 新页面不重写就会退回系统语言 —— 实测：设备系统语言英文、App 内设成葡萄牙语时，
     * 设置页是葡语、这个面板整页英文，看起来像没翻译。
     */
    override fun attachBaseContext(newBase: android.content.Context) {
        super.attachBaseContext(LocaleHelper.wrap(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_memory_detail)

        memId = intent?.getStringExtra(EXTRA_ID).orEmpty()

        txtTitle = findViewById(R.id.txtMemDetailTitle)
        txtSub = findViewById(R.id.txtMemDetailSub)
        txtState = findViewById(R.id.txtMemDetailState)
        boxSteps = findViewById(R.id.boxMemSteps)
        txtRun = findViewById(R.id.txtMemRunResult)
        btnToggle = findViewById(R.id.btnMemToggle)
        btnTry = findViewById(R.id.btnMemTry)
        imgStrip = findViewById(R.id.imgMemStrip)
        scrollShots = findViewById(R.id.scrollMemShots)
        txtShotsTitle = findViewById(R.id.txtMemShotsTitle)
        txtShotsHint = findViewById(R.id.txtMemShotsHint)
        // 点拼图弹大图：手机竖屏下 140dp 高只够看布局骨架，读文字得放大。
        imgStrip.setOnClickListener { showStripLarge() }

        findViewById<com.google.android.material.appbar.MaterialToolbar>(R.id.toolbar)
            .setNavigationOnClickListener { finish() }
        findViewById<View>(R.id.btnMemLabel).setOnClickListener { showLabelDialog() }
        findViewById<View>(R.id.btnMemDelete).setOnClickListener { confirmDelete() }
        btnToggle.setOnClickListener { toggleState() }
        btnTry.setOnClickListener {
            app.dsh.mobile.ui.DshDialog(this@MemoryDetailActivity)
                .message(R.string.fb_confirm_run)
                .negative(R.string.action_cancel)
                .positive(R.string.mem_btn_try) { tryRun() }
                .show()
        }

        if (memId.isBlank()) {
            // 正常入口不会走到这里；留个明确的出口而不是白屏。
            toast(getString(R.string.mem_load_failed))
            finish()
            return
        }
        load()
    }

    override fun onResume() {
        super.onResume()
        StatusOverlay.dismissPastActionForMemory()
    }

    override fun onDestroy() {
        super.onDestroy()
        stripBmp?.recycle()
        stripBmp = null
        // shutdown() 而不是 shutdownNow()：试跑可能正在桥上逐步点击，
        // 打断它只会让这次重放的结果丢失，而服务端照样会跑完。
        io.shutdown()
    }

    // ==================== 读取 ====================

    private fun load() {
        submit {
            val r = MemoryBridge.get("/memory/v2/get?id=" + enc(memId))
            // 拼图在这里解码：一张约 1000×900 的 WebP 解码要几十毫秒，
            // 放到 UI 线程会让打开详情页卡一下（用户对「点进去卡住」特别敏感）。
            val bmp = decodeStrip(r.json?.optString("strip").orEmpty())
            ui.post {
                render(r)
                showStrip(bmp)
            }
        }
    }

    /**
     * 解码拼图，目标宽度约两屏（≈1900px）就够放大看字了。
     *
     * 用 inSampleSize 逐级减半而不是 decode 完再缩：原图若被设成 4 列 × 200px 的
     * 高密度屏版本（可能 1600px 宽），先全解再缩会多占十几 MB 瞬时内存。
     */
    private fun decodeStrip(path: String): android.graphics.Bitmap? {
        if (path.isBlank()) return null
        val f = java.io.File(path)
        if (!f.isFile) return null
        return runCatching {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            var sample = 1
            var w = bounds.outWidth.coerceAtLeast(1)
            while (w / (sample * 2) >= 1900) sample *= 2
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            BitmapFactory.decodeFile(path, opts)
        }.getOrNull()
    }

    /** 有图就显示，没图就把整块藏起来（避免留一条空标题让用户以为坏了）。 */
    private fun showStrip(bmp: android.graphics.Bitmap?) {
        stripBmp?.recycle()
        stripBmp = bmp
        val has = bmp != null
        txtShotsTitle.visibility = if (has) View.VISIBLE else View.GONE
        scrollShots.visibility = if (has) View.VISIBLE else View.GONE
        txtShotsHint.visibility = if (has) View.VISIBLE else View.GONE
        if (has) {
            imgStrip.setImageBitmap(bmp)
            // 记住原始宽高比，弹大图时按同比例放大，不然会被 fitCenter 拉变形
            imgStrip.tag = bmp!!.width.toFloat() / bmp.height.coerceAtLeast(1).toFloat()
        } else {
            imgStrip.setImageDrawable(null)
        }
    }

    /**
     * 弹大图。
     *
     * 为什么是 Dialog 里的横向滚动、而不是「打开系统图库」：这条记忆的图与
     * filesDir 里其它文件一样是私有的，交给外部看图应用等于把记忆内容外泄
     * （而且有些机型根本没有图库应用可以接 file://）。
     */
    private fun showStripLarge() {
        val bmp = stripBmp ?: return
        val density = resources.displayMetrics.density
        val view = android.widget.HorizontalScrollView(this).apply {
            setBackgroundColor(0xFF101014.toInt())
            val iv = android.widget.ImageView(context).apply {
                setImageBitmap(bmp)
                adjustViewBounds = true
                scaleType = android.widget.ImageView.ScaleType.FIT_CENTER
                layoutParams = android.widget.FrameLayout.LayoutParams(
                    android.widget.FrameLayout.LayoutParams.WRAP_CONTENT,
                    (320 * density).toInt(),
                )
            }
            addView(iv)
        }
        app.dsh.mobile.ui.DshDialog(this)
            .title(R.string.mem_shots_title)
            .body(view)
            .positive(R.string.ob_got_it)
            .show()
    }

    private fun render(reply: MemoryBridge.Reply) {
        val o = reply.json
        if (!reply.ok || o == null) {
            txtTitle.text = getString(R.string.mem_load_failed)
            toast(getString(R.string.mem_offline))
            return
        }
        intentText = o.optString("intent")
        pkg = o.optString("pkg")
        state = o.optString("state", MemoryEntryAdapter.STATE_ACTIVE)
        pending = o.optBoolean("pending", false)
        hits = o.optInt("hits", 0)
        misses = o.optInt("misses", 0)

        val arr = o.optJSONArray("steps")
        steps = arr?.length() ?: 0
        txtTitle.text = o.optString("title").ifBlank { intentText }
        txtSub.text = buildString {
            append(pkg).appendLine().append(ReplayUi.stats(this@MemoryDetailActivity, steps, hits))
            val last = o.optLong("lastUsed")
            if (last > 0) appendLine().append(getString(R.string.fb_last, ReplayUi.relativeTime(this@MemoryDetailActivity, last)))
            val failure = o.optString("lastFailure")
            if (failure.isNotEmpty()) {
                appendLine().append(getString(ReplayUi.reason(failure)))
                val at = o.optLong("lastFailureAt")
                if (at > 0) append(" · ").append(ReplayUi.relativeTime(this@MemoryDetailActivity, at))
            }
        }
        btnTry.isEnabled = !running && steps > 0 && state != MemoryEntryAdapter.STATE_DISABLED
        val versions = o.optJSONArray("versions")
        val history = findViewById<TextView>(R.id.btnMemRestore)
        history.visibility = if (versions != null && versions.length() > 0) View.VISIBLE else View.GONE
        history.setOnClickListener { if (versions != null) showHistory(versions) }
        MemoryEntryAdapter.applyBadge(this, txtState, state, pending)
        btnToggle.text = getString(
            if (state == MemoryEntryAdapter.STATE_DISABLED) R.string.mem_btn_enable
            else R.string.mem_btn_disable,
        )

        boxSteps.removeAllViews()
        if (arr == null || arr.length() == 0) {
            boxSteps.addView(stepLine(getString(R.string.mem_steps_empty), false))
            return
        }
        for (i in 0 until arr.length()) {
            val s = arr.optJSONObject(i) ?: continue
            val action = s.optString("action")
            val target = s.optString("targetText").ifBlank {
                getString(R.string.mem_step_no_target)
            }
            val line = getString(ReplayUi.action(action)) + " · " + target
            val row = stepLine(getString(R.string.mem_step_line, i + 1, line), true)
            if (action in setOf("tap", "tap_text") && s.optString("targetViewId").isBlank() && s.optString("targetText").isNotBlank()) {
                row.minHeight = dp(48)
                row.gravity = android.view.Gravity.CENTER_VERTICAL
                row.setCompoundDrawablesRelativeWithIntrinsicBounds(0, 0, android.R.drawable.ic_menu_edit, 0)
                row.setOnClickListener { editTarget(i, target) }
            }
            boxSteps.addView(row)
        }
    }

    private fun editTarget(index: Int, current: String) {
        val input = EditText(this).apply { setSingleLine(); setText(current); selectAll() }
        app.dsh.mobile.ui.DshDialog(this@MemoryDetailActivity)
            .title(R.string.fb_edit)
            .body(input)
            .negative(R.string.action_cancel)
            .positive(R.string.action_save) {
                val text = input.text.toString().trim()
                if (text.isNotBlank() && text != current) changePath("patch", JSONObject().put("step", index).put("targetText", text))
            }
            .show()
    }

    private fun showHistory(versions: org.json.JSONArray) {
        val items = (versions.length() - 1 downTo 0).mapNotNull { versions.optJSONObject(it) }.distinctBy { it.optInt("rev") }
        val labels = items.map { "v" + it.optInt("rev") + " · " + java.text.DateFormat.getDateTimeInstance().format(java.util.Date(it.optLong("at"))) }
        app.dsh.mobile.ui.DshDialog(this@MemoryDetailActivity)
            .title(R.string.fb_rollback)
            .choices(labels, -1) { pos ->
                val rev = items[pos].optInt("rev")
                app.dsh.mobile.ui.DshDialog(this@MemoryDetailActivity)
                    .message(getString(R.string.fb_confirm_restore, rev))
                    .negative(R.string.action_cancel)
                    .positive(R.string.fb_rollback) { changePath("rollback", JSONObject().put("rev", rev)) }
                    .show()
            }
            .show()
    }

    private fun changePath(op: String, body: JSONObject) {
        if (running) return
        submit {
            val reply = MemoryBridge.post("/memory/v2/" + op, body.put("id", memId).toString())
            ui.post {
                if (reply.ok) { txtRun.visibility = View.GONE; load() }
                else toast(getString(R.string.fb_save_fail))
            }
        }
    }

    private fun stepLine(text: String, primary: Boolean): TextView = TextView(this).apply {
        this.text = text
        setTextAppearance(
            if (primary) com.google.android.material.R.style.TextAppearance_Material3_BodyMedium
            else com.google.android.material.R.style.TextAppearance_Material3_BodySmall,
        )
        val attr = if (primary) com.google.android.material.R.attr.colorOnSurface
        else com.google.android.material.R.attr.colorOnSurfaceVariant
        val color = android.util.TypedValue()
        if (theme.resolveAttribute(attr, color, true)) {
            setTextColor(if (color.resourceId != 0) getColor(color.resourceId) else color.data)
        }
        setPadding(0, dp(6), 0, dp(6))
    }

    // ==================== 标注 ====================

    private fun showLabelDialog() {
        val input = EditText(this).apply {
            setText(intentText)
            hint = getString(R.string.mem_label_title)
            setSingleLine(true)
            setSelection(text.length)
        }
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(12), dp(24), dp(4))
            addView(input)
        }
        app.dsh.mobile.ui.DshDialog(this@MemoryDetailActivity)
            .title(R.string.mem_btn_label)
            .body(box)
            .positive(R.string.action_save) {
                val next = input.text.toString().trim()
                if (next.isBlank()) {
                    toast(getString(R.string.mem_label_empty))
                } else {
                    commitLabel(next)
                }
            }
            .negative(R.string.action_cancel)
            .show()
    }

    private fun commitLabel(nextIntent: String) {
        submit {
            val body = JSONObject()
                .put("id", memId)
                .put("intent", nextIntent)
                // title 跟 intent 同步更新：列表标题优先取 title，留着旧标题等于没改。
                .put("title", nextIntent)
                .toString()
            val r = MemoryBridge.post("/memory/v2/label", body)
            ui.post {
                toast(
                    if (r.ok) getString(R.string.mem_label_saved)
                    else getString(R.string.mem_offline)
                )
                if (r.ok) load()
            }
        }
    }

    // ==================== 删除 ====================

    private fun confirmDelete() {
        val name = txtTitle.text.toString()
        app.dsh.mobile.ui.DshDialog(this)
            .title(R.string.mem_delete_title)
            .message(getString(R.string.mem_delete_msg, name))
            .positive(R.string.mem_btn_delete, destructive = true) { deleteNow() }
            .negative(R.string.action_cancel)
            .show()
    }

    private fun deleteNow() {
        submit {
            val r = MemoryBridge.post("/memory/v2/delete?id=" + enc(memId), "")
            ui.post {
                if (r.ok) {
                    toast(getString(R.string.mem_delete_ok))
                    finish()
                } else {
                    toast(
                        if (r.unreachable) getString(R.string.mem_offline)
                        else getString(R.string.mem_delete_failed)
                    )
                }
            }
        }
    }

    // ==================== 禁用 / 启用 ====================

    private fun toggleState() {
        val next = if (state == MemoryEntryAdapter.STATE_DISABLED) {
            MemoryEntryAdapter.STATE_ACTIVE
        } else {
            MemoryEntryAdapter.STATE_DISABLED
        }
        submit {
            val body = JSONObject().put("id", memId).put("state", next).toString()
            val r = MemoryBridge.post("/memory/v2/state", body)
            ui.post {
                if (r.ok) {
                    toast(
                        getString(
                            R.string.mem_state_saved,
                            getString(
                                if (next == MemoryEntryAdapter.STATE_DISABLED) {
                                    R.string.mem_badge_disabled
                                } else {
                                    R.string.mem_badge_active
                                },
                            ),
                        ),
                    )
                    load()
                } else {
                    toast(
                        if (r.unreachable) getString(R.string.mem_offline)
                        else getString(R.string.mem_state_failed)
                    )
                }
            }
        }
    }

    // ==================== 试跑（重放） ====================

    private fun tryRun() {
        if (running) return
        running = true
        txtRun.visibility = View.VISIBLE
        btnTry.isEnabled = false
        txtRun.setOnClickListener(null)
        txtRun.text = getString(R.string.fb_running)
        submit {
            // 重放要逐步点击 + 每步后置校验，几十秒是正常量级，读超时给足。
            val body = JSONObject().put("id", memId).toString()
            val r = MemoryBridge.post("/memory/run", body, 120_000)
            ui.post {
                running = false
                btnTry.isEnabled = state != MemoryEntryAdapter.STATE_DISABLED
                showRun(r)
                txtRun.visibility = View.VISIBLE
                // 命中/失败计数被重放改写过，重新读一次才与统计口径一致。
                load()
            }
        }
    }

    private fun showRun(r: MemoryBridge.Reply) {
        val o = r.json
        val message = when {
            r.unreachable -> R.string.fb_unknown
            r.code == 503 -> R.string.mem_run_no_service
            r.code == 409 -> R.string.fb_busy
            r.code !in 200..299 -> R.string.fb_failed
            o == null -> R.string.fb_unknown
            else -> ReplayUi.summary(o)
        }
        val failed = o?.optInt("failedAt", -1) ?: -1
        val summary = if (failed >= 0) getString(R.string.fb_failure_at, failed + 1, getString(message)) else getString(message)
        txtRun.text = summary
        val results = o?.optJSONArray("steps") ?: return
        if (results.length() == 0) return
        val details = (0 until results.length()).mapNotNull { i ->
            val step = results.optJSONObject(i) ?: return@mapNotNull null
            val status = when (step.optString("status")) {
                "ok" -> R.string.fb_done
                "skipped" -> R.string.fb_skip
                "blocked" -> R.string.fb_not_run
                else -> ReplayUi.reason(step.optString("status"))
            }
            getString(R.string.mem_run_line, i + 1, getString(ReplayUi.action(step.optString("action"))), getString(status))
        }
        txtRun.text = summary + " · " + getString(R.string.fb_detail) + " ›"
        txtRun.setOnClickListener { app.dsh.mobile.ui.DshDialog(this@MemoryDetailActivity)
            .title(summary)
            .message(details.joinToString("\n"))
            .positive(R.string.ob_got_it)
            .show() }
    }

    // ==================== 小工具 ====================

    private fun enc(s: String): String = URLEncoder.encode(s, "UTF-8")

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    /** 提交后台任务；Activity 已销毁（executor 关停）时静默丢弃，不抛 RejectedExecutionException。 */
    private fun submit(task: () -> Unit) {
        if (io.isShutdown) return
        runCatching { io.execute(task) }
    }

    private fun toast(s: String) = notice(s)

    companion object {
        /** 记忆 id（GET /memory/v2/list 的 entries[].id）。 */
        const val EXTRA_ID = "id"
    }
}
