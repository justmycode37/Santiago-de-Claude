package app.omniroute.santiago.map

import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import org.json.JSONArray
import org.json.JSONObject

/** An independent channel so a compass sample never resubmits the fleet. */
internal fun RenderedFollowMarkers.mapSnapshot(own: Coord?): String {
    fun Coord.place() = JSONArray().put(lat).put(lon)
    val rows = JSONArray()
    val spec = vehicleSpec
    if (vehicleCoord != null && vehicleCoord.usable() && spec != null && vehicleAlpha > 0f) {
        val bg = spec.bg and 0xffffff
        rows.put(
            JSONObject()
                .put("id", "ride")
                .put("mode", spec.mode.number)
                .put("at", vehicleCoord.place())
                .put("label", spec.label)
                .put("live", true)
                .put("marker", true)
                .put("colors", JSONArray(listOf(bg, spec.fg and 0xffffff, bg, bg)))
                .put("strength", vehicleAlpha.toDouble()),
        )
    }
    val scene = JSONObject().put("rows", rows).put("focus", "ride").put("anyZoom", true)
    fun dot(at: Coord, alpha: Float) = JSONObject().put("at", at.place()).put("alpha", alpha.toDouble())
    if (estimatedCoord != null && estimatedCoord.usable()) scene.put("estimated", dot(estimatedCoord, estimatedAlpha))
    val gps = gpsCoord?.let { own ?: it }
    if (gps != null && gps.usable())
        scene.put(
            "gps",
            dot(gps, gpsAlpha)
                .put("accuracy", gpsAccuracyM?.takeIf { it.isFinite() })
                .put("heading", gpsHeading?.takeIf { it.isFinite() }),
        )
    return scene.toString()
}
