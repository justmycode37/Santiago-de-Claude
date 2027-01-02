package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.hearing
import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import app.omniroute.santiago.transfers.StationTransfers
import app.omniroute.santiago.transfers.StreetRequests
import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.Floor
import kante.v1.Journey
import kante.v1.PlanOptions
import kante.v1.Range
import kante.v1.Trip
import kante.v1.WalkKind
import kante.v1.WalkRequest
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** The first ride leaves from another platform than planned. */
class FollowTransfersTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val opts = PlanOptions.newBuilder().setWheelchair(true).setEscalators(false).setTransferMarginS(90).build()
    private val ride = TestTrips.ride()
    private val platform =
        ride.from.quay
            .toBuilder()
            .setLabel("12")
            .setId("Alpha:12")
            .setPos(TestTrips.north(TestTrips.stopA, 90.0).coord())
            .build()
    private val from = ride.from.toBuilder().setQuay(platform).setPlannedLabel("B").build()
    private val live = Trip.newBuilder().setTripId(ride.tripId).setServiceDate(ride.serviceDate)
    private val news = live.addCalls(from).addAllCalls(ride.intermediateList).addCalls(ride.to).build()
    private val moved = TestTrips.journey().hearing(news, options = opts)

    private suspend fun Journey.refined(streets: StreetRequests) =
        StationTransfers(emptyMap(), streets) { null }.refine(this, opts, opened = true)

    @Test
    fun theOldInstructionsAreHiddenUntilThereAreOthers() = runBlocking {
        assertEquals(from, moved.getLegs(1).ride.from)
        assertEquals(0, moved.alertsList.single().leg)
        assertEquals(PLATFORM_CHANGED, moved.alertsList.single().text)
        val w = moved.getLegs(0).walk
        assertEquals(platform, w.to.quay)
        assertEquals(platform.pos, w.to.pos)
        assertTrue(w.directionsUnavailable)
        assertEquals(WalkKind.WALK_KIND_ACCESS, w.kind)
        val now = (TestTrips.T + 80) * 1000
        val state = TestTrips.model(moved).state(now)
        assertNull(state.walk)
        assertEquals(from.depMs(), state.nextDepMs)
        assertTrue(FollowText.body(state, now, { it }).contains("12"))
        val offline = moved.refined(StreetRequests(true) { error("offline") })
        assertTrue(offline.getLegs(0).walk.directionsUnavailable)
        assertEquals(PLATFORM_CHANGED, offline.alertsList.single().text)
    }

    @Test
    fun theNewWayIsAskedForWithTheirSettings() = runBlocking {
        var request: WalkRequest? = null
        val streets =
            StreetRequests(liveOnly = true) { query ->
                request = query
                val points = TestTrips.line(TestTrips.walkStart, platform.pos.ll(), 4)
                TestTrips.access()
                    .toBuilder()
                    .setDistanceM(310)
                    .setDurationS(240)
                    .setStepFree(true)
                    .setGeometry(TestTrips.encode(points))
                    .setNetwork(Range.newBuilder().setFrom(0).setTo(4))
                    .addAllLevels(points.map { Floor.newBuilder().setLevel(0f).build() })
                    .setTo(TestTrips.access().to.toBuilder().setQuay(platform).setPos(platform.pos))
                    .build()
            }
        val result = moved.refined(streets)
        assertEquals(opts, request?.options)
        assertEquals(platform.id, request?.to?.quay)
        assertEquals(310, result.getLegs(0).walk.distanceM)
        assertFalse(result.getLegs(0).walk.directionsUnavailable)
        assertSame("it is known now", result, result.refined(StreetRequests(true) { error("asked again") }))
        assertEquals("back at the planned one", ride.from, result.hearing(back()).getLegs(1).ride.from)
        assertEquals(TestTrips.access().geometry, result.hearing(back()).getLegs(0).walk.geometry)
    }

    private fun back() = news.toBuilder().setCalls(0, ride.from).build()
}
