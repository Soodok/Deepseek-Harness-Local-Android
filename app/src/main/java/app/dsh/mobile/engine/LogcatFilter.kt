package app.dsh.mobile.engine

/**
 * 反馈里的日志采集：过滤与分块，不碰 Android API（纯函数，可在 JVM 单测里跑）。
 *
 * 2026-12-08 的三条反馈（红魔 10 Air / beta.36）里，用户都勾了 logcat，
 * 但报告的 logcat 段全是 (logcat: no matching lines) —— 一条崩溃堆栈都没有，
 * 「一键批量装插件崩溃」只能靠引擎反复冷启这一条间接证据猜。
 *
 * 两个真实缺口：
 *  1. 主缓冲区按 TAG 过滤太窄（只看 app.dsh / engine / fatal / androidruntime）。
 *     native 崩溃的 libc / Fatal signal / tombstone 行全被丢掉。
 *  2. 崩溃专用缓冲区 logcat -b crash 从来没采过。它只放崩溃块，命中率高于文本扫描；
 *     但里面会有别的 App 的堆栈，必须按进程名剔掉，不能整段外发。
 *
 * 另外 filesDir/crash-last.txt（DshApp 的全局 UncaughtExceptionHandler 落的盘）
 * 此前从未进过报告 —— 它是 Java 崩溃唯一可靠的现场。
 *
 * 隐私边界：崩溃块只保留 Process: <本包名> 的，其余整块丢弃。
 */
object LogcatFilter {

    /** 本 App 的包名。只有它的崩溃块会被保留。 */
    const val PACKAGE = "app.dsh.mobile"

    /** 主缓冲区的保留关键字：本包 / 引擎 / 崩溃三类。 */
    private val MAIN_KEYWORDS = listOf(
        "app.dsh",
        "engine",
        "fatal",
        "androidruntime",
        "runtimeinstaller",
        "boottrace",
        "enginesupervisor",
        "libc",
        "sigsegv",
        "tombstone",
        "debuggerd",
    )

    /**
     * 主缓冲区里这一行要不要留。
     *
     * @param line 一整行 logcat（-v time 格式）。
     * @returns true = 保留。
     */
    fun keepMain(line: String): Boolean {
        if (line.isEmpty()) return false
        val l = line.lowercase()
        for (k in MAIN_KEYWORDS) {
            if (l.contains(k)) return true
        }
        return false
    }

    /**
     * 从崩溃缓冲区里抽出本进程的崩溃块。
     *
     * 分块：一个块从 FATAL EXCEPTION 开始，到下一个 FATAL EXCEPTION 结束。
     * 块内出现 Process: <包名>、或任意一行含本包名，整块保留；否则整块丢弃。
     *
     * @param raw 崩溃缓冲区原文。
     * @returns 要外发的文本；没有本进程块时为空串。
     */
    fun renderCrash(raw: String): String {
        if (raw.isEmpty()) return ""
        val kept = ArrayList<String>()
        var block = ArrayList<String>()
        var owned = false

        fun flush() {
            if (block.isNotEmpty() && owned) {
                kept.add(block.joinToString("\n"))
            }
            block = ArrayList()
            owned = false
        }

        for (line in raw.lineSequence()) {
            if (line.contains("FATAL EXCEPTION")) {
                flush()
                block.add(line)
                if (line.contains(PACKAGE)) owned = true
                continue
            }
            if (block.isEmpty()) {
                if (line.contains(PACKAGE)) kept.add(line)
                continue
            }
            block.add(line)
            if (line.contains(PACKAGE)) owned = true
            val idx = line.indexOf("Process: ")
            if (idx >= 0) {
                val proc = line.substring(idx + "Process: ".length).trim()
                owned = proc.startsWith(PACKAGE)
            }
        }
        flush()
        return kept.joinToString("\n\n")
    }

    /**
     * 组装报告里的日志段。
     *
     * 三段分别标注空值含义：no matching lines（采到了但没命中）、
     * empty（缓冲区本身为空）、none（本机没落过 Java 崩溃）。
     * 混成一句会让排查的人分不清「没崩」还是「没采到」。
     *
     * @param main 已过滤的主缓冲区文本。
     * @param crash 崩溃缓冲区原文。
     * @param javaCrash crash-last.txt 的内容。
     * @returns 报告用的日志段。
     */
    /**
     * 按**字节预算留尾部、按行边界**截断。
     *
     * ## 为什么要这个方法（2026-12-13 反馈 c33188d3e7ba / 6cd379f931ee）
     *
     * 两份反馈的日志段都停在半行：
     *
     *     ### logcat (last 300 lines, filtered)
     *     12-13 10:41:49.885 D/WindowManager(226
     *
     * 原因不是没采到，而是截断方式错了两层：
     *
     *  1. 调的是 `text.take(65536)` —— 取**前** 64 KB。日志是追加写的，
     *     最旧的行在头部、最新的在尾部；留头部等于把「刚才发生了什么」整段丢掉，
     *     只留下最久远的那半截。
     *  2. `take` 在任意字符处切断，不看行边界，于是最后一行变成半个行头。
     *
     * 这里改成：从**尾部**往回数满预算，再把落在中间的那一行整行丢弃，
     * 保证每一行都是完整的。
     *
     * @param text 原始多行文本。
     * @param maxBytes 字节预算（UTF-8）。
     * @returns 尾部若干完整行；空输入返回空串。
     */
    fun tailLines(text: String, maxBytes: Int): String {
        if (text.isEmpty()) return ""
        if (maxBytes <= 0) return ""
        // 逐字符累计 UTF-8 字节数，从尾部往前退到预算边界。
        val lines = text.split('\n')
        val kept = ArrayList<String>()
        var used = 0
        var i = lines.size - 1
        while (i >= 0) {
            val line = lines[i]
            val cost = utf8Len(line) + if (kept.isEmpty()) 0 else 1
            if (kept.isNotEmpty() && used + cost > maxBytes) break
            if (kept.isEmpty() && cost > maxBytes) {
                // 单行就超预算（超长 JSON 日志）：保留行首，按字节切。
                return cutToBytes(line, maxBytes)
            }
            kept.add(line)
            used += cost
            i--
        }
        if (kept.isEmpty()) return ""
        return kept.asReversed().joinToString("\n")
    }

    /** 一个字符串的 UTF-8 字节数（不分配字节数组）。 */
    private fun utf8Len(s: String): Int {
        var n = 0
        var i = 0
        while (i < s.length) {
            val c = s[i]
            n += when {
                c.code < 0x80 -> 1
                c.code < 0x800 -> 2
                Character.isHighSurrogate(c) && i + 1 < s.length ->
                    if (Character.isLowSurrogate(s[i + 1])) { i++; 4 } else 3
                else -> 3
            }
            i++
        }
        return n
    }

    /** 把一行按字节预算切到行首（保留开头，供超长单行兜底用）。 */
    private fun cutToBytes(line: String, maxBytes: Int): String {
        var n = 0
        var i = 0
        while (i < line.length) {
            val c = line[i]
            val cost = when {
                c.code < 0x80 -> 1
                c.code < 0x800 -> 2
                Character.isHighSurrogate(c) && i + 1 < line.length &&
                    Character.isLowSurrogate(line[i + 1]) -> 4
                else -> 3
            }
            if (n + cost > maxBytes) break
            n += cost
            i += if (cost == 4) 2 else 1
        }
        return line.substring(0, i) + "...(truncated)"
    }

    fun render(main: String, crash: String, javaCrash: String): String = buildString {
        append("### crash-last.txt\n")
        append(javaCrash.ifEmpty { "(crash-last: none)" })
        append("\n\n### logcat (crash buffer)\n")
        val blocks = renderCrash(crash)
        append(blocks.ifEmpty { "(crash buffer: empty)" })
        append("\n\n### logcat (main buffer)\n")
        append(main.ifEmpty { "(logcat: no matching lines)" })
    }
}
