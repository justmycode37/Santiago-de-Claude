package app.omniroute.santiago.map.levels

import android.opengl.GLES20
import android.opengl.GLES30
import app.omniroute.santiago.map.BaseMap
import app.omniroute.santiago.map.CityOrigin
import app.omniroute.santiago.map.CityView
import app.omniroute.santiago.rendering.MapLayerPrograms
import java.nio.ByteBuffer
import kotlin.math.max
import kotlin.math.min

private const val TAG = "LevelGlScene"

/** Snapshot handed from the main thread to MapLibre's render thread describing the currently opened station level. */
internal class ActiveLevel(
    val scene: LevelScene,
    val floor: LevelFloor,
    /** Uptime ms when this floor opened (0 = show immediately without fade). */
    val sinceMs: Long,
)

/** Main-thread -> GL-thread shared state for [LevelGlScene]. Every field is read once per frame. */
internal class LevelShared {
    @Volatile var active: ActiveLevel? = null
    @Volatile var theme: BaseMap = BaseMap.DAY
    @Volatile var animate: Boolean = true
    @Volatile var enabled: Boolean = true
}

/**
 * GLES 3.0 renderer for an opened station level inside `CityLayer`'s offscreen MSAA `MapLayerTarget`.
 *
 * Rendering strategy (Android MapLibre):
 * - **Pass 1 (Opaque interior + back pit walls)**: the floors one may look down to (dimmed), the floor itself, the
 *   ground between its corridors and one under all of it, the street lip and **back-facing pit rim walls**
 *   (`dot(inwardNormal.xy, toEye.xy) > 0`) with full hardware depth testing (`GL_LESS`), completely replacing
 *   MapLibre's flat map inside the pit. What the triangles are the shared rules say ([LevelMesh]).
 * - **Pass 2 (Interior glass)**: draws stairwell railings and lift shafts blended over the interior (`depthMask =
 *   false`).
 * - **Pass 3 (See-through front pit wall)**: for underground floors, draws **front-facing pit rim walls**
 *   (`dot(inwardNormal.xy, toEye.xy) <= 0`) depth-tested against the pit floor with `glBlendFunc(GL_ZERO,
 *   GL_ONE_MINUS_SRC_ALPHA)` and stencil-once guard. Scaling premultiplied `(floorRgb, 1)` in `MapLayerTarget` by `(1 -
 *   frontCover)` causes `MapLayerTarget.composite()` (`GL_ONE, GL_ONE_MINUS_SRC_ALPHA`) to output `floorRgb * (1 -
 *   frontCover) + frontCover * mapLibreGround` — letting MapLibre's real streets/aerial imagery show through the front
 *   pit wall cleanly (64–78% across the cut, 100% at the lower foot), with zero extra framebuffer copying.
 *
 * When the map is flat (`tilt <= 5°`) or GL is unavailable, `MapStyles`'s 2D `santiago-level-plan` layer renders the
 * floor plan instead.
 */
internal class LevelGlScene(private val shared: LevelShared) {
    private var solidProg = 0
    private var rimBackProg = 0
    private var rimFrontProg = 0
    private var groundProg = 0
    private var uSolid = IntArray(0)
    private var uGround = IntArray(0)
    private var uRimBack = IntArray(0)
    private var uRimFront = IntArray(0)
    private var vao = 0
    private var ready = false

    /** Memory did not suffice for a level: the flat plan stays, also in a context made anew. */
    private var gaveUp = false

    val usable: Boolean
        get() = ready && !gaveUp

    private var uploadedMesh: LevelMesh? = null
    private var uploadedFloor: LevelFloor? = null
    private var body = Buffers()
    private var rim = Buffers()
    private var maskTex = 0

    private class Buffers(val vertices: Int = 0, val indices: Int = 0)

    private val matrix = FloatArray(16)
    private val eye = DoubleArray(3)
    private val range = DoubleArray(2)
    private val ids = IntArray(3)

    /** True while an open-level fade animation wants another frame. */
    var more = false
        private set

    /** Nearest/farthest clip-space W (px) computed by [plan] for unifying depth with `CityBuildingsRenderer`. */
    var depthNear = Double.POSITIVE_INFINITY
        private set

    var depthFar = 0.0
        private set

    private var planned: ActiveLevel? = null
    private var plannedFade = 1f

    fun init(): Boolean {
        contextLost()
        val attrs = listOf("aPos", "aNorm", "aUv", "aTone")
        solidProg = MapLayerPrograms.build(TAG, LevelGlShaders.VERTEX, LevelGlShaders.SOLID_FRAGMENT, attrs)
        rimBackProg = MapLayerPrograms.build(TAG, LevelGlShaders.VERTEX, LevelGlShaders.RIM_BACK_FRAGMENT, attrs)
        rimFrontProg = MapLayerPrograms.build(TAG, LevelGlShaders.VERTEX, LevelGlShaders.RIM_FRONT_FRAGMENT, attrs)
        groundProg =
            MapLayerPrograms.build(TAG, LevelGlShaders.GROUND_VERTEX, LevelGlShaders.GROUND_FRAGMENT, emptyList())
        if (solidProg == 0 || rimBackProg == 0 || rimFrontProg == 0 || groundProg == 0) {
            contextLost()
            return false
        }
        val view = listOf("uMatrix", "uScale", "uEye", "uStretch", "uAlpha", "uDark", "uAerial")
        uSolid = MapLayerPrograms.uniforms(solidProg, view + FIELD + listOf("uGlass", "uBack"))
        uRimBack = MapLayerPrograms.uniforms(rimBackProg, view)
        uRimFront = MapLayerPrograms.uniforms(rimFrontProg, view)
        uGround = MapLayerPrograms.uniforms(groundProg, view + FIELD + listOf("uZ", "uTone", "uBack"))
        GLES30.glGenVertexArrays(1, ids, 0)
        vao = ids[0]
        ready = true
        return true
    }

    fun contextLost() {
        solidProg = 0
        rimBackProg = 0
        rimFrontProg = 0
        groundProg = 0
        vao = 0
        body = Buffers()
        rim = Buffers()
        maskTex = 0
        uploadedMesh = null
        uploadedFloor = null
        ready = false
        planned = null
    }

    fun contextDestroyed() {
        releaseMeshGpu()
        if (solidProg != 0) GLES20.glDeleteProgram(solidProg)
        if (rimBackProg != 0) GLES20.glDeleteProgram(rimBackProg)
        if (rimFrontProg != 0) GLES20.glDeleteProgram(rimFrontProg)
        if (groundProg != 0) GLES20.glDeleteProgram(groundProg)
        if (vao != 0) {
            ids[0] = vao
            GLES30.glDeleteVertexArrays(1, ids, 0)
        }
        contextLost()
    }

    fun trim() {
        if (shared.active == null) releaseMeshGpu()
    }

    /** True if the active level needs to be drawn in 3D on this frame; populates [depthNear]/[depthFar]. */
    fun plan(view: CityView, now: Long): Boolean {
        more = false
        planned = null
        depthNear = Double.POSITIVE_INFINITY
        depthFar = 0.0
        if (!usable || !shared.enabled) return false
        val act = shared.active
        if (act == null || view.tilt <= FLAT_TILT || view.zoom < MIN_3D_ZOOM) {
            if (act == null && uploadedMesh != null) releaseMeshGpu()
            return false
        }
        if (act.scene.mesh == null) return false
        val frame = act.scene.frame
        val field = act.floor.field
        val visible =
            view.box(
                frame.longitude,
                frame.latitude,
                frame.x(field.x0),
                frame.y(field.y0),
                frame.x(field.x0 + field.widthM),
                frame.y(field.y0 + field.heightM),
                deepest(act),
                act.floor.z + TALLEST_M,
                range,
                mercator = true,
            )
        if (!visible) return false
        val fade =
            if (act.sinceMs == 0L || !shared.animate) {
                1f
            } else {
                val t = ((now - act.sinceMs).coerceAtLeast(0L) / FADE_MS.toFloat()).coerceIn(0f, 1f)
                // Smoothstep ease
                t * t * (3f - 2f * t)
            }
        if (fade < 1f) more = true
        planned = act
        plannedFade = fade
        depthNear = max(view.near, range[0] * 0.85)
        depthFar = max(range[1] * 1.05 + 1.0, depthNear * 1.5)
        return true
    }

    /** Draws the planned level into the bound `MapLayerTarget` using unified [nearPx]..[farPx] depth range. */
    fun draw(view: CityView, nearPx: Double, farPx: Double) {
        val act = planned ?: return
        if (!usable || vao == 0) return
        val mesh = act.scene.mesh ?: return
        val floor = act.floor
        try {
            ensureUploaded(mesh, floor)
        } catch (_: OutOfMemoryError) {
            gaveUp = true
            releaseMeshGpu()
            return
        }

        val frame = act.scene.frame
        val origin = CityOrigin(frame.longitude, frame.latitude)
        view.matrix(frame.longitude, frame.latitude, 1.0, nearPx, farPx, matrix, mercator = true)
        view.eyeIn(origin, eye)
        val stretch = origin.stretch.toFloat()
        val eyeMercX = (eye[0] * origin.stretch).toFloat()
        val eyeMercY = (eye[1] * origin.stretch).toFloat()
        val eyeZ = eye[2].toFloat()

        val dark = if (shared.theme == BaseMap.NIGHT) 1f else 0f
        val aerial = if (shared.theme == BaseMap.AERIAL) 1f else 0f
        val alpha = plannedFade
        // (local metres are a little shorter than the map's; over a station they are even)
        val scaleX = (frame.x(SPAN_M) / SPAN_M).toFloat()
        val scaleY = (frame.y(SPAN_M) / SPAN_M).toFloat()
        fun use(program: Int, u: IntArray) {
            GLES20.glUseProgram(program)
            GLES20.glUniformMatrix4fv(u[0], 1, false, matrix, 0)
            GLES20.glUniform2f(u[1], scaleX, scaleY)
            GLES20.glUniform3f(u[2], eyeMercX, eyeMercY, eyeZ)
            GLES20.glUniform1f(u[3], stretch)
            GLES20.glUniform1f(u[4], alpha)
            GLES20.glUniform1f(u[5], dark)
            GLES20.glUniform1f(u[6], aerial)
        }
        fun useField(u: IntArray) {
            val field = floor.field
            GLES20.glUniform1i(u[7], 0)
            GLES20.glUniform4f(
                u[8],
                field.x0.toFloat(),
                field.y0.toFloat(),
                field.widthM.toFloat(),
                field.heightM.toFloat(),
            )
        }

        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glDisable(GLES20.GL_POLYGON_OFFSET_FILL)
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthFunc(GLES20.GL_LESS)
        GLES20.glDepthMask(true)
        GLES20.glColorMask(true, true, true, true)
        if (alpha < 0.999f) {
            GLES20.glEnable(GLES20.GL_BLEND)
            GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
            GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        } else {
            GLES20.glDisable(GLES20.GL_BLEND)
        }

        GLES30.glBindVertexArray(vao)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, maskTex)

        // Pass 1a: the floors, those that lie under this one as well.
        val floors = act.scene.floors
        use(solidProg, uSolid)
        useField(uSolid)
        bindLevelBuffers(body)
        GLES20.glUniform1f(uSolid[9], 0f)
        for (n in floor.under) {
            GLES20.glUniform1f(uSolid[10], if (floor.id > 0) 0.25f else 0.45f)
            drawTriangles(floors[n].solid)
        }
        GLES20.glUniform1f(uSolid[10], 0f)
        drawTriangles(floor.solid)

        // Pass 1b: Opaque back/side pit rim walls (inward normal facing the eye), and the lip on them.
        val cut = floor.rim
        if (cut != null) {
            use(rimBackProg, uRimBack)
            bindLevelBuffers(rim)
            drawTriangles(0 until cut.indexCount)
        }

        // Pass 1c: The ground: what goes on beside its floor, cut open, and one under all one may look down to. (Over
        // the street it is the street's.)
        val own = if (floor.id <= 0) floor else floors.firstOrNull { it.id == 0.0 }
        use(groundProg, uGround)
        useField(uGround)
        GLES20.glUniform1f(uGround[9], deepest(act).toFloat())
        GLES20.glUniform1i(uGround[10], LevelGlShaders.SOIL)
        GLES20.glUniform1f(uGround[11], 0.45f)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        if (own != null) {
            GLES20.glUniform1f(uGround[9], own.top.toFloat())
            GLES20.glUniform1i(uGround[10], LevelGlShaders.EARTH)
            GLES20.glUniform1f(uGround[11], if (own === floor) 0f else 0.25f)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        }

        // Pass 2: Translucent interior glass (railings, lift shafts).
        if (!floor.glass.isEmpty()) {
            GLES20.glDepthMask(false)
            GLES20.glEnable(GLES20.GL_BLEND)
            GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
            GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
            use(solidProg, uSolid)
            useField(uSolid)
            bindLevelBuffers(body)
            GLES20.glUniform1f(uSolid[9], 1f)
            GLES20.glUniform1f(uSolid[10], 0f)
            drawTriangles(floor.glass)
        }

        // Pass 3: See-through front pit wall (scales target's premultiplied RGB+A by (1 - frontCover) so MapLibre's
        // real ground blends cleanly over the underground pit floor behind the front cut edge).
        if (cut != null) {
            GLES20.glDepthMask(false)
            GLES20.glEnable(GLES20.GL_BLEND)
            GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
            GLES20.glBlendFunc(GLES20.GL_ZERO, GLES20.GL_ONE_MINUS_SRC_ALPHA)
            // Stencil-once prevents concave pit corners from punching through twice.
            GLES20.glEnable(GLES20.GL_STENCIL_TEST)
            GLES20.glStencilMask(0x7f)
            GLES20.glClearStencil(0)
            GLES20.glClear(GLES20.GL_STENCIL_BUFFER_BIT)
            GLES20.glStencilFunc(GLES20.GL_NOTEQUAL, 1, 0x7f)
            GLES20.glStencilOp(GLES20.GL_KEEP, GLES20.GL_KEEP, GLES20.GL_REPLACE)

            use(rimFrontProg, uRimFront)
            bindLevelBuffers(rim)
            drawTriangles(0 until cut.indexCount)

            GLES20.glDisable(GLES20.GL_STENCIL_TEST)
            GLES20.glStencilMask(0xff)
            GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        }

        // Restore clean state for subsequent passes inside MapLayerTarget (e.g. StationScene).
        GLES20.glDepthMask(true)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, 0)
        GLES30.glBindVertexArray(0)
    }

    /** The ground under all one may look down to. */
    private fun deepest(act: ActiveLevel): Double {
        val floors = act.scene.floors
        val floor = act.floor
        if (floor.id > 0) return (floors.firstOrNull { it.id == 0.0 } ?: floor).soil - 1.5
        return minOf(floor.soil - 1.5, floor.under.minOfOrNull { floors[it].soil - 0.05 } ?: 0.0)
    }

    private fun drawTriangles(of: IntRange) {
        if (of.isEmpty()) return
        GLES20.glDrawElements(GLES20.GL_TRIANGLES, of.last - of.first + 1, GLES20.GL_UNSIGNED_INT, 4 * of.first)
    }

    private fun bindLevelBuffers(of: Buffers) {
        val stride = LevelMesh.STRIDE
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, of.vertices)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, of.indices)
        GLES20.glEnableVertexAttribArray(0)
        GLES20.glVertexAttribPointer(0, 3, GLES20.GL_SHORT, false, stride, 0)
        GLES20.glEnableVertexAttribArray(1)
        GLES20.glVertexAttribPointer(1, 3, GLES20.GL_BYTE, true, stride, 8)
        GLES20.glEnableVertexAttribArray(2)
        GLES20.glVertexAttribPointer(2, 2, GLES20.GL_SHORT, false, stride, 12)
        GLES20.glEnableVertexAttribArray(3)
        GLES20.glVertexAttribPointer(3, 1, GLES20.GL_UNSIGNED_BYTE, false, stride, 6)
    }

    /** All floors of a station lie on the chip once; the cut and the pictures are those of one of them. */
    private fun ensureUploaded(mesh: LevelMesh, floor: LevelFloor) {
        if (uploadedMesh !== mesh) {
            releaseMeshGpu()
            body = upload(mesh)
            uploadedMesh = mesh
        }
        if (uploadedFloor !== floor) {
            releaseFloorGpu()
            floor.rim?.let { rim = upload(it) }
            maskTex = uploadMasks(floor)
            uploadedFloor = floor
        }
    }

    private fun upload(mesh: LevelMesh): Buffers {
        // (the array's own buffer of indices stays as it is)
        GLES30.glBindVertexArray(0)
        fun buffer(kind: Int, data: ByteBuffer): Int {
            GLES20.glGenBuffers(1, ids, 0)
            GLES20.glBindBuffer(kind, ids[0])
            GLES20.glBufferData(kind, data.capacity(), data, GLES20.GL_STATIC_DRAW)
            GLES20.glBindBuffer(kind, 0)
            return ids[0]
        }
        return Buffers(
            buffer(GLES20.GL_ARRAY_BUFFER, mesh.vertices),
            buffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, mesh.indices),
        )
    }

    private fun uploadMasks(floor: LevelFloor): Int {
        val field = floor.field
        val buf = ByteBuffer.allocateDirect(floor.masks.size).put(floor.masks)
        buf.position(0)
        GLES20.glGenTextures(1, ids, 0)
        val tex = ids[0]
        if (tex == 0) return 0
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex)
        GLES20.glTexImage2D(
            GLES20.GL_TEXTURE_2D,
            0,
            GLES20.GL_RGBA,
            field.nx,
            field.ny,
            0,
            GLES20.GL_RGBA,
            GLES20.GL_UNSIGNED_BYTE,
            buf,
        )
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        return tex
    }

    private fun release(of: Buffers) {
        if (of.vertices == 0) return
        ids[0] = of.vertices
        ids[1] = of.indices
        GLES20.glDeleteBuffers(2, ids, 0)
    }

    private fun releaseFloorGpu() {
        release(rim)
        rim = Buffers()
        if (maskTex != 0) {
            ids[0] = maskTex
            GLES20.glDeleteTextures(1, ids, 0)
            maskTex = 0
        }
        uploadedFloor = null
    }

    private fun releaseMeshGpu() {
        releaseFloorGpu()
        release(body)
        body = Buffers()
        uploadedMesh = null
    }

    companion object {
        /** Below this tilt (degrees), the flat 2D GeoJSON floor plan draws instead of the 3D pit. */
        const val FLAT_TILT = 5.0
        const val MIN_3D_ZOOM = 15.0
        const val FADE_MS = 450L
        /** What stands on a floor is no higher, metres. */
        private const val TALLEST_M = 6.0
        private const val SPAN_M = 100.0
        private val FIELD = listOf("uMasks", "uField")
    }
}

/** GLSL ES 3.00 shaders for [LevelGlScene]. The tones are numbered as the shared rules number them. */
internal object LevelGlShaders {
    const val SOIL = 18
    const val EARTH = 19

    private const val VIEW =
        """#version 300 es
precision highp float;
uniform mat4 uMatrix;
uniform vec2 uScale;
"""

    /** `vPos`: Mercator metres round the station and true metres up; `vAt`: its local metres. */
    const val VERTEX =
        """$VIEW
in vec3 aPos;
in vec3 aNorm;
in vec2 aUv;
in float aTone;
out vec3 vPos;
out vec3 vNorm;
out vec2 vUv;
out vec2 vAt;
flat out int vTone;
void main() {
    vec3 at = aPos / 32.0;
    vAt = at.xy;
    vPos = vec3(at.xy * uScale, at.z);
    vNorm = aNorm;
    vUv = aUv;
    vTone = int(aTone + 0.5);
    gl_Position = uMatrix * vec4(vPos, 1.0);
}
"""

    /** A plane as large as the field. */
    const val GROUND_VERTEX =
        """$VIEW
uniform vec4 uField;
uniform float uZ;
out vec2 vAt;
void main() {
    vAt = uField.xy + uField.zw * vec2(gl_VertexID & 1, gl_VertexID >> 1);
    gl_Position = uMatrix * vec4(vAt * uScale, uZ, 1.0);
}
"""

    private const val LOOK =
        """#version 300 es
precision highp float;
precision highp int;
uniform vec3 uEye;
uniform float uStretch;
uniform float uDark;
uniform float uAerial;
uniform float uAlpha;
out vec4 fragColor;
const vec3 LIGHT = vec3(-0.4472, 0.5367, 0.7155);
const int FLOOR = 0; const int PLATFORM = 1; const int WALL = 3; const int ROOM = 5; const int TRACK = 12;
const int PILLAR = 16; const int RIM = 17; const int SOIL = $SOIL; const int EARTH = $EARTH; const int LIP = 20;

vec3 palette(int tone) {
    if (tone == FLOOR) return mix(vec3(0.922, 0.898, 0.855), vec3(0.220, 0.243, 0.282), uDark);
    if (tone == PLATFORM) return mix(vec3(0.812, 0.847, 0.890), vec3(0.255, 0.306, 0.373), uDark);
    if (tone == 2) return mix(vec3(0.765, 0.765, 0.775), vec3(0.200, 0.215, 0.245), uDark); // a floor's side
    if (tone == WALL) return mix(vec3(0.855, 0.835, 0.800), vec3(0.325, 0.353, 0.408), uDark);
    if (tone == 4) return mix(vec3(0.700, 0.690, 0.670), vec3(0.470, 0.495, 0.540), uDark); // a wall cut open
    if (tone == ROOM) return mix(vec3(0.800, 0.824, 0.882), vec3(0.290, 0.325, 0.396), uDark);
    if (tone == 6) return mix(vec3(0.860, 0.878, 0.918), vec3(0.330, 0.365, 0.435), uDark); // a room's top
    if (tone == 7) return mix(vec3(0.910, 0.882, 0.835), vec3(0.380, 0.392, 0.420), uDark); // step
    if (tone == 8) return mix(vec3(0.730, 0.705, 0.660), vec3(0.260, 0.272, 0.300), uDark); // riser
    if (tone == 9) return mix(vec3(0.678, 0.714, 0.765), vec3(0.200, 0.225, 0.265), uDark); // escalator
    if (tone == 10) return mix(vec3(0.059, 0.616, 0.541), vec3(0.149, 0.765, 0.678), uDark); // its arrows
    if (tone == 11) return mix(vec3(0.560, 0.575, 0.590), vec3(0.550, 0.570, 0.590), uDark); // handrail
    if (tone == TRACK) return mix(vec3(0.365, 0.384, 0.420), vec3(0.118, 0.133, 0.165), uDark);
    if (tone == 13) return mix(vec3(0.985, 0.985, 0.985), vec3(0.880, 0.895, 0.920), uDark); // safety line
    if (tone == 14) return mix(vec3(0.605, 0.620, 0.635), vec3(0.540, 0.555, 0.575), uDark); // post
    if (tone == 15) return mix(vec3(0.455, 0.667, 0.851), vec3(0.560, 0.745, 0.910), uDark); // glass
    if (tone == PILLAR) return mix(vec3(0.765, 0.765, 0.775), vec3(0.380, 0.404, 0.455), uDark);
    if (tone == SOIL) return mix(vec3(0.590, 0.565, 0.525), vec3(0.086, 0.098, 0.125), uDark);
    if (tone == EARTH) return mix(vec3(0.690, 0.665, 0.625), vec3(0.125, 0.141, 0.176), uDark);
    return mix(vec3(0.660, 0.640, 0.605), vec3(0.280, 0.310, 0.370), uDark); // the cut's edge
}
"""

    /** `r`: what one looks into, `g`: where its ground has none, `b`: how far the next wall is; 128 at the edge. */
    private const val MASKS =
        """
uniform sampler2D uMasks;
uniform vec4 uField;
uniform float uBack;
const float EDGE = 128.0 / 255.0;
const float METRES = 6.0 * 255.0 / 127.0;
vec3 masksAt(vec2 at) { return texture(uMasks, (at - uField.xy) / uField.zw).rgb; }
/** Another floor steps back behind the one that is open. */
vec3 behind(vec3 c) { return mix(c, palette(SOIL) * 0.86, uBack); }
"""

    const val SOLID_FRAGMENT =
        """$LOOK$MASKS
uniform float uGlass;
in vec3 vPos;
in vec3 vNorm;
in vec2 vUv;
in vec2 vAt;
flat in int vTone;

float stripe(float x, float a, float b, float d) {
    return clamp((min(x + d / 2.0, b) - max(x - d / 2.0, a)) / d, 0.0, 1.0);
}

/** Sleepers every 0.6 m and two rails. `at`: metres along, and across in halves of the gauge. */
vec3 trackOf(vec2 at, vec2 d, vec3 bed) {
    float across = abs(at.y);
    float x = fract(at.x / 0.6) * 0.6;
    float dx = max(d.x, 0.004);
    float dy = max(d.y, 0.004);
    float s = dx > 0.6 ? 0.43 : stripe(x, 0.17, 0.43, dx) + stripe(x + 0.6, 0.17, 0.43, dx) + stripe(x - 0.6, 0.17, 0.43, dx);
    s *= stripe(across, -1.0, 1.68, dy) * (1.0 - smoothstep(0.12, 0.5, dx));
    vec3 c = mix(bed, mix(vec3(0.47, 0.45, 0.42), vec3(0.18, 0.19, 0.22), uDark), s);
    vec3 steel = mix(vec3(0.72, 0.75, 0.79), vec3(0.48, 0.53, 0.60), uDark);
    return mix(c, steel, stripe(across, 0.952, 1.048, dy) * mix(1.0, 0.5, smoothstep(0.15, 1.2, dy)));
}

void main() {
    vec3 n = normalize(vNorm);
    vec3 toEye = vec3((uEye.xy - vPos.xy) / uStretch, uEye.z - vPos.z);
    if (dot(n, toEye) < 0.0) n = -n;
    float lit = max(dot(n, LIGHT), 0.0);
    vec3 c = palette(vTone);
    vec2 at = vUv / vec2(32.0, 512.0);
    vec2 wide = fwidth(at);
    if (vTone == TRACK) c = trackOf(at, wide, c);
    c *= n.z > 0.5 ? (0.86 + 0.18 * lit) : (0.72 + 0.36 * lit);
    // Darker where a wall meets its floor, and the floor along what stands on it.
    if (vTone == WALL || vTone == ROOM || vTone == PILLAR) c *= 1.0 - 0.14 * exp(-max(0.0, vUv.y / 32.0) / 0.7);
    if (uBack == 0.0 && (vTone == FLOOR || vTone == PLATFORM)) {
        c *= 1.0 - 0.14 * exp(-max(0.0, masksAt(vAt).b - EDGE) * METRES / 0.8);
    }
    c = behind(c);
    float a = uGlass > 0.5 ? (0.42 * uAlpha) : uAlpha;
    fragColor = vec4(c * a, a);
}
"""

    /** The ground, where one looks into it: open where the floor and its stairs are. */
    const val GROUND_FRAGMENT =
        """$LOOK$MASKS
uniform int uTone;
in vec2 vAt;
void main() {
    vec3 masks = masksAt(vAt);
    if (masks.r <= EDGE || (uTone == EARTH && masks.g > EDGE)) discard;
    vec3 c = palette(uTone) * (0.86 + 0.18 * LIGHT.z);
    if (uTone == EARTH) c *= 1.0 - 0.10 * exp(-(masks.r - EDGE) * METRES / 1.6);
    if (uAerial > 0.5) c *= 0.88;
    c = behind(c);
    fragColor = vec4(c * uAlpha, uAlpha);
}
"""

    /** Opaque back & side pit rim walls (faces whose inward normal points toward the eye), and the lip all round. */
    const val RIM_BACK_FRAGMENT =
        """$LOOK
in vec3 vPos;
in vec3 vNorm;
in vec2 vUv;
flat in int vTone;
void main() {
    vec2 toEye = (uEye.xy - vPos.xy) / uStretch;
    if (vTone == RIM && dot(vNorm.xy, toEye) <= 0.0) discard;
    vec3 c = palette(LIP);
    if (vTone == RIM) {
        vec3 topCol = mix(vec3(0.785, 0.765, 0.730), vec3(0.225, 0.250, 0.305), uDark);
        vec3 botCol = mix(vec3(0.560, 0.540, 0.510), vec3(0.115, 0.130, 0.165), uDark);
        float up = clamp(vUv.y / max(vUv.x, 1.0), 0.0, 1.0);
        c = mix(botCol, topCol, smoothstep(0.0, 1.0, up)) * (0.74 + 0.34 * max(dot(normalize(vNorm), LIGHT), 0.0));
    } else {
        // (how far its rounded edge is turned up)
        c *= 1.0 - 0.14 * (1.0 - clamp(sin(vUv.x / 1000.0), 0.0, 1.0));
    }
    if (uAerial > 0.5) c *= 0.90;
    fragColor = vec4(c * uAlpha, uAlpha);
}
"""

    /**
     * See-through front pit wall (faces between the eye and the pit floor, inward normal facing away from eye). Blended
     * with `glBlendFunc(GL_ZERO, GL_ONE_MINUS_SRC_ALPHA)` so `frontCover` lets MapLibre's street ground show through at
     * 64–78% across the front wall and 100% at its lower foot where it meets uncut ground.
     */
    const val RIM_FRONT_FRAGMENT =
        """$LOOK
in vec3 vPos;
in vec3 vNorm;
in vec2 vUv;
flat in int vTone;
void main() {
    vec2 toEye = (uEye.xy - vPos.xy) / uStretch;
    if (vTone != RIM || dot(vNorm.xy, toEye) > 0.0) discard;
    float up = clamp(vUv.y / max(vUv.x, 1.0), 0.0, 1.0);
    float bodyCover = mix(0.64, 0.78, up);
    // Ramp smoothly to 1.0 at the bottom foot (up -> 0) so the front wall merges seamlessly with uncut street ground.
    float footBlend = smoothstep(0.0, 0.16, up);
    float frontCover = mix(1.0, bodyCover, footBlend) * uAlpha;
    fragColor = vec4(0.0, 0.0, 0.0, frontCover);
}
"""
}
