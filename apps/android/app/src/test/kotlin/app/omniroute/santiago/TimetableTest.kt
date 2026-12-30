package app.omniroute.santiago

import app.omniroute.santiago.journeys.reconcile
import app.omniroute.santiago.kante.SharedRules
import java.time.LocalDate
import java.time.ZoneId
import kante.v1.Choice
import kante.v1.Journey
import kante.v1.Meta
import kante.v1.Offer
import kante.v1.PlanResponse
import org.junit.Assert.*
import org.junit.Test

class TimetableTest {
    @get:org.junit.Rule val rules = SharedRules.use()

    private fun TimetableWindow.boundary(current: PlanResponse, page: PlanResponse, earlier: Boolean) =
        checkNotNull(page.reconcile(current, earlier, coverage = this)).boundary?.let { LocalDate.parse(it) }

    private val day = LocalDate.of(2026, 12, 12)
    private val from = day.minusDays(12)
    private val range = TimetableWindow(from, day)

    private fun meta(a: String, b: String) =
        TimetableWindow.parse(
            Meta.newBuilder().setValidFrom(a).setValidTo(b).build(),
        )

    private fun rows(vararg dates: LocalDate) =
        PlanResponse.newBuilder()
            .apply {
                val shown = Choice.newBuilder()
                for (d in dates) {
                    val departure = d.atStartOfDay(ZoneId.of("Europe/Zurich")).plusMinutes(2).toEpochSecond().toInt()
                    shown.addOffers(Offer.newBuilder().setId(d.toString()))
                    addJourneys(Journey.newBuilder().setId(d.toString()).setDep(departure).setArr(departure + 120))
                }
                setChoice(shown)
            }
            .build()

    @Test
    fun includesBothEndpointsAndSupportsPartialMetadata() {
        assertEquals(range, meta(from.toString(), day.toString()))
        assertTrue(day in range && from in range && from.plusDays(1) in range)
        assertFalse(day.plusDays(1) in range || from.minusDays(1) in range)
        assertTrue(day.plusDays(1) in meta(from.toString(), ""))
        assertFalse(day.plusDays(1) in meta("invalid", day.toString()))
    }

    @Test
    fun corruptAndReversedDatesDoNotBlockPlanning() {
        assertEquals(TimetableWindow.unknown, meta("2026-02-30", "9999-12-31"))
        assertEquals(TimetableWindow.unknown, meta(day.toString(), from.toString()))
    }

    @Test
    fun unchangedLastPageAtSwissMidnightEndsPagingInOnlyOneDirection() {
        val page = rows(day.minusDays(1), day)
        assertEquals(day, range.boundary(page, page, false))
        assertNull(range.boundary(page, page, true))
        assertNull(range.boundary(page, rows(day.minusDays(1), day, day.plusDays(1)), false))
        assertNull(range.boundary(rows(day.minusDays(1)), rows(day.minusDays(1)), false))
    }

    @Test
    fun firstPageDuplicatesAndNoRows() {
        val page = rows(from.plusDays(1), from)
        assertEquals(from, range.boundary(page, page, true))
        assertNull(range.boundary(rows(), rows(), false))
        assertNull(TimetableWindow.unknown.boundary(page, page, true))
    }
}
