package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.tracking.TestTrips.T
import app.omniroute.santiago.tracking.TestTrips.fix
import app.omniroute.santiago.tracking.TestTrips.north
import app.omniroute.santiago.tracking.TestTrips.stopA
import app.omniroute.santiago.tracking.TestTrips.stopB
import app.omniroute.santiago.tracking.TestTrips.stopC
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.PlanResponse
import kante.v1.RideLeg
import kante.v1.Trip
import kante.v1.Vehicle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

/** A bus on the made-up road of TestTrips, 8 m/s (Alpha to Beta in 190 s), leaving Alpha at `dep0` (unix s). */
internal object FastBus {
    const val DATE = "2027-01-15"
    private val cum = Geo.cumKm(TestTrips.ridePath)
    val kmAtBeta = cum[10]

    fun ride(trip: String, dep0: Long, live: Boolean = true, name: String = "10"): RideLeg =
        RideLeg.newBuilder()
            .setLine(Line.newBuilder().setName(name).setCategory("B").setMode(Mode.MODE_BUS))
            .setHeadsign("Ostring")
            .setTripId(trip)
            .setServiceDate(DATE)
            .setFrom(TestTrips.call(3, "Alpha", stopA, null, dep0, live))
            .addIntermediate(TestTrips.call(4, "Beta", stopB, dep0 + 190, dep0 + 200, live))
            .setTo(TestTrips.call(5, "Gamma", stopC, dep0 + 390, null, live))
            .setPath(TestTrips.encode(TestTrips.ridePath))
            .addAllPathAt(listOf(0, 10, 20))
            .build()

    /** The trip as GetTrip answers it. */
    fun trip(r: RideLeg): Trip =
        Trip.newBuilder()
            .setTripId(r.tripId)
            .setServiceDate(r.serviceDate)
            .setLine(r.line)
            .setHeadsign(r.headsign)
            .addCalls(r.from)
            .addAllCalls(r.intermediateList)
            .addCalls(r.to)
            .setPath(r.path)
            .addAllPathAt(r.pathAtList)
            .setLive(if (r.from.live) LiveState.LIVE_STATE_OBSERVED else LiveState.LIVE_STATE_UNSPECIFIED)
            .build()

    /** Where a bus that left Alpha at dep0 is at tS (unix s), between Alpha and Beta. */
    fun at(dep0: Long, tS: Long): LL = Geo.pointAtKm(TestTrips.ridePath, cum, kmAtBeta * (tS - dep0) / 190.0)!!
}

class NearbyTripsTest {
    @get:Rule val rules = SharedRules.use()

    private fun v(id: String, from: LL, to: LL, extra: Boolean = false): Vehicle =
        Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate("d")
            .setFrom(from.coord())
            .setTo(to.coord())
            .setExtra(extra)
            .build()

    private val here = stopA

    @Test
    fun picksTheVehiclesWhoseWayPassesYouGoingYourWay() {
        val vs =
            listOf(
                v("east", stopA, stopB), // along you, going east
                v("far", north(stopA, 2000.0), north(stopB, 2000.0)), // 2 km north
                v("west", north(stopB, 100.0), north(stopA, 100.0)), // 100 m north, the other way
                v("extra", stopA, stopB, extra = true),
                v("near-north", north(stopA, 250.0), north(stopB, 250.0)),
            )
        val going = NearbyTrips.picks(here, 90.0, vs, 6)
        assertEquals(listOf("east", "near-north"), going.picks.map { it.tripId })
        assertFalse(going.crowded)
        // your way not known: the one the other way counts too, nearest first
        val unknown = NearbyTrips.picks(here, null, vs, 6)
        assertEquals(listOf("east", "west", "near-north"), unknown.picks.map { it.tripId })
        assertEquals(90.0, unknown.picks[0].heading!!, 1.0)
        assertEquals(270.0, unknown.picks[1].heading!!, 1.0)
    }

    @Test
    fun aVehicleStandingAtAStopGoesWhereItGoesOn() {
        val standing =
            Vehicle.newBuilder()
                .setTripId("s")
                .setServiceDate("d")
                .setFrom(stopA.coord())
                .setTo(stopA.coord())
                .setOnward(kante.v1.Onward.newBuilder().setTo(stopB.coord()).setNextSeq(4))
                .build()
        assertEquals(90.0, NearbyTrips.picks(here, null, listOf(standing), 6).picks[0].heading!!, 1.0)
        assertEquals(1, NearbyTrips.picks(here, 90.0, listOf(standing), 6).picks.size)
        assertEquals(0, NearbyTrips.picks(here, 270.0, listOf(standing), 6).picks.size)
    }

    @Test
    fun theBoxIsAroundYouAndAsWideAsTwoMinutesOfTravel() {
        val box = NearbyTrips.boxAround(here, 1000.0)
        assertEquals(here.lat - 0.008993, box.southWest.lat, 0.0001)
        assertEquals(here.lat + 0.008993, box.northEast.lat, 0.0001)
        assertTrue(box.southWest.lon < here.lon && box.northEast.lon > here.lon)
        assertEquals(900.0, NearbyTrips.halfFor(2.0), 0.0)
        assertEquals(1200.0, NearbyTrips.halfFor(10.0), 0.0)
        assertEquals(3000.0, NearbyTrips.halfFor(60.0), 0.0)
    }

    @Test
    fun aTripIsHandedOverWhole() {
        val r = FastBus.ride("trip-22", T)
        val bare =
            r.intermediateList[0].toBuilder().setSkipped(true).setQuay(r.from.quay.toBuilder().clearPos()).build()
        val trip = FastBus.trip(r).toBuilder().setCalls(1, bare).setCancelled(true).build()
        val c = trip.wire()
        assertEquals("trip-22|2027-01-15", c.key)
        assertTrue(c.live && c.cancelled)
        assertEquals(lineKey(r.line), c.line)
        assertEquals(r.path, c.path)
        assertEquals(listOf(0L, 10L, 20L), c.pathAt)
        val first = c.calls[0]
        assertEquals(T.toDouble(), first.dep!!, 0.0)
        assertNull(first.arr)
        assertEquals("st:Alpha", first.station)
        assertEquals(stopA.lon, first.at!![1], 1e-6)
        assertTrue(c.calls[1].skipped)
        assertNull(c.calls[1].at)
    }
}

class RideOfferStateTest {
    @get:org.junit.Rule val trackingRules = app.omniroute.santiago.kante.SharedRules.use()
    private val m = TestTrips.model()
    private val at = (T + 30) * 1000
    private val offer =
        RideOffer(
            key = "trip-22|2027-01-15",
            tripId = "trip-22",
            serviceDate = "2027-01-15",
            line = "B 22",
            headsign = "Ostring",
            nextStop = "Beta",
            journey = TestTrips.journey(),
            id = 1,
        )

    @Test
    fun anOfferTakesTheNoticeOfAnotherVehicle() {
        val view = Followed(m).show(at)
        val plain = describe(m, view.copy(other = true), null, at, Extras(to = "Home"))
        assertTrue(FollowNotice.OTHER_VEHICLE in plain.notices)
        assertNull(plain.rideOffer)

        val offered = describe(m, view.copy(other = true), null, at, Extras(to = "Home", rideOffer = offer))
        assertFalse(FollowNotice.OTHER_VEHICLE in offered.notices)
        assertEquals(offer, offered.rideOffer)
    }

    @Test
    fun noOfferOnceArrived() {
        val s = m.state((T + 2000) * 1000, Extras(to = "Home", rideOffer = offer))
        assertNull(s.rideOffer)
        assertTrue(s.arrived)
    }
}
