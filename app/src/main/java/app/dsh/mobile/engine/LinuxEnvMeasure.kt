package app.dsh.mobile.engine

import java.io.File
import java.nio.file.Files

/**
 * 目录体积与文件数的**单趟**统计。
 *
 * 为什么单独一个对象：它必须能脱离 Android 运行时做单测。
 * [LinuxEnvironmentManager] 的 companion 在类初始化时会读 `Build.SUPPORTED_ABIS`
 * 挑资产名，JVM 单测里那是 null —— 把纯函数留在那里就等于让它无法被测试，
 * 而这段逻辑恰好是最容易写错口径的地方（链接重复计数、目录算不算条目）。
 *
 * 实际调用点只有一个：[LinuxEnvironmentManager.measure]。
 */
object LinuxEnvMeasure {

    /**
     * 累加 [dir] 下的体积与文件数。
     *
     * 口径：
     *  · 只统计普通文件（目录不算条目）；
     *  · 符号链接**不**计体积 —— 它指向的内容已经算在真实文件上了，
     *    顺着 `length()` 会把同一份数据重复计一遍；
     *  · 链接本身仍算一个条目（与 `find -type f` 的实际观感一致）。
     *
     * 目录不存在时返回 (0, 0)：调用方据此显示破折号，而不是把「没有」当「0 字节」。
     */
    fun of(dir: File): Pair<Long, Int> {
        var bytes = 0L
        var files = 0
        dir.walkTopDown().forEach { f ->
            if (f.isFile) {
                files++
                if (!Files.isSymbolicLink(f.toPath())) bytes += f.length()
            }
        }
        return bytes to files
    }
}
