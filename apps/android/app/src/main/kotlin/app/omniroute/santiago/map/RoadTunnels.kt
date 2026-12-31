package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

internal data class TransportLine(val kind: String, val tunnel: Boolean, val points: List<Coord>)

private data class XY(val x: Double, val y: Double) {
    fun distance(other: XY) = hypot(x - other.x, y - other.y)
}

private class Segment(val owner: Int, val a: XY, b: XY) {
    val dx = b.x - a.x
    val dy = b.y - a.y
    private val squared = dx * dx + dy * dy

    fun squaredDistance(x: Double, y: Double): Double {
        val mx = x - a.x
        val my = y - a.y
        val t = ((mx * dx + my * dy) / squared).coerceIn(0.0, 1.0)
        val u = mx - t * dx
        val v = my - t * dy
        return u * u + v * v
    }
}

/** Bucket segments once per settled viewport. A long Alpine tunnel may span hundreds of cells. */
private class SegmentGrid {
    private val buckets = HashMap<Long, ArrayList<Segment>>()

    private fun cell(n: Double) = floor(n / 50.0).toInt()

    // A Long hashes to its two halves xor-ed, so cells along a diagonal would all collide without the odd factor.
    private fun key(x: Int, y: Int) = (x * -0x61c88647).toLong() shl 32 or (y.toLong() and 0xffffffffL)

    fun add(index: Int, line: List<XY>) {
        for (i in 1 until line.size) {
            val a = line[i - 1]
            val b = line[i]
            if (a == b) continue
            val segment = Segment(index, a, b)
            val n = max(1, ceil(max(abs(segment.dx), abs(segment.dy)) / 50).toInt())
            var x = cell(a.x)
            var y = cell(a.y)
            // Walk along the line. Indexing its entire bounding rectangle would use O(n²) cells.
            for (j in 1..n) {
                val x1 = cell(a.x + segment.dx * j / n)
                val y1 = cell(a.y + segment.dy * j / n)
                for (u in min(x, x1)..max(x, x1)) for (v in min(y, y1)..max(y, y1)) {
                    val list = buckets.getOrPut(key(u, v)) { ArrayList() }
                    if (list.lastOrNull() !== segment) list.add(segment)
                }
                x = x1
                y = y1
            }
        }
    }

    inline fun near(x: Double, y: Double, radius: Double, accept: (Segment) -> Unit) {
        for (u in cell(x - radius)..cell(x + radius)) for (v in cell(y - radius)..cell(y + radius)) {
            val list = buckets[key(u, v)] ?: continue
            for (i in list.indices) accept(list[i])
        }
    }
}

private class Road(val path: List<XY>, val minor: Boolean)

/**
 * The mouths of the road tunnels among [lines], the swisstopo transportation lines that are drawn on the screen: merges
 * what tiles cut, drops short underpasses, and keeps station stairs out.
 */
internal fun roadTunnelMouths(box: BBox, lines: List<TransportLine>): List<Coord> {
    val lon = (box.southWest.lon + box.northEast.lon) / 2
    val lat = (box.southWest.lat + box.northEast.lat) / 2
    val kx = 111_195 * cos(Math.toRadians(lat))
    val ky = 111_195.0
    val halfWidth = (box.northEast.lon - lon) * kx
    val halfHeight = (box.northEast.lat - lat) * ky
    val openTracks = SegmentGrid()
    val roads = ArrayList<Road>()
    val seen = HashSet<TransportLine>()
    for (line in lines) {
        if (line.points.size < 2) continue
        val a = line.points.first()
        val b = line.points.last()
        val reverse = a.latE7 > b.latE7 || a.latE7 == b.latE7 && a.lonE7 > b.lonE7
        if (!seen.add(if (reverse) line.copy(points = line.points.asReversed()) else line)) continue
        val points = line.points.map { XY((it.lon - lon) * kx, (it.lat - lat) * ky) }
        when (line.kind) {
            "rail" -> if (!line.tunnel) openTracks.add(-1, points)
            "motorway",
            "trunk",
            "primary",
            "secondary",
            "tertiary",
            "minor" -> if (line.tunnel) roads.add(Road(points, line.kind == "minor"))
        }
    }
    val grid = SegmentGrid()
    val parents = IntArray(roads.size) { it }
    fun root(i: Int): Int {
        var n = i
        while (n != parents[n]) {
            parents[n] = parents[parents[n]]
            n = parents[n]
        }
        return n
    }
    for ((i, road) in roads.withIndex()) grid.add(i, road.path)
    val free = ArrayList<Pair<Int, XY>>()
    for ((i, road) in roads.withIndex()) {
        for (p in listOf(road.path.first(), road.path.last())) {
            var joined = false
            grid.near(p.x, p.y, 3.0) {
                if (it.owner != i && it.squaredDistance(p.x, p.y) <= 9) {
                    joined = true
                    parents[root(i)] = root(it.owner)
                }
            }
            if (!joined) free.add(i to p)
        }
    }
    val lengths = DoubleArray(roads.size)
    for ((i, road) in roads.withIndex()) {
        val k = root(i)
        for (j in 1 until road.path.size) lengths[k] += road.path[j - 1].distance(road.path[j])
    }
    val result = ArrayList<Coord>()
    for ((i, p) in free) {
        if (lengths[root(i)] < (if (roads[i].minor) 150 else 40)) continue
        if (abs(p.x) >= halfWidth * 0.94 || abs(p.y) >= halfHeight * 0.94) continue
        var platform = false
        openTracks.near(p.x, p.y, 8.0) { if (it.squaredDistance(p.x, p.y) < 64) platform = true }
        if (!platform) result.add(coord(lat + p.y / ky, lon + p.x / kx))
    }
    return result
}
