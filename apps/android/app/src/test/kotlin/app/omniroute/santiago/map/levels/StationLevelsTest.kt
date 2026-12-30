package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationFixture
import app.omniroute.santiago.stations.StationScript
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.stations.XYL
import app.omniroute.santiago.tracking.FollowState
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.Floor
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Unit tests for the pure station-levels pipeline (numbering, labels, field, mesh, signs, rails, plan, guide). */
class StationLevelsTest {
    @get:org.junit.Rule val identityRules = app.omniroute.santiago.kante.SharedRules.use()

    private fun fixtureModelAndSolid(): Pair<Station3D.Model, StationSolid> {
        val parsed = StationScript.parse(StationFixture.SCRIPT)
        val model = Station3D.parseModel(parsed)
        val slabs =
            model.areas
                .filter { it.kind == Station3D.AreaKind.FLOOR || it.kind == Station3D.AreaKind.PLATFORM }
                .map { a -> StationSolid.Slab(a.level, model.z(a.level), listOf(a.ring) + a.holes) }
        val rooms =
            model.areas
                .filter { it.kind == Station3D.AreaKind.ROOM }
                .map { a -> StationSolid.Room(a.level, model.z(a.level), a.ring, a.name, "shop", 2.4) }
        val tracks = model.tracks.map { t -> StationSolid.Track(model.z(t.level) - 1.1, t.line, t.kind) }
        val solid =
            StationSolid(
                key = model.key,
                name = model.name,
                levels = model.levels,
                slabs = slabs,
                walls = listOf(StationSolid.Wall(-1.0, -5.0, listOf(XY(-6.0, -30.0), XY(-6.0, 30.0)), "wall")),
                rooms = rooms,
                pins = listOf(StationSolid.Pin(-1.0, -5.0, 9.0, 0.0, "Kiosk", "shop")),
                connectors = emptyList(),
                tracks = tracks,
                labels = emptyList(),
                shell = emptyList(),
                attribution = emptyList(),
            )
        return model to solid
    }

    @Test
    fun levelNumbersMatchIosStationExceptionsAndFormatUnicodeMinus() {
        assertEquals(-4.0, LevelNumbers.display("zurich", -5.0), 1e-6)
        assertEquals(-3.0, LevelNumbers.display("zurich", -4.0), 1e-6)
        assertEquals(-2.0, LevelNumbers.display("zurich", -3.0), 1e-6)
        assertEquals(-1.0, LevelNumbers.display("zurich", -1.0), 1e-6)
        assertEquals(-1.0, LevelNumbers.display("langenthal", -3.0), 1e-6)
        assertEquals(-1.0, LevelNumbers.display("langenthal", -2.0), 1e-6)
        assertEquals(-1.0, LevelNumbers.display("lugano", -2.0), 1e-6)
        assertEquals("0", LevelNumbers.tag(-0.0))
        assertEquals("−1", LevelNumbers.tag(-1.0))
        assertEquals("−4", LevelNumbers.tag(-4.0))
        assertEquals("0.5", LevelNumbers.tag(0.5))
    }

    @Test
    fun numberedFloorsDisambiguatesSharedDisplayLevelsByNearestNode() {
        val nodes = listOf(XYL(-20.0, 0.0, -3.0), XYL(40.0, 0.0, -2.0), XYL(0.0, 0.0, 0.0))
        val numbered = NumberedFloors("langenthal", listOf(-3.0, -2.0, 0.0), graphNodes = nodes)
        assertEquals(-3.0, numbered.floorId(-1.0, XY(-18.0, 1.0))!!, 1e-6)
        assertEquals(-2.0, numbered.floorId(-1.0, XY(38.0, 0.0))!!, 1e-6)
        assertEquals(0.0, numbered.floorId(0.0, XY(0.0, 0.0))!!, 1e-6)
    }

    @Test
    fun hardbrueckeFixupAppliesOnlyNearHardbruecke() {
        assertEquals(0.0, HardbrueckeLevels.fixLevel(1.0, 47.38518, 8.51727), 1e-6)
        assertEquals(1.0, HardbrueckeLevels.fixLevel(2.0, 47.38520, 8.51730), 1e-6)
        assertEquals(-1.0, HardbrueckeLevels.fixLevel(-1.0, 47.38518, 8.51727), 1e-6)
        // Bern HB must not be shifted.
        assertEquals(1.0, HardbrueckeLevels.fixLevel(1.0, 46.9488, 7.4391), 1e-6)
    }

    @Test
    fun levelWordsFormatsPlatformRangesAndTranslatesGenericNames() {
        assertEquals("3–18", LevelWords.platformRange(listOf("18", "3", "4", "10", "12")))
        assertEquals("1–13, 49–50", LevelWords.platformRange(listOf("1", "2", "9", "12A", "13", "49", "50")))
        assertEquals("1–2, 13", LevelWords.platformRange(listOf("1", "2", "13")))
        assertEquals("7", LevelWords.platformRange(listOf("7")))

        val enTr: (String, String) -> String = { k, arg -> k.replace("{1}", arg) }
        val deTr: (String, String) -> String = { k, arg ->
            when (k) {
                "Platform {1}" -> "Gleis $arg"
                "Platforms {1}" -> "Gleise $arg"
                "Level −{1}" -> "Ebene −$arg"
                "Level {1}" -> "Ebene $arg"
                else -> k
            }
        }
        assertEquals("Platform 4", LevelWords.floorName(0.0, listOf("4"), "Platforms", "en", enTr))
        assertEquals("Gleise 1–4", LevelWords.floorName(0.0, listOf("1", "2", "3", "4"), "Platforms", "de", deTr))
        assertEquals("Unterführung", LevelWords.floorName(-1.0, emptyList(), "Underpass", "de", deTr))
        assertEquals("Ebene −2", LevelWords.floorName(-2.0, emptyList(), "", "de", deTr))
    }

    @Test
    fun levelSceneBuildsMultiLevelFixtureWithPitRimSignsAnd2dPlan() {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)
        assertNotNull("3-level fixture must produce a LevelScene", scene)
        scene!!
        assertEquals(listOf(-1.0, 0.0, 1.0), scene.floors.map { it.id })

        val underpass = scene.floor(-1.0)!!
        assertTrue("Level -1 must be marked underground", underpass.underground)
        assertTrue("Underground level must produce pit outline rings", underpass.field.outlineRings.isNotEmpty())
        assertTrue("Underground level must produce pit rim vertices", underpass.mesh!!.rimVertices > 0)
        assertTrue("Underground level must produce solid vertices", underpass.mesh!!.solidVertices > 0)
        assertTrue("Underpass center must lie inside field", underpass.field.contains(0.0, 0.0))

        val platforms = scene.floor(0.0)!!
        assertFalse("Level 0 must not be underground", platforms.underground)
        assertEquals(0, platforms.mesh!!.rimVertices)
        assertEquals(listOf("1", "2", "3", "4"), platforms.platformRefs.sorted())

        // Signs include paired island badges ("1/2", "3/4") + individual edge numbers + sectors + exits.
        val signs = scene.signs(0.0, "en")
        assertTrue(
            "Expected paired island badge 1/2",
            signs.any { it.kind == LevelSignKind.ISLAND && it.text == "1/2" },
        )
        assertTrue(
            "Expected paired island badge 3/4",
            signs.any { it.kind == LevelSignKind.ISLAND && it.text == "3/4" },
        )
        assertTrue(
            "Expected individual platform badge 1",
            signs.any { it.kind == LevelSignKind.PLATFORM && it.text == "1" },
        )
        assertTrue("Expected sector A", signs.any { it.kind == LevelSignKind.SECTOR && it.text == "A" })

        val signsJson = JSONObject(LevelPlanBuilder.signsGeoJson(scene.name, scene.primaryUic, signs))
        val features = signsJson.getJSONArray("features")
        assertTrue(features.length() >= 6)
        val planJson = JSONObject(scene.planGeoJson(-1.0))
        assertTrue(planJson.getJSONArray("features").length() > 0)
    }

    @Test
    fun levelRailsShowsOnlyVehiclesOnChosenFloor() {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)!!
        val level0 = scene.floor(0.0)!!
        val levelMinus1 = scene.floor(-1.0)!!

        // A train standing right on Track 1 (local y = +22 m, level 0):
        val (lat, lon) = model.toLatLng(XY(0.0, 22.0))
        val coords = doubleArrayOf(lat, lon)

        val onLevel0 =
            scene.rails.classify(
                activeFloorId = 0.0,
                activeZ = level0.z,
                activeField = level0.field,
                tilted = true,
                mode = Mode.MODE_RAIL,
                coordsLatLon = coords,
                coordCount = 1,
                onTunnel = false,
            )
        assertTrue("Surface train on level 0 must show when level 0 is open", onLevel0 is VehicleLevelSight.Show)

        val onLevelMinus1 =
            scene.rails.classify(
                activeFloorId = -1.0,
                activeZ = levelMinus1.z,
                activeField = levelMinus1.field,
                tilted = true,
                mode = Mode.MODE_RAIL,
                coordsLatLon = coords,
                coordCount = 1,
                onTunnel = false,
            )
        assertEquals(
            "Surface train on level 0 must hide when underpass -1 is open",
            VehicleLevelSight.Hide,
            onLevelMinus1,
        )

        // A bus at the street forecourt must show on level 0 and hide on level -1.
        val (busLat, busLon) = model.toLatLng(XY(-20.0, -40.0))
        val busCoords = doubleArrayOf(busLat, busLon)
        assertTrue(
            scene.rails.classify(0.0, level0.z, level0.field, true, Mode.MODE_BUS, busCoords, 1, false)
                is VehicleLevelSight.Show,
        )
        assertEquals(
            VehicleLevelSight.Hide,
            scene.rails.classify(-1.0, levelMinus1.z, levelMinus1.field, true, Mode.MODE_BUS, busCoords, 1, false),
        )

        // A train 2 km away must stay Outside.
        val farCoords = doubleArrayOf(model.origin.y + 0.02, model.origin.x + 0.02)
        assertEquals(
            VehicleLevelSight.Outside,
            scene.rails.classify(-1.0, levelMinus1.z, levelMinus1.field, true, Mode.MODE_RAIL, farCoords, 1, false),
        )
    }

    @Test
    fun levelPlacesAppliesZoomAndDistanceHysteresis() {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)!!
        val places = LevelPlaces()
        val center = coord(model.origin.y, model.origin.x)

        // Below enter zoom 16.0: does not activate.
        assertNull(places.pickActive(null, scene, center, 15.8))
        // At enter zoom 16.0 inside station: activates.
        assertEquals(scene, places.pickActive(null, scene, center, 16.0))
        // Between leave zoom 15.7 and enter zoom 16.0: stays active.
        assertEquals(scene, places.pickActive(scene, scene, center, 15.8))
        // Below leave zoom 15.7: leaves.
        assertNull(places.pickActive(scene, scene, center, 15.6))
    }

    @Test
    fun phonesWithTheFlatPlanBuildNoMeshesButHaveTheSameLevels() {
        val (model, solid) = fixtureModelAndSolid()
        val flat = LevelScene.build(model, solid, meshes = false)!!
        assertTrue(flat.floors.all { it.mesh == null })
        assertEquals(LevelScene.build(model, solid)!!.floors.map { it.id }, flat.floors.map { it.id })
        assertTrue(flat.planGeoJson(-1.0).contains("floor"))
    }

    @Test
    fun oneStationIsBuiltAtATimeAndAskedForTwiceOnlyOnce() = runBlocking {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)!!
        val places = LevelPlaces()
        val reads = AtomicInteger()
        val running = AtomicInteger()
        val most = AtomicInteger()
        val gate = CompletableDeferred<Unit>()
        suspend fun read(wait: Boolean): LevelScene {
            reads.incrementAndGet()
            most.accumulateAndGet(running.incrementAndGet(), ::maxOf)
            try {
                if (wait) gate.await()
                return scene
            } finally {
                running.decrementAndGet()
            }
        }
        // The camera comes to rest again while the station is being built: who waits goes, the building goes on.
        val first = launch { places.load("a", this@runBlocking) { read(true) } }
        while (reads.get() == 0) yield()
        first.cancelAndJoin()
        val second = async { places.load("a", this@runBlocking) { read(true) } }
        yield()
        assertEquals(1, reads.get())
        gate.complete(Unit)
        assertEquals(scene, second.await())

        // Another station ends the one before.
        val never = launch { places.load("b", this@runBlocking) { awaitCancellation() } }
        yield()
        assertEquals(scene, places.load("c", this) { read(false) })
        never.join()
        assertEquals(1, most.get())
    }

    @Test
    fun aStationThatCouldNotBeReadIsNotKeptAsOneWithoutLevelsAndAZoomOutEndsTheBuilding() = runBlocking {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)!!
        val places = LevelPlaces()
        assertNull(places.load("a", this) { throw java.io.IOException() })
        var asked = 0
        assertNull(places.load("a", this) { scene.also { asked++ } })
        assertEquals("not again at once", 0, asked)

        val gone = launch { places.load("b", this@runBlocking) { awaitCancellation() } }
        yield()
        places.stop()
        gone.join()
        assertEquals(scene, places.load("b", this) { scene })

        // Between two floors it is asked whether anybody still waits.
        var floors = 0
        assertThrows(CancellationException::class.java) {
            LevelScene.build(model, solid) { if (++floors == 3) throw CancellationException() }
        }
        assertEquals(3, floors)
    }

    @Test
    fun levelGuideFollowsWalkLevelsRespectsManualPickAndClearsOnBoard() {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)!!
        val guide = LevelGuide()

        // Encode a simple 3-point polyline from (0, -25) at level -1 to (10, 14) at level 0.
        val p0 = model.toLatLng(XY(0.0, -25.0))
        val p1 = model.toLatLng(XY(0.0, 0.0))
        val p2 = model.toLatLng(XY(10.0, 14.0))
        val encoded = encodePolyline(listOf(p0, p1, p2))

        val walk =
            Walk.newBuilder()
                .setGeometry(encoded)
                .addLevels(Floor.newBuilder().setLevel(-1f))
                .addLevels(Floor.newBuilder().setLevel(-1f))
                .addLevels(Floor.newBuilder().setLevel(0f))
                .build()
        val ride =
            RideLeg.newBuilder()
                .setLine(Line.newBuilder().setMode(Mode.MODE_RAIL).setName("IC 1"))
                .setFrom(
                    StopCall.newBuilder()
                        .setQuay(
                            Quay.newBuilder().setLabel("1").setPos(coord(model.origin.y, model.origin.x)),
                        ),
                )
                .build()
        val journey =
            Journey.newBuilder().addLegs(Leg.newBuilder().setWalk(walk)).addLegs(Leg.newBuilder().setRide(ride)).build()

        // Early in walk: automatically chooses underpass (-1).
        val d0 =
            guide.update(
                scene,
                FollowState(
                    journey = journey,
                    legIndex = 0,
                    position = coord(p0.first, p0.second),
                    bearing = null,
                    legProgress = 0.05f,
                ),
            )
        assertEquals(-1.0, d0.here!!, 1e-6)
        assertEquals(-1.0, d0.chosen!!, 1e-6)
        assertFalse(d0.byHand)

        // Manual override to overpass (+1) holds on the same step.
        guide.pickByHand(1.0)
        val dManual =
            guide.update(
                scene,
                FollowState(
                    journey = journey,
                    legIndex = 0,
                    position = coord(p0.first, p0.second),
                    bearing = null,
                    legProgress = 0.1f,
                ),
            )
        assertEquals(1.0, dManual.chosen!!, 1e-6)
        assertTrue(dManual.byHand)

        // Tapping current "here" floor (-1) returns to automatic mode.
        guide.pickByHand(-1.0)
        val dBack =
            guide.update(
                scene,
                FollowState(
                    journey = journey,
                    legIndex = 0,
                    position = coord(p0.first, p0.second),
                    bearing = null,
                    legProgress = 0.1f,
                ),
            )
        assertEquals(-1.0, dBack.chosen!!, 1e-6)
        assertFalse(dBack.byHand)

        // What was looked at before the journey began does not hold its first step back.
        val fresh = LevelGuide()
        fresh.update(scene, null)
        fresh.pickByHand(null)
        assertFalse(fresh.isManual)
        fresh.pickByHand(1.0)
        assertTrue(fresh.update(scene, null).byHand)
        val dFirst =
            fresh.update(
                scene,
                FollowState(
                    journey = journey,
                    legIndex = 0,
                    position = coord(p0.first, p0.second),
                    bearing = null,
                    legProgress = 0.05f,
                ),
            )
        assertEquals(-1.0, dFirst.chosen!!, 1e-6)
        assertFalse(dFirst.byHand)

        // Waiting for ride at platform 1 chooses level 0; boarding clears back to From above (null).
        val dWait =
            guide.update(
                scene,
                FollowState(
                    journey = journey,
                    legIndex = 1,
                    position = coord(p2.first, p2.second),
                    bearing = null,
                    onBoard = false,
                ),
            )
        assertEquals(0.0, dWait.chosen!!, 1e-6)

        val dBoard =
            guide.update(
                scene,
                FollowState(
                    journey = journey,
                    legIndex = 1,
                    position = coord(p2.first, p2.second),
                    bearing = null,
                    onBoard = true,
                ),
            )
        assertNull(dBoard.here)
        assertNull(dBoard.chosen)
    }

    /** Encoded polyline helper matching `decodePath` (precision 1e7, latitude first). */
    private fun encodePolyline(points: List<Pair<Double, Double>>): String {
        val sb = StringBuilder()
        var lastLat = 0L
        var lastLng = 0L
        fun write(v0: Long) {
            var v = if (v0 < 0L) (v0 shl 1).inv() else (v0 shl 1)
            while (v >= 0x20L) {
                sb.append(((0x20L or (v and 0x1fL)) + 63L).toInt().toChar())
                v = v ushr 5
            }
            sb.append((v + 63L).toInt().toChar())
        }
        for ((lat, lon) in points) {
            val ilat = kotlin.math.round(lat * 1e7).toLong()
            val ilng = kotlin.math.round(lon * 1e7).toLong()
            write(ilat - lastLat)
            write(ilng - lastLng)
            lastLat = ilat
            lastLng = ilng
        }
        return sb.toString()
    }
}
