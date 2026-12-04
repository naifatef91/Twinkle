package app.twinkle.update

import app.twinkle.engine.wireJson
import kotlinx.serialization.Serializable

/**
 * The website build's update file, served at BuildConfig.UPDATE_MANIFEST_URL (version.json next to the APK):
 *
 * ```json
 * {
 *   "versionCode": 4,
 *   "versionName": "1.2.0",
 *   "apk": "https://twinkle.msnit-international.com/downloads/Twinkle-1.2.0-direct.apk",
 *   "sha256": "<64 hex characters of the APK>",
 *   "page": "https://twinkle.msnit-international.com/ar/download",
 *   "notes": { "ar": "…", "en": "…", "fr": "…" }
 * }
 * ```
 *
 * `./gradlew :app:directUpdateManifest` writes it (and the APK under that name) into dist/.
 * The app downloads [apk] itself only when it is https and comes with a [sha256]; otherwise "Update" opens [page].
 * Android refuses to install an update that is not signed with the app's own key, whatever this file says.
 */
@Serializable
data class UpdateManifest(
    val versionCode: Int = 0,
    val versionName: String = "",
    val apk: String? = null,
    val sha256: String? = null,
    val page: String? = null,
    val notes: Map<String, String> = emptyMap(),
)

object UpdateManifests {
    private val SHA256 = Regex("[0-9a-fA-F]{64}")

    /**
     * Parses and cleans [text]: null when it is not a manifest. A download link without https or without a
     * well-formed fingerprint is dropped (the app then sends people to [UpdateManifest.page] instead), and so is a
     * page link that is not https.
     */
    fun parse(text: String): UpdateManifest? {
        val m = runCatching { wireJson.decodeFromString(UpdateManifest.serializer(), text) }.getOrNull() ?: return null
        if (m.versionCode <= 0) return null
        val directOk = m.apk != null && isHttps(m.apk) && m.sha256 != null && m.sha256.matches(SHA256)
        return m.copy(
            apk = m.apk.takeIf { directOk },
            sha256 = m.sha256?.lowercase().takeIf { directOk },
            page = m.page?.takeIf { isHttps(it) },
        )
    }

    fun isNewer(m: UpdateManifest, currentVersionCode: Int): Boolean = m.versionCode > currentVersionCode

    /** Release notes in [lang], falling back to English, then to whatever is there. */
    fun notes(m: UpdateManifest, lang: String): String? =
        (m.notes[lang] ?: m.notes["en"] ?: m.notes.values.firstOrNull())?.trim()?.takeIf { it.isNotEmpty() }

    fun isHttps(url: String): Boolean = url.startsWith("https://", ignoreCase = true) && url.length > "https://".length
}
