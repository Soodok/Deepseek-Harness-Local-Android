package app.dsh.mobile.engine

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

class DataExportPreferencesTest {
    @get:Rule val files = TemporaryFolder()

    private fun layout(home: File) = BackupLayout(home, files.root, null, home.resolve("workspaces"))

    @Test
    fun portablePreferencesRoundTripWithoutOverwritingLocalSettings() {
        val source = files.newFolder()
        val archive = files.newFile()
        val settings = mapOf(
            "native_chat_ui" to mapOf("mode" to "light", "displaySize" to "relaxed"),
            "dsh_ui" to mapOf("page_scale" to 105, "lan_web_password" to "private", "lan_web_access" to true),
            "app_locale" to mapOf("locale" to "zh"),
            "native_chat_drafts" to mapOf("session-id" to "private draft"),
        )
        val summary = archive.outputStream().use {
            DataExport.exportTo(layout(source), it, "test", "test", { settings[it].orEmpty() })
        }
        assertEquals(4, summary.preferenceCount)
        ZipFile(archive).use { zip ->
            fun json(name: String) = JSONObject(zip.getInputStream(zip.getEntry(name))
                .bufferedReader().use { it.readText() })
            assertEquals(2, json("manifest.json").getInt("schemaVersion"))
            val stored = json("app-preferences.json")
            assertEquals(setOf("page_scale"), stored.getJSONObject("dsh_ui").keys().asSequence().toSet())
            assertFalse(stored.has("native_chat_drafts"))
        }

        val local = mutableMapOf("native_chat_ui" to mutableMapOf<String, Any>("mode" to "dark"))
        val restored = DataExport.importFrom(layout(files.newFolder()), archive, { incoming ->
            BackupPreferences.merge(incoming, { local[it].orEmpty() }) { store, values ->
                local.getOrPut(store) { mutableMapOf() }.putAll(values)
            }
        })
        assertEquals(3, restored.preferenceCount)
        assertEquals(mapOf("mode" to "dark", "displaySize" to "relaxed"), local["native_chat_ui"])
        assertEquals(mapOf("page_scale" to 105), local["dsh_ui"])
        assertEquals(mapOf("locale" to "zh"), local["app_locale"])
    }

    @Test
    fun schemaOneStillRestoresSessionFiles() {
        val destination = files.newFolder()
        val archive = zip("manifest.json" to """{"schemaVersion":1}""", "sessions/old" to "history")
        val restored = DataExport.importFrom(layout(destination), archive, { error("unexpected preference write") })
        assertEquals(0, restored.preferenceCount)
        assertEquals(1, restored.sessionFiles)
        assertEquals("history", File(destination, "sessions/old").readText())
    }

    @Test
    fun restoreOnlyAcceptsAllowlistedKeysAndValues() {
        val archive = zip("app-preferences.json" to """
            {"dsh_ui":{"lan_web_password":"private","lan_web_access":true,"page_scale":"105"},
             "native_chat_ui":{"mode":true,"mood":"arbitrary","displaySize":"compact"},
             "other":{"token":"private"}}
        """.trimIndent())
        val restored = DataExport.importFrom(layout(files.newFolder()), archive, {
            assertEquals(mapOf("native_chat_ui" to mapOf("displaySize" to "compact")), it)
            1
        })
        assertEquals(1, restored.preferenceCount)
    }

    @Test
    fun restoreKeepsEveryChatPalette() {
        for (mood in listOf("mist", "plum", "system", "gblue", "ggreen", "gneutral", "mono")) {
            val archive = zip("app-preferences.json" to """{"native_chat_ui":{"mood":"$mood"}}""")
            var restored: Map<String, Map<String, Any>>? = null
            DataExport.importFrom(layout(files.newFolder()), archive, { restored = it; 1 })
            assertEquals(mood, mapOf("native_chat_ui" to mapOf("mood" to mood)), restored)
        }
    }

    @Test
    fun invalidPreferenceEntryFailsBeforeWritingSessionFiles() {
        val destination = files.newFolder()
        for (invalid in listOf("{", " ".repeat(BackupPreferences.MAX_BYTES + 1))) {
            val archive = zip("sessions/new" to "history", "app-preferences.json" to invalid)
            assertThrows(DataExport.ImportException::class.java) {
                DataExport.importFrom(layout(destination), archive, { error("unexpected preference write") })
            }
            assertFalse(File(destination, "sessions/new").exists())
        }
    }

    private fun zip(vararg entries: Pair<String, String>): File = files.newFile().also { archive ->
        ZipOutputStream(archive.outputStream()).use { zip ->
            for ((name, data) in entries) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(data.toByteArray())
                zip.closeEntry()
            }
        }
    }
}
