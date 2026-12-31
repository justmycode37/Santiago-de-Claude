package app.omniroute.santiago.journeys

import app.omniroute.santiago.board.BoardDataSource
import app.omniroute.santiago.board.FormationCache
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationScript
import app.omniroute.santiago.stations.StationTrain
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.Coord
import kante.v1.DeparturesRequest
import kante.v1.Formation
import kante.v1.FormationRequest
import kante.v1.FormationVehicle
import kante.v1.FormationVehicleAt
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.StopCall
import kante.v1.TripRequest
import kante.v1.WalkKind
import kante.v1.WalkPoint
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The coach and the doors of a journey's trains: the rides of shared/fixtures/coach-plans.json, as in the other apps.
 */
class RidePlanTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    private fun JSONArray.objects() = List(length()) { getJSONObject(it) }

    private fun call(end: JSONObject, seq: Int, at: Int): StopCall {
        val number = end.getString("uic").takeLast(4)
        return StopCall.newBuilder()
            .setSeq(seq)
            .setQuay(
                Quay.newBuilder()
                    .setId("ch:1:sloid:$number:0:${end.getString("ref")}")
                    .setStationId("st:ch:1:sloid:$number")
                    .setLabel(end.getString("ref"))
                    .setSectors(end.getString("sectors")),
            )
            .setDep(T + at)
            .setAimedDep(T + at)
            .setArr(T + at)
            .setAimedArr(T + at)
            .build()
    }

    private fun train(number: String, at: Int, board: JSONObject, alight: JSONObject): Leg =
        ride(number, at, at + 3600) {
            setNumber(number)
            setLine(testLine(Mode.MODE_RAIL, "IC", "IC8", "Schweizerische Bundesbahnen SBB"))
            setFrom(call(board, 1, at)).setTo(call(alight, 9, at + 3600))
        }

    private fun JSONObject.place(): WalkPoint? =
        optJSONObject("walk")?.optJSONArray("position")?.let {
            WalkPoint.newBuilder().setPos(Coord.newBuilder().setLat(it.getDouble(0)).setLon(it.getDouble(1))).build()
        }

    /** As the engine plans it: a walk to the first train, one at each change and one from the last train. */
    private fun journey(rides: List<JSONObject>): Journey {
        val legs = mutableListOf<Leg>()
        rides.first().getJSONObject("board").place()?.let {
            legs += walk(0, 300, WalkKind.WALK_KIND_ACCESS) { setFrom(it) }
        }
        rides.forEachIndexed { i, r ->
            if (i > 0) legs += walk(i * 5000 - 600, 300)
            legs += train("${i + 1}", i * 5000 + 600, r.getJSONObject("board"), r.getJSONObject("alight"))
        }
        rides.last().getJSONObject("alight").place()?.let {
            legs += walk(rides.size * 5000, 300, WalkKind.WALK_KIND_EGRESS) { setTo(it) }
        }
        return trip("journey", *legs.toTypedArray())
    }

    private fun formation(train: JSONObject): Formation {
        val stops = train.getJSONArray("stops")
        val vehicles =
            train.getJSONArray("vehicles").objects().mapIndexed { i, v ->
                val sectors = v.getJSONArray("sectors")
                FormationVehicle.newBuilder()
                    .setPosition(i + 1)
                    .setNumber(i + 1)
                    .setEvn(v.getString("evn"))
                    .setLengthM(v.getDouble("length").toFloat())
                    .setSeatsFirst(v.getInt("first"))
                    .setSeatsSecond(v.getInt("second"))
                    .addAllStops(
                        List(stops.length()) {
                            FormationVehicleAt.newBuilder()
                                .setUic(stops.getString(it))
                                .setSectors(sectors.getString(it))
                                .build()
                        },
                    )
                    .build()
            }
        return Formation.newBuilder().addAllVehicles(vehicles).build()
    }

    private class Trains(override val localOnly: Boolean, val formations: List<Formation?>) : BoardDataSource {
        val asked = AtomicInteger()

        override suspend fun departures(request: DeparturesRequest) = error("not a board")

        override suspend fun getTrip(request: TripRequest) = error("not a trip")

        override suspend fun getFormation(request: FormationRequest): Formation {
            asked.incrementAndGet()
            return formations[request.train.toInt() - 1] ?: throw KanteException(5, "no such train")
        }
    }

    private fun assertSays(want: JSONObject?, plan: StationTrain.Plan?, what: String) {
        val end = plan?.end
        fun text(key: String) = want?.run { if (isNull(key)) null else getString(key) }
        assertEquals("$what: coach", want?.getInt("idx"), end?.index)
        assertEquals("$what: sector", text("sector"), end?.door?.sector)
        assertEquals("$what: nearest", text("nearest"), plan?.nearest)
    }

    @Test
    fun theSameRidesGetTheSameCoachesAndDoorsAsInTheOtherApps() =
        runBlocking<Unit> {
            val all = JSONObject(File("../../../shared/fixtures/coach-plans.json").readText())
            val trains = all.getJSONObject("trains")
            for (case in all.getJSONArray("cases").objects()) {
                val name = case.getString("name")
                val rides = case.getJSONArray("rides").objects()
                val formations = rides.map {
                    if (it.isNull("train")) null else formation(trains.getJSONObject(it.getString("train")))
                }
                val source = Trains(!case.getBoolean("public"), formations)
                val route = StationRouter.Prefs(wheelchair = case.getBoolean("wheelchair"), day = all.getString("day"))
                val journey = journey(rides)
                val legs = journey.parts().filterIsInstance<Part.Ride>().map { it.index }
                assertEquals(name, rides.size, legs.size)
                val cache = FormationCache()
                legs.forEachIndexed { i, leg ->
                    val row = journey.trainRow(leg, Companion::keyOf)
                    assertEquals(name, legs, row.map { it.part.index })
                    var plan: RidePlan? = null
                    planRide(
                        row,
                        leg,
                        source,
                        RidePrefs(route, case.getInt("class")),
                        Companion::model,
                        cache,
                        longArrayOf(),
                    ) { p, _ ->
                        plan = p
                    }
                    val want = case.getJSONArray("plans").getJSONObject(i)
                    assertSays(want.getJSONObject("board"), plan?.board, "$name, train ${i + 1} boarded")
                    assertSays(want.optJSONObject("alight"), plan?.alight, "$name, train ${i + 1} left")
                }
                if (source.localOnly) assertEquals("$name: nothing is asked for", 0, source.asked.get())
            }
        }

    private val here = JSONObject("""{"uic":"8507000","ref":"7","sectors":"A-D"}""")
    private val there = JSONObject("""{"uic":"8503000","ref":"8","sectors":"A-D"}""")

    private fun point(lat: Double) = WalkPoint.newBuilder().setPos(Coord.newBuilder().setLat(lat).setLon(7.44)).build()

    @Test
    fun aStayOnTheWayOrABusPartsTheRow() {
        val stay =
            trip(
                "stay",
                train("1", 0, here, there),
                walk(3600, 300, WalkKind.WALK_KIND_TO_VIA) { setTo(point(47.1)) },
                walk(9000, 300, WalkKind.WALK_KIND_FROM_VIA) { setFrom(point(47.2)) },
                train("2", 9600, there, here),
                walk(13200, 300, WalkKind.WALK_KIND_EGRESS) { setTo(point(47.3)) },
            )
        val (first, second) = listOf(0, 3).map { stay.trainRow(it, Companion::keyOf).single() }
        assertNull(first.board.walk)
        assertEquals(47.1, first.alight.walk?.position?.lat)
        assertEquals(47.2, second.board.walk?.position?.lat)
        assertEquals(47.3, second.alight.walk?.position?.lat)

        val bus =
            trip(
                "bus",
                train("1", 0, here, there),
                walk(3600, 300),
                ride("b", 4000, 5000) {
                    setLine(testLine(Mode.MODE_BUS, "B", "31"))
                    setFrom(call(there, 1, 4000)).setTo(call(there, 2, 5000))
                },
                walk(5000, 300),
                train("2", 9600, there, here),
            )
        assertEquals(listOf(0), bus.trainRow(0, Companion::keyOf).map { it.part.index })
        assertEquals("8", bus.trainRow(0, Companion::keyOf).single().alight.walk?.reference)
        assertEquals(emptyList<TrainRide>(), bus.trainRow(2, Companion::keyOf))
        assertEquals(listOf(4), bus.trainRow(4, Companion::keyOf).map { it.part.index })
    }

    private companion object {
        fun keyOf(quay: Quay) = mapOf("8507000" to "bern", "8503000" to "zurich")[quayUic(quay)]

        private val models = mutableMapOf<String, Station3D.Model>()

        fun model(key: String): Station3D.Model? =
            synchronized(models) {
                models.getOrPut(key) {
                    fun text(name: String) = File("../../../data/stations3d/$name").readText()
                    StationScript.model(text("$key.js"), solid = text("$key.solid.js"))
                }
            }
    }
}
