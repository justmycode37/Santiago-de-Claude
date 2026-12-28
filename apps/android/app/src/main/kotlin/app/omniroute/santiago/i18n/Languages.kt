package app.omniroute.santiago.i18n

import java.text.Collator
import java.text.Normalizer
import java.util.Locale
import org.json.JSONObject

/** Languages shipped with full offline support inside the APK (no machine translation needed). */
val BUNDLED_LANGUAGES: Set<String> = linkedSetOf("en", "de", "fr", "it")

/** Bundled languages with a dictionary in the release's versioned i18n directory. */
val OFFLINE_DICTIONARY_LANGUAGES: Set<String> = linkedSetOf("de", "fr", "it")

/** Fallback language catalog always available even before `assets/languages.json` is read. */
val DEFAULT_LANGUAGES: Map<String, String> =
    linkedMapOf(
        "en" to "English",
        "de" to "German",
        "fr" to "French",
        "it" to "Italian",
    )

/** Right-to-left target codes from `apps/web/src/translate.ts` (`RTL`). */
val RTL_LANGUAGES: Set<String> =
    setOf(
        "ar",
        "iw",
        "fa",
        "fa-AF",
        "ur",
        "ps",
        "sd",
        "ug",
        "yi",
        "dv",
        "ckb",
        "pa-Arab",
        "ms-Arab",
        "bal",
        "bm-Nkoo",
    )

/** Google Translate language codes whose BCP-47 tags differ (`apps/web/src/translate.ts` `TAGS`). */
private val LANGUAGE_TAGS: Map<String, String> =
    mapOf(
        "iw" to "he",
        "jw" to "jv",
        "zh-CN" to "zh-Hans",
        "zh-TW" to "zh-Hant",
        "pt" to "pt-BR",
        "ndc-ZW" to "ndc",
    )

private val LANGUAGE_ALIASES: Map<String, String> =
    mapOf(
        "he" to "iw",
        "jv" to "jw",
        "nb" to "no",
        "nn" to "no",
        "fil" to "tl",
        "mni" to "mni-Mtei",
    )

private val TRADITIONAL_CHINESE_RE = Regex("hant|-tw|-hk|-mo", RegexOption.IGNORE_CASE)
private val DIACRITICS_RE = Regex("\\p{M}+")
private val LANGUAGE_CODE_RE = Regex("^[a-zA-Z]{2,3}(?:-[a-zA-Z0-9]{2,8})?$")

fun isBundledLanguage(code: String): Boolean = code in BUNDLED_LANGUAGES

fun isRtlLanguage(code: String): Boolean = code in RTL_LANGUAGES

/** Standard BCP-47 tag for a Google Translate language code (`iw` -> `he`, `zh-CN` -> `zh-Hans`). */
fun languageTagOf(code: String): String = LANGUAGE_TAGS[code] ?: code

/** True only when `code` has a safe syntax and belongs to the bundled `languages.json` allowlist. */
fun isAllowedLanguageCode(code: String, allowedLanguages: Set<String>): Boolean =
    LANGUAGE_CODE_RE.matches(code) && code in allowedLanguages

/**
 * Resolves an OS/browser locale tag (`"de-CH"`, `"zh-Hant-TW"`, `"he-IL"`, `"nb-NO"`) to the supported Google Translate
 * code from [supported], or `null` if unknown (`apps/web/src/translate.ts` `fromTag`).
 */
fun resolveLanguageCode(tag: String?, supported: Set<String> = DEFAULT_LANGUAGES.keys): String? {
    if (tag.isNullOrBlank()) return null
    val cleaned = tag.trim().replace('_', '-')
    if (cleaned in supported) return cleaned
    supported
        .firstOrNull { it.equals(cleaned, ignoreCase = true) }
        ?.let {
            return it
        }

    val base = cleaned.substringBefore('-').lowercase(Locale.ROOT)
    if (base == "zh") {
        val zh = if (TRADITIONAL_CHINESE_RE.containsMatchIn(cleaned)) "zh-TW" else "zh-CN"
        return zh.takeIf { it in supported }
    }
    val alias = LANGUAGE_ALIASES[base]
    if (alias != null && alias in supported) return alias
    return base.takeIf { it in supported }
}

/**
 * Picks the base language to ask a backend/service for when among [offered] (e.g. `["de", "fr", "it", "en"]`), else
 * [fallback] (`apps/web/src/translate.ts` `APP_LANG.pick`).
 */
fun pickServiceLanguage(code: String, offered: Collection<String>, fallback: String = "en"): String {
    val base = languageTagOf(code).substringBefore('-').lowercase(Locale.ROOT)
    return if (base in offered) base else fallback
}

/** Diacritic-insensitive search folding (`apps/web/src/translate.ts` `fold`). */
fun foldLanguageSearch(text: String): String =
    Normalizer.normalize(text.replace('ß', 's'), Normalizer.Form.NFD).replace(DIACRITICS_RE, "").lowercase(Locale.ROOT)

/** Parses `assets/languages.json` (`{"de":"German", ...}`), guaranteeing [DEFAULT_LANGUAGES] are present. */
fun parseLanguagesJson(json: String): Map<String, String> {
    val out = LinkedHashMap<String, String>(DEFAULT_LANGUAGES)
    val obj = runCatching { JSONObject(json) }.getOrNull() ?: return out
    val keys = obj.keys().asSequence().toList().sorted()
    for (code in keys) {
        if (!LANGUAGE_CODE_RE.matches(code)) continue
        val name = obj.optString(code, "").trim()
        if (name.isNotEmpty()) out[code] = name
    }
    return out
}

private fun localeDisplayNameOrNull(code: String, inLanguage: String): String? {
    val targetTag = languageTagOf(code)
    val inTag = languageTagOf(inLanguage)
    val targetLocale = Locale.forLanguageTag(targetTag)
    val inLocale = Locale.forLanguageTag(inTag)
    if (targetLocale.language.isBlank() || inLocale.language.isBlank()) return null

    val raw = targetLocale.getDisplayName(inLocale).trim()
    if (raw.isEmpty()) return null
    if (
        raw.equals(code, ignoreCase = true) ||
            raw.equals(targetTag, ignoreCase = true) ||
            raw.equals(targetLocale.language, ignoreCase = true)
    ) {
        return null
    }
    // Guard against JVM falling back to English when asking for a language's own name in an unknown locale.
    if (code == inLanguage && code != "en") {
        val englishFallback = targetLocale.getDisplayName(Locale.ENGLISH).trim()
        val inLangSelf = inLocale.getDisplayLanguage(inLocale).trim()
        if (raw.equals(englishFallback, ignoreCase = true) && inLangSelf.equals(inLocale.language, ignoreCase = true)) {
            return null
        }
    }
    return raw.replaceFirstChar { if (it.isLowerCase()) it.titlecase(inLocale) else it.toString() }
}

/** Name of [code] in [appLanguage], falling back to the bundled English name (`apps/web/src/translate.ts` `label`). */
fun languageDisplayName(
    code: String,
    appLanguage: String,
    catalog: Map<String, String> = DEFAULT_LANGUAGES,
): String {
    val english = catalog[code] ?: DEFAULT_LANGUAGES[code] ?: code
    if (appLanguage == "en") return english
    return localeDisplayNameOrNull(code, appLanguage) ?: english
}

/** Self-name (autonym) of [code], e.g. `"Deutsch"`, `"Français"`, `"Italiano"`, `"العربية"`, `"日本語"`. */
fun languageSelfName(
    code: String,
    catalog: Map<String, String> = DEFAULT_LANGUAGES,
): String {
    if (code == "en") return "English"
    return localeDisplayNameOrNull(code, code) ?: catalog[code] ?: DEFAULT_LANGUAGES[code] ?: code
}

data class LanguageEntry(
    val code: String,
    val englishName: String,
    val localizedName: String,
    val selfName: String,
    val bundled: Boolean,
    val rtl: Boolean,
    val searchKey: String,
)

/**
 * Suggested languages shown at the top of the picker (`apps/web/src/translate.ts` `suggestions()`): English, the
 * device's configured languages, the active app language, and the Swiss national languages.
 */
fun suggestedLanguageCodes(
    catalog: Map<String, String>,
    currentLanguage: String,
    deviceLanguageTags: List<String> = listOf(Locale.getDefault().toLanguageTag()),
): List<String> {
    val supported = catalog.keys
    val out = ArrayList<String>(8)
    fun addIfSupported(code: String?) {
        if (code != null && code in supported && code !in out) out.add(code)
    }
    addIfSupported("en")
    for (tag in deviceLanguageTags) {
        addIfSupported(resolveLanguageCode(tag, supported))
    }
    addIfSupported(resolveLanguageCode(currentLanguage, supported) ?: currentLanguage)
    addIfSupported("de")
    addIfSupported("fr")
    addIfSupported("it")
    return out
}

/** Builds and locale-sorts all [LanguageEntry] items for `LanguageScreen`. */
fun buildLanguageEntries(
    catalog: Map<String, String>,
    appLanguage: String,
): List<LanguageEntry> {
    val entries = catalog.map { (code, englishName) ->
        val localized = languageDisplayName(code, appLanguage, catalog)
        val self = languageSelfName(code, catalog)
        val searchKey =
            foldLanguageSearch(
                listOf(code, languageTagOf(code), englishName, localized, self).joinToString(" "),
            )
        LanguageEntry(
            code = code,
            englishName = englishName,
            localizedName = localized,
            selfName = self,
            bundled = isBundledLanguage(code),
            rtl = isRtlLanguage(code),
            searchKey = searchKey,
        )
    }
    val collator = runCatching {
        Collator.getInstance(Locale.forLanguageTag(languageTagOf(appLanguage)))
    }
        .getOrElse { Collator.getInstance(Locale.ENGLISH) }
    return entries.sortedWith { a, b -> collator.compare(a.localizedName, b.localizedName) }
}

/**
 * Swiss locale tags that map to a bundled language when the device has no better match (Swiss German, Walser, Romansh).
 */
private val SWISS_LOCALE_FALLBACKS: Map<String, String> = mapOf("gsw" to "de", "wae" to "de", "rm" to "de")

/**
 * A language the app may offer on first launch, derived on-device from the phone's language list. [offline] is true for
 * English, German, French and Italian: they need no Google Translate and no consent. Anything else is only ever a
 * suggestion; selecting it and Google Translate consent stay with the user.
 */
data class DeviceLanguageSuggestion(val code: String, val offline: Boolean)

/**
 * Suggests the app language for [deviceLanguageTags] (ordered by device preference, `"de-CH"`, `"gsw-CH"`, `"es-ES"`).
 * Returns `null` when no tag maps to a supported language, so callers keep the product default (English). Pure and
 * offline: nothing is sent anywhere and nothing is applied; the caller decides what to do with it.
 *
 * Preference order: the first device language that maps to a supported code wins; Swiss-specific tags fall back to
 * German. With [preferOffline], a lower-ranked device language that is bundled beats a higher-ranked one that would
 * need Google Translate.
 */
fun suggestDeviceLanguage(
    deviceLanguageTags: List<String>,
    catalog: Map<String, String> = DEFAULT_LANGUAGES,
    preferOffline: Boolean = false,
): DeviceLanguageSuggestion? {
    val supported = catalog.keys
    val resolved = ArrayList<String>(deviceLanguageTags.size)
    for (tag in deviceLanguageTags) {
        val direct = resolveLanguageCode(tag, supported)
        val code =
            direct
                ?: SWISS_LOCALE_FALLBACKS[tag.trim().replace('_', '-').substringBefore('-').lowercase(Locale.ROOT)]
                    ?.takeIf { it in supported }
        if (code != null && code !in resolved) resolved.add(code)
    }
    val pick =
        if (preferOffline) resolved.firstOrNull { isBundledLanguage(it) } ?: resolved.firstOrNull()
        else resolved.firstOrNull()
    return pick?.let { DeviceLanguageSuggestion(it, isBundledLanguage(it)) }
}
