package app.omniroute.santiago.map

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

internal data class StationPoint(val x: Double, val y: Double, val z: Double)

internal data class FloorPlate(val z: Double, val rings: List<IntArray>)

/**
 * Ready for projection. Faces, lines, floors and the frosted ground veil share welded vertex indices. Underground
 * geometry (`z < -1.5 m`) comes first in every index array so the painter can render in three passes (underground ->
 * frosted ground veil -> above-ground), matching `src/ghost-geometry.ts` and `src/app/ghost-layer.ts`.
 *
 * The low eight bits of a face's shade are its illumination. Bit 8 distinguishes a roof from a wall. Segment arrays
 * store vertex index pairs ordered along chained polylines so the painter strokes continuous paths without overlapping
 * round caps.
 */
internal class StationMesh(
    val key: String,
    val frame: StationFrame,
    val vertices: FloatArray,
    val triangles: IntArray,
    val shades: IntArray,
    val outlines: IntArray,
    val creases: IntArray,
    val plates: List<FloorPlate>,
    val links: IntArray,
    val walls: IntArray,
    val roofSamples: List<StationPoint>,
    val credits: List<String>,
    val profile: StationProfile?,
    val underTriangles: Int = 0,
    val underOutlines: Int = 0,
    val underCreases: Int = 0,
    val underLinks: Int = 0,
    val underWalls: Int = 0,
    val columns: IntArray = IntArray(0),
    val underColumns: Int = 0,
    val veil: List<List<IntArray>> = emptyList(),
    val footprints: List<List<StationPoint>> = emptyList(),
) {
    val hasUnder: Boolean =
        underTriangles > 0 ||
            underOutlines > 0 ||
            underCreases > 0 ||
            underLinks > 0 ||
            underWalls > 0 ||
            underColumns > 0 ||
            plates.any { it.z < UNDER_GROUND }
}

/** Geometry common to hand-picked station shells, swissBUILDINGS3D exteriors and measured volumes. */
internal class StationMeshBuilder(
    private val key: String,
    private val frame: StationFrame,
) {
    private val points = ArrayList<StationPoint>()
    private val byCell = HashMap<Long, Int>()
    private val faces = HashSet<Long>()
    private val underWallsTris = ArrayList<Int>()
    private val underWallsShades = ArrayList<Int>()
    private val underRoofsTris = ArrayList<Int>()
    private val underRoofsShades = ArrayList<Int>()
    private val overWallsTris = ArrayList<Int>()
    private val overWallsShades = ArrayList<Int>()
    private val overRoofsTris = ArrayList<Int>()
    private val overRoofsShades = ArrayList<Int>()
    private val rawOutlines = ArrayList<Int>()
    private val rawCreases = ArrayList<Int>()
    private val plates = ArrayList<FloorPlate>()
    private val profileBoxes = ArrayList<FloorBox>()
    private val belowSlabs = ArrayList<List<StationPoint>>()
    private val stationFloors = ArrayList<List<StationPoint>>()
    private val outside = ArrayList<List<StationPoint>>()
    private val links = ArrayList<Int>()
    private val walls = ArrayList<Int>()
    private val columns = ArrayList<Int>()
    private val primaryRoofSamples = ArrayList<Pair<Double, StationPoint>>()
    private val cellRoofSamples = HashMap<Long, Pair<Double, StationPoint>>()

    private class LocalTri(
        val a: StationPoint,
        val b: StationPoint,
        val c: StationPoint,
        val normal: StationPoint,
    )

    private class LocalEdge(
        val a: Int,
        val b: Int,
        val third: StationPoint,
        firstNormal: StationPoint,
    ) {
        val normals = ArrayList<StationPoint>(2).apply { add(firstNormal) }
        var faceCount = 1
    }

    // Duplicate faces are common, as are coordinates that differ only by rounding. Weld within
    // the same 5 cm cell, then deduplicate faces regardless of winding. Each axis fits in 21 bits.
    private fun vertex(p: StationPoint): Int {
        require(p.x in -10000.0..10000.0 && p.y in -10000.0..10000.0 && p.z in -500.0..500.0)
        fun cell(value: Double) = (value * 20).roundToInt().toLong() and 0x1fffff
        val id = (cell(p.x) shl 42) or (cell(p.y) shl 21) or cell(p.z)
        return byCell.getOrPut(id) {
            require(points.size < MAX_VERTICES)
            points.add(p)
            points.lastIndex
        }
    }

    private fun addTriangle(a: Int, b: Int, c: Int, roof: Boolean, light: Double, under: Boolean) {
        val shade = (light * 255).roundToInt().coerceIn(0, 255) + if (roof) 256 else 0
        val count = underWallsShades.size + underRoofsShades.size + overWallsShades.size + overRoofsShades.size
        require(count < MAX_TRIANGLES)
        val triTarget: ArrayList<Int>
        val shadeTarget: ArrayList<Int>
        if (under) {
            if (roof) {
                triTarget = underRoofsTris
                shadeTarget = underRoofsShades
            } else {
                triTarget = underWallsTris
                shadeTarget = underWallsShades
            }
        } else {
            if (roof) {
                triTarget = overRoofsTris
                shadeTarget = overRoofsShades
            } else {
                triTarget = overWallsTris
                shadeTarget = overWallsShades
            }
        }
        triTarget.add(a)
        triTarget.add(b)
        triTarget.add(c)
        shadeTarget.add(shade)
    }

    private fun recordRoofSample(area2: Double, p: StationPoint) {
        val cx = floor(p.x / ROOF_SAMPLE_CELL).toLong()
        val cy = floor(p.y / ROOF_SAMPLE_CELL).toLong()
        val cellKey = (cx shl 32) or (cy and 0xffffffffL)
        val existing = cellRoofSamples[cellKey]
        if (existing == null || area2 > existing.first) cellRoofSamples[cellKey] = area2 to p
    }

    /** Direct slab ring (used by tests or already-clean shapes). */
    fun plate(z: Double, rings: List<List<StationPoint>>) {
        if (z == 0.0 || (rings.firstOrNull()?.size ?: 0) < 3) return
        val valid = rings.filter { it.size >= 3 }
        if (valid.isEmpty()) return
        profileBoxes.add(FloorBox(z, valid.first()))
        if (z < UNDER_GROUND) belowSlabs.add(valid.first())
        val contours = valid.map { ring -> IntArray(ring.size) { vertex(ring[it]) } }
        plates.add(FloorPlate(z, contours))
    }

    /**
     * Merges a level's raw slab pieces into clean unified floor plates (like `floorShapes()` in `ghost-geometry.ts`),
     * while keeping each original measured slab's bounds for `StationProfile`.
     */
    fun mergedLevel(z: Double, rawRings: List<List<StationPoint>>) {
        if (abs(z) < 0.01 || rawRings.isEmpty()) return
        val valid = rawRings.filter { it.size >= 3 }
        if (valid.isEmpty()) return
        for (ring in valid) {
            profileBoxes.add(FloorBox(z, ring))
            if (z < UNDER_GROUND) belowSlabs.add(ring)
        }
        val shapes = floorShapes(valid)
        if (shapes.isEmpty()) return
        val outers = shapes.filter { !it.hole }
        val holes = shapes.filter { it.hole }
        val holeOwner = HashMap<MergedShape, ArrayList<MergedShape>>()
        for (h in holes) {
            if (h.ring.isEmpty()) continue
            val owner =
                outers.filter { inRing(h.ring[0].x, h.ring[0].y, it.ring) }.minByOrNull { abs(ringArea(it.ring)) }
            if (owner != null) holeOwner.getOrPut(owner) { ArrayList() }.add(h)
        }
        for (outer in outers) {
            val attached = holeOwner[outer].orEmpty()
            val rings = ArrayList<IntArray>(1 + attached.size)
            rings.add(IntArray(outer.ring.size) { vertex(StationPoint(outer.ring[it].x, outer.ring[it].y, z)) })
            for (h in attached) {
                rings.add(IntArray(h.ring.size) { vertex(StationPoint(h.ring[it].x, h.ring[it].y, z)) })
            }
            plates.add(FloorPlate(z, rings))
        }
    }

    /** Registers the station's own above-ground floor footprints (for fallback volume ownership). */
    fun stationFloors(rings: List<List<StationPoint>>) {
        for (ring in rings) if (ring.size >= 3) stationFloors.add(ring)
    }

    fun path(line: List<StationPoint>, connector: Boolean) {
        val target = if (connector) links else walls
        for (i in 1 until line.size) {
            val a = vertex(line[i - 1])
            val b = vertex(line[i])
            if (a != b) {
                target.add(a)
                target.add(b)
            }
        }
    }

    fun wall(line: List<StationPoint>) {
        if (line.size < 2) return
        val simplified = simplifyLine(line, SIMPLIFY)
        path(simplified, connector = false)
    }

    fun room(ring: List<StationPoint>) {
        if (ring.size < 3 || abs(ringArea(ring)) < MIN_ROOM) return
        val smoothed = outlineRing(ring, SIMPLIFY)
        if (smoothed.size < 3) return
        for (i in smoothed.indices) {
            val a = vertex(smoothed[i])
            val b = vertex(smoothed[(i + 1) % smoothed.size])
            if (a != b) {
                walls.add(a)
                walls.add(b)
            }
        }
    }

    fun column(base: StationPoint, top: StationPoint) {
        val a = vertex(base)
        val b = vertex(top)
        if (a != b) {
            columns.add(a)
            columns.add(b)
        }
    }

    /**
     * Adds a fallback measured building or canopy volume (matching `volume()` in `ghost-geometry.ts`) only when it
     * belongs to the station and is not already covered by a surveyed exterior mesh.
     */
    fun volume(
        ring: List<StationPoint>,
        base: Double,
        top: Double,
        canopy: Boolean,
        ownShell: Boolean = false,
    ): Boolean {
        if (ring.size < 3 || !base.isFinite() || !top.isFinite() || top < base) return false
        if (abs(ringArea(ring)) < MIN_BUILDING) return false
        if (!ownShell && (stationFloors.isEmpty() || ringOverlap(ring, stationFloors) < 0.5)) return false
        if (outside.isNotEmpty() && ringOverlap(ring, outside) >= 0.5) return false

        val smoothed = outlineRing(ring, SIMPLIFY)
        if (smoothed.size < 3) return false
        val topPts = smoothed.map { StationPoint(it.x, it.y, top) }
        val topIds = IntArray(topPts.size) { vertex(topPts[it]) }
        for (i in topIds.indices) {
            val a = topIds[i]
            val b = topIds[(i + 1) % topIds.size]
            if (a != b) {
                rawOutlines.add(a)
                rawOutlines.add(b)
            }
        }
        val roofTris = triangulateRing(smoothed)
        var bestArea = 0.0
        var bestSample: StationPoint? = null
        val roofUnder = top < UNDER_GROUND
        for (tri in roofTris) {
            val a = vertex(StationPoint(tri.a.x, tri.a.y, top))
            val b = vertex(StationPoint(tri.b.x, tri.b.y, top))
            val c = vertex(StationPoint(tri.c.x, tri.c.y, top))
            if (a == b || b == c || a == c) continue
            val area2 = abs((tri.b.x - tri.a.x) * (tri.c.y - tri.a.y) - (tri.b.y - tri.a.y) * (tri.c.x - tri.a.x))
            if (area2 < 1e-6) continue
            addTriangle(a, b, c, roof = true, light = LIGHT_Z, under = roofUnder)
            if (top > 0.0) {
                val sample = StationPoint((tri.a.x + tri.b.x + tri.c.x) / 3.0, (tri.a.y + tri.b.y + tri.c.y) / 3.0, top)
                recordRoofSample(area2, sample)
                if (area2 > bestArea) {
                    bestArea = area2
                    bestSample = sample
                }
            }
        }
        if (bestSample != null) primaryRoofSamples.add(bestArea to bestSample)

        if (!canopy && top - base > 0.05) {
            val baseIds = IntArray(smoothed.size) { vertex(StationPoint(smoothed[it].x, smoothed[it].y, base)) }
            val wallUnder = top < UNDER_GROUND
            for (i in smoothed.indices) {
                val j = (i + 1) % smoothed.size
                val b0 = baseIds[i]
                val b1 = baseIds[j]
                val t0 = topIds[i]
                val t1 = topIds[j]
                if (b0 != b1) {
                    rawOutlines.add(b0)
                    rawOutlines.add(b1)
                }
                val p = smoothed[i]
                val q = smoothed[j]
                val dx = q.x - p.x
                val dy = q.y - p.y
                val len = hypot(dx, dy)
                if (len < 1e-6) continue
                val nx = dy / len
                val ny = -dx / len
                val light = abs(LIGHT_X * nx + LIGHT_Y * ny).coerceAtMost(1.0)
                if (b0 != b1 && b1 != t1 && b0 != t1)
                    addTriangle(b0, b1, t1, roof = false, light = light, under = wallUnder)
                if (b0 != t1 && t1 != t0 && b0 != t0)
                    addTriangle(b0, t1, t0, roof = false, light = light, under = wallUnder)
            }
            for (cornerIndex in sharpCornerIndices(smoothed)) {
                val b0 = baseIds[cornerIndex]
                val t0 = topIds[cornerIndex]
                if (b0 != t0) {
                    rawCreases.add(b0)
                    rawCreases.add(t0)
                }
            }
        }
        outside.add(ring)
        return true
    }

    fun exterior(positions: List<StationPoint>, indices: IntArray) {
        require(indices.size % 3 == 0 && indices.all { it in positions.indices })
        if (positions.isEmpty() || indices.isEmpty()) return
        if (outside.isNotEmpty() && meshOverlap(positions, outside) >= 0.5) return

        val ids = IntArray(positions.size) { vertex(positions[it]) }
        val localTris = ArrayList<LocalTri>(indices.size / 3)
        val localEdges = HashMap<Long, LocalEdge>(indices.size)
        var largestRoof = 0.0
        var sample: StationPoint? = null

        var minX = Double.POSITIVE_INFINITY
        var minY = Double.POSITIVE_INFINITY
        var maxX = Double.NEGATIVE_INFINITY
        var maxY = Double.NEGATIVE_INFINITY

        for (i in indices.indices step 3) {
            val a = ids[indices[i]]
            val b = ids[indices[i + 1]]
            val c = ids[indices[i + 2]]
            if (a == b || b == c || a == c) continue
            val first = minOf(a, b, c)
            val last = maxOf(a, b, c)
            val middle = a + b + c - first - last
            val faceId = (first.toLong() shl 42) or (middle.toLong() shl 21) or last.toLong()
            if (!faces.add(faceId)) continue

            val p = points[a]
            val q = points[b]
            val r = points[c]
            val ux = q.x - p.x
            val uy = q.y - p.y
            val uz = q.z - p.z
            val vx = r.x - p.x
            val vy = r.y - p.y
            val vz = r.z - p.z
            val nx = uy * vz - uz * vy
            val ny = uz * vx - ux * vz
            val nz = ux * vy - uy * vx
            val len = sqrt(nx * nx + ny * ny + nz * nz)
            if (len < 1e-6) continue
            val normal = StationPoint(nx / len, ny / len, nz / len)
            val light = abs(LIGHT_X * normal.x + LIGHT_Y * normal.y + LIGHT_Z * normal.z).coerceAtMost(1.0)
            val roof = abs(normal.z) > ROOF_NORMAL
            val under = maxOf(p.z, q.z, r.z) < UNDER_GROUND
            addTriangle(a, b, c, roof = roof, light = light, under = under)

            localTris.add(LocalTri(p, q, r, normal))
            if (p.x < minX) minX = p.x
            if (p.x > maxX) maxX = p.x
            if (q.x < minX) minX = q.x
            if (q.x > maxX) maxX = q.x
            if (r.x < minX) minX = r.x
            if (r.x > maxX) maxX = r.x
            if (p.y < minY) minY = p.y
            if (p.y > maxY) maxY = p.y
            if (q.y < minY) minY = q.y
            if (q.y > maxY) maxY = q.y
            if (r.y < minY) minY = r.y
            if (r.y > maxY) maxY = r.y

            addLocalEdge(localEdges, a, b, r, normal)
            addLocalEdge(localEdges, b, c, p, normal)
            addLocalEdge(localEdges, c, a, q, normal)

            // Record centroids inside actual roof triangles so MapLibre and detailed city buildings
            // can suppress opaque roofs beneath glass without hiding adjacent blocks or courtyards.
            if (roof && maxOf(p.z, q.z, r.z) > 0.0) {
                val area2 = abs(nz)
                val triSample = StationPoint((p.x + q.x + r.x) / 3.0, (p.y + q.y + r.y) / 3.0, (p.z + q.z + r.z) / 3.0)
                recordRoofSample(area2, triSample)
                if (area2 > largestRoof) {
                    largestRoof = area2
                    sample = triSample
                }
            }
        }
        if (localTris.isEmpty()) return
        if (sample != null) primaryRoofSamples.add(largestRoof to sample)

        // Spatial grid (4 m cells) to probe past open edges for coplanar T-junction seams.
        val triGrid = HashMap<Long, ArrayList<Int>>(localTris.size)
        for (ti in localTris.indices) {
            val t = localTris[ti]
            val gx0 = floor(minOf(t.a.x, t.b.x, t.c.x) / SEAM_CELL).toInt()
            val gx1 = floor(maxOf(t.a.x, t.b.x, t.c.x) / SEAM_CELL).toInt()
            val gy0 = floor(minOf(t.a.y, t.b.y, t.c.y) / SEAM_CELL).toInt()
            val gy1 = floor(maxOf(t.a.y, t.b.y, t.c.y) / SEAM_CELL).toInt()
            for (gx in gx0..gx1) for (gy in gy0..gy1) {
                val key = (gx.toLong() shl 32) or (gy.toLong() and 0xffffffffL)
                triGrid.getOrPut(key) { ArrayList(4) }.add(ti)
            }
        }

        for (e in localEdges.values) {
            val pa = points[e.a]
            val pb = points[e.b]
            if (abs(pa.z) < FOOT_HEIGHT && abs(pb.z) < FOOT_HEIGHT) continue
            val len = dist3(pa, pb)
            if (len < MIN_EDGE) continue
            val nCount = e.normals.size
            val major: Boolean
            if (nCount == 1) {
                // Two distinct coplanar faces sharing an edge are an internal triangulation seam.
                if (e.faceCount >= 2 || isCoplanarSeam(pa, pb, e.normals[0], e.third, localTris, triGrid)) continue
                major = abs(e.normals[0].z) > SLOPED_NORMAL
            } else if (nCount == 2) {
                val n0 = e.normals[0]
                val n1 = e.normals[1]
                val dot = n0.x * n1.x + n0.y * n1.y + n0.z * n1.z
                if (abs(dot) >= creaseThreshold) continue
                major = (abs(n0.z) > SLOPED_NORMAL) != (abs(n1.z) > SLOPED_NORMAL)
            } else {
                major = true
            }
            if (!major && len < MIN_FINE) continue
            val target = if (major) rawOutlines else rawCreases
            target.add(e.a)
            target.add(e.b)
        }

        // Trace horizontal footprint so overlapping subsequent meshes and fallback volumes skip it.
        if (minX.isFinite() && maxX > minX && maxY > minY) {
            outside.addAll(traceMeshFootprint(localTris, minX, minY, maxX, maxY))
        }
    }

    private fun addLocalEdge(
        map: HashMap<Long, LocalEdge>,
        a: Int,
        b: Int,
        third: StationPoint,
        normal: StationPoint,
    ) {
        val lo = minOf(a, b)
        val hi = maxOf(a, b)
        val key = (lo.toLong() shl 32) or (hi.toLong() and 0xffffffffL)
        val existing = map[key]
        if (existing == null) {
            map[key] = LocalEdge(lo, hi, third, normal)
            return
        }
        existing.faceCount++
        if (existing.normals.none { abs(it.x * normal.x + it.y * normal.y + it.z * normal.z) > 0.9999 }) {
            existing.normals.add(normal)
        }
    }

    /**
     * Surveyed roof slabs have a top and an underside (often subdivided differently). Keep one stroke per eave even
     * when the underside edge is split into subsegments or reversed.
     */
    private class Segment(val aId: Int, val bId: Int, val a: StationPoint, val b: StationPoint) {
        val mx = (a.x + b.x) / 2.0
        val my = (a.y + b.y) / 2.0
        val mz = (a.z + b.z) / 2.0
        val dx = b.x - a.x
        val dy = b.y - a.y
        val dz = b.z - a.z
        val length = sqrt(dx * dx + dy * dy + dz * dz)

        fun coveredBy(other: Segment): Boolean {
            val dot = dx * other.dx + dy * other.dy + dz * other.dz
            if (abs(dot) < 0.98 * length * other.length) return false
            val ux = mx - other.mx
            val uy = my - other.my
            val uz = mz - other.mz
            if (
                ux * ux + uy * uy + uz * uz < TWIN_DIST_SQ &&
                    abs(length - other.length) < max(TWIN_DIST, 0.2 * other.length)
            ) {
                return true
            }
            if (length <= other.length + TWIN_DIST) {
                return pointToSegmentDistSq(a, other.a, other.b) < TWIN_DIST_SQ &&
                    pointToSegmentDistSq(b, other.a, other.b) < TWIN_DIST_SQ
            }
            return false
        }
    }

    private fun MutableMap<Long, ArrayList<Segment>>.insert(segment: Segment): Boolean {
        val x0 = floor(min(segment.a.x, segment.b.x) / TWIN_CELL).toInt() - 1
        val x1 = floor(max(segment.a.x, segment.b.x) / TWIN_CELL).toInt() + 1
        val y0 = floor(min(segment.a.y, segment.b.y) / TWIN_CELL).toInt() - 1
        val y1 = floor(max(segment.a.y, segment.b.y) / TWIN_CELL).toInt() + 1
        for (gx in x0..x1) for (gy in y0..y1) {
            val bucket = get((gx.toLong() shl 32) or (gy.toLong() and 0xffffffffL)) ?: continue
            for (k in bucket.indices) {
                if (segment.coveredBy(bucket[k])) return false
            }
        }
        val ix0 = floor(min(segment.a.x, segment.b.x) / TWIN_CELL).toInt()
        val ix1 = floor(max(segment.a.x, segment.b.x) / TWIN_CELL).toInt()
        val iy0 = floor(min(segment.a.y, segment.b.y) / TWIN_CELL).toInt()
        val iy1 = floor(max(segment.a.y, segment.b.y) / TWIN_CELL).toInt()
        for (gx in ix0..ix1) for (gy in iy0..iy1) {
            getOrPut((gx.toLong() shl 32) or (gy.toLong() and 0xffffffffL)) { ArrayList(4) }.add(segment)
        }
        return true
    }

    private fun splitAndChain(pairs: List<Int>): Pair<IntArray, Int> {
        if (pairs.isEmpty()) return IntArray(0) to 0
        val under = ArrayList<Int>()
        val over = ArrayList<Int>()
        var i = 0
        while (i + 1 < pairs.size) {
            val a = pairs[i]
            val b = pairs[i + 1]
            i += 2
            val target = if (min(points[a].z, points[b].z) < UNDER_GROUND) under else over
            target.add(a)
            target.add(b)
        }
        val underChained = chainSegments(under, points)
        val overChained = chainSegments(over, points)
        val combined = IntArray(underChained.size + overChained.size)
        underChained.copyInto(combined, 0)
        overChained.copyInto(combined, underChained.size)
        return combined to underChained.size
    }

    fun finish(
        credits: List<String>,
        uics: Set<String> = emptySet(),
        levels: Map<Double, Double> = emptyMap(),
    ): StationMesh? {
        val totalTriCount = underWallsShades.size + underRoofsShades.size + overWallsShades.size + overRoofsShades.size
        if (totalTriCount == 0 && plates.isEmpty() && links.isEmpty() && rawOutlines.isEmpty()) return null

        // Deduplicate twin roof-slab edges longest-first so a full eave absorbs subdivided underside edges.
        // Outlines go first so a ridge coinciding with an eave is dropped.
        val kept = HashMap<Long, ArrayList<Segment>>()
        val dedupOutlines = ArrayList<Int>(rawOutlines.size)
        val dedupCreases = ArrayList<Int>(rawCreases.size)
        fun collect(raw: ArrayList<Int>, target: ArrayList<Int>, minLen: Double) {
            val segs = ArrayList<Segment>(raw.size / 2)
            var i = 0
            while (i + 1 < raw.size) {
                val a = raw[i]
                val b = raw[i + 1]
                i += 2
                val seg = Segment(a, b, points[a], points[b])
                if (seg.length >= minLen) segs.add(seg)
            }
            segs.sortByDescending { it.length }
            for (seg in segs) {
                if (!kept.insert(seg)) continue
                target.add(seg.aId)
                target.add(seg.bId)
            }
        }
        collect(rawOutlines, dedupOutlines, MIN_EDGE)
        collect(rawCreases, dedupCreases, MIN_FINE)

        val (outlinesArr, underOutlinesCount) = splitAndChain(dedupOutlines)
        val (creasesArr, underCreasesCount) = splitAndChain(dedupCreases)
        val (wallsArr, underWallsCount) = splitAndChain(walls)
        val (linksArr, underLinksCount) = splitAndChain(links)
        val (columnsArr, underColumnsCount) = splitAndChain(columns)

        // Generate 3 nested frosted-ground veil bands at z = 0 over underground slabs.
        val veilBands =
            if (belowSlabs.isEmpty() || points.size > MAX_VERTICES - 1_500) emptyList()
            else
                buildVeilBands(belowSlabs).map { band ->
                    band.mapNotNull { ring ->
                        if (points.size + ring.size >= MAX_VERTICES) null
                        else IntArray(ring.size) { vertex(StationPoint(ring[it].x, ring[it].y, 0.0)) }
                    }
                }

        // Pack triangles: [underWalls, underRoofs, overWalls, overRoofs] so roofs layer cleanly
        // above walls inside each single-pane glass pass.
        val trianglesArr = IntArray(totalTriCount * 3)
        val shadesArr = IntArray(totalTriCount)
        var tOut = 0
        var sOut = 0
        fun copyTris(tris: ArrayList<Int>, sh: ArrayList<Int>) {
            for (k in tris.indices) trianglesArr[tOut++] = tris[k]
            for (k in sh.indices) shadesArr[sOut++] = sh[k]
        }
        copyTris(underWallsTris, underWallsShades)
        copyTris(underRoofsTris, underRoofsShades)
        val underTrisCount = tOut
        copyTris(overWallsTris, overWallsShades)
        copyTris(overRoofsTris, overRoofsShades)

        // Prioritize roof samples: largest roof per distinct building first, then 45 m-spaced
        // samples (>= 35 m apart) so large multi-tile roofs are masked across all 120 m city cells.
        val orderedSamples = ArrayList<StationPoint>(primaryRoofSamples.size + cellRoofSamples.size)
        for ((_, p) in primaryRoofSamples.sortedByDescending { it.first }) orderedSamples.add(p)
        for ((_, p) in cellRoofSamples.values.sortedByDescending { it.first }) {
            if (orderedSamples.none { (p.x - it.x) * (p.x - it.x) + (p.y - it.y) * (p.y - it.y) < SAMPLE_SPACING_SQ }) {
                orderedSamples.add(p)
            }
        }

        val xyz = FloatArray(points.size * 3)
        points.forEachIndexed { i, p ->
            xyz[i * 3] = frame.x(p.x).toFloat()
            xyz[i * 3 + 1] = frame.y(p.y).toFloat()
            xyz[i * 3 + 2] = p.z.toFloat()
        }
        val profile =
            if (profileBoxes.isEmpty() || uics.isEmpty() || levels.isEmpty()) null
            else StationProfile(frame, uics, levels, profileBoxes)
        val footprints =
            ArrayList<List<StationPoint>>(outside.size + stationFloors.size).apply {
                addAll(outside)
                addAll(stationFloors)
            }
        return StationMesh(
            key = key,
            frame = frame,
            vertices = xyz,
            triangles = trianglesArr,
            shades = shadesArr,
            outlines = outlinesArr,
            creases = creasesArr,
            plates = plates.sortedBy { it.z },
            links = linksArr,
            walls = wallsArr,
            roofSamples = orderedSamples,
            credits = credits,
            profile = profile,
            underTriangles = underTrisCount,
            underOutlines = underOutlinesCount,
            underCreases = underCreasesCount,
            underLinks = underLinksCount,
            underWalls = underWallsCount,
            columns = columnsArr,
            underColumns = underColumnsCount,
            veil = veilBands,
            footprints = footprints,
        )
    }

    private companion object {
        const val MAX_VERTICES = 24_000
        const val MAX_TRIANGLES = 32_000
        const val LIGHT_X = -0.3
        const val LIGHT_Y = 0.55
        const val LIGHT_Z = 0.78
        const val ROOF_NORMAL = 0.7
        const val SLOPED_NORMAL = 0.3
        const val FOOT_HEIGHT = 0.6
        const val MIN_EDGE = 0.3
        const val MIN_FINE = 1.0
        const val TWIN_DIST = 0.5
        const val TWIN_DIST_SQ = TWIN_DIST * TWIN_DIST
        const val TWIN_CELL = 4.0
        const val SEAM_CELL = 4.0
        const val PROBE_DIST = 0.15
        const val ROOF_SAMPLE_CELL = 45.0
        const val SAMPLE_SPACING_SQ = 35.0 * 35.0
        const val SIMPLIFY = 0.8
        const val MIN_ROOM = 15.0
        const val MIN_BUILDING = 60.0
        val creaseThreshold = cos(Math.toRadians(20.0))

        fun dist3(a: StationPoint, b: StationPoint): Double {
            val dx = b.x - a.x
            val dy = b.y - a.y
            val dz = b.z - a.z
            return sqrt(dx * dx + dy * dy + dz * dz)
        }

        fun pointToSegmentDistSq(p: StationPoint, a: StationPoint, b: StationPoint): Double {
            val dx = b.x - a.x
            val dy = b.y - a.y
            val dz = b.z - a.z
            val len2 = dx * dx + dy * dy + dz * dz
            if (len2 < 1e-12) {
                val ux = p.x - a.x
                val uy = p.y - a.y
                val uz = p.z - a.z
                return ux * ux + uy * uy + uz * uz
            }
            val t = (((p.x - a.x) * dx + (p.y - a.y) * dy + (p.z - a.z) * dz) / len2).coerceIn(0.0, 1.0)
            val ux = p.x - (a.x + t * dx)
            val uy = p.y - (a.y + t * dy)
            val uz = p.z - (a.z + t * dz)
            return ux * ux + uy * uy + uz * uz
        }

        fun isCoplanarSeam(
            pa: StationPoint,
            pb: StationPoint,
            n: StationPoint,
            third: StationPoint,
            tris: List<LocalTri>,
            grid: HashMap<Long, ArrayList<Int>>,
        ): Boolean {
            val dx = pb.x - pa.x
            val dy = pb.y - pa.y
            val dz = pb.z - pa.z
            var ox = n.y * dz - n.z * dy
            var oy = n.z * dx - n.x * dz
            var oz = n.x * dy - n.y * dx
            val ol = sqrt(ox * ox + oy * oy + oz * oz)
            if (ol < 1e-9) return false
            ox /= ol
            oy /= ol
            oz /= ol
            val mx = (pa.x + pb.x) * 0.5
            val my = (pa.y + pb.y) * 0.5
            val mz = (pa.z + pb.z) * 0.5
            if ((third.x - mx) * ox + (third.y - my) * oy + (third.z - mz) * oz > 0.0) {
                ox = -ox
                oy = -oy
                oz = -oz
            }
            for (f in PROBE_FRACTIONS) {
                val qx = pa.x + dx * f + ox * PROBE_DIST
                val qy = pa.y + dy * f + oy * PROBE_DIST
                val qz = pa.z + dz * f + oz * PROBE_DIST
                val gx = floor(qx / SEAM_CELL).toInt()
                val gy = floor(qy / SEAM_CELL).toInt()
                val list = grid[(gx.toLong() shl 32) or (gy.toLong() and 0xffffffffL)] ?: continue
                for (k in list.indices) {
                    val t = tris[list[k]]
                    if (abs(t.normal.x * n.x + t.normal.y * n.y + t.normal.z * n.z) < creaseThreshold) continue
                    if (pointOnTriangle(qx, qy, qz, t.a, t.b, t.c, t.normal)) return true
                }
            }
            return false
        }

        val PROBE_FRACTIONS = doubleArrayOf(0.25, 0.5, 0.75)

        fun pointOnTriangle(
            qx: Double,
            qy: Double,
            qz: Double,
            a: StationPoint,
            b: StationPoint,
            c: StationPoint,
            n: StationPoint,
        ): Boolean {
            if (abs((qx - a.x) * n.x + (qy - a.y) * n.y + (qz - a.z) * n.z) > PROBE_DIST) return false
            fun side(p: StationPoint, r: StationPoint): Double {
                val ux = r.x - p.x
                val uy = r.y - p.y
                val uz = r.z - p.z
                val wx = qx - p.x
                val wy = qy - p.y
                val wz = qz - p.z
                return (uy * wz - uz * wy) * n.x + (uz * wx - ux * wz) * n.y + (ux * wy - uy * wx) * n.z
            }
            val s1 = side(a, b)
            val s2 = side(b, c)
            val s3 = side(c, a)
            return (s1 >= 0.0 && s2 >= 0.0 && s3 >= 0.0) || (s1 <= 0.0 && s2 <= 0.0 && s3 <= 0.0)
        }

        fun traceMeshFootprint(
            tris: List<LocalTri>,
            minX: Double,
            minY: Double,
            maxX: Double,
            maxY: Double,
        ): List<List<StationPoint>> {
            val x0 = minX - 3.0
            val y0 = minY - 3.0
            val w = maxX - minX + 6.0
            val h = maxY - minY + 6.0
            val cell = max(1.0, sqrt(w * h / 30_000.0))
            val nx = ceil(w / cell).toInt().coerceAtLeast(3)
            val ny = ceil(h / cell).toInt().coerceAtLeast(3)
            if (nx.toLong() * ny.toLong() > 64_000L) return emptyList()
            val cover = FloatArray(nx * ny)
            for (t in tris) {
                val ux = t.b.x - t.a.x
                val uy = t.b.y - t.a.y
                val wx = t.c.x - t.a.x
                val wy = t.c.y - t.a.y
                val nz = ux * wy - uy * wx
                if (abs(nz) < 1e-9) continue
                val i0 = max(0, floor((minOf(t.a.x, t.b.x, t.c.x) - x0) / cell).toInt())
                val i1 = min(nx - 1, ceil((maxOf(t.a.x, t.b.x, t.c.x) - x0) / cell).toInt())
                val j0 = max(0, floor((minOf(t.a.y, t.b.y, t.c.y) - y0) / cell).toInt())
                val j1 = min(ny - 1, ceil((maxOf(t.a.y, t.b.y, t.c.y) - y0) / cell).toInt())
                for (j in j0..j1) {
                    val py = y0 + (j + 0.5) * cell - t.a.y
                    for (i in i0..i1) {
                        val px = x0 + (i + 0.5) * cell - t.a.x
                        val s1 = (px * wy - py * wx) / nz
                        val s2 = (ux * py - uy * px) / nz
                        if (s1 >= -1e-9 && s2 >= -1e-9 && s1 + s2 <= 1.0 + 1e-9) cover[j * nx + i] = 1f
                    }
                }
            }
            val closed = boxBlur(boxBlur(cover, nx, ny, 1, true), nx, ny, 1, false)
            val tol = max(TRACED_SIMPLIFY, cell * 1.3)
            return marchingContours(closed, nx, ny, 0.5f).mapNotNull { ring ->
                val world = ring.map { p -> StationPoint(x0 + (p.x + 0.5) * cell, y0 + (p.y + 0.5) * cell, 0.0) }
                val simplified = simplifyRing(world, tol)
                if (simplified.size >= 3 && abs(ringArea(simplified)) >= MIN_FOOTPRINT) simplified else null
            }
        }
    }
}

internal const val UNDER_GROUND = -1.5
private const val FLOOR_MERGE = 1.5
private const val TRACED_SIMPLIFY = 1.2
private const val MIN_FLOOR_AREA = 40.0
private const val MIN_FOOTPRINT = 12.0
private const val SHARP_CORNER_RAD = 50.0 * PI / 180.0
private const val VOLUME_CORNER_RAD = 30.0 * PI / 180.0
private const val MAX_VOLUME_CORNERS = 14
private const val VEIL_SOFT_M = 8.0

internal data class MergedShape(val ring: List<StationPoint>, val hole: Boolean)

internal data class Tri2d(val a: StationPoint, val b: StationPoint, val c: StationPoint)

/** Signed 2D area of a polygon ring (positive counter-clockwise). */
internal fun ringArea(ring: List<StationPoint>): Double {
    if (ring.size < 3) return 0.0
    var sum = 0.0
    var j = ring.lastIndex
    for (i in ring.indices) {
        sum += (ring[j].x - ring[i].x) * (ring[j].y + ring[i].y)
        j = i
    }
    return sum * 0.5
}

/** Ray-casting point-in-polygon test in 2D. */
internal fun inRing(px: Double, py: Double, ring: List<StationPoint>): Boolean {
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

/** Fraction of ring `r` covered by any ring in `targets` (8x8 interior grid, matching `ghost-geometry.ts`). */
internal fun ringOverlap(r: List<StationPoint>, targets: List<List<StationPoint>>): Double {
    if (r.size < 3 || targets.isEmpty()) return 0.0
    var minX = Double.POSITIVE_INFINITY
    var minY = Double.POSITIVE_INFINITY
    var maxX = Double.NEGATIVE_INFINITY
    var maxY = Double.NEGATIVE_INFINITY
    for (p in r) {
        if (p.x < minX) minX = p.x
        if (p.x > maxX) maxX = p.x
        if (p.y < minY) minY = p.y
        if (p.y > maxY) maxY = p.y
    }
    val near = targets.filter { f ->
        f.any { it.x >= minX - 200.0 && it.x <= maxX + 200.0 && it.y >= minY - 200.0 && it.y <= maxY + 200.0 }
    }
    if (near.isEmpty()) return 0.0
    var inside = 0
    var over = 0
    val n = 8
    for (i in 0 until n) for (j in 0 until n) {
        val qx = minX + (maxX - minX) * (i + 0.5) / n
        val qy = minY + (maxY - minY) * (j + 0.5) / n
        if (!inRing(qx, qy, r)) continue
        inside++
        if (near.any { inRing(qx, qy, it) }) over++
    }
    return if (inside > 0) over.toDouble() / inside else 0.0
}

/** Fraction of a 3D mesh's vertices (projected in plan) falling inside `rings`. */
internal fun meshOverlap(positions: List<StationPoint>, rings: List<List<StationPoint>>): Double {
    if (positions.isEmpty() || rings.isEmpty()) return 0.0
    val step = max(1, positions.size / 100)
    var k = 0
    var inside = 0
    var i = 0
    while (i < positions.size) {
        val p = positions[i]
        k++
        if (rings.any { inRing(p.x, p.y, it) }) inside++
        i += step
    }
    return if (k > 0) inside.toDouble() / k else 0.0
}

/** Douglas-Peucker polyline simplification preserving Z on kept points. */
internal fun simplifyLine(line: List<StationPoint>, tol: Double): List<StationPoint> {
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
                if (len > 1e-12) abs(dy * p.x - dx * p.y + b.x * a.y - b.y * a.x) / len else hypot(p.x - a.x, p.y - a.y)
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
    val out = ArrayList<StationPoint>(line.size)
    for (i in line.indices) if (keep[i]) out.add(line[i])
    return out
}

internal fun simplifyRing(ring: List<StationPoint>, tol: Double): List<StationPoint> {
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
    val firstHalf = simplifyLine(ring.subList(0, far + 1), tol)
    val secondInput = ArrayList<StationPoint>(ring.size - far + 1)
    for (i in far until ring.size) secondInput.add(ring[i])
    secondInput.add(p0)
    val secondHalf = simplifyLine(secondInput, tol)
    val out = ArrayList<StationPoint>(firstHalf.size + secondHalf.size - 2)
    for (i in 0 until firstHalf.size - 1) out.add(firstHalf[i])
    for (i in 0 until secondHalf.size - 1) out.add(secondHalf[i])
    return out
}

private fun turnAngle(a: StationPoint, b: StationPoint, c: StationPoint): Double {
    val d = atan2(c.y - b.y, c.x - b.x) - atan2(b.y - a.y, b.x - a.x)
    return abs(atan2(sin(d), cos(d)))
}

/** Chaikin corner cutting preserving sharp corners (> 50°), matching `smoothRing()` in `ghost-geometry.ts`. */
internal fun smoothRing(ring: List<StationPoint>, iterations: Int = 3): List<StationPoint> {
    if (ring.size < 3) return ring
    var pts = ring.mapIndexed { i, p ->
        val prev = ring[(i + ring.size - 1) % ring.size]
        val next = ring[(i + 1) % ring.size]
        p to (turnAngle(prev, p, next) > SHARP_CORNER_RAD)
    }
    repeat(iterations) {
        val out = ArrayList<Pair<StationPoint, Boolean>>(pts.size * 2)
        for (i in pts.indices) {
            val (a, keepA) = pts[i]
            val (b, keepB) = pts[(i + 1) % pts.size]
            if (keepA) out.add(a to true)
            else out.add(StationPoint(a.x * 0.75 + b.x * 0.25, a.y * 0.75 + b.y * 0.25, a.z) to false)
            if (!keepB) out.add(StationPoint(a.x * 0.25 + b.x * 0.75, a.y * 0.25 + b.y * 0.75, a.z) to false)
        }
        pts = out
    }
    return pts.map { it.first }
}

internal fun outlineRing(ring: List<StationPoint>, tol: Double = 0.8): List<StationPoint> =
    smoothRing(simplifyRing(ring, tol))

private fun sharpCornerIndices(ring: List<StationPoint>): List<Int> {
    val n = ring.size
    return ring.indices
        .map { i -> i to turnAngle(ring[(i + n - 1) % n], ring[i], ring[(i + 1) % n]) }
        .filter { it.second > VOLUME_CORNER_RAD }
        .sortedByDescending { it.second }
        .take(MAX_VOLUME_CORNERS)
        .map { it.first }
}

/** Ear-clipping triangulation of a simple 2D polygon (either winding). */
internal fun triangulateRing(ring: List<StationPoint>): List<Tri2d> {
    if (ring.size < 3) return emptyList()
    val pts = ArrayList<StationPoint>(ring.size)
    if (ringArea(ring) < 0.0) {
        for (i in ring.lastIndex downTo 0) pts.add(ring[i])
    } else {
        pts.addAll(ring)
    }
    val out = ArrayList<Tri2d>(pts.size - 2)
    fun cross(a: StationPoint, b: StationPoint, c: StationPoint) = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    fun inside(p: StationPoint, a: StationPoint, b: StationPoint, c: StationPoint) =
        cross(a, b, p) >= 0.0 && cross(b, c, p) >= 0.0 && cross(c, a, p) >= 0.0

    var guard = pts.size * pts.size
    while (pts.size > 3 && guard-- > 0) {
        var cut = false
        for (i in pts.indices) {
            val a = pts[(i + pts.size - 1) % pts.size]
            val b = pts[i]
            val c = pts[(i + 1) % pts.size]
            if (cross(a, b, c) <= 0.0) continue
            if (pts.any { p -> p !== a && p !== b && p !== c && inside(p, a, b, c) }) continue
            out.add(Tri2d(a, b, c))
            pts.removeAt(i)
            cut = true
            break
        }
        if (!cut) break
    }
    for (i in 1 until pts.size - 1) out.add(Tri2d(pts[0], pts[i], pts[i + 1]))
    return out
}

/**
 * Merges a level's raw slab polygons into clean unified floor shapes (morphological closing + marching squares +
 * simplify + smooth), matching `floorShapes()` in `ghost-geometry.ts`.
 */
internal fun floorShapes(rings: List<List<StationPoint>>): List<MergedShape> {
    if (rings.isEmpty()) return emptyList()
    var minX = Double.POSITIVE_INFINITY
    var minY = Double.POSITIVE_INFINITY
    var maxX = Double.NEGATIVE_INFINITY
    var maxY = Double.NEGATIVE_INFINITY
    for (r in rings) for (p in r) {
        if (p.x < minX) minX = p.x
        if (p.x > maxX) maxX = p.x
        if (p.y < minY) minY = p.y
        if (p.y > maxY) maxY = p.y
    }
    if (!minX.isFinite()) return emptyList()
    val pad = FLOOR_MERGE * 3.0
    val x0 = minX - pad
    val y0 = minY - pad
    val w = maxX - minX + pad * 2.0
    val h = maxY - minY + pad * 2.0
    val cell = max(0.75, sqrt(w * h / 30_000.0))
    val nx = ceil(w / cell).toInt().coerceAtLeast(3)
    val ny = ceil(h / cell).toInt().coerceAtLeast(3)
    if (nx.toLong() * ny.toLong() > 64_000L) return emptyList()

    val radius = max(1, ceil(FLOOR_MERGE / cell / 2.0).toInt())
    var grid = rasterizeRings(rings, x0, y0, cell, nx, ny)
    grid =
        morphExtreme(
            morphExtreme(grid, nx, ny, radius, alongX = true, dilate = true),
            nx,
            ny,
            radius,
            alongX = false,
            dilate = true,
        )
    grid =
        morphExtreme(
            morphExtreme(grid, nx, ny, radius, alongX = true, dilate = false),
            nx,
            ny,
            radius,
            alongX = false,
            dilate = false,
        )

    val tol = max(TRACED_SIMPLIFY, cell * 1.3)
    val shapes =
        marchingContours(grid, nx, ny, 0.5f).mapNotNull { ring ->
            val world = ring.map { p -> StationPoint(x0 + (p.x + 0.5) * cell, y0 + (p.y + 0.5) * cell, 0.0) }
            val smooth = outlineRing(world, tol)
            if (smooth.size >= 3 && abs(ringArea(smooth)) >= MIN_FLOOR_AREA) smooth else null
        }
    return shapes.map { ring ->
        val area = abs(ringArea(ring))
        val isHole = shapes.any { other ->
            other !== ring && abs(ringArea(other)) > area && inRing(ring[0].x, ring[0].y, other)
        }
        MergedShape(ring, isHole)
    }
}

/**
 * Extracts 3 nested frosted-ground contours (outer -> mid -> inner) over underground slabs, approximating
 * `veilGrid()`'s 8 m feathered ground frost with ~3 lightweight polygons.
 */
internal fun buildVeilBands(rings: List<List<StationPoint>>): List<List<List<StationPoint>>> {
    if (rings.isEmpty()) return emptyList()
    var minX = Double.POSITIVE_INFINITY
    var minY = Double.POSITIVE_INFINITY
    var maxX = Double.NEGATIVE_INFINITY
    var maxY = Double.NEGATIVE_INFINITY
    for (r in rings) for (p in r) {
        if (p.x < minX) minX = p.x
        if (p.x > maxX) maxX = p.x
        if (p.y < minY) minY = p.y
        if (p.y > maxY) maxY = p.y
    }
    if (!minX.isFinite()) return emptyList()
    val pad = VEIL_SOFT_M * 1.5
    val x0 = minX - pad
    val y0 = minY - pad
    val w = maxX - minX + pad * 2.0
    val h = maxY - minY + pad * 2.0
    val cell = max(1.5, sqrt(w * h / 18_000.0))
    val nx = ceil(w / cell).toInt().coerceAtLeast(3)
    val ny = ceil(h / cell).toInt().coerceAtLeast(3)
    if (nx.toLong() * ny.toLong() > 36_000L) return emptyList()

    var grid = rasterizeRings(rings, x0, y0, cell, nx, ny)
    val radius = max(1, (VEIL_SOFT_M / cell / 2.0).roundToInt())
    repeat(3) {
        grid = boxBlur(boxBlur(grid, nx, ny, radius, alongX = true), nx, ny, radius, alongX = false)
    }
    for (i in grid.indices) grid[i] = min(1f, grid[i] * 2f)

    val tol = max(1.5, cell * 1.2)
    return VEIL_ISO_LEVELS.map { level ->
        marchingContours(grid, nx, ny, level).mapNotNull { ring ->
            val world = ring.map { p -> StationPoint(x0 + (p.x + 0.5) * cell, y0 + (p.y + 0.5) * cell, 0.0) }
            val smooth = smoothRing(simplifyRing(world, tol), iterations = 1)
            if (smooth.size >= 3 && abs(ringArea(smooth)) >= 16.0) smooth else null
        }
    }
}

private val VEIL_ISO_LEVELS = floatArrayOf(0.18f, 0.52f, 0.86f)

private fun rasterizeRings(
    rings: List<List<StationPoint>>,
    x0: Double,
    y0: Double,
    cell: Double,
    nx: Int,
    ny: Int,
): FloatArray {
    val grid = FloatArray(nx * ny)
    val xs = ArrayList<Double>(16)
    for (j in 0 until ny) {
        val y = y0 + (j + 0.5) * cell
        for (r in rings) {
            xs.clear()
            var k = r.lastIndex
            for (i in r.indices) {
                val a = r[k]
                val b = r[i]
                if ((a.y > y) != (b.y > y)) xs.add(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x))
                k = i
            }
            if (xs.size < 2) continue
            xs.sort()
            var i = 0
            while (i + 1 < xs.size) {
                val from = max(0, ceil((xs[i] - x0) / cell - 0.5).toInt())
                val to = min(nx - 1, floor((xs[i + 1] - x0) / cell - 0.5).toInt())
                for (c in from..to) grid[j * nx + c] = 1f
                i += 2
            }
        }
    }
    return grid
}

private fun morphExtreme(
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

private fun boxBlur(g: FloatArray, nx: Int, ny: Int, r: Int, alongX: Boolean): FloatArray {
    val out = FloatArray(g.size)
    val n = if (alongX) nx else ny
    val m = if (alongX) ny else nx
    val inv = 1f / (2 * r + 1)
    for (line in 0 until m) {
        var sum = 0f
        for (k in -r..r) {
            if (k in 0 until n) sum += g[if (alongX) line * nx + k else k * nx + line]
        }
        for (k in 0 until n) {
            out[if (alongX) line * nx + k else k * nx + line] = sum * inv
            val addIdx = k + r + 1
            if (addIdx < n) sum += g[if (alongX) line * nx + addIdx else addIdx * nx + line]
            val subIdx = k - r
            if (subIdx >= 0) sum -= g[if (alongX) line * nx + subIdx else subIdx * nx + line]
        }
    }
    return out
}

/** Marching squares contour extraction returning grid-space rings. */
private fun marchingContours(g: FloatArray, nx: Int, ny: Int, level: Float): List<List<StationPoint>> {
    val pointByKey = HashMap<Long, StationPoint>()
    fun edgeKey(horiz: Boolean, i: Int, j: Int): Long =
        ((if (horiz) 1L else 0L) shl 40) or ((i.toLong() and 0xfffffL) shl 20) or (j.toLong() and 0xfffffL)

    fun cross(horiz: Boolean, i: Int, j: Int): Long {
        val k = edgeKey(horiz, i, j)
        if (k !in pointByKey) {
            val a = g[j * nx + i]
            val b = if (horiz) g[j * nx + i + 1] else g[(j + 1) * nx + i]
            val denom = b - a
            val t = if (abs(denom) > 1e-9f) ((level - a) / denom).toDouble() else 0.5
            pointByKey[k] =
                if (horiz) StationPoint(i + t, j.toDouble(), 0.0) else StationPoint(i.toDouble(), j + t, 0.0)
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
            val c = adjCount[node] ?: 0
            val arr = adj.getOrPut(node) { IntArray(2) { -1 } }
            if (c < arr.size) {
                arr[c] = s
                adjCount[node] = c + 1
            } else {
                val grown = arr.copyOf(c + 2)
                grown[c] = s
                adj[node] = grown
                adjCount[node] = c + 1
            }
        }
    }

    val used = BooleanArray(segA.size)
    val rings = ArrayList<List<StationPoint>>()
    for (s0 in segA.indices) {
        if (used[s0]) continue
        val ring = ArrayList<StationPoint>()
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

/**
 * Orders segment pairs `[a0, b0, a1, b1, ...]` along continuous polylines (`b_{k-1} == a_k`), starting from open
 * endpoints first and choosing the straightest continuation at junctions.
 */
internal fun chainSegments(pairs: List<Int>, points: List<StationPoint>): IntArray {
    val count = pairs.size / 2
    if (count == 0) return IntArray(0)
    val adj = HashMap<Int, ArrayList<Int>>(count * 2)
    for (s in 0 until count) {
        val a = pairs[s * 2]
        val b = pairs[s * 2 + 1]
        adj.getOrPut(a) { ArrayList(2) }.add(s)
        adj.getOrPut(b) { ArrayList(2) }.add(s)
    }
    val used = BooleanArray(count)
    val out = IntArray(count * 2)
    var pos = 0

    fun pickNext(node: Int, prev: Int): Int {
        val incident = adj[node] ?: return -1
        var best = -1
        var bestCos = Double.NEGATIVE_INFINITY
        val pNode = points[node]
        val pPrev = if (prev >= 0) points[prev] else null
        val inDx = if (pPrev != null) pNode.x - pPrev.x else 0.0
        val inDy = if (pPrev != null) pNode.y - pPrev.y else 0.0
        val inDz = if (pPrev != null) pNode.z - pPrev.z else 0.0
        val inLen = if (pPrev != null) sqrt(inDx * inDx + inDy * inDy + inDz * inDz) else 0.0
        for (k in incident.indices) {
            val s = incident[k]
            if (used[s]) continue
            if (pPrev == null || inLen < 1e-9) return s
            val a = pairs[s * 2]
            val b = pairs[s * 2 + 1]
            val other = if (a == node) b else a
            val pOther = points[other]
            val dx = pOther.x - pNode.x
            val dy = pOther.y - pNode.y
            val dz = pOther.z - pNode.z
            val len = sqrt(dx * dx + dy * dy + dz * dz)
            val cos = if (len > 1e-9) (inDx * dx + inDy * dy + inDz * dz) / (inLen * len) else 0.0
            if (cos > bestCos) {
                bestCos = cos
                best = s
            }
        }
        return best
    }

    fun emitFrom(startNode: Int, firstSeg: Int) {
        var curSeg = firstSeg
        var curNode = startNode
        var prevNode = -1
        while (curSeg >= 0 && !used[curSeg]) {
            used[curSeg] = true
            val a = pairs[curSeg * 2]
            val b = pairs[curSeg * 2 + 1]
            val nextNode = if (a == curNode) b else a
            out[pos++] = curNode
            out[pos++] = nextNode
            prevNode = curNode
            curNode = nextNode
            curSeg = pickNext(curNode, prevNode)
        }
    }

    // Open endpoints (degree 1) first, then odd-degree junctions, then closed loops.
    for (pass in 0..1) {
        for (s in 0 until count) {
            if (used[s]) continue
            val a = pairs[s * 2]
            val b = pairs[s * 2 + 1]
            val degA = adj[a]?.size ?: 0
            val degB = adj[b]?.size ?: 0
            if (pass == 0) {
                if (degA == 1) emitFrom(a, s) else if (degB == 1) emitFrom(b, s)
            } else {
                emitFrom(a, s)
            }
        }
    }
    return if (pos == out.size) out else out.copyOf(pos)
}
