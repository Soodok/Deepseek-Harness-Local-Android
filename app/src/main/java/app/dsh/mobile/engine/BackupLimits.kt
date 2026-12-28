package app.dsh.mobile.engine

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

internal class BackupSizeException(val reason: String, detail: String) : IOException("$reason: $detail")

/** Use actual device resources, not a fixed file, archive or entry-count ceiling. */
internal object BackupLimits {
    private const val MIB = 1024L * 1024
    private const val HEADROOM = 64 * MIB

    fun add(used: Long, size: Long): Long {
        if (size < 0L || used < 0L || used > Long.MAX_VALUE - size) {
            throw IOException("Invalid ZIP size")
        }
        return used + size
    }

    fun checkSpace(needed: Long, available: Long) {
        if (needed < 0 || available < HEADROOM || needed > available - HEADROOM) {
            throw BackupSizeException("backup_space", "required=$needed available=$available reserve=$HEADROOM")
        }
    }

    private fun heapAvailable(): Long = Runtime.getRuntime().run {
        maxMemory() - (totalMemory() - freeMemory())
    }

    // Estimate headroom for the ZIP central directory, path whitelist and restore plan.
    // Recheck while scanning since path lengths and the remaining heap vary by device.
    fun checkIndex(entries: Int, available: Long = heapAvailable()) {
        if (entries < 0 || available < 16 * MIB + entries * 384L) {
            throw BackupSizeException("backup_memory", "entries=$entries available=$available")
        }
    }

    fun cache(input: InputStream, target: File) {
        target.outputStream().use { out ->
            input.copyTo(ArchiveOutput(out) { target.usableSpace }, 128 * 1024)
        }
    }

    /** Check actual compressed bytes periodically. The caller owns the underlying stream. */
    class ArchiveOutput(
        private val sink: OutputStream,
        private val available: (() -> Long)?,
    ) : OutputStream() {
        private var checkedRemaining = 0L

        private fun reserve(size: Int) {
            if (available == null) return
            if (size > checkedRemaining) {
                val free = available()
                checkSpace(size.toLong(), free)
                // This is a sampling interval, not extra required free space.
                checkedRemaining = minOf(free - HEADROOM, maxOf(8 * MIB, size.toLong()))
            }
            checkedRemaining -= size
        }

        override fun write(b: Int) {
            reserve(1)
            sink.write(b)
        }

        override fun write(b: ByteArray, off: Int, len: Int) {
            reserve(len)
            sink.write(b, off, len)
        }

        override fun flush() = sink.flush()
    }
}
