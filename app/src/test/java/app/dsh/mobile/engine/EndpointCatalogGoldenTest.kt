package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Test

/**
 * 端点目录的等价性基线（v1.6.x 代码优化，2026-12-04）。
 *
 * ## 为什么需要它
 * EndpointCatalog 的 178 条端点原本是 2127 行数据字面量写在 GROUPS 里。
 * 拆分/搬迁这类纯数据改动最大的风险不是编译失败（编译器会挡），而是
 * 悄悄改坏文案、丢一条、把 method 写反 —— 这些都能编过，只有行为会变。
 *
 * 所以这里把拆分当时的完整目录固化在 resources/catalog/golden.txt，
 * 逐条比对全部字段（id / method / path / cap / perm / summary / params /
 * body / examples / limits），任一处不同即失败。
 *
 * ## 为什么不用 JSON
 * JVM 单测里 android.jar 的 org.json 全是未实现的桩（调用即抛
 * "not mocked"），所以黄金副本用扁平 key=value 文本。
 *
 * ## 更新规则
 * 改端点本来就要改 golden（那是真实变更）。但必须：① 先确认 GET /dev/help
 * 的对外行为确实变了；② 只改被影响的那几行；③ 提交信息写明「目录变更」。
 *
 * **反模式**：拆分重构后直接重新生成 golden 并提交 —— 那等于把「改坏了」
 * 和「本来就要改」变得无法区分，判据失效。
 */
class EndpointCatalogGoldenTest {

    private fun unescape(s: String): String {
        if (s.indexOf(0x5C.toChar()) < 0) return s
        val out = StringBuilder(s.length)
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (c == 0x5C.toChar() && i + 1 < s.length) {
                when (s[i + 1]) {
                    'n' -> { out.append('\n'); i += 2 }
                    'r' -> { out.append('\r'); i += 2 }
                    't' -> { out.append('\t'); i += 2 }
                    else -> { out.append(c); i += 1 }
                }
            } else {
                out.append(c); i += 1
            }
        }
        return out.toString()
    }

    private fun loadGolden(): List<String> {
        val stream = javaClass.classLoader!!.getResourceAsStream("catalog/golden.txt")
        if (stream == null) {
            fail("catalog/golden.txt 不在测试资源里")
            return emptyList()
        }
        val raw = stream.bufferedReader().use { it.readText() }
        val blocks = ArrayList<String>()
        val cur = StringBuilder()
        for (line in raw.lineSequence()) {
            if (line.startsWith("#")) continue
            if (line == "--") {
                if (cur.isNotEmpty()) { blocks += cur.toString(); cur.setLength(0) }
            } else if (line.isNotEmpty()) {
                cur.append(unescape(line)).append('\n')
            }
        }
        if (cur.isNotEmpty()) blocks += cur.toString()
        return blocks
    }

    /** 把一条 Entry 渲染成与 golden 完全同形的文本。 */
    private fun render(a: EndpointCatalog.Entry): String {
        val sb = StringBuilder()
        sb.append("id=").append(a.id).append('\n')
        sb.append("method=").append(a.method).append('\n')
        sb.append("path=").append(a.path).append('\n')
        sb.append("cap=").append(a.cap ?: "").append('\n')
        sb.append("perm=").append(a.perm ?: "").append('\n')
        sb.append("summary=").append(a.summary).append('\n')
        sb.append("params=").append(a.params ?: "").append('\n')
        sb.append("body=").append(a.body ?: "").append('\n')
        a.examples.forEachIndexed { j, x ->
            sb.append("example").append(j).append('=').append(x).append('\n')
        }
        sb.append("limits=").append(a.limits ?: "").append('\n')
        return sb.toString()
    }

    @Test
    fun everyEntryKeepsAllFields() {
        val expected = loadGolden()
        val actual = EndpointCatalog.all()

        assertEquals("端点总数变了", expected.size, actual.size)

        val problems = ArrayList<String>()
        for (i in expected.indices) {
            val got = render(actual[i])
            if (expected[i] != got) {
                val exp = expected[i].lines()
                val act = got.lines()
                val diffs = ArrayList<String>()
                val n = maxOf(exp.size, act.size)
                for (k in 0 until n) {
                    val x = exp.getOrNull(k) ?: "<missing>"
                    val y = act.getOrNull(k) ?: "<missing>"
                    if (x != y) diffs += "  line " + (k + 1) + ": want=" + x + " | got=" + y
                }
                problems += "#" + i + " " + actual[i].id + "\n" + diffs.take(6).joinToString("\n")
            }
        }
        if (problems.isNotEmpty()) {
            fail("端点目录与 golden 不一致（" + problems.size + "/" + expected.size + " 条）:\n" +
                problems.take(8).joinToString("\n"))
        }
    }

    /** 分组顺序也是对外行为（dev help 与能力名册按组渲染），一并锁住。 */
    @Test
    fun groupOrderAndNamesAreStable() {
        val roster = EndpointCatalog.renderRoster(null)
        val lines = roster.lineSequence().toList()
        assertEquals("能力名册分组数变了", 23, lines.size)
        val first = lines.first()
        assertEquals("首组不再是「感知」", "感知", first.substringAfter("- ").substringBefore(": "))
        assertEquals("首组第一条不再是 watch", true, first.contains("watch"))
    }
}
