package app.omniroute.santiago.map

import app.omniroute.santiago.terrain.CellBuildings
import app.omniroute.santiago.terrain.Mercator
import app.omniroute.santiago.terrain.WorldFrame
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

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
    val vertexCount
        get() = positions.size / 4

    val bytes
        get() = positions.size * 2L + indices.size * 2L
}

/**
 * A cell ready for the GPU: corners in metres east, north and up round [originLon]/[originLat] (the cell's middle, on
 * the map's flat ground), quantized by [scale] metres a unit. Metres are true metres at the origin's latitude: the
 * map's Mercator stretch is applied by the matrix (CityView.matrix), never baked in.
 */
internal class DetailedCellMesh(
    val key: String,
    val originLon: Double,
    val originLat: Double,
    val scale: Double,
    val parts: List<DetailedPart>,
    /** Its box round the origin (m) and its tallest point over the ground (m): for culling and the depth range. */
    val minX: Double,
    val minY: Double,
    val maxX: Double,
    val maxY: Double,
    val top: Double,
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
    /** Faces with unit-normal Z² above this (slope < ~75.5°) count towards a piece's horizontal roof plan. */
    private const val PIECE_ROOF_NZ_SQ = 0.0625
    /** So much of a building (m²) over an opened level, and it goes: a wall they share is not enough. */
    private const val CUT_MIN_AREA = 6.0
    /** Between two looks along a triangle (m). */
    private const val CUT_STEP = 4.0
    /** Minimum covered and uncovered roof plan area (m²) to split two buildings welded into one piece. */
    private const val SPLIT_MIN_AREA = 36.0
    private const val SPLIT_MIN_SHARE = 0.10
    private const val SPLIT_MAX_SHARE = 0.90
    private const val WALL_ROOF_TOL = 0.35

    private class GlassFilter(
        val hidden: BooleanArray?,
        val dropTri: BooleanArray?,
        val hiddenCount: Int,
    )

    /**
     * The mesh of a decoded cell, leaving out building pieces (or welded station wings) covered by [footprints]
     * (matching `placeBases()` in `apps/web/src/app/buildings.ts`). [check] is called every few thousand corners and
     * faces for cooperative cancellation. Null when nothing is left to draw.
     */
    fun build(
        key: String,
        originLon: Double,
        originLat: Double,
        c: CellBuildings,
        frame: WorldFrame,
        footprints: GlassFootprints = GlassFootprints.EMPTY,
        check: () -> Unit = {},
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
        var cellMinX = Double.POSITIVE_INFINITY
        var cellMinY = Double.POSITIVE_INFINITY
        var cellMaxX = Double.NEGATIVE_INFINITY
        var cellMaxY = Double.NEGATIVE_INFINITY
        for (i in 0 until n) {
            if (i and 4095 == 0) check()
            val x = (c.x[i] - ox) / stretch
            val y = (c.y[i] - oy) / stretch
            val h = (c.h[i] - c.pieceMin[c.pieceOf[i]]).coerceAtLeast(0.0)
            rx[i] = x
            ry[i] = y
            z[i] = h
            if (x < cellMinX) cellMinX = x
            if (x > cellMaxX) cellMaxX = x
            if (y < cellMinY) cellMinY = y
            if (y > cellMaxY) cellMaxY = y
            reach = max(reach, max(abs(x), max(abs(y), h)))
        }
        check()
        ground(rx, ry, z, c.pieceOf, c.pieces)
        check()
        val glass = footprints.at(originLon, originLat, stretch, cellMinX, cellMinY, cellMaxX, cellMaxY)
        val filter = if (glass == null) null else filterGlass(rx, ry, z, c.triangles, c.pieceOf, c.pieces, glass, check)
        check()
        return packMesh(
            key,
            originLon,
            originLat,
            c,
            rx,
            ry,
            z,
            reach,
            filter?.hidden,
            filter?.dropTri,
            filter?.hiddenCount ?: 0,
            check,
        )
    }

    /** Point-sample overload preserved for legacy callers and unit tests. */
    fun build(
        key: String,
        originLon: Double,
        originLat: Double,
        c: CellBuildings,
        frame: WorldFrame,
        stations: DoubleArray,
        check: () -> Unit = {},
    ): DetailedCellMesh? {
        if (stations.isEmpty()) return build(key, originLon, originLat, c, frame, GlassFootprints.EMPTY, check)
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
        return packMesh(key, originLon, originLat, c, rx, ry, z, reach, hidden, null, hidden?.count { it } ?: 0, check)
    }

    private fun packMesh(
        key: String,
        originLon: Double,
        originLat: Double,
        c: CellBuildings,
        rx: DoubleArray,
        ry: DoubleArray,
        z: DoubleArray,
        reach: Double,
        hidden: BooleanArray?,
        dropTri: BooleanArray?,
        hiddenCount: Int,
        check: () -> Unit,
    ): DetailedCellMesh? {
        val n = rx.size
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
        var minX = Double.POSITIVE_INFINITY
        var minY = Double.POSITIVE_INFINITY
        var maxX = Double.NEGATIVE_INFINITY
        var maxY = Double.NEGATIVE_INFINITY
        var top = 0.0
        fun flush() {
            if (indices > 0) parts.add(DetailedPart(pos.copyOf(vertices * 4), idx.copyOf(indices)))
            vertices = 0
            indices = 0
            part++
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
        val triCount = t.size / 3
        var f = 0
        while (f < triCount) {
            if (f and 4095 == 0) check()
            val triIdx = f++
            val k = triIdx * 3
            val a = t[k]
            val b = t[k + 1]
            val d = t[k + 2]
            if (hidden != null && hidden[c.pieceOf[a]]) continue
            if (dropTri != null && dropTri[triIdx]) continue
            if (z[a] <= FLOOR && z[b] <= FLOOR && z[d] <= FLOOR) continue
            // (CellBuildings keeps no triangle with a corner twice)
            var need = 0
            if (owner[a] != part) need++
            if (owner[b] != part) need++
            if (owner[d] != part) need++
            if (vertices + need > MAX_VERTICES) flush()
            if (indices + 3 > idx.size) idx = idx.copyOf(idx.size * 2)
            put(a)
            put(b)
            put(d)
            triangles++
        }
        flush()
        if (triangles == 0) return null
        return DetailedCellMesh(
            key,
            originLon,
            originLat,
            scale,
            parts,
            minX,
            minY,
            maxX,
            maxY,
            top,
            triangles,
            hiddenCount,
        )
    }

    private fun filterGlass(
        rx: DoubleArray,
        ry: DoubleArray,
        z: DoubleArray,
        triangles: IntArray,
        pieceOf: IntArray,
        pieces: Int,
        glass: GlassLocal,
        check: () -> Unit,
    ): GlassFilter? {
        if (pieces == 0 || triangles.isEmpty()) return null
        val box = DoubleArray(pieces * 4)
        for (p in 0 until pieces) {
            box[4 * p] = Double.POSITIVE_INFINITY
            box[4 * p + 1] = Double.POSITIVE_INFINITY
            box[4 * p + 2] = Double.NEGATIVE_INFINITY
            box[4 * p + 3] = Double.NEGATIVE_INFINITY
        }
        for (i in rx.indices) {
            val o = 4 * pieceOf[i]
            val x = rx[i]
            val y = ry[i]
            if (x < box[o]) box[o] = x
            if (y < box[o + 1]) box[o + 1] = y
            if (x > box[o + 2]) box[o + 2] = x
            if (y > box[o + 3]) box[o + 3] = y
        }
        val candidate = BooleanArray(pieces)
        var anyCandidate = false
        for (p in 0 until pieces) {
            val o = 4 * p
            if (box[o] <= box[o + 2] && glass.touchesBox(box[o], box[o + 1], box[o + 2], box[o + 3])) {
                candidate[p] = true
                anyCandidate = true
            }
        }
        if (!anyCandidate) return null

        val triCount = triangles.size / 3
        val hidden = BooleanArray(pieces)
        var hiddenCount = 0
        if (glass.hasCut) {
            // Over an opened level nothing may stay: the long beams of a hall reach far beyond it, and would lie
            // across.
            val over = DoubleArray(pieces)
            for (f in 0 until triCount) {
                if (f and 4095 == 0) check()
                val k = f * 3
                val a = triangles[k]
                val p = pieceOf[a]
                if (!candidate[p] || over[p] >= CUT_MIN_AREA) continue
                val b = triangles[k + 1]
                val d = triangles[k + 2]
                if (z[a] <= FLOOR && z[b] <= FLOOR && z[d] <= FLOOR) continue
                over[p] += areaOverCut(glass, rx[a], ry[a], rx[b], ry[b], rx[d], ry[d])
            }
            for (p in 0 until pieces) {
                if (over[p] < CUT_MIN_AREA) continue
                hidden[p] = true
                hiddenCount++
                candidate[p] = false
            }
        }

        val roofArea = DoubleArray(pieces)
        val coveredRoofArea = DoubleArray(pieces)
        for (f in 0 until triCount) {
            if (f and 4095 == 0) check()
            val k = f * 3
            val a = triangles[k]
            val p = pieceOf[a]
            if (!candidate[p]) continue
            val b = triangles[k + 1]
            val d = triangles[k + 2]
            if (z[a] <= FLOOR && z[b] <= FLOOR && z[d] <= FLOOR) continue
            val ux = rx[b] - rx[a]
            val uy = ry[b] - ry[a]
            val uz = z[b] - z[a]
            val vx = rx[d] - rx[a]
            val vy = ry[d] - ry[a]
            val vz = z[d] - z[a]
            val nz = ux * vy - uy * vx
            if (abs(nz) <= 1e-6) continue
            val nx = uy * vz - uz * vy
            val ny = uz * vx - ux * vz
            val len2 = nx * nx + ny * ny + nz * nz
            if (nz * nz <= PIECE_ROOF_NZ_SQ * len2) continue
            val planArea = 0.5 * abs(nz)
            val cov = roofCoverage(glass, rx[a], ry[a], rx[b], ry[b], rx[d], ry[d], planArea)
            roofArea[p] += planArea
            coveredRoofArea[p] += planArea * cov
        }

        val split = BooleanArray(pieces)
        val wallOnly = BooleanArray(pieces)
        var anySplit = false
        var anyWallOnly = false
        for (p in 0 until pieces) {
            if (!candidate[p]) continue
            val total = roofArea[p]
            if (total > 0.0) {
                val cov = coveredRoofArea[p]
                val uncov = total - cov
                val share = cov / total
                if (cov >= SPLIT_MIN_AREA && uncov >= SPLIT_MIN_AREA && share in SPLIT_MIN_SHARE..SPLIT_MAX_SHARE) {
                    if (glass.hasLevel) {
                        // The shell that hides the torn edge is away while a level is open.
                        hidden[p] = true
                        hiddenCount++
                        continue
                    }
                    split[p] = true
                    anySplit = true
                } else if (share >= 0.5) {
                    hidden[p] = true
                    hiddenCount++
                }
            } else {
                wallOnly[p] = true
                anyWallOnly = true
            }
        }

        if (anyWallOnly) {
            val wallArea = DoubleArray(pieces)
            val coveredWall = DoubleArray(pieces)
            for (f in 0 until triCount) {
                val k = f * 3
                val a = triangles[k]
                val p = pieceOf[a]
                if (!wallOnly[p]) continue
                val b = triangles[k + 1]
                val d = triangles[k + 2]
                if (z[a] <= FLOOR && z[b] <= FLOOR && z[d] <= FLOOR) continue
                val ux = rx[b] - rx[a]
                val uy = ry[b] - ry[a]
                val uz = z[b] - z[a]
                val vx = rx[d] - rx[a]
                val vy = ry[d] - ry[a]
                val vz = z[d] - z[a]
                val nx = uy * vz - uz * vy
                val ny = uz * vx - ux * vz
                val nz = ux * vy - uy * vx
                val area = 0.5 * sqrt(nx * nx + ny * ny + nz * nz)
                if (area <= 1e-6) continue
                wallArea[p] += area
                val cx = (rx[a] + rx[b] + rx[d]) / 3.0
                val cy = (ry[a] + ry[b] + ry[d]) / 3.0
                if (glass.contains(cx, cy)) coveredWall[p] += area
            }
            for (p in 0 until pieces) {
                if (wallOnly[p] && wallArea[p] > 0.0 && coveredWall[p] >= 0.5 * wallArea[p]) {
                    hidden[p] = true
                    hiddenCount++
                }
            }
        }

        var dropTri: BooleanArray? = null
        if (anySplit) {
            val drop = BooleanArray(triCount)
            val isRoofTri = BooleanArray(triCount)
            val keptColMaxZ = HashMap<Long, Double>()
            val droppedCols = HashSet<Long>()
            val splitDropped = BooleanArray(pieces)
            val splitKept = BooleanArray(pieces)

            for (f in 0 until triCount) {
                if (f and 4095 == 0) check()
                val k = f * 3
                val a = triangles[k]
                val p = pieceOf[a]
                if (!split[p]) continue
                val b = triangles[k + 1]
                val d = triangles[k + 2]
                if (z[a] <= FLOOR && z[b] <= FLOOR && z[d] <= FLOOR) continue
                val ux = rx[b] - rx[a]
                val uy = ry[b] - ry[a]
                val uz = z[b] - z[a]
                val vx = rx[d] - rx[a]
                val vy = ry[d] - ry[a]
                val vz = z[d] - z[a]
                val nz = ux * vy - uy * vx
                val nx = uy * vz - uz * vy
                val ny = uz * vx - ux * vz
                val len2 = nx * nx + ny * ny + nz * nz
                if (abs(nz) <= 1e-6 || nz * nz <= PIECE_ROOF_NZ_SQ * len2) continue
                isRoofTri[f] = true
                val planArea = 0.5 * abs(nz)
                val cov = roofCoverage(glass, rx[a], ry[a], rx[b], ry[b], rx[d], ry[d], planArea)
                val ca = columnKey(p, rx[a], ry[a])
                val cb = columnKey(p, rx[b], ry[b])
                val cd = columnKey(p, rx[d], ry[d])
                if (cov >= 0.5) {
                    drop[f] = true
                    splitDropped[p] = true
                    droppedCols.add(ca)
                    droppedCols.add(cb)
                    droppedCols.add(cd)
                } else {
                    splitKept[p] = true
                    recordColMax(keptColMaxZ, ca, z[a])
                    recordColMax(keptColMaxZ, cb, z[b])
                    recordColMax(keptColMaxZ, cd, z[d])
                }
            }

            val hiddenOnlyCols = HashSet<Long>(droppedCols.size)
            for (col in droppedCols) {
                if (!keptColMaxZ.containsKey(col)) hiddenOnlyCols.add(col)
            }

            var droppedAnyTri = false
            for (f in 0 until triCount) {
                val k = f * 3
                val a = triangles[k]
                val p = pieceOf[a]
                if (!split[p]) continue
                if (drop[f]) {
                    droppedAnyTri = true
                    continue
                }
                if (isRoofTri[f]) continue
                val b = triangles[k + 1]
                val d = triangles[k + 2]
                if (z[a] <= FLOOR && z[b] <= FLOOR && z[d] <= FLOOR) continue
                val ca = columnKey(p, rx[a], ry[a])
                val cb = columnKey(p, rx[b], ry[b])
                val cd = columnKey(p, rx[d], ry[d])
                if (ca in hiddenOnlyCols || cb in hiddenOnlyCols || cd in hiddenOnlyCols) {
                    drop[f] = true
                    droppedAnyTri = true
                    continue
                }
                val capA = keptColMaxZ[ca]
                val capB = keptColMaxZ[cb]
                val capD = keptColMaxZ[cd]
                if (
                    (capA != null && z[a] > capA + WALL_ROOF_TOL) ||
                        (capB != null && z[b] > capB + WALL_ROOF_TOL) ||
                        (capD != null && z[d] > capD + WALL_ROOF_TOL)
                ) {
                    drop[f] = true
                    droppedAnyTri = true
                    continue
                }
                if (
                    (capA == null || capB == null || capD == null) &&
                        glass.contains((rx[a] + rx[b] + rx[d]) / 3.0, (ry[a] + ry[b] + ry[d]) / 3.0)
                ) {
                    drop[f] = true
                    droppedAnyTri = true
                }
            }

            for (p in 0 until pieces) {
                if (!split[p] || !splitDropped[p]) continue
                if (!splitKept[p]) hidden[p] = true
                hiddenCount++
            }
            if (droppedAnyTri) dropTri = drop
        }

        if (hiddenCount == 0 && dropTri == null) return null
        return GlassFilter(if (hidden.any { it }) hidden else null, dropTri, hiddenCount)
    }

    /** How many square metres of a triangle, seen from above, lie over a station's opened level. */
    private fun areaOverCut(
        glass: GlassLocal,
        ax: Double,
        ay: Double,
        bx: Double,
        by: Double,
        cx: Double,
        cy: Double,
    ): Double {
        val area = 0.5 * abs((bx - ax) * (cy - ay) - (by - ay) * (cx - ax))
        if (area <= 1e-6) return 0.0
        val longest = maxOf(hypot(bx - ax, by - ay), hypot(cx - bx, cy - by), hypot(ax - cx, ay - cy))
        val n = ceil(longest / CUT_STEP).toInt().coerceIn(1, 64)
        var hits = 0
        for (i in 0 until n) {
            for (j in 0 until n - i) {
                val u = (i + 1.0 / 3.0) / n
                val v = (j + 1.0 / 3.0) / n
                val w = 1.0 - u - v
                if (glass.isOverCut(ax * w + bx * u + cx * v, ay * w + by * u + cy * v)) hits++
            }
        }
        return area * hits / (n * (n + 1) / 2)
    }

    /**
     * Interior barycentric coverage [0..1] of a roof triangle. Sampling strictly inside the triangle (>= 15-20% inset
     * from every edge) prevents a 0 m shared party wall with a station from falsely triggering coverage on the adjacent
     * city building.
     */
    private fun roofCoverage(
        glass: GlassLocal,
        ax: Double,
        ay: Double,
        bx: Double,
        by: Double,
        cx: Double,
        cy: Double,
        planArea: Double,
    ): Double {
        val mx = (ax + bx + cx) / 3.0
        val my = (ay + by + cy) / 3.0
        if (planArea <= 4.0) return if (glass.contains(mx, my)) 1.0 else 0.0
        var hits = if (glass.contains(mx, my)) 1 else 0
        if (glass.contains(0.6 * ax + 0.2 * bx + 0.2 * cx, 0.6 * ay + 0.2 * by + 0.2 * cy)) hits++
        if (glass.contains(0.2 * ax + 0.6 * bx + 0.2 * cx, 0.2 * ay + 0.6 * by + 0.2 * cy)) hits++
        if (glass.contains(0.2 * ax + 0.2 * bx + 0.6 * cx, 0.2 * ay + 0.2 * by + 0.6 * cy)) hits++
        if (planArea <= 64.0) return hits * 0.25
        if (glass.contains(0.15 * ax + 0.425 * bx + 0.425 * cx, 0.15 * ay + 0.425 * by + 0.425 * cy)) hits++
        if (glass.contains(0.425 * ax + 0.15 * bx + 0.425 * cx, 0.425 * ay + 0.15 * by + 0.425 * cy)) hits++
        if (glass.contains(0.425 * ax + 0.425 * bx + 0.15 * cx, 0.425 * ay + 0.425 * by + 0.15 * cy)) hits++
        return hits / 7.0
    }

    private fun recordColMax(map: HashMap<Long, Double>, key: Long, z: Double) {
        val prev = map[key]
        if (prev == null || z > prev) map[key] = z
    }

    private fun columnKey(piece: Int, x: Double, y: Double): Long {
        val qx = Math.round(x / COLUMN)
        val qy = Math.round(y / COLUMN)
        return (piece.toLong() shl 40) or (((qx + 0x80000) and 0xFFFFF) shl 20) or ((qy + 0x80000) and 0xFFFFF)
    }

    /**
     * Brings each piece down onto flat ground, in place: [z] comes in as metres over the piece's lowest corner. The
     * foot of every wall (the lowest corner of a vertical edge with a wall over it) that lies on the piece's ground (a
     * plane fitted through those feet, lower ones first, so a set-back storey standing on a lower roof is not taken for
     * ground) goes to 0, so a building on a slope stands on the map with all its walls. Roofs keep their heights.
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
            val key =
                (pieceOf[i].toLong() shl 40) or (((qx + 0x80000) and 0xFFFFF) shl 20) or ((qy + 0x80000) and 0xFFFFF)
            val g = groups[key]
            if (g == null) {
                if (count == low.size) {
                    low = low.copyOf(count * 2)
                    high = high.copyOf(count * 2)
                }
                low[count] = i
                high[count] = z[i]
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
            if (z[i] <= FOOT_ABOVE || high[g] - z[i] >= WALL) {
                isFoot[i] = true
                perPiece[pieceOf[i] + 1]++
            }
        }
        for (p in 0 until pieces) perPiece[p + 1] += perPiece[p]
        val feet = IntArray(perPiece[pieces])
        val fill = perPiece.copyOf(pieces)
        for (i in 0 until n) if (isFoot[i]) feet[fill[pieceOf[i]]++] = i
        val plane = DoubleArray(3)
        for (p in 0 until pieces) {
            val from = perPiece[p]
            val to = perPiece[p + 1]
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
    fun fitGround(
        feet: IntArray,
        from: Int,
        to: Int,
        x: DoubleArray,
        y: DoubleArray,
        z: DoubleArray,
        out: DoubleArray,
    ) {
        out[0] = 0.0
        out[1] = 0.0
        out[2] = 0.0
        if (to - from < 3) return
        var cx = 0.0
        var cy = 0.0
        for (f in from until to) {
            cx += x[feet[f]]
            cy += y[feet[f]]
        }
        cx /= (to - from)
        cy /= (to - from)
        var cut = Double.POSITIVE_INFINITY
        var a = 0.0
        var b = 0.0
        var c = 0.0
        for (pass in 0 until 3) {
            var s = 0.0
            var sx = 0.0
            var sy = 0.0
            var sxx = 0.0
            var syy = 0.0
            var sxy = 0.0
            var sz = 0.0
            var sxz = 0.0
            var syz = 0.0
            for (f in from until to) {
                val i = feet[f]
                val px = x[i] - cx
                val py = y[i] - cy
                if (pass > 0 && z[i] - (a + b * px + c * py) > cut) continue
                s += 1
                sx += px
                sy += py
                sxx += px * px
                syy += py * py
                sxy += px * py
                sz += z[i]
                sxz += px * z[i]
                syz += py * z[i]
            }
            if (s < 3) break
            // Solve [s sx sy; sx sxx sxy; sy sxy syy] (a b c) = (sz sxz syz) by Cramer.
            val det = s * (sxx * syy - sxy * sxy) - sx * (sx * syy - sxy * sy) + sy * (sx * sxy - sxx * sy)
            val scaleDet = s * sxx * syy
            if (scaleDet <= 0 || abs(det) < 1e-9 * scaleDet) {
                // Collinear feet (a single wall): its ground is a line; take it flat at its mean.
                a = sz / s
                b = 0.0
                c = 0.0
            } else {
                a = (sz * (sxx * syy - sxy * sxy) - sx * (sxz * syy - sxy * syz) + sy * (sxz * sxy - sxx * syz)) / det
                b = (s * (sxz * syy - syz * sxy) - sz * (sx * syy - sxy * sy) + sy * (sx * syz - sxz * sy)) / det
                c = (s * (sxx * syz - sxy * sxz) - sx * (sx * syz - sxz * sy) + sz * (sx * sxy - sxx * sy)) / det
            }
            cut = if (pass == 0) 2.5 else GROUND_FIT
        }
        if (abs(b) > MAX_SLOPE || abs(c) > MAX_SLOPE || !a.isFinite() || !b.isFinite() || !c.isFinite()) return
        out[0] = a - b * cx - c * cy
        out[1] = b
        out[2] = c
    }

    /** Pieces whose plan covers one of [samples] (x, y pairs, the same metres), or null when none can. */
    fun hiddenPieces(
        rx: DoubleArray,
        ry: DoubleArray,
        triangles: IntArray,
        pieceOf: IntArray,
        pieces: Int,
        samples: DoubleArray,
    ): BooleanArray? {
        if (samples.size < 2 || pieces == 0) return null
        val box = DoubleArray(pieces * 4)
        for (p in 0 until pieces) {
            box[4 * p] = Double.POSITIVE_INFINITY
            box[4 * p + 1] = Double.POSITIVE_INFINITY
            box[4 * p + 2] = Double.NEGATIVE_INFINITY
            box[4 * p + 3] = Double.NEGATIVE_INFINITY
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
                val sx = samples[2 * s]
                val sy = samples[2 * s + 1]
                if (
                    sx >= box[o] - STATION_MARGIN &&
                        sx <= box[o + 2] + STATION_MARGIN &&
                        sy >= box[o + 1] - STATION_MARGIN &&
                        sy <= box[o + 3] + STATION_MARGIN
                ) {
                    candidate[p] = true
                    any = true
                    break
                }
            }
        }
        if (!any) return null
        val hidden = BooleanArray(pieces)
        var k = 0
        while (k < triangles.size) {
            val a = triangles[k]
            val b = triangles[k + 1]
            val c = triangles[k + 2]
            k += 3
            val p = pieceOf[a]
            if (!candidate[p] || hidden[p]) continue
            for (s in 0 until samples.size / 2) {
                if (inTriangle(samples[2 * s], samples[2 * s + 1], rx[a], ry[a], rx[b], ry[b], rx[c], ry[c])) {
                    hidden[p] = true
                    break
                }
            }
        }
        return if (hidden.any { it }) hidden else null
    }

    /** Whether (px, py) lies in the triangle's plan (either winding; edges count). */
    fun inTriangle(
        px: Double,
        py: Double,
        ax: Double,
        ay: Double,
        bx: Double,
        by: Double,
        cx: Double,
        cy: Double,
    ): Boolean {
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
