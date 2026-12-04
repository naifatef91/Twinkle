package app.twinkle.update

import android.content.Context

/** When the app last looked for an update, and which version the user said "later" to. Shared by both builds. */
object UpdatePrefs {
    private const val FILE = "twinkle_update"
    private const val LAST_CHECK = "last_check_ms"
    private const val DISMISSED = "dismissed_version"
    /** Looked at on launch at most this often; "Check" in Settings always looks. */
    const val EVERY_MS = 12L * 60 * 60 * 1000

    private fun prefs(ctx: Context) = ctx.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    fun due(ctx: Context, now: Long = System.currentTimeMillis()): Boolean = now - prefs(ctx).getLong(LAST_CHECK, 0L) >= EVERY_MS
    fun checked(ctx: Context, now: Long = System.currentTimeMillis()) = prefs(ctx).edit().putLong(LAST_CHECK, now).apply()

    fun dismissedVersion(ctx: Context): Int = prefs(ctx).getInt(DISMISSED, 0)
    fun dismiss(ctx: Context, versionCode: Int) = prefs(ctx).edit().putInt(DISMISSED, versionCode).apply()
}
