package app.omniroute.santiago.i18n

/**
 * Bundled, deterministic offline German, French and Italian text for native screens that is not in the web dictionaries
 * (`shared/i18n/<lang>.json`). Purely static English UI keys: no network, no paid service, no user content.
 *
 * Precedence when a dictionary is built (`TranslationAssets`): web JSON asset > [SUPPLEMENTARY_OFFLINE_WORDS] > this.
 */
internal object NativeOfflineDictionary {
    /** All line tables, in a stable order. Later tables never override earlier ones. */
    private val tables: List<String> =
        listOf(
            NativeStringsCore.SETTINGS,
            NativeStringsTransit.TRIPS,
            NativeStringsTransit.RECENT,
            NativeStringsExplore.CAMERA_AND_COMMUNITY,
            NativeStringsExplore.OUTDOORS,
            NativeStringsCore.INTRO,
            NativeStringsPrivacy.PRIVACY,
            NativeStringsTransit.VEHICLES,
            NativeStringsExplore.OPENING,
        )

    data class Row(val english: String, val de: String, val fr: String, val it: String) {
        fun forLanguage(language: String): String? =
            when (language) {
                "de" -> de
                "fr" -> fr
                "it" -> it
                else -> null
            }
    }

    /** Every parsed entry (`English || de || fr || it` lines), skipping comments, blanks and malformed lines. */
    val rows: List<Row> by lazy { parseTables(tables) }

    /** Static English keys covered by this dictionary (also merged into the machine-translation allowlist). */
    val keys: Set<String> by lazy { rows.mapTo(LinkedHashSet()) { it.english } }

    private val perLanguage: Map<String, Map<String, String>> by lazy {
        OFFLINE_DICTIONARY_LANGUAGES.associateWith { lang ->
            val map = LinkedHashMap<String, String>(rows.size * 2)
            for (row in rows) {
                val value = row.forLanguage(lang) ?: continue
                if (row.english !in map) map[row.english] = value
            }
            map
        }
    }

    /** Dictionary for `"de"`, `"fr"` or `"it"`; empty for any other code. */
    fun words(language: String): Map<String, String> = perLanguage[language].orEmpty()

    internal fun parseTables(tables: List<String>): List<Row> {
        val out = ArrayList<Row>(512)
        for (table in tables) {
            for (raw in table.lineSequence()) {
                parseLine(raw)?.let { out.add(it) }
            }
        }
        return out
    }

    internal fun parseLine(raw: String): Row? {
        val line = raw.trim()
        if (line.isEmpty() || line.startsWith("#")) return null
        val parts = line.split(" || ")
        if (parts.size != 4) return null
        val cells = parts.map { it.trim() }
        if (cells.any { it.isEmpty() }) return null
        return Row(cells[0], cells[1], cells[2], cells[3])
    }

    /** Counts non-empty, non-comment lines that [parseLine] rejects. Must be zero; checked by unit tests. */
    internal fun malformedLines(tables: List<String> = this.tables): List<String> =
        tables
            .flatMap { it.lineSequence().toList() }
            .map { it.trim() }
            .filter { it.isNotEmpty() && !it.startsWith("#") && parseLine(it) == null }
}
