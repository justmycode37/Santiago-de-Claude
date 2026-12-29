package app.omniroute.santiago.map

import android.opengl.GLES20
import android.opengl.GLES30
import app.omniroute.santiago.rendering.MapLayerPrograms
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

private const val TAG = "StationScene"

// ---------- The glass stations and the raised walk, drawn in MapLibre's frame ----------
// They share the buildings' layer (CityLayer) and are drawn after them, without depth, so a station always shows
// through the city round it. The order of src/app/ghost-layer.ts is kept: what lies underground, the frosted veil on
// the ground over it, then what stands above. Nothing here models the camera: every vertex goes through the matrix
// MapLibre draws the frame with, so stations, buildings and map move as one.

/** What the main thread hands the render thread about the stations; every field is read once a frame. */
internal class StationShared {
    @Volatile var enabled = false
    /** The look of the style the layer is in: changed when that style is loaded, never ahead of it. */
    @Volatile var dark = false
    @Volatile var hasRoute = false
    @Volatile var animate = true
    /** Station key whose glass shell is hidden because one of its levels is currently opened as a pit. */
    @Volatile var hideKey: String? = null
    @Volatile var shown: List<StationShown> = emptyList()
    @Volatile var walks: List<StationWalk> = emptyList()
}

/** A loaded station and its GPU layout, made once (off the render thread when [buffers] is asked for early). */
internal class StationEntry(val mesh: StationMesh) {
    private var built: StationBuffers? = null

    @Synchronized fun buffers(): StationBuffers = built ?: StationBuffers.of(mesh).also { built = it }
}

/** A station on the map and when it came ([since], uptime ms; 0: it needs no fading in). */
internal class StationShown(val entry: StationEntry, val since: Long) {
    val mesh
        get() = entry.mesh
}

/** Where a station's parts lie in its buffers. */
internal class StationLayout(
    /** Corners of glass in all, and how many of them (the first) are underground. */
    val glassCorners: Int,
    val underGlass: Int,
    /** First segment and count for every pass (underground, above) and kind: [(pass * KINDS + kind) * 2]. */
    val strokes: IntArray,
    /** First corner, count and whether underground (1) of each floor's plate. */
    val plates: IntArray,
    /** First corner and count of each band of the veil. */
    val veil: IntArray,
    /** The mesh's box: least x, y, z, then greatest. */
    val box: FloatArray,
)

/**
 * A station's mesh as the GPU takes it. Pure, for the tests.
 *
 * Glass: a face's three corners with its shade code each (the palette is looked up per face), every pass in the reverse
 * of the mesh's order, because the first face drawn on a pixel is the one that stays. Strokes: a segment with the
 * points before and after it, so the shader rounds a joint as one line. Fills: every ring as a fan of triangles, for an
 * even-odd fill.
 */
internal class StationBuffers(
    val layout: StationLayout,
    val glass: FloatArray,
    val strokes: FloatArray,
    val fills: FloatArray,
) {
    companion object {
        /** The line kinds in the order they are drawn (ghost-layer.ts LINE_ORDER). */
        const val COLUMN = 0
        const val ROOM = 1
        const val LINK = 2
        const val FLOOR = 3
        const val RIDGE = 4
        const val SHELL = 5
        const val KINDS = 6
        /** Floats a corner of glass: x, y, z, shade code. */
        const val GLASS_STRIDE = 4
        /** Floats a segment: the point before, its two ends, the point after. */
        const val STROKE_STRIDE = 12

        fun of(mesh: StationMesh): StationBuffers {
            val v = mesh.vertices
            val faces = min(mesh.shades.size, mesh.triangles.size / 3)
            val underFaces = (mesh.underTriangles / 3).coerceIn(0, faces)
            val glass = FloatArray(faces * 3 * GLASS_STRIDE)
            var o = 0
            fun face(i: Int) {
                for (c in 0 until 3) {
                    val p = mesh.triangles[3 * i + c]
                    glass[o++] = v[3 * p]
                    glass[o++] = v[3 * p + 1]
                    glass[o++] = v[3 * p + 2]
                    glass[o++] = mesh.shades[i].toFloat()
                }
            }
            for (i in underFaces - 1 downTo 0) face(i)
            for (i in faces - 1 downTo underFaces) face(i)

            val strokes = Floats(4096)
            val ranges = IntArray(2 * KINDS * 2)
            fun point(i: Int) = strokes.add(v[3 * i], v[3 * i + 1], v[3 * i + 2])
            fun range(pass: Int, kind: Int, first: Int) {
                ranges[(pass * KINDS + kind) * 2] = first
                ranges[(pass * KINDS + kind) * 2 + 1] = strokes.size / STROKE_STRIDE - first
            }
            // Pairs of vertices in the order of their polylines: a pair that starts where the last one ended goes on.
            fun chain(pass: Int, kind: Int, pairs: IntArray, start: Int, end: Int) {
                val first = strokes.size / STROKE_STRIDE
                var i = start
                while (i + 1 < end) {
                    val a = pairs[i]
                    val b = pairs[i + 1]
                    if (a != b) {
                        point(if (i - 2 >= start && pairs[i - 1] == a) pairs[i - 2] else a)
                        point(a)
                        point(b)
                        point(if (i + 3 < end && pairs[i + 2] == b) pairs[i + 3] else b)
                    }
                    i += 2
                }
                range(pass, kind, first)
            }
            for (pass in 0..1) {
                val under = pass == 0
                fun from(n: Int) = if (under) 0 else n
                fun to(n: Int, size: Int) = if (under) n else size
                chain(pass, COLUMN, mesh.columns, from(mesh.underColumns), to(mesh.underColumns, mesh.columns.size))
                chain(pass, ROOM, mesh.walls, from(mesh.underWalls), to(mesh.underWalls, mesh.walls.size))
                chain(pass, LINK, mesh.links, from(mesh.underLinks), to(mesh.underLinks, mesh.links.size))
                val first = strokes.size / STROKE_STRIDE
                for (plate in mesh.plates) {
                    if ((plate.z < UNDER_GROUND) != under) continue
                    for (ring in plate.rings) {
                        val n = ring.size
                        if (n < 3) continue
                        for (j in 0 until n) {
                            val a = ring[j]
                            val b = ring[(j + 1) % n]
                            if (a == b) continue
                            point(ring[(j + n - 1) % n])
                            point(a)
                            point(b)
                            point(ring[(j + 2) % n])
                        }
                    }
                }
                range(pass, FLOOR, first)
                chain(pass, RIDGE, mesh.creases, from(mesh.underCreases), to(mesh.underCreases, mesh.creases.size))
                chain(pass, SHELL, mesh.outlines, from(mesh.underOutlines), to(mesh.underOutlines, mesh.outlines.size))
            }

            val fills = Floats(1024)
            fun fan(ring: IntArray) {
                for (j in 1 until ring.size - 1) {
                    for (p in intArrayOf(ring[0], ring[j], ring[j + 1])) fills.add(v[3 * p], v[3 * p + 1], v[3 * p + 2])
                }
            }
            val plates = IntArray(mesh.plates.size * 3)
            for ((k, plate) in mesh.plates.withIndex()) {
                val first = fills.size / 3
                for (ring in plate.rings) fan(ring)
                plates[3 * k] = first
                plates[3 * k + 1] = fills.size / 3 - first
                plates[3 * k + 2] = if (plate.z < UNDER_GROUND) 1 else 0
            }
            val veil = IntArray(mesh.veil.size * 2)
            for ((k, rings) in mesh.veil.withIndex()) {
                val first = fills.size / 3
                for (ring in rings) fan(ring)
                veil[2 * k] = first
                veil[2 * k + 1] = fills.size / 3 - first
            }

            val box =
                floatArrayOf(
                    Float.POSITIVE_INFINITY,
                    Float.POSITIVE_INFINITY,
                    Float.POSITIVE_INFINITY,
                    Float.NEGATIVE_INFINITY,
                    Float.NEGATIVE_INFINITY,
                    Float.NEGATIVE_INFINITY,
                )
            for (i in 0 until v.size / 3) for (a in 0 until 3) {
                box[a] = min(box[a], v[3 * i + a])
                box[3 + a] = max(box[3 + a], v[3 * i + a])
            }
            if (v.isEmpty()) box.fill(0f)
            return StationBuffers(
                StationLayout(faces * 3, underFaces * 3, ranges, plates, veil, box),
                glass,
                strokes.toArray(),
                fills.toArray(),
            )
        }
    }
}

/** Floats that grow. */
internal class Floats(capacity: Int) {
    var data = FloatArray(capacity)
        private set

    var size = 0
        private set

    fun clear() {
        size = 0
    }

    fun reserve(more: Int) {
        if (size + more > data.size) data = data.copyOf(max(data.size * 2, size + more))
    }

    fun add(x: Float, y: Float, z: Float) {
        reserve(3)
        data[size++] = x
        data[size++] = y
        data[size++] = z
    }

    fun toArray() = data.copyOf(size)
}

/**
 * Polylines in screen pixels as the stroke shader takes them ([StationBuffers.STROKE_STRIDE] floats a segment). Pure,
 * for the tests.
 */
internal class StrokePath {
    val floats = Floats(256)
    val segments
        get() = floats.size / StationBuffers.STROKE_STRIDE

    private var x = 0f
    private var y = 0f
    /** Where the open polyline's last segment starts in [floats], or -1 for none. */
    private var last = -1

    fun clear() {
        floats.clear()
        last = -1
    }

    fun moveTo(x: Float, y: Float) {
        this.x = x
        this.y = y
        last = -1
    }

    fun lineTo(toX: Float, toY: Float) {
        val o = floats.size
        if (last >= 0) floats.add(floats.data[last + 3], floats.data[last + 4], 0f) else floats.add(x, y, 0f)
        floats.add(x, y, 0f)
        floats.add(toX, toY, 0f)
        // (its own end until a segment follows)
        floats.add(toX, toY, 0f)
        if (last >= 0) {
            floats.data[last + 9] = toX
            floats.data[last + 10] = toY
        }
        last = o
        x = toX
        y = toY
    }
}

/**
 * The raised walk in screen pixels (y up, as GL counts them): its casing, the walk above and below ground, the stairs'
 * hatches and the arrows. Pure, for the tests; [build] is called with every vertex projected.
 */
internal class WalkStrokes {
    val outline = StrokePath()
    val above = StrokePath()
    val under = StrokePath()
    val steps = StrokePath()
    val arrows = StrokePath()
    /** The walk's width in pixels, as the flat walk has it at this zoom (MapStyles walk-line). */
    var band = 0f
        private set

    /** [xy]: two floats a vertex; [clip]: its screen edge bits, or [BEHIND_EYE]. */
    fun build(walk: StationWalk, xy: FloatArray, clip: IntArray, dp: Float, zoom: Double) {
        outline.clear()
        above.clear()
        under.clear()
        steps.clear()
        arrows.clear()
        band = dp * (3.5f + 4.5f * ((zoom - 10) / 7).coerceIn(0.0, 1.0).toFloat())
        val spacing = dp * (18f + 12f * ((zoom - 14.5) / 3.5).coerceIn(0.0, 1.0).toFloat())
        var last: StrokePath? = null
        var toArrow = spacing / 2
        for (i in 0 until walk.vertices.size / 3 - 1) {
            if (clip[i] == BEHIND_EYE || clip[i + 1] == BEHIND_EYE || (clip[i] and clip[i + 1]) != 0) {
                last = null
                continue
            }
            val x = xy[i * 2]
            val y = xy[i * 2 + 1]
            val endX = xy[i * 2 + 2]
            val endY = xy[i * 2 + 3]
            val len = hypot(endX - x, endY - y)
            if (len < 0.01f) continue
            val dx = (endX - x) / len
            val dy = (endY - y) / len
            val below = minOf(walk.vertices[i * 3 + 2], walk.vertices[i * 3 + 5]) < 0
            val path = if (below) under else above
            if (last == null) outline.moveTo(x, y)
            outline.lineTo(endX, endY)
            if (last !== path) path.moveTo(x, y)
            path.lineTo(endX, endY)
            last = path
            // A hatch represents the stair flight, never an inferred count of physical steps.
            if (walk.stairs[i]) {
                val stride = dp * 4.5f
                var d = stride / 2
                val half = band * 0.48f
                while (d < len) {
                    val a = x + d * dx
                    val b = y + d * dy
                    steps.moveTo(a - half * dy, b + half * dx)
                    steps.lineTo(a + half * dy, b - half * dx)
                    d += stride
                }
            }
            val size = band * 0.32f
            while (toArrow < len) {
                val a = x + toArrow * dx
                val b = y + toArrow * dy
                arrows.moveTo(a - size * (dy + dx), b + size * (dx - dy))
                arrows.lineTo(a + size * 0.6f * dx, b + size * 0.6f * dy)
                arrows.lineTo(a + size * (dy - dx), b - size * (dx + dy))
                toArrow += spacing
            }
            toArrow -= len
        }
    }
}

internal object StationShaders {
    /** A face in the colour of its shade code (StationLook's palette as a 512 × 1 texture). */
    const val GLASS_VERTEX =
        """#version 300 es
uniform mat4 uMatrix;
uniform highp sampler2D uShades;
in vec3 aPos;
in float aShade;
flat out vec4 vColor;
void main() {
    vColor = texelFetch(uShades, ivec2(int(aShade + 0.5), 0), 0);
    gl_Position = uMatrix * vec4(aPos, 1.0);
}
"""
    const val GLASS_FRAGMENT =
        """#version 300 es
precision mediump float;
uniform float uAlpha;
flat in vec4 vColor;
out vec4 fragColor;
void main() {
    float a = vColor.a * uAlpha;
    fragColor = vec4(vColor.rgb * a, a);
}
"""
    const val FILL_VERTEX =
        """#version 300 es
uniform mat4 uMatrix;
in vec3 aPos;
void main() { gl_Position = uMatrix * vec4(aPos, 1.0); }
"""
    const val FILL_FRAGMENT =
        """#version 300 es
precision mediump float;
uniform vec4 uColor;
out vec4 fragColor;
void main() { fragColor = uColor; }
"""
    /**
     * A segment as a quad round its two ends on the screen, one instance each. The fragment's coverage comes from its
     * distance to the segment and to the two beside it, so the pixels of a joint get the same value whichever of the
     * segments draws them.
     */
    const val STROKE_VERTEX =
        """#version 300 es
uniform mat4 uMatrix;
uniform vec2 uViewport;
uniform float uHalf;
uniform float uNear;
in vec3 aBefore;
in vec3 aFrom;
in vec3 aTo;
in vec3 aAfter;
flat out vec4 vEnds;
flat out vec4 vBeside;
vec2 screen(vec4 c) { return (c.xy / c.w * 0.5 + 0.5) * uViewport; }
void main() {
    vec4 a = uMatrix * vec4(aFrom, 1.0);
    vec4 b = uMatrix * vec4(aTo, 1.0);
    vec4 p = uMatrix * vec4(aBefore, 1.0);
    vec4 n = uMatrix * vec4(aAfter, 1.0);
    vEnds = vec4(0.0);
    vBeside = vec4(0.0);
    if (a.w < uNear && b.w < uNear) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
    // (an end behind the eye is cut where the eye begins to see, and has no neighbour there)
    bool cutA = a.w < uNear;
    bool cutB = b.w < uNear;
    if (cutA) a = mix(a, b, (uNear - a.w) / (b.w - a.w));
    if (cutB) b = mix(b, a, (uNear - b.w) / (a.w - b.w));
    if (cutA || p.w < uNear) p = a;
    if (cutB || n.w < uNear) n = b;
    vec2 sa = screen(a);
    vec2 sb = screen(b);
    vec2 d = sb - sa;
    float len = length(d);
    vec2 dir = len > 1e-4 ? d / len : vec2(1.0, 0.0);
    vec2 across = vec2(-dir.y, dir.x);
    float pad = uHalf + 1.0;
    float along = float(gl_VertexID & 1);
    float side = float(gl_VertexID >> 1) * 2.0 - 1.0;
    vec2 s = mix(sa, sb, along) + dir * (along * 2.0 - 1.0) * pad + across * side * pad;
    vEnds = vec4(sa, sb);
    vBeside = vec4(screen(p), screen(n));
    gl_Position = vec4(s / uViewport * 2.0 - 1.0, 0.0, 1.0);
}
"""
    const val STROKE_FRAGMENT =
        """#version 300 es
precision highp float;
uniform float uHalf;
uniform vec4 uColor;
uniform float uCore;
flat in vec4 vEnds;
flat in vec4 vBeside;
out vec4 fragColor;
float away(vec2 p, vec2 a, vec2 b) {
    vec2 ab = b - a;
    float l2 = dot(ab, ab);
    float t = l2 > 1e-6 ? clamp(dot(p - a, ab) / l2, 0.0, 1.0) : 0.0;
    return length(p - a - ab * t);
}
void main() {
    vec2 p = gl_FragCoord.xy;
    float d = min(away(p, vEnds.xy, vEnds.zw), min(away(p, vBeside.xy, vEnds.xy), away(p, vEnds.zw, vBeside.zw)));
    // (how much of the pixel the line's width covers at this distance)
    float cover = clamp(min(uHalf, d + 0.5) - max(-uHalf, d - 0.5), 0.0, 1.0);
    if (cover < uCore) discard;
    fragColor = uColor * cover;
}
"""
}

/** One station's buffers on the GPU. */
private class GpuStation(val layout: StationLayout) {
    var glass = 0
    var strokes = 0
    var fills = 0
}

/**
 * Draws the stations and walks of [shared] into the layer's target. Translucent parts must not pile up where they
 * overlap, which a painter does by stroking a whole path at once. Here the stencil does it: every group of faces or
 * lines draws a pixel once (the low seven bits hold the group's number), and a ring is filled even-odd with the top
 * bit. Every call on the render thread.
 */
internal class StationScene(private val shared: StationShared) {
    private var glass = 0
    private var fill = 0
    private var stroke = 0
    private var ug = IntArray(0)
    private var uf = IntArray(0)
    private var us = IntArray(0)
    private val vertexArrays = IntArray(3)
    /** Dark above, dark under, light above, light under. */
    private val palettes = IntArray(4)
    private var walkBuffer = 0
    private val gpu = HashMap<StationMesh, GpuStation>()
    private val fades = StationFades()
    private val walkStrokes = WalkStrokes()
    private val m = FloatArray(16)
    private val pixels = FloatArray(16)
    private val range = DoubleArray(2)
    private val v2 = DoubleArray(2)
    private val ids = IntArray(1)
    private var xy = FloatArray(0)
    private var clip = IntArray(0)
    private var transfer: ByteBuffer = ByteBuffer.allocateDirect(1 shl 16).order(ByteOrder.nativeOrder())
    private var ref = 0
    private var ready = false
    /** After [draw]: a station is still fading in. */
    var more = false
        private set

    /** A new context (after a loss too). False when this GPU cannot draw the stations. */
    fun init(): Boolean {
        contextLost()
        glass =
            MapLayerPrograms.build(
                TAG,
                StationShaders.GLASS_VERTEX,
                StationShaders.GLASS_FRAGMENT,
                listOf("aPos", "aShade"),
            )
        fill = MapLayerPrograms.build(TAG, StationShaders.FILL_VERTEX, StationShaders.FILL_FRAGMENT, listOf("aPos"))
        stroke =
            MapLayerPrograms.build(
                TAG,
                StationShaders.STROKE_VERTEX,
                StationShaders.STROKE_FRAGMENT,
                listOf("aBefore", "aFrom", "aTo", "aAfter"),
            )
        if (glass == 0 || fill == 0 || stroke == 0) return false
        ug = MapLayerPrograms.uniforms(glass, listOf("uMatrix", "uShades", "uAlpha"))
        uf = MapLayerPrograms.uniforms(fill, listOf("uMatrix", "uColor"))
        us = MapLayerPrograms.uniforms(stroke, listOf("uMatrix", "uViewport", "uHalf", "uNear", "uColor", "uCore"))
        // Runs in RenderCustomLayer::update() without setDirtyState(), so leave MapLibre's bindings intact.
        GLES20.glGetIntegerv(GLES30.GL_VERTEX_ARRAY_BINDING, ids, 0)
        val prevVao = ids[0]
        GLES20.glGetIntegerv(GLES20.GL_ACTIVE_TEXTURE, ids, 0)
        val prevActive = ids[0]
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glGetIntegerv(GLES20.GL_TEXTURE_BINDING_2D, ids, 0)
        val prevTex0 = ids[0]
        try {
            GLES30.glGenVertexArrays(3, vertexArrays, 0)
            GLES30.glBindVertexArray(vertexArrays[GLASS])
            GLES20.glEnableVertexAttribArray(0)
            GLES20.glEnableVertexAttribArray(1)
            GLES30.glBindVertexArray(vertexArrays[FILL])
            GLES20.glEnableVertexAttribArray(0)
            GLES30.glBindVertexArray(vertexArrays[STROKE])
            for (k in 0..3) {
                GLES20.glEnableVertexAttribArray(k)
                GLES30.glVertexAttribDivisor(k, 1)
            }
            val looks =
                arrayOf(StationLook.darkAbove, StationLook.darkUnder, StationLook.lightAbove, StationLook.lightUnder)
            GLES20.glGenTextures(4, palettes, 0)
            for ((k, look) in looks.withIndex()) {
                val b = bytes(look.shades.size * 4)
                // (ARGB words to the bytes GL reads: red first)
                for (c in look.shades) {
                    b.put((c shr 16).toByte())
                    b.put((c shr 8).toByte())
                    b.put(c.toByte())
                    b.put((c ushr 24).toByte())
                }
                b.flip()
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, palettes[k])
                GLES20.glTexImage2D(
                    GLES20.GL_TEXTURE_2D,
                    0,
                    GLES30.GL_RGBA8,
                    look.shades.size,
                    1,
                    0,
                    GLES20.GL_RGBA,
                    GLES20.GL_UNSIGNED_BYTE,
                    b,
                )
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_NEAREST)
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_NEAREST)
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            }
        } finally {
            GLES30.glBindVertexArray(prevVao)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, prevTex0)
            GLES20.glActiveTexture(prevActive)
        }
        ready = true
        return true
    }

    /** Every GL handle is gone with the context; the stations' layouts stay and are uploaded again. */
    fun contextLost() {
        gpu.clear()
        glass = 0
        fill = 0
        stroke = 0
        walkBuffer = 0
        vertexArrays.fill(0)
        palettes.fill(0)
        ready = false
    }

    /** Whether this frame has a station or a walk to draw. */
    fun wants(view: CityView): Boolean = ready && (stationsShow(view) || shared.walks.isNotEmpty())

    /** Whether any station or walk is actually visible on screen (skips clearing/resolving an empty target). */
    fun hasVisible(view: CityView, now: Long): Boolean {
        more = false
        if (!ready) return false
        if (shared.walks.isNotEmpty()) return true
        if (!stationsShow(view)) return false
        val res =
            checkStationVisibility(
                shared.shown,
                view,
                now,
                shared.hasRoute,
                shared.animate,
                fades,
                range,
                shared.hideKey,
            )
        if (res and STATION_ARRIVING != 0) more = true
        return res and STATION_VISIBLE != 0
    }

    /** Releases GPU buffers of stations no longer in [StationShared.shown]; touches no active GL bindings. */
    fun pruneUnused() {
        if (gpu.isEmpty()) return
        val shown = shared.shown
        val it = gpu.entries.iterator()
        while (it.hasNext()) {
            val e = it.next()
            var kept = false
            for (i in shown.indices) {
                if (shown[i].mesh === e.key) {
                    kept = true
                    break
                }
            }
            if (!kept) {
                release(e.value)
                it.remove()
            }
        }
    }

    private fun stationsShow(view: CityView) =
        shared.enabled && shared.shown.isNotEmpty() && view.zoom >= DRAW_ZOOM && view.tilt > FLAT_TILT

    /** Into the bound target ([width] × [height] px, its stencil empty), over what is there. [dp]: pixels a dp. */
    fun draw(view: CityView, now: Long, dp: Float, width: Int, height: Int) {
        more = false
        if (!ready) return
        val shown = shared.shown
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthMask(false)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glDisable(GLES20.GL_POLYGON_OFFSET_FILL)
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
        GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        GLES20.glEnable(GLES20.GL_STENCIL_TEST)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        ref = 0
        if (stationsShow(view)) {
            val dark = shared.dark
            val hasRoute = shared.hasRoute
            val animate = shared.animate
            val hideKey = shared.hideKey
            for (s in shown) {
                if (hideKey != null && s.mesh.key == hideKey) continue
                station(s, view, now, dp, width, height, dark, hasRoute, animate)
            }
        }
        val walks = shared.walks
        // Keep the current path until its flat replacement has been submitted to MapLibre.
        for (w in walks) walk(w, view, dp, width, height)
        // (a station no longer on the map gives its buffers back)
        pruneUnused()
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glStencilMask(0xff)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        GLES30.glBindVertexArray(0)
    }

    private fun station(
        s: StationShown,
        view: CityView,
        now: Long,
        dp: Float,
        width: Int,
        height: Int,
        dark: Boolean,
        hasRoute: Boolean,
        animate: Boolean,
    ) {
        val arrival = if (s.since == 0L) 1f else arrivalFade((now - s.since).coerceAtLeast(0L), animate)
        if (arrival < 1f) more = true
        fades.update(view.zoom, view.tilt, hasRoute, arrival)
        if (fades.shell < 0.01f) return
        val frame = s.mesh.frame
        val box = s.entry.buffers().layout.box
        val onScreen =
            view.box(
                frame.longitude,
                frame.latitude,
                box[0].toDouble(),
                box[1].toDouble(),
                box[3].toDouble(),
                box[4].toDouble(),
                box[2].toDouble(),
                box[5].toDouble(),
                range,
                mercator = true,
            )
        if (!onScreen) return
        val g = gpu(s) ?: return
        view.matrix(frame.longitude, frame.latitude, 1.0, view.near, view.near * FAR, m, mercator = true)
        val thin = dp * fades.thin
        val near = view.near.toFloat()
        if (s.mesh.hasUnder) pass(g, true, dark, thin, near, width, height)
        if (g.layout.veil.isNotEmpty() && fades.shell >= 0.01f) {
            val color = if (dark) StationLook.DARK_VEIL_COLOR else StationLook.LIGHT_VEIL_COLOR
            val bands = if (dark) StationLook.DARK_VEIL_BANDS else StationLook.LIGHT_VEIL_BANDS
            var bound = false
            for (k in 0 until g.layout.veil.size / 2) {
                val count = g.layout.veil[2 * k + 1]
                val a = bands[min(k, bands.lastIndex)] * fades.shell
                if (count <= 0 || a < 0.004f) continue
                if (!bound) {
                    beginFill(g.fills)
                    bound = true
                }
                drawFill(g.layout.veil[2 * k], count, color, a)
            }
        }
        pass(g, false, dark, thin, near, width, height)
    }

    /** One pass: the floors' plates, the glass over them as a single pane, then the lines in LINE_ORDER. */
    private fun pass(g: GpuStation, under: Boolean, dark: Boolean, thin: Float, near: Float, width: Int, height: Int) {
        val look = StationLook.palette(dark, under)
        val l = g.layout
        if (fades.floor >= 0.01f) {
            val plateAlpha = look.plateAlpha * fades.floor
            if (plateAlpha >= 0.004f) {
                var bound = false
                for (k in 0 until l.plates.size / 3) {
                    if ((l.plates[3 * k + 2] == 1) != under) continue
                    val count = l.plates[3 * k + 1]
                    if (count <= 0) continue
                    if (!bound) {
                        beginFill(g.fills)
                        bound = true
                    }
                    drawFill(l.plates[3 * k], count, look.plateColor, plateAlpha)
                }
            }
        }
        val first = if (under) 0 else l.underGlass
        val count = if (under) l.underGlass else l.glassCorners - l.underGlass
        val alpha = look.maxGlassAlpha * fades.shell
        if (count > 0 && alpha >= 0.004f) {
            GLES20.glUseProgram(glass)
            GLES30.glBindVertexArray(vertexArrays[GLASS])
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, g.glass)
            GLES20.glVertexAttribPointer(0, 3, GLES20.GL_FLOAT, false, 16, 0)
            GLES20.glVertexAttribPointer(1, 1, GLES20.GL_FLOAT, false, 16, 12)
            GLES20.glUniformMatrix4fv(ug[0], 1, false, m, 0)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, palettes[(if (dark) 0 else 2) + if (under) 1 else 0])
            GLES20.glUniform1i(ug[1], 0)
            GLES20.glUniform1f(ug[2], alpha)
            once()
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, first, count)
        }
        val p = if (under) 0 else 1
        var strokeBound = false
        fun line(kind: Int, widthDp: Float, color: Int, a: Float) {
            val o = (p * StationBuffers.KINDS + kind) * 2
            val segs = l.strokes[o + 1]
            val widthPx = widthDp * thin
            if (segs <= 0 || a < 0.01f || !strokeCoreNeeded(widthPx, CORES[CORES.lastIndex])) return
            if (!strokeBound) {
                beginStroke(g.strokes, m, near, width, height)
                strokeBound = true
            }
            drawStroke(l.strokes[o], segs, widthPx, color, a)
        }
        line(StationBuffers.COLUMN, StationLook.COLUMN_WIDTH, look.columnColor, fades.column * look.columnAlpha)
        line(StationBuffers.ROOM, StationLook.ROOM_WIDTH, look.roomColor, fades.room * look.roomAlpha)
        line(StationBuffers.LINK, StationLook.LINK_WIDTH, look.linkColor, fades.link * look.linkAlpha)
        line(StationBuffers.FLOOR, StationLook.FLOOR_WIDTH, look.floorColor, fades.floor * look.floorAlpha)
        line(StationBuffers.RIDGE, StationLook.RIDGE_WIDTH, look.ridgeColor, fades.ridge * look.ridgeAlpha)
        line(StationBuffers.SHELL, StationLook.SHELL_WIDTH, look.shellColor, fades.shell * look.shellAlpha)
    }

    /** From here on a pixel is drawn once, until the next call. */
    private fun once() {
        if (ref >= 0x7f) {
            GLES20.glStencilMask(0x7f)
            GLES20.glClearStencil(0)
            GLES20.glClear(GLES20.GL_STENCIL_BUFFER_BIT)
            ref = 0
        }
        ref++
        GLES20.glStencilMask(0x7f)
        GLES20.glStencilFunc(GLES20.GL_NOTEQUAL, ref, 0x7f)
        GLES20.glStencilOp(GLES20.GL_KEEP, GLES20.GL_KEEP, GLES20.GL_REPLACE)
    }

    /** Sets fill program, VAO, buffer and matrix once for a run of [drawFill] calls. */
    private fun beginFill(buffer: Int) {
        GLES20.glUseProgram(fill)
        GLES30.glBindVertexArray(vertexArrays[FILL])
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, buffer)
        GLES20.glVertexAttribPointer(0, 3, GLES20.GL_FLOAT, false, 12, 0)
        GLES20.glUniformMatrix4fv(uf[0], 1, false, m, 0)
    }

    /** Rings as fans of triangles ([count] corners from [first]), filled even-odd in [color] at [alpha]. */
    private fun drawFill(first: Int, count: Int, color: Int, alpha: Float) {
        // The top bit counts the triangles over a pixel; then the odd ones are coloured and the bit is taken back.
        GLES20.glColorMask(false, false, false, false)
        GLES20.glStencilMask(0x80)
        GLES20.glStencilFunc(GLES20.GL_ALWAYS, 0, 0x80)
        GLES20.glStencilOp(GLES20.GL_KEEP, GLES20.GL_KEEP, GLES20.GL_INVERT)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLES, first, count)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glStencilFunc(GLES20.GL_EQUAL, 0x80, 0x80)
        colour(uf[1], color, alpha)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLES, first, count)
    }

    /** Sets stroke program, VAO, buffer and frame-invariant uniforms once for a run of [drawStroke] calls. */
    private fun beginStroke(buffer: Int, matrix: FloatArray, near: Float, width: Int, height: Int) {
        GLES20.glUseProgram(stroke)
        GLES30.glBindVertexArray(vertexArrays[STROKE])
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, buffer)
        GLES20.glUniformMatrix4fv(us[0], 1, false, matrix, 0)
        GLES20.glUniform2f(us[1], width.toFloat(), height.toFloat())
        GLES20.glUniform1f(us[3], near)
    }

    /** [count] segments from [first] of the bound stroke buffer, [widthPx] wide, as one translucent shape. */
    private fun drawStroke(first: Int, count: Int, widthPx: Float, color: Int, alpha: Float) {
        val stride = StationBuffers.STROKE_STRIDE * 4
        for (k in 0..3) GLES20.glVertexAttribPointer(k, 3, GLES20.GL_FLOAT, false, stride, first * stride + 12 * k)
        GLES20.glUniform1f(us[2], widthPx / 2f)
        colour(us[4], color, alpha)
        once()
        // The fullest pixels first: where two lines of the group meet, the one that covers a pixel more keeps it.
        // In STROKE_FRAGMENT, cover <= min(1, 2 * uHalf) == min(1, widthPx), so passes with widthPx < core discard all.
        for (core in CORES) {
            if (!strokeCoreNeeded(widthPx, core)) continue
            GLES20.glUniform1f(us[5], core)
            GLES30.glDrawArraysInstanced(GLES20.GL_TRIANGLE_STRIP, 0, 4, count)
        }
    }

    private fun colour(uniform: Int, color: Int, alpha: Float) {
        val a = alpha.coerceIn(0f, 1f)
        GLES20.glUniform4f(
            uniform,
            (color shr 16 and 0xff) / 255f * a,
            (color shr 8 and 0xff) / 255f * a,
            (color and 0xff) / 255f * a,
            a,
        )
    }

    private fun walk(w: StationWalk, view: CityView, dp: Float, width: Int, height: Int) {
        val n = w.vertices.size / 3
        if (n < 2) return
        if (clip.size < n) {
            xy = FloatArray(n * 2)
            clip = IntArray(n)
        }
        val frame = w.frame
        var common = 31
        for (i in 0 until n) {
            val depth =
                view.project(
                    frame.longitude,
                    frame.latitude,
                    w.vertices[3 * i].toDouble(),
                    w.vertices[3 * i + 1].toDouble(),
                    w.vertices[3 * i + 2].toDouble(),
                    v2,
                    mercator = true,
                )
            if (depth < view.near) {
                clip[i] = BEHIND_EYE
                common = common and BEHIND_EYE
                continue
            }
            val x = ((v2[0] * 0.5 + 0.5) * width).toFloat()
            val y = ((v2[1] * 0.5 + 0.5) * height).toFloat()
            xy[2 * i] = x
            xy[2 * i + 1] = y
            val code = (if (x < 0) 1 else if (x > width) 2 else 0) or (if (y < 0) 4 else if (y > height) 8 else 0)
            clip[i] = code
            common = common and code
        }
        if (common != 0) return
        val strokes = walkStrokes
        strokes.build(w, xy, clip, dp, view.zoom)
        if (strokes.outline.segments == 0) return
        if (walkBuffer == 0) {
            GLES20.glGenBuffers(1, ids, 0)
            walkBuffer = ids[0]
        }
        if (walkBuffer == 0) return
        // (pixels to clip space: the strokes are laid out on the screen already)
        pixels.fill(0f)
        pixels[0] = 2f / width
        pixels[5] = 2f / height
        pixels[10] = 1f
        pixels[12] = -1f
        pixels[13] = -1f
        pixels[15] = 1f
        val opacity = w.opacity.toFloat()
        beginStroke(walkBuffer, pixels, -1f, width, height)
        fun path(p: StrokePath, widthPx: Float, color: Int, alpha: Float) {
            val a = opacity * alpha
            if (p.segments == 0 || a < 0.01f || !strokeCoreNeeded(widthPx, CORES[CORES.lastIndex])) return
            val b = bytes(p.floats.size * 4)
            b.asFloatBuffer().put(p.floats.data, 0, p.floats.size)
            GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, p.floats.size * 4, b, GLES20.GL_DYNAMIC_DRAW)
            drawStroke(0, p.segments, widthPx, color, a)
        }
        path(strokes.outline, strokes.band + 2.5f * dp, WALK_INK, 0.8f)
        path(strokes.above, strokes.band, WALK_ABOVE, 1f)
        path(strokes.under, strokes.band, WALK_UNDER, 1f)
        path(strokes.steps, dp, WALK_INK, 0.42f)
        path(strokes.arrows, dp * 1.5f, WALK_INK, 1f)
    }

    private fun gpu(s: StationShown): GpuStation? {
        gpu[s.mesh]?.let {
            return it
        }
        val b = s.entry.buffers()
        val g = GpuStation(b.layout)
        g.glass = upload(b.glass)
        g.strokes = upload(b.strokes)
        g.fills = upload(b.fills)
        if (g.glass == 0 || g.strokes == 0 || g.fills == 0) {
            release(g)
            return null
        }
        gpu[s.mesh] = g
        return g
    }

    private fun upload(data: FloatArray): Int {
        GLES20.glGenBuffers(1, ids, 0)
        val buffer = ids[0]
        if (buffer == 0) return 0
        val b = bytes(data.size * 4)
        b.asFloatBuffer().put(data)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, buffer)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, data.size * 4, b, GLES20.GL_STATIC_DRAW)
        return buffer
    }

    private fun bytes(n: Int): ByteBuffer {
        if (transfer.capacity() < n)
            transfer =
                ByteBuffer.allocateDirect(Integer.highestOneBit(max(n, 2) - 1) shl 1).order(ByteOrder.nativeOrder())
        transfer.clear()
        transfer.limit(n)
        return transfer
    }

    private fun release(g: GpuStation) {
        for (b in intArrayOf(g.glass, g.strokes, g.fills)) if (b != 0) {
            ids[0] = b
            GLES20.glDeleteBuffers(1, ids, 0)
        }
    }

    /** On memory pressure: the stations' buffers go (uploaded again when drawn) and the staging buffer shrinks. */
    fun trim() {
        for (g in gpu.values) release(g)
        gpu.clear()
        if (transfer.capacity() > 1 shl 16)
            transfer = ByteBuffer.allocateDirect(1 shl 16).order(ByteOrder.nativeOrder())
    }

    /** The context is about to go: frees what it holds. */
    fun contextDestroyed() {
        for (g in gpu.values) release(g)
        if (walkBuffer != 0) {
            ids[0] = walkBuffer
            GLES20.glDeleteBuffers(1, ids, 0)
        }
        for (p in intArrayOf(glass, fill, stroke)) if (p != 0) GLES20.glDeleteProgram(p)
        if (vertexArrays[0] != 0) GLES30.glDeleteVertexArrays(3, vertexArrays, 0)
        if (palettes[0] != 0) GLES20.glDeleteTextures(4, palettes, 0)
        contextLost()
    }

    companion object {
        const val DRAW_ZOOM = 14.3
        const val FLAT_TILT = 5.0
        private const val GLASS = 0
        private const val FILL = 1
        private const val STROKE = 2
        /** Nothing of a station is cut off behind it: only the eye's own near edge counts. */
        private const val FAR = 1e6
        /** The least coverage a pixel needs in each of a stroke's turns. */
        private val CORES = floatArrayOf(0.999f, 0.5f, 0.004f)
        private const val WALK_INK = 0xff14161a.toInt()
        private const val WALK_ABOVE = 0xffffd34b.toInt()
        private const val WALK_UNDER = 0xffffe199.toInt()
    }
}

internal const val STATION_VISIBLE = 1
internal const val STATION_ARRIVING = 2

/**
 * In [StationShaders.STROKE_FRAGMENT], `cover = clamp(min(uHalf, d + 0.5) - max(-uHalf, d - 0.5), 0, 1)`, bounded above
 * by `2 * uHalf == widthPx`. Any pass with `widthPx < core` discards every fragment.
 */
internal fun strokeCoreNeeded(widthPx: Float, core: Float): Boolean = widthPx >= core - 1e-4f

/** Pure frustum & fade check for [StationScene.hasVisible], kept free of GL for unit tests. */
internal fun checkStationVisibility(
    shown: List<StationShown>,
    view: CityView,
    now: Long,
    hasRoute: Boolean,
    animate: Boolean,
    fades: StationFades,
    range: DoubleArray,
    hideKey: String? = null,
): Int {
    var flags = 0
    for (i in shown.indices) {
        val s = shown[i]
        if (hideKey != null && s.mesh.key == hideKey) continue
        val arrival = if (s.since == 0L) 1f else arrivalFade((now - s.since).coerceAtLeast(0L), animate)
        val arriving = arrival < 1f
        fades.update(view.zoom, view.tilt, hasRoute, arrival)
        if (fades.shell < 0.01f && !arriving) continue
        val frame = s.mesh.frame
        val box = s.entry.buffers().layout.box
        if (
            !view.box(
                frame.longitude,
                frame.latitude,
                box[0].toDouble(),
                box[1].toDouble(),
                box[3].toDouble(),
                box[4].toDouble(),
                box[2].toDouble(),
                box[5].toDouble(),
                range,
                mercator = true,
            )
        )
            continue
        if (arriving) flags = flags or STATION_ARRIVING
        if (fades.shell >= 0.01f) {
            flags = flags or STATION_VISIBLE
            return flags
        }
    }
    return flags
}
