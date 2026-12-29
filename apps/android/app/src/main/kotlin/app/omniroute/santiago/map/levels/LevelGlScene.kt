package app.omniroute.santiago.map.levels

import android.opengl.GLES20
import android.opengl.GLES30
import app.omniroute.santiago.map.BaseMap
import app.omniroute.santiago.map.CityOrigin
import app.omniroute.santiago.map.CityView
import app.omniroute.santiago.rendering.MapLayerPrograms
import java.nio.ByteBuffer
import java.nio.ByteOrder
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
 * - **Pass 1 (Opaque interior + back pit walls)**: draws floors, platforms, white safety stripes, procedural tracks
 *   (ballast, sleepers, twin steel rails), walls, rooms, pillars, stairs/escalators/ramps, soil/earth bed, dimmed lower
 *   floor, street lip collar, and **back-facing pit rim walls** (`dot(inwardNormal.xy, toEye.xy) > 0`) with full
 *   hardware depth testing (`GL_LESS`), completely replacing MapLibre's flat map inside the pit.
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
    private var uSolid = IntArray(0)
    private var uRimBack = IntArray(0)
    private var uRimFront = IntArray(0)
    private var vao = 0
    private var ready = false

    /** Memory did not suffice for a level: the flat plan stays, also in a context made anew. */
    private var gaveUp = false

    val usable: Boolean
        get() = ready && !gaveUp

    private var uploadedMesh: LevelFloorMesh? = null
    private var solidVbo = 0
    private var glassVbo = 0
    private var rimVbo = 0
    private var besideTex = 0
    private var besideField: LevelField? = null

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
        val attrs = listOf("aPos", "aNorm", "aUv", "aKind", "aShade")
        solidProg = MapLayerPrograms.build(TAG, LevelGlShaders.VERTEX, LevelGlShaders.SOLID_FRAGMENT, attrs)
        rimBackProg = MapLayerPrograms.build(TAG, LevelGlShaders.VERTEX, LevelGlShaders.RIM_BACK_FRAGMENT, attrs)
        rimFrontProg = MapLayerPrograms.build(TAG, LevelGlShaders.VERTEX, LevelGlShaders.RIM_FRONT_FRAGMENT, attrs)
        if (solidProg == 0 || rimBackProg == 0 || rimFrontProg == 0) {
            contextLost()
            return false
        }
        uSolid =
            MapLayerPrograms.uniforms(
                solidProg,
                listOf(
                    "uMatrix",
                    "uEye",
                    "uStretch",
                    "uDark",
                    "uAerial",
                    "uAlpha",
                    "uGlass",
                    "uBeside",
                    "uFieldOrigin",
                    "uFieldSize",
                ),
            )
        uRimBack =
            MapLayerPrograms.uniforms(
                rimBackProg,
                listOf("uMatrix", "uEye", "uStretch", "uDark", "uAerial", "uAlpha"),
            )
        uRimFront =
            MapLayerPrograms.uniforms(
                rimFrontProg,
                listOf("uMatrix", "uEye", "uStretch", "uAlpha"),
            )
        GLES30.glGenVertexArrays(1, ids, 0)
        vao = ids[0]
        ready = true
        return true
    }

    fun contextLost() {
        solidProg = 0
        rimBackProg = 0
        rimFrontProg = 0
        vao = 0
        solidVbo = 0
        glassVbo = 0
        rimVbo = 0
        besideTex = 0
        uploadedMesh = null
        besideField = null
        ready = false
        planned = null
    }

    fun contextDestroyed() {
        releaseMeshGpu()
        if (solidProg != 0) GLES20.glDeleteProgram(solidProg)
        if (rimBackProg != 0) GLES20.glDeleteProgram(rimBackProg)
        if (rimFrontProg != 0) GLES20.glDeleteProgram(rimFrontProg)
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
        val box = act.floor.mesh?.box ?: return false
        val frame = act.scene.frame
        val visible =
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
        val mesh = act.floor.mesh ?: return
        val field = act.floor.field
        try {
            ensureUploaded(mesh, field)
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
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, besideTex)

        // Pass 1a: Opaque level geometry (floors, platforms, tracks, walls, rooms, stairs, soil, earth, lip).
        if (solidVbo != 0 && mesh.solidVertices > 0) {
            GLES20.glUseProgram(solidProg)
            bindLevelBuffer(solidVbo)
            GLES20.glUniformMatrix4fv(uSolid[0], 1, false, matrix, 0)
            GLES20.glUniform3f(uSolid[1], eyeMercX, eyeMercY, eyeZ)
            GLES20.glUniform1f(uSolid[2], stretch)
            GLES20.glUniform1f(uSolid[3], dark)
            GLES20.glUniform1f(uSolid[4], aerial)
            GLES20.glUniform1f(uSolid[5], alpha)
            GLES20.glUniform1f(uSolid[6], 0f)
            GLES20.glUniform1i(uSolid[7], 0)
            GLES20.glUniform2f(uSolid[8], field.x0.toFloat(), field.y0.toFloat())
            GLES20.glUniform2f(
                uSolid[9],
                field.widthM.toFloat().coerceAtLeast(1f),
                field.heightM.toFloat().coerceAtLeast(1f),
            )
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, mesh.solidVertices)
        }

        // Pass 1b: Opaque back/side pit rim walls (inward normal facing the eye).
        if (mesh.underground && rimVbo != 0 && mesh.rimVertices > 0) {
            GLES20.glUseProgram(rimBackProg)
            bindLevelBuffer(rimVbo)
            GLES20.glUniformMatrix4fv(uRimBack[0], 1, false, matrix, 0)
            GLES20.glUniform3f(uRimBack[1], eyeMercX, eyeMercY, eyeZ)
            GLES20.glUniform1f(uRimBack[2], stretch)
            GLES20.glUniform1f(uRimBack[3], dark)
            GLES20.glUniform1f(uRimBack[4], aerial)
            GLES20.glUniform1f(uRimBack[5], alpha)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, mesh.rimVertices)
        }

        // Pass 2: Translucent interior glass (railings, lift shafts).
        if (glassVbo != 0 && mesh.glassVertices > 0) {
            GLES20.glDepthMask(false)
            GLES20.glEnable(GLES20.GL_BLEND)
            GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
            GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
            GLES20.glUseProgram(solidProg)
            bindLevelBuffer(glassVbo)
            GLES20.glUniformMatrix4fv(uSolid[0], 1, false, matrix, 0)
            GLES20.glUniform3f(uSolid[1], eyeMercX, eyeMercY, eyeZ)
            GLES20.glUniform1f(uSolid[2], stretch)
            GLES20.glUniform1f(uSolid[3], dark)
            GLES20.glUniform1f(uSolid[4], aerial)
            GLES20.glUniform1f(uSolid[5], alpha)
            GLES20.glUniform1f(uSolid[6], 1f)
            GLES20.glUniform1i(uSolid[7], 0)
            GLES20.glUniform2f(uSolid[8], field.x0.toFloat(), field.y0.toFloat())
            GLES20.glUniform2f(
                uSolid[9],
                field.widthM.toFloat().coerceAtLeast(1f),
                field.heightM.toFloat().coerceAtLeast(1f),
            )
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, mesh.glassVertices)
        }

        // Pass 3: See-through front pit wall (scales target's premultiplied RGB+A by (1 - frontCover) so MapLibre's
        // real ground blends cleanly over the underground pit floor behind the front cut edge).
        if (mesh.underground && rimVbo != 0 && mesh.rimVertices > 0) {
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

            GLES20.glUseProgram(rimFrontProg)
            bindLevelBuffer(rimVbo)
            GLES20.glUniformMatrix4fv(uRimFront[0], 1, false, matrix, 0)
            GLES20.glUniform3f(uRimFront[1], eyeMercX, eyeMercY, eyeZ)
            GLES20.glUniform1f(uRimFront[2], stretch)
            GLES20.glUniform1f(uRimFront[3], alpha)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, mesh.rimVertices)

            GLES20.glDisable(GLES20.GL_STENCIL_TEST)
            GLES20.glStencilMask(0xff)
            GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        }

        // Restore clean state for subsequent passes inside MapLayerTarget (e.g. StationScene).
        GLES20.glDepthMask(true)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES30.glBindVertexArray(0)
    }

    private fun bindLevelBuffer(vbo: Int) {
        val strideBytes = LevelFloorMesh.STRIDE * 4
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, vbo)
        GLES20.glEnableVertexAttribArray(0)
        GLES20.glVertexAttribPointer(0, 3, GLES20.GL_FLOAT, false, strideBytes, 0)
        GLES20.glEnableVertexAttribArray(1)
        GLES20.glVertexAttribPointer(1, 3, GLES20.GL_FLOAT, false, strideBytes, 12)
        GLES20.glEnableVertexAttribArray(2)
        GLES20.glVertexAttribPointer(2, 2, GLES20.GL_FLOAT, false, strideBytes, 24)
        GLES20.glEnableVertexAttribArray(3)
        GLES20.glVertexAttribPointer(3, 1, GLES20.GL_FLOAT, false, strideBytes, 32)
        GLES20.glEnableVertexAttribArray(4)
        GLES20.glVertexAttribPointer(4, 1, GLES20.GL_FLOAT, false, strideBytes, 36)
    }

    private fun ensureUploaded(mesh: LevelFloorMesh, field: LevelField) {
        if (uploadedMesh === mesh && besideField === field) return
        releaseMeshGpu()
        solidVbo = uploadFloatArray(mesh.solid)
        glassVbo = uploadFloatArray(mesh.glass)
        rimVbo = uploadFloatArray(mesh.rim)
        besideTex = uploadBesideTexture(field)
        uploadedMesh = mesh
        besideField = field
    }

    private fun uploadFloatArray(data: FloatArray): Int {
        if (data.isEmpty()) return 0
        val buf =
            ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
                put(data)
                position(0)
            }
        GLES20.glGenBuffers(1, ids, 0)
        val vbo = ids[0]
        if (vbo == 0) return 0
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, vbo)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, data.size * 4, buf, GLES20.GL_STATIC_DRAW)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        return vbo
    }

    private fun uploadBesideTexture(field: LevelField): Int {
        val buf =
            ByteBuffer.allocateDirect(field.beside.size).apply {
                put(field.beside)
                position(0)
            }
        GLES20.glGenTextures(1, ids, 0)
        val tex = ids[0]
        if (tex == 0) return 0
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex)
        // (MapLibre keeps its own value on this thread and does not set it again)
        GLES20.glGetIntegerv(GLES20.GL_UNPACK_ALIGNMENT, ids, 0)
        val alignment = ids[0]
        GLES20.glPixelStorei(GLES20.GL_UNPACK_ALIGNMENT, 1)
        GLES20.glTexImage2D(
            GLES20.GL_TEXTURE_2D,
            0,
            GLES30.GL_R8,
            field.nx,
            field.ny,
            0,
            GLES30.GL_RED,
            GLES20.GL_UNSIGNED_BYTE,
            buf,
        )
        GLES20.glPixelStorei(GLES20.GL_UNPACK_ALIGNMENT, alignment)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        return tex
    }

    private fun releaseMeshGpu() {
        var n = 0
        if (solidVbo != 0) ids[n++] = solidVbo
        if (glassVbo != 0) ids[n++] = glassVbo
        if (rimVbo != 0) ids[n++] = rimVbo
        if (n > 0) GLES20.glDeleteBuffers(n, ids, 0)
        solidVbo = 0
        glassVbo = 0
        rimVbo = 0
        if (besideTex != 0) {
            ids[0] = besideTex
            GLES20.glDeleteTextures(1, ids, 0)
            besideTex = 0
        }
        uploadedMesh = null
        besideField = null
    }

    companion object {
        /** Below this tilt (degrees), the flat 2D GeoJSON floor plan draws instead of the 3D pit. */
        const val FLAT_TILT = 5.0
        const val MIN_3D_ZOOM = 15.0
        const val FADE_MS = 450L
    }
}

/** GLSL ES 3.00 shaders for [LevelGlScene], matching iOS `LevelShader.swift` & `LevelTone.swift`. */
internal object LevelGlShaders {
    const val VERTEX =
        """#version 300 es
uniform mat4 uMatrix;
in vec3 aPos;
in vec3 aNorm;
in vec2 aUv;
in float aKind;
in float aShade;
out vec3 vPos;
out vec3 vNorm;
out vec2 vUv;
out float vKind;
out float vShade;
void main() {
    vPos = aPos;
    vNorm = aNorm;
    vUv = aUv;
    vKind = aKind;
    vShade = aShade;
    gl_Position = uMatrix * vec4(aPos, 1.0);
}
"""

    const val SOLID_FRAGMENT =
        """#version 300 es
precision highp float;
uniform vec3 uEye;
uniform float uStretch;
uniform float uDark;
uniform float uAerial;
uniform float uAlpha;
uniform float uGlass;
uniform sampler2D uBeside;
uniform vec2 uFieldOrigin;
uniform vec2 uFieldSize;
in vec3 vPos;
in vec3 vNorm;
in vec2 vUv;
in float vKind;
in float vShade;
out vec4 fragColor;
const vec3 LIGHT = vec3(-0.4472, 0.5367, 0.7155);

vec3 palette(int k, float dark) {
    if (k == 0) return mix(vec3(0.922, 0.898, 0.855), vec3(0.220, 0.243, 0.282), dark); // floor
    if (k == 1) return mix(vec3(0.812, 0.847, 0.890), vec3(0.255, 0.306, 0.373), dark); // platform
    if (k == 2) return mix(vec3(0.855, 0.835, 0.800), vec3(0.325, 0.353, 0.408), dark); // wall
    if (k == 3) return mix(vec3(0.800, 0.824, 0.882), vec3(0.290, 0.325, 0.396), dark); // room
    if (k == 4) return mix(vec3(0.765, 0.765, 0.775), vec3(0.380, 0.404, 0.455), dark); // pillar
    if (k == 5) return mix(vec3(0.886, 0.855, 0.804), vec3(0.357, 0.369, 0.396), dark); // stairs
    if (k == 6) return mix(vec3(0.678, 0.714, 0.765), vec3(0.310, 0.360, 0.430), dark); // escalator
    if (k == 7) return mix(vec3(0.855, 0.835, 0.796), vec3(0.314, 0.337, 0.376), dark); // ramp
    if (k == 8) return mix(vec3(0.455, 0.667, 0.851), vec3(0.560, 0.745, 0.910), dark); // lift / glass
    if (k == 9) return mix(vec3(0.365, 0.384, 0.420), vec3(0.118, 0.133, 0.165), dark); // track ballast
    if (k == 10) return mix(vec3(0.985, 0.985, 0.985), vec3(0.880, 0.895, 0.920), dark); // safety stripe
    if (k == 11) return mix(vec3(0.590, 0.565, 0.525), vec3(0.086, 0.098, 0.125), dark); // pit soil
    if (k == 12) return mix(vec3(0.690, 0.665, 0.625), vec3(0.125, 0.141, 0.176), dark); // earth between halls
    if (k == 13) return mix(vec3(0.660, 0.640, 0.605), vec3(0.280, 0.310, 0.370), dark); // pit rim lip
    if (k == 14) return mix(vec3(0.750, 0.735, 0.710), vec3(0.145, 0.165, 0.205), dark); // lower floor under well
    return mix(vec3(0.060, 0.615, 0.540), vec3(0.160, 0.750, 0.660), dark); // escalator arrow
}

void main() {
    int k = int(vKind + 0.5);
    vec3 n = normalize(vNorm);
    vec3 toEye = vec3((uEye.xy - vPos.xy) / uStretch, uEye.z - vPos.z);
    if (dot(n, toEye) < 0.0) n = -n;
    float lit = max(dot(n, LIGHT), 0.0);
    float lightFactor = n.z > 0.5 ? (0.86 + 0.18 * lit) : (0.72 + 0.36 * lit);

    vec3 c = palette(k, uDark);

    // Procedural tracks: sleepers every 0.62 m + twin steel rails at v=0.24 & v=0.76.
    if (k == 9) {
        float sleeper = smoothstep(0.32, 0.42, abs(fract(vUv.x * 1.6) - 0.5));
        vec3 sleeperCol = mix(vec3(0.47, 0.45, 0.42), vec3(0.18, 0.19, 0.22), uDark);
        c = mix(sleeperCol, c, sleeper);
        float railDist = min(abs(vUv.y - 0.24), abs(vUv.y - 0.76));
        float rail = 1.0 - smoothstep(0.025, 0.055, railDist);
        vec3 steel = mix(vec3(0.72, 0.75, 0.79), vec3(0.48, 0.53, 0.60), uDark);
        c = mix(c, steel, rail);
    }

    // Procedural stair & escalator treads.
    if (k == 5 || k == 6) {
        float tread = smoothstep(0.08, 0.25, fract(vUv.x * 3.1));
        c *= mix(0.80, 1.03, tread);
    }

    // Escalator directional colour cue (vShade > 0.7 = up teal, else down amber).
    if (k == 15) {
        vec3 upCol = mix(vec3(0.059, 0.616, 0.541), vec3(0.149, 0.765, 0.678), uDark);
        vec3 dnCol = mix(vec3(0.878, 0.482, 0.000), vec3(0.950, 0.600, 0.160), uDark);
        c = vShade > 0.7 ? upCol : dnCol;
        float chevron = smoothstep(0.35, 0.55, fract(vUv.x * 1.2));
        c *= mix(0.85, 1.05, chevron);
    }

    // Ambient occlusion near walls, rooms, and floor edges via the packed beside distance field.
    if (k == 0 || k == 1) {
        vec2 fuv = (vUv - uFieldOrigin) / uFieldSize;
        if (fuv.x >= 0.0 && fuv.x <= 1.0 && fuv.y >= 0.0 && fuv.y <= 1.0) {
            float d = texture(uBeside, fuv).r;
            c *= mix(0.86, 1.0, smoothstep(0.0, 0.45, d));
        }
    }

    c *= lightFactor * mix(0.75, 1.0, clamp(vShade, 0.0, 1.0));
    if (uAerial > 0.5 && (k == 11 || k == 12)) {
        c *= 0.88;
    }

    float a = uGlass > 0.5 ? (0.42 * uAlpha) : uAlpha;
    fragColor = vec4(c * a, a);
}
"""

    /** Opaque back & side pit rim walls (faces whose inward normal points toward the eye). */
    const val RIM_BACK_FRAGMENT =
        """#version 300 es
precision highp float;
uniform vec3 uEye;
uniform float uStretch;
uniform float uDark;
uniform float uAerial;
uniform float uAlpha;
in vec3 vPos;
in vec3 vNorm;
in vec2 vUv;
out vec4 fragColor;
const vec3 LIGHT = vec3(-0.4472, 0.5367, 0.7155);
void main() {
    vec2 toEye = (uEye.xy - vPos.xy) / uStretch;
    if (dot(vNorm.xy, toEye) <= 0.0) discard;
    vec3 n = normalize(vNorm);
    float lit = max(dot(n, LIGHT), 0.0);
    vec3 topCol = mix(vec3(0.785, 0.765, 0.730), vec3(0.225, 0.250, 0.305), uDark);
    vec3 botCol = mix(vec3(0.560, 0.540, 0.510), vec3(0.115, 0.130, 0.165), uDark);
    float up = clamp(vUv.y, 0.0, 1.0);
    vec3 c = mix(botCol, topCol, smoothstep(0.0, 1.0, up));
    c *= 0.74 + 0.34 * lit;
    if (uAerial > 0.5) c *= 0.90;
    fragColor = vec4(c * uAlpha, uAlpha);
}
"""

    /**
     * See-through front pit wall (faces between the eye and the pit floor, inward normal facing away from eye). Blended
     * with `glBlendFunc(GL_ZERO, GL_ONE_MINUS_SRC_ALPHA)` so `frontCover` lets MapLibre's street ground show through at
     * 64–78% across the front wall and 100% at its lower foot (vUv.y -> 0) where it meets uncut ground.
     */
    const val RIM_FRONT_FRAGMENT =
        """#version 300 es
precision highp float;
uniform vec3 uEye;
uniform float uStretch;
uniform float uAlpha;
in vec3 vPos;
in vec3 vNorm;
in vec2 vUv;
out vec4 fragColor;
void main() {
    vec2 toEye = (uEye.xy - vPos.xy) / uStretch;
    if (dot(vNorm.xy, toEye) > 0.0) discard;
    float up = clamp(vUv.y, 0.0, 1.0);
    float bodyCover = mix(0.64, 0.78, up);
    // Ramp smoothly to 1.0 at the bottom foot (up -> 0) so the front wall merges seamlessly with uncut street ground.
    float footBlend = smoothstep(0.0, 0.16, up);
    float frontCover = mix(1.0, bodyCover, footBlend) * uAlpha;
    fragColor = vec4(0.0, 0.0, 0.0, frontCover);
}
"""
}
