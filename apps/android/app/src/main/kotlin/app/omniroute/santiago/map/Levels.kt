package app.omniroute.santiago.map

import androidx.compose.runtime.Immutable
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.kante.stationIdOf
import app.omniroute.santiago.stations.translateStationLevelName
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Coord
import kante.v1.Leg
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Walk
import org.json.JSONArray
import org.json.JSONObject

/** What a floor is called in a list: by its platforms, which is what one looks for; else as the station calls it. */
internal data class LevelName(
    /** `platform`, `platforms`, `place` (a name of the station's) or `level` (its number). */
    val kind: String,
    val text: String,
) {
    /** [translate] resolves "Platform {1}", "Platforms {1}" and "Level {1}". */
    fun said(language: String, translate: (String, String) -> String): String =
        when (kind) {
            "platform" -> translate("Platform {1}", text)
            "platforms" -> translate("Platforms {1}", text)
            "level" -> translate("Level {1}", text)
            else -> translateStationLevelName(text, language) ?: text
        }
}

@Immutable
internal data class LevelPickerFloor(
    val id: Double,
    val tag: String,
    val name: LevelName,
)

/** What the level picker at the map's edge shows. */
@Immutable
internal data class LevelPickerState(
    val stationKey: String,
    val stationName: String,
    /** Whose survey it is made of. */
    val sources: List<String>,
    /** Uppermost floor first, matching the iPhone picker stack. */
    val floors: List<LevelPickerFloor>,
    /** The floor that is open, or null for "From above". */
    val selectedId: Double?,
    /** The floor where the traveller is on a followed journey, or null. */
    val hereId: Double?,
    /** True when [selectedId] was chosen by hand. */
    val byHand: Boolean,
    /** True when the picker's list is open. */
    val expanded: Boolean,
) {
    val selectedFloor: LevelPickerFloor?
        get() = selectedId?.let { sel -> floors.firstOrNull { it.id == sel } }
}

/**
 * The levels of the station the map is at. The map's engine decides which there are and which one is open, and draws it
 * (docs/map-engine.md, "Levels of a station"). This tells it what the traveller does and picks, and the picker what
 * there is.
 */
internal class Levels(
    private val update: (channel: String, json: String) -> Unit,
    private val onState: (LevelPickerState?) -> Unit,
) {
    private var state: LevelPickerState? = null
    private var follow: FollowState? = null
    private var play = JSONObject.NULL.toString()

    val isExpanded: Boolean
        get() = state?.expanded == true

    init {
        send("levels", "on", true)
        picked?.let { choose(it) }
    }

    private fun send(channel: String, key: String, value: Any) =
        update(channel, JSONObject().put(key, value).toString())

    /** What the engine says of them ([STATE]). */
    fun told(json: String) {
        val all = JSONObject(json)
        val station = all.optJSONObject("station")
        // (one that was picked before there was this map still waits for its station)
        if (station == null && state != null) picked = null
        val next = station?.let {
            val floors = it.getJSONArray("floors")
            val key = it.getString("key")
            LevelPickerState(
                stationKey = key,
                stationName = it.getString("name"),
                sources = it.getJSONArray("sources").run { List(length()) { i -> getString(i) } },
                floors =
                    List(floors.length()) { i ->
                        val floor = floors.getJSONObject(i)
                        val name = floor.getJSONObject("name")
                        LevelPickerFloor(
                            floor.getDouble("id"),
                            floor.getString("tag"),
                            LevelName(name.getString("kind"), name.getString("text")),
                        )
                    },
                selectedId = all.number("level"),
                hereId = all.number("here"),
                byHand = all.getBoolean("byHand"),
                expanded = isExpanded && state?.stationKey == key,
            )
        }
        if (next != null) picked = if (next.byHand) Picked(next.stationKey, next.selectedId) else null
        show(next)
    }

    private fun show(next: LevelPickerState?) {
        if (next == state) return
        state = next
        onState(next)
    }

    /** A floor was chosen in the picker (null: "From above"). */
    fun choose(floor: Double?) {
        val now = state ?: return
        show(now.copy(expanded = false))
        choose(Picked(now.stationKey, floor))
    }

    private fun choose(one: Picked) =
        send(
            "levels.choice",
            "choice",
            JSONObject().put("station", one.station).put("level", one.floor ?: JSONObject.NULL),
        )

    fun expand(on: Boolean) = show(state?.copy(expanded = on))

    /** The followed journey goes on, or there is another one or none. */
    fun follow(next: FollowState?) {
        if (next === follow) return
        follow = next
        val said = next?.let(::playOf) ?: JSONObject.NULL
        if (said.toString() == play) return
        play = said.toString()
        send("levels.play", "play", said)
    }

    /** The platform whose sign is at [at], as the engine found it there, and its number. */
    fun platform(hit: String, at: Coord): Pair<Place, String>? {
        val sign = JSONObject(hit)
        val station = stationIdOf(sign.getString("stop")) ?: return null
        val place =
            Place.newBuilder()
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setId(station)
                .setName(state?.stationName.orEmpty())
                .setPos(at)
        return place.build() to (if (sign.isNull("platform")) "" else sign.getString("platform"))
    }

    /** What was chosen by hand at a station, null for "From above". */
    private data class Picked(val station: String, val floor: Double?)

    companion object {
        const val STATE = "levels.state"
        const val SIGNS = "levels"

        /** Outlives the map: a change between day and night builds the whole screen anew. */
        private var picked: Picked? = null

        private fun JSONObject.number(key: String): Double? = if (isNull(key)) null else getDouble(key)

        /** What the traveller does at a station, wherever that is; null: nothing. */
        private fun playOf(follow: FollowState): JSONObject? {
            if (follow.arrived || follow.upcoming) return null
            val legs = follow.journey.legsList
            val leg = legs.getOrNull(follow.legIndex) ?: return null
            val play = JSONObject().put("step", "${follow.legIndex}").put("followed", true)
            if (leg.hasWalk()) {
                val way = wayOf(leg.walk)
                if (way.isEmpty()) return null
                val metres = way.zipWithNext(::metres).sum()
                return play.put("walk", walk(way, leg.walk)).put("metres", follow.legProgress.coerceIn(0f, 1f) * metres)
            }
            // (on the platform, before it comes; on the train there is nothing to look at but the way)
            if (!leg.hasRide() || follow.onBoard) return null
            val quay = leg.ride.from.quay
            if (!quay.pos.usable()) return null
            legs.getOrNull(follow.legIndex - 1)?.takeIf(Leg::hasWalk)?.let {
                play.put("walk", walk(wayOf(it.walk), it.walk))
            }
            val ride =
                JSONObject()
                    .put("mode", modeOf(leg.ride.line.mode))
                    .put("platform", quay.label)
                    .put("at", JSONArray().put(quay.pos.lon).put(quay.pos.lat))
            return play.put("ride", ride)
        }

        private fun wayOf(walk: Walk): List<Coord> =
            decodePath(walk.geometry).takeIf { it.size >= 2 && it.all(Coord::usable) }.orEmpty()

        private fun walk(way: List<Coord>, walk: Walk): JSONArray {
            if (way.isEmpty()) return JSONArray()
            val line = JSONArray(way.map { JSONArray().put(it.lon).put(it.lat) })
            val levels = walk.levelsList.map { if (it.hasLevel()) it.level.toDouble() else JSONObject.NULL }
            return JSONArray().put(JSONObject().put("line", line).put("levels", JSONArray(levels)))
        }

        /** The modes as the stations' models have them. */
        private fun modeOf(mode: Mode): String? =
            when (mode) {
                Mode.MODE_RAIL,
                Mode.MODE_METRO,
                Mode.MODE_RACK,
                Mode.MODE_FUNICULAR -> "train"
                Mode.MODE_TRAM -> "tram"
                Mode.MODE_BUS -> "bus"
                Mode.MODE_BOAT -> "boat"
                Mode.MODE_CABLEWAY -> "cable"
                else -> null
            }
    }
}
