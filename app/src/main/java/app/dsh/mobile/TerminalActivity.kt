package app.dsh.mobile

import android.annotation.SuppressLint
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.text.InputType
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.TextView
import android.widget.Toast
import app.dsh.mobile.engine.EngineConfig
import app.dsh.mobile.engine.LocalPorts
import app.dsh.mobile.engine.TerminalKeys
import app.dsh.mobile.engine.TerminalKeys.Action
import app.dsh.mobile.engine.TerminalKeys.ExtraKey
import app.dsh.mobile.engine.TerminalKeys.Latch
import app.dsh.mobile.engine.TerminalKeys.Modifier
import app.dsh.mobile.engine.TerminalKeys.QuickCommands
import app.dsh.mobile.engine.TerminalPtySession
import com.termux.terminal.TerminalSession
import com.termux.view.TerminalView
import com.termux.view.TerminalViewClient
import java.util.EnumMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 真 PTY 终端页（对齐 DSHA 的 `PtyTerminalFragment`）。
 *
 * 复用 Termux 拆出的 `TerminalView`（Apache 2.0，见 scripts/termux-jni/），接在
 * [TerminalPtySession] 上：vim / htop / tmux / top 都能跑。
 *
 * 交互要点（v1.6 终端改版）：
 *  - 顶栏一行：返回 / 会话标签（显示 shell 标题，后台有新输出时带圆点）/ 新建 / 更多。
 *  - 两行扩展键铺满宽度：方向键按住连发；CTRL / ALT 轻点生效一次、长按锁定；
 *    ⚡ 打开快捷命令；⌨ 收起 / 弹出软键盘。按键编码交给 [TerminalKeys]（可单测）。
 *  - 新标签沿用当前标签的工作目录；会话退出后按回车关闭该标签（屏幕上 Termux 已提示）。
 *  - 有会话在跑时，返回需要连按两次，防止误触把正在跑的程序一起杀掉。
 *
 * 会话在 Activity 存活期内由本页持有：切出去再回来历史与正在跑的程序都还在，
 * 真正结束只发生在关闭标签或退出本页。
 */
class TerminalActivity : Activity(), TerminalViewClient {

    companion object {
        /** Intent extra：true = 在 Linux 容器内开会话（否则用宿主 bionic bash）。 */
        const val EXTRA_IN_LINUX = "app.dsh.mobile.extra.TERMINAL_IN_LINUX"

        private const val TAG = "DSH-term-ui"

        // 键名沿用旧版（存的其实是 sp），改名会丢用户已调好的字号
        private const val KEY_FONT_SP = "term_font_px"
        private const val KEY_KEYS_VISIBLE = "term_keys_visible"
        private const val KEY_QUICK_HOST = "term_quick_cmds"
        private const val KEY_QUICK_LINUX = "term_quick_cmds_linux"

        private const val FONT_MIN_SP = 8
        private const val FONT_MAX_SP = 24
        private const val FONT_DEF_SP = 13

        private const val REPEAT_DELAY_MS = 400L
        private const val REPEAT_INTERVAL_MS = 50L
        private const val EXIT_CONFIRM_MS = 2000L
        private const val TAB_TITLE_MAX = 22

        private const val MENU_PASTE = 1
        private const val MENU_QUICK = 2
        private const val MENU_FONT_UP = 3
        private const val MENU_FONT_DOWN = 4
        private const val MENU_KEYS = 5
        private const val MENU_CLOSE = 6
    }

    /**
     * 一个终端标签。它自己就是会话的回调接收者：每个会话固定只回调到自己的标签，
     * 不必在切换标签时反复挂 / 摘监听器，也就不存在「旧会话回调改写新标签」的问题。
     */
    private inner class Tab(val id: Long, val number: Int) : TerminalPtySession.Listener {
        lateinit var session: TerminalPtySession
        var closing = false
        var title = ""
        /** 不在前台时来过输出：标签上画个圆点。 */
        var unread = false

        val running: Boolean get() = session.isRunning()

        private fun alive() = !isDestroyed && tabs.contains(this)
        private fun selected() = alive() && selectedId == id

        override fun onOutput() {
            if (selected()) {
                requestRedraw()
            } else if (!unread) {
                onMain {
                    if (alive() && selectedId != id && !unread) {
                        unread = true
                        renderTabs()
                    }
                }
            }
        }

        override fun onTitle(title: String) = onMain {
            if (!alive()) return@onMain
            this.title = title.trim()
            renderTabs()
        }

        override fun onExit(status: Int) = onMain {
            if (!alive()) return@onMain
            if (selected()) {
                modifiers.reset()
                paintModifiers()
            }
            renderTabs()
        }

        override fun onCopy(text: String) = onMain { if (selected()) copyToClipboard(text) }

        override fun onPasteRequest() = onMain { if (selected()) pasteFromClipboard() }

        override fun onBell() = onMain { if (selected()) bell() }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val redrawPending = AtomicBoolean(false)

    private val tabs = ArrayList<Tab>()
    private var nextId = 1L
    private var selectedId = 0L
    /** 上次滚到可见区域的标签：标题每次刷新都重建标签行，只在切换时才滚动，避免来回跳。 */
    private var scrolledToId = 0L

    private var terminalView: TerminalView? = null
    private var emptyView: TextView? = null
    private var tabsRow: LinearLayout? = null
    private var tabsScroll: HorizontalScrollView? = null
    private var keysBox: LinearLayout? = null
    private var keysDivider: View? = null

    /** 没有标签时空白页显示的说明（启动失败原因等）；null = 默认的「点 + 新建」。 */
    private var statusMessage: String? = null

    /**
     * 本 Activity 是否运行在 Linux 容器模式（由 Intent extra 决定）。
     *
     * 一个 Activity 同时服务两种 shell：宿主 bionic bash 与 Alpine 容器内 `/bin/sh -l`。
     * 不拆两个 Activity 是因为 Tab 管理、字体缩放、输入法/快捷键处理、会话恢复这些
     * 逻辑完全一样，拆开就是两份要同步维护的副本。
     */
    private var inLinux = false

    private val modifiers = TerminalKeys.ModifierState()
    private val modifierButtons = EnumMap<Modifier, TextView>(Modifier::class.java)

    private var lastBackAt = 0L

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.wrap(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        OrientationPrefs.applyTo(this)
        setContentView(R.layout.activity_terminal)
        paintSystemBars()

        terminalView = findViewById(R.id.pty_view)
        emptyView = findViewById(R.id.pty_empty)
        tabsRow = findViewById(R.id.terminal_tabs)
        tabsScroll = findViewById(R.id.terminal_tabs_scroll)
        keysBox = findViewById(R.id.pty_keys)
        keysDivider = findViewById(R.id.pty_keys_divider)

        inLinux = intent.getBooleanExtra(EXTRA_IN_LINUX, false)

        terminalView?.setTerminalViewClient(this)
        applyFontSize(fontSp())
        keysBox?.let { buildExtraKeys(it) }
        applyKeysVisible(prefs().getBoolean(KEY_KEYS_VISIBLE, true))

        findViewById<View>(R.id.btnBack).setOnClickListener { handleBack() }
        findViewById<View>(R.id.terminal_new).setOnClickListener { openTab() }
        findViewById<View>(R.id.pty_menu).setOnClickListener { showMenu(it) }
        emptyView?.setOnClickListener { openTab() }

        openTab()
    }

    /** 终端页始终深色：系统栏跟着变深，并去掉浅色主题留下的「深色图标」标志。 */
    @Suppress("DEPRECATION")
    private fun paintSystemBars() {
        val bar = getColor(R.color.term_bar)
        window.statusBarColor = bar
        window.navigationBarColor = bar
        val decor = window.decorView
        var flags = decor.systemUiVisibility
        flags = flags and View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR.inv()
        flags = flags and View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR.inv()
        decor.systemUiVisibility = flags
    }

    // ==================== 会话 / 标签 ====================

    private fun openTab() {
        val tab = Tab(nextId++, nextTabNumber())
        val session = try {
            createSession(tab)
        } catch (t: Throwable) {
            val safe = t.message ?: t.javaClass.simpleName
            Log.w(TAG, "terminal start failed: $safe", t)
            showStatus(getString(R.string.terminal_start_failed, safe))
            return
        }
        if (session == null) {
            // 容器没就绪时不能静默回退到宿主 bash，否则用户以为自己在 Linux 里，
            // `apk add` 却报 command not found。
            showStatus(getString(R.string.terminal_linux_not_ready))
            return
        }
        tab.session = session
        statusMessage = null
        tabs.add(tab)
        selectedId = tab.id
        attachSelected()
    }

    /**
     * 初始 80x24 只是占位：attachSession 之后 TerminalView 会按控件实测的字宽重新
     * 算行列并通知 PTY（否则 TUI 的边框会错位）。
     */
    private fun createSession(listener: Tab): TerminalPtySession? {
        if (inLinux) return TerminalPtySession.startLinux(this, 80, 24, listener)
        // 环境变量与引擎内 AI 的 bash 工具保持一致；引擎未就绪时用默认端口，
        // 此时仅影响 notify/scr 等闸门脚本里的端口，bash 本身照常工作。
        val port = (application as DshApp).supervisor.healthyPort
            .takeIf { it > 0 } ?: LocalPorts.web
        // 新标签沿用当前标签的目录：在项目目录里再开一个终端是最常见的用法
        val startDir = currentTab()?.takeIf { it.running }?.session?.cwd()
        return TerminalPtySession.start(this, port, 80, 24, listener, startDir)
    }

    /** 有标签时用 Toast，没有时写在空白页上（Toast 一闪就没了，空白页会一直在）。 */
    private fun showStatus(message: String) {
        if (tabs.isEmpty()) {
            statusMessage = message
            attachSelected()
        } else {
            Toast.makeText(this, message, Toast.LENGTH_LONG).show()
        }
    }

    private fun currentTab(): Tab? = tabs.firstOrNull { it.id == selectedId }

    private fun nextTabNumber(): Int {
        val occupied = tabs.map { it.number }.toHashSet()
        var number = 1
        while (occupied.contains(number)) number++
        return number
    }

    private fun attachSelected() {
        val tv = terminalView ?: return
        val empty = emptyView ?: return

        modifiers.reset()
        paintModifiers()

        val tab = currentTab()
        empty.visibility = if (tab == null) View.VISIBLE else View.GONE
        tv.visibility = if (tab == null) View.INVISIBLE else View.VISIBLE
        tv.isEnabled = tab != null && !tab.closing

        if (tab == null) {
            empty.text = statusMessage ?: getString(R.string.terminal_empty)
        } else {
            tab.unread = false
            tv.attachSession(tab.session.session())
            tv.onScreenUpdated()
        }
        renderTabs()
    }

    private fun tabLabel(tab: Tab): String = when {
        tab.closing -> getString(R.string.terminal_closing, tab.number)
        !tab.running -> getString(R.string.terminal_tab_ended, tab.number, tab.session.exitStatus().toString())
        tab.title.isNotEmpty() -> getString(R.string.terminal_tab_label, tab.number, ellipsize(tab.title))
        inLinux -> getString(R.string.terminal_number_linux, tab.number)
        else -> getString(R.string.terminal_number, tab.number)
    }

    private fun ellipsize(s: String): String =
        if (s.length <= TAB_TITLE_MAX) s else "…" + s.takeLast(TAB_TITLE_MAX - 1) // 标题多是路径，留尾部更有用

    private fun renderTabs() {
        val row = tabsRow ?: return
        row.removeAllViews()
        val current = currentTab()
        val accent = Accent.current(this).argb
        val dim = getColor(R.color.term_fg_dim)
        val muted = getColor(R.color.term_fg_muted)

        for (tab in tabs) {
            val selected = current != null && current.id == tab.id
            val chip = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setBackgroundResource(if (selected) R.drawable.bg_term_tab_selected else R.drawable.bg_term_tab)
            }

            val label = SpannableStringBuilder()
            if (tab.unread && !selected) {
                label.append("● ")
                label.setSpan(ForegroundColorSpan(accent), 0, 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            label.append(tabLabel(tab))

            val name = TextView(this).apply {
                text = label
                setTextColor(
                    when {
                        selected -> getColor(R.color.term_fg)
                        tab.running -> dim
                        else -> muted
                    },
                )
                typeface = if (selected) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
                textSize = 13f
                includeFontPadding = false
                gravity = Gravity.CENTER
                isSingleLine = true
                minWidth = dp(48)
                setPadding(dp(10), 0, if (selected) dp(2) else dp(10), 0)
                contentDescription = getString(R.string.terminal_switch_to, tab.number)
                setOnClickListener { selectTab(tab.id) }
            }
            chip.addView(name, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.MATCH_PARENT))

            // 只在选中的标签上放关闭键：每个标签都带 × 太挤，也容易误关后台会话
            if (selected) {
                val close = TextView(this).apply {
                    text = "×"
                    textSize = 17f
                    gravity = Gravity.CENTER
                    includeFontPadding = false
                    setTextColor(dim)
                    isEnabled = !tab.closing
                    alpha = if (tab.closing) 0.4f else 1f
                    contentDescription = getString(R.string.terminal_close, tab.number)
                    setOnClickListener { closeTerminal(tab.id) }
                }
                chip.addView(close, LinearLayout.LayoutParams(dp(32), LinearLayout.LayoutParams.MATCH_PARENT))
            }

            val lp = LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(34))
            lp.marginEnd = dp(4)
            row.addView(chip, lp)

            if (selected && scrolledToId != tab.id) {
                scrolledToId = tab.id
                chip.post {
                    if (chip.isAttachedToWindow) tabsScroll?.smoothScrollTo(maxOf(0, chip.left - dp(24)), 0)
                }
            }
        }
    }

    private fun selectTab(id: Long) {
        if (tabs.none { it.id == id } || selectedId == id) return
        selectedId = id
        attachSelected()
    }

    private fun closeTerminal(id: Long) {
        val tab = tabs.firstOrNull { it.id == id } ?: return
        if (tab.closing) return
        tab.closing = true
        attachSelected()
        val app = applicationContext
        Thread({
            var failure: String? = null
            try {
                tab.session.finish()
                val deadline = SystemClock.elapsedRealtime() + 5000
                while (tab.session.isRunning() && SystemClock.elapsedRealtime() < deadline) Thread.sleep(20)
                if (tab.session.isRunning()) failure = "timeout"
            } catch (e: Exception) {
                failure = e.message ?: e.javaClass.simpleName
            }
            val problem = failure
            mainHandler.post {
                if (isDestroyed) return@post
                if (problem != null) {
                    tab.closing = false
                    Toast.makeText(app, app.getString(R.string.terminal_close_failed, problem), Toast.LENGTH_LONG).show()
                } else {
                    val index = tabs.indexOf(tab)
                    tabs.remove(tab)
                    if (selectedId == id) {
                        selectedId = if (tabs.isEmpty()) 0L else tabs[minOf(index, tabs.size - 1)].id
                    }
                }
                attachSelected()
            }
        }, "dsh-close-terminal").start()
    }

    /** 能往里写的会话；已结束时顺带提示一下。 */
    private fun activeSession(): TerminalPtySession? {
        val tab = currentTab() ?: return null
        if (tab.closing || terminalView == null) return null
        if (!tab.running) {
            Toast.makeText(this, R.string.terminal_session_ended_hint, Toast.LENGTH_SHORT).show()
            return null
        }
        return tab.session
    }

    // ==================== 扩展键 ====================

    private fun buildExtraKeys(box: LinearLayout) {
        box.removeAllViews()
        modifierButtons.clear()
        for (row in TerminalKeys.ROWS) {
            val line = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            for (key in row) {
                val b = TextView(this).apply {
                    text = key.label
                    gravity = Gravity.CENTER
                    typeface = Typeface.MONOSPACE
                    textSize = if (key.label.length > 3) 11f else 13f
                    isSingleLine = true
                    includeFontPadding = false
                    setTextColor(getColor(R.color.term_fg_dim))
                    setBackgroundResource(R.drawable.bg_term_key)
                    contentDescription = keyDescription(key)
                }
                val lp = LinearLayout.LayoutParams(0, dp(38), 1f)
                lp.setMargins(dp(2), dp(2), dp(2), dp(2))
                line.addView(b, lp)
                bindKey(b, key)
            }
            box.addView(line, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        }
        paintModifiers()
    }

    private fun keyDescription(key: ExtraKey): String = when (key.action) {
        Action.QuickCommands -> getString(R.string.terminal_menu_quick)
        Action.Keyboard -> getString(R.string.terminal_keyboard_toggle)
        else -> key.label
    }

    private fun bindKey(b: TextView, key: ExtraKey) {
        when (val action = key.action) {
            is Action.Mod -> {
                modifierButtons[action.modifier] = b
                b.setOnClickListener {
                    tap(it)
                    modifiers.tap(action.modifier)
                    paintModifiers()
                    showKeyboard()
                }
                b.setOnLongClickListener {
                    modifiers.toggleLock(action.modifier)
                    paintModifiers()
                    showKeyboard()
                    true
                }
            }
            Action.Keyboard -> b.setOnClickListener { tap(it); toggleKeyboard() }
            Action.QuickCommands -> b.setOnClickListener { tap(it); showQuickCommands() }
            else -> if (key.repeat) bindRepeating(b, key) else b.setOnClickListener { tap(it); pressKey(key) }
        }
    }

    /**
     * 按住连发（方向键 / 翻页）：按下立即发一次，[REPEAT_DELAY_MS] 后开始连发。
     * 触摸路径自己处理按键；click 只留给 TalkBack 之类的无障碍「双击激活」。
     */
    @SuppressLint("ClickableViewAccessibility")
    private fun bindRepeating(b: View, key: ExtraKey) {
        var firedByTouch = false
        val repeater = object : Runnable {
            override fun run() {
                if (pressKey(key)) b.postDelayed(this, REPEAT_INTERVAL_MS)
            }
        }
        b.setOnTouchListener { v, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    v.isPressed = true
                    tap(v)
                    if (pressKey(key)) v.postDelayed(repeater, REPEAT_DELAY_MS)
                }
                MotionEvent.ACTION_UP -> {
                    v.isPressed = false
                    v.removeCallbacks(repeater)
                    firedByTouch = true
                    v.performClick()
                }
                MotionEvent.ACTION_CANCEL -> {
                    v.isPressed = false
                    v.removeCallbacks(repeater)
                }
            }
            true
        }
        b.setOnClickListener {
            if (firedByTouch) firedByTouch = false else pressKey(key)
        }
    }

    /** @return 是否真的写进了会话（会话已结束时为 false，连发据此停下）。 */
    private fun pressKey(key: ExtraKey): Boolean {
        val s = activeSession() ?: return false
        val ctrl = consumeModifier(Modifier.CTRL)
        val alt = consumeModifier(Modifier.ALT)
        val out = TerminalKeys.encode(key.action, ctrl, alt, s.cursorKeysApplicationMode(), s.keypadApplicationMode())
            ?: return false
        s.write(out)
        return true
    }

    private fun consumeModifier(m: Modifier): Boolean {
        val active = modifiers.consume(m)
        if (modifiers.takeChanged()) paintModifiers()
        return active
    }

    /** 未按：暗字；生效一次：强调色字；锁定：强调色字 + 描边底。 */
    private fun paintModifiers() {
        val accent = Accent.current(this).argb
        val dim = getColor(R.color.term_fg_dim)
        for ((m, b) in modifierButtons) {
            val latch = modifiers.latch(m)
            b.setTextColor(if (latch == Latch.OFF) dim else accent)
            b.setBackgroundResource(if (latch == Latch.LOCKED) R.drawable.bg_term_key_locked else R.drawable.bg_term_key)
            b.typeface = if (latch == Latch.OFF) Typeface.MONOSPACE else Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        }
    }

    private fun tap(v: View) {
        v.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
    }

    private fun applyKeysVisible(visible: Boolean) {
        val v = if (visible) View.VISIBLE else View.GONE
        keysBox?.visibility = v
        keysDivider?.visibility = v
    }

    // ==================== 快捷命令 ====================

    private fun quickPrefKey() = if (inLinux) KEY_QUICK_LINUX else KEY_QUICK_HOST

    private fun quickDefaults() = if (inLinux) QuickCommands.DEFAULT_LINUX else QuickCommands.DEFAULT_HOST

    private fun loadQuick(): List<String> = QuickCommands.decode(prefs().getString(quickPrefKey(), null), quickDefaults())

    private fun saveQuick(list: List<String>) {
        prefs().edit().putString(quickPrefKey(), QuickCommands.encode(list)).apply()
    }

    private fun dialog() = ThemedActivity.TintedMaterialDialogBuilder(this)

    private fun showQuickCommands() {
        val list = loadQuick()
        val builder = dialog()
            .setTitle(R.string.terminal_quick_title)
            .setPositiveButton(R.string.terminal_quick_add) { _, _ -> showAddQuick() }
            .setNeutralButton(R.string.terminal_quick_reset) { _, _ -> confirmResetQuick() }
            .setNegativeButton(android.R.string.cancel, null)
        if (list.isEmpty()) {
            builder.setMessage(R.string.terminal_quick_empty)
        } else {
            // 半截命令（以空格结尾）显示成 `cd …`，让「点了不会立刻执行」一目了然
            val labels = list.map { if (it.endsWith(" ")) it.trimEnd() + " …" else it }.toTypedArray<CharSequence>()
            builder.setItems(labels) { _, which -> runQuick(list[which]) }
        }
        val shown = builder.show()
        shown.listView?.setOnItemLongClickListener { _, _, position, _ ->
            shown.dismiss()
            confirmRemoveQuick(list[position])
            true
        }
    }

    private fun runQuick(command: String) {
        val s = activeSession() ?: return
        modifiers.reset()
        paintModifiers()
        s.write(QuickCommands.payload(command))
        if (command.endsWith(" ")) showKeyboard() // 半截命令：接着要打参数
    }

    private fun showAddQuick() {
        val input = EditText(this).apply {
            hint = getString(R.string.terminal_quick_add_hint)
            isSingleLine = true
            typeface = Typeface.MONOSPACE
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS or
                InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD // 关掉自动大写 / 联想，命令行不需要
        }
        val box = FrameLayout(this).apply {
            setPadding(dp(24), dp(8), dp(24), 0)
            addView(input)
        }
        dialog()
            .setTitle(R.string.terminal_quick_add_title)
            .setView(box)
            .setPositiveButton(android.R.string.ok) { _, _ ->
                val cmd = QuickCommands.sanitize(input.text.toString()) ?: return@setPositiveButton
                val list = loadQuick()
                if (cmd !in list) saveQuick(list + cmd)
                showQuickCommands()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
        input.requestFocus()
    }

    private fun confirmRemoveQuick(command: String) {
        dialog()
            .setMessage(getString(R.string.terminal_quick_remove, command.trimEnd()))
            .setPositiveButton(R.string.terminal_quick_remove_ok) { _, _ ->
                saveQuick(loadQuick().filter { it != command })
                showQuickCommands()
            }
            .setNegativeButton(android.R.string.cancel) { _, _ -> showQuickCommands() }
            .show()
    }

    private fun confirmResetQuick() {
        dialog()
            .setMessage(R.string.terminal_quick_reset_confirm)
            .setPositiveButton(R.string.terminal_quick_reset) { _, _ ->
                prefs().edit().remove(quickPrefKey()).apply()
                showQuickCommands()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    // ==================== 更多菜单 ====================

    private fun showMenu(anchor: View) {
        val keysVisible = keysBox?.visibility == View.VISIBLE
        val tab = currentTab()
        val popup = PopupMenu(this, anchor)
        popup.menu.apply {
            add(0, MENU_PASTE, 0, R.string.terminal_menu_paste).isEnabled = tab?.running == true
            add(0, MENU_QUICK, 1, R.string.terminal_menu_quick)
            add(0, MENU_FONT_UP, 2, R.string.terminal_menu_font_larger)
            add(0, MENU_FONT_DOWN, 3, R.string.terminal_menu_font_smaller)
            add(0, MENU_KEYS, 4, if (keysVisible) R.string.terminal_menu_hide_keys else R.string.terminal_menu_show_keys)
            add(0, MENU_CLOSE, 5, R.string.terminal_menu_close).isEnabled = tab != null && !tab.closing
        }
        popup.setOnMenuItemClickListener { item ->
            when (item.itemId) {
                MENU_PASTE -> pasteFromClipboard()
                MENU_QUICK -> showQuickCommands()
                MENU_FONT_UP -> bumpFont(+1, announce = true)
                MENU_FONT_DOWN -> bumpFont(-1, announce = true)
                MENU_KEYS -> {
                    prefs().edit().putBoolean(KEY_KEYS_VISIBLE, !keysVisible).apply()
                    applyKeysVisible(!keysVisible)
                }
                MENU_CLOSE -> currentTab()?.let { closeTerminal(it.id) }
            }
            true
        }
        popup.show()
    }

    // ==================== 剪贴板 / 响铃 ====================

    private fun copyToClipboard(text: String) {
        runCatching {
            val cm = getSystemService(ClipboardManager::class.java) ?: return
            cm.setPrimaryClip(ClipData.newPlainText("term", text))
            Toast.makeText(this, R.string.terminal_copied, Toast.LENGTH_SHORT).show()
        }
    }

    private fun pasteFromClipboard() {
        val s = activeSession() ?: return
        val text = runCatching {
            val clip = getSystemService(ClipboardManager::class.java)?.primaryClip
            if (clip == null || clip.itemCount == 0) null else clip.getItemAt(0).coerceToText(this)?.toString()
        }.getOrNull()
        if (text.isNullOrEmpty()) {
            Toast.makeText(this, R.string.terminal_paste_empty, Toast.LENGTH_SHORT).show()
            return
        }
        s.paste(text) // 走模拟器：支持 bracketed paste，多行不会被逐行执行
    }

    private fun bell() {
        runCatching {
            val v = getSystemService(Vibrator::class.java) ?: return
            // 响铃改成震一下：手机上「响」多半是骚扰
            v.vibrate(VibrationEffect.createOneShot(30, VibrationEffect.DEFAULT_AMPLITUDE))
        }
    }

    // ==================== 字号 / 键盘 ====================

    private fun prefs() = getSharedPreferences(DshApp.PREFS_UI, Context.MODE_PRIVATE)

    private fun fontSp(): Int = prefs().getInt(KEY_FONT_SP, FONT_DEF_SP).coerceIn(FONT_MIN_SP, FONT_MAX_SP)

    private fun bumpFont(delta: Int, announce: Boolean = false) {
        val next = (fontSp() + delta).coerceIn(FONT_MIN_SP, FONT_MAX_SP)
        prefs().edit().putInt(KEY_FONT_SP, next).apply()
        applyFontSize(next)
        if (announce) Toast.makeText(this, getString(R.string.terminal_font_size, next), Toast.LENGTH_SHORT).show()
    }

    private fun applyFontSize(sp: Int) {
        val tv = terminalView ?: return
        // TerminalView.setTextSize 收的是 px；行列数由它自己按字宽重算并同步给 PTY
        tv.setTextSize(
            TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp.toFloat(), resources.displayMetrics).toInt(),
        )
    }

    private fun showKeyboard() {
        val tv = terminalView ?: return
        if (!inputAllowed()) return
        tv.requestFocus()
        getSystemService(InputMethodManager::class.java)?.showSoftInput(tv, 0)
    }

    private fun toggleKeyboard() {
        val tv = terminalView ?: return
        val im = getSystemService(InputMethodManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val visible = tv.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true
            if (visible) im.hideSoftInputFromWindow(tv.windowToken, 0) else showKeyboard()
        } else {
            tv.requestFocus()
            @Suppress("DEPRECATION")
            im.toggleSoftInput(0, 0)
        }
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    // ==================== 返回 ====================

    /** 有会话在跑时要连按两次：退出本页会结束全部会话，误触代价太大。 */
    private fun handleBack() {
        val running = tabs.any { !it.closing && it.running }
        val now = SystemClock.elapsedRealtime()
        if (!running || now - lastBackAt < EXIT_CONFIRM_MS) {
            finish()
            return
        }
        lastBackAt = now
        Toast.makeText(this, R.string.terminal_exit_confirm, Toast.LENGTH_SHORT).show()
    }

    @Suppress("OVERRIDE_DEPRECATION")
    override fun onBackPressed() {
        handleBack()
    }

    // ==================== 重绘 ====================

    /** PTY 每来一小段输出就回调一次（几十字节一次很常见），无节流地 post 会把主线程
     *  队列灌满 —— 用一个 pending 标志把连续多次输出合并成一次重绘。 */
    private fun requestRedraw() {
        if (!redrawPending.compareAndSet(false, true)) return
        val target = terminalView
        if (target == null) {
            redrawPending.set(false)
            return
        }
        target.postOnAnimation {
            redrawPending.set(false)
            if (isDestroyed || terminalView !== target || target.windowToken == null) return@postOnAnimation
            target.onScreenUpdated()
        }
    }

    private fun onMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else mainHandler.post(block)
    }

    // ==================== TerminalViewClient ====================

    override fun onScale(scale: Float): Float {
        // 双指缩放调字号。返回值是库累乘用的缩放系数：调过一档就归 1 重新累计。
        // 旧版这里返回当前字号（如 13），库拿 13×scale 继续判断，结果不论捏合
        // 还是张开都只会一路放大到上限。
        if (scale < 0.9f || scale > 1.1f) {
            bumpFont(if (scale > 1f) +1 else -1)
            return 1f
        }
        return scale
    }

    override fun onSingleTapUp(e: MotionEvent) {
        showKeyboard()
    }

    override fun shouldBackButtonBeMappedToEscape(): Boolean = false // 返回键就该是返回键

    override fun shouldEnforceCharBasedInput(): Boolean = true // 对中文输入法友好

    override fun shouldUseCtrlSpaceWorkaround(): Boolean = false

    override fun isTerminalViewSelected(): Boolean = inputAllowed()

    private fun inputAllowed(): Boolean {
        val tab = currentTab() ?: return false
        return terminalView != null && !tab.closing
    }

    override fun copyModeChanged(copyMode: Boolean) {}

    override fun onKeyDown(keyCode: Int, e: KeyEvent, session: TerminalSession): Boolean {
        if (!inputAllowed()) return true
        // 会话已退出：屏幕上 Termux 打着「[Process completed - press Enter]」，回车就关掉它
        if (keyCode == KeyEvent.KEYCODE_ENTER || keyCode == KeyEvent.KEYCODE_NUMPAD_ENTER) {
            return closeIfEnded()
        }
        return false
    }

    override fun onKeyUp(keyCode: Int, e: KeyEvent): Boolean = false

    override fun onLongPress(e: MotionEvent): Boolean = false // 返回 false 才会走库自带的文本选择

    /**
     * TerminalView 每输入一个字符都会来读一次修饰键。读即「用掉」：一次性的 CTRL
     * 打完一个字就熄灭；锁定的保持。旧版只读不清，点一次 CTRL 后面的字全带 Ctrl。
     */
    override fun readControlKey(): Boolean = consumeModifier(Modifier.CTRL)

    override fun readAltKey(): Boolean = consumeModifier(Modifier.ALT)

    override fun readShiftKey(): Boolean = false

    override fun readFnKey(): Boolean = false

    override fun onCodePoint(codePoint: Int, ctrlDownFromKeyboard: Boolean, session: TerminalSession): Boolean {
        if (!inputAllowed()) return true
        val tab = currentTab() ?: return true
        if (!tab.running) {
            if (codePoint == '\r'.code || codePoint == '\n'.code) closeIfEnded()
            return true
        }
        return false
    }

    private fun closeIfEnded(): Boolean {
        val tab = currentTab() ?: return false
        if (tab.running || tab.closing) return false
        closeTerminal(tab.id)
        return true
    }

    override fun onEmulatorSet() {
        requestRedraw()
    }

    override fun logError(tag: String, message: String) {
        Log.e(TAG, "$tag: $message")
    }

    override fun logWarn(tag: String, message: String) {
        Log.w(TAG, "$tag: $message")
    }

    override fun logInfo(tag: String, message: String) {
        Log.i(TAG, "$tag: $message")
    }

    override fun logDebug(tag: String, message: String) {
        Log.d(TAG, "$tag: $message")
    }

    override fun logVerbose(tag: String, message: String) {}

    override fun logStackTraceWithMessage(tag: String, message: String, e: Exception) {
        Log.w(TAG, "$tag: $message $e")
    }

    override fun logStackTrace(tag: String, e: Exception) {
        Log.w(TAG, "$tag: $e")
    }

    override fun onDestroy() {
        tabs.forEach { runCatching { it.session.finish() } }
        tabs.clear()
        terminalView = null
        emptyView = null
        tabsRow = null
        tabsScroll = null
        keysBox = null
        keysDivider = null
        modifierButtons.clear()
        mainHandler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }
}
