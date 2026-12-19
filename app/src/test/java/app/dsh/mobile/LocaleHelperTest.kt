package app.dsh.mobile

import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Locale

class LocaleHelperTest {
    @Test
    fun `system Taiwan Chinese keeps the Taiwan region`() {
        assertEquals("zh-TW", LocaleHelper.resolveLanguage(null, Locale.TAIWAN))
        assertEquals("zh-TW", LocaleHelper.resolveLanguage(null, Locale.forLanguageTag("zh-Hant")))
        assertEquals(Locale.TAIWAN, LocaleHelper.resourceLocale("zh-TW"))
    }

    @Test
    fun `saved simplified Chinese wins over a Traditional Chinese system`() {
        assertEquals("zh", LocaleHelper.resolveLanguage("zh", Locale.TAIWAN))
        assertEquals(Locale.SIMPLIFIED_CHINESE, LocaleHelper.resourceLocale("zh"))
    }

    @Test
    fun `saved Traditional Chinese wins over an English system`() {
        assertEquals("zh-TW", LocaleHelper.resolveLanguage("zh-TW", Locale.ENGLISH))
    }

    @Test
    fun `unsupported values still fall back to English`() {
        assertEquals("en", LocaleHelper.resolveLanguage("invalid", Locale.GERMANY))
        assertEquals("en", LocaleHelper.resolveLanguage(null, Locale.JAPAN))
        assertEquals("de", LocaleHelper.resolveLanguage(null, Locale.GERMANY))
        assertEquals("zh", LocaleHelper.resolveLanguage(null, Locale.SIMPLIFIED_CHINESE))
    }
}
