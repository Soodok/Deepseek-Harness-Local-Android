package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LinuxNodeMetadataTest {
    @Test
    fun alpineVersionBelongsToTheNodePackage() {
        val lines = sequenceOf("P:nodejs-dev", "V:20.1.0-r0", "", "P:nodejs", "V:24.22.3-r2")
        assertEquals("24.22.3", LinuxNodeMetadata.apkVersion(lines))
        assertNull(LinuxNodeMetadata.apkVersion(sequenceOf("P:nodejs", "", "P:curl", "V:8.0.0-r0")))
        assertNull(LinuxNodeMetadata.apkVersion(sequenceOf("P:nodejs", "V:24.22.3-rc.1-r0")))
    }

    @Test
    fun officialTarballVersionRequiresAllThreeHeaderFields() {
        val fields = listOf("#define NODE_MAJOR_VERSION 24", "#define NODE_MINOR_VERSION 9",
            "#define NODE_PATCH_VERSION 0")
        assertEquals("24.9.0", LinuxNodeMetadata.headerVersion(fields.asSequence()))
        assertNull(LinuxNodeMetadata.headerVersion(fields.dropLast(1).asSequence()))
    }

    @Test
    fun dsh03RangeExcludesNode25AndEarly26() {
        val range = "^24.22.3 || >=26.13.1"
        for (version in listOf("22.23.4", "24.9.0", "24.22.2", "25.9.0", "26.13.0")) {
            assertEquals(version, false, LinuxNodeMetadata(version, range).compatible)
        }
        for (version in listOf("24.22.3", "24.23.0", "26.13.1", "27.0.0")) {
            assertEquals(version, true, LinuxNodeMetadata(version, range).compatible)
        }
        assertNull(LinuxNodeMetadata(null, range).compatible)
        assertNull(LinuxNodeMetadata("24.9.0", null).compatible)
        assertNull(LinuxNodeMetadata("24.9.0", ">=30").compatible)
    }
}
