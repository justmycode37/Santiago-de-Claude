package app.omniroute.santiago.ui

import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.tracking.arrivalDelayMin
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

/** Pure logic behind the journey progress pill and the corner menu's Saved handling. */
class MapChromePillTest {
    @get:Rule val rules = SharedRules.use()

    private val journey: Journey =
        Journey.newBuilder()
            .setId("j1")
            .setDep(1_000)
            .setArr(2_200)
            .addLegs(
                Leg.newBuilder()
                    .setRide(
                        RideLeg.newBuilder()
                            .setLine(Line.newBuilder().setName("10").setCategory("B").setMode(Mode.MODE_BUS))
                            .setFrom(StopCall.newBuilder().setDep(1_200).setQuay(Quay.newBuilder().setStationName("A")))
                            .setTo(StopCall.newBuilder().setArr(2_000).setQuay(Quay.newBuilder().setStationName("B"))),
                    ),
            )
            .build()

    private fun layout(width: Float = 220f) =
        layoutProgressBar(FollowState(journey, 0, null, null), widthPx = width, density = 1f)

    @Test
    fun nowFollowsGpsProgressOrTheClock() {
        // (a walk until 1200, then the ride)
        val trip =
            journey
                .toBuilder()
                .addLegs(0, Leg.newBuilder().setWalk(Walk.newBuilder().setDep(1_000).setArr(1_200)))
                .build()
        fun now(leg: Int, along: Float, gps: Boolean = true, nowMs: Long = 9_999_000L) =
            pillNowSeconds(
                FollowState(trip, leg, null, null, gps = gps, legProgress = along, tripProgress = 0.01f),
                nowMs,
                1_000L,
                2_200L,
            )
        // GPS: that far into the ride one is on, however little of the whole way that is.
        assertEquals(1_100L, now(0, 0.5f))
        assertEquals(1_000L, now(0, -3f))
        assertEquals(1_200L, now(1, 0f))
        assertEquals(1_600L, now(1, 0.5f))
        assertEquals(2_000L, now(1, 7f))
        // No GPS: the engine clock, in seconds.
        assertEquals(1_500L, now(1, 0.9f, gps = false, nowMs = 1_500_999L))
    }

    @Test
    fun progressFractionIsClampedAndSafeForEmptySpans() {
        assertEquals(0f, pillProgressFraction(900L, 1_000L, 2_200L), 0.0001f)
        assertEquals(0.5f, pillProgressFraction(1_600L, 1_000L, 2_200L), 0.0001f)
        assertEquals(1f, pillProgressFraction(5_000L, 1_000L, 2_200L), 0.0001f)
        assertEquals(0f, pillProgressFraction(1_600L, 1_000L, 1_000L), 0.0001f)
    }

    @Test
    fun markerSitsInsideTheCurrentSegmentAndAtTheEnds() {
        val (segs, range) = layout()
        val (t0, t1) = range
        assertEquals(0f, pillMarkerX(segs, t0, t0, t1, 220f), 0.0001f)
        assertEquals(220f, pillMarkerX(segs, t1, t0, t1, 220f), 0.0001f)
        // Halfway through the ride (1200..2000): the ride segment's midpoint.
        val ride = segs[1]
        assertEquals((ride.x0 + ride.x1) / 2f, pillMarkerX(segs, 1_600L, t0, t1, 220f), 0.001f)
        assertEquals(0f, pillMarkerX(emptyList(), 1_600L, t0, t1, 220f), 0.0001f)
    }

    @Test
    fun rtlMirrorsOnlyWhenAskedAndRoundTrips() {
        assertEquals(30f, mirrorPillX(30f, 200f, rtl = false), 0.0001f)
        assertEquals(170f, mirrorPillX(30f, 200f, rtl = true), 0.0001f)
        assertEquals(30f, mirrorPillX(mirrorPillX(30f, 200f, true), 200f, true), 0.0001f)
    }

    @Test
    fun lateMinutesCountChangesOfTheDisplayedMinute() {
        assertEquals(0, pillLateMinutes(2_200, 2_219))
        assertEquals(1, pillLateMinutes(2_200, 2_220))
        assertEquals(6, pillLateMinutes(2_200, 2_520))
        assertEquals(0, pillLateMinutes(2_200, 2_000))
    }

    @Test
    fun pillLateMinutesReportsLiveDelayEvenWhenJourneyArrMatchesArrivalMs() {
        val delayed =
            Journey.newBuilder()
                .setId("j-late")
                .setDep(1_000)
                .setArr(2_740)
                .addLegs(
                    Leg.newBuilder()
                        .setRide(
                            RideLeg.newBuilder()
                                .setLine(Line.newBuilder().setName("10").setCategory("B").setMode(Mode.MODE_BUS))
                                .setFrom(
                                    StopCall.newBuilder()
                                        .setDep(1_200)
                                        .setAimedDep(1_200)
                                        .setQuay(Quay.newBuilder().setStationName("A")),
                                )
                                .setTo(
                                    StopCall.newBuilder()
                                        .setArr(2_540)
                                        .setAimedArr(2_000)
                                        .setLive(true)
                                        .setQuay(Quay.newBuilder().setStationName("B")),
                                ),
                        ),
                )
                .build()
        val state =
            FollowState(journey = delayed, legIndex = 0, position = null, bearing = null, arrivalMs = 2_740_000L)
        assertEquals(9, state.arrivalDelayMin)
        assertEquals(9, pillLateMinutes(state))

        val early =
            delayed
                .toBuilder()
                .setLegs(
                    0,
                    delayed
                        .getLegs(0)
                        .toBuilder()
                        .setRide(
                            delayed
                                .getLegs(0)
                                .ride
                                .toBuilder()
                                .setTo(
                                    delayed.getLegs(0).ride.to.toBuilder().setArr(1_880),
                                ),
                        ),
                )
                .build()
        val earlyState =
            FollowState(journey = early, legIndex = 0, position = null, bearing = null, arrivalMs = 1_880_000L)
        assertEquals(-2, earlyState.arrivalDelayMin)
        assertEquals(0, pillLateMinutes(earlyState))
    }

    @Test
    fun arrivalDescriptionAddsTheDelayOnlyWhenLate() {
        assertEquals("Arrival 12:40", pillArrivalDescription("Arrival", "12:40", 0, "{1} min late"))
        assertEquals("Arrival 12:40, 5 min late", pillArrivalDescription("Arrival", "12:40", 5, "{1} min late"))
    }

    @Test
    fun savedBadgeIsCappedAndHiddenWhenEmpty() {
        assertNull(savedCountBadge(0))
        assertNull(savedCountBadge(-2))
        assertEquals("1", savedCountBadge(1))
        assertEquals("9", savedCountBadge(9))
        assertEquals("99", savedCountBadge(99))
        assertEquals("99+", savedCountBadge(100))
        assertNull(savedStateDescription(0, "Saved places: {1}"))
        assertEquals("Saved places: 12", savedStateDescription(12, "Saved places: {1}"))
    }

    @Test
    fun aMenuTooTallForTheFanOutBecomesOneCard() {
        // Six entries fit the fan-out on a tall screen...
        assertEquals(
            CornerMenuLayoutMode.FanOut,
            cornerMenuLayoutMode(availableHeight = 400.dp, availableWidth = 400.dp, slotCount = 6, fontScale = 1f),
        )
        // ...but need a scrolling single card when short.
        assertEquals(
            CornerMenuLayoutMode.CompactBelow,
            cornerMenuLayoutMode(availableHeight = 360.dp, availableWidth = 400.dp, slotCount = 6, fontScale = 1f),
        )
    }

    @Test
    fun savedAndNearbyLeadEveryMenuConfiguration() {
        for (events in listOf(false, true)) for (places in listOf(false, true)) {
            val slots = cornerMenuSlots(events, places)
            assertEquals(CornerMenuSlot.Nearby, slots[0])
            assertEquals(CornerMenuSlot.Saved, slots[1])
            assertTrue(slots.containsAll(listOf(CornerMenuSlot.Addons, CornerMenuSlot.Settings, CornerMenuSlot.Views)))
            assertEquals(CornerMenuSlot.Events in slots, events || places)
        }
    }
}
