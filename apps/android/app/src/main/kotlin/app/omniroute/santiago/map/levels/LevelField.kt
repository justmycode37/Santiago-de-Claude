package app.omniroute.santiago.map.levels

import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Per-floor 2D spatial field in the station's local metre frame, matching iOS `LevelField.swift`.
 *
 * Holds:
 * - [outlineRings]: clean smoothed boundary rings of the opened pit (underground: closed hull around slabs + tracks +
 *   rooms; street/above: closed union of slabs + rooms) used for the pit rim wall, soil bed, 2D ground mask, and
 *   suppressing MapLibre/city buildings over the open level.
 * - [beside]: packed 0..255 distance field (0 m .. [AO_RANGE_M]) from walls/edges/rooms for ambient-occlusion shading
 *   in the 3D level shader (`GL_R8` texture, bounded to keep RAM small on low-memory devices).
 * - [contains]: O(1) region query for vehicle filtering and generic platform-dot suppression.
 */
internal class LevelField(
    val x0: Double,
    val y0: Double,
    val cell: Double,
    val nx: Int,
    val ny: Int,
    /** 1 = inside the floor's cut region, 0 = outside. */
    val mask: ByteArray,
    /** 0..255 packed distance to nearest wall/room/edge (0 = right against wall, 255 = >= AO_RANGE_M away). */
    val beside: ByteArray,
    /** Outer polygons of the floor's cut region in local metres (CCW). */
    val outlineRings: List<List<XY>>,
    /** Axis-aligned local-metre bounds of the actual floor slabs [minX, minY, maxX, maxY]. */
    val minX: Double,
    val minY: Double,
    val maxX: Double,
    val maxY: Double,
) {
    val widthM: Double
        get() = nx * cell

    val heightM: Double
        get() = ny * cell

    /** The middles of squares, [side] metres long, that together lie over the cut region. */
    fun squares(side: Double): List<XY> {
        val across = ceil(widthM / side).toInt()
        val held = BooleanArray(across * ceil(heightM / side).toInt())
        for (k in mask.indices) {
            if (mask[k].toInt() != 0)
                held[(k / nx * cell / side).toInt() * across + (k % nx * cell / side).toInt()] = true
        }
        return held.indices
            .filter { held[it] }
            .map { XY(x0 + (it % across + 0.5) * side, y0 + (it / across + 0.5) * side) }
    }

    /** True if local point ([x], [y]) falls inside the level's cut region (with optional [padM] margin). */
    fun contains(x: Double, y: Double, padM: Double = 0.0): Boolean {
        if (x < minX - padM - MARGIN_M || x > maxX + padM + MARGIN_M) return false
        if (y < minY - padM - MARGIN_M || y > maxY + padM + MARGIN_M) return false
        val i = floor((x - x0) / cell).toInt()
        val j = floor((y - y0) / cell).toInt()
        if (padM <= 0.0) {
            if (i !in 0 until nx || j !in 0 until ny) return false
            return mask[j * nx + i].toInt() != 0
        }
        val r = ceil(padM / cell).toInt().coerceIn(1, 24)
        val i0 = max(0, i - r)
        val i1 = min(nx - 1, i + r)
        val j0 = max(0, j - r)
        val j1 = min(ny - 1, j + r)
        for (yy in j0..j1) {
            val row = yy * nx
            for (xx in i0..i1) {
                if (mask[row + xx].toInt() != 0) return true
            }
        }
        return false
    }

    /** Distance in metres from ([x], [y]) to the axis-aligned floor box (0 when inside). */
    fun boxDistance(x: Double, y: Double): Double {
        val dx = max(0.0, max(minX - x, x - maxX))
        val dy = max(0.0, max(minY - y, y - maxY))
        return hypot(dx, dy)
    }

    companion object {
        const val AO_RANGE_M = 4.0
        private const val MARGIN_M = 8.0
        private const val MAX_CELLS = 180_000
        private const val MAX_CELLS_LOW_RAM = 80_000
        private const val MIN_OUTLINE_AREA = 24.0

        /**
         * Builds the spatial field for [levelId] (`z` in metres). Underground levels close gaps across nearby tracks
         * and corridors so the open pit reads as a clean excavation without jagged slivers.
         */
        fun build(
            levelId: Double,
            z: Double,
            slabs: List<StationSolid.Slab>,
            rooms: List<StationSolid.Room>,
            walls: List<StationSolid.Wall>,
            avWalls: List<StationSolid.AvLine>,
            tracks: List<List<XY>>,
            platforms: List<Station3D.Area>,
            lowMemory: Boolean = false,
        ): LevelField {
            var minX = Double.POSITIVE_INFINITY
            var minY = Double.POSITIVE_INFINITY
            var maxX = Double.NEGATIVE_INFINITY
            var maxY = Double.NEGATIVE_INFINITY
            fun grow(p: XY) {
                if (!p.x.isFinite() || !p.y.isFinite()) return
                if (p.x < minX) minX = p.x
                if (p.x > maxX) maxX = p.x
                if (p.y < minY) minY = p.y
                if (p.y > maxY) maxY = p.y
            }

            val slabPolys = ArrayList<List<List<XY>>>(slabs.size)
            for (s in slabs) {
                val outer = s.rings.firstOrNull() ?: continue
                if (outer.size < 3) continue
                outer.forEach(::grow)
                slabPolys.add(s.rings)
            }
            for (p in platforms) {
                if (p.ring.size >= 3) p.ring.forEach(::grow)
            }
            for (r in rooms) {
                if (r.ring.size >= 3) r.ring.forEach(::grow)
            }
            for (t in tracks) {
                t.forEach(::grow)
            }
            if (!minX.isFinite()) {
                return LevelField(
                    x0 = -10.0,
                    y0 = -10.0,
                    cell = 2.0,
                    nx = 10,
                    ny = 10,
                    mask = ByteArray(100),
                    beside = ByteArray(100) { 255.toByte() },
                    outlineRings = emptyList(),
                    minX = 0.0,
                    minY = 0.0,
                    maxX = 0.0,
                    maxY = 0.0,
                )
            }

            val underground = z < -0.5 || levelId < -0.05
            val pad = if (underground) MARGIN_M else 5.0
            val x0 = minX - pad
            val y0 = minY - pad
            val w = (maxX - minX) + pad * 2.0
            val h = (maxY - minY) + pad * 2.0
            val maxCells = if (lowMemory) MAX_CELLS_LOW_RAM else MAX_CELLS
            val cell = max(1.0, sqrt(w * h / maxCells.toDouble()))
            val nx = ceil(w / cell).toInt().coerceAtLeast(4)
            val ny = ceil(h / cell).toInt().coerceAtLeast(4)

            val floorGrid = FloatArray(nx * ny)
            for (rings in slabPolys) {
                rasterizePolyWithHoles(rings, x0, y0, cell, nx, ny, floorGrid)
            }
            for (p in platforms) {
                if (p.ring.size >= 3) {
                    rasterizePolyWithHoles(listOf(p.ring) + p.holes, x0, y0, cell, nx, ny, floorGrid)
                }
            }
            for (r in rooms) {
                if (r.ring.size >= 3) rasterizeRingFill(r.ring, x0, y0, cell, nx, ny, floorGrid)
            }

            // Cut mask includes tracks (widened to corridor/track-bed width) and closes narrow gaps for pit clarity.
            val cutGrid = floorGrid.copyOf()
            val trackHalf = 2.4
            for (line in tracks) {
                rasterizePolyline(line, trackHalf, x0, y0, cell, nx, ny, cutGrid)
            }

            val dilateR = max(1, ceil((if (underground) 3.0 else 1.5) / cell).toInt())
            val erodeR = max(1, ceil((if (underground) 1.5 else 0.8) / cell).toInt())
            fun close(grid: FloatArray): FloatArray {
                val wide = morph(morph(grid, nx, ny, dilateR, true, true), nx, ny, dilateR, false, true)
                return morph(morph(wide, nx, ny, erodeR, true, false), nx, ny, erodeR, false, false)
            }
            val closed = close(cutGrid)
            // In the street the tracks of the trams run round whole blocks: these are not the station's to take away.
            val outlined = if (underground) closed else close(floorGrid)

            // Smooth contours for pit rim & 2D cut outline.
            val tol = max(1.1, cell * 1.25)
            val rawRings =
                marchingRings(outlined, nx, ny, 0.5f).mapNotNull { gRing ->
                    val world = gRing.map { p -> XY(x0 + (p.x + 0.5) * cell, y0 + (p.y + 0.5) * cell) }
                    val smoothed = smoothClosedRing(simplifyClosedRing(world, tol), iterations = 2)
                    if (smoothed.size >= 3 && abs(signedArea(smoothed)) >= MIN_OUTLINE_AREA) {
                        ensureCcw(smoothed)
                    } else null
                }
            // Keep only outer rings (discard tiny interior islands enclosed by a larger ring).
            val outlineRings = rawRings.filter { ring ->
                val area = abs(signedArea(ring))
                rawRings.none { other ->
                    other !== ring && abs(signedArea(other)) > area && pointInRing(ring[0].x, ring[0].y, other)
                }
            }

            val mask = ByteArray(nx * ny) { idx -> if (closed[idx] >= 0.5f) 1 else 0 }

            // Compute beside AO distance field (0..AO_RANGE_M) from walls, rooms, and floor edges.
            val obstacle = FloatArray(nx * ny)
            // Floor boundary pixels are AO seeds.
            for (j in 1 until ny - 1) {
                val row = j * nx
                for (i in 1 until nx - 1) {
                    val v = floorGrid[row + i] >= 0.5f
                    if (
                        v &&
                            (floorGrid[row + i - 1] < 0.5f ||
                                floorGrid[row + i + 1] < 0.5f ||
                                floorGrid[row - nx + i] < 0.5f ||
                                floorGrid[row + nx + i] < 0.5f)
                    ) {
                        obstacle[row + i] = 1f
                    }
                }
            }
            for (wall in walls) {
                if (wall.kind == "wall" || wall.kind == "edge") {
                    rasterizePolyline(wall.line, max(0.6, cell * 0.55), x0, y0, cell, nx, ny, obstacle)
                }
            }
            for (wall in avWalls) {
                rasterizePolyline(wall.line, max(0.6, cell * 0.55), x0, y0, cell, nx, ny, obstacle)
            }
            for (room in rooms) {
                if (room.ring.size >= 3) {
                    val closedLoop = room.ring + room.ring.first()
                    rasterizePolyline(closedLoop, max(0.6, cell * 0.55), x0, y0, cell, nx, ny, obstacle)
                }
            }
            val beside = distanceField(obstacle, nx, ny, cell, AO_RANGE_M)

            return LevelField(
                x0 = x0,
                y0 = y0,
                cell = cell,
                nx = nx,
                ny = ny,
                mask = mask,
                beside = beside,
                outlineRings = outlineRings,
                minX = minX,
                minY = minY,
                maxX = maxX,
                maxY = maxY,
            )
        }

        /** Signed area of a 2D ring (positive = CCW). */
        internal fun signedArea(ring: List<XY>): Double {
            if (ring.size < 3) return 0.0
            var s = 0.0
            var j = ring.lastIndex
            for (i in ring.indices) {
                s += ring[j].x * ring[i].y - ring[i].x * ring[j].y
                j = i
            }
            return s * 0.5
        }

        internal fun ensureCcw(ring: List<XY>): List<XY> = if (signedArea(ring) < 0.0) ring.asReversed() else ring

        internal fun pointInRing(px: Double, py: Double, ring: List<XY>): Boolean {
            var inside = false
            var j = ring.lastIndex
            for (i in ring.indices) {
                val a = ring[i]
                val b = ring[j]
                if ((a.y > py) != (b.y > py) && px < (b.x - a.x) * (py - a.y) / (b.y - a.y) + a.x) {
                    inside = !inside
                }
                j = i
            }
            return inside
        }

        private fun rasterizeRingFill(
            ring: List<XY>,
            x0: Double,
            y0: Double,
            cell: Double,
            nx: Int,
            ny: Int,
            out: FloatArray,
        ) {
            rasterizePolyWithHoles(listOf(ring), x0, y0, cell, nx, ny, out)
        }

        private fun rasterizePolyWithHoles(
            rings: List<List<XY>>,
            x0: Double,
            y0: Double,
            cell: Double,
            nx: Int,
            ny: Int,
            out: FloatArray,
        ) {
            if (rings.isEmpty()) return
            var minY = Double.POSITIVE_INFINITY
            var maxY = Double.NEGATIVE_INFINITY
            for (p in rings[0]) {
                if (p.y < minY) minY = p.y
                if (p.y > maxY) maxY = p.y
            }
            val j0 = max(0, floor((minY - y0) / cell).toInt())
            val j1 = min(ny - 1, ceil((maxY - y0) / cell).toInt())
            val xs = ArrayList<Double>(16)
            for (j in j0..j1) {
                val y = y0 + (j + 0.5) * cell
                xs.clear()
                for (ring in rings) {
                    if (ring.size < 3) continue
                    var k = ring.lastIndex
                    for (i in ring.indices) {
                        val a = ring[k]
                        val b = ring[i]
                        if ((a.y > y) != (b.y > y)) {
                            xs.add(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x))
                        }
                        k = i
                    }
                }
                if (xs.size < 2) continue
                xs.sort()
                val row = j * nx
                var i = 0
                while (i + 1 < xs.size) {
                    val c0 = max(0, ceil((xs[i] - x0) / cell - 0.5).toInt())
                    val c1 = min(nx - 1, floor((xs[i + 1] - x0) / cell - 0.5).toInt())
                    for (c in c0..c1) out[row + c] = 1f
                    i += 2
                }
            }
        }

        private fun rasterizePolyline(
            line: List<XY>,
            halfWidth: Double,
            x0: Double,
            y0: Double,
            cell: Double,
            nx: Int,
            ny: Int,
            out: FloatArray,
        ) {
            if (line.size < 2) return
            val r2 = halfWidth * halfWidth
            for (s in 0 until line.lastIndex) {
                val a = line[s]
                val b = line[s + 1]
                val dx = b.x - a.x
                val dy = b.y - a.y
                val len2 = dx * dx + dy * dy
                val i0 = max(0, floor((min(a.x, b.x) - halfWidth - x0) / cell).toInt())
                val i1 = min(nx - 1, ceil((max(a.x, b.x) + halfWidth - x0) / cell).toInt())
                val j0 = max(0, floor((min(a.y, b.y) - halfWidth - y0) / cell).toInt())
                val j1 = min(ny - 1, ceil((max(a.y, b.y) + halfWidth - y0) / cell).toInt())
                for (j in j0..j1) {
                    val py = y0 + (j + 0.5) * cell
                    val row = j * nx
                    for (i in i0..i1) {
                        val px = x0 + (i + 0.5) * cell
                        val t =
                            if (len2 > 1e-9) (((px - a.x) * dx + (py - a.y) * dy) / len2).coerceIn(0.0, 1.0) else 0.0
                        val qx = a.x + dx * t - px
                        val qy = a.y + dy * t - py
                        if (qx * qx + qy * qy <= r2) out[row + i] = 1f
                    }
                }
            }
        }

        private fun morph(
            g: FloatArray,
            nx: Int,
            ny: Int,
            r: Int,
            alongX: Boolean,
            dilate: Boolean,
        ): FloatArray {
            val out = FloatArray(g.size)
            val n = if (alongX) nx else ny
            val m = if (alongX) ny else nx
            for (line in 0 until m) {
                for (k in 0 until n) {
                    var v = g[if (alongX) line * nx + k else k * nx + line]
                    val lo = max(0, k - r)
                    val hi = min(n - 1, k + r)
                    for (p in lo..hi) {
                        val s = g[if (alongX) line * nx + p else p * nx + line]
                        v = if (dilate) max(v, s) else min(v, s)
                    }
                    out[if (alongX) line * nx + k else k * nx + line] = v
                }
            }
            return out
        }

        /** Two-pass Chamfer (3-4) distance transform in metres, packed into 0..255 over [0, rangeM]. */
        private fun distanceField(
            seeds: FloatArray,
            nx: Int,
            ny: Int,
            cell: Double,
            rangeM: Double,
        ): ByteArray {
            val inf = (rangeM / cell + 4.0).toFloat()
            val d = FloatArray(nx * ny) { idx -> if (seeds[idx] >= 0.5f) 0f else inf }
            val diag = 1.4142135f
            for (j in 0 until ny) {
                val row = j * nx
                for (i in 0 until nx) {
                    var v = d[row + i]
                    if (v == 0f) continue
                    if (i > 0) v = min(v, d[row + i - 1] + 1f)
                    if (j > 0) {
                        v = min(v, d[row - nx + i] + 1f)
                        if (i > 0) v = min(v, d[row - nx + i - 1] + diag)
                        if (i + 1 < nx) v = min(v, d[row - nx + i + 1] + diag)
                    }
                    d[row + i] = v
                }
            }
            for (j in ny - 1 downTo 0) {
                val row = j * nx
                for (i in nx - 1 downTo 0) {
                    var v = d[row + i]
                    if (v == 0f) continue
                    if (i + 1 < nx) v = min(v, d[row + i + 1] + 1f)
                    if (j + 1 < ny) {
                        v = min(v, d[row + nx + i] + 1f)
                        if (i > 0) v = min(v, d[row + nx + i - 1] + diag)
                        if (i + 1 < nx) v = min(v, d[row + nx + i + 1] + diag)
                    }
                    d[row + i] = v
                }
            }
            val scale = (cell / rangeM).toFloat()
            return ByteArray(nx * ny) { idx ->
                val norm = (d[idx] * scale).coerceIn(0f, 1f)
                (norm * 255f).roundToInt().toByte()
            }
        }

        private fun marchingRings(g: FloatArray, nx: Int, ny: Int, level: Float): List<List<XY>> {
            val pointByKey = HashMap<Long, XY>()
            fun edgeKey(horiz: Boolean, i: Int, j: Int): Long =
                ((if (horiz) 1L else 0L) shl 40) or ((i.toLong() and 0xfffffL) shl 20) or (j.toLong() and 0xfffffL)

            fun cross(horiz: Boolean, i: Int, j: Int): Long {
                val k = edgeKey(horiz, i, j)
                if (k !in pointByKey) {
                    val a = g[j * nx + i]
                    val b = if (horiz) g[j * nx + i + 1] else g[(j + 1) * nx + i]
                    val denom = b - a
                    val t = if (abs(denom) > 1e-9f) ((level - a) / denom).toDouble() else 0.5
                    pointByKey[k] = if (horiz) XY(i + t, j.toDouble()) else XY(i.toDouble(), j + t)
                }
                return k
            }

            val segA = ArrayList<Long>()
            val segB = ArrayList<Long>()
            fun addSeg(u: Long, v: Long) {
                segA.add(u)
                segB.add(v)
            }
            for (j in 0 until ny - 1) for (i in 0 until nx - 1) {
                val c =
                    (if (g[j * nx + i] >= level) 1 else 0) or
                        (if (g[j * nx + i + 1] >= level) 2 else 0) or
                        (if (g[(j + 1) * nx + i + 1] >= level) 4 else 0) or
                        (if (g[(j + 1) * nx + i] >= level) 8 else 0)
                if (c == 0 || c == 15) continue
                when (c) {
                    1,
                    14 -> addSeg(cross(false, i, j), cross(true, i, j))
                    2,
                    13 -> addSeg(cross(true, i, j), cross(false, i + 1, j))
                    3,
                    12 -> addSeg(cross(false, i, j), cross(false, i + 1, j))
                    4,
                    11 -> addSeg(cross(false, i + 1, j), cross(true, i, j + 1))
                    6,
                    9 -> addSeg(cross(true, i, j), cross(true, i, j + 1))
                    7,
                    8 -> addSeg(cross(false, i, j), cross(true, i, j + 1))
                    5 -> {
                        addSeg(cross(false, i, j), cross(true, i, j + 1))
                        addSeg(cross(true, i, j), cross(false, i + 1, j))
                    }
                    10 -> {
                        addSeg(cross(false, i, j), cross(true, i, j))
                        addSeg(cross(false, i + 1, j), cross(true, i, j + 1))
                    }
                }
            }
            if (segA.isEmpty()) return emptyList()

            val adj = HashMap<Long, IntArray>(segA.size * 2)
            val adjCount = HashMap<Long, Int>(segA.size * 2)
            for (s in segA.indices) {
                for (k in 0..1) {
                    val node = if (k == 0) segA[s] else segB[s]
                    val cnt = adjCount[node] ?: 0
                    val arr = adj.getOrPut(node) { IntArray(2) { -1 } }
                    if (cnt < arr.size) {
                        arr[cnt] = s
                        adjCount[node] = cnt + 1
                    } else {
                        val grown = arr.copyOf(cnt + 2)
                        grown[cnt] = s
                        adj[node] = grown
                        adjCount[node] = cnt + 1
                    }
                }
            }

            val used = BooleanArray(segA.size)
            val rings = ArrayList<List<XY>>()
            for (s0 in segA.indices) {
                if (used[s0]) continue
                val ring = ArrayList<XY>()
                var s = s0
                var from = segA[s0]
                while (!used[s]) {
                    used[s] = true
                    pointByKey[from]?.let(ring::add)
                    val to = if (segA[s] == from) segB[s] else segA[s]
                    val list = adj[to]
                    val cnt = adjCount[to] ?: 0
                    var next = -1
                    if (list != null) {
                        for (idx in 0 until cnt) {
                            val cand = list[idx]
                            if (cand >= 0 && !used[cand]) {
                                next = cand
                                break
                            }
                        }
                    }
                    from = to
                    if (next < 0) break
                    s = next
                }
                if (ring.size >= 3) rings.add(ring)
            }
            return rings
        }

        private fun simplifyPolyline(line: List<XY>, tol: Double): List<XY> {
            if (line.size < 3) return line
            val keep = BooleanArray(line.size)
            keep[0] = true
            keep[line.lastIndex] = true
            val stack = IntArray(line.size * 2)
            var top = 0
            stack[top++] = 0
            stack[top++] = line.lastIndex
            while (top > 0) {
                val j = stack[--top]
                val i = stack[--top]
                val a = line[i]
                val b = line[j]
                val dx = b.x - a.x
                val dy = b.y - a.y
                val len = hypot(dx, dy)
                var far = -1
                var worst = tol
                for (k in i + 1 until j) {
                    val p = line[k]
                    val d =
                        if (len > 1e-12) abs(dy * p.x - dx * p.y + b.x * a.y - b.y * a.x) / len
                        else hypot(p.x - a.x, p.y - a.y)
                    if (d > worst) {
                        worst = d
                        far = k
                    }
                }
                if (far >= 0) {
                    keep[far] = true
                    stack[top++] = i
                    stack[top++] = far
                    stack[top++] = far
                    stack[top++] = j
                }
            }
            return line.indices.filter { keep[it] }.map { line[it] }
        }

        private fun simplifyClosedRing(ring: List<XY>, tol: Double): List<XY> {
            if (ring.size < 5) return ring
            var far = 0
            var best = -1.0
            val p0 = ring[0]
            for (i in 1 until ring.size) {
                val d = hypot(ring[i].x - p0.x, ring[i].y - p0.y)
                if (d > best) {
                    best = d
                    far = i
                }
            }
            val first = simplifyPolyline(ring.subList(0, far + 1), tol)
            val secondIn = ArrayList<XY>(ring.size - far + 1)
            for (i in far until ring.size) secondIn.add(ring[i])
            secondIn.add(p0)
            val second = simplifyPolyline(secondIn, tol)
            val out = ArrayList<XY>(first.size + second.size - 2)
            for (i in 0 until first.size - 1) out.add(first[i])
            for (i in 0 until second.size - 1) out.add(second[i])
            return out
        }

        private fun smoothClosedRing(ring: List<XY>, iterations: Int): List<XY> {
            if (ring.size < 3) return ring
            val sharpRad = 55.0 * PI / 180.0
            fun turn(a: XY, b: XY, c: XY): Double {
                val d = atan2(c.y - b.y, c.x - b.x) - atan2(b.y - a.y, b.x - a.x)
                return abs(atan2(sin(d), cos(d)))
            }
            var pts = ring.mapIndexed { i, p ->
                val prev = ring[(i + ring.size - 1) % ring.size]
                val next = ring[(i + 1) % ring.size]
                p to (turn(prev, p, next) > sharpRad)
            }
            repeat(iterations) {
                val out = ArrayList<Pair<XY, Boolean>>(pts.size * 2)
                for (i in pts.indices) {
                    val (a, keepA) = pts[i]
                    val (b, keepB) = pts[(i + 1) % pts.size]
                    if (keepA) out.add(a to true)
                    else out.add(XY(a.x * 0.75 + b.x * 0.25, a.y * 0.75 + b.y * 0.25) to false)
                    if (!keepB) out.add(XY(a.x * 0.25 + b.x * 0.75, a.y * 0.25 + b.y * 0.75) to false)
                }
                pts = out
            }
            return pts.map { it.first }
        }
    }
}
