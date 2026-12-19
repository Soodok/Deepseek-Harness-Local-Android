package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream

class PluginStagingRepairTest {
    @get:Rule val tmp = TemporaryFolder()

    private val digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private val metadata = """{"version":"1.0.0","tgz":"demo.tgz","sha256":"$digest"}"""
    private val staged get() = tmp.root.resolve("demo-staged.tgz")

    private fun repair(json: String = metadata, source: () -> InputStream = { "abc".byteInputStream() }) =
        ProfilePluginProvisioner.repairStaged(tmp.root, setOf("mobile-layout")) { path ->
            when (path) {
                "mobile-layout/bundle.json" -> json.byteInputStream()
                "mobile-layout/demo.tgz" -> source()
                else -> throw FileNotFoundException(path)
            }
        }

    @Test fun repairsMissingEmptyTruncatedAndSameLengthCorruptionOnlyOnce() {
        val other = tmp.newFile("old-staged.tgz").apply { writeText("unrelated") }
        assertEquals(1, repair())
        for (bad in listOf("", "a", "xyz")) {
            staged.writeText(bad)
            assertEquals(1, repair())
            assertEquals("abc", staged.readText())
            assertEquals(0, repair { error("valid staged file must not be rewritten") })
        }
        assertEquals("unrelated", other.readText())
    }

    @Test fun coldStartSkipsNonemptyFilesAndStillChecksNewCopies() {
        staged.writeText("xyz")
        assertFalse(StagedArchive.restore(staged, digest, verifyExisting = false) { error("unexpected read") })
        assertEquals("xyz", staged.readText())
        val missing = tmp.root.resolve("missing.tgz")
        assertThrows(IOException::class.java) {
            StagedArchive.restore(missing, digest, verifyExisting = false) { "bad".byteInputStream() }
        }
        assertFalse(missing.exists())
        assertEquals(listOf(staged.name), tmp.root.list()!!.toList())
    }

    @Test fun legacyMetadataWithoutDigestComparesAgainstBundledBytes() {
        val legacy = """{"version":"1.0.0","tgz":"demo.tgz"}"""
        staged.writeText("xyz")
        assertEquals(1, repair(legacy))
        assertEquals("abc", staged.readText())
        assertEquals(0, repair(legacy))
    }

    @Test fun interruptedCopyAndWrongDigestLeaveOriginalInPlaceAndNoTempFile() {
        staged.writeText("original")
        assertThrows(IOException::class.java) {
            repair {
                object : ByteArrayInputStream("a".toByteArray()) {
                    override fun read(b: ByteArray, off: Int, len: Int): Int {
                        if (available() > 0) return super.read(b, off, len)
                        assertEquals("original", staged.readText())
                        throw IOException("interrupted")
                    }
                }
            }
        }
        assertThrows(IOException::class.java) { repair { "wrong".byteInputStream() } }
        assertEquals("original", staged.readText())
        assertEquals(listOf(staged.name), tmp.root.list()!!.toList())
    }

    @Test fun brokenBundlesAreReportedEvenWhenAnotherPackageWasRepaired() {
        val failure = assertThrows(IOException::class.java) {
            ProfilePluginProvisioner.repairStaged(tmp.root, setOf("mobile-layout", "remote-hub")) { path ->
                when (path) {
                    "mobile-layout/bundle.json" -> metadata.byteInputStream()
                    "mobile-layout/demo.tgz" -> "abc".byteInputStream()
                    else -> throw FileNotFoundException(path)
                }
            }
        }
        assertTrue(failure.message.orEmpty().contains("remote-hub"))
        assertEquals("abc", staged.readText())
        assertThrows(IOException::class.java) { repair("{}") }
        assertThrows(IOException::class.java) { repair(metadata.replace("demo.tgz", "../demo.tgz")) }
    }

    @Test fun policyOnlyChangesWhenObsoleteKeysExistAndRetainsExplicitDenials() {
        val file = tmp.root.resolve("pnpm-workspace.yaml")
        assertFalse(PluginCenter.repairPnpmWorkspace(file))
        assertFalse(file.exists())
        val keep = "packages:\n  - .\nallowBuilds:\n  disabled: false\n"
        file.writeText("onlyBuiltDependencies:\n  - @scope/old\n" + keep)
        assertTrue(PluginCenter.repairPnpmWorkspace(file))
        assertEquals(keep, file.readText())
        assertFalse(PluginCenter.repairPnpmWorkspace(file))
    }

    @Test fun unreadableOrInvalidPolicyDoesNotLookClean() {
        val directory = tmp.newFolder("pnpm-workspace.yaml")
        assertThrows(IOException::class.java) { PluginCenter.repairPnpmWorkspace(directory) }
        val invalid = tmp.newFile("invalid.yaml").apply { writeBytes(byteArrayOf(0xff.toByte())) }
        assertThrows(IOException::class.java) { PluginCenter.repairPnpmWorkspace(invalid) }
    }

    @Test fun failedAtomicReplacementPropagatesAndCleansUpOnlyItsOwnTempFile() {
        val target = tmp.newFolder("pnpm-workspace.yaml")
        val marker = target.resolve("keep").apply { writeText("old") }
        assertThrows(IOException::class.java) {
            replacePluginFileAtomically(target) { it.writeText("new") }
        }
        assertEquals("old", marker.readText())
        assertEquals(listOf(target.name), tmp.root.list()!!.toList())
    }
}
