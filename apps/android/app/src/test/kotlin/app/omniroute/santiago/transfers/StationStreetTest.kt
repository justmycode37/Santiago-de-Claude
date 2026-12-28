package app.omniroute.santiago.transfers

import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.changesSaid
import app.omniroute.santiago.journeys.offer
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.rowAlert
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.journeys.unknownWalk
import app.omniroute.santiago.journeys.walk
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationFixture
import app.omniroute.santiago.stations.StationScript
import java.io.IOException
import kante.v1.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class StationStreetTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val model = Station3D.parseModel(StationScript.parse(StationFixture.SCRIPT))
    private val keys = mapOf("0000001" to model.key)
    private val options = PlanOptions.newBuilder().setTransferMarginS(30).build()

    private fun point(node: Int): Coord {
        val (lat, lon) = model.toLatLng(model.graph.nodes[node].xy)
        return coord(lat, lon)
    }

    private val museum = coord(46.9475, 7.4391)
    private val museumDoor = WalkDoor.newBuilder().setAddr("Main Street 3").setPos(museum).build()
    private val platform =
        Quay.newBuilder()
            .setLabel("1")
            .setId("track1")
            .setStationId("0000001")
            .setStationName("Test station")
            .setPos(point(10))
            .build()
    private val far =
        Quay.newBuilder()
            .setLabel("B")
            .setId("bus-b")
            .setStationId("9000001")
            .setStationName("Other station")
            .setPos(museum)
            .build()
    private val moved = far.toBuilder().setId("bus-d").setLabel("D").setPos(point(13)).build()

    private fun Quay.end() = WalkPoint.newBuilder().setQuay(this).setPos(pos).build()

    private val place = WalkPoint.newBuilder().setPos(museum).setName("My private place").build()

    private fun inbound(at: Quay, time: Int = 300) = ride("one", 0, time) { setTo(to.toBuilder().setQuay(at)) }

    private fun outbound(at: Quay, time: Int = 600) = ride("two", time, 1300) { setFrom(from.toBuilder().setQuay(at)) }

    private fun access() =
        trip(
            "access",
            walk(80, 160, WalkKind.WALK_KIND_ACCESS) { setFrom(place).setTo(platform.end()).setStartDoor(museumDoor) },
            outbound(platform, 300),
        )

    private fun exit() =
        trip(
            "exit",
            inbound(platform),
            walk(300, 160, WalkKind.WALK_KIND_EGRESS) {
                setFrom(platform.end()).setTo(place).setDoor(museumDoor)
            },
        )

    private fun change() =
        trip(
            "change",
            inbound(platform),
            walk(300, 140) {
                setFrom(platform.end()).setTo(far.end()).setOfficialMinS(180)
            },
            outbound(far),
        )

    private fun answer(query: WalkRequest): Walk {
        fun end(p: PlaceRef): WalkPoint =
            when (p.quay) {
                platform.id -> platform.end()
                far.id -> far.end()
                moved.id -> moved.end()
                else -> WalkPoint.newBuilder().setPos(p.pos).build()
            }
        val a = end(query.from)
        val b = end(query.to)
        val points = listOf(a.pos, coord(46.948, 7.4391), b.pos)
        return Walk.newBuilder()
            .setKind(WalkKind.WALK_KIND_DIRECT)
            .setFrom(a)
            .setTo(b)
            .setGeometry(encodePath(points))
            .setDistanceM(100)
            .setDurationS(85)
            .setStepFree(true)
            .setNetwork(Range.newBuilder().setFrom(0).setTo(2))
            .addAllLevels(points.map { Floor.newBuilder().setLevel(0f).build() })
            .addCovered(Covered.newBuilder().setFrom(0).setTo(1).setKind(CoverKind.COVER_KIND_PASSAGE))
            .addSteps(
                WalkStep.newBuilder()
                    .setFrom(0)
                    .setTo(2)
                    .setDistM(100)
                    .setDurS(85)
                    .setKind(WalkStepKind.WALK_STEP_KIND_DEPART)
                    .setName("Main Street")
                    .setText("Start on Main Street"),
            )
            .addSteps(
                WalkStep.newBuilder().setFrom(2).setTo(2).setKind(WalkStepKind.WALK_STEP_KIND_ARRIVE).setText("Arrive"),
            )
            .apply {
                if (!query.from.exact && !query.from.hasQuay()) setStartDoor(museumDoor)
                if (!query.to.exact && !query.to.hasQuay()) setDoor(museumDoor)
            }
            .build()
    }

    @Test
    fun requestedEntryDoesNotLeakNamesOrDuplicateAlternativeCalls() = runBlocking {
        val queries = mutableListOf<WalkRequest>()
        val router =
            StationTransfers(
                keys,
                StreetRequests(false) {
                    queries.add(it)
                    answer(it)
                },
            ) {
                model
            }
        val initial = access()
        val result = router.refine(offer(initial, initial.toBuilder().setId("other").build()), options)
        assertEquals(1, queries.size)
        val q = queries.first()
        assertEquals(museum, q.from.pos)
        assertFalse(q.from.hasName() || q.from.exact)
        assertEquals(point(0), q.to.pos)
        assertTrue(q.to.exact)
        assertEquals(options, q.options)
        assertEquals(T + 80, q.time)
        val w = result.getJourneys(0).getLegs(0).walk
        assertEquals(85 + 59, w.durationS)
        assertEquals(T + 240 - w.durationS, w.dep)
        assertEquals(60, w.slackS)
        assertEquals(museumDoor, w.startDoor)
        assertFalse(w.hasDoor())
        assertEquals(100 + 61, w.distanceM)
        assertEquals(w, result.getJourneys(1).getLegs(0).walk)
        val line = decodePath(w.geometry)
        assertEquals(museum, line.first())
        assertEquals(point(0), line[2])
        assertEquals(point(10), line.last())
        assertEquals(1, w.stepsList.count { it.kind == WalkStepKind.WALK_STEP_KIND_ARRIVE })
        assertEquals(1, w.getCovered(0).to)
        assertSame(result, router.refine(result, options))
        assertEquals(1, queries.size)
    }

    @Test
    fun exitUsesTimeAtTheEntranceAndKeepsTheLastDoor() = runBlocking {
        val requests = mutableListOf<WalkRequest>()
        val router =
            StationTransfers(
                keys,
                StreetRequests(false) {
                    requests.add(it)
                    answer(it)
                },
            ) {
                model
            }
        val result = router.refine(exit(), options)
        val w = result.getLegs(1).walk
        val q = requests.single()
        assertTrue(q.from.exact)
        assertEquals(point(0), q.from.pos)
        assertEquals(museum, q.to.pos)
        assertEquals(T + 300 + w.durationS - 85, q.time)
        assertEquals(museumDoor, w.door)
        assertFalse(w.hasStartDoor())
        assertEquals(T + 300 + w.durationS, result.arr)
        val points = decodePath(w.geometry)
        assertEquals(points.lastIndex - 2, w.getCovered(0).from)
        assertEquals(points.lastIndex, w.stepsList.last().to)
        assertEquals(points.size, w.levelsCount)
        assertSame(result, router.refine(result, options))
        assertEquals(1, requests.size)
    }

    @Test
    fun mixedTransferUsesOtherPlatformsExactIdAndRemainingTime() = runBlocking {
        val requests = mutableListOf<WalkRequest>()
        val router =
            StationTransfers(
                keys,
                StreetRequests(false) {
                    requests.add(it)
                    answer(it)
                },
            ) {
                model
            }
        val result = router.refine(change(), options)
        val w = result.getLegs(1).walk
        val q = requests.single()
        assertEquals(far.id, q.to.quay)
        assertEquals(point(0), q.from.pos)
        assertTrue(q.from.exact)
        assertEquals(300 - (w.durationS - 85) - 30, q.limitS.toInt())
        assertEquals(300 - w.durationS - 30, w.slackS)
        assertEquals(180, w.officialMinS)
        assertEquals(far, w.to.quay)
        assertSame(result, router.refine(result, options))
        assertEquals(1, requests.size)
    }

    @Test
    fun liveUpdatesAskOnlyAfterAPlatformMovesAndConfirmItsIdentity() = runBlocking {
        val requests = mutableListOf<WalkRequest>()
        val router =
            StationTransfers(
                emptyMap(),
                StreetRequests(true) {
                    requests.add(it)
                    answer(it)
                },
            ) {
                null
            }
        val old = change()
        assertSame(old, router.refine(old, options))
        assertTrue(requests.isEmpty())
        val shift = change().toBuilder().setLegs(2, outbound(moved)).build()
        val result = router.refine(shift, options)
        val req = requests.single()
        assertEquals(platform.id, req.from.quay)
        assertEquals(moved.id, req.to.quay)
        assertEquals(270f, req.limitS, .1f)
        val w = result.getLegs(1).walk
        assertEquals(moved, w.to.quay)
        assertEquals(85, w.durationS)
        assertEquals(185, w.slackS)
        assertFalse(w.hasOfficialMinS())
        assertSame(result, router.refine(result, options))
        assertEquals(1, requests.size)
        val stale =
            StationTransfers(
                    emptyMap(),
                    StreetRequests(true) {
                        answer(it).toBuilder().setTo(far.end()).build()
                    },
                ) {
                    null
                }
                .refine(shift, options)
        assertTrue(stale.unknownWalk)
    }

    /**
     * Bern at half past four: two metres on the way to the other platform are closed. Still better than no way at all.
     */
    @Test
    fun aNewWayThatIsPartlyClosedIsShownAsSuch() = runBlocking {
        val shifted = change().toBuilder().setLegs(2, outbound(moved)).build()
        val streets = StreetRequests(true) { answer(it).toBuilder().setClosedM(2).build() }
        val w = StationTransfers(emptyMap(), streets) { null }.refine(shifted, options).getLegs(1).walk
        assertFalse(w.directionsUnavailable)
        assertEquals(2, w.closedM)
        assertEquals(moved, w.to.quay)
    }

    @Test
    fun liveReplacementKeepsTheRequestedBufferEvenWhenAlreadyTooLate() = runBlocking {
        val old = change().toBuilder().setLegs(2, outbound(moved, 310)).build().changesSaid(stand = false)
        var called = false
        val streets =
            StreetRequests(true) {
                called = true
                assertTrue(it.hasLimitS())
                assertEquals(0f, it.limitS, 0f)
                answer(it)
            }
        val result = StationTransfers(emptyMap(), streets) { null }.refine(old, options)
        assertTrue(called)
        assertEquals(-105, result.getLegs(1).walk.slackS)
        assertEquals(AlertKind.ALERT_KIND_MISSED_CONNECTION, result.alertsList.single().kind)
    }

    @Test
    fun noRequestOnLiveRefreshWithoutAPlatformChange() = runBlocking {
        val router =
            StationTransfers(keys, StreetRequests(true) { throw AssertionError("unexpected network call") }) { model }
        val old = access()
        assertSame(old, router.refine(old, options))
    }

    @Test
    fun quietlyMissingWalkQuayDoesNotOverrideAnExplicitPlatformChange() = runBlocking {
        val current = moved.toBuilder().clearPos().build()
        val stop = outbound(current, 300)
        val altered =
            stop
                .toBuilder()
                .setRide(
                    stop.ride.toBuilder().setFrom(stop.ride.from.toBuilder().setPlannedLabel("1")),
                )
                .build()
        val old =
            trip(
                "old",
                walk(80, 160, WalkKind.WALK_KIND_ACCESS) {
                    setFrom(place).setTo(WalkPoint.newBuilder().setName("Old").setPos(point(10)))
                    setGeometry(encodePath(listOf(museum, point(10))))
                    addSteps(WalkStep.newBuilder().setText("Go to platform 1"))
                },
                altered,
            )
        val router = StationTransfers(emptyMap()) { null }
        val replaced = router.refine(old, options)
        val w = replaced.getLegs(0).walk
        assertTrue(w.directionsUnavailable)
        assertEquals(current, w.to.quay)
        assertFalse(w.to.hasPos())
        assertEquals(place, w.from)
        assertEquals(PLATFORM_CHANGED, replaced.rowAlert(1)?.text)
        assertSame(replaced, router.refine(replaced, options))
    }

    @Test
    fun gpsRerouteKeepsCurrentPositionButCannotDirectToTheOldTarget() = runBlocking {
        val current = WalkPoint.newBuilder().setPos(point(0)).build()
        val old =
            trip(
                "ongoing",
                inbound(platform),
                walk(326, 125) {
                    setFrom(current).setTo(far.end()).setGeometry(encodePath(listOf(point(0), museum)))
                    addSteps(WalkStep.newBuilder().setText("Walk to bay B"))
                },
                outbound(far),
            )
        val router =
            StationTransfers(keys, StreetRequests(true) { throw AssertionError("should not reroute GPS") }) { model }
        assertSame(old, router.refine(old, options))
        val result = router.refine(old.toBuilder().setLegs(2, outbound(moved)).build(), options)
        val w = result.getLegs(1).walk
        assertTrue(w.directionsUnavailable)
        assertEquals(moved, w.to.quay)
        assertEquals(current, w.from)
        assertEquals(T + 326, w.dep)
    }

    @Test
    fun liveFallbackCannotSilentlyViolateMobilityRestrictions() = runBlocking {
        val shifted = change().toBuilder().setLegs(2, outbound(moved)).build()
        val wheelchair = options.toBuilder().setWheelchair(true).build()
        for (modify in
            listOf<Walk.Builder.() -> Unit>(
                { setStepFree(false) },
                { setStairsUp(4) },
                { setEscalators(1) },
                { setSteps(0, getSteps(0).toBuilder().setKind(WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN)) },
            )) {
            val client = StreetRequests(true) { answer(it).toBuilder().apply(modify).build() }
            val result = StationTransfers(emptyMap(), client) { null }.refine(shifted, wheelchair)
            assertTrue(result.unknownWalk)
        }
    }

    @Test
    fun noResponseOrInvalidResponseKeepsTheWholeOriginalPath() = runBlocking {
        val old = access()
        val changes =
            listOf<Walk.Builder.() -> Unit>(
                { setApproximate(true) },
                { setApproxEnd(1) },
                { setClosedM(5) },
                { clearStartDoor() },
                { setLevels(2, Floor.newBuilder().setLevel(-1f)) },
                { clearLevels() },
                { clearSteps() },
                { setGeometry(encodePath(listOf(museum, museum, point(6)))) },
                { setSteps(0, getSteps(0).toBuilder().setTo(9)) },
            )
        for (change in changes) {
            var requested = false
            val requests =
                StreetRequests(false) {
                    requested = true
                    answer(it).toBuilder().apply(change).build()
                }
            assertSame(old, StationTransfers(keys, requests) { model }.refine(old, options))
            assertTrue(requested)
        }
        val unavailable = StationTransfers(keys, StreetRequests(false) { throw IOException() }) { model }
        assertSame(old, unavailable.refine(old, options))
    }

    @Test
    fun requestLimitTimeoutAndFailureAreBoundedButCallerCancellationPropagates() = runBlocking {
        val input = WalkRequest.getDefaultInstance()
        var calls = 0
        val limited =
            StreetRequests(false, limit = 2) {
                calls++
                throw IOException()
            }
        repeat(3) { assertNull(limited.get(input)) }
        repeat(6) { assertNull(limited.get(input.toBuilder().setTime(it).build())) }
        assertEquals(2, calls)
        val stalled = StreetRequests(true, budgetMs = 10) { awaitCancellation() }
        assertNull(stalled.get(input))
        val cancelled = StreetRequests(true) { throw CancellationException() }
        assertThrows(CancellationException::class.java) { runBlocking { cancelled.get(input) } }
        Unit
    }
}
