package app.omniroute.santiago.i18n

/**
 * Pure text rules ported from `apps/web/src/translate.ts`: number masking/unmasking, unit/code preservation, HTML
 * entity decoding, Swiss transport terminology fixes, and static-allowlist lookup.
 */
object TranslateRules {
    private val LETTER_RE = Regex("\\p{L}")
    // Matches standalone numbers ("4", "12:40", "4.7", "1'000") without touching "S1", "1st", "3D", or "{1}".
    private val NUM_RE = Regex("(?<![\\p{L}\\d{])\\d+(?:[.,:'’]\\d+)*(?![\\p{L}\\d}])")
    private val PLACEHOLDER_RE = Regex("\\{(\\d+)\\}")
    private val UNITS_RE = Regex("(?<![\\p{L}])(?:m|km|min|h|s|CHF|kg|kWh|km/h)(?![\\p{L}])")
    private val CODE_ONLY_RE = Regex("^[\\p{Lu}\\d{}\\s·/-]{1,8}$")
    private val ENTITY_RE = Regex("&(amp|lt|gt|quot|#39|apos|#x27);", RegexOption.IGNORE_CASE)

    // Defense-in-depth patterns never allowed across the network even if misconfigured.
    private val URL_RE = Regex("^[a-zA-Z][a-zA-Z0-9+.-]*://")
    private val EMAIL_RE = Regex("\\b[^\\s@]+@[^\\s@]+\\.[^\\s@]{2,}\\b")
    private val COORD_PAIR_RE = Regex("[-+]?\\d{1,2}\\.\\d{3,}\\s*[,;/\\s]\\s*[-+]?\\d{1,3}\\.\\d{3,}")

    // Swiss public-transport terminology adjustments (`apps/web/src/translate.ts` `FIXES`).
    private val FIXES: Map<String, List<Pair<Regex, String>>> =
        mapOf(
            "de" to
                listOf(
                    Regex("ß") to "ss",
                    Regex("\\bBucht\\b") to "Kante",
                    Regex("\\bBuchten\\b") to "Kanten",
                    Regex("\\bFahrkarten\\b") to "Billette",
                    Regex("\\bFahrkarte\\b") to "Billett",
                    Regex("\\bWanderung\\b") to "Fussweg",
                    Regex("\\bFahrrad\\b") to "Velo",
                    Regex("\\bFahrräder\\b") to "Velos",
                    Regex("\\bBahnsteig\\b") to "Gleis",
                ),
            "fr" to
                listOf(
                    Regex("\\bBaie\\b") to "Quai",
                    Regex("\\bbaie\\b") to "quai",
                    Regex("\\bplate-forme\\b") to "voie",
                    Regex("\\bPlate-forme\\b") to "Voie",
                ),
            "it" to
                listOf(
                    Regex("\\bBaia\\b") to "Corsia",
                    Regex("\\bbaia\\b") to "corsia",
                    Regex("\\bpiattaforma\\b") to "binario",
                    Regex("\\bPiattaforma\\b") to "Binario",
                ),
        )

    data class SplitText(val lead: String, val core: String, val trail: String)

    data class MaskedText(val masked: String, val numbers: List<String>)

    fun splitWhitespace(src: String): SplitText {
        var start = 0
        val endLimit = src.length
        while (start < endLimit && src[start].isWhitespace()) start++
        if (start == endLimit) return SplitText(src, "", "")
        var end = endLimit
        while (end > start && src[end - 1].isWhitespace()) end--
        return SplitText(src.substring(0, start), src.substring(start, end), src.substring(end))
    }

    /**
     * Matches `worth(s)` in `apps/web/src/translate.ts`: non-empty, bounded length, and contains at least one letter.
     */
    fun isWorthTranslating(text: String): Boolean = text.length in 1 until 4500 && LETTER_RE.containsMatchIn(text)

    fun hasPlaceholders(text: String): Boolean = PLACEHOLDER_RE.containsMatchIn(text)

    /** Replaces standalone numbers with `{1}`, `{2}`, ... (`apps/web/src/translate.ts` `NUM`). */
    fun maskNumbers(core: String): MaskedText {
        val nums = ArrayList<String>(2)
        val masked =
            NUM_RE.replace(core) { match ->
                nums.add(match.value)
                "{${nums.size}}"
            }
        return MaskedText(masked, nums)
    }

    /**
     * Restores `{1}`, `{2}`, ... with [numbers] when every placeholder is preserved once (`apps/web/src/translate.ts`
     * `unmask`). Returns `null` if any placeholder was lost or duplicated.
     */
    fun unmaskNumbers(translated: String, numbers: List<String>): String? {
        if (numbers.isEmpty()) return translated
        for (i in 1..numbers.size) {
            val token = "{$i}"
            val first = translated.indexOf(token)
            if (first < 0 || translated.indexOf(token, first + token.length) >= 0) return null
        }
        return PLACEHOLDER_RE.replace(translated) { match ->
            val index = match.groupValues[1].toIntOrNull()
            if (index != null && index in 1..numbers.size) numbers[index - 1] else match.value
        }
    }

    /**
     * True when [masked] consists only of numbers and invariant units (`"620 m"`, `"1 h 04 min"`, `"CHF 16"`) or short
     * uppercase codes (`"A"`, `"IC {1}"`, `"S26"`, `"WC"`) (`apps/web/src/translate.ts` `unitsOnly`).
     */
    fun isUnitsOrCodeOnly(masked: String): Boolean {
        val withoutTokensAndUnits = masked.replace(PLACEHOLDER_RE, "").replace(UNITS_RE, "")
        if (!LETTER_RE.containsMatchIn(withoutTokensAndUnits)) return true
        return CODE_ONLY_RE.matches(masked)
    }

    fun decodeHtmlEntities(text: String): String =
        ENTITY_RE.replace(text) { match ->
            when (match.groupValues[1].lowercase()) {
                "amp" -> "&"
                "lt" -> "<"
                "gt" -> ">"
                "quot" -> "\""
                "#39",
                "apos",
                "#x27" -> "'"
                else -> match.value
            }
        }

    fun applyFixes(language: String, text: String): String {
        val rules = FIXES[language] ?: return text
        return rules.fold(text) { acc, (re, replacement) -> acc.replace(re, replacement) }
    }

    fun cleanMachineTranslation(language: String, raw: String): String = applyFixes(language, decodeHtmlEntities(raw))

    /** Defense-in-depth validation for keys entering or leaving the static UI allowlist. */
    fun isSafeStaticKey(key: String): Boolean {
        if (key.isBlank() || key.length > 400) return false
        if (!LETTER_RE.containsMatchIn(key)) return false
        if (URL_RE.containsMatchIn(key) || EMAIL_RE.containsMatchIn(key) || COORD_PAIR_RE.containsMatchIn(key))
            return false
        if (key.contains("\${")) return false
        return true
    }

    /**
     * Looks up [english] in [dictionary] (offline dictionary or on-device cache), supporting both exact static
     * keys/templates (`"{1} escalators"`) and number-masked phrases (`"in 4 min"` -> `"in {1} min"`).
     */
    fun resolveTranslation(english: String, dictionary: Map<String, String>): String? {
        if (english.isEmpty() || dictionary.isEmpty()) return null
        val (lead, core, trail) = splitWhitespace(english)
        if (core.isEmpty() || !isWorthTranslating(core)) return null

        dictionary[core]?.let { exact ->
            return lead + exact + trail
        }

        if (!hasPlaceholders(core)) {
            val (masked, nums) = maskNumbers(core)
            if (nums.isNotEmpty()) {
                val template = dictionary[masked]
                if (template != null) {
                    val unmasked = unmaskNumbers(template, nums)
                    if (unmasked != null) return lead + unmasked + trail
                }
            }
        }
        return null
    }

    /**
     * Maps [english] to the **exact static key in [allowlist]** that may be requested from Google Translate, or `null`
     * if [english] is dynamic, user-provided, a stop/place name, units/codes only, or not in [allowlist].
     *
     * Privacy invariant: every non-null return value `k` satisfies `k in allowlist` and contains zero raw numbers from
     * a masked call.
     */
    fun allowlistedQueryKey(english: String, allowlist: Set<String>): String? {
        if (english.isEmpty() || allowlist.isEmpty()) return null
        val (_, core, _) = splitWhitespace(english)
        if (core.isEmpty() || !isWorthTranslating(core)) return null

        if (core in allowlist && isSafeStaticKey(core)) {
            val checkMasked = if (hasPlaceholders(core)) core else maskNumbers(core).masked
            return if (isUnitsOrCodeOnly(checkMasked)) null else core
        }

        if (!hasPlaceholders(core)) {
            val (masked, nums) = maskNumbers(core)
            if (nums.isNotEmpty() && masked in allowlist && isSafeStaticKey(masked) && !isUnitsOrCodeOnly(masked)) {
                return masked
            }
        }
        return null
    }

    /** Substitutes `{1}`, `{2}`, ... with [args] after translating [pattern] with [translator]. */
    fun formatTemplate(pattern: String, translator: (String) -> String, vararg args: Any): String {
        var result = translator(pattern)
        args.forEachIndexed { index, arg ->
            result = result.replace("{${index + 1}}", arg.toString())
        }
        return result
    }
}
