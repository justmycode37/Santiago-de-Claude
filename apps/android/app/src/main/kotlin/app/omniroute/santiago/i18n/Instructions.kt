package app.omniroute.santiago.i18n

import androidx.compose.runtime.Composable
import app.omniroute.santiago.stations.translateStationStep
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr

/** Only dynamic instructions enter these parsers. Never apply them to user labels or place names. */
internal fun instructionTranslation(text: String, language: String): String? {
    val code = language.lowercase().substringBefore('-').substringBefore('_')
    if (code != "fr" && code != "de" && code != "it") return null
    if (text.length > 2048) return null
    if (text.startsWith("Station route: ")) {
        val notice = text.removePrefix("Station route: ")
        val timing = "Walking time is measured "
        val parts = notice.split(timing, limit = 2)
        val reason =
            parts.first().trim().let { if (it.isBlank()) "" else translateStationStep(it, code) ?: return null }
        val duration =
            if (parts.size == 2) {
                val where = translateStationStep(parts.last().trim().removeSuffix("."), code) ?: return null
                when (code) {
                    "de" -> "Die Gehzeit gilt $where."
                    "fr" -> "Le temps de marche est calculé $where."
                    else -> "Il tempo di percorrenza è calcolato $where."
                }
            } else ""
        val summary = listOf(reason, duration).filter(String::isNotBlank).joinToString(" ")
        if (summary.isBlank()) return null
        return when (code) {
            "de" -> "Weg im Bahnhof: $summary"
            "fr" -> "Itinéraire en gare : $summary"
            else -> "Percorso in stazione: $summary"
        }
    }
    if (text.startsWith("Walk to ") && text != "Walk to the destination" && text != "Walk to the station entrance") {
        val place = text.removePrefix("Walk to ")
        if (place.isNotBlank())
            return when (code) {
                "de" -> "Fussweg nach $place"
                "fr" -> "Marcher jusqu’à $place"
                else -> "A piedi fino a $place"
            }
    }
    return translateDirection(text, code) ?: translateStationStep(text, code)
}

@Composable
internal fun instructionText(text: String): String =
    instructionTranslation(text, currentTranslationSnapshot().language) ?: tr(text)
