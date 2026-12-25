package app.twinkle.ui

import android.content.Context
import android.content.res.Configuration
import android.os.LocaleList
import java.util.Locale

/**
 * The app writes numbers with Western digits everywhere: sizes and speeds (Format.kt), the PC pairing code,
 * IP addresses and the version already are. Under Arabic the system would format "%d" in string resources
 * with Arabic-Indic digits, so one screen mixed "٠ ملف" with "1". Asking for the Latin numbering system
 * (-u-nu-latn) keeps the language and the right-to-left layout, and only changes the digits.
 */
fun Context.withLatinDigits(): Context {
    val current = resources.configuration.locales
    val latin = (0 until current.size()).map { i ->
        val l = current[i]
        if (l.getUnicodeLocaleType("nu") == "latn") l
        else Locale.Builder().setLocale(l).setUnicodeLocaleKeyword("nu", "latn").build()
    }
    val config = Configuration(resources.configuration).apply { setLocales(LocaleList(*latin.toTypedArray())) }
    return createConfigurationContext(config)
}
