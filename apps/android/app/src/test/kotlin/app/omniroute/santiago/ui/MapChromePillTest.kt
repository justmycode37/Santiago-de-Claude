package app.omniroute.santiago.ui

import androidx.compose.ui.unit.dp
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pure logic behind the journey progress pill and the corner menu's Saved/glass handling. */
class MapChromePillTest {
    private val journey: Journey = Journey.newBuilder()
        .setId("j1")
        .setDep(1_000)
        .setArr(2_200)
        .addLegs(
            Leg.newBuilder().setRide(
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
        // GPS: a fraction of the journey span, clamped.
        assertEquals(1_600L, pillNowSeconds(true, 0.5f, nowMs = 9_999_000L, t0 = 1_000L, t1 = 2_200L))
        assertEquals(1_000L, pillNowSeconds(true, -3f, 0L, 1_000L, 2_200L))
        assertEquals(2_200L, pillNowSeconds(true, 7f, 0L, 1_000L, 2_200L))
        // No GPS: the engine clock, in seconds.
        assertEquals(1_500L, pillNowSeconds(false, 0.9f, nowMs = 1_500_999L, t0 = 1_000L, t1 = 2_200L))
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
    fun lateMinutesStartAtOneFullMinute() {
        assertEquals(0, pillLateMinutes(2_200, 2_200))
        assertEquals(0, pillLateMinutes(2_200, 2_259))
        assertEquals(1, pillLateMinutes(2_200, 2_260))
        assertEquals(5, pillLateMinutes(2_200, 2_520))
        assertEquals(0, pillLateMinutes(2_200, 2_000))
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
    fun glassNeverUsesTheMultiRegionFanOut() {
        // Six entries fit the fan-out on a tall screen...
        assertEquals(
            CornerMenuLayoutMode.FanOut,
            cornerMenuLayoutMode(availableHeight = 400.dp, availableWidth = 400.dp, slotCount = 6, fontScale = 1f),
        )
        // ...but need a scrolling single card when short...
        assertEquals(
            CornerMenuLayoutMode.CompactBelow,
            cornerMenuLayoutMode(availableHeight = 360.dp, availableWidth = 400.dp, slotCount = 6, fontScale = 1f),
        )
        // ...and with glass on it always uses the one-card layout (one GL region, not twelve).
        assertEquals(
            CornerMenuLayoutMode.CompactBelow,
            cornerMenuLayoutMode(
                availableHeight = 800.dp, availableWidth = 400.dp, slotCount = 6, fontScale = 1f, glass = true,
            ),
        )
        assertEquals(
            CornerMenuLayoutMode.CompactBeside,
            cornerMenuLayoutMode(
                availableHeight = 120.dp, availableWidth = 400.dp, slotCount = 6, fontScale = 1f, glass = true,
            ),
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
