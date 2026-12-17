package app.omniroute.santiago.map

import app.omniroute.santiago.terrain.CellBuildings
import app.omniroute.santiago.terrain.Mercator
import app.omniroute.santiago.terrain.WorldFrame
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// ---------- swissBUILDINGS3D on the ordinary (flat) MapLibre map: the GPU-ready mesh of one cell ----------
// The terrain view (terrain/BuildingLayer.kt) puts each building on the land it draws. MapLibre Native has no terrain
// mesh here, so every building stands on the map's flat ground instead: its lowest corner at 0 m, the feet of its
// walls on a slope brought down to the ground too (a wall's foot uphill would otherwise float over the map), roofs and
// faces exactly as the data has them. Pure and JVM-testable: CityBuildingsRenderer.kt uploads and draws the result.

/** One draw call: at most 65 535 corners (16-bit indices, all GLES2 has without an extension). */
internal class DetailedPart(
    /** Four int16 a corner: x (east), y (north), z (up) in units of the mesh's scale, and a zero pad. */
    val positions: ShortArray,
    /** Three corners a triangle. */
    val indices: ShortArray,
) {
    val vertexCount get() = positions.size / 4
    val bytes get() = positions.size * 2L + indices.size * 2L
}

/**
 * A cell ready for the GPU: corners in metres east, north and up round [originLon]/[originLat] (the cell's middle, on
 * the map's flat ground), quantized by [scale] metres a unit. Metres are true metres at the origin's latitude: the
 * map's Mercator stretch is applied by the matrix (DetailedView.matrix), never baked in.
 */
internal class DetailedCellMesh(
    val key: String,
    val originLon: Double,
    val originLat: Double,
    val scale: Double,
    val parts: List<DetailedPart>,
    /** Its box round the origin (m) and its tallest point over the ground (m): for culling and the depth range. */
    val minX: Double, val minY: Double, val maxX: Double, val maxY: Double, val top: Double,
    val triangles: Int,
    /** Pieces left out because a glass station stands there (StationLayer draws it instead). */
    val hiddenPieces: Int,
) {
    val bytes = parts.sumOf { it.bytes }
}

internal object DetailedMesher {
    const val MAX_VERTICES = 65_535
    /** Corners this close over a piece's lowest are on the ground already (CellBuildings.FOOT_ABOVE). */
    const val FOOT_ABOVE = CellBuildings.FOOT_ABOVE
    /** Corners of one piece this close in plan (m) are one vertical edge of a wall. */
    const val COLUMN = 0.15
    /** A wall at least this tall over a corner makes the corner a wall's foot. */
    const val WALL = 0.5
    /** Wall feet within this of the piece's ground plane (m) are brought down to the map's ground. */
    const val GROUND_FIT = 1.2
    /** Steepest ground plane believed (rise over run): steeper fits are an artefact of odd shapes. */
    const val MAX_SLOPE = 0.6
    /** Triangles with all three corners this close to the ground are its floor: never seen from above, left out. */
    const val FLOOR = 0.05
    /** Station roof samples this far outside a piece's box (m) are still tested against it. */
    private const val STATION_MARGIN = 0.5

    /**
     * The mesh of a decoded cell. [stations] holds glass-station roof points (longitude, latitude pairs): a piece whose
     * plan covers one is left out. [check] is called every few thousand corners and faces (cancellation). Null when
     * nothing is left to draw.
     */
    fun build(
        key: String, originLon: Double, originLat: Double, c: CellBuildings, frame: WorldFrame,
        stations: DoubleArray = DoubleArray(0), check: () -> Unit = {},
    ): DetailedCellMesh? {
        val n = c.x.size
        if (n == 0 || c.triangles.isEmpty()) return null
        val ox = frame.x(originLon)
        val oy = frame.y(originLat)
        val stretch = Mercator.stretch(originLat)
        val rx = DoubleArray(n)
        val ry = DoubleArray(n)
        val z = DoubleArray(n)
        var reach = 1.0
        for (i in 0 until n) {
            if (i and 4095 == 0) check()
            rx[i] = (c.x[i] - ox) / stretch
            ry[i] = (c.y[i] - oy) / stretch
            z[i] = (c.h[i] - c.pieceMin[c.pieceOf[i]]).coerceAtLeast(0.0)
            reach = max(reach, max(abs(rx[i]), max(abs(ry[i]), z[i])))
        }
        check()
        ground(rx, ry, z, c.pieceOf, c.pieces)
        check()
        val samples = DoubleArray(stations.size)
        for (k in 0 until stations.size / 2) {
            samples[2 * k] = (frame.x(stations[2 * k]) - ox) / stretch
            samples[2 * k + 1] = (frame.y(stations[2 * k + 1]) - oy) / stretch
        }
        val hidden = hiddenPieces(rx, ry, c.triangles, c.pieceOf, c.pieces, samples)
        check()
        // Centimetres where the cell allows, coarser only for an sb2_0 cell's ~700 m (still under 3 cm).
        val scale = max(0.01, reach / 32_000.0)
        val owner = IntArray(n) { -1 }
        val local = IntArray(n)
        val parts = ArrayList<DetailedPart>()
        var pos = ShortArray(4096)
        var idx = ShortArray(4096)
        var vertices = 0
        var indices = 0
        var part = 0
        var triangles = 0
        var minX = Double.POSITIVE_INFINITY; var minY = Double.POSITIVE_INFINITY
        var maxX = Double.NEGATIVE_INFINITY; var maxY = Double.NEGATIVE_INFINITY; var top = 0.0
        fun flush() {
            if (indices > 0) parts.add(DetailedPart(pos.copyOf(vertices * 4), idx.copyOf(indices)))
            vertices = 0; indices = 0; part++
        }
        fun put(v: Int) {
            if (owner[v] != part) {
                owner[v] = part
                local[v] = vertices
                if ((vertices + 1) * 4 > pos.size) pos = pos.copyOf(pos.size * 2)
                val o = vertices * 4
                pos[o] = (rx[v] / scale).roundToInt().toShort()
                pos[o + 1] = (ry[v] / scale).roundToInt().toShort()
                pos[o + 2] = (z[v] / scale).roundToInt().toShort()
                pos[o + 3] = 0
                vertices++
                if (rx[v] < minX) minX = rx[v]
                if (rx[v] > maxX) maxX = rx[v]
                if (ry[v] < minY) minY = ry[v]
                if (ry[v] > maxY) maxY = ry[v]
                if (z[v] > top) top = z[v]
            }
            idx[indices++] = local[v].toShort()
        }
        val t = c.triangles
        var k = 0
        while (k < t.size) {
            if (k % 12_288 == 0) check()
            val a = t[k]; val b = t[k + 1]; val d = t[k + 2]
            k += 3
            if (hidden != null && hidden[c.pieceOf[a]]) continue
            if (z[a] <= FLOOR && z[b] <= FLOOR && z[d] <= FLOOR) continue
            // (CellBuildings keeps no triangle with a corner twice)
            var need = 0
            if (owner[a] != part) need++
            if (owner[b] != part) need++
            if (owner[d] != part) need++
            if (vertices + need > MAX_VERTICES) flush()
            if (indices + 3 > idx.size) idx = idx.copyOf(idx.size * 2)
            put(a); put(b); put(d)
            triangles++
        }
        flush()
        if (triangles == 0) return null
        return DetailedCellMesh(
            key, originLon, originLat, scale, parts, minX, minY, maxX, maxY, top, triangles,
            hidden?.count { it } ?: 0,
        )
    }

    /**
     * Brings each piece down onto flat ground, in place: [z] comes in as metres over the piece's lowest corner. The
     * foot of every wall (the lowest corner of a vertical edge with a wall over it) that lies on the piece's ground (a
     * plane fitted through those feet, lower ones first, so a set-back storey standing on a lower roof is not taken
     * for ground) goes to 0, so a building on a slope stands on the map with all its walls. Roofs keep their heights.
     */
    fun ground(rx: DoubleArray, ry: DoubleArray, z: DoubleArray, pieceOf: IntArray, pieces: Int) {
        val n = z.size
        if (n == 0) return
        // Vertical edges: corners of one piece at the same place in plan.
        val groups = HashMap<Long, Int>(n * 2)
        var low = IntArray(1024)
        var high = DoubleArray(1024)
        var count = 0
        for (i in 0 until n) {
            val qx = Math.round(rx[i] / COLUMN)
            val qy = Math.round(ry[i] / COLUMN)
            val key = (pieceOf[i].toLong() shl 40) or (((qx + 0x80000) and 0xFFFFF) shl 20) or ((qy + 0x80000) and 0xFFFFF)
            val g = groups[key]
            if (g == null) {
                if (count == low.size) { low = low.copyOf(count * 2); high = high.copyOf(count * 2) }
                low[count] = i; high[count] = z[i]
                groups[key] = count++
            } else {
                if (z[i] < z[low[g]]) low[g] = i
                if (z[i] > high[g]) high[g] = z[i]
            }
        }
        // Feet: the lowest of an edge with a wall over it, or a corner on the ground already. Sorted by piece.
        val perPiece = IntArray(pieces + 1)
        val isFoot = BooleanArray(n)
        for (g in 0 until count) {
            val i = low[g]
            if (z[i] <= FOOT_ABOVE || high[g] - z[i] >= WALL) { isFoot[i] = true; perPiece[pieceOf[i] + 1]++ }
        }
        for (p in 0 until pieces) perPiece[p + 1] += perPiece[p]
        val feet = IntArray(perPiece[pieces])
        val fill = perPiece.copyOf(pieces)
        for (i in 0 until n) if (isFoot[i]) feet[fill[pieceOf[i]]++] = i
        val plane = DoubleArray(3)
        for (p in 0 until pieces) {
            val from = perPiece[p]; val to = perPiece[p + 1]
            if (to - from == 0) continue
            fitGround(feet, from, to, rx, ry, z, plane)
            for (f in from until to) {
                val i = feet[f]
                val ground = plane[0] + plane[1] * rx[i] + plane[2] * ry[i]
                if (z[i] <= FOOT_ABOVE || z[i] - ground <= GROUND_FIT) z[i] = 0.0
            }
        }
        // A corner on the ground already, but not the lowest of its edge (two at the very foot), goes too.
        for (i in 0 until n) if (z[i] <= FOOT_ABOVE) z[i] = 0.0
    }

    /**
     * The ground plane z = a + b·x + c·y under a piece's wall feet ([feet] from..to), into [out]: least squares, then
     * again without the feet well over it (set-backs), twice. Flat (the lowest foot) when the fit is not to be trusted.
     */
    fun fitGround(feet: IntArray, from: Int, to: Int, x: DoubleArray, y: DoubleArray, z: DoubleArray, out: DoubleArray) {
        out[0] = 0.0; out[1] = 0.0; out[2] = 0.0
        if (to - from < 3) return
        var cx = 0.0; var cy = 0.0
        for (f in from until to) { cx += x[feet[f]]; cy += y[feet[f]] }
        cx /= (to - from); cy /= (to - from)
        var cut = Double.POSITIVE_INFINITY
        var a = 0.0; var b = 0.0; var c = 0.0
        for (pass in 0 until 3) {
            var s = 0.0; var sx = 0.0; var sy = 0.0; var sxx = 0.0; var syy = 0.0; var sxy = 0.0
            var sz = 0.0; var sxz = 0.0; var syz = 0.0
            for (f in from until to) {
                val i = feet[f]
                val px = x[i] - cx; val py = y[i] - cy
                if (pass > 0 && z[i] - (a + b * px + c * py) > cut) continue
                s += 1; sx += px; sy += py; sxx += px * px; syy += py * py; sxy += px * py
                sz += z[i]; sxz += px * z[i]; syz += py * z[i]
            }
            if (s < 3) break
            // Solve [s sx sy; sx sxx sxy; sy sxy syy] (a b c) = (sz sxz syz) by Cramer.
            val det = s * (sxx * syy - sxy * sxy) - sx * (sx * syy - sxy * sy) + sy * (sx * sxy - sxx * sy)
            val scaleDet = s * sxx * syy
            if (scaleDet <= 0 || abs(det) < 1e-9 * scaleDet) {
                // Collinear feet (a single wall): its ground is a line; take it flat at its mean.
                a = sz / s; b = 0.0; c = 0.0
            } else {
                a = (sz * (sxx * syy - sxy * sxy) - sx * (sxz * syy - sxy * syz) + sy * (sxz * sxy - sxx * syz)) / det
                b = (s * (sxz * syy - syz * sxy) - sz * (sx * syy - sxy * sy) + sy * (sx * syz - sxz * sy)) / det
                c = (s * (sxx * syz - sxy * sxz) - sx * (sx * syz - sxz * sy) + sz * (sx * sxy - sxx * sy)) / det
            }
            cut = if (pass == 0) 2.5 else GROUND_FIT
        }
        if (abs(b) > MAX_SLOPE || abs(c) > MAX_SLOPE || !a.isFinite() || !b.isFinite() || !c.isFinite()) return
        out[0] = a - b * cx - c * cy; out[1] = b; out[2] = c
    }

    /** Pieces whose plan covers one of [samples] (x, y pairs, the same metres), or null when none can. */
    fun hiddenPieces(
        rx: DoubleArray, ry: DoubleArray, triangles: IntArray, pieceOf: IntArray, pieces: Int, samples: DoubleArray,
    ): BooleanArray? {
        if (samples.size < 2 || pieces == 0) return null
        val box = DoubleArray(pieces * 4)
        for (p in 0 until pieces) {
            box[4 * p] = Double.POSITIVE_INFINITY; box[4 * p + 1] = Double.POSITIVE_INFINITY
            box[4 * p + 2] = Double.NEGATIVE_INFINITY; box[4 * p + 3] = Double.NEGATIVE_INFINITY
        }
        for (i in rx.indices) {
            val o = 4 * pieceOf[i]
            if (rx[i] < box[o]) box[o] = rx[i]
            if (ry[i] < box[o + 1]) box[o + 1] = ry[i]
            if (rx[i] > box[o + 2]) box[o + 2] = rx[i]
            if (ry[i] > box[o + 3]) box[o + 3] = ry[i]
        }
        val candidate = BooleanArray(pieces)
        var any = false
        for (p in 0 until pieces) {
            val o = 4 * p
            for (s in 0 until samples.size / 2) {
                val sx = samples[2 * s]; val sy = samples[2 * s + 1]
                if (sx >= box[o] - STATION_MARGIN && sx <= box[o + 2] + STATION_MARGIN &&
                    sy >= box[o + 1] - STATION_MARGIN && sy <= box[o + 3] + STATION_MARGIN) {
                    candidate[p] = true; any = true; break
                }
            }
        }
        if (!any) return null
        val hidden = BooleanArray(pieces)
        var k = 0
        while (k < triangles.size) {
            val a = triangles[k]; val b = triangles[k + 1]; val c = triangles[k + 2]
            k += 3
            val p = pieceOf[a]
            if (!candidate[p] || hidden[p]) continue
            for (s in 0 until samples.size / 2) {
                if (inTriangle(samples[2 * s], samples[2 * s + 1], rx[a], ry[a], rx[b], ry[b], rx[c], ry[c])) {
                    hidden[p] = true; break
                }
            }
        }
        return if (hidden.any { it }) hidden else null
    }

    /** Whether (px, py) lies in the triangle's plan (either winding; edges count). */
    fun inTriangle(px: Double, py: Double, ax: Double, ay: Double, bx: Double, by: Double, cx: Double, cy: Double): Boolean {
        val d1 = (px - bx) * (ay - by) - (ax - bx) * (py - by)
        val d2 = (px - cx) * (by - cy) - (bx - cx) * (py - cy)
        val d3 = (px - ax) * (cy - ay) - (cx - ax) * (py - ay)
        val area = abs((bx - ax) * (cy - ay) - (cx - ax) * (by - ay))
        if (area < 1e-6) return false
        val neg = d1 < 0 || d2 < 0 || d3 < 0
        val pos = d1 > 0 || d2 > 0 || d3 > 0
        return !(neg && pos)
    }
}
