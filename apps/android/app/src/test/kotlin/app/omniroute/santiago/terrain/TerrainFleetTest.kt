package app.omniroute.santiago.terrain

import app.omniroute.santiago.bridges.DeckIndex
import app.omniroute.santiago.bridges.DeckProfile
import app.omniroute.santiago.bridges.RealBridge
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.TransportLine
import app.omniroute.santiago.map.TunnelNetwork
import app.omniroute.santiago.map.VehicleGlyph
import app.omniroute.santiago.map.contains
import app.omniroute.santiago.map.id
import app.omniroute.santiago.map.key
import app.omniroute.santiago.map.vehicleWindow
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Vehicle
import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class TerrainFleetTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()
    private val frame = WorldFrame(47.37, 8.54)
    private val ground = 400.0

    private fun vehicle(
        mode: Mode,
        lat: Double = 47.37,
        lon: Double = 8.54,
        category: String = "",
        name: String = "31",
        operator: String = "VBZ",
        tripId: String = "",
        liveState: LiveState = LiveState.LIVE_STATE_UNSPECIFIED,
        extra: Boolean = false,
    ): Vehicle {
        val b =
            Vehicle.newBuilder()
                .setTripId(tripId)
                .setExtra(extra)
                .setLine(Line.newBuilder().setMode(mode).setName(name).setCategory(category).setOperator(operator))
                .setFrom(coord(lat, lon))
                .setTo(coord(lat + 0.003, lon))
                .setDep(100)
                .setArr(160)
                .setFrac(0.5f)
        if (liveState != LiveState.LIVE_STATE_UNSPECIFIED) {
            b.setLive(liveState)
            b.setLiveInfo(LiveInfo.newBuilder().setState(liveState))
        }
        return b.build()
    }

    private fun camera(
        lat: Double = 47.3715,
        lon: Double = 8.54,
        zoom: Double = 17.0,
        pitch: Double = 60.0,
        bearing: Double = 0.0,
    ): TerrainCamera {
        val y = frame.y(lat)
        return TerrainCamera(frame.x(lon), y, frame.z(ground, y), zoom, pitch, bearing)
    }

    private fun matrix(cam: TerrainCamera, widthPx: Int = 1080, heightPx: Int = 2000, density: Float = 2.75f) =
        cam.viewProjection(widthPx, heightPx, density).let { m -> FloatArray(16) { m[it].toFloat() } }

    private fun bodies(vararg v: Vehicle, now: Double = 130.0, tunnels: TunnelNetwork? = null) =
        terrainBodies(v.toList(), now = now, tunnels = tunnels)

    private val flat: (Double, Double, Boolean) -> Double? = { _, _, _ -> ground }

    @Test
    fun streamWindowIsStableOnRotationAndStopsOnZoomOut() {
        val cam = camera()
        val a = requireNotNull(TerrainFleetRules.area(cam, frame))
        assertTrue(a.contains(coord(47.3715, 8.54)))
        assertEquals(a, TerrainFleetRules.area(cam.rotateBy(87.0).panBy(1.0, 1.0), frame))
        assertEquals(null, TerrainFleetRules.area(camera(zoom = 14.99), frame))
        assertEquals(null, TerrainFleetRules.area(camera(pitch = 0.0), frame))
        assertFalse(a == TerrainFleetRules.area(camera(lat = 47.39), frame))
    }

    @Test
    fun roadBridgeLiftsABusButNotTheBoatBeneathItOrACrossingBus() {
        val cam = camera()
        fun street(along: Boolean): DeckIndex {
            val lon = if (along) doubleArrayOf(8.54, 8.54) else doubleArrayOf(8.539, 8.541)
            val lat = if (along) doubleArrayOf(47.37, 47.373) else doubleArrayOf(47.3715, 47.3715)
            val b = RealBridge(1, "road", null, lon, lat, doubleArrayOf(414.0, 414.0), doubleArrayOf(0.0, 334.0))
            return DeckIndex.Builder().apply { add(b, DeckProfile(false, false, false) { 414.0 }) }.build()
        }
        fun lowest(mode: Mode, along: Boolean): Double {
            val mesh = TerrainFleetGeometry()
            mesh.build(bodies(vehicle(mode)), frame, cam, matrix(cam), flat, decks = street(along))
            assertTrue(mesh.triangleVertices > 0)
            return (0 until mesh.triangleVertices)
                .minOf { mesh.triangles[it * TerrainFleetGeometry.STRIDE + 2] }
                .toDouble()
        }
        assertEquals(frame.z(414.0, cam.targetY), lowest(Mode.MODE_BUS, true), 0.06)
        assertEquals(frame.z(ground, cam.targetY), lowest(Mode.MODE_BUS, false), 0.06)
        assertEquals(frame.z(ground, cam.targetY), lowest(Mode.MODE_BOAT, true), 0.06)
    }

    @Test
    fun showsBodiesOnlyInACloseTiltedView() {
        assertTrue(TerrainFleetRules.visible(camera()))
        assertFalse(TerrainFleetRules.visible(camera(pitch = 0.0)))
        assertFalse(TerrainFleetRules.visible(camera(zoom = 14.0)))
        assertTrue(TerrainFleetRules.maxCars(true) < TerrainFleetRules.maxCars(false))
    }

    @Test
    fun readsLineColoursWithoutAndroidGraphics() {
        assertEquals(0x12abef, FleetEntry.parseRgb("#12ABEF"))
        assertEquals(0x112233, FleetEntry.parseRgb("#123"))
        assertEquals(0x12abef, FleetEntry.parseRgb("#ff12abef"))
        assertEquals(0x5a6270, FleetEntry.parseRgb("nonsense"))
    }

    @Test
    fun standsABusOnTheGroundAlongItsHeadingAndKeepsAnimatingWhileItMoves() {
        // (from near by it is as large as it is, from further away it is drawn wider)
        val cam = camera(zoom = 19.0)
        val mesh = TerrainFleetGeometry()
        val bus = bodies(vehicle(Mode.MODE_BUS))
        assertTrue(bus.single().moving)
        mesh.build(bus, frame, cam, matrix(cam), flat)
        assertEquals(1, mesh.vehicles)
        assertEquals(2, mesh.cars)
        assertTrue(mesh.triangleVertices > 0 && mesh.lineVertices > 0)
        var minX = Double.MAX_VALUE
        var maxX = -Double.MAX_VALUE
        var minY = Double.MAX_VALUE
        var maxY = -Double.MAX_VALUE
        var minZ = Double.MAX_VALUE
        var maxZ = -Double.MAX_VALUE
        val s = TerrainFleetGeometry.STRIDE
        for (i in 0 until mesh.triangleVertices) {
            val x = mesh.triangles[i * s].toDouble()
            val y = mesh.triangles[i * s + 1].toDouble()
            val z = mesh.triangles[i * s + 2].toDouble()
            minX = minOf(minX, x)
            maxX = maxOf(maxX, x)
            minY = minOf(minY, y)
            maxY = maxOf(maxY, y)
            minZ = minOf(minZ, z)
            maxZ = maxOf(maxZ, z)
            assertEquals(1f, mesh.triangles[i * s + 6], 0f)
        }
        val stretch = Mercator.stretch(47.3715)
        // Heading north: about 18 m long (10.5 + 7.2 + gap) and 2.55 m wide, standing 3.1 m on the ground.
        assertEquals(18.3, (maxY - minY) / stretch, 0.5)
        assertEquals(2.55, (maxX - minX) / stretch, 0.05)
        assertEquals(frame.z(ground, cam.targetY), minZ, 0.05)
        assertEquals(3.1, (maxZ - minZ) / stretch, 0.05)
        // After arrival it stands still: no more frame-rate redraws.
        assertFalse(bodies(vehicle(Mode.MODE_BUS), now = 200.0).single().moving)
    }

    @Test
    fun drawsNothingOverUnloadedLandOutOfViewOrPastExpiry() {
        val cam = camera()
        val mesh = TerrainFleetGeometry()
        val vehicles = terrainVehicles().told(listOf(vehicle(Mode.MODE_TRAM, tripId = "t")))
        val fresh = vehicles.at(130.0, 0L)
        mesh.build(fresh, frame, cam, matrix(cam), { _, _, _ -> null })
        assertEquals(0, mesh.triangleVertices)
        val away = camera(lat = 47.41)
        mesh.build(fresh, frame, away, matrix(away), flat)
        assertEquals(0, mesh.cars)
        // Dimmed after 45 s, as on the main map.
        mesh.build(vehicles.at(180.0, 50_000L), frame, cam, matrix(cam), flat)
        assertEquals(135f / 255f, mesh.triangles[6], 1e-6f)
        assertTrue(vehicles.at(251.0, 121_000L).isEmpty())
    }

    @Test
    fun borrowsANeighboursHeightForAJointOverMissingLand() {
        val cam = camera()
        val mesh = TerrainFleetGeometry()
        val north = 47.3715
        mesh.build(
            bodies(vehicle(Mode.MODE_BUS)),
            frame,
            cam,
            matrix(cam),
            { _, lat, _ -> if (lat > north) ground else null },
        )
        assertEquals(2, mesh.cars)
        var minZ = Double.MAX_VALUE
        for (i in 0 until mesh.triangleVertices) minZ =
            minOf(minZ, mesh.triangles[i * TerrainFleetGeometry.STRIDE + 2].toDouble())
        assertEquals(frame.z(ground, cam.targetY), minZ, 0.05)
    }

    /** Sizes, slopes and joints are tested in engine/rust/crates/coach. */
    @Test
    fun isNoWiderThanItsLaneFromFarAwayAndNoLongerOnASlope() {
        val mesh = TerrainFleetGeometry()
        val bus = bodies(vehicle(Mode.MODE_BUS))
        val far = camera(zoom = 15.5)
        mesh.build(bus, frame, far, matrix(far), flat)
        assertEquals(3.3, mesh.drawnWidthMetres(0), 0.01)
        fun long(slope: Double): Double {
            val cam = camera(zoom = 19.0)
            mesh.build(bus, frame, cam, matrix(cam), { _, lat, _ -> ground + (lat - 47.3715) * 111_195.0 * slope })
            val y = (0 until mesh.triangleVertices).map { mesh.triangles[it * TerrainFleetGeometry.STRIDE + 1] }
            return (y.max() - y.min()).toDouble()
        }
        assertEquals(long(0.0) / Math.sqrt(1.25), long(0.5), 0.6)
    }

    @Test
    fun staysInsideItsBoundedBuffersAndCarLimit() {
        val cam = camera(zoom = 16.0)
        val buses = Array(30) { vehicle(Mode.MODE_BUS, lon = 8.5395 + it * 0.00004) }
        val small = TerrainFleetGeometry(maxCars = 5)
        small.build(bodies(*buses), frame, cam, matrix(cam), flat)
        assertTrue(small.cars <= 5)
        assertTrue(small.triangleVertices <= 5 * FLEET_CAR_TRIANGLE_VERTICES)
        // A twelve-coach express is drawn whole or not at all.
        val express = bodies(vehicle(Mode.MODE_RAIL, category = "IC", name = "IC1"))
        val mesh = TerrainFleetGeometry()
        mesh.build(express, frame, cam, matrix(cam), flat, carLimit = 6)
        assertEquals(0, mesh.cars)
        mesh.build(express, frame, cam, matrix(cam), flat)
        assertTrue(mesh.cars in 1..12)
        for (i in 0 until mesh.triangleVertices * TerrainFleetGeometry.STRIDE) assertTrue(mesh.triangles[i].isFinite())
    }

    private fun List<FleetBody>.of(tripId: String) = single { it.entry.motion.vehicle.tripId == tripId }

    /** Metres north of its first stop of one's front. */
    private val FleetBody.front
        get() = (ends[0] - 47.37) * 111_195.0

    private val FleetBody.rear
        get() = (ends[ends.size - 2] - 47.37) * 111_195.0

    @Test
    fun aTrainOfTheJourneyRunsAtTheTimesItIsToldTo() {
        fun train(lon: Double, id: String) = vehicle(Mode.MODE_RAIL, lon = lon, category = "IC", tripId = id)
        val (ours, other) = train(8.54, "ours") to train(8.541, "other")
        val vehicles = terrainVehicles().told(listOf(ours, other), journey = setOf(ours.key.id)).at(130.0, 1_000L)
        // Half of the minute has gone; any other one of its kind leaves some twenty seconds later than told.
        assertTrue(vehicles.of("ours").front - vehicles.of("other").front > 50.0)
    }

    @Test
    fun aNewAnswerLetsNobodyLeapAndOneThatItMissesGoesOn() {
        val (tram, other) = vehicle(Mode.MODE_TRAM, tripId = "a") to vehicle(Mode.MODE_BUS, lon = 8.541, tripId = "b")
        val vehicles = terrainVehicles().told(listOf(tram, other))
        val before = vehicles.at(130.0, 1_000L)
        before.of("a").entry.run {
            lastBadgedFrame = 7L
            lastBadgedWasPill = true
        }
        // (the next answer has it twenty seconds late, and says nothing of the bus)
        vehicles.told(listOf(tram.toBuilder().setArr(180).setDep(120).build()), time = 131, received = 2_000L)
        assertTrue("another picture is due", vehicles.changed)
        val after = vehicles.at(131.0, 2_000L)
        assertFalse(vehicles.changed)
        assertTrue("it never goes back", after.of("a").front >= before.of("a").front - 0.01)
        assertEquals("nor leaps", before.of("a").front, after.of("a").front, 15.0)
        assertTrue("the bus drives on", after.of("b").front > before.of("b").front)
        assertEquals("its badge stays", 7L, after.of("a").entry.lastBadgedFrame)
        assertTrue(after.of("a").entry.lastBadgedWasPill)
        assertSame("nothing new is said of it", before.of("b").entry, after.of("b").entry)
    }

    @Test
    fun oneBehindAnotherKeepsItsDistance() {
        val first = vehicle(Mode.MODE_TRAM, tripId = "first").toBuilder().setFrac(0.6f).build()
        val vehicles = terrainVehicles().told(listOf(vehicle(Mode.MODE_TRAM, tripId = "second"), first))
        for (s in 0..60) vehicles.at(130.0 + s, 1_000L + s * 1_000L)
        val (front, behind) = vehicles.bodies.of("first") to vehicles.bodies.of("second")
        assertTrue("${behind.front} is behind ${front.rear}", behind.front < front.rear)
    }

    @Test
    fun aDeviceThatDrawsFewerHasTheNearestOnes() {
        val list = List(5) { vehicle(Mode.MODE_BUS, lon = 8.54 + it * 0.001, tripId = "$it") }
        val few = terrainVehicles(limit = 2).told(list).at(130.0, 1_000L)
        assertEquals(setOf("0", "1"), few.map { it.entry.motion.vehicle.tripId }.toSet())
    }

    @Test
    fun whatFadesOrIsOnlyPartlyOutIsDrawnSo() {
        val cam = camera()
        val whole = bodies(vehicle(Mode.MODE_TRAM, tripId = "t")).single()
        val half = FleetBody(whole.entry, whole.ends, whole.tunnel, 1..2, moving = true, stale = false, strength = 0.4f)
        val mesh = TerrainFleetGeometry()
        mesh.build(listOf(half), frame, cam, matrix(cam), flat)
        assertEquals(2, mesh.cars)
        assertEquals(0.4f, mesh.triangles[6], 1e-6f)
        assertEquals(0.4f, mesh.drawnStrength(0), 1e-6f)
    }

    @Test
    fun cullsSpheresOutsideTheFrustumCheaply() {
        val cam = camera()
        val m = matrix(cam)
        assertTrue(TerrainFleetGeometry.inView(m, cam.targetX, cam.targetY, cam.targetZ, 5.0))
        // Behind the camera (bearing 0 looks north, so far south is behind) and far to one side.
        assertFalse(TerrainFleetGeometry.inView(m, cam.targetX, cam.targetY - 20_000, cam.targetZ, 5.0))
        assertFalse(TerrainFleetGeometry.inView(m, cam.targetX + 5_000, cam.targetY, cam.targetZ, 5.0))
        assertTrue(abs(TerrainFleetGeometry.clipW(m, cam.targetX, cam.targetY, cam.targetZ)) > 0)
    }

    @Test
    fun zoomSwitchesFromModeIconsToLinePillsAndScalesSparseBudgets() {
        assertTrue(TerrainFleetBadgeRules.maxBadges(15.2, false) < TerrainFleetBadgeRules.maxBadges(16.0, false))
        assertTrue(TerrainFleetBadgeRules.maxBadges(16.0, false) < TerrainFleetBadgeRules.maxBadges(16.7, false))
        assertTrue(TerrainFleetBadgeRules.maxBadges(16.7, false) < TerrainFleetBadgeRules.maxBadges(17.2, false))
        assertTrue(TerrainFleetBadgeRules.maxBadges(16.5, true) < TerrainFleetBadgeRules.maxBadges(16.5, false))

        // At zoom 16.5 in 1080×2000 @ 2.75 (392.7 dp wide, unitsPerDp ≈ 0.845), ±0.0009° lon projects
        // to ~77 dp / 196 dp / 315 dp (and ~148 dp / 196 dp / 245 dp at zoom 15.2): all 3 on screen.
        val fleet =
            bodies(
                vehicle(Mode.MODE_RAIL, lon = 8.5391, category = "IC", name = "IC 1", operator = "SBB", tripId = "ic1"),
                vehicle(
                    Mode.MODE_TRAM,
                    lon = 8.5400,
                    category = "T",
                    name = "9",
                    operator = "BERNMOBIL",
                    tripId = "tram9",
                ),
                vehicle(
                    Mode.MODE_BUS,
                    lon = 8.5409,
                    category = "B",
                    name = "12",
                    operator = "BERNMOBIL",
                    tripId = "bus12",
                ),
            )
        val mesh = TerrainFleetGeometry()
        val planner = TerrainFleetBadgePlanner()

        // Wide zoom 15.2: circular mode pictograms (empty label) unless focused.
        val wideCam = camera(zoom = 15.2, pitch = 55.0)
        val wideM = matrix(wideCam)
        mesh.build(fleet, frame, wideCam, wideM, flat)
        val wideCount = planner.plan(mesh, wideCam, wideM, 1080, 2000, 2.75f, lowMemory = false, frameNumber = 1L)
        assertEquals(3, wideCount)
        val glyphs = HashSet<VehicleGlyph>()
        for (i in 0 until wideCount) {
            val slot = planner.placed[i]
            assertFalse("zoom 15.2 should use compact circular mode badges", slot.isPill)
            assertEquals("", requireNotNull(slot.key).label)
            glyphs += requireNotNull(slot.key).glyph
        }
        assertEquals(setOf(VehicleGlyph.RAIL, VehicleGlyph.TRAM, VehicleGlyph.BUS), glyphs)

        // Focused trip at zoom 15.2 promotes immediately to its mode+line pill.
        planner.plan(
            mesh,
            wideCam,
            wideM,
            1080,
            2000,
            2.75f,
            lowMemory = false,
            frameNumber = 2L,
            focusTripId = "bus12",
        )
        assertEquals("bus12", planner.placed[0].entry?.motion?.vehicle?.tripId)
        assertTrue(planner.placed[0].isPill)
        assertEquals("12", planner.placed[0].key?.label)

        // Closer zoom 16.5: foreground/midground trains, trams, and buses show mode+line pills.
        val closeCam = camera(zoom = 16.5, pitch = 55.0)
        val closeM = matrix(closeCam)
        mesh.build(fleet, frame, closeCam, closeM, flat)
        assertEquals(3, mesh.vehicles)
        val closeCount = planner.plan(mesh, closeCam, closeM, 1080, 2000, 2.75f, lowMemory = false, frameNumber = 3L)
        assertEquals(3, closeCount)
        val labels = (0 until closeCount).map { planner.placed[it].key?.label }.toSet()
        assertTrue(labels.contains("IC 1"))
        assertTrue(labels.contains("9"))
        assertTrue(labels.contains("12"))
    }

    @Test
    fun prioritizesModesAndFocusWhilePreventingBadgeCollisionsAndDuplicateLineClutter() {
        val cam = camera(zoom = 16.6, pitch = 55.0)
        val vp = cam.viewProjection(1080, 2000, 2.75f)
        val m = FloatArray(16) { vp[it].toFloat() }
        val proj = Projector(vp, 1080, 2000)
        // All 7 vehicles sit inside the real 1080×2000 @ 2.75 portrait frustum at zoom 16.6 (392.7 dp wide):
        // - Tight center cluster (IC 61, tram 9, bus 12) colliding at screen center (~192..201 dp, 358 dp);
        // - Two same-line tram "9" vehicles ~57 dp apart vertically (clear of box collision, within 96 dp same-line
        // dedup);
        // - Separated bus "101" and boat "2" in the east/foreground (~305 dp).
        val hub =
            bodies(
                vehicle(
                    Mode.MODE_BUS,
                    lat = 47.3700,
                    lon = 8.54000,
                    category = "B",
                    name = "12",
                    operator = "BERNMOBIL",
                    tripId = "bus-center",
                ),
                vehicle(
                    Mode.MODE_TRAM,
                    lat = 47.3700,
                    lon = 8.54003,
                    category = "T",
                    name = "9",
                    operator = "BERNMOBIL",
                    tripId = "tram-center",
                ),
                vehicle(
                    Mode.MODE_RAIL,
                    lat = 47.3700,
                    lon = 8.53997,
                    category = "IC",
                    name = "IC 61",
                    operator = "SBB",
                    tripId = "ic-center",
                ),
                vehicle(
                    Mode.MODE_TRAM,
                    lat = 47.3705,
                    lon = 8.53930,
                    category = "T",
                    name = "9",
                    operator = "BERNMOBIL",
                    tripId = "tram9-a",
                ),
                vehicle(
                    Mode.MODE_TRAM,
                    lat = 47.3711,
                    lon = 8.53930,
                    category = "T",
                    name = "9",
                    operator = "BERNMOBIL",
                    tripId = "tram9-dup",
                ),
                vehicle(
                    Mode.MODE_BUS,
                    lat = 47.3703,
                    lon = 8.54080,
                    category = "B",
                    name = "101",
                    operator = "PostAuto",
                    tripId = "bus-east",
                ),
                vehicle(
                    Mode.MODE_BOAT,
                    lat = 47.3694,
                    lon = 8.54070,
                    category = "BAT",
                    name = "2",
                    operator = "BLS",
                    tripId = "boat-east",
                ),
            )
        val mesh = TerrainFleetGeometry()
        val planner = TerrainFleetBadgePlanner()
        mesh.build(hub, frame, cam, m, flat)
        assertEquals("all 7 hub vehicles must be drawn on screen", 7, mesh.vehicles)
        for (i in 0 until mesh.vehicles) {
            val p = requireNotNull(proj.project(mesh.drawnAnchorX(i), mesh.drawnAnchorY(i), mesh.drawnAnchorZ(i)))
            assertTrue(
                "vehicle $i must project inside the horizontal viewport",
                p[0] in 14.0 * 2.75..(1080.0 - 14.0 * 2.75),
            )
            assertTrue(
                "vehicle $i must project inside the vertical viewport",
                p[1] in 32.0 * 2.75..(2000.0 - 14.0 * 2.75),
            )
        }

        val n = planner.plan(mesh, cam, m, 1080, 2000, 2.75f, lowMemory = false, frameNumber = 10L)
        assertTrue(n >= 4)
        // Express rail wins the tight center cluster.
        assertEquals("ic-center", planner.placed[0].entry?.motion?.vehicle?.tripId)

        // Every accepted badge respects padded visual separation (zero overlaps).
        val padX = TerrainFleetBadgeRules.COLLISION_PAD_X_DP * 2.75f - 0.01f
        val padY = TerrainFleetBadgeRules.COLLISION_PAD_Y_DP * 2.75f - 0.01f
        for (i in 0 until n) for (j in i + 1 until n) {
            val a = planner.placed[i]
            val b = planner.placed[j]
            val separated =
                a.visualRightPx + padX <= b.visualLeftPx ||
                    b.visualRightPx + padX <= a.visualLeftPx ||
                    a.visualBottomPx + padY <= b.visualTopPx ||
                    b.visualBottomPx + padY <= a.visualTopPx
            assertTrue("badges $i (${a.key?.label}) and $j (${b.key?.label}) must not collide", separated)
        }

        // Nearby duplicate tram "9" pills within same-line spacing deduplicate to at most one "9" pill.
        val line9Count = (0 until n).count { planner.placed[it].key?.label == "9" }
        assertEquals("duplicate nearby line 9 pills should deduplicate", 1, line9Count)

        // Focusing the center bus overrides mode hierarchy so the user's selected bus wins slot 0.
        val focusedN =
            planner.plan(
                mesh,
                cam,
                m,
                1080,
                2000,
                2.75f,
                lowMemory = false,
                frameNumber = 11L,
                focusTripId = "bus-center",
            )
        assertTrue(focusedN >= 4)
        assertEquals("bus-center", planner.placed[0].entry?.motion?.vehicle?.tripId)
    }

    @Test
    fun clampsVisibleNearEdgeBadgesAndAppliesPillModeHysteresis() {
        val density = 2.75f
        val cam = camera(zoom = 16.5, pitch = 55.0)
        val m = matrix(cam)
        // near-left sits at ~25 dp (inside 14 dp edgePadX, yet wide IC 61 pill would extend past 4 dp without clamp);
        // offscreen-left sits at ~-67 dp (outside viewport, must be rejected).
        val fleet =
            bodies(
                vehicle(
                    Mode.MODE_RAIL,
                    lon = 8.53870,
                    category = "IC",
                    name = "IC 61",
                    operator = "SBB",
                    tripId = "near-left",
                ),
                vehicle(
                    Mode.MODE_RAIL,
                    lon = 8.53800,
                    category = "IC",
                    name = "IC 8",
                    operator = "SBB",
                    tripId = "offscreen-left",
                ),
            )
        val mesh = TerrainFleetGeometry()
        val planner = TerrainFleetBadgePlanner()
        mesh.build(fleet, frame, cam, m, flat)
        assertEquals(1, planner.plan(mesh, cam, m, 1080, 2000, density, lowMemory = false, frameNumber = 1L))
        val slot = planner.placed[0]
        assertEquals("near-left", slot.entry?.motion?.vehicle?.tripId)
        assertTrue("clamped pill visual left must stay inside 4 dp margin", slot.visualLeftPx >= 4f * density - 0.05f)
        assertTrue(
            "clamped pill must stay anchored over its vehicle",
            slot.anchorScreenX in slot.visualLeftPx..slot.visualRightPx,
        )

        // Pill mode hysteresis prevents flicker across PILL_MIN_ZOOM (15.55) down to PILL_EXIT_ZOOM (15.42).
        val single =
            bodies(
                vehicle(
                    Mode.MODE_TRAM,
                    lon = 8.5400,
                    category = "T",
                    name = "9",
                    operator = "BERNMOBIL",
                    tripId = "t9",
                ),
            )
        val enterCam = camera(zoom = 15.60, pitch = 55.0)
        val enterM = matrix(enterCam)
        mesh.build(single, frame, enterCam, enterM, flat)
        assertEquals(1, planner.plan(mesh, enterCam, enterM, 1080, 2000, density, lowMemory = false, frameNumber = 10L))
        assertTrue(planner.placed[0].isPill)

        val holdCam = camera(zoom = 15.48, pitch = 55.0)
        val holdM = matrix(holdCam)
        mesh.build(single, frame, holdCam, holdM, flat)
        assertEquals(1, planner.plan(mesh, holdCam, holdM, 1080, 2000, density, lowMemory = false, frameNumber = 11L))
        assertTrue("hysteresis should keep pill stable inside [15.42, 15.55)", planner.placed[0].isPill)

        val exitCam = camera(zoom = 15.30, pitch = 55.0)
        val exitM = matrix(exitCam)
        mesh.build(single, frame, exitCam, exitM, flat)
        assertEquals(1, planner.plan(mesh, exitCam, exitM, 1080, 2000, density, lowMemory = false, frameNumber = 12L))
        assertFalse("below PILL_EXIT_ZOOM badge must revert to circular mode icon", planner.placed[0].isPill)
    }

    @Test
    fun fadesAndDeprioritizesTunnelAndStaleVehicles() {
        val cam = camera(zoom = 16.7, pitch = 55.0)
        val m = matrix(cam)
        val box = vehicleWindow(coord(47.3715, 8.54), 1200.0)
        val tunnelNet =
            TunnelNetwork(
                box,
                zoom = 16.0,
                lines =
                    listOf(
                        TransportLine("rail", tunnel = true, points = listOf(coord(47.368, 8.54), coord(47.376, 8.54))),
                        TransportLine(
                            "rail",
                            tunnel = false,
                            points = listOf(coord(47.365, 8.54), coord(47.368, 8.54)),
                        ),
                    ),
            )
        assertTrue(tunnelNet.hasRailTunnels)

        val tunnelTrain =
            vehicle(Mode.MODE_RAIL, lon = 8.54, category = "S", name = "S1", operator = "SBB", tripId = "s1-tunnel")
        val mesh = TerrainFleetGeometry()
        val planner = TerrainFleetBadgePlanner()

        // 1. Rail train on a TunnelNetwork segment dims body alpha to 0.5 and fades badge alpha to ~0.45.
        mesh.build(bodies(tunnelTrain, tunnels = tunnelNet), frame, cam, m, flat)
        assertEquals(1, mesh.vehicles)
        assertTrue(mesh.drawnUnderground(0))
        assertEquals(0.5f, mesh.triangles[6], 1e-5f)
        assertEquals(1, planner.plan(mesh, cam, m, 1080, 2000, 2.75f, lowMemory = false, frameNumber = 1L))
        assertTrue(planner.placed[0].underground)
        assertEquals(0.45f, planner.placed[0].alpha, 0.02f)

        // 2. When a live surface bus shares the street above the tunnel train, the surface bus wins badge priority.
        val surfaceBus =
            vehicle(
                Mode.MODE_BUS,
                lon = 8.54,
                category = "B",
                name = "12",
                operator = "BERNMOBIL",
                tripId = "bus-surface",
            )
        mesh.build(bodies(tunnelTrain, surfaceBus, tunnels = tunnelNet), frame, cam, m, flat)
        planner.plan(mesh, cam, m, 1080, 2000, 2.75f, lowMemory = false, frameNumber = 2L)
        assertEquals("bus-surface", planner.placed[0].entry?.motion?.vehicle?.tripId)
        assertEquals(1f, planner.placed[0].alpha, 0.01f)

        // 3. Stale LiveInfo state dims both 3D body (135/255) and badge (~0.65) even when recently received.
        val staleTram =
            vehicle(
                Mode.MODE_TRAM,
                lon = 8.54,
                category = "T",
                name = "8",
                operator = "BERNMOBIL",
                tripId = "stale-tram",
                liveState = LiveState.LIVE_STATE_STALE,
            )
        mesh.build(bodies(staleTram), frame, cam, m, flat)
        assertTrue(mesh.drawnStale(0))
        assertEquals(135f / 255f, mesh.triangles[6], 1e-6f)
        assertEquals(1, planner.plan(mesh, cam, m, 1080, 2000, 2.75f, lowMemory = false, frameNumber = 3L))
        assertTrue(planner.placed[0].stale)
        assertEquals(0.65f, planner.placed[0].alpha, 0.02f)
    }

    @Test
    fun badgeDepthClearsOwnHullYetOccludesBehindForegroundBuildingsAndTracksCameraMoves() {
        val widthPx = 1080
        val heightPx = 2000
        val dp = 2.75f
        val cam = camera(zoom = 16.8, pitch = 60.0)
        val vp = cam.viewProjection(widthPx, heightPx, dp)
        val m = FloatArray(16) { vp[it].toFloat() }
        val proj = Projector(vp, widthPx, heightPx)

        val bus = bodies(vehicle(Mode.MODE_BUS, lon = 8.54, name = "12", operator = "BERNMOBIL", tripId = "bus12"))
        val mesh = TerrainFleetGeometry()
        val planner = TerrainFleetBadgePlanner()
        mesh.build(bus, frame, cam, m, flat)
        assertEquals(1, planner.plan(mesh, cam, m, widthPx, heightPx, dp, lowMemory = false, frameNumber = 1L))
        val badge = planner.placed[0]

        val ax = mesh.drawnAnchorX(0)
        val ay = mesh.drawnAnchorY(0)
        val az = mesh.drawnAnchorZ(0)
        val roofProj = requireNotNull(proj.project(ax, ay, az))
        // Foreground swissBUILDINGS3D block 20 m south (closer to camera) standing 16 m above ground.
        val bldgY = frame.y(47.3715 - 0.00018)
        val bldgZ = frame.z(ground + 16.0, bldgY)
        val buildingProj = requireNotNull(proj.project(ax, bldgY, bldgZ))

        assertTrue(
            "badge depth must sit in front of its own roof to prevent self-clipping",
            badge.ndcZ < roofProj[2].toFloat(),
        )
        assertTrue(
            "foreground building must have smaller NDC depth so GL_LEQUAL occludes the badge",
            buildingProj[2].toFloat() < badge.ndcZ,
        )
        assertEquals(roofProj[0].toFloat(), badge.anchorScreenX, 0.5f)
        assertEquals(roofProj[1].toFloat(), badge.anchorScreenY, 0.5f)

        // Camera move: replanning updates badge coordinates immediately with zero stale lag.
        val movedCam = cam.panBy(55.0, -25.0).rotateBy(28.0)
        val movedVp = movedCam.viewProjection(widthPx, heightPx, dp)
        val movedM = FloatArray(16) { movedVp[it].toFloat() }
        val movedProj = Projector(movedVp, widthPx, heightPx)
        mesh.build(bus, frame, movedCam, movedM, flat)
        assertEquals(
            1,
            planner.plan(mesh, movedCam, movedM, widthPx, heightPx, dp, lowMemory = false, frameNumber = 2L),
        )
        val movedRoof =
            requireNotNull(movedProj.project(mesh.drawnAnchorX(0), mesh.drawnAnchorY(0), mesh.drawnAnchorZ(0)))
        assertEquals(movedRoof[0].toFloat(), planner.placed[0].anchorScreenX, 0.5f)
        assertEquals(movedRoof[1].toFloat(), planner.placed[0].anchorScreenY, 0.5f)
        assertEquals(2L, bus[0].entry.lastBadgedFrame)
    }

    @Test
    fun articulatedTramsRenderBellowsBrightRoofsAndValidFleetShaders() {
        val cam = camera(zoom = 17.0, pitch = 55.0)
        val m = matrix(cam)
        val tram = bodies(vehicle(Mode.MODE_TRAM, name = "9", category = "T", operator = "BERNMOBIL", tripId = "bern9"))
        val mesh = TerrainFleetGeometry()
        mesh.build(tram, frame, cam, m, flat)
        assertEquals(1, mesh.vehicles)
        assertEquals(7, mesh.cars)
        // Base RGB of line is lifted on the roof crown above raw parseRgb channels.
        val baseR = ((tram[0].entry.rgb shr 16) and 255) / 255f
        val baseG = ((tram[0].entry.rgb shr 8) and 255) / 255f
        val baseB = (tram[0].entry.rgb and 255) / 255f
        val baseLum = 0.2126f * baseR + 0.7152f * baseG + 0.0722f * baseB
        var maxLum = 0f
        var minZ = Float.MAX_VALUE
        for (i in 0 until mesh.triangleVertices) {
            val o = i * TerrainFleetGeometry.STRIDE
            minZ = minOf(minZ, mesh.triangles[o + 2])
            val lum =
                0.2126f * mesh.triangles[o + 3] + 0.7152f * mesh.triangles[o + 4] + 0.0722f * mesh.triangles[o + 5]
            maxLum = maxOf(maxLum, lum)
        }
        assertEquals(frame.z(ground, cam.targetY).toFloat(), minZ, 0.08f)
        assertTrue("roof highlight should lift luminance above raw hull fill", maxLum > baseLum + 0.04f)

        // Validate both fleet body and GL badge shaders through ProgramBuilder.
        val gl =
            object : ShaderApi {
                var next = 1
                val bound = ArrayList<Pair<Int, String>>()

                override fun createShader(type: Int) = next++

                override fun shaderSource(shader: Int, source: String) = Unit

                override fun compileShader(shader: Int) = Unit

                override fun compiled(shader: Int) = true

                override fun shaderLog(shader: Int) = ""

                override fun deleteShader(shader: Int) = Unit

                override fun createProgram() = next++

                override fun attachShader(program: Int, shader: Int) = Unit

                override fun bindAttribute(program: Int, index: Int, name: String) {
                    bound += index to name
                }

                override fun linkProgram(program: Int) = Unit

                override fun linked(program: Int) = true

                override fun programLog(program: Int) = ""

                override fun deleteProgram(program: Int) = Unit
            }
        assertTrue(
            ProgramBuilder.build(gl, TerrainFleetShaders.VERTEX, TerrainFleetShaders.FRAGMENT, listOf("aPos", "aColor"))
                is ProgramResult.Ok,
        )
        gl.bound.clear()
        val badgeProg =
            ProgramBuilder.build(
                gl,
                TerrainFleetBadgeShaders.VERTEX,
                TerrainFleetBadgeShaders.FRAGMENT,
                listOf("aPos", "aUv", "aAlpha"),
            )
        assertTrue(badgeProg is ProgramResult.Ok)
        assertEquals(listOf(0 to "aPos", 1 to "aUv", 2 to "aAlpha"), gl.bound)
        assertTrue(TerrainFleetBadgeShaders.FRAGMENT.contains("precision mediump float"))
        assertTrue(TerrainFleetBadgeShaders.FRAGMENT.contains("uTex"))
    }

    @Test
    fun keepsVisibleBadgesClearOfRightZoomRailAndRejectsBadgesHiddenUnderRail() {
        val widthPx = 1080
        val heightPx = 2000
        val dp = 2.75f
        val sysTopPx = (48f * dp).toInt()
        val sysBottomPx = (24f * dp).toInt()
        val cam = camera(zoom = 16.5, pitch = 55.0)
        val vp = cam.viewProjection(widthPx, heightPx, dp)
        val m = FloatArray(16) { vp[it].toFloat() }
        val proj = Projector(vp, widthPx, heightPx)

        val hud =
            TerrainStopObstacles.hudKeepouts(
                widthPx = widthPx,
                heightPx = heightPx,
                density = dp,
                sysTopPx = sysTopPx,
                sysBottomPx = sysBottomPx,
            )
        val railRect = hud.first { it.left > widthPx * 0.5f && it.top == 0f && it.bottom > sysTopPx + 100f * dp }

        fun vehicleAtScreen(px: Double, py: Double, name: String, tripId: String): Vehicle {
            val g = requireNotNull(proj.ground(px, py, cam.targetZ))
            val lat = frame.lat(g[1]) - 0.0015
            val lon = frame.lon(g[0])
            return vehicle(
                Mode.MODE_BUS,
                lat = lat,
                lon = lon,
                category = "B",
                name = name,
                operator = "PostAuto",
                tripId = tripId,
            )
        }

        // 1. beside-rail: anchor sits 14 dp left of the zoom rail (centered "106" pill would poke under '+' without
        // rail clamp);
        // 2. under-rail: anchor sits directly behind the '+' zoom button (must be rejected, never peeking out);
        // 3. below-rail: anchor sits near right edge well below the '•••' More button (must stay visible).
        val fleet =
            bodies(
                vehicleAtScreen(railRect.left - 14.0 * dp, 480.0, "106", "beside-rail"),
                vehicleAtScreen(railRect.left + 22.0 * dp, 500.0, "21", "under-rail"),
                vehicleAtScreen(railRect.left + 18.0 * dp, 1260.0, "20", "below-rail"),
            )
        val mesh = TerrainFleetGeometry()
        val planner = TerrainFleetBadgePlanner()
        mesh.build(fleet, frame, cam, m, flat)
        assertEquals(3, mesh.vehicles)

        val n =
            planner.plan(
                geometry = mesh,
                cam = cam,
                matrix = m,
                widthPx = widthPx,
                heightPx = heightPx,
                density = dp,
                lowMemory = false,
                frameNumber = 1L,
                hudKeepouts = hud,
            )
        val byTrip =
            (0 until n).associateBy(
                keySelector = { planner.placed[it].entry?.motion?.vehicle?.tripId.orEmpty() },
                valueTransform = { planner.placed[it] },
            )

        assertFalse(
            "badge directly behind the right-hand zoom rail must be suppressed",
            byTrip.containsKey("under-rail"),
        )
        val beside = requireNotNull(byTrip["beside-rail"])
        assertTrue(
            "shifted pill must stay completely clear of zoom rail",
            beside.visualRightPx <= railRect.left + 0.01f,
        )
        assertTrue(
            "shifted pill must remain attached over its vehicle roof",
            beside.anchorScreenX in beside.visualLeftPx..beside.visualRightPx,
        )

        val below = requireNotNull(byTrip["below-rail"])
        assertTrue(
            "open viewport below the rail's More button must still allow badges",
            below.visualTopPx >= railRect.bottom,
        )
        for (i in 0 until n) {
            val b = planner.placed[i]
            for (obs in hud) {
                assertFalse(
                    "placed badge ${b.key?.label} must never intersect HUD box $obs",
                    obs.intersects(b.visualLeftPx, b.visualTopPx, b.visualRightPx, b.visualBottomPx),
                )
            }
        }
    }

    @Test
    fun cullsBadgesOccludedBehindTerrainRidgesWhileKeepingSlopeAndBridgeVehiclesVisible() {
        val widthPx = 1080
        val heightPx = 2000
        val dp = 2.75f
        val cam = camera(zoom = 16.5, pitch = 62.0)
        val m = matrix(cam, widthPx, heightPx, dp)

        val fleet =
            bodies(
                vehicle(
                    Mode.MODE_BUS,
                    lat = 47.3700,
                    lon = 8.5400,
                    category = "B",
                    name = "101",
                    operator = "PostAuto",
                    tripId = "bus101-front",
                ),
                vehicle(
                    Mode.MODE_BUS,
                    lat = 47.3725,
                    lon = 8.5393,
                    category = "B",
                    name = "102",
                    operator = "PostAuto",
                    tripId = "bus102-behind",
                ),
            )
        val mesh = TerrainFleetGeometry()
        val planner = TerrainFleetBadgePlanner()
        mesh.build(fleet, frame, cam, m, flat)
        assertEquals(2, mesh.vehicles)

        // Flat ground: both 101 and 102 have clear line-of-sight and receive whole badges.
        val flatZ: (Double, Double) -> Double = { _, wy -> frame.z(ground, wy) }
        assertEquals(
            2,
            planner.plan(
                mesh,
                cam,
                m,
                widthPx,
                heightPx,
                dp,
                lowMemory = false,
                frameNumber = 1L,
                groundWorldZ = flatZ,
            ),
        )

        // Intervening 580 m ridge wall between lat 47.3721..47.3733 hides bus102 (at 47.3740) without GPU readbacks,
        // while bus101 in front of the ridge stays visible.
        val ridgeZ: (Double, Double) -> Double = { _, wy ->
            val lat = frame.lat(wy)
            val elev = if (lat in 47.3721..47.3733) ground + 180.0 else ground
            frame.z(elev, wy)
        }
        val visibleCount =
            planner.plan(
                mesh,
                cam,
                m,
                widthPx,
                heightPx,
                dp,
                lowMemory = false,
                frameNumber = 2L,
                groundWorldZ = ridgeZ,
            )
        assertEquals(1, visibleCount)
        assertEquals("bus101-front", planner.placed[0].entry?.motion?.vehicle?.tripId)
    }
}
