package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationFixture
import app.omniroute.santiago.stations.StationGeometryUnavailable
import app.omniroute.santiago.stations.StationScript
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.stations.stationWalls
import app.omniroute.santiago.tracking.FollowState
import java.io.File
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
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** The station levels as the app reads it from the shared rules, which have tests of their own. */
class StationLevelsTest {
    @get:org.junit.Rule val identityRules = app.omniroute.santiago.kante.SharedRules.use()

    /** The made-up station with its floors, read from two files as the app reads them. */
    private fun fixtureModelAndSolid(): Pair<Station3D.Model, StationSolid> {
        // (a number that stands for a station)
        val script = StationFixture.SCRIPT.replace("0000001", "8507000")
        return StationScript.model(script, "_fixture", SOLID) to StationScript.solid(SOLID, "_fixture")
    }

    @Test
    fun aFloorIsCalledByItsPlatformsElseAsTheStationCallsIt() {
        val said = { k: String, arg: String -> k.replace("Platforms", "Gleise").replace("{1}", arg) }
        assertEquals("Gleise 1–4", LevelName("platforms", "1–4").said("de", said))
        assertEquals("Platform 4", LevelName("platform", "4").said("en", said))
        assertEquals("Unterführung", LevelName("place", "Underpass").said("de", said))
        assertEquals("Level −2", LevelName("level", "−2").said("en", said))
    }

    @Test
    fun theSharedLevelsAreReadWhole() {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)!!
        assertEquals(listOf(-1.0, 0.0, 1.0), scene.floors.map { it.id })
        assertEquals(listOf("−1", "0", "1"), scene.floors.map { it.tag })
        val mesh = scene.mesh!!
        val corners = mesh.vertices.capacity() / LevelMesh.STRIDE
        val indices = mesh.indices.asIntBuffer()
        for (i in 0 until mesh.indexCount) assertTrue(indices[i] in 0 until corners)
        for (floor in scene.floors) {
            assertFalse(floor.solid.isEmpty())
            assertTrue(floor.solid.last < mesh.indexCount && floor.glass.last < mesh.indexCount)
            assertEquals(4 * floor.field.nx * floor.field.ny, floor.masks.size)
            // Its corners are at its own height or on its stairs, and over its own field.
            for (i in floor.solid) {
                val at = indices[i] * LevelMesh.STRIDE
                val x = mesh.vertices.getShort(at) * LevelMesh.STEP.toDouble()
                val y = mesh.vertices.getShort(at + 2) * LevelMesh.STEP.toDouble()
                assertTrue("$x $y", x in -200.0..200.0 && y in -200.0..200.0)
            }
        }

        val underpass = scene.floor(-1.0)!!
        assertTrue(underpass.underground)
        assertEquals(LevelName("place", "Underpass"), underpass.name)
        assertTrue(underpass.outline.isNotEmpty())
        assertTrue(underpass.field.contains(0.0, 0.0))
        assertFalse(underpass.field.contains(0.0, 80.0))
        val rim = underpass.rim!!
        val last = rim.vertices.capacity() / LevelMesh.STRIDE
        for (i in 0 until rim.indexCount) assertTrue(rim.indices.asIntBuffer()[i] in 0 until last)

        val platforms = scene.floor(0.0)!!
        assertFalse(platforms.underground)
        assertNull(platforms.rim)
        assertEquals(LevelName("platforms", "1–4"), platforms.name)
        val signs = platforms.signs
        assertTrue(signs.any { it.isPlatform && it.text == "1" && it.stop == "8507000" })
        assertTrue(signs.any { it.kind == "sector" && it.text == "A" })
    }

    /** Of each triangle on the walls of a level, its corners in local metres. */
    private fun wallTops(scene: LevelScene, floor: LevelFloor): List<List<XY>> {
        val mesh = scene.mesh!!
        val indices = mesh.indices.asIntBuffer()
        return floor.solid
            .map { indices[it] * LevelMesh.STRIDE }
            .filter { mesh.vertices.get(it + 6).toInt() == TOP }
            .map {
                XY(
                    mesh.vertices.getShort(it) * LevelMesh.STEP.toDouble(),
                    mesh.vertices.getShort(it + 2) * LevelMesh.STEP.toDouble(),
                )
            }
            .chunked(3)
    }

    @Test
    fun theWallsOfTheFileStandWithTheirDoorways() {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)!!
        val underpass = scene.floor(-1.0)!!
        val wall = wallTops(scene, underpass).filter { t -> t.all { abs(it.x + 6) < 0.2 } }
        assertEquals(-30.0, wall.minOf { t -> t.minOf { it.y } }, 0.2)
        assertEquals(30.0, wall.maxOf { t -> t.maxOf { it.y } }, 0.2)
        // The stairs to the platform go through it at 14 m.
        assertTrue(wall.none { t -> t.minOf { it.y } < 14.0 && t.maxOf { it.y } > 14.0 })
        // The flat plan has it as it is in the file.
        val lines =
            JSONObject(underpass.plan)
                .getJSONArray("features")
                .objects()
                .filter { it.getJSONObject("properties").getString("kind") == "wall" }
                .map { it.getJSONObject("geometry").getJSONArray("coordinates").lists() }
        assertEquals(1, lines.size)
        for ((said, y) in lines.single().zip(listOf(-30.0, 30.0))) {
            val (lat, lon) = model.toLatLng(XY(-6.0, y))
            assertEquals(lon, said.getDouble(0), 1e-6)
            assertEquals(lat, said.getDouble(1), 1e-6)
        }
    }

    @Test
    fun realStationsHaveTheirWallsOnEveryLevelThatHasSome() {
        for ((key, levels) in mapOf("bern" to listOf(-2.0, -1.0, 0.0, 1.0, 2.0), "stadelhofen" to listOf(-1.0))) {
            fun read(name: String) = File("../../../data/stations3d/$name").readText()
            val floors = read("$key.solid.js")
            val model = StationScript.model(read("$key.js"), key, floors)
            val scene = LevelScene.build(model, StationScript.solid(floors, key))!!
            val walled = stationWalls(model).filterValues { it.isNotEmpty() }.keys
            assertEquals(key, levels, walled.sorted())
            assertEquals(key, levels, scene.floors.filter { wallTops(scene, it).isNotEmpty() }.map { it.id })
        }
    }

    @Test
    fun aStationWithoutItsFloorsIsRefusedAndSaysWhy() {
        val (_, solid) = fixtureModelAndSolid()
        val bare = StationScript.model(StationFixture.SCRIPT)
        val refused = assertThrows(StationGeometryUnavailable::class.java) { LevelScene.build(bare, solid) }
        assertTrue(refused.message, refused.message!!.contains("a station without its floors"))
        // (what goes on without an answer says it too, where there is no log)
        val said =
            assertThrows(IllegalStateException::class.java) {
                LevelRules.ask(
                    "scene",
                    JSONObject().put("station", bare.rules.id).put("scale", JSONArray(listOf(1, 1))),
                )
            }
        assertTrue(said.message, said.message!!.contains("a station without its floors"))
    }

    @Test
    fun theMapWritesNoNamesOnAnyPartOfAnOpenLevel() {
        val (model, solid) = fixtureModelAndSolid()
        for (floor in LevelScene.build(model, solid)!!.floors) {
            val field = floor.field
            val half = LevelLayer.COVER_M / 2
            for (i in field.bytes.indices step 7) {
                val x = field.x0 + (i % field.nx + 0.5) * field.cell
                val y = field.y0 + (i / field.nx + 0.5) * field.cell
                if (!field.contains(x, y)) continue
                assertTrue("$x $y", floor.cover.any { abs(it.x - x) <= half && abs(it.y - y) <= half })
            }
        }
    }

    @Test
    fun theSignsAndThePlanAreLayersOfTheMap() {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)!!
        val platforms = scene.floor(0.0)!!
        fun signs(hidden: Set<String> = emptySet()) =
            JSONObject(LevelPlanBuilder.signsGeoJson(scene, platforms, "de", hidden))
                .getJSONArray("features")
                .objects()
                .map { it.getJSONObject("properties") }
        val one = signs().single { it.getString("text") == "1" }
        assertEquals("1", one.getString("ref"))
        val (lat, lon) = model.toLatLng(platforms.signs.first { it.text == "1" }.xy)
        assertEquals(lat * 1e7, one.getDouble("lat"), 2.0)
        assertEquals(lon * 1e7, one.getDouble("lng"), 2.0)
        assertTrue(signs(setOf("1")).none { it.getString("text") == "1" })
        // Every sign is in a layer the map has, and has its zooms from the rules.
        val zooms = LevelPlanBuilder.zooms(platforms.signs)
        assertEquals(signs().map { it.getString("kind") }.toSet(), zooms.keys)
        for (sign in platforms.signs) {
            assertEquals(sign.fromZoom, zooms.getValue(LevelPlanBuilder.layerOf(sign)).first, 0.0)
        }

        val plan = JSONObject(scene.floor(-1.0)!!.plan).getJSONArray("features").objects()
        val kinds = plan.map { it.getJSONObject("properties").getString("kind") }
        assertEquals("pit", kinds.first())
        assertTrue(kinds.toString(), kinds.containsAll(listOf("floor", "room")))
        for (f in plan.map { it.getJSONObject("geometry") }.filter { it.getString("type") == "Polygon" }) {
            f.getJSONArray("coordinates").lists {
                assertEquals(it.getJSONArray(0).toString(), it.getJSONArray(it.length() - 1).toString())
            }
        }
    }

    @Test
    fun onlyTheVehiclesOfTheOpenLevelAreSeen() {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)!!
        fun look(
            level: Double,
            vararg at: XY,
            under: Boolean = false,
            marked: Boolean = false,
            tilted: Boolean = true,
        ) =
            ActiveLevelFilter(scene, scene.floor(level)!!, tilted).let { open ->
                val cars = at.map { p ->
                    val (rear, front) = listOf(XY(p.x - 1, p.y), XY(p.x + 1, p.y)).map(model::toLatLng)
                    coord(rear.first, rear.second) to coord(front.first, front.second)
                }
                open.look(cars, at.map { under }, marked)!!
            }

        // A train on track 1, which is on the ground: whole on its own level, gone where the underpass is open.
        val track = XY(0.0, 22.0)
        val here = look(0.0, track)
        assertTrue(here.standsHere)
        assertEquals(1.0, here.badge, 0.0)
        assertEquals(listOf(false) to listOf(true), here.hidden to here.clear)
        val over = look(-1.0, track)
        assertFalse(over.standsHere)
        assertEquals(0.0, over.badge, 1e-3)
        assertEquals(listOf(true) to listOf(false), over.hidden to over.clear)
        // The badge of the one that is followed says where it is.
        assertEquals(1.0, look(-1.0, track, marked = true).badge, 0.0)

        // A bus on the street over the underpass, and one on the forecourt 17 m beside it, where the land is not open.
        val street = XY(0.0, -20.0)
        assertTrue(look(0.0, street).standsHere)
        assertEquals(listOf(true), look(-1.0, street).hidden)
        val forecourt = look(-1.0, XY(-20.0, -40.0))
        assertEquals(1.0 to listOf(false), forecourt.badge to forecourt.hidden)
        // One on a street beside the station is not in it, however far the picture of its floors reaches. Each coach of
        // a train is there or not by itself.
        val beside = look(-1.0, XY(0.0, 58.0))
        assertEquals(1.0 to listOf(false), beside.badge to beside.hidden)
        assertEquals(listOf(true, false), look(-1.0, track, XY(0.0, 58.0)).hidden)
        assertEquals(listOf(false), look(-1.0, XY(1500.0, 2200.0)).hidden)

        assertEquals(scene.floor(-1.0)!!.z, ActiveLevelFilter(scene, scene.floor(-1.0)!!, tilted = true).height, 0.0)
        assertEquals(0.0, ActiveLevelFilter(scene, scene.floor(-1.0)!!, tilted = false).height, 0.0)
        // The rules keep the last few stations: the one that is asked again is given to them anew.
        repeat(5) {
            LevelScene.build(model, solid)!!.sight.look(0, listOf(LevelCoach(track, track, false)), marked = false)
        }
        assertTrue(look(0.0, track).standsHere)
    }

    @Test
    fun aStationComesNearTheGroundAndStaysALittleLonger() {
        val (model, solid) = fixtureModelAndSolid()
        val scene = LevelScene.build(model, solid)!!
        val places = LevelPlaces()
        val center = coord(model.origin.y, model.origin.x)

        assertFalse(places.near(null, null, center, 15.0).asks)
        assertTrue(places.near(null, null, center, 15.6).asks)
        assertFalse(places.near(null, scene, center, 15.8).comes)
        assertTrue(places.near(null, scene, center, 16.0).comes)
        assertTrue(places.near(scene, scene, center, 15.8).stays)
        assertFalse(places.near(scene, scene, center, 15.6).stays)
        val far = coord(model.origin.y + 0.02, model.origin.x)
        assertFalse(places.near(scene, null, far, 17.0).stays)
    }

    @Test
    fun phonesWithTheFlatPlanBuildNoMeshesButHaveTheSameLevels() {
        val (model, solid) = fixtureModelAndSolid()
        val flat = LevelScene.build(model, solid, meshes = false)!!
        assertNull(flat.mesh)
        assertTrue(flat.floors.all { it.rim == null })
        assertEquals(LevelScene.build(model, solid)!!.floors.map { it.id }, flat.floors.map { it.id })
        assertTrue(flat.floor(-1.0)!!.plan.contains("floor"))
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

        // What the phone knows of the level counts more than the walk: at once if it is that of their place on the
        // station's own ways, else once it has been said for a while. Another station's is of no use.
        val sensing = LevelGuide()
        val early =
            FollowState(
                journey = journey,
                legIndex = 0,
                position = coord(p0.first, p0.second),
                bearing = null,
                legProgress = 0.05f,
            )
        fun level(indoor: IndoorLevel?, nowS: Double) = sensing.update(scene, early, indoor, nowS).here!!
        val upstairs = IndoorLevel(scene.key, 1.0, matched = false)
        assertEquals(-1.0, level(null, 100.0), 0.0)
        assertEquals(-1.0, level(upstairs.copy(station = "elsewhere", matched = true), 101.0), 0.0)
        assertEquals(-1.0, level(upstairs, 102.0), 0.0)
        assertEquals(1.0, level(upstairs, 104.5), 0.0)
        assertEquals(0.0, level(IndoorLevel(scene.key, 0.0, matched = true), 105.0), 0.0)

        // What was looked at before the journey began does not hold its first step back.
        val fresh = LevelGuide()
        fresh.update(scene, null)
        assertFalse(fresh.pickByHand(null).byHand)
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

    private companion object {
        /** `Tone::Top` of the shared rules: what is on a wall. */
        const val TOP = 4

        const val SOLID =
            """
// Its floors, as tools/station3d_solid.py writes them.
(window.STATION3D_SOLID = window.STATION3D_SOLID || {})["_fixture"] = {"key":"_fixture","name":"Test station","built":"2026-11-21","attribution":["made up"],
"levels":[{"id":-1,"z":-5,"name":"Underpass"},{"id":0,"z":0,"name":"Platforms"},{"id":1,"z":6,"name":"Overpass"}],
"slabs":[{"level":0,"z":0,"rings":[[[-60,10],[60,10],[60,18],[-60,18]]]},{"level":0,"z":0,"rings":[[[-60,-18],[60,-18],[60,-10],[-60,-10]]]},{"level":-1,"z":-5,"rings":[[[-6,-30],[6,-30],[6,30],[-6,30]]]},{"level":1,"z":6,"rings":[[[40,-22],[54,-22],[54,22],[40,22]]]}],
"walls":[{"level":-1,"z":-5,"line":[[-6,-30],[-6,30]],"kind":"wall"}],
"rooms":[{"level":-1,"z":-5,"ring":[[6,-4],[12,-4],[12,4],[6,4]],"name":"Kiosk","kind":"shop","height":2.4}],
"pins":[{"level":-1,"z":-5,"x":9,"y":0,"name":"Kiosk","kind":"shop"}],
"connectors":[],"labels":[],"shell":[],
"tracks":[{"z":-1.1,"line":[[-80,22],[80,22]],"kind":"rail","level":0},{"z":-1.1,"line":[[-80,6],[80,6]],"kind":"rail","level":0},{"z":-1.1,"line":[[-80,-6],[80,-6]],"kind":"rail","level":0},{"z":-1.1,"line":[[-80,-22],[80,-22]],"kind":"rail","level":0}]};
"""
    }
}
