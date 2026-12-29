package app.omniroute.santiago.explore

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.places.Holiday
import app.omniroute.santiago.places.openState
import app.omniroute.santiago.places.publicHoliday
import app.omniroute.santiago.places.readableHours
import app.omniroute.santiago.places.weekLines
import app.omniroute.santiago.ui.swissZone
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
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

/** Convert the native place reader's transitions to intervals. Unknown hours stay unknown, never "open". */
internal fun openingIntervals(hours: String, date: LocalDate): JSONArray? {
    val spans = JSONArray()
    val eve = date.monthValue == 12 && date.dayOfMonth == 24
    val holiday = publicHoliday(date) != Holiday.NONE
    var minute = 0
    while (minute < 1440) {
        val state = openState(hours, date.atStartOfDay().plusMinutes(minute.toLong())) ?: return null
        if (state.always) return JSONArray().put(JSONArray(listOf(0, 2880)))
        if (!state.open && (state.day != null || state.time == null)) break
        if (minute == 0 && (holiday || eve)) {
            val lines = weekLines(hours)
            val special = lines.find { it.label == "Public holidays" }
            if (holiday && special == null) return null
            if (
                eve &&
                    lines.none { it.label == "Day before a public holiday" } &&
                    special?.hours != lines[date.dayOfWeek.value - 1].hours
            )
                return null
        }
        val next = state.time?.let { LocalTime.parse(it).toSecondOfDay() / 60 } ?: return null
        if (state.open) {
            val end = if (next <= minute || state.day != null) next + 1440 else next
            spans.put(JSONArray(listOf(minute, end)))
            minute = end
        } else {
            if (next <= minute) return null
            minute = next
        }
    }
    return spans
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
                    row.facts.put("id", row.id).put("lat", row.lat).put("lon", row.lon).put("km", row.km)
                },
        )
    private val calendar = mutableMapOf<LocalDate, JSONObject>()
    private val seasonal =
        JSONObject(rows.filter { it.hours.isNotBlank() && !readableHours(it.hours) }.associate { it.id to it.hours })

    private fun day(date: LocalDate): JSONObject? {
        val question =
            JSONObject()
                .put("year", date.year)
                .put("month", date.monthValue)
                .put("day", date.dayOfMonth)
                .put("hours", seasonal)
        val weekly =
            if (seasonal.length() == 0) JSONObject() else Rules.ask("explore", question) as? JSONObject ?: return null
        val hours = JSONObject()
        for (row in rows) {
            // A mapped outdoor sight with no stated hours (Staubbachfall) only needs daylight.
            val text =
                when {
                    seasonal.has(row.id) -> weekly.optString(row.id)
                    row.hours.isNotEmpty() -> row.hours
                    row.facts.optBoolean("air") -> "24/7"
                    else -> continue
                }
            openingIntervals(text, date)?.let { hours.put(row.id, it) }
        }
        return JSONObject()
            .put("date", date.toEpochDay())
            .put("month", date.monthValue)
            .put("offset", date.atTime(12, 0).atZone(swissZone).offset.totalSeconds / 60)
            .put("hours", hours)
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
            days.put(calendar.getOrPut(date) { day(date) ?: return null }.put("now", minute))
        }
        val input = JSONObject().put("days", days).put("rows", facts).put("stepFree", free)
        val result = Rules.ask("explore", input) as? JSONArray ?: return null
        return (0 until result.length()).mapNotNull { i ->
            val r = result.getJSONObject(i)
            val row = index[r.getString("id")] ?: return@mapNotNull null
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

    private fun allowed(row: Destination): Boolean =
        when (row.topic) {
            Topic.Hikes -> free == row.facts.optBoolean("accessible")
            Topic.Trips -> !free || row.wheelchair == "yes"
            Topic.Ski,
            Topic.Bike -> !free
            Topic.Events -> true
        }

    fun available(topic: Topic) = rows.any { it.topic == topic && allowed(it) }

    /** A detail opened from search may stay even outside opening times. */
    fun current(idea: Idea, today: LocalDate, suggestions: List<Idea>?): Idea? {
        if (idea.date < today) return null
        val row = index[idea.destination.id]?.takeIf(::allowed) ?: return null
        return if (suggestions == null) idea.copy(destination = row)
        else suggestions.find { it.destination.id == row.id && it.date == idea.date }
    }

    fun list(topic: Topic, query: String): List<Destination> {
        val words = app.omniroute.santiago.community.EventRules.normalise(query).split(" ").filter { it.isNotEmpty() }
        return rows.filter { row ->
            row.topic == topic &&
                allowed(row) &&
                (topic != Topic.Trips || words.isNotEmpty() || row.label !in listOf("Bridge", "Fountain", "Park")) &&
                words.all { it in row.search }
        }
    }
}
