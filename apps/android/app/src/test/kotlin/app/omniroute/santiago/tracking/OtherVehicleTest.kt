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
import org.json.JSONObject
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

    fun candidate(r: RideLeg) = NearbyTrips.candidateOf(trip(r))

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
        assertEquals("trip-22|2027-01-15", d.match.key)
        assertNull("one answer is not enough", first.proposal)
        assertTrue(first.hit)

        // 20 s of fixes later: the same trip again
        val second = det.check(FastBus.fixes(dep, 10, 80), planned, listOf(cand), true, false, now(dep + 81))
        val p = second.proposal!!
        assertEquals("trip-22|2027-01-15", p.match.key)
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
        det.dismiss(cand.getString("key"))
        val c = det.check(FastBus.fixes(dep, 10, 80), planned, listOf(cand), true, false, now(dep + 81))
        assertNull(c.proposal)
        assertFalse("not worth looking around for more often", c.hit)
    }

    @Test
    fun aTripTheEngineHadNoSensibleJourneyFromWaitsAWhile() {
        val det = OtherVehicleDetector()
        det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), true, false, now(dep + 61))
        val p = det.check(FastBus.fixes(dep, 10, 80), planned, listOf(cand), true, false, now(dep + 81)).proposal!!
        assertFalse(det.planned(p.id, null, null, now(dep + 81), active = true, down = false))
        fun again(to: Long) =
            det.check(FastBus.fixes(dep, 10, to), planned, listOf(cand), true, false, now(dep + to + 1)).proposal
        assertNull(again(100))
        det.routingChanged()
        assertNotNull("other settings may find one", again(105))
        assertNull("asked for once", again(120))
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

    /** The next bus of the planned line, with the same stops: nothing to ask, the ride goes by its times. */
    @Test
    fun anotherVehicleOfThePlannedLineTakesTheRidesPlace() {
        val same = FastBus.candidate(FastBus.ride("trip-10b", dep))
        fun second(rides: List<RideDetect.Candidate>): OtherVehicleDetector.Check {
            val det = OtherVehicleDetector()
            val first = det.check(FastBus.fixes(dep, 10, 60), rides, listOf(same), true, false, now(dep + 61))
            assertNull(first.replace)
            return det.check(FastBus.fixes(dep, 10, 80), rides, listOf(same), true, false, now(dep + 81))
        }
        val c = second(planned)
        assertEquals(0, c.replace)
        assertEquals("trip-10b|2027-01-15", (c.decision as RideDetect.Decision.Ride).match.key)
        assertNull("nothing comes after it", c.proposal)
        val change = FastBus.planned(FastBus.ride("trip-20", dep + 900, name = "20"))
        val before = second(planned + change)
        assertEquals(0, before.replace)
        assertNotNull("an earlier change may be made now", before.proposal)
        // One whose end they have reached is behind them, one that goes on as another trip is not left for it.
        assertNull(second(planned.map { it.copy(got = true) }).replace)
        assertNull(second(planned.map { it.copy(continues = true) }).replace)
    }

    @Test
    fun theNextOfTheLineTakesThePlaceOfACancelledOne() {
        val bus = FastBus.ride("trip-10", dep)
        val next = listOf(FastBus.candidate(FastBus.ride("trip-10b", dep)))
        fun second(ride: RideLeg): OtherVehicleDetector.Check {
            val det = OtherVehicleDetector()
            val rides = FastBus.planned(ride)
            det.check(FastBus.fixes(dep, 10, 60), rides, next, true, false, now(dep + 61))
            return det.check(FastBus.fixes(dep, 10, 80), rides, next, true, false, now(dep + 81))
        }
        val runs = second(bus)
        assertTrue(runs.settled)
        assertNull(runs.replace)
        val c = second(bus.toBuilder().setCancelled(true).build())
        assertFalse(c.settled)
        assertEquals(0, c.replace)
        assertEquals("trip-10b|2027-01-15", (c.decision as RideDetect.Decision.Ride).match.key)
    }

    @Test
    fun anotherJourneyOfTheTripKeepsWhatWasDeclinedAndNoPlanOutlivesOne() {
        val det = OtherVehicleDetector()
        offered(det)
        det.dismiss(cand.getString("key"))
        det.replanned()
        det.check(FastBus.fixes(dep, 10, 90), planned, listOf(cand), true, false, now(dep + 91))
        assertNull(
            det.check(FastBus.fixes(dep, 10, 110), planned, listOf(cand), true, false, now(dep + 111)).proposal,
        )
        val asked = OtherVehicleDetector()
        asked.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), true, false, now(dep + 61))
        val p = asked.check(FastBus.fixes(dep, 10, 80), planned, listOf(cand), true, false, now(dep + 81)).proposal!!
        asked.superseded()
        assertFalse(asked.planned(p.id, onward(dep + 900), now(dep + 990), now(dep + 82), active = true, down = false))
    }

    @Test
    fun resetForgetsWhatWasDeclinedButANewClockDoesNot() {
        val det = OtherVehicleDetector()
        fun proposal(): OtherVehicleDetector.Proposal? {
            det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), true, false, now(dep + 61))
            return det.check(FastBus.fixes(dep, 10, 80), planned, listOf(cand), true, false, now(dep + 81)).proposal
        }
        det.dismiss(cand.getString("key"))
        assertNull(proposal())
        det.clockChanged()
        assertNull(proposal())
        det.routingChanged()
        assertNull(proposal())
        det.reset()
        assertNotNull(proposal())
    }

    private fun onward(arrives: Long) =
        Journey.newBuilder().setArr(arrives.toInt()).addLegs(Leg.newBuilder().setRide(other)).build()

    /** An offer from the fixes up to 80 s after the departure. */
    private fun offered(det: OtherVehicleDetector): Long {
        det.check(FastBus.fixes(dep, 10, 60), planned, listOf(cand), true, false, now(dep + 61))
        val p = det.check(FastBus.fixes(dep, 10, 80), planned, listOf(cand), true, false, now(dep + 81)).proposal!!
        assertTrue(det.planned(p.id, onward(dep + 900), now(dep + 990), now(dep + 81), active = true, down = false))
        return p.id
    }

    @Test
    fun anOfferIsTakenOnceAndOnlyWhileTheFixesSpeakForIt() {
        val det = OtherVehicleDetector()
        val id = offered(det)
        assertEquals(now(dep + 81), det.held)
        assertEquals(RideTaken.TAKEN, det.take(id, now(dep + 90)))
        assertEquals(RideTaken.GONE, det.take(id, now(dep + 90)))
        val late = OtherVehicleDetector()
        val old = offered(late)
        assertTrue(
            "90 s",
            late.run {
                tick(now(dep + 171))
                held != null
            },
        )
        assertEquals(RideTaken.GONE, late.take(old, now(dep + 172)))
    }

    @Test
    fun aWayPlannedAgainIsTakenOnlyIfItIsInTime() {
        val det = OtherVehicleDetector()
        val id = offered(det)
        val end = now(dep + 990)
        assertEquals(RideTaken.TOO_LATE, det.take(id, now(dep + 90), onward(dep + 990 + 31 * 60), end))
        assertEquals("still on offer", now(dep + 81), det.held)
        assertEquals(RideTaken.TAKEN, det.take(id, now(dep + 90), onward(dep + 990 + 30 * 60), end))
        assertNull(det.held)
    }

    /** While they are asked something about the first vehicle, the fixes come to speak for another one. */
    @Test
    fun onlyTheOfferTheyTappedIsTaken() {
        val det = OtherVehicleDetector()
        val tapped = offered(det)
        val next = NearbyTrips.candidateOf(FastBus.trip(FastBus.ride("trip-33", dep, name = "33")))
        fun look(to: Long) =
            det.check(FastBus.fixes(dep, 10, to), planned, listOf(next), true, false, now(dep + to + 1)).proposal
        val p = look(100) ?: look(120)!!
        assertEquals("trip-33|2027-01-15", p.match.key)
        assertTrue(det.planned(p.id, onward(dep + 900), now(dep + 990), now(dep + 121), active = true, down = false))
        assertEquals(RideTaken.GONE, det.take(tapped, now(dep + 122)))
        assertEquals(RideTaken.GONE, det.take(tapped, now(dep + 122), onward(dep + 900), now(dep + 990)))
        assertNotNull("the other one is still on offer", det.held)
        assertEquals(RideTaken.TAKEN, det.take(p.id, now(dep + 122)))
    }

    @Test
    fun aLookupStoppedWithTheAppIsAskedForAgain() {
        val det = OtherVehicleDetector()
        fun look(to: Long) =
            det.check(FastBus.fixes(dep, 10, to), planned, emptyList(), false, false, now(dep + to), available = true)
                .look
        val first = look(60)!!
        assertEquals(900.0, first.half, 100.0)
        assertNull(look(70))
        det.pause()
        val second = look(80)!!
        assertFalse(det.looked(first.id, true, now(dep + 81)))
        assertTrue(det.looked(second.id, true, now(dep + 81)))
    }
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
    fun aTripIsHandedOverWhole() {
        val r = FastBus.ride("trip-22", T)
        val bare =
            r.intermediateList[0].toBuilder().setSkipped(true).setQuay(r.from.quay.toBuilder().clearPos()).build()
        val trip = FastBus.trip(r).toBuilder().setCalls(1, bare).setCancelled(true).build()
        val c = NearbyTrips.candidateOf(trip)
        assertEquals("trip-22|2027-01-15", c.getString("key"))
        assertTrue(c.getBoolean("live"))
        val whole = c.getJSONObject("trip")
        assertEquals(RideDetect.lineKey(r.line), whole.getString("line"))
        assertTrue(whole.getBoolean("cancelled"))
        assertEquals(r.path, whole.getString("path"))
        assertEquals("[0,10,20]", whole.getJSONArray("pathAt").toString())
        val calls = whole.getJSONArray("calls")
        val first = calls.getJSONObject(0)
        assertEquals(T, first.getLong("dep"))
        assertFalse(first.has("arr"))
        assertEquals("st:Alpha", first.getString("station"))
        assertEquals(stopA.lon, first.getJSONArray("ll").getDouble(0), 1e-6)
        assertTrue(calls.getJSONObject(1).getBoolean("skipped"))
        assertFalse(calls.getJSONObject(1).has("ll"))
    }

    @Test
    fun aTripNobodyCanBePlacedOnLeavesItOpen() {
        val dep = T
        val planned = FastBus.planned(FastBus.ride("trip-10", dep + 300))
        val trip = FastBus.trip(FastBus.ride("trip-22", dep))
        fun decided(near: Trip) =
            OtherVehicleDetector()
                .check(
                    FastBus.fixes(dep, 10, 60),
                    planned,
                    listOf(NearbyTrips.candidateOf(near)),
                    true,
                    false,
                    (dep + 61) * 1000,
                )
                .decision
        val lone = trip.toBuilder().clearCalls().addCalls(trip.getCalls(0)).build()
        assertTrue(decided(lone) is RideDetect.Decision.Unsure)
        val off = trip.toBuilder().setCancelled(true).build()
        assertTrue("nobody sits in a cancelled one", decided(off) is RideDetect.Decision.None)
    }
}

class OnboardAnswerTest {
    private fun journey(arr: Long, vararg rides: RideLeg): Journey =
        Journey.newBuilder().setArr(arr.toInt()).addAllLegs(rides.map { Leg.newBuilder().setRide(it).build() }).build()

    private val onward = FastBus.ride("trip-22", T)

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
            heldAtMs = at,
            id = 1,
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
