package app.omniroute.santiago.places

import app.omniroute.santiago.kante.SharedRules
import java.time.LocalDate
import java.time.LocalDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class OpeningHoursTest {
    @get:Rule val rules = SharedRules.use()

    // Wednesday 16 December 2026
    private fun at(day: Int, h: Int, m: Int = 0, month: Int = 12, year: Int = 2026) =
        LocalDateTime.of(year, month, day, h, m)

    private fun text(value: String, now: LocalDateTime) = openState(value, now)?.text

    @Test
    fun openUntilAndOpensNext() {
        val week = "Mo-Fr 08:00-18:30; Sa 09:00-16:00; Su,PH off"
        assertEquals("Open · Closes 18:30", text(week, at(16, 10)))
        assertEquals("Closed · Opens tomorrow 08:00", text(week, at(16, 19)))
        assertEquals("Closed · Opens 08:00", text(week, at(16, 7)))
        // Saturday evening: Sunday off, so Monday
        assertEquals("Closed · Opens Mon 08:00", text(week, at(19, 17)))
    }

    @Test
    fun alwaysOpenAndPastMidnight() {
        assertEquals("Open 24 hours", text("24/7", at(16, 3)))
        assertEquals("Open · Closes 02:00", text("Mo-Su 18:00-02:00", at(16, 23)))
        assertEquals("Open · Closes 02:00", text("Mo-Su 18:00-02:00", at(17, 1)))
        // runs on over midnight without a gap
        assertEquals("Open · Closes 03:00", text("Fr 18:00-24:00; Sa 00:00-03:00", at(18, 20)))
    }

    @Test
    fun commaAddsAndSemicolonReplaces() {
        val v = "Mo-Fr 08:00-12:00,13:30-18:00, Sa 09:00-12:00"
        assertEquals("Closed · Opens 13:30", text(v, at(16, 12, 30)))
        assertEquals("Open · Closes 12:00", text(v, at(19, 10)))
        assertEquals("Closed · Opens 10:00", text("Mo-Su 08:00-20:00; We 10:00-12:00", at(16, 9)))
    }

    @Test
    fun holidays() {
        val v = "Mo-Sa 08:00-20:00; PH off"
        // Christmas (a Friday) is a holiday everywhere; the day after one in some cantons: no promise when it opens
        assertEquals("Closed", text(v, at(25, 10)))
        // St Stephen's day is one in some cantons only: not said
        assertNull(openState(v, at(26, 10)))
        assertEquals(Holiday.ALL, publicHoliday(LocalDate.of(2026, 8, 1)))
        assertEquals(Holiday.ALL, publicHoliday(LocalDate.of(2026, 5, 14))) // Ascension (Easter 5 April 2026)
        assertEquals(Holiday.SOME, publicHoliday(LocalDate.of(2026, 4, 3))) // Good Friday
        assertEquals(Holiday.NONE, publicHoliday(LocalDate.of(2026, 12, 16)))
        val shop = "Mo-Sa 08:00-20:00"
        assertEquals("Public holiday · hours may differ", text(shop, at(25, 10)))
        assertNull(openState(shop, at(25, 10))?.open)
        assertEquals(-1, todayLine(weekLines(shop), at(25, 10)))
    }

    @Test
    fun notUnderstoodIsNull() {
        assertNull(openState("Mo-Fr sunrise-sunset", at(16, 10)))
        assertNull(openState("Jan-Mar Mo 10:00-12:00", at(16, 10)))
        assertNull(openState("", at(16, 10)))
        assertNull(openState("Mo-Fr 09:00-12:00; 13:00-16:00", at(16, 10)))
        assertFalse(readableHours("Mo-Fr 09:00-18:00;"))
        assertTrue(readableHours("Mo-Fr 09:00-18:00"))
    }

    @Test
    fun weekWrittenOutWithToday() {
        val lines = weekLines("Mo-Fr 08:00-12:00,13:30-18:00; Sa 09:00-16:00; Su off; PH 10:00-14:00")
        assertEquals("Monday: 08:00–12:00, 13:30–18:00", lines[0].text)
        assertEquals("Sunday: Closed", lines[6].text)
        assertEquals("Public holidays: 10:00–14:00", lines[7].text)
        assertEquals(2, todayLine(lines, at(16, 10)))
        assertEquals(7, todayLine(lines, at(25, 10)))
        assertEquals(-1, todayLine(lines, at(26, 10)))
        assertEquals(emptyList<WeekLine>(), weekLines("by appointment"))
    }

    @Test
    fun formatTranslatesWordsOnly() {
        val s = openState("Mo-Su 08:00-18:00", at(16, 19))!!
        assertEquals(
            "Zu · Öffnet morgen 08:00",
            s.format { mapOf("Closed" to "Zu", "Opens" to "Öffnet", "tomorrow" to "morgen")[it] ?: it },
        )
    }

    @Test
    fun always247DetectionAndCachedRepeatedEvaluations() {
        assertTrue(isAlwaysOpen247("24/7"))
        assertTrue(isAlwaysOpen247(" 24/7 "))
        assertFalse(isAlwaysOpen247("Mo-Su 00:00-24:00"))
        assertFalse(isAlwaysOpen247(""))
        assertFalse(isAlwaysOpen247(null))

        val spec = "Mo-Fr 08:00-12:00,13:30-18:30; Sa 09:00-16:00; Su,PH off"
        val moment = at(16, 10)
        val firstState = openState(spec, moment)
        val firstLines = weekLines(spec)
        assertNotNull(firstState)
        assertEquals(firstState, openState(spec, moment))
        assertEquals(firstLines, weekLines(spec))
        assertEquals(firstState, openState(" $spec ", moment))
    }
}
