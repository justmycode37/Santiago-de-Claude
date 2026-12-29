package app.omniroute.santiago.map

import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.terrain.BuildingCell
import app.omniroute.santiago.terrain.Mercator
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * Atomic (version, footprints) snapshot handed from [CityLayer] to [CityBuildingsRenderer] via [CityShared], matching
 * web `glassFootprints()` (`src/app/station-ghost.ts`) and `placeBases()` (`apps/web/src/app/buildings.ts`).
 */
internal class GlassSnapshot(
    val version: Int,
    val footprints: GlassFootprints,
)

/**
 * Above-ground 2D footprints of active 3D glass stations, extracted directly from existing [StationMesh.plates] (`z >
 * 0` with `EVEN_ODD` courtyard holes and verified 3D vertex coordinates) and above-ground exterior roof faces in
 * [StationMesh.triangles].
 *
 * Coordinates inside [StationMesh.vertices] are Web Mercator offsets (`StationFrame.x/y`) in X/Y and true metres above
 * station level zero in Z. Keeping footprints in each station's Mercator frame avoids trigonometric calls during
 * triangle testing and prevents `sec(lat)` scaling errors.
 */
internal class GlassFootprints
private constructor(
    private val stations: Array<StationFootprint>,
) {
    val isEmpty: Boolean
        get() = stations.isEmpty()

    val stationCount: Int
        get() = stations.size

    /**
     * Whether [cell] (padded for buildings overhanging their tile border) overlaps any active station's above-ground
     * floor plates or occupied exterior roof grid cells.
     */
    fun touches(cell: BuildingCell): Boolean {
        if (stations.isEmpty()) return false
        val w = cityMercX(cell.west) - CELL_OVERHANG_MERC
        val e = cityMercX(cell.east) + CELL_OVERHANG_MERC
        val s = cityMercY(cell.south) - CELL_OVERHANG_MERC
        val n = cityMercY(cell.north) + CELL_OVERHANG_MERC
        for (st in stations) {
            if (st.touchesMercBox(w, s, e, n)) return true
        }
        return false
    }

    /** Convenience geographic query (for diagnostics and tests). */
    fun containsLonLat(longitude: Double, latitude: Double): Boolean {
        if (stations.isEmpty()) return false
        val mx = cityMercX(longitude)
        val my = cityMercY(latitude)
        for (st in stations) {
            if (st.containsMerc(mx, my)) return true
        }
        return false
    }

    /**
     * Binds stations overlapping a cell's local plan bounds (`[minX, maxX] × [minY, maxY]` in true metres round
     * [originLon]/[originLat], with Mercator [stretch]), or returns null if none touch.
     */
    fun at(
        originLon: Double,
        originLat: Double,
        stretch: Double,
        minX: Double,
        minY: Double,
        maxX: Double,
        maxY: Double,
    ): GlassLocal? {
        if (stations.isEmpty() || minX > maxX || minY > maxY) return null
        val ox = cityMercX(originLon)
        val oy = cityMercY(originLat)
        val w = ox + minX * stretch - PIECE_MARGIN_MERC
        val e = ox + maxX * stretch + PIECE_MARGIN_MERC
        val s = oy + minY * stretch - PIECE_MARGIN_MERC
        val n = oy + maxY * stretch + PIECE_MARGIN_MERC
        var count = 0
        for (st in stations) {
            if (st.touchesMercBox(w, s, e, n)) count++
        }
        if (count == 0) return null
        val matched = arrayOfNulls<StationFootprint>(count)
        val dx = DoubleArray(count)
        val dy = DoubleArray(count)
        var out = 0
        for (st in stations) {
            if (!st.touchesMercBox(w, s, e, n)) continue
            matched[out] = st
            dx[out] = ox - st.frameX
            dy[out] = oy - st.frameY
            out++
        }
        @Suppress("UNCHECKED_CAST")
        return GlassLocal(matched as Array<StationFootprint>, dx, dy, stretch)
    }

    companion object {
        val EMPTY = GlassFootprints(emptyArray())

        /** ~51 m true metres in Switzerland: buildings whose centroid lies in a cell may overhang it. */
        private const val CELL_OVERHANG_MERC = 75.0
        private const val PIECE_MARGIN_MERC = 0.5

        /** Minimum unit-normal Z² for sloped exterior station roofs (matches `SLOPED_NORMAL = 0.3`). */
        private const val ROOF_NZ_SQ = 0.09
        private const val MIN_PLAN_AREA2 = 1e-4

        /** ~2.7 cm true metres: heals triangulation seams without spilling into adjacent city blocks. */
        internal const val SEAM_EPS = 0.04

        fun of(
            meshes: List<StationMesh>,
            levelCut: Pair<StationFrame, List<List<XY>>>? = null,
            /** Under the ground one looks down into a pit: whatever reaches over it goes. */
            cutIsPit: Boolean = true,
            check: () -> Unit = {},
        ): GlassFootprints {
            if (meshes.isEmpty() && levelCut == null) return EMPTY
            val built = ArrayList<StationFootprint>(meshes.size + if (levelCut != null) 1 else 0)
            for (mesh in meshes) {
                check()
                extractStation(mesh)?.let(built::add)
            }
            if (levelCut != null) {
                check()
                extractCut(levelCut.first, levelCut.second, cutIsPit)?.let(built::add)
            }
            return if (built.isEmpty()) EMPTY else GlassFootprints(built.toTypedArray())
        }

        private fun extractCut(frame: StationFrame, rings: List<List<XY>>, isPit: Boolean): StationFootprint? {
            if (rings.isEmpty() || !frame.x.isFinite() || !frame.y.isFinite()) return null
            val shapes = ArrayList<PlateShape>(rings.size)
            var stMinX = Double.POSITIVE_INFINITY
            var stMinY = Double.POSITIVE_INFINITY
            var stMaxX = Double.NEGATIVE_INFINITY
            var stMaxY = Double.NEGATIVE_INFINITY
            for (ring in rings) {
                if (ring.size < 3) continue
                val xy = DoubleArray(ring.size * 2)
                var minX = Double.POSITIVE_INFINITY
                var minY = Double.POSITIVE_INFINITY
                var maxX = Double.NEGATIVE_INFINITY
                var maxY = Double.NEGATIVE_INFINITY
                for (i in ring.indices) {
                    val mx = frame.x(ring[i].x)
                    val my = frame.y(ring[i].y)
                    if (!mx.isFinite() || !my.isFinite()) continue
                    xy[2 * i] = mx
                    xy[2 * i + 1] = my
                    if (mx < minX) minX = mx
                    if (mx > maxX) maxX = mx
                    if (my < minY) minY = my
                    if (my > maxY) maxY = my
                }
                if (!minX.isFinite()) continue
                shapes.add(PlateShape(minX, minY, maxX, maxY, arrayOf(PlateRing(minX, minY, maxX, maxY, xy))))
                if (minX < stMinX) stMinX = minX
                if (minY < stMinY) stMinY = minY
                if (maxX > stMaxX) stMaxX = maxX
                if (maxY > stMaxY) stMaxY = maxY
            }
            if (shapes.isEmpty()) return null
            return StationFootprint(
                frameX = frame.x,
                frameY = frame.y,
                minX = stMinX - SEAM_EPS,
                minY = stMinY - SEAM_EPS,
                maxX = stMaxX + SEAM_EPS,
                maxY = stMaxY + SEAM_EPS,
                plates = shapes.toTypedArray(),
                roofs = null,
                isLevel = true,
                isCut = isPit,
            )
        }

        private fun extractStation(mesh: StationMesh): StationFootprint? {
            val frameX = mesh.frame.x
            val frameY = mesh.frame.y
            if (!frameX.isFinite() || !frameY.isFinite()) return null
            val xyz = mesh.vertices
            val vCount = xyz.size / 3
            if (vCount < 3) return null
            val frameStretch = Mercator.stretch(mesh.frame.latitude)
            if (!frameStretch.isFinite() || frameStretch <= 0.0) return null

            var stMinX = Double.POSITIVE_INFINITY
            var stMinY = Double.POSITIVE_INFINITY
            var stMaxX = Double.NEGATIVE_INFINITY
            var stMaxY = Double.NEGATIVE_INFINITY

            // 1. Above-ground FloorPlates (z > 0), verifying actual vertex xyz and EVEN_ODD holes.
            val plateShapes = ArrayList<PlateShape>(mesh.plates.size)
            for (plate in mesh.plates) {
                if (!plate.z.isFinite() || plate.z <= 0.0 || plate.rings.isEmpty()) continue
                val validRings = ArrayList<PlateRing>(plate.rings.size)
                var pMinX = Double.POSITIVE_INFINITY
                var pMinY = Double.POSITIVE_INFINITY
                var pMaxX = Double.NEGATIVE_INFINITY
                var pMaxY = Double.NEGATIVE_INFINITY
                var outerOk = true
                for ((rIdx, indices) in plate.rings.withIndex()) {
                    val ring = buildPlateRing(indices, xyz, vCount)
                    if (ring == null) {
                        if (rIdx == 0) {
                            outerOk = false
                            break
                        }
                        continue
                    }
                    validRings.add(ring)
                    if (ring.minX < pMinX) pMinX = ring.minX
                    if (ring.minY < pMinY) pMinY = ring.minY
                    if (ring.maxX > pMaxX) pMaxX = ring.maxX
                    if (ring.maxY > pMaxY) pMaxY = ring.maxY
                }
                if (!outerOk || validRings.isEmpty()) continue
                plateShapes.add(PlateShape(pMinX, pMinY, pMaxX, pMaxY, validRings.toTypedArray()))
                if (pMinX < stMinX) stMinX = pMinX
                if (pMinY < stMinY) stMinY = pMinY
                if (pMaxX > stMaxX) stMaxX = pMaxX
                if (pMaxY > stMaxY) stMaxY = pMaxY
            }

            // 2. Above-ground exterior roof faces from StationMesh.triangles & shades.
            val triIndices = mesh.triangles
            val shades = mesh.shades
            val faceCount = triIndices.size / 3
            var roofBuf = FloatArray(min(faceCount, 1024) * 6)
            var roofCount = 0
            var rMinX = Double.POSITIVE_INFINITY
            var rMinY = Double.POSITIVE_INFINITY
            var rMaxX = Double.NEGATIVE_INFINITY
            var rMaxY = Double.NEGATIVE_INFINITY

            for (f in 0 until faceCount) {
                val a = triIndices[3 * f]
                val b = triIndices[3 * f + 1]
                val c = triIndices[3 * f + 2]
                if (a == b || b == c || a == c) continue
                if (a !in 0 until vCount || b !in 0 until vCount || c !in 0 until vCount) continue
                val ax = xyz[3 * a].toDouble()
                val ay = xyz[3 * a + 1].toDouble()
                val az = xyz[3 * a + 2].toDouble()
                val bx = xyz[3 * b].toDouble()
                val by = xyz[3 * b + 1].toDouble()
                val bz = xyz[3 * b + 2].toDouble()
                val cx = xyz[3 * c].toDouble()
                val cy = xyz[3 * c + 1].toDouble()
                val cz = xyz[3 * c + 2].toDouble()
                if (
                    !ax.isFinite() ||
                        !ay.isFinite() ||
                        !az.isFinite() ||
                        !bx.isFinite() ||
                        !by.isFinite() ||
                        !bz.isFinite() ||
                        !cx.isFinite() ||
                        !cy.isFinite() ||
                        !cz.isFinite()
                )
                    continue
                if (maxOf(az, bz, cz) <= 0.0 || az + bz + cz <= 0.0) continue

                val ux = bx - ax
                val uy = by - ay
                val uz = (bz - az) * frameStretch
                val vx = cx - ax
                val vy = cy - ay
                val vz = (cz - az) * frameStretch
                val nz = ux * vy - uy * vx
                if (abs(nz) <= MIN_PLAN_AREA2) continue
                val shadedRoof = f < shades.size && (shades[f] and 256) != 0
                if (!shadedRoof) {
                    val nx = uy * vz - uz * vy
                    val ny = uz * vx - ux * vz
                    val len2 = nx * nx + ny * ny + nz * nz
                    if (nz * nz <= ROOF_NZ_SQ * len2) continue
                }

                if ((roofCount + 1) * 6 > roofBuf.size) {
                    roofBuf = roofBuf.copyOf(max(96, roofBuf.size * 2))
                }
                val o = roofCount * 6
                roofBuf[o] = ax.toFloat()
                roofBuf[o + 1] = ay.toFloat()
                roofBuf[o + 2] = bx.toFloat()
                roofBuf[o + 3] = by.toFloat()
                roofBuf[o + 4] = cx.toFloat()
                roofBuf[o + 5] = cy.toFloat()
                roofCount++

                val tMinX = min(ax, min(bx, cx))
                val tMinY = min(ay, min(by, cy))
                val tMaxX = max(ax, max(bx, cx))
                val tMaxY = max(ay, max(by, cy))
                if (tMinX < rMinX) rMinX = tMinX
                if (tMinY < rMinY) rMinY = tMinY
                if (tMaxX > rMaxX) rMaxX = tMaxX
                if (tMaxY > rMaxY) rMaxY = tMaxY
            }

            val roofGrid =
                if (roofCount > 0) {
                    if (rMinX < stMinX) stMinX = rMinX
                    if (rMinY < stMinY) stMinY = rMinY
                    if (rMaxX > stMaxX) stMaxX = rMaxX
                    if (rMaxY > stMaxY) stMaxY = rMaxY
                    RoofGrid.build(roofBuf, roofCount, rMinX, rMinY, rMaxX, rMaxY)
                } else null

            if (plateShapes.isEmpty() && roofGrid == null) return null
            return StationFootprint(
                frameX = frameX,
                frameY = frameY,
                minX = stMinX - SEAM_EPS,
                minY = stMinY - SEAM_EPS,
                maxX = stMaxX + SEAM_EPS,
                maxY = stMaxY + SEAM_EPS,
                plates = plateShapes.toTypedArray(),
                roofs = roofGrid,
            )
        }

        private fun buildPlateRing(indices: IntArray, xyz: FloatArray, vCount: Int): PlateRing? {
            val m = indices.size
            if (m < 3) return null
            val xy = DoubleArray(m * 2)
            var minX = Double.POSITIVE_INFINITY
            var minY = Double.POSITIVE_INFINITY
            var maxX = Double.NEGATIVE_INFINITY
            var maxY = Double.NEGATIVE_INFINITY
            var minZ = Double.POSITIVE_INFINITY
            var maxZ = Double.NEGATIVE_INFINITY
            for (i in 0 until m) {
                val v = indices[i]
                if (v !in 0 until vCount) return null
                val x = xyz[3 * v].toDouble()
                val y = xyz[3 * v + 1].toDouble()
                val z = xyz[3 * v + 2].toDouble()
                if (!x.isFinite() || !y.isFinite() || !z.isFinite()) return null
                xy[2 * i] = x
                xy[2 * i + 1] = y
                if (x < minX) minX = x
                if (y < minY) minY = y
                if (x > maxX) maxX = x
                if (y > maxY) maxY = y
                if (z < minZ) minZ = z
                if (z > maxZ) maxZ = z
            }
            // Verify actual 3D vertex elevations are above ground (rejecting underground slabs).
            if (maxZ <= 0.0 || minZ < -0.5) return null
            var area2 = 0.0
            var j = m - 1
            for (i in 0 until m) {
                area2 += xy[2 * j] * xy[2 * i + 1] - xy[2 * i] * xy[2 * j + 1]
                j = i
            }
            if (abs(area2) <= MIN_PLAN_AREA2) return null
            return PlateRing(minX, minY, maxX, maxY, xy)
        }
    }
}

/** Cell-bound view into [GlassFootprints]: zero-allocation point and bounding-box queries. */
internal class GlassLocal
internal constructor(
    private val stations: Array<StationFootprint>,
    private val dx: DoubleArray,
    private val dy: DoubleArray,
    private val stretch: Double,
) {
    fun touchesBox(minX: Double, minY: Double, maxX: Double, maxY: Double): Boolean {
        for (i in stations.indices) {
            val x0 = dx[i] + minX * stretch
            val y0 = dy[i] + minY * stretch
            val x1 = dx[i] + maxX * stretch
            val y1 = dy[i] + maxY * stretch
            if (stations[i].touchesLocalBox(x0, y0, x1, y1)) return true
        }
        return false
    }

    /** Whether a station's opened level is among them. */
    val hasLevel: Boolean = stations.any { it.isLevel }

    /** Whether it is a pit under the ground. */
    val hasCut: Boolean = stations.any { it.isCut }

    /** Whether the opened pit lies under this point. */
    fun isOverCut(x: Double, y: Double): Boolean {
        for (i in stations.indices) {
            if (stations[i].isCut && stations[i].containsLocal(dx[i] + x * stretch, dy[i] + y * stretch)) return true
        }
        return false
    }

    fun contains(x: Double, y: Double): Boolean {
        for (i in stations.indices) {
            val lx = dx[i] + x * stretch
            val ly = dy[i] + y * stretch
            if (stations[i].containsLocal(lx, ly)) return true
        }
        return false
    }
}

internal class StationFootprint(
    val frameX: Double,
    val frameY: Double,
    private val minX: Double,
    private val minY: Double,
    private val maxX: Double,
    private val maxY: Double,
    private val plates: Array<PlateShape>,
    private val roofs: RoofGrid?,
    /**
     * The outline of a station's opened level, in the street or under it: no shell hides what is left of a building.
     */
    val isLevel: Boolean = false,
    /** The outline of a station's opened pit: a building over it goes as a whole, not only what lies over it. */
    val isCut: Boolean = false,
) {
    fun touchesMercBox(west: Double, south: Double, east: Double, north: Double): Boolean =
        touchesLocalBox(west - frameX, south - frameY, east - frameX, north - frameY)

    fun touchesLocalBox(x0: Double, y0: Double, x1: Double, y1: Double): Boolean {
        if (x1 < minX || x0 > maxX || y1 < minY || y0 > maxY) return false
        for (plate in plates) {
            if (x1 >= plate.minX && x0 <= plate.maxX && y1 >= plate.minY && y0 <= plate.maxY) return true
        }
        return roofs?.touchesBox(x0, y0, x1, y1) == true
    }

    fun containsMerc(mx: Double, my: Double): Boolean = containsLocal(mx - frameX, my - frameY)

    fun containsLocal(lx: Double, ly: Double): Boolean {
        if (lx < minX || lx > maxX || ly < minY || ly > maxY) return false
        for (plate in plates) {
            if (plate.contains(lx, ly)) return true
        }
        return roofs?.contains(lx, ly) == true
    }
}

internal class PlateShape(
    val minX: Double,
    val minY: Double,
    val maxX: Double,
    val maxY: Double,
    private val rings: Array<PlateRing>,
) {
    /** Even-odd, as the stations' floors are filled ([StationScene]), so interior holes/courtyards stay clear. */
    fun contains(x: Double, y: Double): Boolean {
        if (x < minX || x > maxX || y < minY || y > maxY) return false
        var inside = false
        for (ring in rings) {
            if (ring.contains(x, y)) inside = !inside
        }
        return inside
    }
}

internal class PlateRing(
    val minX: Double,
    val minY: Double,
    val maxX: Double,
    val maxY: Double,
    private val xy: DoubleArray,
) {
    fun contains(x: Double, y: Double): Boolean {
        if (x < minX || x > maxX || y < minY || y > maxY) return false
        val n = xy.size
        var inside = false
        var j = n - 2
        var i = 0
        while (i < n) {
            val xi = xy[i]
            val yi = xy[i + 1]
            val xj = xy[j]
            val yj = xy[j + 1]
            if ((yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) {
                inside = !inside
            }
            j = i
            i += 2
        }
        return inside
    }
}

/** Compact CSR uniform spatial grid over 2D exterior roof triangles (zero object boxing). */
internal class RoofGrid(
    private val minX: Double,
    private val minY: Double,
    private val maxX: Double,
    private val maxY: Double,
    private val invStep: Double,
    private val cols: Int,
    private val rows: Int,
    private val offsets: IntArray,
    private val entries: IntArray,
    private val tris: FloatArray,
) {
    fun touchesBox(x0: Double, y0: Double, x1: Double, y1: Double): Boolean {
        val eps = GlassFootprints.SEAM_EPS
        if (x1 < minX - eps || x0 > maxX + eps || y1 < minY - eps || y0 > maxY + eps) return false
        val gx0 = floor((x0 - minX) * invStep).toInt().coerceIn(0, cols - 1)
        val gx1 = floor((x1 - minX) * invStep).toInt().coerceIn(0, cols - 1)
        val gy0 = floor((y0 - minY) * invStep).toInt().coerceIn(0, rows - 1)
        val gy1 = floor((y1 - minY) * invStep).toInt().coerceIn(0, rows - 1)
        for (gy in gy0..gy1) {
            val rowBase = gy * cols
            for (gx in gx0..gx1) {
                val b = rowBase + gx
                if (offsets[b + 1] > offsets[b]) return true
            }
        }
        return false
    }

    fun contains(px: Double, py: Double): Boolean {
        val eps = GlassFootprints.SEAM_EPS
        if (px < minX - eps || px > maxX + eps || py < minY - eps || py > maxY + eps) return false
        val gx = floor((px - minX) * invStep).toInt().coerceIn(0, cols - 1)
        val gy = floor((py - minY) * invStep).toInt().coerceIn(0, rows - 1)
        val b = gy * cols + gx
        for (i in offsets[b] until offsets[b + 1]) {
            val o = entries[i] * 6
            val ax = tris[o].toDouble()
            val ay = tris[o + 1].toDouble()
            val bx = tris[o + 2].toDouble()
            val by = tris[o + 3].toDouble()
            val cx = tris[o + 4].toDouble()
            val cy = tris[o + 5].toDouble()
            if (inRoofTri(px, py, ax, ay, bx, by, cx, cy)) return true
        }
        return false
    }

    companion object {
        private const val MAX_SIDE = 64

        fun build(
            rawTris: FloatArray,
            triCount: Int,
            minX: Double,
            minY: Double,
            maxX: Double,
            maxY: Double,
        ): RoofGrid {
            val tris = if (rawTris.size == triCount * 6) rawTris else rawTris.copyOf(triCount * 6)
            val w = max(1.0, maxX - minX)
            val h = max(1.0, maxY - minY)
            val step = max(8.0, max(w / MAX_SIDE, h / MAX_SIDE))
            val invStep = 1.0 / step
            val cols = ceil(w * invStep).toInt().coerceIn(1, MAX_SIDE)
            val rows = ceil(h * invStep).toInt().coerceIn(1, MAX_SIDE)
            val bucketCount = cols * rows
            val counts = IntArray(bucketCount)
            val eps = GlassFootprints.SEAM_EPS

            for (t in 0 until triCount) {
                val o = t * 6
                val ax = tris[o].toDouble()
                val ay = tris[o + 1].toDouble()
                val bx = tris[o + 2].toDouble()
                val by = tris[o + 3].toDouble()
                val cx = tris[o + 4].toDouble()
                val cy = tris[o + 5].toDouble()
                val gx0 = floor((min(ax, min(bx, cx)) - eps - minX) * invStep).toInt().coerceIn(0, cols - 1)
                val gx1 = floor((max(ax, max(bx, cx)) + eps - minX) * invStep).toInt().coerceIn(0, cols - 1)
                val gy0 = floor((min(ay, min(by, cy)) - eps - minY) * invStep).toInt().coerceIn(0, rows - 1)
                val gy1 = floor((max(ay, max(by, cy)) + eps - minY) * invStep).toInt().coerceIn(0, rows - 1)
                for (gy in gy0..gy1) {
                    val base = gy * cols
                    for (gx in gx0..gx1) counts[base + gx]++
                }
            }

            val offsets = IntArray(bucketCount + 1)
            var total = 0
            for (b in 0 until bucketCount) {
                offsets[b] = total
                total += counts[b]
            }
            offsets[bucketCount] = total

            val cursor = offsets.copyOf(bucketCount)
            val entries = IntArray(total)
            for (t in 0 until triCount) {
                val o = t * 6
                val ax = tris[o].toDouble()
                val ay = tris[o + 1].toDouble()
                val bx = tris[o + 2].toDouble()
                val by = tris[o + 3].toDouble()
                val cx = tris[o + 4].toDouble()
                val cy = tris[o + 5].toDouble()
                val gx0 = floor((min(ax, min(bx, cx)) - eps - minX) * invStep).toInt().coerceIn(0, cols - 1)
                val gx1 = floor((max(ax, max(bx, cx)) + eps - minX) * invStep).toInt().coerceIn(0, cols - 1)
                val gy0 = floor((min(ay, min(by, cy)) - eps - minY) * invStep).toInt().coerceIn(0, rows - 1)
                val gy1 = floor((max(ay, max(by, cy)) + eps - minY) * invStep).toInt().coerceIn(0, rows - 1)
                for (gy in gy0..gy1) {
                    val base = gy * cols
                    for (gx in gx0..gx1) {
                        val b = base + gx
                        entries[cursor[b]++] = t
                    }
                }
            }

            return RoofGrid(minX, minY, maxX, maxY, invStep, cols, rows, offsets, entries, tris)
        }

        private fun inRoofTri(
            px: Double,
            py: Double,
            ax: Double,
            ay: Double,
            bx: Double,
            by: Double,
            cx: Double,
            cy: Double,
        ): Boolean {
            val eps = GlassFootprints.SEAM_EPS
            if (
                px < min(ax, min(bx, cx)) - eps ||
                    px > max(ax, max(bx, cx)) + eps ||
                    py < min(ay, min(by, cy)) - eps ||
                    py > max(ay, max(by, cy)) + eps
            )
                return false
            val d1 = (px - bx) * (ay - by) - (ax - bx) * (py - by)
            val d2 = (px - cx) * (by - cy) - (bx - cx) * (py - cy)
            val d3 = (px - ax) * (cy - ay) - (cx - ax) * (py - ay)
            if ((d1 >= 0.0 && d2 >= 0.0 && d3 >= 0.0) || (d1 <= 0.0 && d2 <= 0.0 && d3 <= 0.0)) return true
            val cross = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
            val eps2 = eps * eps
            if (cross > 0.0) {
                if (d1 < 0.0 && d1 * d1 > eps2 * ((ax - bx) * (ax - bx) + (ay - by) * (ay - by))) return false
                if (d2 < 0.0 && d2 * d2 > eps2 * ((bx - cx) * (bx - cx) + (by - cy) * (by - cy))) return false
                if (d3 < 0.0 && d3 * d3 > eps2 * ((cx - ax) * (cx - ax) + (cy - ay) * (cy - ay))) return false
            } else {
                if (d1 > 0.0 && d1 * d1 > eps2 * ((ax - bx) * (ax - bx) + (ay - by) * (ay - by))) return false
                if (d2 > 0.0 && d2 * d2 > eps2 * ((bx - cx) * (bx - cx) + (by - cy) * (by - cy))) return false
                if (d3 > 0.0 && d3 * d3 > eps2 * ((cx - ax) * (cx - ax) + (cy - ay) * (cy - ay))) return false
            }
            return true
        }
    }
}
