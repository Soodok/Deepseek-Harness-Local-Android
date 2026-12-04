package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * runtime.zip 架构判定的**三分**语义（2026-11-30 反馈 8d4ebc518fc4）。
 *
 * 旧实现只有两态：`got != want` 就当"架构不符"，抛 EngineArchMismatchException。
 * 而 `got` 在"包读不出来"时同样是 -1（elfMachine 对非 ELF 头、空文件、截断文件
 * 一律返回 -1）→ 一个**拷到一半的 runtime.zip**会被报成"APK 自带架构错误，
 * 换正确 APK 才行"，用户照着提示重装也没用，监督循环还会因为"确定性故障"
 * 停止重试。反馈里 cacheDir/runtime.zip 只剩 23MB（完整约 146MB）正是这种现场。
 *
 * 三态把"读不出来"与"确实不匹配"分开：前者可修（重拷/重下），后者才需要换 APK。
 */
class RuntimeZipArchTest {

    @Test
    fun unreadableZipIsNotAnArchMismatch() {
        // 截断文件：找到 entry 但内容不是 ELF 头
        assertEquals(
            RuntimeZipArch.Verdict.UNREADABLE,
            RuntimeZipArch.classify(expected = 183, got = -1, entryFound = true, bytesRead = 0),
        )
        // 连 bin/node 条目都没有（比如 zip 目录区被截断）
        assertEquals(
            RuntimeZipArch.Verdict.UNREADABLE,
            RuntimeZipArch.classify(expected = 183, got = -1, entryFound = false, bytesRead = 0),
        )
    }

    @Test
    fun realMismatchStaysMismatch() {
        assertEquals(
            RuntimeZipArch.Verdict.MISMATCH,
            RuntimeZipArch.classify(expected = 183, got = 62, entryFound = true, bytesRead = 64),
        )
    }

    @Test
    fun matchingArchIsOk() {
        assertEquals(
            RuntimeZipArch.Verdict.OK,
            RuntimeZipArch.classify(expected = 183, got = 183, entryFound = true, bytesRead = 64),
        )
    }

    @Test
    fun unknownDeviceArchSkipsTheCheckInsteadOfFailing() {
        // 拿不到设备 ABI 时绝不能因此判罪（旧实现 want<=0 直接 return，等价于此）
        assertEquals(
            RuntimeZipArch.Verdict.OK,
            RuntimeZipArch.classify(expected = 0, got = 62, entryFound = true, bytesRead = 64),
        )
    }

    @Test
    fun truncatedElfHeaderIsUnreadableNotMismatch() {
        // 只读到 8 字节（EI_NIDENT 之后的 e_machine 还没到）—— 数据不全，不能当架构结论
        assertEquals(
            RuntimeZipArch.Verdict.UNREADABLE,
            RuntimeZipArch.classify(expected = 183, got = 62, entryFound = true, bytesRead = 8),
        )
    }
}

class RuntimeZipCopyTest {

    @Test
    fun halfCopiedAssetIsDetected() {
        // 反馈现场：完整 146MB，盘上只有 23MB。旧实现直接往 cacheDir/runtime.zip 写，
        // 被杀之后这份残骸会被当成完整资产去解包/读 ELF 头 → 报"架构不符"。
        assertTrue(
            "23MB/146MB 必须判为不完整",
            !RuntimeZipArch.copyComplete(total = 146L shl 20, done = 23L shl 20),
        )
    }

    @Test
    fun completeCopyPasses() {
        val n = 146L shl 20
        assertTrue(RuntimeZipArch.copyComplete(n, n))
    }

    @Test
    fun unknownSizeDoesNotBlockInstall() {
        // 拿不到 total 时不能因此拒绝安装（那会让某些设备永远装不上运行时）
        assertTrue(RuntimeZipArch.copyComplete(total = -1L, done = 123L))
        assertTrue(RuntimeZipArch.copyComplete(total = 0L, done = 0L))
    }
}
