package app.omniroute.santiago.explore

import app.omniroute.santiago.community.CommunityEvent
import app.omniroute.santiago.community.EventFilters
import app.omniroute.santiago.community.EventRules
import app.omniroute.santiago.community.eventPlace
import app.omniroute.santiago.community.metersBetween
import app.omniroute.santiago.kante.coord
import java.time.LocalDate
import java.time.LocalTime
import java.time.format.DateTimeFormatter
import java.time.format.ResolverStyle
import java.util.Locale
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PoiInfo
import org.json.JSONArray
import org.json.JSONObject

internal enum class Topic(val label: String, val addon: String? = null) {
    Trips("Day trips"),
    Hikes("Hiking", "hiking"),
    Ski("Ski areas", "ski"),
    Bike("Mountain biking", "mtb"),
    Events("Community events", "events"),
}

internal data class Destination(
    val id: String,
    val topic: Topic,
    val name: String,
    val label: String,
    val detail: String,
    val lat: Double,
    val lon: Double,
    val km: Double,
    val facts: JSONObject,
    val hours: String = "",
    val website: String = "",
    val wheelchair: String = "",
    val event: CommunityEvent? = null,
    val keywords: String = "",
) {
    val key
        get() = id.substringAfter('/')

    val hasDoor
        get() = km.isFinite()

    val search by lazy { EventRules.normalise("$name $label $detail $keywords") }

    fun place(): Place {
        check(hasDoor)
        event?.let {
            return eventPlace(it)
        }
        return Place.newBuilder()
            .setKind(PlaceKind.PLACE_KIND_POI)
            .setId("explore:$id")
            .setName(name)
            .setCategory(label)
            .setDetail(detail)
            .setPos(coord(lat, lon))
            .setInfo(PoiInfo.newBuilder().setOpeningHours(hours).setWebsite(website).setWheelchair(wheelchair))
            .build()
    }
}

private fun category(key: String) =
    when (key) {
        "museum" -> "Museum"
        "castle" -> "Castle"
        "zoo" -> "Zoo"
        "aquarium" -> "Aquarium"
        "theme_park" -> "Theme park"
        "viewpoint" -> "Viewpoint"
        "tower" -> "Tower"
        "town" -> "Historic town"
        "park" -> "Park"
        "bridge" -> "Bridge"
        "fountain" -> "Fountain"
        else -> "Day trip"
    }

private val dates = DateTimeFormatter.ofPattern("d MMM uuuu", Locale.ENGLISH).withResolverStyle(ResolverStyle.STRICT)
private val times = DateTimeFormatter.ofPattern("H:mm", Locale.ROOT).withResolverStyle(ResolverStyle.STRICT)
private val timed =
    Regex("""^(\d{1,2} [A-Z][a-z]{2} \d{4}) · (\d{1,2}:\d{2})(?:\s*[–-]\s*(\d{1,2}:\d{2})(?: Uhr)?$)?""")

/** Only a stated date and time. "through" may be the end of a whole programme. */
internal fun CommunityEvent.schedule(filters: EventFilters): JSONObject? {
    if (areaOnly) return null
    val (_, date, start, end) = timed.find(whenText)?.groupValues ?: return null
    fun minute(value: String) = LocalTime.parse(value, times).toSecondOfDay() / 60
    return try {
        val at = minute(start)
        val until = end.takeIf { it.isNotEmpty() }?.let { minute(it) }
        JSONObject()
            .put("kind", "event")
            .put("date", LocalDate.parse(date, dates).toEpochDay())
            .put("start", at)
            .put("end", until?.let { if (it > at) it else it + 1440 })
            .put("title", EventRules.normalise(title))
            .put("tags", JSONArray(tags))
            .put("preferred", tags.any { it in filters.tags() })
    } catch (_: java.time.DateTimeException) {
        null
    }
}

/** Reads the same compact lists as web/src/explore/data.ts. A missing file or bad row doesn't lose the others. */
internal fun destinations(
    read: (String) -> String,
    latitude: Double,
    longitude: Double,
    addons: Map<String, Boolean>,
    events: List<CommunityEvent>,
    filters: EventFilters,
    unavailable: () -> Unit = {},
): List<Destination> = buildList {
    fun distance(lat: Double, lon: Double) = metersBetween(latitude, longitude, lat, lon) / 1000
    fun load(
        file: String,
        topic: Topic,
        point: Int,
        parse: (JSONArray, String, Double, Double, Double) -> Destination,
    ) {
        if (topic.addon != null && addons[topic.addon] != true) return
        val rows = runCatching { JSONArray(read("$file.json")) }.getOrNull() ?: return unavailable()
        val before = size
        for (i in 0 until rows.length()) {
            val r = rows.optJSONArray(i) ?: continue
            val lat = r.optDouble(point)
            val lon = r.optDouble(point + 1)
            if (r.isNull(0) || r.optString(0).isBlank()) continue
            // Areas without a lift near a stop still belong in search, after those with a distance.
            val km =
                when {
                    lat in -90.0..90.0 && lon in -180.0..180.0 -> distance(lat, lon)
                    (topic == Topic.Ski || topic == Topic.Bike) && r.length() == point -> Double.POSITIVE_INFINITY
                    else -> continue
                }
            val row = runCatching { parse(r, "$file/${r.getString(0)}", lat, lon, km) }.getOrNull()
            if (row != null && row.name.isNotBlank()) add(row)
        }
        if (size == before) unavailable()
    }
    for (outside in listOf(false, true)) {
        load(if (outside) "sights" else "trips", Topic.Trips, if (outside) 4 else 7) { r, id, lat, lon, km ->
            val kind = r.getString(1)
            val chair = if (outside) "" else r.getString(6)
            val facts =
                JSONObject()
                    .put("kind", "trip")
                    .put("category", kind)
                    .put("outside", outside)
                    .put("air", r.optInt(9) == 1)
                    .put("top", if (outside) r.getInt(6) else 0)
                    .put("accessible", chair == "yes")
            Destination(
                id,
                Topic.Trips,
                r.getString(2),
                category(kind),
                r.getString(3),
                lat,
                lon,
                km,
                facts,
                if (outside) "" else r.getString(4),
                if (outside) "" else r.getString(5),
                chair,
            )
        }
    }
    load("hikes", Topic.Hikes, 11) { r, id, lat, lon, km ->
        val from = r.getString(2)
        val to = r.getString(3)
        val facts =
            JSONObject()
                .put("kind", "hike")
                .put("minutes", r.getInt(6))
                .put("top", r.getInt(7))
                .put("level", r.getInt(8))
                .put("accessible", r.getInt(9) == 1)
                .put("stops", r.getInt(10) == 1)
                .put("ends", listOf(from, to).sorted().joinToString("|"))
        val title = if (from == to) r.getString(1) else "$from – $to"
        Destination(
            id,
            Topic.Hikes,
            title,
            "Hike",
            "${r.get(4)} km · ↑ ${r.getInt(5)} m · ${r.getInt(6)} min",
            lat,
            lon,
            km,
            facts,
            keywords = r.getString(1),
        )
    }
    for (topic in listOf(Topic.Ski, Topic.Bike)) {
        val file = checkNotNull(topic.addon)
        load(file, topic, 5) { r, id, lat, lon, km ->
            val facts = JSONObject().put("kind", file).put("lifts", r.getInt(2)).put("length", r.getDouble(3))
            Destination(
                id,
                topic,
                r.getString(1).substringBefore('/').trim(),
                topic.label,
                "${r.get(3)} km",
                lat,
                lon,
                km,
                facts,
                keywords = "${r.getString(1)} ${r.getString(4)}",
            )
        }
    }
    if (addons["events"] == true)
        for (event in events) {
            val schedule = event.schedule(filters) ?: continue
            add(
                Destination(
                    "events/${event.id}",
                    Topic.Events,
                    event.title,
                    event.category,
                    "${event.whenText} · ${event.venue}",
                    event.lat,
                    event.lon,
                    distance(event.lat, event.lon),
                    schedule,
                    event = event,
                ),
            )
        }
}
    .sortedBy { it.km }
