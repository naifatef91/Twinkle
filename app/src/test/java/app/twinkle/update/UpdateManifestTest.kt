package app.twinkle.update

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The website build only downloads an update from an https link that comes with a SHA-256; otherwise it opens the page. */
class UpdateManifestTest {
    private val sha = "a".repeat(64)

    private fun json(apk: String? = "https://example.org/Twinkle-1.2.0-direct.apk", sha256: String? = sha, page: String? = "https://example.org/ar/download", code: Int = 4) =
        buildString {
            append("{\"versionCode\":$code,\"versionName\":\"1.2.0\"")
            apk?.let { append(",\"apk\":\"$it\"") }
            sha256?.let { append(",\"sha256\":\"$it\"") }
            page?.let { append(",\"page\":\"$it\"") }
            append(",\"notes\":{\"ar\":\"تحسينات\",\"en\":\"Fixes\"},\"future\":1}")
        }

    @Test fun aCompleteManifestIsKeptAsIs() {
        val m = UpdateManifests.parse(json())!!
        assertEquals(4, m.versionCode)
        assertEquals("1.2.0", m.versionName)
        assertEquals("https://example.org/Twinkle-1.2.0-direct.apk", m.apk)
        assertEquals(sha, m.sha256)
        assertEquals("تحسينات", UpdateManifests.notes(m, "ar"))
        assertEquals("Fixes", UpdateManifests.notes(m, "fr"))
    }

    @Test fun aDownloadWithoutHttpsOrFingerprintFallsBackToThePage() {
        for (m in listOf(
            UpdateManifests.parse(json(apk = "http://example.org/t.apk"))!!,
            UpdateManifests.parse(json(sha256 = null))!!,
            UpdateManifests.parse(json(sha256 = "1234"))!!,
        )) {
            assertNull(m.apk)
            assertNull(m.sha256)
            assertEquals("https://example.org/ar/download", m.page)
        }
        assertNull("an http page is dropped too", UpdateManifests.parse(json(page = "http://example.org/"))!!.page)
    }

    @Test fun notAManifestIsIgnored() {
        assertNull(UpdateManifests.parse("<html>404</html>"))
        assertNull(UpdateManifests.parse("{}"))
        assertNull(UpdateManifests.parse(json(code = 0)))
    }

    @Test fun onlyAHigherVersionCodeIsAnUpdate() {
        val m = UpdateManifests.parse(json(code = 4))!!
        assertTrue(UpdateManifests.isNewer(m, 3))
        assertFalse(UpdateManifests.isNewer(m, 4))
        assertFalse(UpdateManifests.isNewer(m, 5))
    }

    @Test fun anUppercaseFingerprintIsAccepted() {
        assertEquals(sha, UpdateManifests.parse(json(sha256 = sha.uppercase()))!!.sha256)
    }
}
