package app.omniroute.santiago.places

import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.temporal.ChronoUnit

// OpenStreetMap's opening_hours, the common part of it: whether a place is open now, and until when. A port of
// apps/web/src/opening-hours.ts (the same rules, the same answers): '24/7'; rules separated by ';' (a later rule
// replaces an
// earlier one for its days) or by ',' before a day (it adds); days, PH, 'PH -1 day'; times past midnight; off/closed.
// Anything else (school holidays, months, sunrise, open ends) is not read: null, and the sheet shows the hours as
// mapped without saying open or closed. Public holidays are those of every canton; on a day that is one in some
// cantons only, nothing is said unless the place keeps that weekday's hours on holidays anyway.

/** Open or closed now. [verb] "Closes"/"Opens" with [day] (null: today; [TOMORROW]; else 0 = Monday) and [time]. */
internal data class OpenState(
    val open: Boolean,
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
        val WORDS = listOf("Open", "Closed", "Open 24 hours", "Closes", "Opens", "tomorrow") + SHORT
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

private val DAYS = listOf("Mo", "Tu", "We", "Th", "Fr", "Sa", "Su")
private val DAY_NAMES = listOf("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")
private val SHORT = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")
private const val DAY = 1440

private data class Span(val a: Int, val b: Int)

/** Per weekday (0 = Monday) the open spans; the holidays' own hours where named; see the web file for `later`. */
private class Hours(
    val week: MutableList<List<Span>>,
    var holiday: ArrayList<Span>? = null,
    val later: MutableSet<Int> = mutableSetOf(),
    var eve: ArrayList<Span>? = null,
    var morrow: ArrayList<Span>? = null,
)

private const val DAY_RE = "(?:Mo|Tu|We|Th|Fr|Sa|Su)"
private const val DAY_ITEM = "(?:$DAY_RE(?:-$DAY_RE)?|PH(?: [+-]1 days?)?)"
private val DAY_LIST = Regex("^($DAY_ITEM(?:,$DAY_ITEM)*)?\\s*(.*)$")
private val STARTS_WITH_DAY = Regex("^(?:$DAY_RE|PH)\\b")
private val TIME = Regex("^(\\d{1,2}):(\\d{2})-(\\d{1,2}):(\\d{2})\\+?$")
private val OFF = Regex("^(off|closed)$", RegexOption.IGNORE_CASE)
private val HAS_TIMES = Regex("\\d|off|closed", RegexOption.IGNORE_CASE)
private val WHITESPACE = Regex("\\s+")
private val ALWAYS_247 = Hours(MutableList(7) { listOf(Span(0, DAY)) })
private val UNREAD_SENTINEL = Hours(mutableListOf())
private const val PARSED_CACHE_LIMIT = 64
private val PARSED_CACHE =
    object : LinkedHashMap<String, Hours>(PARSED_CACHE_LIMIT + 1, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Hours>?) = size > PARSED_CACHE_LIMIT
    }

private class Unread : Exception()

private class Days(val days: List<Int>, val holiday: Boolean, val eve: Boolean, val morrow: Boolean)

private fun parseDays(s: String): Days {
    val out = LinkedHashSet<Int>()
    var holiday = false
    var eve = false
    var morrow = false
    for (part in s.split(',')) {
        if (part == "PH") {
            holiday = true
            continue
        }
        if (part.startsWith("PH ")) {
            if (part[3] == '-') eve = true else morrow = true
            continue
        }
        val ends = part.split('-')
        val a = DAYS.indexOf(ends[0])
        val b = DAYS.indexOf(ends.getOrElse(1) { ends[0] })
        if (a < 0 || b < 0) throw Unread()
        var d = a
        while (true) {
            out += d
            if (d == b) break
            d = (d + 1) % 7
        }
    }
    return Days(out.toList(), holiday, eve, morrow)
}

private fun parseTimes(s: String): ArrayList<Span>? {
    val out = ArrayList<Span>()
    for (part in s.split(',')) {
        val m = TIME.find(part.trim()) ?: return null
        val (h1, m1, h2, m2) = m.destructured
        val a = h1.toInt() * 60 + m1.toInt()
        var b = h2.toInt() * 60 + m2.toInt()
        if (m1.toInt() > 59 || m2.toInt() > 59 || a >= DAY || b > 2 * DAY) return null
        if (b <= a) b += DAY
        out += Span(a, b)
    }
    return merged(out)
}

/** In order; spans that overlap or touch as one. Always a new list (identity tells the holidays' hours apart). */
private fun merged(spans: List<Span>): ArrayList<Span> {
    val out = ArrayList<Span>()
    for (s in spans.sortedBy { it.a }) {
        val last = out.lastOrNull()
        if (last != null && s.a <= last.b) out[out.size - 1] = Span(last.a, maxOf(last.b, s.b)) else out += s
    }
    return out
}

private fun splitRules(part: String): List<String> {
    val rules = ArrayList<String>()
    var cur = ""
    for (piece in part.split(',').map(String::trim)) {
        if (piece.isEmpty()) throw Unread()
        if (cur.isNotEmpty() && STARTS_WITH_DAY.containsMatchIn(piece) && HAS_TIMES.containsMatchIn(cur)) {
            rules += cur
            cur = piece
        } else cur = if (cur.isNotEmpty()) "$cur,$piece" else piece
    }
    if (cur.isNotEmpty()) rules += cur
    return rules
}

private fun parse(value: String?): Hours? {
    val trimmed = value?.trim().orEmpty()
    if (trimmed.isEmpty()) return null
    if (trimmed == "24/7") return ALWAYS_247
    val v =
        if (trimmed.any { it == '\n' || it == '\r' || it == '\t' } || trimmed.contains("  ")) {
            WHITESPACE.replace(trimmed, " ")
        } else trimmed
    val hours = Hours(MutableList(7) { ArrayList() })
    var any = false
    for (part in v.split(';')) {
        splitRules(part).forEachIndexed { i, rule ->
            val m = DAY_LIST.find(rule) ?: throw Unread()
            val dayList = m.groups[1]?.value
            if (dayList == null && any) throw Unread()
            val d = if (dayList != null) parseDays(dayList) else Days((0..6).toList(), false, false, false)
            val what = m.groupValues[2].trim()
            val times = if (OFF.matches(what)) ArrayList() else parseTimes(what) ?: throw Unread()
            val set = { had: List<Span>? -> if (i > 0 && times.isNotEmpty()) merged(had.orEmpty() + times) else times }
            if (d.holiday && i == 0) hours.later.clear()
            for (day in d.days) {
                hours.week[day] = set(hours.week[day])
                if (d.holiday) hours.later -= day else if (hours.holiday != null) hours.later += day
            }
            if (d.eve) hours.eve = ArrayList(set(hours.eve))
            if (d.morrow) hours.morrow = ArrayList(set(hours.morrow))
            if (d.holiday) {
                hours.holiday = ArrayList(set(hours.holiday))
                if (i > 0) hours.later += 0..6
            }
            any = true
        }
    }
    return if (any) hours else null
}

private fun parsed(value: String?): Hours? {
    val key = value?.trim().orEmpty()
    if (key.isEmpty()) return null
    if (key == "24/7") return ALWAYS_247
    synchronized(PARSED_CACHE) { PARSED_CACHE[key] }
        ?.let {
            return if (it === UNREAD_SENTINEL) null else it
        }
    val result =
        try {
            parse(key)
        } catch (_: Unread) {
            null
        }
    synchronized(PARSED_CACHE) { PARSED_CACHE[key] = result ?: UNREAD_SENTINEL }
    return result
}

/** What is remembered of [value]: the same object each time it is asked for. */
internal fun parsedHoursForTest(value: String?): Any? = parsed(value)

/** True when [value] is simply "24/7" (no clock subscription needed to know open state). */
internal fun isAlwaysOpen247(value: String?): Boolean = value?.trim() == "24/7"

/** Whether [value] is understood (the sheet then says open or closed and writes out the week). */
internal fun readableHours(value: String?): Boolean = parsed(value) != null

/** Easter Sunday of a year (Gregorian). */
private fun easter(y: Int): LocalDate {
    val a = y % 19
    val b = y / 100
    val c = y % 100
    val h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30
    val l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - (c % 4)) % 7
    val m = (a + 11 * h + 22 * l) / 451
    val n = h + l - 7 * m + 114
    return LocalDate.of(y, n / 31, n % 31 + 1)
}

private val EVERYWHERE = setOf(101, 801, 1225)
private val SOMEWHERE = setOf(102, 106, 301, 319, 501, 623, 629, 815, 922, 925, 1101, 1208, 1226, 1231)
private val BY_EASTER = setOf(-2L, 0L, 1L, 49L, 50L, 60L)
private val SEPTEMBER_FAST_OFFSETS = setOf(4, 14, 15)
private val HOLIDAY_LINE_OFFSETS =
    listOf(
        "Public holidays" to 0L,
        "Day before a public holiday" to 1L,
        "Day after a public holiday" to -1L,
    )

/** Whether a day is a public holiday in every canton, in at least one, or in none. */
internal fun publicHoliday(date: LocalDate): Holiday {
    val key = date.monthValue * 100 + date.dayOfMonth
    if (key in EVERYWHERE) return Holiday.ALL
    val e = easter(date.year)
    val fromEaster = ChronoUnit.DAYS.between(e, date)
    if (fromEaster == 39L) return Holiday.ALL
    if (key in SOMEWHERE || fromEaster in BY_EASTER) return Holiday.SOME
    val sundayIs0 = { month: Int -> LocalDate.of(date.year, month, 1).dayOfWeek.value % 7 }
    val firstSunday = { month: Int -> 1 + (7 - sundayIs0(month)) % 7 }
    val firstThursday = { month: Int -> 1 + (11 - sundayIs0(month)) % 7 }
    // Näfelser Fahrt: April's first Thursday, a week later when that is Maundy Thursday
    val fahrt = firstThursday(4)
    val maundy = e.monthValue == 4 && e.dayOfMonth - 3 == fahrt
    if (date.monthValue == 4 && date.dayOfMonth == (if (maundy) fahrt + 7 else fahrt)) return Holiday.SOME
    // Jeûne genevois, the federal fast and its Monday
    if (date.monthValue == 9 && (date.dayOfMonth - firstSunday(9)) in SEPTEMBER_FAST_OFFSETS) return Holiday.SOME
    return Holiday.NONE
}

private fun same(a: List<Span>, b: List<Span>) = a == b

private fun spansOn(hours: Hours, date: LocalDate): List<Span>? {
    val weekday = date.dayOfWeek.value - 1
    val usual = hours.week[weekday]
    val holiday = hours.holiday
    if (holiday != null && !same(holiday, usual)) {
        val kind = publicHoliday(date)
        if (kind != Holiday.NONE) return if (kind == Holiday.ALL && weekday !in hours.later) holiday else null
    }
    val eve = hours.eve
    if (eve != null && !same(eve, usual)) {
        val kind = publicHoliday(date.plusDays(1L))
        if (kind != Holiday.NONE) return if (kind == Holiday.ALL) eve else null
    }
    val morrow = hours.morrow
    if (morrow != null && !same(morrow, usual)) {
        val kind = publicHoliday(date.plusDays(-1L))
        if (kind != Holiday.NONE) return if (kind == Holiday.ALL) morrow else null
    }
    return usual
}

private fun hhmm(min: Int) = String.format(java.util.Locale.ROOT, "%02d:%02d", (min / 60) % 24, min % 60)

/** Now on the Swiss wall clock: the places are in Switzerland, whatever zone the phone is set to. */
internal fun swissNow(): LocalDateTime = LocalDateTime.now(ZoneId.of("Europe/Zurich"))

/** Open or closed at [now] (Swiss wall time), or null when the value is not understood or not certain today. */
internal fun openState(value: String?, now: LocalDateTime = swissNow()): OpenState? {
    val hours = parsed(value) ?: return null
    val week = hours.week
    val always = { d: List<Span> -> d.size == 1 && d[0].a == 0 && d[0].b >= DAY }
    if (week.all(always) && (hours.holiday?.let(always) != false)) return OpenState(true, always = true)
    val weekday = now.dayOfWeek.value - 1
    val date = now.toLocalDate()
    val on = { offset: Int -> spansOn(hours, date.plusDays(offset.toLong())) }
    val t = now.hour * 60 + now.minute
    val today = on(0) ?: return null
    val late = { spans: List<Span> -> spans.map { Span(it.a - DAY, it.b - DAY) } }
    var yesterday = on(-1)
    if (yesterday == null) {
        if ((late(week[(weekday + 6) % 7]) + late(hours.holiday.orEmpty())).any { it.b > t }) return null
        yesterday = ArrayList()
    }
    val holidays = { spans: List<Span> -> spans === hours.holiday }
    val covers = { s: Span -> t >= s.a && t < s.b }
    val fromToday = today.find(covers)
    val fromYesterday = late(yesterday).find(covers)
    if (fromToday != null || fromYesterday != null) {
        val unsure = OpenState(true)
        if (fromYesterday != null && holidays(yesterday) != holidays(today))
            return if (fromToday != null) unsure else null
        var end = maxOf(fromToday?.b ?: 0, fromYesterday?.b ?: 0)
        var before = today
        var day = 0
        while (day <= 7 && end >= day * DAY) {
            val spans = if (day == 0) today else on(day) ?: return unsure
            if (end > day * DAY && holidays(spans) != holidays(before)) return unsure
            val next = spans.find { day * DAY + it.a <= end && day * DAY + it.b > end }
            if (next != null) end = day * DAY + next.b
            before = spans
            day++
        }
        if (end - t >= 7 * DAY) return OpenState(true, always = true)
        val onDay = if (end - t >= DAY) (weekday + end / DAY) % 7 else null
        return OpenState(true, verb = "Closes", day = onDay, time = hhmm(end))
    }
    for (day in 0..7) {
        val spans = on(day) ?: break
        val next = spans.map { it.a }.firstOrNull { day > 0 || it > t } ?: continue
        val onDay =
            when (day) {
                0 -> null
                1 -> OpenState.TOMORROW
                else -> (weekday + day) % 7
            }
        return OpenState(false, verb = "Opens", day = onDay, time = hhmm(next))
    }
    return OpenState(false)
}

/** The week written out, then the public holidays and the days around them where named; [] when not understood. */
internal fun weekLines(value: String?): List<WeekLine> {
    val hours = parsed(value) ?: return emptyList()
    fun line(name: String, spans: List<Span>) =
        WeekLine(
            name,
            if (spans.isEmpty()) "Closed"
            else
                spans.joinToString(", ") {
                    if (it.a == 0 && it.b >= DAY) "Open 24 hours" else "${hhmm(it.a)}–${hhmm(it.b)}"
                },
        )
    return hours.week.mapIndexed { d, spans -> line(DAY_NAMES[d], spans) } +
        listOfNotNull(
            hours.holiday?.let { line("Public holidays", it) },
            hours.eve?.let { line("Day before a public holiday", it) },
            hours.morrow?.let { line("Day after a public holiday", it) },
        )
}

/** Which of [weekLines]' lines is today's (0 = Monday), a holiday line where it applies, -1 when not known. */
internal fun todayLine(lines: List<WeekLine>, now: LocalDateTime = swissNow()): Int {
    val weekday = now.dayOfWeek.value - 1
    if (lines.size < 7) return -1
    for ((name, offset) in HOLIDAY_LINE_OFFSETS) {
        val i = lines.indexOfFirst { it.label == name }
        if (i < 0 || lines[i].hours == lines[weekday].hours) continue
        val kind = publicHoliday(now.toLocalDate().plusDays(offset))
        if (kind != Holiday.NONE) return if (kind == Holiday.ALL) i else -1
    }
    return weekday
}
