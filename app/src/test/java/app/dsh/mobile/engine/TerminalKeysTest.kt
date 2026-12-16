package app.dsh.mobile.engine

import android.view.KeyEvent
import app.dsh.mobile.engine.TerminalKeys.Action
import app.dsh.mobile.engine.TerminalKeys.Latch
import app.dsh.mobile.engine.TerminalKeys.Modifier
import app.dsh.mobile.engine.TerminalKeys.QuickCommands
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TerminalKeysTest {

    private fun enc(action: Action, ctrl: Boolean = false, alt: Boolean = false, cursorApp: Boolean = false) =
        TerminalKeys.encode(action, ctrl, alt, cursorApp, keypadApp = false)

    // ---------- 修饰键状态机 ----------

    @Test fun onceModifierIsConsumedByTheFirstKey() {
        // 回归：旧版 CTRL 只读不清，点一次后软键盘打的每个字都带 Ctrl
        val m = TerminalKeys.ModifierState()
        m.tap(Modifier.CTRL)
        assertEquals(Latch.ONCE, m.latch(Modifier.CTRL))
        assertTrue(m.consume(Modifier.CTRL))
        assertTrue(m.takeChanged())
        assertFalse(m.consume(Modifier.CTRL))
        assertFalse(m.takeChanged())
    }

    @Test fun lockedModifierSurvivesConsumeUntilTappedOff() {
        val m = TerminalKeys.ModifierState()
        m.toggleLock(Modifier.ALT)
        repeat(3) { assertTrue(m.consume(Modifier.ALT)) }
        assertFalse(m.takeChanged())
        m.tap(Modifier.ALT)
        assertEquals(Latch.OFF, m.latch(Modifier.ALT))
    }

    @Test fun tapTogglesAndModifiersAreIndependent() {
        val m = TerminalKeys.ModifierState()
        m.tap(Modifier.CTRL)
        m.tap(Modifier.CTRL)
        assertFalse(m.isActive(Modifier.CTRL))
        m.tap(Modifier.CTRL)
        m.toggleLock(Modifier.ALT)
        assertTrue(m.consume(Modifier.CTRL))
        assertTrue(m.isActive(Modifier.ALT))
        m.reset()
        assertFalse(m.isActive(Modifier.ALT))
    }

    // ---------- 编码 ----------

    @Test fun ctrlTurnsLettersIntoControlCharacters() {
        assertEquals("\u0003", TerminalKeys.applyModifiers("c", ctrl = true, alt = false))
        assertEquals("\u0003", TerminalKeys.applyModifiers("C", ctrl = true, alt = false))
        assertEquals("\u001b", TerminalKeys.applyModifiers("[", ctrl = true, alt = false))
        assertEquals("\u001f", TerminalKeys.applyModifiers("/", ctrl = true, alt = false))
        assertEquals("\u0000", TerminalKeys.applyModifiers(" ", ctrl = true, alt = false))
        // 没有对应控制字符的保持原样
        assertEquals("é", TerminalKeys.applyModifiers("é", ctrl = true, alt = false))
    }

    @Test fun altPrefixesEscapeAndMultiCharTextIsUntouched() {
        assertEquals("\u001bb", TerminalKeys.applyModifiers("b", ctrl = false, alt = true))
        assertEquals("\u001b\u0002", TerminalKeys.applyModifiers("b", ctrl = true, alt = true))
        assertEquals("ls -la", TerminalKeys.applyModifiers("ls -la", ctrl = true, alt = true))
    }

    @Test fun arrowsFollowCursorKeysApplicationMode() {
        val up = Action.Key(KeyEvent.KEYCODE_DPAD_UP)
        assertEquals("\u001b[A", enc(up))
        assertEquals("\u001bOA", enc(up, cursorApp = true)) // vim / less 打开 DECCKM 时
        assertEquals("\u001b[1;5A", enc(up, ctrl = true))
        assertEquals("\u001b[1;3A", enc(up, alt = true))
    }

    @Test fun navigationKeysEncodeLikeXterm() {
        assertEquals("\u001b[H", enc(Action.Key(KeyEvent.KEYCODE_MOVE_HOME)))
        assertEquals("\u001b[F", enc(Action.Key(KeyEvent.KEYCODE_MOVE_END)))
        assertEquals("\u001b[5~", enc(Action.Key(KeyEvent.KEYCODE_PAGE_UP)))
        assertEquals("\u001b[6~", enc(Action.Key(KeyEvent.KEYCODE_PAGE_DOWN)))
        assertEquals("\t", enc(Action.Key(KeyEvent.KEYCODE_TAB)))
        assertEquals("\u001b", enc(Action.Key(KeyEvent.KEYCODE_ESCAPE)))
    }

    @Test fun altOnSingleByteKeysAddsEscapePrefix() {
        assertEquals("\u001b\t", enc(Action.Key(KeyEvent.KEYCODE_TAB), alt = true))
        assertEquals("\u001b\u001b", enc(Action.Key(KeyEvent.KEYCODE_ESCAPE), alt = true))
    }

    @Test fun nonOutputKeysEncodeToNull() {
        assertNull(enc(Action.Mod(Modifier.CTRL)))
        assertNull(enc(Action.Keyboard))
        assertNull(enc(Action.QuickCommands))
    }

    @Test fun keyRowsAreCompactAndContainTheEssentials() {
        val all = TerminalKeys.ROWS.flatten()
        TerminalKeys.ROWS.forEach { assertTrue("每行最多 9 个键才能在手机宽度上等宽铺满", it.size <= 9) }
        val labels = all.map { it.label }.toSet()
        listOf("ESC", "TAB", "CTRL", "ALT", "↑", "↓", "←", "→", "^C").forEach {
            assertTrue("missing $it", it in labels)
        }
        assertEquals(labels.size, all.size) // 不重复
        // 只有方向 / 翻页连发；ESC、^C 连发只会误伤
        all.filter { it.repeat }.forEach { assertTrue(it.action is Action.Key) }
        assertFalse(all.first { it.label == "^C" }.repeat)
    }

    // ---------- 快捷命令 ----------

    @Test fun quickCommandsRoundTripAndDefaults() {
        assertEquals(QuickCommands.DEFAULT_HOST, QuickCommands.decode(null, QuickCommands.DEFAULT_HOST))
        assertEquals(emptyList<String>(), QuickCommands.decode("", QuickCommands.DEFAULT_HOST)) // 用户清空 ≠ 恢复默认
        val list = listOf("ls -la", "cd ", "git status")
        assertEquals(list, QuickCommands.decode(QuickCommands.encode(list), emptyList()))
    }

    @Test fun halfCommandsAreInsertedWithoutEnter() {
        assertEquals("ls -la\r", QuickCommands.payload("ls -la"))
        assertEquals("cd ", QuickCommands.payload("cd "))
    }

    @Test fun sanitizeKeepsTrailingSpaceButDropsNewlines() {
        assertEquals("cd ", QuickCommands.sanitize("  cd "))
        assertEquals("echo a echo b", QuickCommands.sanitize("echo a\r\necho b"))
        assertNull(QuickCommands.sanitize("   "))
        assertNull(QuickCommands.sanitize("\n"))
    }
}
