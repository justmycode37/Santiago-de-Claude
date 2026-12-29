package app.omniroute.santiago.data

import android.content.Context
import java.util.Locale
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * Lightweight runtime translator backed by `assets/i18n/{de,fr,it}.json`.
 *
 * Uses English source strings as lookup keys and supports `{1}`, `{2}`, ... placeholders.
 */
class I18n(
    val languageCode: String,
    private val translations: Map<String, String>,
) {
    /** Translates [key] and substitutes `{1}`, `{2}`, ... with [args]. */
    fun t(key: String, vararg args: Any): String {
        val template = translations[key] ?: key
        if (args.isEmpty()) return template
        var result = template
        args.forEachIndexed { index, arg ->
            result = result.replace("{${index + 1}}", arg.toString())
        }
        return result
    }

    val entryCount: Int
        get() = translations.size

    companion object {
        val ENGLISH = I18n("en", emptyMap())

        private val supportedAssetLanguages = setOf("de", "fr", "it")
        private val cache = HashMap<String, I18n>()

        fun resolveLanguageCode(
            preference: AppLanguage,
            systemLocale: Locale = Locale.getDefault(),
        ): String =
            when (preference) {
                AppLanguage.AUTO -> {
                    val sys = systemLocale.language.lowercase(Locale.ROOT)
                    if (sys in supportedAssetLanguages) sys else "en"
                }
                AppLanguage.EN -> "en"
                AppLanguage.DE -> "de"
                AppLanguage.FR -> "fr"
                AppLanguage.IT -> "it"
            }

        fun fromJson(languageCode: String, jsonText: String): I18n {
            val root = Json.parseToJsonElement(jsonText).jsonObject
            val map = HashMap<String, String>(root.size)
            for ((key, element) in root) {
                map[key] = element.jsonPrimitive.content
            }
            return I18n(languageCode, map)
        }

        @Synchronized
        fun load(
            context: Context,
            preference: AppLanguage,
            systemLocale: Locale = Locale.getDefault(),
        ): I18n {
            val code = resolveLanguageCode(preference, systemLocale)
            if (code == "en") return ENGLISH
            cache[code]?.let {
                return it
            }
            val loaded =
                try {
                    context.assets.open("i18n/$code.json").bufferedReader().use { reader ->
                        fromJson(code, reader.readText())
                    }
                } catch (_: Exception) {
                    ENGLISH
                }
            if (loaded.entryCount > 0) {
                cache[code] = loaded
            }
            return loaded
        }
    }
}
