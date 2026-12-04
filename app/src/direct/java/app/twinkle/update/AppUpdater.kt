package app.twinkle.update

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Log
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.IntentSenderRequest
import app.twinkle.BuildConfig
import app.twinkle.install.ApkInstaller
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/**
 * Website build (APK shared outside Google Play): updates come from the website's version.json
 * (BuildConfig.UPDATE_MANIFEST_URL, see [UpdateManifest]).
 *
 * On launch the app looks at most every 12 hours ([checkIfDue]); "Check" in Settings always looks. When a newer
 * version is listed with a direct https link and a SHA-256, "Update" downloads it here, checks the fingerprint and
 * hands it to the system installer (the user confirms; Android also requires the same signing key). Without a
 * direct link, or if the download fails, "Update" opens the website's download page instead.
 */
object AppUpdater {
    private const val TAG = "TwinkleUpdate"
    private const val MAX_MANIFEST = 64 * 1024
    private const val MAX_APK = 300L * 1024 * 1024

    private val _state = MutableStateFlow<UpdateState>(UpdateState.Idle)
    val state: StateFlow<UpdateState> get() = _state

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    @Volatile private var manifest: UpdateManifest? = null
    private var job: Job? = null

    /** The newer version's name and notes, for the home-screen card. */
    fun available(lang: String): Pair<String, String?>? = manifest?.let { it.versionName to UpdateManifests.notes(it, lang) }

    /** Looks for an update unless it already did in the last 12 hours (or one is already found). */
    fun checkIfDue(ctx: Context) {
        if (_state.value is UpdateState.Available || _state.value is UpdateState.Downloading || _state.value is UpdateState.Downloaded) return
        if (UpdatePrefs.due(ctx)) check(ctx)
    }

    fun check(ctx: Context) {
        if (BuildConfig.UPDATE_MANIFEST_URL.isEmpty() || job?.isActive == true) return
        val app = ctx.applicationContext
        _state.value = UpdateState.Checking
        job = scope.launch {
            _state.value = runCatching {
                val m = UpdateManifests.parse(fetchText(BuildConfig.UPDATE_MANIFEST_URL)) ?: throw IOException("not an update manifest")
                UpdatePrefs.checked(app)
                if (UpdateManifests.isNewer(m, BuildConfig.VERSION_CODE)) {
                    manifest = m
                    UpdateState.Available(m.versionCode, null, m.versionName)
                } else UpdateState.UpToDate
            }.getOrElse {
                Log.w(TAG, "update check failed", it)
                UpdateState.Failed
            }
        }
    }

    /** Downloads and verifies the update, or opens the download page when there is no usable direct link. */
    fun start(ctx: Context, @Suppress("UNUSED_PARAMETER") launcher: ActivityResultLauncher<IntentSenderRequest>) {
        val m = manifest ?: return check(ctx)
        val app = ctx.applicationContext
        val url = m.apk
        val sha = m.sha256
        if (url == null || sha == null) { openPage(app, m); return }
        if (job?.isActive == true) return
        _state.value = UpdateState.Downloading(0)
        job = scope.launch {
            val ok = runCatching { download(url, sha, apkFile(app)) }
                .onFailure { Log.w(TAG, "update download failed", it) }
                .isSuccess
            if (ok) _state.value = UpdateState.Downloaded
            else {
                // The site may only offer its own download page (e.g. a Drive link): send the user there.
                _state.value = UpdateState.Available(m.versionCode, null, m.versionName)
                openPage(app, m)
            }
        }
    }

    /** Hands the verified APK to the system installer; asks for the "install unknown apps" permission first if needed. */
    fun install(ctx: Context) {
        val app = ctx.applicationContext
        val file = apkFile(app)
        if (!file.isFile) { _state.value = UpdateState.Failed; return }
        if (!ApkInstaller.canInstall(app)) { ApkInstaller.openAllowSourceSettings(app); return }
        scope.launch {
            runCatching { ApkInstaller.install(app, Uri.fromFile(file), "Twinkle-update.apk") }
                .onFailure { Log.w(TAG, "update install failed", it); _state.value = UpdateState.Failed }
        }
    }

    fun onFlowDeclined() {}

    /** "Later" on the home-screen card: hide it until a newer version than this one appears. */
    fun dismiss(ctx: Context) {
        (state.value as? UpdateState.Available)?.let { UpdatePrefs.dismiss(ctx, it.versionCode) }
    }

    private fun apkFile(ctx: Context) = File(File(ctx.cacheDir, "update").apply { mkdirs() }, "Twinkle-update.apk")

    private fun openPage(ctx: Context, m: UpdateManifest) {
        val page = m.page ?: return
        runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(page)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    private fun open(url: String): HttpURLConnection {
        require(UpdateManifests.isHttps(url)) { "update links must be https" }
        return (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 10_000
            readTimeout = 20_000
            instanceFollowRedirects = true // stays on https: HttpURLConnection does not follow a switch to http
            setRequestProperty("Cache-Control", "no-cache")
        }
    }

    private fun fetchText(url: String): String {
        val c = open(url)
        try {
            if (c.responseCode != 200) throw IOException("HTTP ${c.responseCode}")
            val bytes = c.inputStream.use { it.readNBytesCompat(MAX_MANIFEST + 1) }
            if (bytes.size > MAX_MANIFEST) throw IOException("manifest too large")
            return String(bytes, Charsets.UTF_8)
        } finally { c.disconnect() }
    }

    /** Streams [url] into [dest] while hashing it; keeps the file only if the SHA-256 matches [sha256]. */
    private fun download(url: String, sha256: String, dest: File) {
        dest.delete()
        val c = open(url)
        try {
            if (c.responseCode != 200) throw IOException("HTTP ${c.responseCode}")
            val total = c.contentLengthLong
            if (total > MAX_APK) throw IOException("update too large")
            val md = MessageDigest.getInstance("SHA-256")
            var done = 0L
            c.inputStream.use { input ->
                dest.outputStream().use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        done += n
                        if (done > MAX_APK) throw IOException("update too large")
                        md.update(buf, 0, n); out.write(buf, 0, n)
                        if (total > 0) _state.value = UpdateState.Downloading((done * 100 / total).toInt().coerceIn(0, 100))
                    }
                }
            }
            val got = md.digest().joinToString("") { "%02x".format(java.util.Locale.ROOT, it) }
            if (got != sha256) throw IOException("SHA-256 mismatch: got $got")
        } catch (e: Exception) {
            dest.delete()
            throw e
        } finally { c.disconnect() }
    }

    private fun java.io.InputStream.readNBytesCompat(max: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buf = ByteArray(8 * 1024)
        while (out.size() < max) {
            val n = read(buf, 0, minOf(buf.size, max - out.size()))
            if (n < 0) break
            out.write(buf, 0, n)
        }
        return out.toByteArray()
    }
}
