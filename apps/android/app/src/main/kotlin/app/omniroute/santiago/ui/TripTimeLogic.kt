package app.omniroute.santiago.ui

import app.omniroute.santiago.TimetableWindow
import app.omniroute.santiago.i18n.languageTagOf
import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.YearMonth
import java.time.ZoneOffset
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.time.format.TextStyle
import java.util.Locale

private val SWISS_CLOCK_FORMATTER: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT)
private const val MIN_SUPPORTED_YEAR = 1970
private const val MAX_SUPPORTED_YEAR = 2038

/**
 * Editable trip departure/arrival state in Swiss wall-clock time (`Europe/Zurich`).
 *
 * [preferLaterOverlap] disambiguates the repeated autumn DST hour (02:00–02:59 CET vs CEST) so reopening an existing
 * second-occurrence timestamp or stepping across the fold stays monotonic.
 */
internal data class TripTimeDraft(
    val date: LocalDate,
    val time: LocalTime,
    val arriveBy: Boolean = false,
    val preferLaterOverlap: Boolean = false,
)

/**
 * Resolved Swiss instant for a [LocalDate] + [LocalTime] choice.
 *
 * Mirrors `apps/web/src/swiss-time.ts` `fromSwiss()`:
 * - Spring-forward gap times (e.g. 02:30 on last Sunday of March) move forward by 1 hour to summer time.
 * - Autumn-overlap times (02:00–02:59 on last Sunday of October) default to the earlier offset (+02:00) unless
 *   [TripTimeDraft.preferLaterOverlap] preserves the second occurrence (+01:00).
 */
internal data class SwissTimeResolution(
    val zoned: ZonedDateTime,
    val springGapAdjusted: Boolean,
    val isAutumnOverlap: Boolean,
) {
    val epochSeconds: Long
        get() = zoned.toEpochSecond()

    val isWithinEpochIntRange: Boolean
        get() = epochSeconds in 1L..Int.MAX_VALUE.toLong()
}

internal fun isLaterSwissOverlap(zdt: ZonedDateTime): Boolean {
    val offsets = swissZone.rules.getValidOffsets(zdt.toLocalDateTime())
    return offsets.size == 2 && zdt.offset == offsets[1]
}

internal fun resolveSwissDateTime(
    date: LocalDate,
    time: LocalTime,
    preferLaterOverlap: Boolean = false,
): SwissTimeResolution {
    val normalizedTime = time.withSecond(0).withNano(0)
    val local = LocalDateTime.of(date, normalizedTime)
    val offsets = swissZone.rules.getValidOffsets(local)
    val base = ZonedDateTime.of(local, swissZone)
    return when {
        offsets.isEmpty() ->
            SwissTimeResolution(
                zoned = base,
                springGapAdjusted = true,
                isAutumnOverlap = false,
            )
        offsets.size == 2 ->
            SwissTimeResolution(
                zoned = if (preferLaterOverlap) base.withLaterOffsetAtOverlap() else base.withEarlierOffsetAtOverlap(),
                springGapAdjusted = false,
                isAutumnOverlap = true,
            )
        else ->
            SwissTimeResolution(
                zoned = base,
                springGapAdjusted = false,
                isAutumnOverlap = false,
            )
    }
}

/** A clock time that looks earlier may still be ahead on the day the Swiss clock goes back. */
internal fun swissRangeEnd(start: SwissTimeResolution, until: TripTimeDraft): SwissTimeResolution {
    val day = start.zoned.toLocalDate()
    fun on(date: LocalDate) = resolveSwissDateTime(date, until.time, until.date == date && until.preferLaterOverlap)
    val first = on(day)
    if (first.epochSeconds > start.epochSeconds) return first
    if (first.isAutumnOverlap) {
        val second = resolveSwissDateTime(day, until.time, preferLaterOverlap = true)
        if (second.epochSeconds >= start.epochSeconds) return second
    }
    return if (first.epochSeconds == start.epochSeconds) first else on(day.plusDays(1))
}

/**
 * Seeds the time picker from existing planner state, matching `src/app/time-picker.ts` `openTimeSheet()`:
 * - When an explicit query [requestedTimeSeconds] is set, open on its mode and exact Swiss instant.
 * - Otherwise open on the device's remembered mode [lastArriveBy], seeded from the active journey's departure/arrival
 *   time when available, or else the current engine clock in Swiss time.
 */
internal fun initialTripTimeDraft(
    requestedTimeSeconds: Int?,
    requestedArriveBy: Boolean,
    lastArriveBy: Boolean,
    activeDepSeconds: Int?,
    activeArrSeconds: Int?,
    nowMs: Long,
): TripTimeDraft {
    val arriveBy = if (requestedTimeSeconds != null) requestedArriveBy else lastArriveBy
    val seedInstant =
        when {
            requestedTimeSeconds != null -> Instant.ofEpochSecond(requestedTimeSeconds.toLong())
            arriveBy && activeArrSeconds != null && activeArrSeconds > 0 ->
                Instant.ofEpochSecond(activeArrSeconds.toLong())
            !arriveBy && activeDepSeconds != null && activeDepSeconds > 0 ->
                Instant.ofEpochSecond(activeDepSeconds.toLong())
            else -> Instant.ofEpochMilli(nowMs)
        }
    val zoned = seedInstant.atZone(swissZone)
    return TripTimeDraft(
        date = zoned.toLocalDate(),
        time = zoned.toLocalTime().withSecond(0).withNano(0),
        arriveBy = arriveBy,
        preferLaterOverlap = isLaterSwissOverlap(zoned),
    )
}

internal fun swissToday(nowMs: Long): LocalDate = Instant.ofEpochMilli(nowMs).atZone(swissZone).toLocalDate()

/** Steps by real Swiss elapsed minutes (handling midnight rollover, spring DST gap, and autumn DST fold). */
internal fun stepSwissMinutes(
    draft: TripTimeDraft,
    deltaMinutes: Long,
): TripTimeDraft {
    val current = resolveSwissDateTime(draft.date, draft.time, draft.preferLaterOverlap).zoned
    val next = current.plusMinutes(deltaMinutes)
    return draft.copy(
        date = next.toLocalDate(),
        time = next.toLocalTime().withSecond(0).withNano(0),
        preferLaterOverlap = isLaterSwissOverlap(next),
    )
}

internal fun canSubmitTripTime(
    draft: TripTimeDraft,
    coverage: TimetableWindow,
): Boolean {
    if (draft.date !in coverage) return false
    return resolveSwissDateTime(draft.date, draft.time, draft.preferLaterOverlap).isWithinEpochIntRange
}

internal fun canStepSwissMinutes(
    draft: TripTimeDraft,
    deltaMinutes: Long,
    coverage: TimetableWindow,
): Boolean {
    val next = stepSwissMinutes(draft, deltaMinutes)
    return canSubmitTripTime(next, coverage)
}

internal fun adjustHour(time: LocalTime, delta: Int): LocalTime {
    val hour = Math.floorMod(time.hour + delta, 24)
    return LocalTime.of(hour, time.minute)
}

internal fun adjustMinute(time: LocalTime, delta: Int): LocalTime {
    val minute = Math.floorMod(time.minute + delta, 60)
    return LocalTime.of(time.hour, minute)
}

internal fun parseBoundedClockComponent(raw: String, maxInclusive: Int): Int? {
    val digits = raw.filter { it.isDigit() }
    if (digits.isEmpty() || digits.length > 2) return null
    val value = digits.toIntOrNull() ?: return null
    return value.takeIf { it in 0..maxInclusive }
}

internal fun formatSwissTime(time: LocalTime): String = time.format(SWISS_CLOCK_FORMATTER)

internal fun formatUtcOffset(offset: ZoneOffset): String {
    val hours = offset.totalSeconds / 3600
    val sign = if (hours >= 0) "+" else ""
    return "UTC$sign$hours"
}

/** Builds Monday-first calendar rows (each row has 7 entries, `null` for leading/trailing padding). */
internal fun buildCalendarMonthGrid(
    month: YearMonth,
    firstDayOfWeek: DayOfWeek = DayOfWeek.MONDAY,
): List<List<LocalDate?>> {
    val firstDay = month.atDay(1)
    val leadingBlanks = Math.floorMod(firstDay.dayOfWeek.value - firstDayOfWeek.value, 7)
    val totalDays = month.lengthOfMonth()
    val cells = ArrayList<LocalDate?>(leadingBlanks + totalDays + 6)
    repeat(leadingBlanks) { cells.add(null) }
    for (day in 1..totalDays) {
        cells.add(month.atDay(day))
    }
    while (cells.size % 7 != 0) {
        cells.add(null)
    }
    return cells.chunked(7)
}

internal fun calendarDaysOfWeek(firstDayOfWeek: DayOfWeek = DayOfWeek.MONDAY): List<DayOfWeek> =
    List(7) { offset -> firstDayOfWeek.plus(offset.toLong()) }

internal fun calendarWeekdayLabels(
    language: String,
    narrow: Boolean = false,
    firstDayOfWeek: DayOfWeek = DayOfWeek.MONDAY,
): List<String> {
    val locale = Locale.forLanguageTag(languageTagOf(language))
    val style = if (narrow) TextStyle.NARROW_STANDALONE else TextStyle.SHORT_STANDALONE
    return calendarDaysOfWeek(firstDayOfWeek).map { dow ->
        dow.getDisplayName(style, locale).trimEnd('.')
    }
}

/**
 * Stepping backward is allowed whenever the previous month does not lie entirely before [TimetableWindow.first], so a
 * user starting past [TimetableWindow.last] can always navigate back into coverage.
 */
internal fun canStepPrevMonth(displayedMonth: YearMonth, coverage: TimetableWindow): Boolean {
    val prev = displayedMonth.minusMonths(1)
    if (prev.year < MIN_SUPPORTED_YEAR) return false
    val first = coverage.first ?: return true
    return !prev.atEndOfMonth().isBefore(first)
}

/**
 * Stepping forward is allowed whenever the next month does not lie entirely after [TimetableWindow.last], so a user
 * starting before [TimetableWindow.first] can always navigate forward into coverage.
 */
internal fun canStepNextMonth(displayedMonth: YearMonth, coverage: TimetableWindow): Boolean {
    val next = displayedMonth.plusMonths(1)
    if (next.year > MAX_SUPPORTED_YEAR) return false
    val last = coverage.last ?: return true
    return !next.atDay(1).isAfter(last)
}

internal fun formatCalendarMonthTitle(month: YearMonth, language: String): String {
    val locale = Locale.forLanguageTag(languageTagOf(language))
    val raw = month.format(DateTimeFormatter.ofPattern("MMMM yyyy", locale))
    return raw.replaceFirstChar { if (it.isLowerCase()) it.titlecase(locale) else it.toString() }
}

internal fun formatTripDateChip(
    date: LocalDate,
    today: LocalDate,
    language: String,
    todayLabel: String,
    tomorrowLabel: String,
    yesterdayLabel: String,
): String {
    val locale = Locale.forLanguageTag(languageTagOf(language))
    val pattern = if (date.year == today.year) "EEE d MMM" else "EEE d MMM yyyy"
    val formatted = date.format(DateTimeFormatter.ofPattern(pattern, locale))
    val relative =
        when (date) {
            today -> todayLabel
            today.plusDays(1) -> tomorrowLabel
            today.minusDays(1) -> yesterdayLabel
            else -> null
        }
    return if (relative != null) "$relative · $formatted" else formatted
}

internal fun formatTripDateFull(date: LocalDate, language: String): String {
    val locale = Locale.forLanguageTag(languageTagOf(language))
    return date.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.FULL).withLocale(locale))
}

internal fun buildCalendarDayDescription(
    date: LocalDate,
    today: LocalDate,
    language: String,
    todayLabel: String,
    tomorrowLabel: String,
    yesterdayLabel: String,
): String {
    val full = formatTripDateFull(date, language)
    val relative =
        when (date) {
            today -> todayLabel
            today.plusDays(1) -> tomorrowLabel
            today.minusDays(1) -> yesterdayLabel
            else -> null
        }
    return if (relative != null) "$relative, $full" else full
}
