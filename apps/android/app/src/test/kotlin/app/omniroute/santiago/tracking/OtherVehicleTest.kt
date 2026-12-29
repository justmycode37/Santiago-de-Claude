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
            .build()

    fun candidate(r: RideLeg) = NearbyTrips.candidateOf(trip(r))!!

    /** Where a bus that left Alpha at dep0 is at tS (unix s), between Alpha and Beta. */
    fun at(dep0: Long, tS: Long): LL = Geo.pointAtKm(TestTrips.ridePath, cum, kmAtBeta * (tS - dep0) / 190.0)!!

    /** The fixes of someone riding it, every 5 s from `from` to `to` s after the departure. */
    fun fixes(dep0: Long, from: Long, to: Long, acc: Double = 8.0): List<Fix> =
        (from..to step 5).map { k -> fix(at(dep0, dep0 + k), dep0 + k, acc) }

    fun planned(r: RideLeg) = RideDetect.candidates(TestTrips.model(TestTrips.journey(r)))
}

class OtherVehicleDetectorTest {
    @get:Rule val rules = SharedRules.use()

    private val dep = T
    private val other = FastBus.ride("trip-22", dep, name = "22")
    private val plannedRide = FastBus.ride("trip-10", dep + 300)
    private val planned = FastBus.planned(plannedRide)
    private val cand = FastBus.candidate(other)

    private fun now(tS: Long) = tS * 1000

    @Test
    fun twoAnswersInARowNameTheOtherVehicle() {
        val det = OtherVehicleDetector()
        val first = det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), true, false, now(dep + 61))
        assertTrue(first.moving)
        assertFalse(first.settled)
        val d = first.decision as RideDetect.Decision.Ride
        assertEquals("trip-22|2027-01-15", d.cand.key)
        assertNull("one answer is not enough", first.proposal)
        assertTrue(first.hit)

        // 20 s of fixes later: the same trip again
        val second = det.check(FastBus.fixes(dep, 10, 80), planned, listOf(cand), true, false, now(dep + 81))
        val p = second.proposal!!
        assertEquals("trip-22|2027-01-15", p.cand.key)
        assertEquals(3, p.match.lastSeq) // behind it Alpha…
        assertEquals(4, p.match.nextSeq) // …ahead Beta
        assertEquals(3, p.match.boardSeq)
    }

    @Test
    fun aTimerTickWithNoNewFixIsNotASecondAnswer() {
        val det = OtherVehicleDetector()
        val fixes = FastBus.fixes(dep, 10, 60)
        det.check(fixes, planned, listOf(cand), true, false, now(dep + 61))
        val again = det.check(fixes, planned, listOf(cand), true, false, now(dep + 70))
        assertNull(again.proposal)
        // and the answer that follows on a new fix 15 s after the first counts
        assertNotNull(det.check(FastBus.fixes(dep, 10, 76), planned, listOf(cand), true, false, now(dep + 77)).proposal)
    }

    @Test
    fun twoAnswersTooCloseTogetherDoNotCount() {
        val det = OtherVehicleDetector()
        det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), true, false, now(dep + 61))
        val soon = det.check(FastBus.fixes(dep, 10, 65), planned, listOf(cand), true, false, now(dep + 66))
        assertNull(soon.proposal) // 5 s of fixes: the same view of the same road
    }

    @Test
    fun onThePlannedRideNothingMoreIsAsked() {
        val det = OtherVehicleDetector()
        val fixes = FastBus.fixes(dep + 300, 10, 60)
        val c = det.check(fixes, planned, listOf(cand), true, false, now(dep + 361))
        assertTrue(c.moving)
        assertTrue(c.settled)
        assertTrue(c.decision is RideDetect.Decision.Planned)
        assertNull(c.proposal)
    }

    @Test
    fun noVehicleAroundFitsIsNone() {
        val det = OtherVehicleDetector()
        val c = det.check(FastBus.fixes(dep, 10, 60), planned, emptyList(), true, false, now(dep + 61))
        assertTrue(c.moving)
        assertTrue(c.decision is RideDetect.Decision.None)
        assertFalse(c.hit)
        assertNull(c.proposal)
    }

    @Test
    fun beforeTheVehiclesAreKnownThePlannedRidesAloneAreTheAnswer() {
        val det = OtherVehicleDetector()
        // (nearOk false: not asked yet) the other trip is not looked at
        val c = det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), false, false, now(dep + 61))
        assertTrue(c.decision is RideDetect.Decision.None)
    }

    @Test
    fun tooManyAlikeIsUnsure() {
        val det = OtherVehicleDetector()
        val c = det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), true, true, now(dep + 61))
        assertTrue(c.decision is RideDetect.Decision.Unsure)
        assertNull(c.proposal)
        assertTrue(c.hit)
    }

    @Test
    fun twoLinesOnTheSameRoadAreUnsureUntilTheyPart() {
        val det = OtherVehicleDetector()
        val twin = FastBus.candidate(FastBus.ride("trip-23", dep + 5, name = "23")) // 5 s behind: bunched
        val c = det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand, twin), true, false, now(dep + 61))
        assertTrue(c.decision is RideDetect.Decision.Unsure)
    }

    @Test
    fun aVehicleYouSaidNoToIsLeftAlone() {
        val det = OtherVehicleDetector()
        det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), true, false, now(dep + 61))
        det.dismiss(cand.key)
        assertTrue(det.isDismissed(cand.key))
        val c = det.check(FastBus.fixes(dep, 10, 80), planned, listOf(cand), true, false, now(dep + 81))
        assertNull(c.proposal)
        assertFalse("not worth looking around for more often", c.hit)
    }

    @Test
    fun aTripTheEngineHadNoSensibleJourneyFromWaitsAWhile() {
        val det = OtherVehicleDetector()
        det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), true, false, now(dep + 61))
        det.failed(cand.key, now(dep + 60) + 120_000)
        assertNull(det.check(FastBus.fixes(dep, 10, 80), planned, listOf(cand), true, false, now(dep + 81)).proposal)
        // two minutes on it may be tried again
        assertTrue(det.blocked(cand.key, now(dep + 100)))
        assertFalse(det.blocked(cand.key, now(dep + 200)))
    }

    @Test
    fun standingStillIsNotMoving() {
        val det = OtherVehicleDetector()
        val still = (0..12).map { k -> fix(stopA, dep + 10 + k * 5, 8.0) }
        val c = det.check(still, planned, listOf(cand), true, false, now(dep + 75))
        assertFalse(c.moving)
        assertNull(c.decision)
    }

    @Test
    fun walkingIsNotMoving() {
        val det = OtherVehicleDetector()
        val walk = (0..12).map { k -> fix(GpsFilter.offset(stopA, 1.4 * k * 5, 0.0), dep + 10 + k * 5, 8.0) }
        assertFalse(det.check(walk, planned, listOf(cand), true, false, now(dep + 75)).moving)
    }

    @Test
    fun staleFixesAreNotMoving() {
        val det = OtherVehicleDetector()
        // the newest fix is a minute old (a tunnel)
        assertFalse(det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), true, false, now(dep + 125)).moving)
    }

    @Test
    fun resetForgetsEverything() {
        val det = OtherVehicleDetector()
        det.dismiss("x")
        det.failed("y", Long.MAX_VALUE)
        det.reset()
        assertFalse(det.isDismissed("x"))
        assertFalse(det.blocked("y", 0))
    }
}

class NearbyTripsTest {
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
    fun askedForAtMostMaxAndCrowdedWhenMoreSitRightBesideYou() {
        val vs = (1..8).map { v("t$it", north(stopA, it * 5.0), north(stopB, it * 5.0)) }
        val p = NearbyTrips.picks(here, null, vs, 6)
        assertEquals(6, p.picks.size)
        assertEquals("t1", p.picks[0].tripId) // nearest first
        assertTrue(p.crowded)
        assertFalse(NearbyTrips.picks(here, null, vs.take(3), 6).crowded)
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
    fun aTripAsACandidate() {
        val c = FastBus.candidate(FastBus.ride("trip-22", T))
        assertEquals("trip-22|2027-01-15", c.key)
        assertFalse(c.planned)
        assertTrue(c.live)
        assertEquals(3, c.stops.size)
        assertEquals(0.0, c.stops[0].km, 1e-3)
        assertEquals(FastBus.kmAtBeta, c.stops[1].km, 1e-3)
        assertEquals(T, c.stops[0].dep)
        assertEquals(T + 190, c.stops[1].arr)
        assertEquals(T + 200, c.stops[1].dep)
        assertEquals(T + 390, c.stops[2].arr)
    }

    @Test
    fun aCancelledTripOrOneWithoutStopsIsNoCandidate() {
        val t = FastBus.trip(FastBus.ride("x", T))
        assertNull(NearbyTrips.candidateOf(t.toBuilder().setCancelled(true).build()))
        assertNull(NearbyTrips.candidateOf(t.toBuilder().clearCalls().addCalls(t.getCalls(0)).build()))
    }

    @Test
    fun aStopTheTripSkipsIsLeftOut() {
        val t = FastBus.trip(FastBus.ride("x", T))
        val skipped = t.toBuilder().setCalls(1, t.getCalls(1).toBuilder().setSkipped(true)).build()
        val c = NearbyTrips.candidateOf(skipped)!!
        assertEquals(listOf(3, 5), c.stops.map { it.seq })
        assertEquals(Geo.lengthKm(TestTrips.ridePath), c.stops[1].km, 1e-3)
    }

    @Test
    fun withoutAWayItGoesStopToStop() {
        val t = FastBus.trip(FastBus.ride("x", T)).toBuilder().clearPath().clearPathAt().build()
        val c = NearbyTrips.candidateOf(t)!!
        assertEquals(3, c.path.size)
        assertEquals(Geo.distKm(stopA, stopB), c.stops[1].km, 1e-3)
        assertEquals(Geo.distKm(stopA, stopB) + Geo.distKm(stopB, stopC), c.stops[2].km, 1e-3)
    }

    @Test
    fun whichWayTheFixesGo() {
        val course =
            listOf(fix(stopA, 0, 8.0), fix(GpsFilter.offset(stopA, 10.0, 0.0), 5, 8.0, speed = 5f, bearing = 123f))
        assertEquals(123.0, NearbyTrips.headingOf(course)!!, 0.01)
        // no course from the phone: the way they moved over 20 s
        val moved = listOf(fix(stopA, 0, 8.0), fix(GpsFilter.offset(stopA, 0.0, 80.0), 15, 8.0))
        assertEquals(0.0, NearbyTrips.headingOf(moved)!!, 1.0)
        // too little, or too coarse, to say
        assertNull(NearbyTrips.headingOf(listOf(fix(stopA, 0, 8.0), fix(GpsFilter.offset(stopA, 10.0, 0.0), 15, 8.0))))
        assertNull(
            NearbyTrips.headingOf(listOf(fix(stopA, 0, 8.0), fix(GpsFilter.offset(stopA, 500.0, 0.0), 15, 120.0))),
        )
        assertNull(NearbyTrips.headingOf(emptyList()))
    }
}

class SensibleJourneyTest {
    private val key = "trip-22|2027-01-15"

    private fun journey(arr: Long, vararg rides: RideLeg): Journey =
        Journey.newBuilder().setArr(arr.toInt()).addAllLegs(rides.map { Leg.newBuilder().setRide(it).build() }).build()

    private val onward = FastBus.ride("trip-22", T)
    private val match = RideDetect.Match(key, 5.0, 3, 3, 4, 0.4)
    private val end = (T + 990) * 1000
    private val now = (T + 100) * 1000

    @Test
    fun aWayThereNoLaterThanHalfAnHourAfterTheOneFollowed() {
        assertTrue(OtherVehicleDetector.sensible(journey(T + 900, onward), match, key, emptySet(), end, now))
        assertTrue(OtherVehicleDetector.sensible(journey(T + 990 + 1700, onward), match, key, emptySet(), end, now))
        assertFalse(OtherVehicleDetector.sensible(journey(T + 990 + 1900, onward), match, key, emptySet(), end, now))
    }

    @Test
    fun whenTheOneFollowedCannotBeMadeItIsMeasuredFromNow() {
        val late = (T + 5000) * 1000 // the planned trip's end has passed
        assertTrue(OtherVehicleDetector.sensible(journey(T + 5000 + 1700, onward), match, key, emptySet(), end, late))
        assertFalse(OtherVehicleDetector.sensible(journey(T + 5000 + 1900, onward), match, key, emptySet(), end, late))
        assertTrue(
            OtherVehicleDetector.sensible(journey(T + 100 + 1700, onward), match, key, emptySet(), null, now),
        ) // no end known
    }

    @Test
    fun aJourneyWithoutARideIsNothing() {
        assertFalse(
            OtherVehicleDetector.sensible(
                Journey.newBuilder().setArr(T.toInt()).build(),
                match,
                key,
                emptySet(),
                end,
                now,
            ),
        )
    }

    @Test
    fun notGettingOffAtTheNextStopJustToRideBack() {
        // off at Beta (seq 4, the next stop), and a ride from Beta that calls at Alpha again: back where you were
        val first =
            FastBus.ride("trip-22", T)
                .toBuilder()
                .setTo(TestTrips.call(4, "Beta", stopB, T + 190, null))
                .clearIntermediate()
                .build()
        val back =
            RideLeg.newBuilder()
                .setTripId("back")
                .setServiceDate("d")
                .setFrom(TestTrips.call(1, "Beta", stopB, null, T + 400))
                .setTo(TestTrips.call(2, "Alpha", stopA, T + 600, null))
                .build()
        assertFalse(OtherVehicleDetector.sensible(journey(T + 700, first, back), match, key, emptySet(), end, now))
        // a change onto a train that goes on elsewhere is fine
        val on = back.toBuilder().setTo(TestTrips.call(2, "Gamma", north(stopC, 5000.0), T + 600, null)).build()
        assertTrue(OtherVehicleDetector.sensible(journey(T + 700, first, on), match, key, emptySet(), end, now))
        // staying on a trip of the plan past its stop: getting off and going back is just what to do
        assertTrue(OtherVehicleDetector.sensible(journey(T + 700, first, back), match, key, setOf(key), end, now))
    }

    @Test
    fun theEarliestWayWithARideIsTheOneTaken() {
        val walkOnly =
            Journey.newBuilder().setArr((T + 10).toInt()).addLegs(Leg.newBuilder().setWalk(TestTrips.access())).build()
        val late = journey(T + 2000, onward)
        val early = journey(T + 1000, onward)
        val r = PlanResponse.newBuilder().addJourneys(late).addJourneys(walkOnly).addJourneys(early).build()
        assertEquals(T.toInt() + 1000, OtherVehicleDetector.best(r)!!.arr)
        assertNull(OtherVehicleDetector.best(PlanResponse.newBuilder().addJourneys(walkOnly).build()))
        assertNull(OtherVehicleDetector.best(PlanResponse.getDefaultInstance()))
    }
}

class RideOfferStateTest {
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
            heldAtMs = at,
        )

    @Test
    fun anOfferTakesTheNoticeOfAnotherVehicle() {
        val plain = describe(m, Tracker(), null, at, Extras(to = "Home", otherVehicle = true))
        assertTrue(FollowNotice.OTHER_VEHICLE in plain.notices)
        assertNull(plain.rideOffer)

        val offered = describe(m, Tracker(), null, at, Extras(to = "Home", otherVehicle = true, rideOffer = offer))
        assertFalse(FollowNotice.OTHER_VEHICLE in offered.notices)
        assertEquals(offer, offered.rideOffer)
    }

    @Test
    fun noOfferOnceArrived() {
        val s = describe(m, Tracker(), null, at, Extras(to = "Home", arrived = true, rideOffer = offer))
        assertNull(s.rideOffer)
        assertTrue(s.arrived)
    }
}
