package com.linktomac.android

import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import android.os.Build
import android.os.LocaleList
import java.util.Locale

data class AppLanguage(val code: String, val nativeName: String)

object LanguageManager {
    private const val PREFS_NAME = "linktomac"
    private const val KEY_LANGUAGE = "language_code"
    private const val CODE_SYSTEM = "system"

    val SUPPORTED: List<AppLanguage> = listOf(
        AppLanguage(CODE_SYSTEM, "System default"),
        AppLanguage("en", "English"),
        AppLanguage("fr", "Français"),
        AppLanguage("es", "Español"),
        AppLanguage("de", "Deutsch"),
        AppLanguage("nl", "Nederlands"),
        AppLanguage("it", "Italiano"),
        AppLanguage("ko", "한국어")
    )

    fun getSelectedCode(context: Context): String {
        val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_LANGUAGE, CODE_SYSTEM)
            ?: CODE_SYSTEM
        return if (SUPPORTED.any { it.code == raw }) raw else CODE_SYSTEM
    }

    fun setLanguage(context: Context, code: String) {
        val normalized = if (SUPPORTED.any { it.code == code }) code else CODE_SYSTEM
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_LANGUAGE, normalized)
            .apply()
        applyLocale(context, normalized)
    }

    fun applySavedLanguage(context: Context) {
        val saved = getSelectedCode(context)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (saved == CODE_SYSTEM) return
            try {
                val lm = context.getSystemService(LocaleManager::class.java) ?: return
                if (lm.applicationLocales.isEmpty) {
                    lm.applicationLocales = LocaleList.forLanguageTags(saved)
                }
            } catch (_: Throwable) {
                // Ignore if system LocaleManager is unavailable.
            }
            return
        }
        applyLegacyLocale(context, saved)
    }

    private fun applyLocale(context: Context, code: String) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            try {
                val lm = context.getSystemService(LocaleManager::class.java)
                val locales = if (code == CODE_SYSTEM) {
                    LocaleList.getEmptyLocaleList()
                } else {
                    LocaleList.forLanguageTags(code)
                }
                lm?.applicationLocales = locales
            } catch (_: Throwable) {
                applyLegacyLocale(context, code)
            }
        } else {
            applyLegacyLocale(context, code)
        }
    }

    @Suppress("DEPRECATION")
    private fun applyLegacyLocale(context: Context, code: String) {
        try {
            val locale = if (code == CODE_SYSTEM) {
                val sysConfig = Resources.getSystem().configuration
                sysConfig.locales.get(0) ?: Locale.getDefault()
            } else {
                Locale.forLanguageTag(code)
            }
            Locale.setDefault(locale)
            val res = context.resources
            val config = Configuration(res.configuration)
            config.setLocale(locale)
            res.updateConfiguration(config, res.displayMetrics)
        } catch (_: Throwable) {
            // Keep running with current resources if locale update fails.
        }
    }
}
