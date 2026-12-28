package app.dsh.mobile.engine

import android.util.Log
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.nio.file.FileVisitResult
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.SimpleFileVisitor
import java.nio.file.attribute.BasicFileAttributes
import java.util.UUID

/**
 * 会话回收站（v1.7.7）。
 *
 * ## 为什么必须放在 sessions/ 之外
 *
 * 引擎的会话持久化会递归扫描 sessions/ 下所有 session.v4.jsonl.zstd，再用文件头里的
 * cwd 反推它「应该」躺在哪个 cwd-slug 目录里（assertStoredIdentity）。旧版回收站建在
 * sessions/.trash-<stamp>-<mode>/，里面是 <session-id>/session.v4.jsonl.zstd —— 路径与
 * 推断不符，于是引擎报：
 *
 *   workspace (@deepseek-ai/dsh-workspace): Error: corrupt session log
 *     ".../sessions/.trash-20261112-102907-delete/session-xxx/session.v4.jsonl.zstd":
 *     header id "session-xxx" and cwd identify ".../sessions/--<cwd-slug>--/session-xxx/..."
 *
 * → dsh-workspace 激活失败 → workspaceRegistry 服务缺失 → session-controller /
 * workspace-controller / ui-deliverables 全部 pending。真机 2026-11-12：在
 * 「诊断与维护」里删一次对话，引擎就半残（4 entries did not activate）。
 */
object SessionTrash {

    private const val TAG = "SessionTrash"

    /** 回收站根目录名（相对 DSH_HOME）。 */
    const val ROOT = ".trash-sessions"

    /** 旧版回收站前缀：曾建在 sessions/ 里，必须迁走。 */
    const val LEGACY_PREFIX = ".trash-"

    fun root(home: File): File = File(home, ROOT)

    /** 新建一次删除的回收站目录：<home>/.trash-sessions/<stamp>-<mode> */
    fun newDir(home: File, stamp: String, mode: String): File {
        val base = root(home)
        if (Files.isSymbolicLink(base.toPath())) throw IOException("Invalid trash directory")
        return File(base, "$stamp-$mode-${UUID.randomUUID()}")
    }

    // Deleting or copying a tree must not follow links into another conversation.
    private fun removeTree(root: File) {
        Files.walkFileTree(root.toPath(), object : SimpleFileVisitor<Path>() {
            override fun visitFile(file: Path, attrs: BasicFileAttributes): FileVisitResult {
                Files.delete(file)
                return FileVisitResult.CONTINUE
            }

            override fun postVisitDirectory(dir: Path, exc: IOException?): FileVisitResult {
                if (exc != null) throw exc
                Files.delete(dir)
                return FileVisitResult.CONTINUE
            }
        })
    }

    private fun sameBytes(source: Path, target: Path): Boolean {
        if (!Files.isRegularFile(target, NOFOLLOW_LINKS) || Files.size(source) != Files.size(target)) return false
        return Files.newInputStream(source).use { input ->
            DataInputStream(Files.newInputStream(target)).use { output ->
                val a = ByteArray(64 * 1024)
                val b = ByteArray(a.size)
                var n = input.read(a)
                while (n >= 0) {
                    output.readFully(b, 0, n)
                    for (i in 0 until n) if (a[i] != b[i]) return false
                    n = input.read(a)
                }
                output.read() == -1
            }
        }
    }

    // A previous cross-volume move may have copied only part of a directory.
    // Fill missing entries and verify the whole source before removing anything.
    // A conflicting file is never overwritten.
    private fun syncTree(source: Path, target: Path) {
        Files.walkFileTree(source, object : SimpleFileVisitor<Path>() {
            override fun preVisitDirectory(dir: Path, attrs: BasicFileAttributes): FileVisitResult {
                val dest = target.resolve(source.relativize(dir))
                if (Files.notExists(dest, NOFOLLOW_LINKS)) Files.createDirectory(dest)
                if (!Files.isDirectory(dest, NOFOLLOW_LINKS)) throw IOException("Invalid trash destination")
                return FileVisitResult.CONTINUE
            }

            override fun visitFile(file: Path, attrs: BasicFileAttributes): FileVisitResult {
                if (!attrs.isRegularFile) throw IOException("Unsupported trash entry")
                val dest = target.resolve(source.relativize(file))
                if (Files.notExists(dest, NOFOLLOW_LINKS)) Files.copy(file, dest, NOFOLLOW_LINKS)
                if (!sameBytes(file, dest)) throw IOException("Trash copy mismatch")
                return FileVisitResult.CONTINUE
            }
        })
    }

    internal fun move(source: File, dest: File): Boolean {
        if (!Files.notExists(dest.toPath(), NOFOLLOW_LINKS)) return false
        if (source.renameTo(dest)) return true
        val staging = File(dest.parentFile, ".copy-${UUID.randomUUID()}")
        try {
            syncTree(source.toPath(), staging.toPath())
            if (!staging.renameTo(dest)) return false
            removeTree(source)
            return true
        } finally {
            if (Files.exists(staging.toPath(), NOFOLLOW_LINKS)) runCatching { removeTree(staging) }
        }
    }

    /**
     * 把旧版 sessions/.trash-* 迁到新位置。
     *
     * 幂等；没有旧目录时只做一次 listFiles（成本可忽略）。**必须能自愈**：
     * 用户手机上已经躺着旧回收站，只改新代码不清旧目录，引擎仍然起不来。
     *
     * @return 迁走的目录数
     */
    fun migrateLegacy(home: File): Int {
        val sessions = File(home, "sessions")
        val legacy = sessions.listFiles()?.filter {
            it.name.startsWith(LEGACY_PREFIX) && Files.isDirectory(it.toPath(), NOFOLLOW_LINKS)
        }.orEmpty()
        if (legacy.isEmpty() || Files.isSymbolicLink(root(home).toPath())) return 0
        var n = 0
        for (d in legacy) {
            val dest = File(root(home), d.name)
            val ok = runCatching {
                dest.parentFile?.mkdirs()
                if (Files.notExists(dest.toPath(), NOFOLLOW_LINKS)) {
                    move(d, dest)
                } else {
                    try {
                        syncTree(d.toPath(), dest.toPath())
                    } catch (_: IOException) {
                        // A conflicting snapshot might contain other deleted chats.
                        return@runCatching move(d, newDir(home, "legacy", "retry"))
                    }
                    removeTree(d)
                    true
                }
            }.getOrElse {
                Log.w(TAG, "migrate ${d.name} failed: ${it.message}")
                false
            }
            if (ok) n++
        }
        if (n > 0) Log.i(TAG, "migrated $n legacy trash dir(s) out of sessions/")
        return n
    }

    /** 清掉超过 keepDays 天的回收站目录，返回清掉的目录数。 */
    fun purge(home: File, keepDays: Int): Int {
        if (Files.isSymbolicLink(root(home).toPath())) return 0
        val cutoff = System.currentTimeMillis() - keepDays * 24L * 3600_000L
        var n = 0
        root(home).listFiles()?.forEach { f ->
            if (!Files.isDirectory(f.toPath(), NOFOLLOW_LINKS)) return@forEach
            if (f.lastModified() > cutoff) return@forEach
            if (runCatching { removeTree(f) }.isSuccess) n++
        }
        if (n > 0) Log.i(TAG, "purged $n expired trash dir(s)")
        return n
    }
}
