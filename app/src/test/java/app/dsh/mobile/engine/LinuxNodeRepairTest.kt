package app.dsh.mobile.engine

import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class LinuxNodeRepairTest {
    @get:Rule val temp = TemporaryFolder()
    private val range = "^24.22.3 || >=26.13.1"
    private val pin = "24.23.0"

    @Test
    fun ubuntuArchiveMatchesDshAndOfficialArtifact() {
        val archive = LinuxRootfsCatalog.nodeTarball
        assertEquals(true, LinuxNodeMetadata(archive.version, range).compatible)
        assertEquals("24.23.0", archive.version)
        val arm = archive.urls.first().endsWith("-arm64.tar.xz")
        val name = "node-v24.23.0-linux-${if (arm) "arm64" else "x64"}.tar.xz"
        assertTrue(archive.urls.all { it.endsWith("/v24.23.0/$name") })
        assertTrue("https://nodejs.org/dist/v24.23.0/$name" in archive.urls)
        assertEquals(if (arm) 31_143_308L else 32_290_768L, archive.bytes)
        assertEquals(
            if (arm) "2887a787e600588c0bac69748f8544b5627aff1e6957634225e6f59940297d7b"
            else "2fc22187ff0f84142061112bb34fa8e1f5161172f0735b8aa98ba45917fa2369",
            archive.sha256,
        )
    }

    @Test
    fun upgradeRequiresKnownIncompatibilityAndMatchingLiveVersion() {
        fun upgrade(header: String?, live: String? = header, requirement: String? = range) =
            LinuxNodeRepair.canUpgrade(LinuxNodeMetadata(header, requirement), live, pin)
        assertTrue(upgrade("24.9.0"))
        assertTrue(upgrade("24.22.2"))
        for (v in listOf("24.22.3", pin, "24.25.0", "25.0.0", "26.13.0", "26.13.1", "27.1.0")) {
            assertFalse(v, upgrade(v))
        }
        assertFalse(upgrade(null, "24.9.0"))
        assertFalse(upgrade("24.9.0", null))
        assertFalse(upgrade("24.9.0", "26.14.0"))
        assertFalse(upgrade("24.9.0", requirement = null))
        assertFalse(upgrade("24.9.0", requirement = ">=30"))
        assertFalse(LinuxNodeRepair.canUpgrade(LinuxNodeMetadata("24.9.0", range), "24.9.0", "24.10.0"))
    }

    private fun tree(name: String, version: String): File = temp.newFolder(name).apply {
        resolve("bin").mkdirs()
        resolve("bin/node").apply { writeText(version); setExecutable(true) }
        resolve("include/node").mkdirs()
        resolve("include/node/node_version.h").writeText(version)
        resolve("lib/node_modules/custom").mkdirs()
        resolve("lib/node_modules/custom/index.js").writeText(name)
        resolve("bin/custom").writeText(name)
        resolve("etc/npmrc").apply { parentFile!!.mkdirs(); writeText(name) }
    }

    private fun checkTree(target: File, version: String) {
        assertEquals(version, target.resolve("bin/node").readText())
        assertEquals(version, target.resolve("include/node/node_version.h").readText())
        for (path in listOf("bin/custom", "lib/node_modules/custom/index.js", "etc/npmrc")) {
            assertEquals(path, "original", target.resolve(path).readText())
        }
    }

    @Test
    fun upgradePreservesUserFilesEvenOnNameCollision() {
        val target = tree("original", "24.9.0")
        LinuxNodeRepair.publish(tree("candidate", pin), target, { true }) { true }
        checkTree(target, pin)
    }

    @Test
    fun failedPostInstallProbeRestoresBothOriginalFiles() {
        val target = tree("original", "24.9.0")
        var checked = false
        assertThrows(IllegalStateException::class.java) {
            LinuxNodeRepair.publish(tree("candidate", pin), target, { true }) {
                checkTree(target, pin)
                checked = true
                false
            }
        }
        assertTrue(checked)
        checkTree(target, "24.9.0")
        assertTrue(target.resolve("bin/node").canExecute())
    }

    @Test
    fun failureReplacingSecondFileRestoresTheExecutable() {
        val target = tree("original", "24.9.0")
        val candidate = tree("candidate", pin)
        assertThrows(java.io.IOException::class.java) {
            LinuxNodeRepair.publish(candidate, target, {
                Files.delete(candidate.resolve("include/node/node_version.h").toPath())
                true
            }) { true }
        }
        checkTree(target, "24.9.0")
    }

    @Test
    fun containerStartingDuringDownloadPreventsPublication() {
        val target = tree("original", "24.9.0")
        assertThrows(IllegalStateException::class.java) {
            LinuxNodeRepair.publish(tree("candidate", pin), target, { false }) { true }
        }
        checkTree(target, "24.9.0")
        assertTrue(LinuxNodeRepair.usesRoot("/data/data/app/files/linux/distros/alpine\u0000/lib", "alpine"))
        assertFalse(LinuxNodeRepair.usesRoot("/data/user/0/app/files/linux/distros/alpine323/bin", "alpine"))
    }

    @Test
    fun failedFirstInstallDoesNotLeaveASeeminglyReadyTree() {
        val target = temp.root.resolve("node")
        assertThrows(IllegalStateException::class.java) {
            LinuxNodeRepair.publish(tree("candidate", pin), target, { true }) { false }
        }
        assertFalse(target.exists())
    }

    @Test
    fun missingBinaryDoesNotCostTheUserTheirPrefix() {
        val target = tree("original", "24.9.0")
        Files.delete(target.resolve("bin/node").toPath())
        LinuxNodeRepair.publish(tree("candidate", pin), target, { true }) { true }
        checkTree(target, pin)
    }

    @Test
    fun alpineRepairsOnlyDamagedToolsAndThePackageOwningTheBundle() {
        val root = temp.newFolder("alpine")
        val curl = root.resolve("usr/bin/curl").apply {
            parentFile!!.mkdirs()
            writeText("curl")
            setExecutable(true)
        }
        val ca = root.resolve("etc/ssl/certs/ca-certificates.crt").apply {
            parentFile!!.mkdirs()
            createNewFile()
        }
        assertEquals(listOf("bash", "ca-certificates-bundle"), LinuxNodeRepair.damagedApkBase(root))
        assertFalse(LinuxNodeRepair.canRebuildCa(root))
        root.resolve("usr/sbin/update-ca-certificates").apply {
            parentFile!!.mkdirs()
            writeText("update")
            setExecutable(true)
        }
        assertTrue(LinuxNodeRepair.canRebuildCa(root))
        ca.writeText("bundle")
        assertFalse(LinuxNodeRepair.canRebuildCa(root))
        assertTrue(LinuxNodeRepair.probeReady(ca))
        assertFalse(LinuxNodeRepair.probeReady(object : File(curl.path) {
            override fun canExecute() = false
        }))
        assertEquals(listOf("bash"), LinuxNodeRepair.damagedApkBase(root))
    }

    @Test
    fun alpineUsesTheInstalledProviderAndNeverRunsAnUnscopedFix() {
        assertEquals(listOf("add", "--no-progress", "--no-chown", "nodejs"),
            LinuxNodeRepair.apkNodeArgs(null, executable = false))
        assertEquals(listOf("fix", "--reinstall", "--no-progress", "--no-chown", "nodejs-current"),
            LinuxNodeRepair.apkNodeArgs("nodejs-current", executable = false))
        assertEquals(listOf("upgrade", "--no-progress", "--no-chown", "nodejs"),
            LinuxNodeRepair.apkNodeArgs("nodejs", executable = true))
        assertThrows(IllegalArgumentException::class.java) {
            LinuxNodeRepair.apkNodeArgs(null, executable = true)
        }
    }
}
