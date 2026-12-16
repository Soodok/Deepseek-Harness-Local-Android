package app.dsh.mobile.engine

import android.view.KeyEvent
import com.termux.terminal.KeyHandler
import java.util.EnumMap

/**
 * 终端扩展键的纯逻辑：键位表、修饰键状态机、按键编码、快捷命令编解码。
 *
 * 不碰任何 View，便于 JVM 单测（见 TerminalKeysTest）。`KeyEvent.KEYCODE_*`
 * 是编译期常量，会被内联，单测里不会真的去碰 android.jar 的桩实现。
 */
object TerminalKeys {

    enum class Modifier { CTRL, ALT }

    /** 一个扩展键按下去要做的事。 */
    sealed class Action {
        /** 原样写入；若是单个字符，会被 Ctrl / Alt 修饰（Ctrl+C → 0x03）。 */
        data class Text(val text: String) : Action()

        /** 交给 Termux [KeyHandler] 编码：方向键在 vim / less 的应用光标模式下自动改发 ESC O x。 */
        data class Key(val keyCode: Int) : Action()

        /** 状态键：轻点 = 下一个键生效一次，长按 = 锁定。 */
        data class Mod(val modifier: Modifier) : Action()

        /** 弹出 / 收起软键盘。 */
        object Keyboard : Action()

        /** 打开快捷命令面板。 */
        object QuickCommands : Action()
    }

    /**
     * @param repeat 按住是否连发（方向键、翻页需要；ESC / ^C 连发只会误伤）
     */
    data class ExtraKey(val label: String, val action: Action, val repeat: Boolean = false)

    private fun key(label: String, code: Int, repeat: Boolean = false) = ExtraKey(label, Action.Key(code), repeat)
    private fun text(label: String, value: String = label) = ExtraKey(label, Action.Text(value))

    /**
     * 两行、每行等宽铺满，不需要横向滚动 —— 旧版单行 15 个键要来回划才能找到 ^C。
     * 选键原则：软键盘上没有、或要切到符号页才有的高频键。
     */
    val ROWS: List<List<ExtraKey>> = listOf(
        listOf(
            key("ESC", KeyEvent.KEYCODE_ESCAPE),
            text("/"),
            text("-"),
            key("HOME", KeyEvent.KEYCODE_MOVE_HOME),
            key("↑", KeyEvent.KEYCODE_DPAD_UP, repeat = true),
            key("END", KeyEvent.KEYCODE_MOVE_END),
            key("PGUP", KeyEvent.KEYCODE_PAGE_UP, repeat = true),
            text("^C", "\u0003"),
            ExtraKey("⚡", Action.QuickCommands),
        ),
        listOf(
            key("TAB", KeyEvent.KEYCODE_TAB),
            ExtraKey("CTRL", Action.Mod(Modifier.CTRL)),
            ExtraKey("ALT", Action.Mod(Modifier.ALT)),
            key("←", KeyEvent.KEYCODE_DPAD_LEFT, repeat = true),
            key("↓", KeyEvent.KEYCODE_DPAD_DOWN, repeat = true),
            key("→", KeyEvent.KEYCODE_DPAD_RIGHT, repeat = true),
            key("PGDN", KeyEvent.KEYCODE_PAGE_DOWN, repeat = true),
            text("^D", "\u0004"),
            ExtraKey("⌨", Action.Keyboard),
        ),
    )

    // ==================== 修饰键状态机 ====================

    enum class Latch { OFF, ONCE, LOCKED }

    /**
     * Ctrl / Alt 的状态。
     *
     * 旧实现只有一个布尔：软键盘每输入一个字符，TerminalView 都会来读一次
     * `readControlKey()`，但读完从不清零 —— 点一下 CTRL 之后，后面打的每个字
     * 都带着 Ctrl，直到再去点一个扩展键才恢复。这里把「读」和「用掉」合成
     * [consume]：ONCE 用一次就灭，LOCKED 一直保持到再点一次。
     */
    class ModifierState {
        private val latches = EnumMap<Modifier, Latch>(Modifier::class.java).apply {
            Modifier.values().forEach { put(it, Latch.OFF) }
        }

        fun latch(m: Modifier): Latch = latches.getValue(m)

        fun isActive(m: Modifier): Boolean = latch(m) != Latch.OFF

        /** 轻点：OFF → ONCE；ONCE / LOCKED → OFF。 */
        fun tap(m: Modifier) {
            latches[m] = if (latch(m) == Latch.OFF) Latch.ONCE else Latch.OFF
        }

        /** 长按：锁定；已锁定再长按则解锁。 */
        fun toggleLock(m: Modifier) {
            latches[m] = if (latch(m) == Latch.LOCKED) Latch.OFF else Latch.LOCKED
        }

        /**
         * 一个按键要用这个修饰键：返回它此刻是否生效，并把一次性的 ONCE 清掉。
         * 调用方据返回值决定是否需要重绘按钮（[changed] 记录有没有状态变化）。
         */
        fun consume(m: Modifier): Boolean {
            val l = latch(m)
            if (l == Latch.ONCE) {
                latches[m] = Latch.OFF
                changed = true
            }
            return l != Latch.OFF
        }

        /** 上一次 [consume] 起是否有状态变化；读后复位。 */
        var changed: Boolean = false
            private set

        fun takeChanged(): Boolean = changed.also { changed = false }

        fun reset() {
            Modifier.values().forEach { latches[it] = Latch.OFF }
        }
    }

    // ==================== 编码 ====================

    /**
     * 把一次扩展键按压编码成要写进 PTY 的字符串；不产生输出的键（修饰键、键盘、
     * 快捷命令）返回 null。
     *
     * @param cursorApp 终端当前是否处于应用光标模式（DECCKM，vim / less / htop 会打开）
     * @param keypadApp 终端当前是否处于应用小键盘模式（DECKPAM）
     */
    fun encode(action: Action, ctrl: Boolean, alt: Boolean, cursorApp: Boolean, keypadApp: Boolean): String? =
        when (action) {
            is Action.Text -> applyModifiers(action.text, ctrl, alt)
            is Action.Key -> {
                var mod = 0
                if (ctrl) mod = mod or KeyHandler.KEYMOD_CTRL
                if (alt) mod = mod or KeyHandler.KEYMOD_ALT
                val code = KeyHandler.getCode(action.keyCode, mod, cursorApp, keypadApp)
                // 方向 / Home / End 的修饰键由 KeyHandler 编进序列（ESC[1;5A）；
                // ESC、TAB 这类单字节键它忽略 Alt，按 xterm 习惯补 ESC 前缀。
                if (code != null && alt && code.length == 1) "\u001b$code" else code
            }
            else -> null
        }

    /** 单个字符时套用 Ctrl（转控制字符）和 Alt（前缀 ESC）；多字符文本原样返回。 */
    fun applyModifiers(text: String, ctrl: Boolean, alt: Boolean): String {
        if (text.isEmpty() || text.codePointCount(0, text.length) != 1) return text
        var out = text
        if (ctrl) controlChar(text.codePointAt(0))?.let { out = it.toString() }
        if (alt) out = "\u001b$out"
        return out
    }

    /** xterm 的 Ctrl 映射；没有对应控制字符的返回 null（保持原字符）。 */
    fun controlChar(cp: Int): Char? = when (cp) {
        in 'a'.code..'z'.code -> (cp - 'a'.code + 1).toChar()
        in 'A'.code..'Z'.code -> (cp - 'A'.code + 1).toChar()
        ' '.code, '2'.code, '@'.code -> 0.toChar()
        '['.code, '3'.code -> 27.toChar()
        '\\'.code, '4'.code -> 28.toChar()
        ']'.code, '5'.code -> 29.toChar()
        '^'.code, '6'.code -> 30.toChar()
        '_'.code, '7'.code, '/'.code, '-'.code -> 31.toChar()
        '?'.code, '8'.code -> 127.toChar()
        else -> null
    }

    // ==================== 快捷命令 ====================

    /**
     * 快捷命令：一行一条，存在 SharedPreferences 里。
     *
     * 约定：**以空格结尾的是「半截命令」**（如 `cd `），只填进命令行不回车，
     * 等用户补参数；其余点一下就执行。
     */
    object QuickCommands {
        val DEFAULT_HOST: List<String> = listOf(
            "ls -la",
            "cd ",
            "cd ~",
            "pwd",
            "df -h",
            "top",
            "history | tail -n 30",
            "clear",
        )

        val DEFAULT_LINUX: List<String> = listOf(
            "ls -la",
            "cd ",
            "cat /etc/os-release",
            "uname -a",
            "df -h",
            "top",
            "clear",
        )

        /** 存储格式：`\n` 分隔。null（从未保存过）→ 默认列表；空串 → 用户清空了，就是空列表。 */
        fun decode(raw: String?, defaults: List<String>): List<String> {
            if (raw == null) return defaults
            return raw.split('\n').filter { it.isNotBlank() }
        }

        fun encode(commands: List<String>): String =
            commands.mapNotNull { sanitize(it) }.joinToString("\n")

        /** 规整用户输入：去掉换行和开头空白（结尾空格有语义，保留）；空的返回 null。 */
        fun sanitize(input: String): String? {
            val s = input.replace("\r", "").replace("\n", " ").trimStart()
            return s.takeIf { it.isNotBlank() }
        }

        /** 实际写进 PTY 的内容：半截命令不加回车。 */
        fun payload(command: String): String = if (command.endsWith(" ")) command else "$command\r"
    }
}
