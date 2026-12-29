package app.omniroute.santiago.ui

import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Test

class LibraryDateTest {
    @Test
    fun savedDatesAndPlannerPillUseTheSelectedLanguageAndSwissDay() {
        val t = Instant.parse("2026-12-15T23:31:00Z").epochSecond.toInt()
        val pattern = "EEEE d MMMM HH:mm"
        assertEquals("mercredi 16 décembre 00:31", formatSwissDate(t, pattern, "fr"))
        assertEquals("Mittwoch 16 Dezember 00:31", formatSwissDate(t, pattern, "de"))
        assertEquals("mercoledì 16 dicembre 00:31", formatSwissDate(t, pattern, "it"))
        assertEquals("Wednesday 16 December 00:31", formatSwissDate(t, pattern, "en"))
    }
}
