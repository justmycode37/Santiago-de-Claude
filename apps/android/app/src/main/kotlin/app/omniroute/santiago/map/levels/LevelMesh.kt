package app.omniroute.santiago.map.levels

import app.omniroute.santiago.map.StationFrame
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationGeometry
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Per-floor 3D mesh for rendering an open station level on MapLibre's tilted map, ported from iOS `LevelMesh.swift` and
 * `LevelRim.swift`.
 *
 * Vertices use the same [StationFrame] Mercator-offset X/Y and true-metre Z (relative to street level 0) as
 * [app.omniroute.santiago.map.StationMesh], so the open pit aligns to the centimetre with MapLibre streets,
 * `CityBuildingsRenderer`, and `MarkerScene`.
 *
 * Interleaved vertex layout ([STRIDE] = 10 floats = 40 bytes): `[x, y, z, nx, ny, nz, u, v, kind, shade]`
 * - `x, y`: Mercator-offset metres from `StationFrame` origin
 * - `z`: true metres above station level 0 (negative underground)
 * - `nx, ny, nz`: unit normal (for `rim`, points INWARD toward the pit interior so the shader splits back vs front
 *   wall)
 * - `u, v`: local-metre texture coordinates (tracks: `u = along (m)`, `v = across (0..1)`; rim: `v = 0` at pit foot, `v
 *   = 1` at street lip; floors: `u, v` in local metres for `beside` AO field sampling)
 * - `kind`: surface kind code ([KIND_FLOOR] .. [KIND_UNDER])
 * - `shade`: height/depth shading factor (0..1)
 */
internal class LevelFloorMesh(
    val levelId: Double,
    val z: Double,
    val underground: Boolean,
    val solid: FloatArray,
    val glass: FloatArray,
    val rim: FloatArray,
    /** Axis-aligned Mercator-offset + Z bounds `[minX, minY, minZ, maxX, maxY, maxZ]`. */
    val box: FloatArray,
) {
    val solidVertices: Int
        get() = solid.size / STRIDE

    val glassVertices: Int
        get() = glass.size / STRIDE

    val rimVertices: Int
        get() = rim.size / STRIDE

    val byteSize: Long
        get() = (solid.size.toLong() + glass.size.toLong() + rim.size.toLong()) * 4L

    companion object {
        const val STRIDE = 10

        const val KIND_FLOOR = 0f
        const val KIND_PLATFORM = 1f
        const val KIND_WALL = 2f
        const val KIND_ROOM = 3f
        const val KIND_PILLAR = 4f
        const val KIND_STAIR = 5f
        const val KIND_ESCALATOR = 6f
        const val KIND_RAMP = 7f
        const val KIND_LIFT = 8f
        const val KIND_TRACK = 9f
        const val KIND_STRIPE = 10f
        const val KIND_SOIL = 11f
        const val KIND_EARTH = 12f
        const val KIND_RIM_LIP = 13f
        const val KIND_UNDER = 14f
        const val KIND_ESC_ARROW = 15f

        private const val WALL_H = 2.0
        private const val KERB_H = 0.24
        private const val RAIL_H = 1.05
        private const val ROOM_H = 2.0
        private const val PILLAR_H = 2.4
        private const val TRACK_HALF_W = 1.25
        private const val DEFAULT_BED_DEPTH = 1.1

        fun build(
            levelId: Double,
            z: Double,
            frame: StationFrame,
            model: Station3D.Model,
            solidData: StationSolid,
            field: LevelField,
            offeredFloorIds: List<Double>,
        ): LevelFloorMesh {
            val underground = z < -0.5 || levelId < -0.05
            // Surface floors sit slightly proud (+0.04 m) so they never z-fight with z=0 flat base features.
            val baseZ = if (!underground && abs(z) < 0.05) 0.04 else z
            val solidBuf = VertexWriter(4096)
            val glassBuf = VertexWriter(512)
            val rimBuf = VertexWriter(1024)

            val bounds =
                floatArrayOf(
                    Float.POSITIVE_INFINITY,
                    Float.POSITIVE_INFINITY,
                    Float.POSITIVE_INFINITY,
                    Float.NEGATIVE_INFINITY,
                    Float.NEGATIVE_INFINITY,
                    Float.NEGATIVE_INFINITY,
                )

            fun mx(lx: Double): Float = frame.x(lx).toFloat()
            fun my(ly: Double): Float = frame.y(ly).toFloat()

            fun growBounds(x: Float, y: Float, pz: Float) {
                if (x < bounds[0]) bounds[0] = x
                if (y < bounds[1]) bounds[1] = y
                if (pz < bounds[2]) bounds[2] = pz
                if (x > bounds[3]) bounds[3] = x
                if (y > bounds[4]) bounds[4] = y
                if (pz > bounds[5]) bounds[5] = pz
            }

            fun emitVert(
                dst: VertexWriter,
                lx: Double,
                ly: Double,
                pz: Double,
                nx: Float,
                ny: Float,
                nz: Float,
                u: Float,
                v: Float,
                kind: Float,
                shade: Float,
            ) {
                val x = mx(lx)
                val y = my(ly)
                val zf = pz.toFloat()
                growBounds(x, y, zf)
                dst.add(x, y, zf, nx, ny, nz, u, v, kind, shade)
            }

            fun emitFlatPoly(
                dst: VertexWriter,
                outer: List<XY>,
                holes: List<List<XY>>,
                pz: Double,
                kind: Float,
                shade: Float,
                useAoUv: Boolean = true,
            ) {
                if (outer.size < 3) return
                val bridged = if (holes.isEmpty()) outer else StationGeometry.bridgeHoles(outer, holes)
                val tris = StationGeometry.triangulate(bridged)
                var i = 0
                while (i + 2 < tris.size) {
                    val a = bridged[tris[i]]
                    val b = bridged[tris[i + 1]]
                    val c = bridged[tris[i + 2]]
                    for (p in arrayOf(a, b, c)) {
                        val u = if (useAoUv) p.x.toFloat() else 0f
                        val v = if (useAoUv) p.y.toFloat() else 0f
                        emitVert(dst, p.x, p.y, pz, 0f, 0f, 1f, u, v, kind, shade)
                    }
                    i += 3
                }
            }

            fun emitQuad(
                dst: VertexWriter,
                a: XY,
                az: Double,
                b: XY,
                bz: Double,
                c: XY,
                cz: Double,
                d: XY,
                dz: Double,
                nx: Float,
                ny: Float,
                nz: Float,
                ua: Float,
                va: Float,
                ub: Float,
                vb: Float,
                uc: Float,
                vc: Float,
                ud: Float,
                vd: Float,
                kind: Float,
                shade: Float,
            ) {
                emitVert(dst, a.x, a.y, az, nx, ny, nz, ua, va, kind, shade)
                emitVert(dst, b.x, b.y, bz, nx, ny, nz, ub, vb, kind, shade)
                emitVert(dst, c.x, c.y, cz, nx, ny, nz, uc, vc, kind, shade)
                emitVert(dst, a.x, a.y, az, nx, ny, nz, ua, va, kind, shade)
                emitVert(dst, c.x, c.y, cz, nx, ny, nz, uc, vc, kind, shade)
                emitVert(dst, d.x, d.y, dz, nx, ny, nz, ud, vd, kind, shade)
            }

            fun emitWallRibbon(
                dst: VertexWriter,
                line: List<XY>,
                z0: Double,
                z1: Double,
                thickness: Double,
                kind: Float,
                shade: Float,
            ) {
                if (line.size < 2) return
                val half = thickness * 0.5
                for (i in 0 until line.lastIndex) {
                    val a = line[i]
                    val b = line[i + 1]
                    val dx = b.x - a.x
                    val dy = b.y - a.y
                    val len = hypot(dx, dy)
                    if (len < 0.05) continue
                    val nx = (-dy / len).toFloat()
                    val ny = (dx / len).toFloat()
                    if (half <= 0.01) {
                        emitQuad(
                            dst,
                            a,
                            z0,
                            b,
                            z0,
                            b,
                            z1,
                            a,
                            z1,
                            nx,
                            ny,
                            0f,
                            0f,
                            0f,
                            len.toFloat(),
                            0f,
                            len.toFloat(),
                            1f,
                            0f,
                            1f,
                            kind,
                            shade,
                        )
                    } else {
                        val ox = nx * half
                        val oy = ny * half
                        val aL = XY(a.x + ox, a.y + oy)
                        val bL = XY(b.x + ox, b.y + oy)
                        val bR = XY(b.x - ox, b.y - oy)
                        val aR = XY(a.x - ox, a.y - oy)
                        // Left face
                        emitQuad(
                            dst,
                            aL,
                            z0,
                            bL,
                            z0,
                            bL,
                            z1,
                            aL,
                            z1,
                            nx,
                            ny,
                            0f,
                            0f,
                            0f,
                            1f,
                            0f,
                            1f,
                            1f,
                            0f,
                            1f,
                            kind,
                            shade,
                        )
                        // Right face
                        emitQuad(
                            dst,
                            bR,
                            z0,
                            aR,
                            z0,
                            aR,
                            z1,
                            bR,
                            z1,
                            -nx,
                            -ny,
                            0f,
                            0f,
                            0f,
                            1f,
                            0f,
                            1f,
                            1f,
                            0f,
                            1f,
                            kind,
                            shade,
                        )
                        // Top cap
                        emitQuad(
                            dst,
                            aL,
                            z1,
                            bL,
                            z1,
                            bR,
                            z1,
                            aR,
                            z1,
                            0f,
                            0f,
                            1f,
                            0f,
                            0f,
                            1f,
                            0f,
                            1f,
                            1f,
                            0f,
                            1f,
                            kind,
                            shade,
                        )
                    }
                }
            }

            fun emitExtrudedRing(
                dst: VertexWriter,
                ring: List<XY>,
                z0: Double,
                z1: Double,
                kind: Float,
                shade: Float,
            ) {
                if (ring.size < 3) return
                val ccw = LevelField.ensureCcw(ring)
                emitFlatPoly(dst, ccw, emptyList(), z1, kind, shade, useAoUv = false)
                for (i in ccw.indices) {
                    val a = ccw[i]
                    val b = ccw[(i + 1) % ccw.size]
                    val dx = b.x - a.x
                    val dy = b.y - a.y
                    val len = hypot(dx, dy)
                    if (len < 0.05) continue
                    // Outward normal for CCW ring is (dy/len, -dx/len, 0).
                    val nx = (dy / len).toFloat()
                    val ny = (-dx / len).toFloat()
                    emitQuad(dst, a, z0, b, z0, b, z1, a, z1, nx, ny, 0f, 0f, 0f, 1f, 0f, 1f, 1f, 0f, 1f, kind, shade)
                }
            }

            val bedDepth =
                (solidData.trackBedDepths[LevelNumbers.normZero(levelId)] ?: DEFAULT_BED_DEPTH).coerceIn(0.4, 2.2)

            // 1. Pit bed (soil & earth) and pit rim walls for underground floors.
            if (underground) {
                val rimBottom = baseZ - bedDepth - 0.15
                for (ring in field.outlineRings) {
                    // Deep soil bed closes the pit bottom completely so MapLibre's base map never leaks through cracks.
                    emitFlatPoly(solidBuf, ring, emptyList(), rimBottom - 0.15, KIND_SOIL, 1f, useAoUv = false)
                    // Recessed earth surrounding corridors/tracks at floor level.
                    emitFlatPoly(solidBuf, ring, emptyList(), baseZ - 0.18, KIND_EARTH, 1f, useAoUv = false)
                    // Vertical pit rim wall from rimBottom up to street level z = 0.0.
                    // Normal points INWARD toward the pit interior: (-dy/len, dx/len, 0) for CCW ring.
                    val ccw = LevelField.ensureCcw(ring)
                    for (i in ccw.indices) {
                        val a = ccw[i]
                        val b = ccw[(i + 1) % ccw.size]
                        val dx = b.x - a.x
                        val dy = b.y - a.y
                        val len = hypot(dx, dy)
                        if (len < 0.05) continue
                        val inNx = (-dy / len).toFloat()
                        val inNy = (dx / len).toFloat()
                        // v = 0 at pit foot (rimBottom), v = 1 at street lip (z = 0).
                        emitQuad(
                            rimBuf,
                            a,
                            rimBottom,
                            b,
                            rimBottom,
                            b,
                            0.0,
                            a,
                            0.0,
                            inNx,
                            inNy,
                            0f,
                            0f,
                            0f,
                            len.toFloat(),
                            0f,
                            len.toFloat(),
                            1f,
                            0f,
                            1f,
                            KIND_RIM_LIP,
                            1f,
                        )
                        // Subtle street-edge lip collar (0.45 m wide outward) at z = +0.05 m.
                        val lipW = 0.45
                        val aOut = XY(a.x - inNx * lipW, a.y - inNy * lipW)
                        val bOut = XY(b.x - inNx * lipW, b.y - inNy * lipW)
                        emitQuad(
                            solidBuf,
                            a,
                            0.05,
                            b,
                            0.05,
                            bOut,
                            0.05,
                            aOut,
                            0.05,
                            0f,
                            0f,
                            1f,
                            0f,
                            0f,
                            len.toFloat(),
                            0f,
                            len.toFloat(),
                            1f,
                            0f,
                            1f,
                            KIND_RIM_LIP,
                            1f,
                        )
                    }
                }
            }

            // 2. Dimmed lower floors visible through stairwells / track wells.
            val lowerIds = offeredFloorIds.filter { it < levelId - 0.05 }.takeLast(1)
            for (lowId in lowerIds) {
                for (slab in solidData.slabs) {
                    if (abs(slab.level - lowId) > 0.05 || slab.rings.isEmpty()) continue
                    val outer = slab.rings[0]
                    val holes = if (slab.rings.size > 1) slab.rings.subList(1, slab.rings.size) else emptyList()
                    emitFlatPoly(solidBuf, outer, holes, slab.z - 0.02, KIND_UNDER, 0.7f, useAoUv = false)
                }
            }

            // 3. Floor slabs & AV fills on this level.
            val floorSlabs = solidData.slabs.filter { abs(it.level - levelId) < 0.05 }
            for (slab in floorSlabs) {
                if (slab.rings.isEmpty()) continue
                val outer = slab.rings[0]
                val holes = if (slab.rings.size > 1) slab.rings.subList(1, slab.rings.size) else emptyList()
                emitFlatPoly(solidBuf, outer, holes, baseZ, KIND_FLOOR, 1f, useAoUv = true)
            }
            solidData.av?.fills?.forEach { fill ->
                if (abs(fill.level - levelId) < 0.05 && fill.ring.size >= 3) {
                    emitFlatPoly(solidBuf, fill.ring, emptyList(), baseZ - 0.01, KIND_FLOOR, 0.96f, useAoUv = true)
                }
            }

            // 4. Platforms & white safety lines (inset along track-facing edges).
            val levelTracks = collectTracks(levelId, z, model, solidData)
            val platformAreas =
                model.areas.filter { abs(it.level - levelId) < 0.05 && it.kind == Station3D.AreaKind.PLATFORM }
            for (area in platformAreas) {
                if (area.ring.size < 3) continue
                emitFlatPoly(solidBuf, area.ring, area.holes, baseZ + 0.04, KIND_PLATFORM, 1f, useAoUv = true)
                emitPlatformStripes(solidBuf, area.ring, baseZ + 0.07, levelTracks, ::emitQuad)
            }

            // 5. Tracks with procedural sleeper + rail UV coordinates.
            val trackZ = baseZ - bedDepth
            for (line in levelTracks) {
                emitTrackRibbon(solidBuf, line, trackZ, ::emitQuad)
            }

            // 6. Low walls, kerbs, railings, AV walls, rooms, and pillars.
            for (wall in solidData.walls) {
                if (abs(wall.level - levelId) > 0.05 || wall.line.size < 2) continue
                when (wall.kind) {
                    "wall" -> emitWallRibbon(solidBuf, wall.line, baseZ, baseZ + WALL_H, 0.24, KIND_WALL, 1f)
                    "edge" -> emitWallRibbon(solidBuf, wall.line, baseZ, baseZ + KERB_H, 0.16, KIND_WALL, 0.85f)
                    "rail" -> emitWallRibbon(glassBuf, wall.line, baseZ, baseZ + RAIL_H, 0.06, KIND_LIFT, 0.9f)
                }
            }
            solidData.av?.walls?.forEach { avWall ->
                if (abs(avWall.level - levelId) < 0.05 && avWall.line.size >= 2) {
                    emitWallRibbon(solidBuf, avWall.line, baseZ, baseZ + WALL_H, 0.26, KIND_WALL, 0.95f)
                }
            }
            for (room in solidData.rooms) {
                if (abs(room.level - levelId) > 0.05 || room.ring.size < 3) continue
                val h = min(ROOM_H, max(1.2, room.height))
                val shade =
                    when (room.kind) {
                        "food",
                        "cafe" -> 0.88f
                        "shop",
                        "retail" -> 0.96f
                        else -> 0.80f
                    }
                emitExtrudedRing(solidBuf, room.ring, baseZ, baseZ + h, KIND_ROOM, shade)
            }
            solidData.av?.pillars?.forEach { pillar ->
                if (abs(pillar.level - levelId) < 0.05 && pillar.ring.size >= 3) {
                    emitExtrudedRing(solidBuf, pillar.ring, baseZ, baseZ + PILLAR_H, KIND_PILLAR, 1f)
                }
            }

            // 7. Stairs, escalators, ramps, and lifts touching this floor.
            emitConnectors(
                levelId = levelId,
                baseZ = baseZ,
                model = model,
                solidData = solidData,
                solidBuf = solidBuf,
                glassBuf = glassBuf,
                emitQuad = ::emitQuad,
                emitExtrudedRing = ::emitExtrudedRing,
            )

            if (!bounds[0].isFinite()) bounds.fill(0f)
            return LevelFloorMesh(
                levelId = levelId,
                z = z,
                underground = underground,
                solid = solidBuf.toArray(),
                glass = glassBuf.toArray(),
                rim = rimBuf.toArray(),
                box = bounds,
            )
        }

        internal fun collectTracks(
            levelId: Double,
            z: Double,
            model: Station3D.Model,
            solidData: StationSolid,
        ): List<List<XY>> {
            val out = ArrayList<List<XY>>()
            val modelTracks = model.tracks.filter { abs(it.level - levelId) < 0.05 && it.line.size >= 2 }
            for (t in modelTracks) out.add(t.line)
            if (out.isEmpty()) {
                for (t in solidData.tracks) {
                    if (t.line.size >= 2 && abs(t.z - (z - DEFAULT_BED_DEPTH)) <= 2.2) out.add(t.line)
                }
            }
            return out
        }

        private fun emitTrackRibbon(
            dst: VertexWriter,
            line: List<XY>,
            z: Double,
            emitQuad:
                (
                    VertexWriter,
                    XY,
                    Double,
                    XY,
                    Double,
                    XY,
                    Double,
                    XY,
                    Double,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                ) -> Unit,
        ) {
            var along = 0.0
            for (i in 0 until line.lastIndex) {
                val a = line[i]
                val b = line[i + 1]
                val dx = b.x - a.x
                val dy = b.y - a.y
                val len = hypot(dx, dy)
                if (len < 0.05) continue
                val px = -dy / len * TRACK_HALF_W
                val py = dx / len * TRACK_HALF_W
                val u0 = along.toFloat()
                along += len
                val u1 = along.toFloat()
                emitQuad(
                    dst,
                    XY(a.x - px, a.y - py),
                    z,
                    XY(b.x - px, b.y - py),
                    z,
                    XY(b.x + px, b.y + py),
                    z,
                    XY(a.x + px, a.y + py),
                    z,
                    0f,
                    0f,
                    1f,
                    u0,
                    0f,
                    u1,
                    0f,
                    u1,
                    1f,
                    u0,
                    1f,
                    KIND_TRACK,
                    1f,
                )
            }
        }

        private fun emitPlatformStripes(
            dst: VertexWriter,
            ring: List<XY>,
            z: Double,
            tracks: List<List<XY>>,
            emitQuad:
                (
                    VertexWriter,
                    XY,
                    Double,
                    XY,
                    Double,
                    XY,
                    Double,
                    XY,
                    Double,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                ) -> Unit,
        ) {
            if (ring.size < 3 || tracks.isEmpty()) return
            val ccw = LevelField.ensureCcw(ring)
            for (i in ccw.indices) {
                val a = ccw[i]
                val b = ccw[(i + 1) % ccw.size]
                val dx = b.x - a.x
                val dy = b.y - a.y
                val len = hypot(dx, dy)
                if (len < 3.0) continue
                val midX = (a.x + b.x) * 0.5
                val midY = (a.y + b.y) * 0.5
                // Outward normal for CCW ring points toward the adjacent track.
                val outX = dy / len
                val outY = -dx / len
                val probeX = midX + outX * 2.2
                val probeY = midY + outY * 2.2
                if (!nearAnyTrack(probeX, probeY, tracks, maxDist = 2.8)) continue
                val inX = -outX
                val inY = -outY
                val inset0 = 0.52
                val inset1 = 0.70
                emitQuad(
                    dst,
                    XY(a.x + inX * inset0, a.y + inY * inset0),
                    z,
                    XY(b.x + inX * inset0, b.y + inY * inset0),
                    z,
                    XY(b.x + inX * inset1, b.y + inY * inset1),
                    z,
                    XY(a.x + inX * inset1, a.y + inY * inset1),
                    z,
                    0f,
                    0f,
                    1f,
                    0f,
                    0f,
                    len.toFloat(),
                    0f,
                    len.toFloat(),
                    1f,
                    0f,
                    1f,
                    KIND_STRIPE,
                    1f,
                )
            }
        }

        private fun nearAnyTrack(px: Double, py: Double, tracks: List<List<XY>>, maxDist: Double): Boolean {
            val r2 = maxDist * maxDist
            for (line in tracks) {
                for (i in 0 until line.lastIndex) {
                    val a = line[i]
                    val b = line[i + 1]
                    val dx = b.x - a.x
                    val dy = b.y - a.y
                    val l2 = dx * dx + dy * dy
                    val t = if (l2 > 1e-9) (((px - a.x) * dx + (py - a.y) * dy) / l2).coerceIn(0.0, 1.0) else 0.0
                    val qx = a.x + dx * t - px
                    val qy = a.y + dy * t - py
                    if (qx * qx + qy * qy <= r2) return true
                }
            }
            return false
        }

        private fun emitConnectors(
            levelId: Double,
            baseZ: Double,
            model: Station3D.Model,
            solidData: StationSolid,
            solidBuf: VertexWriter,
            glassBuf: VertexWriter,
            emitQuad:
                (
                    VertexWriter,
                    XY,
                    Double,
                    XY,
                    Double,
                    XY,
                    Double,
                    XY,
                    Double,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                ) -> Unit,
            emitExtrudedRing: (VertexWriter, List<XY>, Double, Double, Float, Float) -> Unit,
        ) {
            val hasSolid = solidData.connectors.isNotEmpty()
            if (hasSolid) {
                for (c in solidData.connectors) {
                    if (c.levels.none { abs(it - levelId) < 0.05 }) continue
                    if (c.kind == "lift" || c.kind == "elevator") {
                        val p = c.xy ?: continue
                        val r = max(0.8, c.width * 0.5)
                        val box =
                            listOf(
                                XY(p.x - r, p.y - r),
                                XY(p.x + r, p.y - r),
                                XY(p.x + r, p.y + r),
                                XY(p.x - r, p.y + r),
                            )
                        emitExtrudedRing(glassBuf, box, baseZ, baseZ + 2.4, KIND_LIFT, 1f)
                        continue
                    }
                    if (c.pts.size < 2) continue
                    val kind =
                        when (c.kind) {
                            "escalator" -> KIND_ESCALATOR
                            "ramp" -> KIND_RAMP
                            else -> KIND_STAIR
                        }
                    val halfW = max(0.6, c.width * 0.5)
                    emitSlopeConnector(solidBuf, c.pts, halfW, baseZ, kind, c.dir, emitQuad)
                }
            } else {
                for (c in model.connectors) {
                    if (c.kind == "elevator" || c.kind == "lift") {
                        if (c.levels.none { abs(it - levelId) < 0.05 }) continue
                        val p = c.xy ?: continue
                        val r = max(0.8, c.width * 0.5)
                        val box =
                            listOf(
                                XY(p.x - r, p.y - r),
                                XY(p.x + r, p.y - r),
                                XY(p.x + r, p.y + r),
                                XY(p.x - r, p.y + r),
                            )
                        emitExtrudedRing(glassBuf, box, baseZ, baseZ + 2.4, KIND_LIFT, 1f)
                        continue
                    }
                    if (c.line.size < 2) continue
                    val touches = c.line.any { abs(it.level - levelId) < 0.35 }
                    if (!touches) continue
                    val pts = c.line.map { StationSolid.P3(it.x, it.y, model.z(it.level)) }
                    val kind =
                        when (c.kind) {
                            "escalator" -> KIND_ESCALATOR
                            "ramp" -> KIND_RAMP
                            else -> KIND_STAIR
                        }
                    emitSlopeConnector(solidBuf, pts, max(0.6, c.width * 0.5), baseZ, kind, c.oneway, emitQuad)
                }
            }
        }

        private fun emitSlopeConnector(
            dst: VertexWriter,
            pts: List<StationSolid.P3>,
            halfW: Double,
            floorZ: Double,
            kind: Float,
            dir: String?,
            emitQuad:
                (
                    VertexWriter,
                    XY,
                    Double,
                    XY,
                    Double,
                    XY,
                    Double,
                    XY,
                    Double,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                    Float,
                ) -> Unit,
        ) {
            var along = 0.0
            for (i in 0 until pts.lastIndex) {
                val a = pts[i]
                val b = pts[i + 1]
                // Clip above-floor flights slightly above the current floor so upper stairs don't poke into the sky.
                val za = a.z.coerceIn(floorZ - 4.5, floorZ + 1.8) + 0.08
                val zb = b.z.coerceIn(floorZ - 4.5, floorZ + 1.8) + 0.08
                val dx = b.x - a.x
                val dy = b.y - a.y
                val len = hypot(dx, dy)
                if (len < 0.05) continue
                val px = -dy / len * halfW
                val py = dx / len * halfW
                val u0 = along.toFloat()
                along += len
                val u1 = along.toFloat()
                // Darken flights descending below this level so stairs going down read cleanly.
                val midZ = (za + zb) * 0.5
                val depthShade =
                    if (midZ < floorZ) (0.72f + 0.28f * ((midZ - (floorZ - 4.5)) / 4.5).toFloat().coerceIn(0f, 1f))
                    else 1f
                emitQuad(
                    dst,
                    XY(a.x - px, a.y - py),
                    za,
                    XY(b.x - px, b.y - py),
                    zb,
                    XY(b.x + px, b.y + py),
                    zb,
                    XY(a.x + px, a.y + py),
                    za,
                    0f,
                    0f,
                    1f,
                    u0,
                    0f,
                    u1,
                    0f,
                    u1,
                    1f,
                    u0,
                    1f,
                    kind,
                    depthShade,
                )
                // Escalator directional centre strip when oneway direction is known.
                if (kind == KIND_ESCALATOR && (dir == "up" || dir == "down")) {
                    val arrowShade = if (dir == "up") 1f else 0.4f
                    val aw = min(0.32, halfW * 0.45)
                    val apx = -dy / len * aw
                    val apy = dx / len * aw
                    emitQuad(
                        dst,
                        XY(a.x - apx, a.y - apy),
                        za + 0.05,
                        XY(b.x - apx, b.y - apy),
                        zb + 0.05,
                        XY(b.x + apx, b.y + apy),
                        zb + 0.05,
                        XY(a.x + apx, a.y + apy),
                        za + 0.05,
                        0f,
                        0f,
                        1f,
                        u0,
                        0f,
                        u1,
                        0f,
                        u1,
                        1f,
                        u0,
                        1f,
                        KIND_ESC_ARROW,
                        arrowShade,
                    )
                }
            }
        }
    }
}

private class VertexWriter(initialFloats: Int) {
    private var data = FloatArray(initialFloats)
    private var size = 0

    fun add(
        x: Float,
        y: Float,
        z: Float,
        nx: Float,
        ny: Float,
        nz: Float,
        u: Float,
        v: Float,
        kind: Float,
        shade: Float,
    ) {
        if (size + LevelFloorMesh.STRIDE > data.size) {
            data = data.copyOf(max(data.size * 2, size + LevelFloorMesh.STRIDE))
        }
        data[size++] = x
        data[size++] = y
        data[size++] = z
        data[size++] = nx
        data[size++] = ny
        data[size++] = nz
        data[size++] = u
        data[size++] = v
        data[size++] = kind
        data[size++] = shade
    }

    fun toArray(): FloatArray = data.copyOf(size)
}
