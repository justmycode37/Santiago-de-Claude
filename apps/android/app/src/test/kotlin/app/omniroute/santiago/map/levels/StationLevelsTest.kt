package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationFixture
import app.omniroute.santiago.stations.StationGeometryUnavailable
import app.omniroute.santiago.stations.StationScript
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.transfers.encodePath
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
        fun look(level: Double, vararg at: XY, marked: Boolean = false) =
            ActiveLevelFilter(scene, scene.floor(level)!!, tilted = true).let { open ->
                val cars = at.map { p ->
                    val (rear, front) = listOf(XY(p.x - 1, p.y), XY(p.x + 1, p.y)).map(model::toLatLng)
                    coord(rear.first, rear.second) to coord(front.first, front.second)
                }
                open.look(cars, at.map { false }, marked)!!
            }

        // A train on track 1, which is on the ground: whole on its own level, gone where the underpass is open. Each
        // coach is there or not by itself.
        val track = XY(0.0, 22.0)
        val here = look(0.0, track)
        assertTrue(here.standsHere)
        assertEquals(1.0, here.badge, 0.0)
        assertEquals(listOf(false) to listOf(true), here.hidden to here.clear)
        val over = look(-1.0, track)
        assertFalse(over.standsHere)
        assertEquals(0.0, over.badge, 1e-3)
        assertEquals(listOf(true) to listOf(false), over.hidden to over.clear)
        assertEquals(listOf(true, false), look(-1.0, track, XY(0.0, 58.0)).hidden)
        assertEquals("the badge of the one that is followed stays", 1.0, look(-1.0, track, marked = true).badge, 0.0)

        assertEquals(scene.floor(-1.0)!!.z, ActiveLevelFilter(scene, scene.floor(-1.0)!!, tilted = true).height, 0.0)
        assertEquals(0.0, ActiveLevelFilter(scene, scene.floor(-1.0)!!, tilted = false).height, 0.0)
        // The rules keep the last few stations: the one that is asked again is given to them anew.
        repeat(5) {
            LevelScene.build(model, solid)!!.sight.look(0, listOf(LevelCoach(track, track, false)), marked = false)
        }
        assertTrue(look(0.0, track).standsHere)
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
        // From the underpass up to platform 1.
        val way =
            listOf(XY(0.0, -25.0), XY(0.0, 0.0), XY(10.0, 14.0)).map(model::toLatLng).map { coord(it.first, it.second) }
        val walk =
            Walk.newBuilder()
                .setGeometry(encodePath(way))
                .addAllLevels(listOf(-1f, -1f, 0f).map { Floor.newBuilder().setLevel(it).build() })
        val quay = Quay.newBuilder().setLabel("1").setPos(coord(model.origin.y, model.origin.x))
        val ride =
            RideLeg.newBuilder()
                .setLine(Line.newBuilder().setMode(Mode.MODE_RAIL).setName("IC 1"))
                .setFrom(StopCall.newBuilder().setQuay(quay))
        val journey =
            Journey.newBuilder().addLegs(Leg.newBuilder().setWalk(walk)).addLegs(Leg.newBuilder().setRide(ride)).build()
        fun walking(progress: Float) = FollowState(journey, 0, way.first(), null, legProgress = progress)
        fun riding(onBoard: Boolean) = FollowState(journey, 1, way.last(), null, onBoard = onBoard)

        val guide = LevelGuide()
        assertEquals(LevelGuide.Decision(-1.0, -1.0, byHand = false), guide.update(scene, walking(0.05f)))
        // Another floor picked by hand stays on the same step; the one they are on is automatic again.
        guide.pickByHand(1.0)
        assertEquals(LevelGuide.Decision(-1.0, 1.0, byHand = true), guide.update(scene, walking(0.1f)))
        guide.pickByHand(-1.0)
        assertEquals(LevelGuide.Decision(-1.0, -1.0, byHand = false), guide.update(scene, walking(0.1f)))
        assertEquals(0.0, guide.update(scene, riding(onBoard = false)).chosen!!, 0.0)
        assertEquals(LevelGuide.Decision(null, null, byHand = false), guide.update(scene, riding(onBoard = true)))

        // What the phone knows of the level counts more than the walk, unless it is of another station.
        val sensing = LevelGuide()
        fun level(station: String, matched: Boolean, nowS: Double) =
            sensing.update(scene, walking(0.05f), IndoorLevel(station, 1.0, matched), nowS).here!!
        assertEquals(-1.0, level("elsewhere", true, 101.0), 0.0)
        assertEquals("not at once", -1.0, level(scene.key, false, 102.0), 0.0)
        assertEquals(1.0, level(scene.key, false, 104.5), 0.0)
        sensing.reset()
        assertEquals("matched to the ways there: at once", 1.0, level(scene.key, true, 105.0), 0.0)
    }

    private companion object {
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
