package app.omniroute.santiago.terrain

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/** GLSL ES 1.00 sources; checked with glslangValidator on the host (see TerrainShaderTest). */
internal object TerrainShaders {
    /**
     * The sky and the haze the land fades into, the same colour at a pixel whether drawn behind the land or mixed into
     * it, so the far edge of the loaded tiles never shows. From the screen row and uView = (sin pitch, cos pitch, tan
     * half field of view, viewport height in px): k is the tangent of the ray's angle above the horizon. Pale haze at
     * the horizon, light blue above, bluish grey below.
     */
    const val HAZE =
        """
uniform vec4 uView;
uniform float uNight;
vec3 haze() {
    float t = (gl_FragCoord.y / uView.w * 2.0 - 1.0) * uView.z;
    float k = (t * uView.x - uView.y) / max(abs(uView.x + t * uView.y), 0.001);
    vec3 horizon = mix(vec3(0.905, 0.930, 0.950), vec3(0.175, 0.230, 0.305), uNight);
    vec3 below = mix(horizon, mix(vec3(0.800, 0.845, 0.880), vec3(0.095, 0.128, 0.178), uNight), smoothstep(0.0, 0.9, -k));
    vec3 above = mix(horizon, mix(vec3(0.600, 0.745, 0.890), vec3(0.036, 0.064, 0.115), uNight), smoothstep(0.0, 0.6, k));
    return mix(below, above, step(0.0, k));
}
"""

    /**
     * Directional and sky-hemisphere daylight for 3D buildings and bridges, sharing the land's north-west sun (-0.45,
     * 0.55, 0.70). Orienting each face's geometric normal towards the eye resolves opposite winding in swissBUILDINGS3D
     * without folding shadow walls onto sunlit ones; roofs separate around flat slabs by pitch and azimuth, walls
     * ground at street contact (h = 0 m), stepped flat roofs separate by canyon sky exposure, and grazing corners
     * darken gently.
     */
    const val SOLID_LIGHT =
        """
const vec3 SOLID_SUN = vec3(-0.45113, 0.55138, 0.70176);
vec3 shadeSolid(vec3 rawNormal, vec3 toEye, float h, vec3 wall, vec3 roof, float night) {
    float nLen = length(rawNormal);
    vec3 n = nLen > 0.001 ? rawNormal / nLen : vec3(0.0, 0.0, 1.0);
    float eyeLen = length(toEye);
    vec3 viewDir = eyeLen > 0.001 ? toEye / eyeLen : vec3(0.0, 0.0, 1.0);
    if (dot(n, viewDir) < 0.0) n = -n;
    float d = dot(n, SOLID_SUN);
    float hemi = d * 0.5 + 0.5;
    float wallLit = 0.62 + 0.24 * hemi + 0.22 * max(d, 0.0);
    float roofDelta = d - SOLID_SUN.z;
    float roofLit = roofDelta >= 0.0 ? 1.0 + 0.78 * roofDelta : max(0.75, 1.0 + 0.46 * roofDelta);
    float roofMix = smoothstep(0.32, 0.58, n.z);
    float wallGround = mix(0.78, 1.0, 0.58 * smoothstep(0.0, 3.0, h) + 0.42 * smoothstep(0.0, 10.5, h));
    float roofGround = mix(0.90, 1.035, smoothstep(2.5, 28.0, h));
    float graze = mix(0.88, 1.0, smoothstep(0.0, 0.36, abs(dot(n, viewDir))));
    vec3 base = mix(wall * wallLit, roof * roofLit, roofMix) * mix(wallGround, roofGround, roofMix) * graze;
    float azim = clamp(d - n.z * SOLID_SUN.z, -0.7, 0.7) * (1.0 - night);
    base *= vec3(1.0 + 0.018 * azim, 1.0 + 0.003 * azim, 1.0 - 0.022 * azim);
    return clamp(base, 0.0, 1.0);
}
"""

    const val SKY_VERTEX =
        """
attribute vec2 aPos;
void main() {
    gl_Position = vec4(aPos, 1.0, 1.0);
}
"""

    const val SKY_FRAGMENT =
        "precision mediump float;\n" +
            HAZE +
            """
void main() {
    gl_FragColor = vec4(haze(), 1.0);
}
"""

    /**
     * The land. [uUv] and [uUv2] take a tile's texture coordinates into the picture drawn ([uTex]) and the one it fades
     * in over ([uUnder], with [uFade] < 1), which may be a parent's: a part of it. Lit per pixel like the web map's
     * hill shade: flat ground keeps the picture's colour, slopes towards the light (from the north-west) brighten,
     * slopes away darken towards a warm brown and steep faces get less sky; [uShade] says how much (imagery has its own
     * shadows).
     */
    const val TERRAIN_VERTEX =
        """
uniform mat4 uMvp;
uniform vec2 uFogCenter;
uniform vec2 uFogRange;
uniform vec4 uUv;
uniform vec4 uUv2;
attribute vec3 aPos;
attribute vec2 aUv;
attribute vec3 aNormal;
varying vec2 vUv;
varying vec2 vUv2;
varying vec3 vNormal;
varying float vFog;
void main() {
    vUv = aUv * uUv.xy + uUv.zw;
    vUv2 = aUv * uUv2.xy + uUv2.zw;
    vNormal = aNormal;
    vFog = smoothstep(uFogRange.x, uFogRange.y, length(aPos.xy - uFogCenter));
    gl_Position = uMvp * vec4(aPos, 1.0);
}
"""

    const val TERRAIN_FRAGMENT =
        "precision mediump float;\n" +
            HAZE +
            """
uniform sampler2D uTex;
uniform sampler2D uUnder;
uniform float uFade;
uniform vec3 uLight;
uniform float uShade;
uniform vec2 uMapStyle;
varying vec2 vUv;
varying vec2 vUv2;
varying vec3 vNormal;
varying float vFog;
// Preserve chroma (blue water, green woodland, red railways) in the night palette.
// On the 3D base the paper-white pixels are roads. Keep them above the grey land.
vec3 mapColor(vec3 c, float style) {
    if (uNight < 0.5 || style < 0.5) return c;
    float y = dot(c, vec3(0.299, 0.587, 0.114));
    vec3 base = mix(vec3(0.076, 0.093, 0.126), vec3(0.725, 0.778, 0.845), 1.0 - y);
    float road = step(1.5, style) * smoothstep(0.922, 0.995, y);
    return clamp(base + (c - vec3(y)) * 0.94 + vec3(0.145, 0.155, 0.17) * road, 0.0, 1.0);
}
void main() {
    vec3 c = mapColor(texture2D(uTex, vUv).rgb, uMapStyle.x);
    if (uFade < 0.999) c = mix(mapColor(texture2D(uUnder, vUv2).rgb, uMapStyle.y), c, uFade);
    vec3 n = normalize(vNormal);
    float rel = clamp((dot(n, uLight) - uLight.z) * 1.6, -1.0, 1.0);
    vec3 lit = rel < 0.0 ? mix(c, c * vec3(0.50, 0.47, 0.45), -rel * uShade) : mix(c, vec3(1.0), rel * uShade * 0.3);
    lit *= 1.0 - 0.18 * uShade * (1.0 - n.z);
    gl_FragColor = vec4(mix(lit, haze(), vFog), 1.0);
}
"""

    const val LINE_VERTEX =
        """
uniform mat4 uMvp;
uniform float uHalfWidth;
uniform float uLift;
uniform vec2 uFogCenter;
uniform vec2 uFogRange;
attribute vec3 aPos;
attribute vec2 aDir;
attribute float aSide;
attribute float aDist;
varying float vSide;
varying float vDist;
varying float vFog;
void main() {
    vec3 p = aPos;
    p.xy += vec2(-aDir.y, aDir.x) * aSide * uHalfWidth;
    p.z += uLift;
    vSide = aSide;
    vDist = aDist;
    vFog = smoothstep(uFogRange.x, uFogRange.y, length(aPos.xy - uFogCenter));
    gl_Position = uMvp * vec4(p, 1.0);
}
"""

    const val LINE_FRAGMENT =
        """
precision mediump float;
uniform vec4 uColor;
uniform float uDash;
varying float vSide;
varying float vDist;
varying float vFog;
void main() {
    if (uDash > 0.0 && mod(vDist, uDash) > uDash * 0.6) discard;
    float edge = 1.0 - smoothstep(0.7, 1.0, abs(vSide));
    // Faded in the haze like the land, but never gone: the route stays readable past the drawn tiles.
    gl_FragColor = vec4(uColor.rgb, uColor.a * edge * (1.0 - 0.65 * vFog));
}
"""

    /** The sky's full-screen quad as a triangle strip. */
    val SKY_QUAD = floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f)

    /** [HAZE]'s uView for a camera; pure so it can be tested against the camera's geometry. */
    fun view(pitchDeg: Double, heightPx: Int): FloatArray {
        val p = Math.toRadians(pitchDeg)
        return floatArrayOf(
            kotlin.math.sin(p).toFloat(),
            kotlin.math.cos(p).toFloat(),
            kotlin.math.tan(Math.toRadians(FIELD_OF_VIEW_DEG / 2)).toFloat(),
            max(1, heightPx).toFloat(),
        )
    }

    /** CPU twin of [HAZE]'s k: tangent of the ray's angle above the horizon at a GL pixel row (0 = bottom). */
    fun elevationTan(view: FloatArray, fragY: Double): Double {
        val t = (fragY / view[3] * 2.0 - 1.0) * view[2]
        return (t * view[0] - view[1]) / max(abs(view[0] + t * view[1]), 0.001)
    }

    private const val SUN_X = -0.45113
    private const val SUN_Y = 0.55138
    private const val SUN_Z = 0.70176

    private fun smoothstep(edge0: Double, edge1: Double, x: Double): Double {
        val t = ((x - edge0) / (edge1 - edge0)).coerceIn(0.0, 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    private fun mix(a: Double, b: Double, t: Double) = a + (b - a) * t

    /** CPU twin of [SOLID_LIGHT]'s shadeSolid, for checking contrast, contact grounding and winding invariance. */
    fun shadeSolid(
        nx: Double,
        ny: Double,
        nz: Double,
        toEyeX: Double,
        toEyeY: Double,
        toEyeZ: Double,
        heightMetres: Double,
        wall: FloatArray,
        roof: FloatArray,
        night: Double = 0.0,
    ): FloatArray {
        val nLen = sqrt(nx * nx + ny * ny + nz * nz)
        var ux = if (nLen > 0.001) nx / nLen else 0.0
        var uy = if (nLen > 0.001) ny / nLen else 0.0
        var uz = if (nLen > 0.001) nz / nLen else 1.0
        val eyeLen = sqrt(toEyeX * toEyeX + toEyeY * toEyeY + toEyeZ * toEyeZ)
        val vx = if (eyeLen > 0.001) toEyeX / eyeLen else 0.0
        val vy = if (eyeLen > 0.001) toEyeY / eyeLen else 0.0
        val vz = if (eyeLen > 0.001) toEyeZ / eyeLen else 1.0
        if (ux * vx + uy * vy + uz * vz < 0.0) {
            ux = -ux
            uy = -uy
            uz = -uz
        }
        val d = ux * SUN_X + uy * SUN_Y + uz * SUN_Z
        val hemi = d * 0.5 + 0.5
        val wallLit = 0.62 + 0.24 * hemi + 0.22 * max(d, 0.0)
        val roofDelta = d - SUN_Z
        val roofLit = if (roofDelta >= 0.0) 1.0 + 0.78 * roofDelta else max(0.75, 1.0 + 0.46 * roofDelta)
        val roofMix = smoothstep(0.32, 0.58, uz)
        val wallGround =
            mix(0.78, 1.0, 0.58 * smoothstep(0.0, 3.0, heightMetres) + 0.42 * smoothstep(0.0, 10.5, heightMetres))
        val roofGround = mix(0.90, 1.035, smoothstep(2.5, 28.0, heightMetres))
        val groundFactor = mix(wallGround, roofGround, roofMix)
        val graze = mix(0.88, 1.0, smoothstep(0.0, 0.36, abs(ux * vx + uy * vy + uz * vz)))
        val azim = min(0.7, max(-0.7, d - uz * SUN_Z)) * (1.0 - night)
        val temp = doubleArrayOf(1.0 + 0.018 * azim, 1.0 + 0.003 * azim, 1.0 - 0.022 * azim)
        return FloatArray(3) { c ->
            val base = mix(wall[c] * wallLit, roof[c] * roofLit, roofMix) * groundFactor * graze
            (base * temp[c]).coerceIn(0.0, 1.0).toFloat()
        }
    }
}

/** The few GL calls needed to build a program, so the error path can be tested without a GPU. */
internal interface ShaderApi {
    fun createShader(type: Int): Int

    fun shaderSource(shader: Int, source: String)

    fun compileShader(shader: Int)

    fun compiled(shader: Int): Boolean

    fun shaderLog(shader: Int): String

    fun deleteShader(shader: Int)

    fun createProgram(): Int

    fun attachShader(program: Int, shader: Int)

    fun bindAttribute(program: Int, index: Int, name: String)

    fun linkProgram(program: Int)

    fun linked(program: Int): Boolean

    fun programLog(program: Int): String

    fun deleteProgram(program: Int)
}

internal const val GL_VERTEX_SHADER = 0x8B31
internal const val GL_FRAGMENT_SHADER = 0x8B30

internal sealed interface ProgramResult {
    data class Ok(val program: Int) : ProgramResult

    data class Error(val stage: String, val log: String) : ProgramResult
}

internal object ProgramBuilder {
    /** Compiles and links, binding [attributes] to indices 0.., and frees everything on failure. */
    fun build(api: ShaderApi, vertex: String, fragment: String, attributes: List<String>): ProgramResult {
        val vs = compile(api, GL_VERTEX_SHADER, vertex)
        if (vs is ProgramResult.Error) return vs
        val fs = compile(api, GL_FRAGMENT_SHADER, fragment)
        val v = (vs as ProgramResult.Ok).program
        if (fs is ProgramResult.Error) {
            api.deleteShader(v)
            return fs
        }
        val f = (fs as ProgramResult.Ok).program
        val program = api.createProgram()
        if (program == 0) {
            api.deleteShader(v)
            api.deleteShader(f)
            return ProgramResult.Error("program", "glCreateProgram failed")
        }
        api.attachShader(program, v)
        api.attachShader(program, f)
        attributes.forEachIndexed { i, name -> api.bindAttribute(program, i, name) }
        api.linkProgram(program)
        // Shaders can go once linked; the program keeps what it needs.
        api.deleteShader(v)
        api.deleteShader(f)
        if (!api.linked(program)) {
            val log = api.programLog(program)
            api.deleteProgram(program)
            return ProgramResult.Error("link", clean(log))
        }
        return ProgramResult.Ok(program)
    }

    private fun compile(api: ShaderApi, type: Int, source: String): ProgramResult {
        val stage = if (type == GL_VERTEX_SHADER) "vertex" else "fragment"
        val shader = api.createShader(type)
        if (shader == 0) return ProgramResult.Error(stage, "glCreateShader failed")
        api.shaderSource(shader, source)
        api.compileShader(shader)
        if (!api.compiled(shader)) {
            val log = api.shaderLog(shader)
            api.deleteShader(shader)
            return ProgramResult.Error(stage, clean(log))
        }
        return ProgramResult.Ok(shader)
    }

    /** Driver logs can be long or empty; keep one short line for the error screen and the log. */
    fun clean(log: String?): String {
        val text = log?.trim()?.lineSequence()?.firstOrNull { it.isNotBlank() }?.trim().orEmpty()
        return if (text.isEmpty()) "no driver log" else text.take(200)
    }
}

/**
 * One drawn tile: a grid of [grid]² cells over its imagery tile, with a skirt hanging below every edge so tiles with a
 * different elevation source never show a gap. 8 floats a vertex: x, y, z, u, v, normal x, y, z.
 */
internal object TileMesh {
    const val STRIDE = 8

    fun vertexCount(grid: Int) = (grid + 1) * (grid + 1) + 4 * (grid + 1)

    /** Returns null when no height is known for some vertex: such a tile is not drawn. */
    fun build(frame: WorldFrame, tile: TileXY, grid: Int, heightAt: (Double, Double) -> Double?): FloatArray? {
        val b = TileMath.bounds(tile, frame)
        val west = b[0]
        val north = b[1]
        val east = b[2]
        val south = b[3]
        val n = grid + 1
        val z = DoubleArray(n * n)
        val xs = DoubleArray(n) { west + (east - west) * it / grid }
        val ys = DoubleArray(n) { north + (south - north) * it / grid }
        // Mercator's stretch depends on the row only: once a row, not once a vertex.
        val stretch = DoubleArray(n) { Mercator.stretch(frame.lat(ys[it])) }
        for (r in 0 until n) for (c in 0 until n) {
            val h = heightAt(xs[c], ys[r]) ?: return null
            z[r * n + c] = h * stretch[r]
        }
        val out = FloatArray(vertexCount(grid) * STRIDE)
        val dx = (east - west) / grid
        val dy = (north - south) / grid
        var lo = Double.POSITIVE_INFINITY
        var hi = Double.NEGATIVE_INFINITY
        for (v in z) {
            lo = minOf(lo, v)
            hi = maxOf(hi, v)
        }
        fun put(i: Int, r: Int, c: Int, height: Double) {
            val o = i * STRIDE
            out[o] = xs[c].toFloat()
            out[o + 1] = ys[r].toFloat()
            out[o + 2] = height.toFloat()
            out[o + 3] = c / grid.toFloat()
            out[o + 4] = r / grid.toFloat()
            // Central differences; y grows north while rows grow south.
            val zl = z[r * n + maxOf(0, c - 1)]
            val zr = z[r * n + minOf(grid, c + 1)]
            val zu = z[maxOf(0, r - 1) * n + c]
            val zd = z[minOf(grid, r + 1) * n + c]
            val gx = (zr - zl) / (dx * ((minOf(grid, c + 1) - maxOf(0, c - 1)).coerceAtLeast(1)))
            val gy = (zu - zd) / (dy * ((minOf(grid, r + 1) - maxOf(0, r - 1)).coerceAtLeast(1)))
            val len = sqrt(gx * gx + gy * gy + 1)
            out[o + 5] = (-gx / len).toFloat()
            out[o + 6] = (-gy / len).toFloat()
            out[o + 7] = (1 / len).toFloat()
        }
        var i = 0
        for (r in 0 until n) for (c in 0 until n) put(i++, r, c, z[r * n + c])
        // Deep enough to close the step to a neighbour drawn a few levels coarser or finer (mixed levels, see
        // ViewCoverage.lod).
        val skirt = maxOf(dx * 0.6, (east - west) * 0.08, (hi - lo) * 0.05 + 10.0)
        for (c in 0 until n) put(i++, 0, c, z[c] - skirt)
        for (r in 0 until n) put(i++, r, grid, z[r * n + grid] - skirt)
        for (c in 0 until n) put(i++, grid, c, z[grid * n + c] - skirt)
        for (r in 0 until n) put(i++, r, 0, z[r * n] - skirt)
        return out
    }

    /** Triangle indices for [build]'s layout, shared by every tile of a grid size. */
    fun indices(grid: Int): ShortArray {
        val n = grid + 1
        require(vertexCount(grid) <= 65_535)
        val list = ArrayList<Short>()
        fun quad(a: Int, b: Int, c: Int, d: Int) {
            list += a.toShort()
            list += c.toShort()
            list += b.toShort()
            list += b.toShort()
            list += c.toShort()
            list += d.toShort()
        }
        for (r in 0 until grid) for (c in 0 until grid) quad(
            r * n + c,
            r * n + c + 1,
            (r + 1) * n + c,
            (r + 1) * n + c + 1,
        )
        val base = n * n
        // North, east, south and west skirts, each joined to its top edge.
        for (c in 0 until grid) quad(c, c + 1, base + c, base + c + 1)
        for (r in 0 until grid) quad(r * n + grid, (r + 1) * n + grid, base + n + r, base + n + r + 1)
        for (c in 0 until grid) quad(grid * n + c, grid * n + c + 1, base + 2 * n + c, base + 2 * n + c + 1)
        for (r in 0 until grid) quad(r * n, (r + 1) * n, base + 3 * n + r, base + 3 * n + r + 1)
        return list.toShortArray()
    }
}
