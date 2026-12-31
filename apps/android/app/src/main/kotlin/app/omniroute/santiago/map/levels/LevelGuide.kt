package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.kante.uicOf
import app.omniroute.santiago.map.usable
import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Coord
import kante.v1.Leg
import kante.v1.Walk
import kotlin.math.hypot
import org.json.JSONArray
import org.json.JSONObject

/**
 * Which level of a station the map shows: by itself, where the traveller is or is about to be, or by hand. The shared
 * rules decide (docs/shared-logic.md, "The level map"); this tells them what the followed journey does at the station.
 */
internal class LevelGuide {
    data class Decision(
        /** The floor the traveller is on; null: they are not at the station. */
        val here: Double?,
        /** The floor to be shown; null: the station from above. */
        val chosen: Double?,
        /** True when [chosen] was picked by hand. */
        val byHand: Boolean,
    )

    private var station: String? = null
    private var state = ""
    private var shown = NONE
    private var lastWalk: WalkHere? = null

    /** The user tapped a floor (null: "From above"). The one the map would show anyway: it goes by itself again. */
    fun pickByHand(floorId: Double?): Decision {
        take(LevelRules.ask("choose", JSONObject().put("state", state).put("level", floorId)))
        return shown
    }

    /** The map has left the station. */
    fun reset() {
        station = null
        state = ""
        shown = NONE
        lastWalk = null
    }

    /** [indoor]: the level the phone knows the traveller to be on; null: nobody knows, or not at this station. */
    fun update(
        scene: LevelScene,
        follow: FollowState?,
        indoor: IndoorLevel? = null,
        nowS: Double = System.nanoTime() / 1e9,
    ): Decision {
        if (station != scene.key) {
            reset()
            station = scene.key
        }
        val known = indoor?.takeIf { it.station == scene.key }
        val question =
            JSONObject()
                .put("state", state)
                .put("indoor", known?.level)
                .put("matched", known?.matched == true)
                .put("now", nowS)
                .put("floors", JSONArray(scene.floors.map { it.id }))
                .put("play", follow?.let { playOf(scene, it) } ?: JSONObject.NULL)
        take(LevelRules.ask("go", question))
        return shown
    }

    private fun take(answer: Any?) {
        val new = answer as? JSONObject ?: return
        state = new.getString("state")
        shown = Decision(new.number("here"), new.number("level"), new.getBoolean("byHand"))
    }

    /** What the traveller does at the station now; null: nothing. */
    private fun playOf(scene: LevelScene, follow: FollowState): JSONObject? {
        if (follow.arrived || follow.upcoming) return null
        val legs = follow.journey.legsList
        val leg = legs.getOrNull(follow.legIndex) ?: return null
        val play = JSONObject().put("step", "${follow.legIndex}").put("followed", true)
        if (leg.hasWalk()) {
            val walk = walkOf(scene, leg.walk) ?: return null
            return play.put("walk", walk.here).put("metres", follow.legProgress.coerceIn(0f, 1f) * walk.metres)
        }
        // (on the platform, before it comes; on the train there is nothing to look at but the way)
        if (!leg.hasRide() || follow.onBoard) return null
        val quay = leg.ride.from.quay
        if (!quay.pos.usable()) return null
        if (uicOf(quay.stationId) !in scene.uics && !scene.holds(quay.pos)) return null
        val walked = legs.getOrNull(follow.legIndex - 1)?.takeIf(Leg::hasWalk)
        val end = walked?.let { walkOf(scene, it.walk) }?.here?.number("end")
        val level = scene.boarding(leg.ride.line.mode, quay.label, quay.pos, end) ?: return null
        return play.put("level", level)
    }

    /** The walk as it lies in the station, worked out once: a position comes every second. */
    private class WalkHere(val scene: LevelScene, val walk: Walk, val here: JSONObject?, val metres: Double)

    private fun walkOf(scene: LevelScene, walk: Walk): WalkHere? {
        val known = lastWalk?.takeIf { it.scene === scene && it.walk === walk }
        val way = known ?: read(scene, walk).also { lastWalk = it }
        return way.takeIf { it.here != null }
    }

    private fun read(scene: LevelScene, walk: Walk): WalkHere {
        val line =
            decodePath(walk.geometry)
                .takeIf { it.size >= 2 && it.all(Coord::usable) }
                .orEmpty()
                .map { scene.model.toLocal(it.lat, it.lon) }
        val levels = walk.levelsList.map { if (it.hasLevel()) it.level.toDouble() else null }
        val here = if (line.isEmpty()) null else scene.walk(line, levels)
        return WalkHere(scene, walk, here, line.zipWithNext(::metres).sum())
    }

    private fun metres(a: XY, b: XY) = hypot(b.x - a.x, b.y - a.y)

    private companion object {
        val NONE = Decision(here = null, chosen = null, byHand = false)
    }
}
