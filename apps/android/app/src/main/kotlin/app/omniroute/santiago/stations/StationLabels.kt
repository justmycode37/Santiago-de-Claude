package app.omniroute.santiago.stations

import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import org.json.JSONArray
import org.json.JSONObject

/** A name and the box it has in the view, in pixels. */
internal class PlacedLabel(val label: DisplayLabel, val rect: Rect)

/**
 * The names over a station. The shared viewer chooses which of them are shown and where; it asks for the size of a name
 * ([measure], in pixels with its padding) once it is needed.
 */
internal class StationLabels(
    private val labels: List<DisplayLabel>,
    private val model: Station3D.Model,
    private val measure: (DisplayLabel) -> Size,
) {
    private val sizes = arrayOfNulls<Size>(labels.size)
    private var items = rows()

    private fun rows(): String =
        JSONArray(
                labels.mapIndexed { i, l ->
                    JSONObject()
                        .put("kind", l.kind)
                        .put("at", JSONArray(listOf(l.x, l.y, l.z)))
                        .put("floor", model.z(l.level))
                        .put("priority", l.priority)
                        .put("near", l.near)
                        .put("aside", l.aside)
                        .put("chosen", l.chosen)
                        .put("room", l.room.takeIf { it >= 0 })
                        .put("size", sizes[i]?.let { JSONArray(listOf(it.width.toDouble(), it.height.toDouble())) })
                },
            )
            .toString()

    /** The names to draw in [view] ([labelView]), those that matter most first. */
    fun place(view: JSONObject): List<PlacedLabel> {
        repeat(2) {
            val answer = StationViewer("labels", "{\"view\":$view,\"items\":$items}").result as JSONObject
            val missing = answer.getJSONArray("measure")
            if (missing.length() == 0) {
                val placed = answer.getJSONArray("placed")
                return List(placed.length()) { i ->
                    val row = placed.getJSONArray(i)
                    val index = row.getInt(0)
                    val (x, y) = row.getDouble(1).toFloat() to row.getDouble(2).toFloat()
                    val size = checkNotNull(sizes[index])
                    PlacedLabel(labels[index], Rect(x - size.width / 2, y - size.height, x + size.width / 2, y))
                }
            }
            for (i in 0 until missing.length()) missing.getInt(i).let { sizes[it] = measure(labels[it]) }
            items = rows()
        }
        return emptyList()
    }
}

/**
 * What the names are placed in: a view of [w] × [h] pixels, [scale] of them to a dp, with controls over [covered]. Null
 * while there is nothing to look at.
 */
internal fun StationViewState.labelView(w: Float, h: Float, scale: Float, covered: List<Rect>): JSONObject? {
    val model = loaded?.model ?: return null
    val matrix = camera.viewProjection(w, h)
    // (names are placed in metres; the station is drawn stretched)
    for (i in 4..7) matrix[i] *= stretch
    fun row(vararg values: Number) = JSONArray(values.map { it.toDouble() })
    val eye =
        if (camera.firstPerson) {
            val pose = povPose() ?: return null
            JSONObject()
                .put("at", JSONArray(camera.eye().toList()))
                .put("floor", model.z(pose.point.level))
                .put("station", model.drawn())
                .put("route", route?.viewerData(model))
        } else null
    val (low, high) = trainFloor?.let { it.toFloat() to it.toFloat() } ?: focus
    val focused = route?.same == false && !frameWhole && !allFloors && focusLevel == null
    return JSONObject()
        .put("matrix", JSONArray(matrix.map { it.toDouble() }))
        .put("size", row(w, h))
        .put("scale", scale.toDouble())
        .put("margin", 6)
        .put("covered", JSONArray(covered.filter { !it.isEmpty }.map { row(it.left, it.top, it.right, it.bottom) }))
        .put("distance", camera.distance)
        .put("eye", eye)
        .put("floors", if (high < 10000f) row(model.z(low.toDouble()), model.z(high.toDouble())) else null)
        .put("top", focusLevel?.let { model.z(it) + 0.05 })
        .put("route", route != null && !frameWhole)
        .put("step", step != null)
        .put("playing", playing)
        .put("focused", focused)
        .put("train", trainFloor != null)
}
