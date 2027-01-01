package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.transfers.encodePath
import kante.v1.Floor
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The levels of a station between the map's engine, which has tests of its own, and the picker. */
class LevelsTest {
    @get:org.junit.Rule val rules = SharedRules.use()

    private val said = mutableListOf<Pair<String, String>>()
    private var shown: LevelPickerState? = null

    private fun levels() = Levels({ channel, json -> said += channel to json }) { shown = it }

    private fun last(channel: String) = said.last { it.first == channel }.second

    private fun choice() =
        JSONObject(last("levels.choice")).getJSONObject("choice").let {
            it.getString("station") to if (it.isNull("level")) null else it.getDouble("level")
        }

    private fun Levels.at(station: String?, level: Double? = null, byHand: Boolean = false) {
        val floors =
            """[{"id":1,"tag":"1","name":{"kind":"platforms","text":"1–4"}},""" +
                """{"id":-1,"tag":"−1","name":{"kind":"place","text":"Underpass"}}]"""
        val own = station?.let {
            """{"key":"$it","name":"Olten","sources":["© swisstopo","data.sbb.ch"],"floors":$floors}"""
        }
        told("""{"station":$own,"level":$level,"here":null,"byHand":$byHand,"none":[],"coming":null}""")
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
    fun thePickerShowsWhatTheEngineSaysAndStaysOpenMeanwhile() {
        val levels = levels()
        assertEquals("""{"on":true}""", last("levels"))
        levels.at("olten")
        assertEquals(listOf(1.0, -1.0), shown!!.floors.map { it.id })
        assertNull(shown!!.selectedFloor)
        // The map names whose survey it is, beside those it always names.
        assertEquals(listOf("data.sbb.ch"), shown.credits())
        levels.expand(true)
        levels.at("olten", level = -1.0)
        assertEquals(true to "−1", shown!!.expanded to shown!!.selectedFloor!!.tag)
        levels.choose(1.0)
        assertEquals(false, shown!!.expanded)
        assertEquals("olten" to 1.0, choice())
        levels.choose(null)
        assertEquals("olten" to null, choice())
        levels.at(null)
        assertNull(shown)
    }

    @Test
    fun aFloorPickedByHandIsOpenOnTheNextMapUntilTheStationIsLeft() {
        levels().at("olten", level = -1.0, byHand = true)
        said.clear()
        val next = levels()
        assertEquals("olten" to -1.0, choice())
        next.at(null)
        next.at("olten", level = -1.0, byHand = true)
        next.at(null)
        said.clear()
        levels()
        assertEquals(listOf("levels"), said.map { it.first })
    }

    @Test
    fun theEngineIsToldWhatTheTravellerDoes() {
        val way = listOf(coord(47.35, 7.9), coord(47.351, 7.9))
        val walk =
            Walk.newBuilder()
                .setGeometry(encodePath(way))
                .addAllLevels(listOf(Floor.newBuilder().setLevel(-1f).build(), Floor.getDefaultInstance()))
        val quay = Quay.newBuilder().setLabel("7").setPos(way.last())
        val ride =
            RideLeg.newBuilder()
                .setLine(Line.newBuilder().setMode(Mode.MODE_RACK))
                .setFrom(StopCall.newBuilder().setQuay(quay))
        val journey =
            Journey.newBuilder().addLegs(Leg.newBuilder().setWalk(walk)).addLegs(Leg.newBuilder().setRide(ride)).build()
        val levels = levels()
        fun play(follow: FollowState?): JSONObject? {
            levels.follow(follow)
            return JSONObject(last("levels.play")).optJSONObject("play")
        }
        val walking = play(FollowState(journey, 0, null, null, legProgress = 0.5f))!!
        assertEquals("0", walking.getString("step"))
        assertEquals(55.6, walking.getDouble("metres"), 0.5)
        val part = """[{"line":[[7.9,47.35],[7.9,47.351]],"levels":[-1,null]}]"""
        assertEquals(part, walking.getJSONArray("walk").toString())
        val waiting = play(FollowState(journey, 1, null, null))!!
        assertEquals(part, waiting.getJSONArray("walk").toString())
        val boards = waiting.getJSONObject("ride")
        assertEquals(listOf("train", "7", "[7.9,47.351]"), listOf("mode", "platform", "at").map { "${boards[it]}" })
        assertNull(play(FollowState(journey, 1, null, null, onBoard = true)))
        assertEquals(3, said.count { it.first == "levels.play" })
        levels.follow(null)
        assertEquals("nothing is nothing", 3, said.count { it.first == "levels.play" })
    }

    @Test
    fun aPlatformsSignIsThatPlatform() {
        val levels = levels()
        levels.at("olten")
        val at = coord(47.35, 7.9)
        val (station, ref) = levels.platform("""{"stop":"8500218","platform":"7"}""", at)!!
        assertEquals(listOf("Olten", "7", at), listOf(station.name, ref, station.pos))
        assertEquals("", levels.platform("""{"stop":"8500218","platform":null}""", at)!!.second)
    }
}
