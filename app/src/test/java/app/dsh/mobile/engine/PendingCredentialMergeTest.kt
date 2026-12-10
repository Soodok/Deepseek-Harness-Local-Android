package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 引导填的 DeepSeek key 合并进 `.credentials.yaml`（2026-12）。
 *
 * 写坏这个文件，引擎整个起不来（credentials-local 解析失败 = 必需插件激活失败），
 * 所以钉死：只改 `refs.DEEPSEEK_API_KEY` 一行、别的原样保留、认不出就不动。
 */
class PendingCredentialMergeTest {

    private val key = "sk-0123456789abcdef"

    @Test fun emptyStoreGetsVersionAndRefs() {
        assertEquals("version: 1\nrefs:\n  DEEPSEEK_API_KEY: \"$key\"\n", PendingCredential.merge(null, key))
        assertEquals("version: 1\nrefs:\n  DEEPSEEK_API_KEY: \"$key\"\n", PendingCredential.merge("\n", key))
    }

    @Test fun replacesExistingRefAndKeepsTheRest() {
        val before = """
            |# user comment
            |version: 1
            |refs:
            |  OPENAI_API_KEY: "sk-other"
            |  DEEPSEEK_API_KEY: "sk-old"
            |records:
            |  client-connection/browser-session:
            |    kind: grant
            |""".trimMargin()
        val after = PendingCredential.merge(before, key)!!
        assertTrue(after.contains("  DEEPSEEK_API_KEY: \"$key\"\n"))
        assertTrue(!after.contains("sk-old"))
        assertTrue(after.contains("# user comment\n"))
        assertTrue(after.contains("  OPENAI_API_KEY: \"sk-other\"\n"))
        assertTrue(after.contains("records:\n  client-connection/browser-session:\n    kind: grant\n"))
    }

    @Test fun insertsIntoExistingRefsWithItsIndent() {
        val before = "version: 1\nrefs:\n    OPENAI_API_KEY: x\nrecords: {}\n"
        assertEquals(
            "version: 1\nrefs:\n    DEEPSEEK_API_KEY: \"$key\"\n    OPENAI_API_KEY: x\nrecords: {}\n",
            PendingCredential.merge(before, key),
        )
    }

    @Test fun appendsRefsSectionWhenMissing() {
        val before = "version: 1\nrecords:\n  a/b:\n    kind: grant\n"
        assertEquals(before + "refs:\n  DEEPSEEK_API_KEY: \"$key\"\n", PendingCredential.merge(before, key))
    }

    @Test fun leavesUnknownLayoutsAlone() {
        // 预发布的扁平写法：引擎自己会提示迁移，这里不替它改
        assertNull(PendingCredential.merge("DEEPSEEK_API_KEY: sk-old\n", key))
        // 行内 refs
        assertNull(PendingCredential.merge("version: 1\nrefs: {A: b}\n", key))
        // 多行块标量
        assertNull(PendingCredential.merge("version: 1\nrefs:\n  DEEPSEEK_API_KEY: |\n    sk-old\n", key))
        // 不认识的版本
        assertNull(PendingCredential.merge("version: 2\nrefs:\n  A: b\n", key))
    }

    @Test fun quotesSpecialCharacters() {
        val odd = "sk-a\"b\\c"
        assertEquals(
            "version: 1\nrefs:\n  DEEPSEEK_API_KEY: \"sk-a\\\"b\\\\c\"\n",
            PendingCredential.merge(null, odd),
        )
    }
}
