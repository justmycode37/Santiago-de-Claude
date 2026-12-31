package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationTrain.Coach
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The walk to your train ends at the best door of the coaches to board, at platform 8 of Bern. */
class StationDoorTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val prefs = StationRouter.Prefs(day = StationRouterTest.DAY)
    private val asked = StationPoint.Platform("8", UIC, "B")

    private fun coaches(vararg recommended: Int, closed: Boolean = false) =
        List(8) { i ->
            val mine = i in recommended
            Coach(i + 1, 2, listOf("ABCD".substring(i / 2, i / 2 + 1)), recommended = mine, closed = mine && closed)
        }

    private fun train(coaches: List<Coach>) =
        requireNotNull(StationTrain.layout(bern.model, "8", coaches, listOf("A", "B", "C", "D")))

    private fun beside(sector: String) = StationPoint.Platform("7", UIC, sector)

    private suspend fun StationViewState.settle(): StationRouter.Route {
        withTimeout(30_000) { while (routing) delay(5) }
        return requireNotNull(route)
    }

    private fun CoroutineScope.state(to: StationPoint, train: StationTrain.Layout? = null) =
        StationViewState("bern", this, beside("A"), to, prefs).also {
            it.loaded = bern
            it.train = train
            it.computeRoute()
        }

    /** The walk ends at the door that no other one to board by is nearer than. */
    private suspend fun assertAtBestDoor(s: StationViewState, start: StationPoint) {
        val way = s.settle()
        val m = bern.model
        val door = requireNotNull(StationTrain.doorway(s.train, way, null))
        val goal = s.to as StationPoint.Platform
        assertTrue(way.toAt && (door.spot - way.points.last().xy).length < 9.0)
        assertEquals(door.sector, goal.sector)
        val times =
            StationTrain.boardingDoors(s.train).map {
                val stop = StationRouter.Endpoint.Stop(StationRouter.StopRef(UIC, "8", it.sector, it.spot))
                requireNotNull(m.rules.route(StationViewState.endpoint(m, start, true), stop, prefs)).seconds
            }
        assertEquals(times.min(), way.seconds)
    }

    @Test
    fun theWalkGoesToTheBestDoorOnceTheTrainIsKnown() =
        runBlocking<Unit> {
            val s = state(asked)
            s.settle()
            assertEquals(asked, s.to)
            s.train = train(coaches(5, 6))
            assertTrue(s.goesToTrain)
            s.computeRoute()
            assertAtBestDoor(s, beside("A"))
            assertNotNull((s.to as StationPoint.Platform).spot)
        }

    @Test
    fun anotherStartOrOtherCoachesGetTheirOwnDoor() =
        runBlocking<Unit> {
            val s = state(asked, train(coaches(0, 7)))
            assertAtBestDoor(s, beside("A"))
            val first = s.to as StationPoint.Platform
            s.setEnds(beside("D"), s.to)
            assertAtBestDoor(s, beside("D"))
            val second = s.to as StationPoint.Platform
            assertEquals(listOf("A", "D"), listOf(first.sector, second.sector))
            // Without a coach to board it is the platform as it was asked for again.
            s.train = train(coaches())
            s.computeRoute()
            s.settle()
            assertEquals(asked, s.to)
        }

    @Test
    fun theSectorStaysWhereItWasChosenOrNoDoorCanBeReached() =
        runBlocking<Unit> {
            val chosen = asked.copy(chosen = true)
            val s = state(chosen, train(coaches(7)))
            assertEquals(listOf("B"), s.settle().toSectors)
            assertEquals(chosen, s.to)

            val closed = state(asked, train(coaches(7, closed = true)))
            assertEquals(listOf("B"), closed.settle().toSectors)
            assertEquals(asked, closed.to)

            val far = StationTrain.Door(XY(5000.0, 5000.0), XY(5000.0, 5002.0))
            assertNull(StationViewState.atDoor(bern.model, beside("A"), asked, listOf(far), prefs))
            val door = StationTrain.boardingDoors(train(coaches(7))).first()
            val other = StationPoint.Entrance("No such door")
            assertNull(StationViewState.atDoor(bern.model, other, asked, listOf(door), prefs))
            assertNull(StationViewState.atDoor(bern.model, beside("A"), other, listOf(door), prefs))
        }

    @Test
    fun theWayGoesFromDoorToDoorAsChosenForTheRide() =
        runBlocking<Unit> {
            val coaches = coaches(0, 7)
            val layout = train(coaches)
            // (not the nearest of the recommended coaches: the ride goes on from there)
            val on = layout.cars.first { it.index == 7 }.doors.last()
            val planned = StationTrain.Plan(StationTrain.Plan.End(7, on))
            val mine = StationTrain.boarded(bern.model, "8", coaches, listOf("A", "B", "C", "D"), planned)
            assertEquals(listOf(on), StationTrain.boardingDoors(mine))
            val s = state(asked, mine)
            s.settle()
            assertEquals(on.sector, (s.to as StationPoint.Platform).sector)

            val other = requireNotNull(StationTrain.layout(bern.model, "7", coaches(), listOf("A", "B", "C", "D")))
            val off = other.cars.first { it.index == 6 }.doors.first()
            s.arrive(Pair("7", off))
            assertTrue((s.settle().points.first().xy - off.spot).length < 9.0)
            assertEquals(off.sector, (s.from as StationPoint.Platform).sector)
            // Without that door the way starts where it was asked for again.
            s.arrive(null)
            s.settle()
            assertEquals(beside("A"), s.from)

            // A sector you chose stays, at both ends.
            val chosen = listOf(beside("A"), asked).map { it.copy(chosen = true) }
            s.setEnds(chosen[0], chosen[1])
            s.arrive(Pair("7", off))
            s.settle()
            assertEquals(chosen, listOf(s.from, s.to))
        }

    /** Without coaches the train is laid as the plan has it, and the way goes to the one door of it. */
    @Test
    fun aTrainOfUnknownCoachesIsBoardedByItsNearestDoor() {
        val names = listOf("A", "B")
        val door = requireNotNull(StationTrain.layout(bern.model, "8", null, names)).cars.first().doors.first()
        val plan = StationTrain.Plan(StationTrain.Plan.End(0, door), "sectors", StationTrain.Lay(names))
        val train = requireNotNull(StationTrain.boarded(bern.model, "8", emptyList(), emptyList(), plan))
        assertTrue(train.cars.all { it.coach == null })
        assertEquals(listOf(door), StationTrain.boardingDoors(train))
    }

    private companion object {
        const val UIC = "8507000"
        val bern by lazy {
            fun text(name: String) = File("../../../data/stations3d/$name").readText()
            val solid = StationScript.solid(text("bern.solid.js"))
            StationCatalog.Loaded(StationScript.model(text("bern.js"), solid = text("bern.solid.js")), solid)
        }
    }
}
