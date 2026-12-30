package app.omniroute.santiago.places

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import org.json.JSONArray
import org.json.JSONObject

/** Open or closed now. [verb] "Closes"/"Opens" with [day] (null: today; [TOMORROW]; else 0 = Monday) and [time]. */
internal data class OpenState(
    val open: Boolean?,
    val always: Boolean = false,
    val verb: String? = null,
    val day: Int? = null,
    val time: String? = null,
) {
    /** As the web writes it: "Open · Closes 18:30", "Closed · Opens tomorrow 08:00", "Open 24 hours". */
    val text: String
        get() = format { it }

    /** The line with each word passed through [word] (the app's translation), the times and the · as they are. */
    fun format(word: (String) -> String): String =
        when {
            open == null -> word("Public holiday · hours may differ")
            always -> word("Open 24 hours")
            verb == null -> word(if (open) "Open" else "Closed")
            else ->
                word(if (open) "Open" else "Closed") +
                    " · " +
                    word(verb) +
                    " " +
                    when (day) {
                        null -> ""
                        TOMORROW -> word("tomorrow") + " "
                        else -> word(SHORT[day]) + " "
                    } +
                    time
        }

    companion object {
        const val TOMORROW = -1
        /** Every word [format] may pass on, to be translated ahead (in a composable). */
        val WORDS =
            listOf(
                "Open",
                "Closed",
                "Open 24 hours",
                "Closes",
                "Opens",
                "tomorrow",
                "Public holiday · hours may differ",
            ) + SHORT
    }
}

/** A line of the week for the sheet: "Monday" with "08:00–12:00, 13:30–18:00", "Closed" or "Open 24 hours". */
internal data class WeekLine(val label: String, val hours: String) {
    val text
        get() = "$label: $hours"
}

internal enum class Holiday {
    NONE,
    SOME,
    ALL,
}

private val SHORT = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")

internal fun swissNow(): LocalDateTime = LocalDateTime.now(ZoneId.of("Europe/Zurich"))

private fun wall(now: LocalDateTime): JSONObject =
    JSONObject()
        .put("year", now.year)
        .put("month", now.monthValue)
        .put("day", now.dayOfMonth)
        .put("hour", now.hour)
        .put("minute", now.minute)

private fun hours(operation: String, value: Any): Any? = Rules.ask(RuleName.HOURS, JSONObject().put(operation, value))

internal fun isAlwaysOpen247(value: String?): Boolean = value?.trim() == "24/7"

internal fun readableHours(value: String?): Boolean = !value.isNullOrBlank() && hours("week", value) != null

internal fun publicHoliday(date: LocalDate): Holiday =
    when (hours("holiday", wall(date.atStartOfDay()))) {
        "all" -> Holiday.ALL
        "some" -> Holiday.SOME
        else -> Holiday.NONE
    }

internal fun openState(value: String?, now: LocalDateTime = swissNow()): OpenState? {
    if (value.isNullOrBlank()) return null
    val state = hours("state", JSONObject().put("value", value).put("now", wall(now))) as? JSONObject ?: return null
    return OpenState(
        open = if (state.isNull("open")) null else state.getBoolean("open"),
        always = state.optBoolean("always"),
        verb = state.opt("verb") as? String,
        day = (state.opt("day") as? Number)?.toInt(),
        time = state.opt("time") as? String,
    )
}

internal fun weekLines(value: String?): List<WeekLine> {
    if (value.isNullOrBlank()) return emptyList()
    val lines = hours("lines", value) as? JSONArray ?: return emptyList()
    return List(lines.length()) {
        val line = lines.getString(it)
        WeekLine(line.substringBefore(": "), line.substringAfter(": "))
    }
}

internal fun todayLine(lines: List<WeekLine>, now: LocalDateTime = swissNow()): Int {
    val query = JSONObject().put("lines", JSONArray(lines.map { it.text })).put("now", wall(now))
    return (hours("today", query) as? Number)?.toInt() ?: -1
}

internal fun visitIntervals(values: JSONObject, date: LocalDate): JSONObject? =
    hours("intervals", JSONObject().put("values", values).put("now", wall(date.atStartOfDay()))) as? JSONObject
