package app.omniroute.santiago.map

import app.omniroute.santiago.kante.HOP_PRECISION
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Onward
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Quay
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.roundToInt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class FleetLayoutTest {
    @get:Rule val rules = SharedRules.use()

    private val originLat = 46.9488
    private val originLon = 7.4391
    private val ky = METRES_PER_DEG
    private val kx = METRES_PER_DEG * cos(Math.toRadians(originLat))

    private fun atMetres(eastM: Double, northM: Double): Coord = coord(originLat + northM / ky, originLon + eastM / kx)

    private fun encodeHopPath(vararg points: Coord): String {
        val sb = StringBuilder()
        var prevLat = 0
        var prevLon = 0
        fun writeVarint(delta: Int) {
            var v = (delta shl 1) xor (delta shr 31)
            while (v >= 0x20) {
                sb.append(((0x20 or (v and 0x1f)) + 63).toChar())
                v = v ushr 5
            }
            sb.append((v + 63).toChar())
        }
        for (p in points) {
            val lat5 = (p.lat * 100_000.0).roundToInt()
            val lon5 = (p.lon * 100_000.0).roundToInt()
            writeVarint(lat5 - prevLat)
            writeVarint(lon5 - prevLon)
            prevLat = lat5
            prevLon = lon5
        }
        return sb.toString()
    }

    private fun hopWay(vararg points: Coord): HopWay = HopWay.newBuilder().setPath(encodeHopPath(*points)).build()

    private val tram9Line: Line =
        Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL").build()

    private val railLine: Line =
        Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("S").setName("S1").setOperator("BLS").build()

    private fun sampleJoints(layout: FleetLayout, key: FleetSlotKey, backM: Double = 0.0): DoubleArray {
        val state = checkNotNull(layout.shownState(key))
        val out = DoubleArray(state.rec.owner.len)
        state.rec.owner.sampleBody(state.rec, state.f, state.prevTrack, backM, out, 0)
        return out
    }

    @Test
    fun carriesPositionAcrossSnapshotSwapsAndGlidesForwardWithoutJumping() {
        val a = atMetres(0.0, 0.0)
        val b = atMetres(1000.0, 0.0)
        assertEquals(2, decodePath(encodeHopPath(a, b), HOP_PRECISION).size)

        val key = FleetSlotKey.Stable(VehicleKey("tram-1", "2026-12-17"))
        val layout = FleetLayout()

        // Answer 1 at t = 30s: 30% along a 1000 m / 100 s hop (10 m/s nominal pace).
        val v1 =
            Vehicle.newBuilder()
                .setTripId("tram-1")
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .setFrom(a)
                .setTo(b)
                .setDep(0)
                .setArr(100)
                .setNextSeq(2)
                .setFrac(0.30f)
                .setWay(hopWay(a, b))
                .build()
        val m1 = VehicleMotion(v1, engineTime = 30)
        val initial = layout.stepVehicle(key, m1, tNow = 30.0, nowMs = 0L)
        assertEquals(0.30, initial.f, 1e-4)

        // Answer 2 arrives 80 ms later claiming the vehicle is already at 50% (200 m ahead).
        val v2 = v1.toBuilder().setFrac(0.50f).build()
        val m2 = VehicleMotion(v2, engineTime = 30)
        val afterSwap = layout.stepVehicle(key, m2, tNow = 30.08, nowMs = 80L)
        // Must not snap to 0.50 on swap; must advance by less than 2 m on an 80 ms frame.
        assertTrue("swap must not jump to 0.50 (got ${afterSwap.f})", afterSwap.f < 0.305)
        assertTrue("gliding vehicle stays marked moving", afterSwap.moving)

        var lastF = afterSwap.f
        var maxSpeedMps = 0.0
        var nowMs = 160L
        while (nowMs <= 35_000L) {
            val tNow = 30.0 + nowMs / 1000.0
            val state = layout.stepVehicle(key, m2, tNow = tNow, nowMs = nowMs)
            assertTrue("shown share must never move backwards ($lastF -> ${state.f})", state.f >= lastF - 1e-9)
            val stepSpeed = ((state.f - lastF) * 1000.0) / 0.08
            if (stepSpeed > maxSpeedMps) maxSpeedMps = stepSpeed
            lastF = state.f
            nowMs += 80L
        }
        // Nominal speed is 10 m/s; catch-up is capped at 2x pace (~20 m/s) and converges to target (0.50 + 35/100 =
        // 0.85).
        assertTrue("catch-up speed capped at 2x nominal pace (got $maxSpeedMps m/s)", maxSpeedMps <= 20.5)
        assertEquals(0.85, lastF, 0.01)

        // Gaps exceeding JUMP_S (60 s of travel) jump immediately rather than lagging behind by a minute.
        val vFar = v1.toBuilder().setFrac(0.95f).build()
        val keyJump = FleetSlotKey.Stable(VehicleKey("tram-jump", "2026-12-17"))
        layout.stepVehicle(
            keyJump,
            VehicleMotion(v1.toBuilder().setTripId("tram-jump").setFrac(0.10f).build(), 30),
            30.0,
            0L,
        )
        val jumped =
            layout.stepVehicle(keyJump, VehicleMotion(vFar.toBuilder().setTripId("tram-jump").build(), 30), 30.08, 80L)
        assertEquals(0.9508, jumped.f, 0.005)
    }

    @Test
    fun neverReversesWhenAnswerReportsDelayOnSameOrEarlierHop() {
        val a = atMetres(0.0, 0.0)
        val b = atMetres(500.0, 0.0)
        val c = atMetres(1000.0, 0.0)
        val layout = FleetLayout()
        val key = FleetSlotKey.Stable(VehicleKey("s1", "2026-12-17"))

        // Shown 20% along B -> C (nextSeq = 3).
        val bc =
            Vehicle.newBuilder()
                .setTripId("s1")
                .setServiceDate("2026-12-17")
                .setLine(railLine)
                .setFrom(b)
                .setTo(c)
                .setDep(90)
                .setArr(150)
                .setNextSeq(3)
                .setFrac(0.20f)
                .setWay(hopWay(b, c))
                .build()
        val startState = layout.stepVehicle(key, VehicleMotion(bc, 102), tNow = 102.0, nowMs = 0L)
        val startLon = startState.lon

        // Newer answer reports a delay placing the train back on A -> B (nextSeq = 2).
        val delayedAb =
            Vehicle.newBuilder()
                .setTripId("s1")
                .setServiceDate("2026-12-17")
                .setLine(railLine)
                .setFrom(a)
                .setTo(b)
                .setDep(70)
                .setArr(130)
                .setNextSeq(2)
                .setFrac(0.50f)
                .setWay(hopWay(a, b))
                .build()
        val delayedMotion = VehicleMotion(delayedAb, 103)

        var prevLon = startLon
        var finalSpeed = startState.v
        for (ms in 50L..10_000L step 50L) {
            val s = layout.stepVehicle(key, delayedMotion, tNow = 103.0 + ms / 1000.0, nowMs = ms)
            assertTrue("vehicle must never reverse toward A -> B", s.lon >= prevLon - 1e-10)
            prevLon = s.lon
            finalSpeed = s.v
        }
        assertEquals("vehicle brakes gently to a stand and waits", 0.0, finalSpeed, 1e-6)
        assertFalse(checkNotNull(layout.shownState(key)).moving)
    }

    @Test
    fun drivesIntoCornerStopBeforeTurningAndPreservesPreviousTrackForTailJoints() {
        val a = atMetres(-500.0, 0.0)
        val b = atMetres(0.0, 0.0)
        val c = atMetres(0.0, 500.0)
        val layout = FleetLayout()
        val key = FleetSlotKey.Stable(VehicleKey("corner", "2026-12-17"))

        // Shown at 94% of A -> B (heading east into B).
        val ab =
            Vehicle.newBuilder()
                .setTripId("corner")
                .setServiceDate("2026-12-17")
                .setLine(railLine)
                .setFrom(a)
                .setTo(b)
                .setDep(0)
                .setArr(50)
                .setNextSeq(2)
                .setFrac(0.94f)
                .setWay(hopWay(a, b))
                .build()
        val initialCorner = layout.stepVehicle(key, VehicleMotion(ab, 47), tNow = 47.0, nowMs = 0L)
        var prevCoord = coord(initialCorner.lat, initialCorner.lon)

        // Newer answer already places the 100 m train 6% into B -> C (heading north, without `behind` populated).
        val bc =
            Vehicle.newBuilder()
                .setTripId("corner")
                .setServiceDate("2026-12-17")
                .setLine(railLine)
                .setFrom(b)
                .setTo(c)
                .setDep(50)
                .setArr(100)
                .setNextSeq(3)
                .setFrac(0.06f)
                .setWay(hopWay(b, c))
                .build()
        val mBc = VehicleMotion(bc, 53)

        var maxFrameStepM = 0.0
        var sawStraddlingCorner = false
        // Braking the last 30 m into B at SHOWN_BRAKE takes ~6.6 s and setting off at SHOWN_ACCEL from a stand
        // reaches 1-4 % (5-20 m) of B -> C ~2.2-4.5 s later, so watch 12 s (apps/web/src/live.ts showVehicle).
        for (ms in 50L..12_000L step 50L) {
            val s = layout.stepVehicle(key, mBc, tNow = 53.0 + ms / 1000.0, nowMs = ms)
            val nowCoord = coord(s.lat, s.lon)
            maxFrameStepM = maxOf(maxFrameStepM, metres(prevCoord, nowCoord))
            prevCoord = nowCoord

            if (s.rec.to == c && s.f in 0.01..0.04) {
                val joints = sampleJoints(layout, key)
                val frontLat = joints[2]
                val frontLon = joints[3]
                val tailLat = joints[joints.size - 2]
                val tailLon = joints[joints.size - 1]
                // Front nose is north of B along B -> C; rear tail is still west of B along kept A -> B.
                if (
                    frontLat > b.lat + 1e-5 &&
                        abs(frontLon - b.lon) < 1e-5 &&
                        tailLon < b.lon - 1e-4 &&
                        abs(tailLat - b.lat) < 1e-5
                ) {
                    sawStraddlingCorner = true
                }
            }
        }
        assertTrue(
            "must drive smoothly through B without leaping across corner (max step $maxFrameStepM m)",
            maxFrameStepM < 2.5,
        )
        assertTrue("100 m train straddles corner B with front on B->C and tail on A->B", sawStraddlingCorner)
    }

    @Test
    fun missedAnswerGraceKeepsTwoMissesPreservesOriginalAgeAndInvalidatesOnScopeChange() {
        val v1 =
            Vehicle.newBuilder()
                .setTripId("v1")
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .setPoint(atMetres(0.0, 0.0))
                .setHeading(90f)
                .build()
        val v2 =
            Vehicle.newBuilder()
                .setTripId("v2")
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .setPoint(atMetres(50.0, 0.0))
                .setHeading(90f)
                .build()
        val anon =
            Vehicle.newBuilder() // Blank tripId: no stable identity across answers.
                .setLine(tram9Line)
                .setPoint(atMetres(80.0, 0.0))
                .setHeading(90f)
                .build()

        val continuity = FleetContinuity()

        // Answer 1 at 10_000 ms (t = 100): v1, v2, and anonymous vehicle.
        val a1 =
            continuity.resolve(
                nextScope = FleetScope.Map,
                vehicles = listOf(v1, v2, anon),
                vehicleTime = 100,
                receivedAt = 10_000L,
                newAnswer = true,
                nowMs = 10_000L,
                centerLat = originLat,
                centerLon = originLon,
            )
        assertEquals(3, a1.size)

        // Answer 2 at 25_000 ms (t = 115): only v1 present. v2 stays with missed = 1 and ORIGINAL
        // receivedAt/engineTime; anon drops.
        val a2 =
            continuity.resolve(
                nextScope = FleetScope.Map,
                vehicles = listOf(v1),
                vehicleTime = 115,
                receivedAt = 25_000L,
                newAnswer = true,
                nowMs = 25_000L,
                centerLat = originLat,
                centerLon = originLon,
            )
        assertEquals(listOf("v1", "v2"), a2.map { it.vehicle.tripId })
        val kept1 = a2.first { it.vehicle.tripId == "v2" }
        assertEquals(1, kept1.missed)
        assertEquals(10_000L, kept1.receivedAt)
        assertEquals(100, kept1.engineTime)

        // Non-answer rebind (e.g. camera pan or dark-mode toggle) must NOT advance missed count or refresh age.
        val rebind =
            continuity.resolve(
                nextScope = FleetScope.Map,
                vehicles = listOf(v1),
                vehicleTime = 115,
                receivedAt = 25_000L,
                newAnswer = false,
                nowMs = 26_000L,
                centerLat = originLat,
                centerLon = originLon,
            )
        assertEquals(1, rebind.first { it.vehicle.tripId == "v2" }.missed)
        assertEquals(10_000L, rebind.first { it.vehicle.tripId == "v2" }.receivedAt)

        // Answer 3 at 40_000 ms (t = 130): v2 still missing -> missed = 2, still kept.
        val a3 =
            continuity.resolve(
                nextScope = FleetScope.Map,
                vehicles = listOf(v1),
                vehicleTime = 130,
                receivedAt = 40_000L,
                newAnswer = true,
                nowMs = 40_000L,
                centerLat = originLat,
                centerLon = originLon,
            )
        assertEquals(2, a3.size)
        assertEquals(2, a3.first { it.vehicle.tripId == "v2" }.missed)

        // Answer 4 at 55_000 ms (t = 145): v2 missed > 2 times -> dropped.
        val a4 =
            continuity.resolve(
                nextScope = FleetScope.Map,
                vehicles = listOf(v1),
                vehicleTime = 145,
                receivedAt = 55_000L,
                newAnswer = true,
                nowMs = 55_000L,
                centerLat = originLat,
                centerLon = originLon,
            )
        assertEquals(listOf("v1"), a4.map { it.vehicle.tripId })

        // Original-age expiration: if v2 is missed once, but > VEHICLE_EXPIRE_MS has elapsed since its original
        // receipt, drop it.
        continuity.resolve(
            nextScope = FleetScope.Map,
            vehicles = listOf(v1, v2),
            vehicleTime = 200,
            receivedAt = 100_000L,
            newAnswer = true,
            nowMs = 100_000L,
            centerLat = originLat,
            centerLon = originLon,
        )
        val expiredMiss =
            continuity.resolve(
                nextScope = FleetScope.Map,
                vehicles = listOf(v1),
                vehicleTime = 325,
                receivedAt = 225_000L,
                newAnswer = true,
                nowMs = 225_000L, // 125 s > 120 s since 100_000L
                centerLat = originLat,
                centerLon = originLon,
            )
        assertEquals(listOf("v1"), expiredMiss.map { it.vehicle.tripId })

        // Scope invalidation: switching from Map to Line (or Off) immediately drops vehicles from previous scope.
        continuity.resolve(
            nextScope = FleetScope.Map,
            vehicles = listOf(v1, v2),
            vehicleTime = 400,
            receivedAt = 300_000L,
            newAnswer = true,
            nowMs = 300_000L,
            centerLat = originLat,
            centerLon = originLon,
        )
        val lineOnly =
            continuity.resolve(
                nextScope = FleetScope.Line(tram9Line.explorerKey),
                vehicles = listOf(v1),
                vehicleTime = 401,
                receivedAt = 301_000L,
                newAnswer = true,
                nowMs = 301_000L,
                centerLat = originLat,
                centerLon = originLon,
            )
        assertEquals(listOf("v1"), lineOnly.map { it.vehicle.tripId })

        val turnedOff =
            continuity.resolve(
                nextScope = FleetScope.Off,
                vehicles = emptyList(),
                vehicleTime = null,
                receivedAt = 302_000L,
                newAnswer = true,
                nowMs = 302_000L,
                centerLat = originLat,
                centerLon = originLon,
            )
        assertTrue(turnedOff.isEmpty())
    }

    @Test
    fun graceVehiclesCompeteForTheSameSlotsWhenAnEntireFeedChanges() {
        fun vehicle(id: String, metres: Double) =
            Vehicle.newBuilder()
                .setTripId(id)
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .setPoint(atMetres(metres, 0.0))
                .setHeading(90f)
                .build()
        val continuity = FleetContinuity()
        fun update(time: Int, vehicles: List<Vehicle>) =
            continuity.resolve(
                nextScope = FleetScope.Map,
                vehicles = vehicles,
                vehicleTime = time,
                receivedAt = time * 1_000L,
                newAnswer = true,
                nowMs = time * 1_000L,
                centerLat = originLat,
                centerLon = originLon,
                maxVehicles = 3,
            )
        val old = listOf(vehicle("stopped", 2.0), vehicle("west", -900.0), vehicle("east", 900.0))
        val fresh = listOf(vehicle("one", 15.0), vehicle("two", 25.0), vehicle("three", 35.0))
        update(100, old)
        for (time in listOf(115, 130)) {
            val drawn = update(time, fresh)
            assertEquals(listOf("stopped", "one", "two"), drawn.map { it.vehicle.tripId })
            assertEquals(100_000L, drawn.first().receivedAt)
            assertEquals((time - 100) / 15, drawn.first().missed)
        }
        assertEquals(listOf("one", "two", "three"), update(145, fresh).map { it.vehicle.tripId })
    }

    @Test
    fun nearestFirstCapIsStableGuaranteesSelectedAndRanksMidHopApproaches() {
        // Server sends 320 distant vehicles (5 km away) BEFORE 40 nearby vehicles (200 m away),
        // plus a selected route.trip vehicle 15 km away and an IC train at frac=0.99 arriving near centre from 60 km
        // away.
        val distant =
            (1..320).map { i ->
                Vehicle.newBuilder()
                    .setTripId("far-$i")
                    .setServiceDate("2026-12-17")
                    .setLine(tram9Line)
                    .setPoint(atMetres(5_000.0 + i, 0.0))
                    .setHeading(90f)
                    .build()
            }
        val nearby =
            (1..40).map { i ->
                Vehicle.newBuilder()
                    .setTripId("near-$i")
                    .setServiceDate("2026-12-17")
                    .setLine(tram9Line)
                    .setPoint(atMetres(100.0 + i * 2.0, 0.0))
                    .setHeading(90f)
                    .build()
            }
        val selectedLive =
            Vehicle.newBuilder()
                .setTripId("selected-trip")
                .setServiceDate("2026-12-17")
                .setLine(railLine)
                .setPoint(atMetres(15_000.0, 0.0))
                .setHeading(90f)
                .build()
        val arrivingIc =
            Vehicle.newBuilder()
                .setTripId("ic-arriving")
                .setServiceDate("2026-12-17")
                .setLine(railLine)
                .setFrom(atMetres(-60_000.0, 0.0))
                .setTo(atMetres(50.0, 0.0))
                .setFrac(0.999f)
                .setDep(100)
                .setArr(200)
                .build()

        val routeTrip =
            Trip.newBuilder()
                .setTripId("selected-trip")
                .setServiceDate("2026-12-17")
                .setLine(railLine)
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(1)
                        .setDep(100)
                        .setQuay(Quay.newBuilder().setPos(atMetres(15_000.0, 0.0))),
                )
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_AT)
                        .setSeq(1)
                        .setPoint(atMetres(15_000.0, 0.0)),
                )
                .build()

        val serverOrder = distant + nearby + listOf(arrivingIc, selectedLive)
        val continuity = FleetContinuity()
        val resolved =
            continuity.resolve(
                nextScope = FleetScope.Map,
                vehicles = serverOrder,
                vehicleTime = 150,
                receivedAt = 5_000L,
                newAnswer = true,
                nowMs = 5_000L,
                centerLat = originLat,
                centerLon = originLon,
                routeTrip = routeTrip,
                maxVehicles = FLEET_MAX_VEHICLES,
            )
        assertEquals(FLEET_MAX_VEHICLES, resolved.size)
        val ids = resolved.map { it.vehicle.tripId }.toSet()
        // Live selected vehicle is guaranteed inside the 300 cap (not dropped to synthetic sourceTrip fallback).
        val chosenSelected = resolved.first { it.vehicle.tripId == "selected-trip" }
        assertTrue(chosenSelected.selected)
        assertTrue(chosenSelected.sourceTrip == null)
        // Mid-hop IC train near its destination and all 40 nearby vehicles beat the 5 km server-first vehicles.
        assertTrue("ic-arriving" in ids)
        assertTrue((1..40).all { "near-$it" in ids })

        // Order independence: reversing server list produces the exact same 300 IDs.
        val reversed =
            selectFleetVehicles(
                    vehicles = serverOrder.asReversed(),
                    centerLat = originLat,
                    centerLon = originLon,
                    maxVehicles = FLEET_MAX_VEHICLES,
                    selectedKey = routeTrip.key,
                )
                .map { it.tripId }
                .toSet()
        assertEquals(ids, reversed)
    }

    @Test
    fun queuesThreeSameDirectionTramsAtOnePlatformWithCoherentJointsAndMovesUpSmoothly() {
        val prevStop = atMetres(-300.0, 0.0)
        val stop = atMetres(0.0, 0.0)
        val nextStop = atMetres(300.0, 0.0)
        val behindWay = hopWay(prevStop, stop)
        val onward = { dep: Int ->
            Onward.newBuilder()
                .setNextSeq(6)
                .setTo(nextStop)
                .setDep(dep)
                .setArr(dep + 60)
                .setWay(hopWay(stop, nextStop))
                .build()
        }

        fun standingTram(id: String, dep: Int) =
            Vehicle.newBuilder()
                .setTripId(id)
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .setFrom(stop)
                .setTo(stop)
                .setDep(dep)
                .setArr(0)
                .setNextSeq(5)
                .setPoint(stop)
                .setBehind(behindWay)
                .setOnward(onward(dep))
                .build()

        val motions =
            listOf(
                VehicleMotion(standingTram("x", 30), engineTime = 0),
                VehicleMotion(standingTram("y", 60), engineTime = 0),
                VehicleMotion(standingTram("z", 90), engineTime = 0),
            )
        val keys = motions.mapIndexed { idx, m -> slotKeyFor(m.vehicle, 1L, idx) }
        val layout = FleetLayout()

        // Frame 1 at t = 0: all three are standing at the same platform; they must start spaced one behind the other.
        layout.beginFrame()
        layout.beginPlacement()
        for (i in motions.indices) {
            val s = layout.stepVehicle(keys[i], motions[i], tNow = 0.0, nowMs = 0L)
            layout.addNearCandidate(i, keys[i], motions[i], s)
        }
        layout.solveSpacing(0L)
        val backs = DoubleArray(3)
        for (s in 0 until layout.solvedCount) {
            backs[layout.solvedPieceIndex(s)] = layout.solvedBackMetres(s)
        }
        val tramLen = motions[0].body.length // Bern tram 9 = 41.45 m
        assertEquals(0.0, backs[0], 0.01)
        assertEquals(tramLen + 2.0, backs[1], 0.2)
        assertEquals(2.0 * (tramLen + 2.0), backs[2], 0.2)

        // Verify every carriage's sampled joints on the queued trams stay coherent and non-overlapping.
        val joints0 = sampleJoints(layout, keys[0], backs[0])
        val joints1 = sampleJoints(layout, keys[1], backs[1])
        val joints2 = sampleJoints(layout, keys[2], backs[2])
        val tail0East = (joints0[joints0.size - 1] - originLon) * kx
        val front1East = (joints1[3] - originLon) * kx
        val tail1East = (joints1[joints1.size - 1] - originLon) * kx
        val front2East = (joints2[3] - originLon) * kx
        assertEquals("2 m room between tram x tail and tram y front", 2.0, tail0East - front1East, 0.25)
        assertEquals("2 m room between tram y tail and tram z front", 2.0, tail1East - front2East, 0.25)

        for (joints in listOf(joints0, joints1, joints2)) {
            val body = motions[0].body
            for (car in 0 until body.cars) {
                val expectedSpan = body.joint(car) - body.joint(car + 1)
                val front = coord(joints[2 + 2 * car], joints[3 + 2 * car])
                val rear = coord(joints[4 + 2 * car], joints[5 + 2 * car])
                assertEquals(expectedSpan, metres(front, rear), 0.25)
            }
        }

        // After tram x departs at t = 30s, tram y smoothly moves up into the platform without ever reversing.
        // Move-up closes the last metres at back / GLIDE_UP_S (src/live-layout.ts place): an easing with a 3 s
        // time constant, under 0.1 m about 21 s after departure. Watch until 55 s, before tram y leaves at 60 s.
        var lastFront1East = front1East
        for (ms in 30_000L..55_000L step 100L) {
            val tNow = ms / 1000.0
            layout.beginFrame()
            layout.beginPlacement()
            for (i in motions.indices) {
                val s = layout.stepVehicle(keys[i], motions[i], tNow = tNow, nowMs = ms)
                layout.addNearCandidate(i, keys[i], motions[i], s)
            }
            layout.solveSpacing(ms)
            for (s in 0 until layout.solvedCount) {
                backs[layout.solvedPieceIndex(s)] = layout.solvedBackMetres(s)
            }
            val j1 = sampleJoints(layout, keys[1], backs[1])
            val nowFront1East = (j1[3] - originLon) * kx
            assertTrue("queued tram y never reverses while moving up", nowFront1East >= lastFront1East - 0.05)
            lastFront1East = nowFront1East
        }
        assertEquals("tram y reaches the platform once tram x has cleared it", 0.0, backs[1], 0.1)
    }

    @Test
    fun oppositeDirectionsParallelPlatformsAndPointOnlyFallbacksDoNotHoldEachOtherBack() {
        val west = atMetres(-300.0, 0.0)
        val stopA = atMetres(0.0, 0.0)
        val east = atMetres(300.0, 0.0)
        // Parallel platform 8 m north (> 1.5 m LANE_SIDE_M) with its own quay coordinate.
        val stopB = atMetres(0.0, 8.0)
        val eastParallel = atMetres(300.0, 8.0)

        val eastbound =
            VehicleMotion(
                Vehicle.newBuilder()
                    .setTripId("east")
                    .setServiceDate("2026-12-17")
                    .setLine(railLine)
                    .setFrom(stopA)
                    .setTo(stopA)
                    .setDep(100)
                    .setPoint(stopA)
                    .setOnward(
                        Onward.newBuilder()
                            .setNextSeq(2)
                            .setTo(east)
                            .setDep(100)
                            .setArr(160)
                            .setWay(hopWay(stopA, east)),
                    )
                    .build(),
                engineTime = 50,
            )
        // Opposite direction sharing the exact same station centroid `stopA`.
        val westbound =
            VehicleMotion(
                Vehicle.newBuilder()
                    .setTripId("west")
                    .setServiceDate("2026-12-17")
                    .setLine(railLine)
                    .setFrom(stopA)
                    .setTo(stopA)
                    .setDep(110)
                    .setPoint(stopA)
                    .setOnward(
                        Onward.newBuilder()
                            .setNextSeq(2)
                            .setTo(west)
                            .setDep(110)
                            .setArr(170)
                            .setWay(hopWay(stopA, west)),
                    )
                    .build(),
                engineTime = 50,
            )
        // Parallel track 8 m north in the same direction.
        val parallelEast =
            VehicleMotion(
                Vehicle.newBuilder()
                    .setTripId("parallel")
                    .setServiceDate("2026-12-17")
                    .setLine(railLine)
                    .setFrom(stopB)
                    .setTo(stopB)
                    .setDep(120)
                    .setPoint(stopB)
                    .setOnward(
                        Onward.newBuilder()
                            .setNextSeq(2)
                            .setTo(eastParallel)
                            .setDep(120)
                            .setArr(180)
                            .setWay(hopWay(stopB, eastParallel)),
                    )
                    .build(),
                engineTime = 50,
            )
        // Point-only vehicle without track geometry at stopA.
        val pointOnly =
            VehicleMotion(
                Vehicle.newBuilder()
                    .setTripId("point-only")
                    .setServiceDate("2026-12-17")
                    .setLine(railLine)
                    .setPoint(stopA)
                    .setHeading(90f)
                    .build(),
                engineTime = 50,
            )

        val motions = listOf(eastbound, westbound, parallelEast, pointOnly)
        val layout = FleetLayout()
        layout.beginFrame()
        layout.beginPlacement()
        for (i in motions.indices) {
            val k = slotKeyFor(motions[i].vehicle, 1L, i)
            val s = layout.stepVehicle(k, motions[i], tNow = 50.0, nowMs = 0L)
            layout.addNearCandidate(i, k, motions[i], s)
        }
        layout.solveSpacing(0L)
        for (s in 0 until layout.solvedCount) {
            assertEquals(
                "index ${layout.solvedPieceIndex(s)} should not be held back",
                0.0,
                layout.solvedBackMetres(s),
                1e-6,
            )
        }
    }

    @Test
    fun reducedMotionSnapsAcrossUpdatesFollowsCurvedRouteAndPreventsQueueShuffling() {
        val a = atMetres(0.0, 0.0)
        val bend = atMetres(500.0, 120.0)
        val b = atMetres(1000.0, 0.0)
        val curved = hopWay(a, bend, b)
        val key = FleetSlotKey.Stable(VehicleKey("rm-tram", "2026-12-17"))
        val layout = FleetLayout()

        // Answer 1 at t = 20s: frac = 0.20.
        val v1 =
            Vehicle.newBuilder()
                .setTripId("rm-tram")
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .setFrom(a)
                .setTo(b)
                .setDep(0)
                .setArr(100)
                .setNextSeq(2)
                .setFrac(0.20f)
                .setWay(curved)
                .build()
        val m1 = VehicleMotion(v1, engineTime = 20, receivedAt = 1_000L)
        val s1 = layout.stepVehicle(key, m1, tNow = 20.0, nowMs = 1_000L, reducedMotion = true)
        assertEquals(0.20, s1.f, 1e-4)
        assertFalse("reduced motion never flags continuous frame-rate glide", s1.moving)

        // Sub-second pan frames with the same motion do not step; 1 s low-rate tick does step along the curved track.
        assertFalse(
            layout.shouldStepThisFrame(
                0,
                key,
                wasNear = true,
                selected = true,
                m1,
                nowMs = 1_016L,
                reducedMotion = true,
            ),
        )
        assertFalse(
            layout.shouldStepThisFrame(
                0,
                key,
                wasNear = true,
                selected = true,
                m1,
                nowMs = 1_999L,
                reducedMotion = true,
            ),
        )
        assertTrue(
            layout.shouldStepThisFrame(
                0,
                key,
                wasNear = false,
                selected = false,
                m1,
                nowMs = 2_000L,
                reducedMotion = true,
            ),
        )
        val sMid = layout.stepVehicle(key, m1, tNow = 50.0, nowMs = 31_000L, reducedMotion = true)
        assertEquals("follows curved route midpoint north of straight chord", bend.lat, sMid.lat, 1e-4)

        // Answer 2 arrives 80 ms later jumping ahead to frac = 0.70, then Answer 3 reports an honest delay at 0.55.
        val m2 = VehicleMotion(v1.toBuilder().setFrac(0.70f).build(), engineTime = 50, receivedAt = 31_080L)
        assertTrue(
            layout.shouldStepThisFrame(
                0,
                key,
                wasNear = true,
                selected = false,
                m2,
                nowMs = 31_080L,
                reducedMotion = true,
            ),
        )
        val s2 = layout.stepVehicle(key, m2, tNow = 50.0, nowMs = 31_080L, reducedMotion = true)
        assertEquals("snaps directly to 0.70 without 3-second glide", 0.70, s2.f, 1e-4)
        assertFalse(s2.moving)

        val m3 = VehicleMotion(v1.toBuilder().setFrac(0.55f).build(), engineTime = 51, receivedAt = 32_000L)
        val s3 = layout.stepVehicle(key, m3, tNow = 51.0, nowMs = 32_000L, reducedMotion = true)
        assertEquals("shows honest delayed update directly", 0.55, s3.f, 1e-4)

        // Platform queue under reduced motion: non-overlapping static spacing with zero dt-based shuffling across pan
        // frames.
        val prevStop = atMetres(-300.0, 0.0)
        val stop = atMetres(0.0, 0.0)
        val nextStop = atMetres(300.0, 0.0)
        val behindWay = hopWay(prevStop, stop)
        fun standingTram(id: String, dep: Int) =
            VehicleMotion(
                Vehicle.newBuilder()
                    .setTripId(id)
                    .setServiceDate("2026-12-17")
                    .setLine(tram9Line)
                    .setFrom(stop)
                    .setTo(stop)
                    .setDep(dep)
                    .setArr(0)
                    .setNextSeq(5)
                    .setPoint(stop)
                    .setBehind(behindWay)
                    .setOnward(
                        Onward.newBuilder()
                            .setNextSeq(6)
                            .setTo(nextStop)
                            .setDep(dep)
                            .setArr(dep + 60)
                            .setWay(hopWay(stop, nextStop))
                            .build(),
                    )
                    .build(),
                engineTime = 0,
                receivedAt = 1_000L,
            )
        val qLayout = FleetLayout()
        val trams = listOf(standingTram("qx", 30), standingTram("qy", 60), standingTram("qz", 90))
        val qKeys = trams.mapIndexed { idx, m -> slotKeyFor(m.vehicle, 1L, idx) }
        val tramLen = trams[0].body.length

        // Even after lead tram qx departs (t = 32 s), 60 fps pan frames within [32_000..32_984 ms] never animate queue
        // shuffling.
        var baselineBackY = Double.NaN
        var baselineBackZ = Double.NaN
        for (ms in 32_000L..32_960L step 16L) {
            qLayout.beginFrame()
            qLayout.beginPlacement()
            for (i in trams.indices) {
                val state =
                    if (qLayout.shouldStepThisFrame(i, qKeys[i], true, false, trams[i], ms, reducedMotion = true)) {
                        qLayout.stepVehicle(qKeys[i], trams[i], tNow = ms / 1000.0, nowMs = ms, reducedMotion = true)
                    } else {
                        checkNotNull(qLayout.shownState(qKeys[i]))
                    }
                qLayout.addNearCandidate(i, qKeys[i], trams[i], state)
            }
            qLayout.solveSpacing(ms, reducedMotion = true)
            val backs = DoubleArray(3)
            for (s in 0 until qLayout.solvedCount) {
                assertFalse("reduced-motion queue never reports continuous animation", qLayout.solvedQueueMoving(s))
                backs[qLayout.solvedPieceIndex(s)] = qLayout.solvedBackMetres(s)
            }
            if (baselineBackY.isNaN()) {
                baselineBackY = backs[1]
                baselineBackZ = backs[2]
                assertTrue(baselineBackY > 0.0)
                assertEquals(tramLen + 2.0, baselineBackZ - baselineBackY, 0.25)
            } else {
                assertEquals("queued tram qy stays rock-steady while panning", baselineBackY, backs[1], 1e-9)
                assertEquals("queued tram qz stays rock-steady while panning", baselineBackZ, backs[2], 1e-9)
            }
        }
    }

    @Test
    fun packedKnownSnapshotMatchesTrackedKeysAndShownCoordinatesWithoutProtobufChurn() {
        val a = atMetres(0.0, 0.0)
        val b = atMetres(400.0, 0.0)
        val v =
            Vehicle.newBuilder()
                .setTripId("known-1")
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .setFrom(a)
                .setTo(b)
                .setDep(0)
                .setArr(100)
                .setNextSeq(2)
                .setFrac(0.25f)
                .setWay(hopWay(a, b))
                .build()
        val key = FleetSlotKey.Stable(v.key)
        val layout = FleetLayout()
        layout.stepVehicle(key, VehicleMotion(v, engineTime = 25), tNow = 25.0, nowMs = 1_000L)

        val known = layout.snapshotKnown()
        assertTrue(v.key in known)
        val outPacked = DoubleArray(2)
        val outMap = DoubleArray(2)
        v.toBuilder().setFrac(0.90f).build().approxLatLon(null, outPacked, known)
        v.toBuilder().setFrac(0.90f).build().approxLatLon(layout.snapshotPositions(), outMap)
        assertEquals(outMap[0], outPacked[0], 1e-7)
        assertEquals(outMap[1], outPacked[1], 1e-7)
    }
}
