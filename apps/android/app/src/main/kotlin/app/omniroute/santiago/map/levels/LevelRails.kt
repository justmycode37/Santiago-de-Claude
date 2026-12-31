package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import kante.v1.Mode
import org.json.JSONArray
import org.json.JSONObject

/** Result of testing a live vehicle against an open station level. */
internal sealed interface VehicleLevelSight {
    /** Vehicle is outside the open station's region: draw normally. */
    data object Outside : VehicleLevelSight

    /** Vehicle belongs to the currently open level: draw clearly (not tunnel-faded) at [baseZ] metres. */
    data class Show(val baseZ: Double) : VehicleLevelSight

    /** Vehicle is in the open station's region on a different floor: hide from drawing and taps. */
    data object Hide : VehicleLevelSight
}

/** The model stays in Rust. Only the sampled renderer positions and the current cut are sent while drawing. */
internal class LevelRails
private constructor(
    private val model: Station3D.Model,
    private val open: () -> Long?,
) {
    @Volatile private var id = open()

    fun classify(
        activeFloorId: Double,
        activeZ: Double,
        activeField: LevelField,
        tilted: Boolean,
        mode: Mode,
        coordsLatLon: DoubleArray,
        coordCount: Int,
        onTunnel: Boolean,
        platformRef: String? = null,
    ): VehicleLevelSight {
        if (coordCount <= 0) return VehicleLevelSight.Outside
        val points = JSONArray()
        var inside = false
        fun sample(i: Int) {
            val p = model.toLocal(coordsLatLon[2 * i], coordsLatLon[2 * i + 1])
            if (!p.x.isFinite() || !p.y.isFinite()) return
            points.put(JSONArray().put(p.x).put(p.y))
            inside = inside || activeField.contains(p.x, p.y, padM = BESIDE_M)
        }
        sample(0)
        if (coordCount > 2) sample(coordCount / 2)
        if (coordCount > 1) sample(coordCount - 1)
        val platform = StationIdentity.key(platformRef)
        fun sight(handle: Long): Int? {
            val input =
                JSONArray()
                    .put(handle)
                    .put(activeFloorId)
                    .put(activeZ)
                    .put(if (mode == Mode.UNRECOGNIZED) 0 else mode.number)
                    .put(onTunnel)
                    .put(inside)
                    .put(platform)
                    .put(points)
            return (Rules.ask(RuleName.RAILWAY, JSONObject().put("sight", input)) as? Number)?.toInt()
        }
        val answer = id?.let(::sight) ?: open()?.also { id = it }?.let(::sight)
        return when (answer) {
            1 -> VehicleLevelSight.Show(if (tilted) activeZ else 0.0)
            0 -> VehicleLevelSight.Hide
            else -> VehicleLevelSight.Outside
        }
    }

    companion object {
        /** So far beside a level a vehicle still counts to it, metres. */
        private const val BESIDE_M = 5.0

        fun build(
            model: Station3D.Model,
            solid: StationSolid,
            floors: List<LevelFloor>,
            regionBounds: DoubleArray,
        ): LevelRails =
            LevelRails(model) {
                fun track(level: Double, line: List<XY>): JSONArray {
                    val pts = JSONArray()
                    for (p in line) pts.put(JSONArray().put(p.x).put(p.y))
                    val z = floors.firstOrNull { it.id == level }?.z ?: model.z(level)
                    return JSONArray().put(level).put(z).put(pts)
                }
                val tracks = JSONArray()
                for (t in model.tracks) tracks.put(track(t.level, t.line))
                val fallback = JSONArray()
                if (model.tracks.none { it.line.size >= 2 }) {
                    for (t in solid.tracks) fallback.put(track(t.level, t.line))
                }
                val platforms = JSONArray()
                val surface = JSONArray()
                fun platform(ref: String, level: Double) {
                    platforms.put(JSONArray().put(StationIdentity.key(ref)).put(level))
                }
                for (s in model.stops) {
                    if (s.isTrain) platform(s.ref, s.level) else surface.put(s.level)
                }
                for (area in model.areas) {
                    if (area.kind == Station3D.AreaKind.PLATFORM) {
                        for (ref in area.refs) platform(ref, area.level)
                    }
                }
                val station =
                    JSONObject()
                        .put("bounds", JSONArray(regionBounds.toList()))
                        .put("offered", JSONArray(floors.map { it.id }))
                        .put("tracks", tracks)
                        .put("fallback", fallback)
                        .put("platforms", platforms)
                        .put("surface", surface)
                (Rules.ask(RuleName.RAILWAY, JSONObject().put("station", station)) as? Number)?.toLong()
            }
    }
}
