package app.omniroute.santiago.stations

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * The companion for the 3D view (`stations3d/<key>.solid.js`): the station as one building at true heights — floor
 * slabs with the wells cut out, walls, rooms, shop pins, stairs, escalators and lifts. Every `z` is metres above level
 * 0 (not a level number).
 */
data class StationSolid(
    val key: String,
    val name: String,
    val levels: List<Station3D.Level>,
    val slabs: List<Slab>,
    val walls: List<Wall>,
    val rooms: List<Room>,
    val pins: List<Pin>,
    val connectors: List<Connector>,
    val tracks: List<Track>,
    val labels: List<Label>,
    val shell: List<Shell>,
    val attribution: List<String>,
    /** The floors one can look at, the lowest first. */
    val offered: List<Double> = emptyList(),
    /** Platform-to-track-bed distance in metres, by level (where it is not the usual 1.1 m). */
    val trackBedDepths: Map<Double, Double> = emptyMap(),
    /** The cadastral survey's layer, where the canton publishes it (first person). */
    val av: Av? = null,
) {
    /** rings[0] is the outline, the others are holes (wells, pillars). */
    data class Slab(val level: Double, val z: Double, val rings: List<List<XY>>)

    /** "wall": an indoor wall; "edge": the kerb at the edge of a floor; "rail": the railing round a well. */
    data class Wall(val level: Double, val z: Double, val line: List<XY>, val kind: String)

    data class Room(
        val level: Double,
        val z: Double,
        val ring: List<XY>,
        val name: String,
        val kind: String,
        val height: Double,
    )

    data class Pin(val level: Double, val z: Double, val x: Double, val y: Double, val name: String, val kind: String)

    /** A point with its height in metres. */
    data class P3(val x: Double, val y: Double, val z: Double)

    /** Stairs, escalators and ramps (`pts`), lifts (`xy`, `zs`: the floors' heights). */
    data class Connector(
        val kind: String,
        val pts: List<P3>,
        val width: Double,
        val dir: String?,
        val levels: List<Double>,
        val steep: Boolean,
        val steps: Int?,
        val xy: XY?,
        val zs: List<Double>,
    )

    /** `z`: the height of the track bed; `level`: the floor of its platforms. */
    data class Track(val z: Double, val line: List<XY>, val kind: String?, val level: Double = 0.0)

    /** "platform", "place", "sector", "entrance", "room". */
    data class Label(val kind: String, val text: String, val x: Double, val y: Double, val z: Double, val ref: String?)

    data class Shell(
        val kind: String,
        val ring: List<XY>,
        val base: Double,
        val top: Double,
        val name: String,
        val holes: List<List<XY>> = emptyList(),
    )

    /**
     * The cadastral survey (Amtliche Vermessung, tools/station3d_av.py): walls it measured below ground, the floor
     * between such a wall and a floor's edge, pillars (`top`: metres over level 0, up to the canopy over it) and the
     * canopies over the platforms (`top`: metres over level 0).
     */
    data class Av(
        val walls: List<AvLine>,
        val fills: List<AvRing>,
        val pillars: List<AvRing>,
        val canopies: List<AvRing>,
    )

    data class AvLine(val level: Double, val line: List<XY>)

    data class AvRing(val level: Double, val ring: List<XY>, val top: Double? = null)

    /** The extent of the floors (or tracks/labels when a layout has no slabs): minX, minY, maxX, maxY, minZ, maxZ. */
    val bounds: DoubleArray by lazy {
        var x0 = Double.POSITIVE_INFINITY
        var y0 = Double.POSITIVE_INFINITY
        var x1 = Double.NEGATIVE_INFINITY
        var y1 = Double.NEGATIVE_INFINITY
        var z0 = Double.POSITIVE_INFINITY
        var z1 = Double.NEGATIVE_INFINITY
        for (s in slabs) {
            for (p in s.rings.firstOrNull().orEmpty()) {
                x0 = min(x0, p.x)
                x1 = max(x1, p.x)
                y0 = min(y0, p.y)
                y1 = max(y1, p.y)
            }
            z0 = min(z0, s.z)
            z1 = max(z1, s.z)
        }
        if (!x0.isFinite()) {
            for (t in tracks) {
                for (p in t.line) {
                    x0 = min(x0, p.x)
                    x1 = max(x1, p.x)
                    y0 = min(y0, p.y)
                    y1 = max(y1, p.y)
                }
                if (t.line.isNotEmpty()) {
                    z0 = min(z0, t.z)
                    z1 = max(z1, t.z)
                }
            }
            for (l in labels) {
                x0 = min(x0, l.x)
                x1 = max(x1, l.x)
                y0 = min(y0, l.y)
                y1 = max(y1, l.y)
                z0 = min(z0, l.z)
                z1 = max(z1, l.z)
            }
        }
        if (!x0.isFinite()) doubleArrayOf(-100.0, -100.0, 100.0, 100.0, 0.0, 0.0)
        else doubleArrayOf(x0, y0, x1, y1, z0, z1)
    }
}
