package app.omniroute.santiago.explore

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.ui.swissZone
import java.time.LocalDate
import java.time.LocalDateTime
import org.json.JSONArray
import org.json.JSONObject

internal data class Idea(
    val destination: Destination,
    val date: LocalDate,
    val minute: Int,
    val arrive: Boolean,
    val checkHours: Boolean,
    val closes: Int? = null,
) {
    /** Unix seconds, as used by Planner. Never reuse yesterday's time, or plan to arrive in the past. */
    fun directions(now: Long): Pair<Int?, Boolean> {
        val target = date.atStartOfDay().plusMinutes(minute.toLong()).atZone(swissZone).toEpochSecond()
        return if (target > now && target <= Int.MAX_VALUE) target.toInt() to arrive else null to false
    }
}

internal class Catalogue(
    val rows: List<Destination>,
    val photos: Photos,
    private val free: Boolean,
    val incomplete: Boolean = false,
) {
    private val index = rows.associateBy { it.id }
    private val facts =
        JSONArray(
            rows
                .filter { it.hasDoor }
                .map { row ->
                    row.facts
                        .put("hours", row.hours)
                        .put("id", row.id)
                        .put("lat", row.lat)
                        .put("lon", row.lon)
                        .put("km", row.km)
                },
        )
    private val calendar = mutableMapOf<LocalDate, JSONObject>()

    private fun day(date: LocalDate): JSONObject {
        return JSONObject()
            .put("date", date.toEpochDay())
            .put("month", date.monthValue)
            .put("offset", date.atTime(12, 0).atZone(swissZone).offset.totalSeconds / 60)
            .put("photos", JSONArray(rows.filter { photos.own(it, date) != null }.map { it.id }))
    }

    /** Called on a worker. Keep the calendar between minute ticks, recomputing only the Swiss clock. */
    @Synchronized
    fun ideas(now: LocalDateTime): List<Idea>? {
        val today = now.toLocalDate()
        val dates =
            (0L..maxOf(1L, 7L - today.dayOfWeek.value)).map(today::plusDays).filter {
                it <= today.plusDays(1) || it.dayOfWeek.value >= 6
            }
        calendar.keys.retainAll(dates.toSet())
        val days = JSONArray()
        for (date in dates) {
            val minute = if (date == today) now.toLocalTime().toSecondOfDay() / 60 else 480
            days.put(calendar.getOrPut(date) { day(date) }.put("now", minute))
        }
        val input = JSONObject().put("days", days).put("rows", facts).put("stepFree", free)
        val result = Rules.ask(RuleName.EXPLORE, input) as? JSONArray ?: return null
        return List(result.length()) { i ->
            val r = result.getJSONObject(i)
            val row = index.getValue(r.getString("id"))
            Idea(
                row,
                LocalDate.ofEpochDay(r.getLong("date")),
                r.getInt("at"),
                r.getBoolean("arrive"),
                r.getBoolean("check"),
                if (r.has("closes")) r.getInt("closes") else null,
            )
        }
    }

    private val eligible by lazy {
        Topic.entries.associateWith { matching(it, "", true).map { row -> row.id }.toSet() }
    }

    fun available(topic: Topic) = eligible.getValue(topic).isNotEmpty()

    /** A detail opened from search may stay even outside opening times. */
    fun current(idea: Idea, today: LocalDate, suggestions: List<Idea>?): Idea? {
        if (idea.date < today) return null
        val row = index[idea.destination.id]?.takeIf { it.id in eligible.getValue(it.topic) } ?: return null
        return if (suggestions == null) idea.copy(destination = row)
        else suggestions.find { it.destination.id == row.id && it.date == idea.date }
    }

    fun list(topic: Topic, query: String) = matching(topic, query, false)

    private fun matching(topic: Topic, query: String, includeHidden: Boolean): List<Destination> {
        val source = rows.filter { it.topic == topic }
        val entries = source.map { row ->
            JSONObject()
                .put("title", row.name)
                .put("km", row.km.takeIf { it.isFinite() })
                .put("category", row.facts.optString("category"))
                .put("accessible", row.facts.optBoolean("accessible"))
                .put(
                    "text",
                    when (topic) {
                        Topic.Ski,
                        Topic.Bike -> ""
                        Topic.Hikes -> row.keywords
                        else -> "${row.label} ${row.detail}"
                    },
                )
                .put("alias", row.keywords)
                .put("towns", JSONArray(row.towns))
        }
        val input =
            JSONObject()
                .put("topic", if (topic == Topic.Bike) "mtb" else topic.name.lowercase())
                .put("query", query)
                .put("includeHidden", includeHidden)
                .put("free", free)
                .put("rows", JSONArray(entries))
        val indices = Rules.ask(RuleName.EXPLORE, JSONObject().put("find", input)) as? JSONArray ?: return emptyList()
        return List(indices.length()) { source[indices.getInt(it)] }
    }
}
