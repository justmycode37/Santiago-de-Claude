package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.KanteClient
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import kante.v1.AroundRequest
import kante.v1.Hills
import kante.v1.Mode
import kante.v1.OnboardRef
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.Stairs
import kante.v1.Trip
import kante.v1.Via
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class FollowRoutingTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()
    private val now = (TestTrips.T + 640) * 1000
    private val options =
        PlanOptions.newBuilder()
            .setWalkSpeed(0.72f)
            .setWheelchair(true)
            .setStairs(Stairs.STAIRS_NEVER)
            .setEscalators(false)
            .setHills(Hills.HILLS_AVOID)
            .setFlatterChanges(false)
            .setTransferMarginS(240)
            .setMaxWalkMin(12.5f)
            .setMaxTransfers(0)
            .addModes(Mode.MODE_BUS)
            .addModes(Mode.MODE_TRAM)
            .build()
    private val routing = FollowRouting(options)
    private val journey = TestTrips.journey()
    private val state = FollowState(journey, 1, TestTrips.stopB.coord(), null, onBoard = true)

    @Test
    fun missingLocalEngineNeverSendsMyPositionSearchAreaOrDestinationToTheServer() = runBlocking {
        val sent = CopyOnWriteArrayList<String>()
        val http =
            OkHttpClient.Builder()
                .addInterceptor {
                    sent.add(it.request().url.pathSegments.last())
                    throw IOException("Unexpected server request")
                }
                .build()
        val client = KanteClient("https://example.invalid/", http)
        val here = TestTrips.walkStart
        val ask = FollowWire.WalkAsk(from = here.place(), id = 1, limitS = 80, step = 0, time = now / 1000)
        val trip = Trip.newBuilder().setTripId("other").setServiceDate("20270115").addCalls(TestTrips.ride().to).build()
        val plan = FollowWire.Plan(id = 1, key = "other|20270115", lastSeq = 4, nextSeq = 5, taking = false)
        val around = AroundRequest.newBuilder().setCenter(here.coord()).setHalfM(8).build()
        try {
            assertTrue(runCatching { client.around(around) }.isFailure)
            assertTrue(runCatching { routing.alternative(client, journey, trip, plan, now, null) }.isFailure)
            assertTrue(runCatching { client.planWalk(routing.walk(ask, TestTrips.access(), 75f)) }.isFailure)
            assertEquals(emptyList<String>(), sent)
        } finally {
            http.dispatcher.executorService.shutdown()
        }
    }

    @Test
    fun restorePreservesOptionalZeroFalseAndRepeatedFields() {
        val parsed = FollowRouting.decode(routing.encode())!!
        assertEquals(options, parsed)
        assertTrue(parsed.hasMaxTransfers())
        assertTrue(parsed.hasEscalators())
        assertTrue(parsed.hasFlatterChanges())
        assertEquals(2, parsed.modesCount)
        val empty = PlanOptions.getDefaultInstance()
        assertEquals(empty, FollowRouting.decode(FollowRouting(empty).encode()))
        assertNull(FollowRouting.decode(null))
        assertNull(FollowRouting.decode("invalid/bytes!"))
        assertNull(FollowRouting.decode("AQ=="))
    }

    @Test
    fun manualPlanFromVehicleAndFromFootBothRespectSettings() {
        val ride = TestTrips.ride()
        val vehicle =
            OnboardRef.newBuilder().setTripId(ride.tripId).setServiceDate(ride.serviceDate).setNextSeq(5).build()
        val aboard = routing.replan(state, PlanStart.Aboard(vehicle), now)!!
        assertEquals(options, aboard.options)
        assertEquals(vehicle, aboard.onboard)
        assertEquals(TestTrips.dest.coord(), aboard.to.pos)
        assertFalse(aboard.to.hasName())
        assertEquals((now / 1000).toInt(), aboard.time)
        val here = PlaceRef.newBuilder().setPos(TestTrips.walkStart.coord()).build()
        val off = routing.replan(state.copy(offRoute = true), PlanStart.At(here), now)!!
        assertEquals(options, off.options)
        assertFalse(off.hasOnboard())
        assertEquals(here, off.from)
        assertEquals("by the timetable", state.position, routing.replan(state, null, now)!!.from.pos)
        assertNull(routing.replan(state.copy(position = null), null, now))
    }

    @Test
    fun alternativeRideKeepsNextStopDestinationAndSettings() {
        val trip = Trip.newBuilder().setTripId("other").setServiceDate("20270115").addCalls(TestTrips.ride().to).build()
        val request = routing.fromVehicle(journey.toBuilder().removeLegs(2).build(), trip, 5, now, 4)!!
        assertEquals(options, request.options)
        assertEquals("other", request.onboard.tripId)
        assertEquals("20270115", request.onboard.serviceDate)
        assertEquals(5, request.onboard.nextSeq)
        assertEquals("st:Gamma", request.to.id)
        assertFalse(request.to.hasName())
        assertFalse(routing.fromVehicle(journey, trip, null, now, 4)!!.onboard.hasNextSeq())
        assertFalse(routing.fromVehicle(journey, trip, 4, now, 4)!!.onboard.hasNextSeq())
        assertFalse(routing.fromVehicle(journey, trip, 5, now + 400_000, 4)!!.onboard.hasNextSeq())
        val skipped = trip.toBuilder().setCalls(0, trip.getCalls(0).toBuilder().setSkipped(true)).build()
        assertFalse(routing.fromVehicle(journey, skipped, 5, now, 4)!!.onboard.hasNextSeq())
    }

    /** A new way there still goes by the places they have not been to yet. */
    @Test
    fun aNewPlanKeepsThePlacesStillAhead() {
        fun via(station: String, stay: Int = 0) =
            Via.newBuilder().setPlace(PlaceRef.newBuilder().setId(station)).setStayS(stay).build()
        val home = TestTrips.dest.coord()
        val end = Via.newBuilder().setPlace(PlaceRef.newBuilder().setPos(home).setName("Lunch")).build()
        val through = journey.toBuilder().addVia(via("st:Beta")).addVia(via("st:Gamma", 600)).addVia(end).build()
        fun asked(at: FollowState, t: Long) = routing.replan(at.copy(journey = through), null, t)!!.viaList
        val before = state.copy(legIndex = 1, onBoard = true, legProgress = .2f)
        assertEquals(through.viaList, asked(before, now))
        assertEquals("one rode through it", through.viaList.drop(1), asked(before.copy(legProgress = .8f), now))
        val trip = Trip.newBuilder().setTripId("other").setServiceDate("20270115").addCalls(TestTrips.ride().to).build()
        val other = routing.fromVehicle(through, trip, 5, now, 4, through.viaList.drop(1))!!
        assertEquals(through.viaList.drop(1), other.viaList)
        assertEquals(0, routing.replan(state, null, now)!!.viaCount)
    }

    @Test
    fun walkingDetourKeepsPlatformCourseDeadlineAndSettings() {
        val here = TestTrips.walkStart
        val ask = FollowWire.WalkAsk(from = here.place(), id = 1, limitS = 80, step = 0, time = now / 1000)
        val request = routing.walk(ask, TestTrips.access(), 75f)
        assertEquals(options, request.options)
        assertEquals(here.coord(), request.from.pos)
        assertEquals(75f, request.from.heading, 0f)
        assertEquals("Alpha", request.to.quay)
        assertEquals(80f, request.limitS, 0f)
        assertEquals((now / 1000).toInt(), request.time)
        val onward = routing.walk(ask.copy(limitS = null), TestTrips.egress(), null)
        assertFalse(onward.hasLimitS())
        assertFalse(onward.from.hasHeading())
        assertFalse(onward.to.hasQuay())
    }

    @Test
    fun roundTripSettingsChangeInvalidatesEvenEqualOldResponses() {
        assertSame(routing, routing.updated(options.toBuilder().build()))
        val next = routing.updated(options.toBuilder().setWalkSpeed(1.5f).build())
        assertNotSame(routing, next)
        assertNotSame(routing, next.updated(options))
        assertEquals(1.5f, next.replan(state, null, now)!!.options.walkSpeed, 0f)
    }
}
