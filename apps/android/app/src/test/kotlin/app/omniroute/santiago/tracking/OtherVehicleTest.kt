package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.tracking.TestTrips.T
import app.omniroute.santiago.tracking.TestTrips.stopA
import app.omniroute.santiago.tracking.TestTrips.stopB
import app.omniroute.santiago.tracking.TestTrips.stopC
import kante.v1.Journey
import kante.v1.Line
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.RideLeg
import kante.v1.Trip
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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

/** The engine's words of that trip, as the apps hand them on to the rules. */
internal fun knownOf(t: Trip): String =
    JSONObject()
        .put(
            "trips",
            JSONArray()
                .put(
                    JSONObject()
                        .put("key", tripKey(t.tripId, t.serviceDate))
                        .put("live", true)
                        .put("line", "${t.line.modeValue}|${t.line.category}|${t.line.name}")
                        .put("path", t.path)
                        .put("pathAt", JSONArray(t.pathAtList))
                        .put(
                            "calls",
                            JSONArray(
                                t.callsList.map {
                                    JSONObject()
                                        .put("seq", it.seq)
                                        .put("arr", if (it.hasArr()) u32(it.arr) else null)
                                        .put("dep", if (it.hasDep()) u32(it.dep) else null)
                                        .put("station", it.quay.stationId)
                                        .put("ll", JSONArray(listOf(it.quay.pos.lon, it.quay.pos.lat)))
                                },
                            ),
                        ),
                ),
        )
        .toString()

/** An offer of the vehicle [trip], which calls at Gamma next. */
internal fun offerOf(trip: Trip, journey: Journey, later: Long = 0) =
    RideOffer(
        trip,
        journey,
        FollowWire.Offer(
            arrival = secs(journey.arr).toDouble(),
            id = 1,
            key = tripKey(trip.tripId, trip.serviceDate),
            kind = FollowWire.OfferKind.VEHICLE,
            later = later,
            nextSeq = 5,
            which = FollowWire.Which.ANOTHER,
        ),
    )

class RideOfferStateTest {
    @get:org.junit.Rule val trackingRules = app.omniroute.santiago.kante.SharedRules.use()
    private val m = TestTrips.model()
    private val at = (T + 30) * 1000
    private val offer = offerOf(FastBus.trip(FastBus.ride("trip-22", T, name = "22")), TestTrips.journey())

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
