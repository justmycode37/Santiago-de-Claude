package app.omniroute.santiago.incoming

import java.time.LocalDate

sealed interface PanelLink {
    data object Settings : PanelLink

    data object Language : PanelLink

    data object AddOns : PanelLink

    data object Hikes : PanelLink

    data class Hike(val id: String) : PanelLink

    data class Event(val id: String) : PanelLink

    data class SkiDay(val id: String, val day: LocalDate?) : PanelLink
}

private val hikeId = Regex("[sg]:[A-Za-z0-9._-]{1,80}")
private val eventId = Regex("[A-Za-z0-9][A-Za-z0-9._-]{0,99}")
private val skiId = Regex("[a-z0-9_-]{1,150}")
private val skiDate = Regex("""\d{4}-\d{2}-\d{2}""")

/** Only the published site's validated fragment reaches here. Never use a link as an asset path. */
internal fun panelLink(fragment: String): PanelLink? {
    if (fragment.length > 360) return null
    val hash = fragment.removePrefix("#")
    return when (hash) {
        "settings" -> PanelLink.Settings
        "settings/language" -> PanelLink.Language
        "settings/addons" -> PanelLink.AddOns
        "hikes" -> PanelLink.Hikes
        else -> {
            val parts = hash.split('/', limit = 4)
            val id = decodeShareField(parts.getOrNull(1) ?: return null)
            when {
                parts[0] == "hike" && parts.size == 2 && hikeId.matches(id) -> PanelLink.Hike(id)
                parts[0] == "event" && parts.size == 2 && eventId.matches(id) -> PanelLink.Event(id)
                parts[0] == "skiday" && parts.size <= 3 && skiId.matches(id) -> {
                    val day =
                        parts.getOrNull(2)?.let {
                            if (!skiDate.matches(it)) return null
                            runCatching { LocalDate.parse(it) }.getOrNull() ?: return null
                        }
                    PanelLink.SkiDay(id, day)
                }
                else -> null
            }
        }
    }
}
