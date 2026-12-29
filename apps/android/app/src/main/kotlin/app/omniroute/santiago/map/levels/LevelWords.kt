package app.omniroute.santiago.map.levels

import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.translateStationLevelName
import kotlin.math.abs

/**
 * Human-readable level names matching iOS `LevelWords` (`StationLevels.swift`).
 *
 * Train platforms take precedence over generic model names: one platform becomes "Platform 7"; several become compact
 * numeric ranges joined by an en-dash ("Platforms 3–18", "Platforms 1–13, 49–50"). Otherwise the station model's own
 * level name is translated with [translateStationLevelName], falling back to "Level −1" / "Level 0".
 */
internal object LevelWords {
    /**
     * Formats [refs] into compact ranges matching iOS `LevelWords.range`: numbers within gap <= 9 merge into one
     * `lo–hi` run, refs without a number stay distinct and naturally sorted.
     */
    fun platformRange(refs: Collection<String>): String {
        val unique = refs.asSequence().map { it.trim() }.filter { it.isNotEmpty() }.distinct().toList()
        if (unique.isEmpty()) return ""
        if (unique.size == 1) return unique[0]

        val numeric = ArrayList<Int>(unique.size)
        val extra = ArrayList<String>()
        for (ref in unique) {
            // ("13A" and "13B" are platform 13, as on the iPhone)
            val n = ref.takeWhile { it in '0'..'9' }.toIntOrNull()
            if (n != null) {
                numeric.add(n)
            } else {
                extra.add(ref)
            }
        }
        numeric.sort()
        extra.sortWith { a, b ->
            val ka = StationRouter.platformKey(a).toIntOrNull()
            val kb = StationRouter.platformKey(b).toIntOrNull()
            if (ka != null && kb != null && ka != kb) ka.compareTo(kb) else a.compareTo(b)
        }

        val parts = ArrayList<String>()
        if (numeric.isNotEmpty()) {
            var runStart = numeric[0]
            var runEnd = runStart
            for (i in 1 until numeric.size) {
                val cur = numeric[i]
                if (cur - runEnd <= 9) {
                    runEnd = cur
                } else {
                    parts.add(formatRun(runStart, runEnd))
                    runStart = cur
                    runEnd = cur
                }
            }
            parts.add(formatRun(runStart, runEnd))
        }
        parts.addAll(extra)
        return parts.joinToString(", ")
    }

    private fun formatRun(start: Int, end: Int): String = if (start == end) start.toString() else "$start–$end"

    /**
     * Localized display label for a floor in the level picker and TalkBack announcements.
     *
     * [translate] resolves English format keys ("Platform {1}", "Platforms {1}", "Level {1}", "Level −{1}") into the
     * active app language.
     */
    fun floorName(
        displayLevel: Double,
        platformRefs: List<String>,
        modelLevelName: String,
        language: String,
        translate: (String, String) -> String,
    ): String {
        val cleaned = platformRefs.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
        if (cleaned.size == 1) return translate("Platform {1}", cleaned[0])
        if (cleaned.size > 1) return translate("Platforms {1}", platformRange(cleaned))

        val trimmed = modelLevelName.trim()
        if (trimmed.isNotEmpty()) {
            return translateStationLevelName(trimmed, language) ?: trimmed
        }
        val norm = LevelNumbers.normZero(displayLevel)
        val digits = LevelNumbers.absDigits(norm)
        return if (norm < 0.0 && abs(norm) > 1e-6) {
            translate("Level −{1}", digits)
        } else {
            translate("Level {1}", digits)
        }
    }
}
