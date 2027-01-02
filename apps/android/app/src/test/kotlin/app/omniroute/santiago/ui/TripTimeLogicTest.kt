package app.omniroute.santiago.ui

import app.omniroute.santiago.TimetableWindow
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.YearMonth
import java.time.ZoneOffset
import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TripTimeLogicTest {

    @Test
    fun editedEndUsesTheNextOccurrenceOfTheClockTimeBeforeRollingToTomorrow() {
        val day = LocalDate.of(2026, 10, 25)
        val first = resolveSwissDateTime(day, LocalTime.of(2, 50))
        val until = TripTimeDraft(day, LocalTime.of(2, 10))
        assertEquals(1200L, swissRangeEnd(first, until).epochSeconds - first.epochSeconds)

        val ordinary = resolveSwissDateTime(day.plusDays(1), until.time)
        assertEquals(ordinary, swissRangeEnd(ordinary, until))
        val spring = resolveSwissDateTime(LocalDate.of(2026, 3, 29), LocalTime.of(1, 30))
        val afterGap = swissRangeEnd(spring, until.copy(time = LocalTime.of(3, 30)))
        assertEquals(3600L, afterGap.epochSeconds - spring.epochSeconds)
    }

    @Test
    fun initialDraftSeedsFromExplicitTimeAndPreservesAutumnLaterOffset() {
        // 2026-10-25 02:30 CET (+01:00) is the second occurrence during autumn DST fallback.
        val secondOccurrence =
            ZonedDateTime.of(
                    LocalDate.of(2026, 10, 25),
                    LocalTime.of(2, 30),
                    swissZone,
                )
                .withLaterOffsetAtOverlap()

        val draft =
            initialTripTimeDraft(
                requestedTimeSeconds = secondOccurrence.toEpochSecond().toInt(),
                requestedArriveBy = true,
                lastArriveBy = false,
                activeDepSeconds = null,
                activeArrSeconds = null,
                nowMs = Instant.parse("2026-10-24T10:00:00Z").toEpochMilli(),
            )

        assertEquals(LocalDate.of(2026, 10, 25), draft.date)
        assertEquals(LocalTime.of(2, 30), draft.time)
        assertTrue(draft.arriveBy)
        assertTrue(draft.preferLaterOverlap)

        val resolved = resolveSwissDateTime(draft.date, draft.time, draft.preferLaterOverlap)
        assertTrue(resolved.isAutumnOverlap)
        assertFalse(resolved.springGapAdjusted)
        assertEquals(ZoneOffset.ofHours(1), resolved.zoned.offset)
        assertEquals(secondOccurrence.toEpochSecond(), resolved.epochSeconds)
    }

    @Test
    fun initialDraftSeedsFromActiveJourneyOrClockUsingRememberedMode() {
        val depSec =
            ZonedDateTime.of(LocalDate.of(2026, 12, 17), LocalTime.of(14, 12), swissZone).toEpochSecond().toInt()
        val arrSec =
            ZonedDateTime.of(LocalDate.of(2026, 12, 17), LocalTime.of(15, 8), swissZone).toEpochSecond().toInt()
        // 23:31 UTC is 00:31 next day in Switzerland (CET +01:00).
        val lateUtcMs = Instant.parse("2026-12-15T23:31:00Z").toEpochMilli()

        val fromDep =
            initialTripTimeDraft(
                requestedTimeSeconds = null,
                requestedArriveBy = false,
                lastArriveBy = false,
                activeDepSeconds = depSec,
                activeArrSeconds = arrSec,
                nowMs = lateUtcMs,
            )
        assertFalse(fromDep.arriveBy)
        assertEquals(LocalDate.of(2026, 12, 17), fromDep.date)
        assertEquals(LocalTime.of(14, 12), fromDep.time)

        val fromArr =
            initialTripTimeDraft(
                requestedTimeSeconds = null,
                requestedArriveBy = false,
                lastArriveBy = true,
                activeDepSeconds = depSec,
                activeArrSeconds = arrSec,
                nowMs = lateUtcMs,
            )
        assertTrue(fromArr.arriveBy)
        assertEquals(LocalDate.of(2026, 12, 17), fromArr.date)
        assertEquals(LocalTime.of(15, 8), fromArr.time)

        val fromClock =
            initialTripTimeDraft(
                requestedTimeSeconds = null,
                requestedArriveBy = false,
                lastArriveBy = false,
                activeDepSeconds = null,
                activeArrSeconds = null,
                nowMs = lateUtcMs,
            )
        assertEquals(LocalDate.of(2026, 12, 16), fromClock.date)
        assertEquals(LocalTime.of(0, 31), fromClock.time)
        assertEquals(LocalDate.of(2026, 12, 16), swissToday(lateUtcMs))
    }

    @Test
    fun springForwardDstGapMatchesWebFromSwissAndStepsCleanly() {
        // Last Sunday of March 2026: clocks jump 02:00 CET -> 03:00 CEST.
        val gapDate = LocalDate.of(2026, 3, 29)
        val resolved = resolveSwissDateTime(gapDate, LocalTime.of(2, 30))
        assertTrue(resolved.springGapAdjusted)
        assertFalse(resolved.isAutumnOverlap)
        assertEquals(LocalTime.of(3, 30), resolved.zoned.toLocalTime())
        assertEquals(ZoneOffset.ofHours(2), resolved.zoned.offset)
        // Matches apps/web/src/swiss-time.ts fromSwiss("2026-03-29", "02:30") == 2026-03-29T01:30:00Z.
        assertEquals(Instant.parse("2026-03-29T01:30:00Z").epochSecond, resolved.epochSeconds)

        val beforeGap = TripTimeDraft(gapDate, LocalTime.of(1, 45))
        val afterGap = stepSwissMinutes(beforeGap, 15L)
        assertEquals(gapDate, afterGap.date)
        assertEquals(LocalTime.of(3, 0), afterGap.time)

        val steppedBack = stepSwissMinutes(afterGap, -15L)
        assertEquals(gapDate, steppedBack.date)
        assertEquals(LocalTime.of(1, 45), steppedBack.time)
    }

    @Test
    fun autumnFallbackDstOverlapDefaultsEarlierAndStepsMonotonically() {
        // Last Sunday of October 2026: 02:00-02:59 occurs twice (+02:00 then +01:00).
        val foldDate = LocalDate.of(2026, 10, 25)
        val defaultRes = resolveSwissDateTime(foldDate, LocalTime.of(2, 30))
        assertTrue(defaultRes.isAutumnOverlap)
        assertEquals(ZoneOffset.ofHours(2), defaultRes.zoned.offset)
        assertEquals("UTC+2", formatUtcOffset(defaultRes.zoned.offset))

        val first0245 = TripTimeDraft(foldDate, LocalTime.of(2, 45), preferLaterOverlap = false)
        val second0200 = stepSwissMinutes(first0245, 15L)
        assertEquals(foldDate, second0200.date)
        assertEquals(LocalTime.of(2, 0), second0200.time)
        assertTrue(second0200.preferLaterOverlap)
        assertEquals(
            ZoneOffset.ofHours(1),
            resolveSwissDateTime(second0200.date, second0200.time, second0200.preferLaterOverlap).zoned.offset,
        )

        val second0215 = stepSwissMinutes(second0200, 15L)
        assertEquals(LocalTime.of(2, 15), second0215.time)
        assertTrue(second0215.preferLaterOverlap)

        val backToFirst0245 = stepSwissMinutes(second0200, -15L)
        assertEquals(LocalTime.of(2, 45), backToFirst0245.time)
        assertFalse(backToFirst0245.preferLaterOverlap)
    }

    @Test
    fun calendarGridAndMonthNavigationRespectTimetableBounds() {
        val dec2026 = YearMonth.of(2026, 12)
        val grid = buildCalendarMonthGrid(dec2026)
        assertTrue(grid.all { it.size == 7 })
        // 2026-12-01 is Tuesday -> 1 leading blank in a Monday-first week.
        assertNull(grid[0][0])
        assertEquals(LocalDate.of(2026, 12, 1), grid[0][1])
        assertEquals(31, grid.flatten().count { it != null })

        val window = TimetableWindow(LocalDate.of(2026, 12, 10), LocalDate.of(2027, 1, 15))
        assertFalse(canStepPrevMonth(YearMonth.of(2026, 12), window))
        assertTrue(canStepNextMonth(YearMonth.of(2026, 12), window))
        assertTrue(canStepPrevMonth(YearMonth.of(2027, 1), window))
        assertFalse(canStepNextMonth(YearMonth.of(2027, 1), window))

        // Starting outside coverage still allows navigating back toward the valid range.
        assertTrue(canStepPrevMonth(YearMonth.of(2027, 3), window))
        assertFalse(canStepNextMonth(YearMonth.of(2027, 3), window))
        assertFalse(canStepPrevMonth(YearMonth.of(2026, 10), window))
        assertTrue(canStepNextMonth(YearMonth.of(2026, 10), window))

        // Unknown coverage permits navigation within 1970..2038.
        assertTrue(canStepPrevMonth(dec2026, TimetableWindow.unknown))
        assertTrue(canStepNextMonth(dec2026, TimetableWindow.unknown))
        assertFalse(canStepPrevMonth(YearMonth.of(1970, 1), TimetableWindow.unknown))
        assertFalse(canStepNextMonth(YearMonth.of(2038, 12), TimetableWindow.unknown))
    }

    @Test
    fun steppingAndSubmissionRespectCoverageAnd32BitEpochLimits() {
        val window = TimetableWindow(LocalDate.of(2026, 12, 1), LocalDate.of(2026, 12, 31))
        val endOfWindow = TripTimeDraft(LocalDate.of(2026, 12, 31), LocalTime.of(23, 50))
        assertTrue(canSubmitTripTime(endOfWindow, window))
        assertTrue(canStepSwissMinutes(endOfWindow, -15L, window))
        assertFalse(canStepSwissMinutes(endOfWindow, 15L, window))

        val startOfWindow = TripTimeDraft(LocalDate.of(2026, 12, 1), LocalTime.of(0, 5))
        assertFalse(canStepSwissMinutes(startOfWindow, -15L, window))
        assertTrue(canStepSwissMinutes(startOfWindow, 15L, window))

        val outOfWindow = TripTimeDraft(LocalDate.of(2027, 1, 1), LocalTime.of(8, 0))
        assertFalse(canSubmitTripTime(outOfWindow, window))

        val beyondInt32 = TripTimeDraft(LocalDate.of(2038, 1, 20), LocalTime.of(12, 0))
        assertFalse(canSubmitTripTime(beyondInt32, TimetableWindow.unknown))
    }

    @Test
    fun clockComponentHelpersWrapAndValidateBounds() {
        assertEquals(LocalTime.of(0, 15), adjustHour(LocalTime.of(23, 15), 1))
        assertEquals(LocalTime.of(23, 15), adjustHour(LocalTime.of(0, 15), -1))
        assertEquals(LocalTime.of(8, 0), adjustMinute(LocalTime.of(8, 59), 1))
        assertEquals(LocalTime.of(8, 59), adjustMinute(LocalTime.of(8, 0), -1))

        assertEquals(0, parseBoundedClockComponent("0", 23))
        assertEquals(8, parseBoundedClockComponent("08", 23))
        assertEquals(23, parseBoundedClockComponent("23", 23))
        assertNull(parseBoundedClockComponent("", 23))
        assertNull(parseBoundedClockComponent("24", 23))
        assertNull(parseBoundedClockComponent("99", 59))
        assertEquals(59, parseBoundedClockComponent("59", 59))
    }

    @Test
    fun formattingUsesAppLanguageIndependentOfDefaultLocale() {
        val today = LocalDate.of(2026, 12, 17)
        val dec2026 = YearMonth.of(2026, 12)

        assertEquals("Dezember 2026", formatCalendarMonthTitle(dec2026, "de"))
        assertEquals("Décembre 2026", formatCalendarMonthTitle(dec2026, "fr"))
        assertEquals("Dicembre 2026", formatCalendarMonthTitle(dec2026, "it"))
        assertEquals("December 2026", formatCalendarMonthTitle(dec2026, "en"))

        val deToday = formatTripDateChip(today, today, "de", "Heute", "Morgen", "Gestern")
        assertTrue("Expected German relative chip, got $deToday", deToday.startsWith("Heute · "))

        val nextYear = formatTripDateChip(LocalDate.of(2027, 1, 5), today, "en", "Today", "Tomorrow", "Yesterday")
        assertTrue("Expected year in next-year chip, got $nextYear", nextYear.contains("2027"))

        assertEquals(7, calendarWeekdayLabels("de").size)
        assertEquals(7, calendarWeekdayLabels("fr", narrow = true).size)
    }
}
