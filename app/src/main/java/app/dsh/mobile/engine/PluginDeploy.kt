package app.dsh.mobile.engine

import android.util.Log
import java.io.File

/**
 * 把内置插件文件部署到引擎目录（「重装后自愈」语义），并**验证真的写进去了**。
 *
 * ## 为什么单独抽出来并加读回校验
 *
 * 私人反馈库 709664af21e8：用户把 `profiles/web/package.json` 手动改成 777 之后
 * 「插件全部变成关闭状态」，日志里同时出现
 *
 * ```
 * 本轮运行失败 agent "...": agent/request proposed reasoning effort "off"
 *   after step preparation fixed "extra_high"; use agent.model.select() before step preparation
 * ```
 *
 * 这条报错的成因是**旧版插件文件被当成新版用**：`fast-mode.mjs` 的早期版本在
 * `agent/request` 里改 reasoningEffort，而 0.2.2 起引擎在 `prepareRequest` 里对
 * 「pre-step 定死的 selection」与「request 瀑布改出来的配置」做了严格相等断言，
 * 于是每一步都 throw、整轮对话失败。
 *
 * 旧实现（`EngineConfig.deployOne`）有三个失守窗口，任何一个都会留下旧文件：
 * ① `dst.writeText(text)` 没有包 runCatching —— 写失败直接抛；
 * ② 调用方用一个**整块** `runCatching` 包住 `listOf(...).forEach`，
 *    前一个文件抛错会**中断后面全部插件**的部署（是不是本文件、坏没坏都无从得知）；
 * ③ 写完不读回校验，只打一行 `plugin deployed` —— 写了个空文件也会显示成功。
 *
 * ## 做法
 *
 * - 每个文件独立 try/catch：一个失败不影响其余；
 * - 写完**读回比对**；不等则把目标改名 `.stale-<时间戳>`（改名只需目录写权限，
 *   不需要读旧文件——这正是「旧属主 600 读不了但目录归 app」的解法）后重写一次；
 * - 两次都不等 → 返回 [Outcome.FAILED] 并 `Log.e`，由调用方汇总成一行可 grep 的告警。
 */
object PluginDeploy {
    private const val TAG = "PluginDeploy"

    /** 部署结果。测试要断言的是这四种状态本身，不是日志文本。 */
    enum class Outcome {
        /** 目标已是最新内容（长度与内容都比过）。 */
        UNCHANGED,

        /** 原本缺失或过期，已写入且读回校验通过。 */
        WRITTEN,

        /** 第一次没写成功（多半是旧属主/权限），改名后重写成功。 */
        REWRITTEN_AFTER_RENAME,

        /** 两次都没能写出期望内容。 */
        FAILED,
    }

    /**
     * 部署一个文本文件。
     *
     * @param dst 目标文件（父目录会自动创建）。
     * @param text 期望的完整内容。
     * @param now 改名用的时间戳（单测注入固定值）。
     */
    fun deploy(dst: File, text: String, now: Long = System.currentTimeMillis()): Outcome =
        deploy(dst, text, now, writer = null)

    /**
     * 带写入注入的版本：单测用它模拟「`writeText` 没抛错、但磁盘内容并不对」
     * （空间不足、目标被换成目录、SELinux 拒写之后又落回旧内容等）。
     *
     * 这是**读回校验存在的唯一理由**：没有这条注入缝，「读回没生效」这种破坏
     * 在测试里根本不会被触发，断言就是假绿。
     */
    internal fun deploy(
        dst: File,
        text: String,
        now: Long = System.currentTimeMillis(),
        writer: ((File, String) -> Unit)?,
    ): Outcome {
        dst.parentFile?.mkdirs()
        // 先比长度再比内容：长度不等必然过期，免去读文件（启动路径上有十几个插件文件）。
        val expectedLen = text.toByteArray(Charsets.UTF_8).size.toLong()
        if (dst.isFile && dst.length() == expectedLen &&
            runCatching { dst.readText() == text }.getOrDefault(false)
        ) {
            markReadable(dst)
            return Outcome.UNCHANGED
        }
        if (writeAndVerify(dst, text, writer)) {
            markReadable(dst)
            return Outcome.WRITTEN
        }
        // 第一次没成：把坏文件改名挪开（改名只要目录写权限），再写一次。
        val aside = File(dst.parentFile, dst.name + ".stale-" + now)
        // 文件与目录都先改名挪开，再原地重建：改名只要**目录**写权限，
        // 读不动的旧文件（旧属主 600）也能挪走；顺带把"名字被目录占住"这种
        // 脏状态清掉。改名失败才退化为删除。
        val moved = runCatching { dst.exists() && dst.renameTo(aside) }.getOrDefault(false)
        if (moved) {
            Log.w(TAG, "deploy: stale file moved aside -> " + aside.name)
            pruneStaleSiblings(dst)
        } else {
            runCatching { dst.delete() }
        }
        if (writeAndVerify(dst, text, writer)) {
            markReadable(dst)
            return Outcome.REWRITTEN_AFTER_RENAME
        }
        Log.e(TAG, "deploy: FAILED to write " + dst.absolutePath + " (expected " + expectedLen + " bytes)")
        return Outcome.FAILED
    }

    /**
     * 写一次并读回比对。
     *
     * 读回是必须的：`writeText` 在空间不足、目标被替换成目录、SELinux 拒写等情形下
     * 可能"没抛错但内容不对"，而这正是「插件看起来部署过了、其实还是旧的」的来源。
     */
    private fun writeAndVerify(dst: File, text: String, writer: ((File, String) -> Unit)?): Boolean = runCatching {
        if (writer != null) writer(dst, text) else dst.writeText(text)
        dst.isFile && dst.length() == text.toByteArray(Charsets.UTF_8).size.toLong() &&
            dst.readText() == text
    }.getOrDefault(false)

    /**
     * 挪开的旧件只留最近 2 份。
     *
     * 为什么要有上限：这个路径在「每次启动都写不进去」的设备上会不断累积
     * `*.stale-<时间戳>`，十几个插件 × 每次启动 → 目录会被垃圾塞满，而且这些文件名
     * 不会出现在 overlay 的精确引用里，纯属占地方。
     */
    private fun pruneStaleSiblings(dst: File) {
        runCatching {
            val prefix = dst.name + ".stale-"
            dst.parentFile?.listFiles { f -> f.name.startsWith(prefix) }
                ?.sortedByDescending { it.name }
                ?.drop(2)
                ?.forEach { runCatching { it.delete() } }
        }
    }

    private fun markReadable(dst: File) {
        runCatching { dst.setReadable(true, false) }
        runCatching { dst.setReadable(true, true) }
    }
}
