package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Mode
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

internal fun Mode.onRails() =
    when (this) {
        Mode.MODE_RAIL,
        Mode.MODE_RACK,
        Mode.MODE_METRO,
        Mode.MODE_TRAM,
        Mode.MODE_FUNICULAR -> true
        else -> false
    }

internal data class TransportLine(val kind: String, val tunnel: Boolean, val points: List<Coord>)

private data class XY(val x: Double, val y: Double) {
    fun distance(other: XY) = hypot(x - other.x, y - other.y)
}

private class Segment(val owner: Int, val a: XY, b: XY, val tunnel: Boolean, val rail: Boolean) {
    val dx = b.x - a.x
    val dy = b.y - a.y
    val squared = dx * dx + dy * dy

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

    fun add(index: Int, line: List<XY>, tunnel: Boolean, rail: Boolean) {
        for (i in 1 until line.size) {
            val a = line[i - 1]
            val b = line[i]
            if (a == b) continue
            val segment = Segment(index, a, b, tunnel, rail)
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

/**
 * A local, read-only index of the swisstopo transportation lines already drawn on the screen. The vector layer provides
 * horizontal tunnel geometry. It carries no evidence of depth.
 */
internal class TunnelNetwork(box: BBox, zoom: Double, lines: List<TransportLine>) {
    private val lon = (box.southWest.lon + box.northEast.lon) / 2
    private val lat = (box.southWest.lat + box.northEast.lat) / 2
    private val kx = 111_195 * cos(Math.toRadians(lat))
    private val ky = 111_195.0
    private val halfWidth = (box.northEast.lon - lon) * kx
    private val halfHeight = (box.northEast.lat - lat) * ky

    private fun project(p: Coord) = XY((p.lon - lon) * kx, (p.lat - lat) * ky)

    private fun unproject(p: XY) = coord(lat + p.y / ky, lon + p.x / kx)

    private val tracks = SegmentGrid()
    val hasRailTunnels: Boolean
    val roads: List<Coord>
    // Swiss tiles generalise track centre lines below z14.
    private val snap =
        when {
            zoom >= 14 -> 4.0
            zoom >= 13 -> 8.0
            zoom >= 12 -> 15.0
            else -> 30.0
        }

    private class Road(val path: List<XY>, val minor: Boolean)

    init {
        val tunnels = ArrayList<Road>()
        var below = false
        val seen = HashSet<TransportLine>()
        for (line in lines) {
            if (line.points.size < 2) continue
            val a = line.points.first()
            val b = line.points.last()
            val reverse = a.latE7 > b.latE7 || a.latE7 == b.latE7 && a.lonE7 > b.lonE7
            if (!seen.add(if (reverse) line.copy(points = line.points.asReversed()) else line)) continue
            val points = line.points.map(::project)
            when (line.kind) {
                "rail",
                "transit" -> {
                    if (line.tunnel) below = true
                    tracks.add(-1, points, line.tunnel, line.kind == "rail")
                }
                "motorway",
                "trunk",
                "primary",
                "secondary",
                "tertiary",
                "minor" -> if (line.tunnel && zoom >= 14) tunnels.add(Road(points, line.kind == "minor"))
            }
        }
        hasRailTunnels = below
        roads = if (tunnels.isEmpty()) emptyList() else roadPortals(tunnels)
    }

    /** Merge tile cuts, drop short underpasses, and keep station stairs out of the road layer. */
    private fun roadPortals(lines: List<Road>): List<Coord> {
        val grid = SegmentGrid()
        val parents = IntArray(lines.size) { it }
        fun root(i: Int): Int {
            var n = i
            while (n != parents[n]) {
                parents[n] = parents[parents[n]]
                n = parents[n]
            }
            return n
        }
        for ((i, road) in lines.withIndex()) grid.add(i, road.path, tunnel = true, rail = false)
        val free = ArrayList<Pair<Int, XY>>()
        for ((i, road) in lines.withIndex()) {
            val line = road.path
            for (p in listOf(line.first(), line.last())) {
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
        val lengths = DoubleArray(lines.size)
        for ((i, road) in lines.withIndex()) {
            val k = root(i)
            for (j in 1 until road.path.size) lengths[k] += road.path[j - 1].distance(road.path[j])
        }
        val result = ArrayList<Coord>()
        for ((i, p) in free) {
            if (lengths[root(i)] < (if (lines[i].minor) 150 else 40)) continue
            if (abs(p.x) >= halfWidth * 0.94 || abs(p.y) >= halfHeight * 0.94) continue
            var platform = false
            tracks.near(p.x, p.y, 8.0) {
                if (it.rail && !it.tunnel && it.squaredDistance(p.x, p.y) < 64) platform = true
            }
            if (!platform) result.add(unproject(p))
        }
        return result
    }

    /** A crossing alone is insufficient. Prefer the closer, parallel track and reject ties. */
    private fun under(x: Double, y: Double, ux: Double, uy: Double): Boolean {
        var below = Double.POSITIVE_INFINITY
        var surface = Double.POSITIVE_INFINITY
        tracks.near(x, y, snap) {
            val d = it.squaredDistance(x, y)
            if (d > snap * snap) return@near
            val dot = ux * it.dx + uy * it.dy
            val alignment = (dot * dot / it.squared).coerceIn(0.0, 1.0)
            if (alignment < 0.75) return@near
            val cost = d + (1 - alignment) * snap * snap
            if (it.tunnel) below = min(below, cost) else surface = min(surface, cost)
        }
        return below + 0.25 < surface
    }

    /** A sampled carriage runs from (lat, lon) to the next such pair, without allocating a path. */
    fun onTunnel(coordinates: DoubleArray, index: Int): Boolean {
        if (!hasRailTunnels) return false
        val x = (coordinates[index + 1] - lon) * kx
        val y = (coordinates[index] - lat) * ky
        val dx = (coordinates[index + 3] - coordinates[index + 1]) * kx
        val dy = (coordinates[index + 2] - coordinates[index]) * ky
        val length = hypot(dx, dy)
        return length > 0.01 && under(x + dx / 2, y + dy / 2, dx / length, dy / length)
    }
}
