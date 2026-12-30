package app.omniroute.santiago.incoming

import java.time.LocalDate
import org.json.JSONObject

sealed interface PanelLink {
    data object Settings : PanelLink

    data object Language : PanelLink

    data object AddOns : PanelLink

    data object Hikes : PanelLink

    data class Hike(val id: String) : PanelLink

    data class Event(val id: String) : PanelLink

    data class SkiDay(val id: String, val day: LocalDate?) : PanelLink
}

internal fun panelLink(fragment: String): PanelLink? =
    (incoming("hash", JSONObject().put("hash", fragment).put("asset", true)) as? JSONObject)?.link()?.panel

/** The rule checks the local asset naming conventions before returning an id. */
internal data class AppLink(val kind: String, val id: String?, val panel: PanelLink?, val fields: SharedFields?)

internal fun JSONObject.link(): AppLink {
    val kind = getString("kind")
    val id = opt("id") as? String
    val panel =
        when (kind) {
            "settings" ->
                when (id) {
                    "language" -> PanelLink.Language
                    "addons" -> PanelLink.AddOns
                    else -> PanelLink.Settings
                }
            "hikes" -> PanelLink.Hikes
            "hike" -> PanelLink.Hike(getString("id"))
            "event" -> PanelLink.Event(getString("id"))
            "skiDay" -> PanelLink.SkiDay(getString("id"), (opt("day") as? String)?.let(LocalDate::parse))
            else -> null
        }
    return AppLink(kind, id, panel, optJSONObject("fields")?.fields())
}
