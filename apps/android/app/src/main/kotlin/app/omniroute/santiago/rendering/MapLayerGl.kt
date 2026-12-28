package app.omniroute.santiago.rendering

import android.opengl.GLES20
import android.opengl.GLES30
import android.util.Log

private const val TAG = "MapLayerGl"

/**
 * The GL state a [MapLayerRenderer] touches, read before it draws and put back after. MapLibre keeps its own record of
 * the state and skips calls it believes are redundant, so a value left changed in [MapLayerRenderer.prepare] would
 * silently carry into its layers.
 */
internal class MapLayerState {
    private val i = IntArray(4)
    private val f = FloatArray(4)
    private val b = BooleanArray(4)
    /** MapLibre's viewport when [save] ran: its framebuffer's size in physical pixels. */
    val viewport = IntArray(4)
    private var framebuffer = 0
    private var readFramebuffer = 0
    private var renderbuffer = 0
    private val scissor = IntArray(4)
    private val clearColor = FloatArray(4)
    private var clearDepth = 1f
    private var clearStencil = 0
    private val colorMask = BooleanArray(4)
    private var depthMask = true
    private var depthFunc = GLES20.GL_LESS
    private val depthRange = FloatArray(2)
    private val stencil = IntArray(STENCIL.size)
    private val blend = IntArray(BLEND.size)
    private val blendColor = FloatArray(4)
    private var cullMode = GLES20.GL_BACK
    private var frontFace = GLES20.GL_CCW
    private var offsetFactor = 0f
    private var offsetUnits = 0f
    private var program = 0
    private var vertexArray = 0
    private var arrayBuffer = 0
    private var activeTexture = GLES20.GL_TEXTURE0
    private var texture0 = 0
    private val enabled = BooleanArray(ENABLES.size)

    private fun int(name: Int): Int {
        GLES20.glGetIntegerv(name, i, 0)
        return i[0]
    }

    private fun float(name: Int): Float {
        GLES20.glGetFloatv(name, f, 0)
        return f[0]
    }

    fun save() {
        framebuffer = int(GLES30.GL_DRAW_FRAMEBUFFER_BINDING)
        readFramebuffer = int(GLES30.GL_READ_FRAMEBUFFER_BINDING)
        renderbuffer = int(GLES20.GL_RENDERBUFFER_BINDING)
        GLES20.glGetIntegerv(GLES20.GL_VIEWPORT, viewport, 0)
        GLES20.glGetIntegerv(GLES20.GL_SCISSOR_BOX, scissor, 0)
        GLES20.glGetFloatv(GLES20.GL_COLOR_CLEAR_VALUE, clearColor, 0)
        clearDepth = float(GLES20.GL_DEPTH_CLEAR_VALUE)
        clearStencil = int(GLES20.GL_STENCIL_CLEAR_VALUE)
        GLES20.glGetBooleanv(GLES20.GL_COLOR_WRITEMASK, colorMask, 0)
        GLES20.glGetBooleanv(GLES20.GL_DEPTH_WRITEMASK, b, 0)
        depthMask = b[0]
        depthFunc = int(GLES20.GL_DEPTH_FUNC)
        GLES20.glGetFloatv(GLES20.GL_DEPTH_RANGE, depthRange, 0)
        for (k in STENCIL.indices) stencil[k] = int(STENCIL[k])
        for (k in BLEND.indices) blend[k] = int(BLEND[k])
        GLES20.glGetFloatv(GLES20.GL_BLEND_COLOR, blendColor, 0)
        cullMode = int(GLES20.GL_CULL_FACE_MODE)
        frontFace = int(GLES20.GL_FRONT_FACE)
        offsetFactor = float(GLES20.GL_POLYGON_OFFSET_FACTOR)
        offsetUnits = float(GLES20.GL_POLYGON_OFFSET_UNITS)
        program = int(GLES20.GL_CURRENT_PROGRAM)
        vertexArray = int(GLES30.GL_VERTEX_ARRAY_BINDING)
        arrayBuffer = int(GLES20.GL_ARRAY_BUFFER_BINDING)
        activeTexture = int(GLES20.GL_ACTIVE_TEXTURE)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        texture0 = int(GLES20.GL_TEXTURE_BINDING_2D)
        for (k in ENABLES.indices) enabled[k] = GLES20.glIsEnabled(ENABLES[k])
    }

    fun restore() {
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, framebuffer)
        GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, readFramebuffer)
        GLES20.glBindRenderbuffer(GLES20.GL_RENDERBUFFER, renderbuffer)
        GLES20.glViewport(viewport[0], viewport[1], viewport[2], viewport[3])
        GLES20.glScissor(scissor[0], scissor[1], scissor[2], scissor[3])
        GLES20.glClearColor(clearColor[0], clearColor[1], clearColor[2], clearColor[3])
        GLES20.glClearDepthf(clearDepth)
        GLES20.glClearStencil(clearStencil)
        GLES20.glColorMask(colorMask[0], colorMask[1], colorMask[2], colorMask[3])
        GLES20.glDepthMask(depthMask)
        GLES20.glDepthFunc(depthFunc)
        GLES20.glDepthRangef(depthRange[0], depthRange[1])
        GLES20.glStencilFuncSeparate(GLES20.GL_FRONT, stencil[0], stencil[1], stencil[2])
        GLES20.glStencilOpSeparate(GLES20.GL_FRONT, stencil[3], stencil[4], stencil[5])
        GLES20.glStencilMaskSeparate(GLES20.GL_FRONT, stencil[6])
        GLES20.glStencilFuncSeparate(GLES20.GL_BACK, stencil[7], stencil[8], stencil[9])
        GLES20.glStencilOpSeparate(GLES20.GL_BACK, stencil[10], stencil[11], stencil[12])
        GLES20.glStencilMaskSeparate(GLES20.GL_BACK, stencil[13])
        GLES20.glBlendFuncSeparate(blend[0], blend[1], blend[2], blend[3])
        GLES20.glBlendEquationSeparate(blend[4], blend[5])
        GLES20.glBlendColor(blendColor[0], blendColor[1], blendColor[2], blendColor[3])
        GLES20.glCullFace(cullMode)
        GLES20.glFrontFace(frontFace)
        GLES20.glPolygonOffset(offsetFactor, offsetUnits)
        // One reading serves several frames ([GlStillPicture]), and what it names can be a texture of our own layers
        // that
        // one of them has replaced since. Binding a name that is gone would make an empty object of it for good.
        GLES20.glUseProgram(if (program != 0 && GLES20.glIsProgram(program)) program else 0)
        GLES30.glBindVertexArray(if (vertexArray != 0 && GLES30.glIsVertexArray(vertexArray)) vertexArray else 0)
        GLES20.glBindBuffer(
            GLES20.GL_ARRAY_BUFFER,
            if (arrayBuffer != 0 && GLES20.glIsBuffer(arrayBuffer)) arrayBuffer else 0,
        )
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, if (texture0 != 0 && GLES20.glIsTexture(texture0)) texture0 else 0)
        GLES20.glActiveTexture(activeTexture)
        for (k in ENABLES.indices) if (enabled[k]) GLES20.glEnable(ENABLES[k]) else GLES20.glDisable(ENABLES[k])
    }

    private companion object {
        val ENABLES =
            intArrayOf(
                GLES20.GL_SCISSOR_TEST,
                GLES20.GL_DEPTH_TEST,
                GLES20.GL_STENCIL_TEST,
                GLES20.GL_BLEND,
                GLES20.GL_CULL_FACE,
                GLES20.GL_POLYGON_OFFSET_FILL,
            )
        val STENCIL =
            intArrayOf(
                GLES20.GL_STENCIL_FUNC,
                GLES20.GL_STENCIL_REF,
                GLES20.GL_STENCIL_VALUE_MASK,
                GLES20.GL_STENCIL_FAIL,
                GLES20.GL_STENCIL_PASS_DEPTH_FAIL,
                GLES20.GL_STENCIL_PASS_DEPTH_PASS,
                GLES20.GL_STENCIL_WRITEMASK,
                GLES20.GL_STENCIL_BACK_FUNC,
                GLES20.GL_STENCIL_BACK_REF,
                GLES20.GL_STENCIL_BACK_VALUE_MASK,
                GLES20.GL_STENCIL_BACK_FAIL,
                GLES20.GL_STENCIL_BACK_PASS_DEPTH_FAIL,
                GLES20.GL_STENCIL_BACK_PASS_DEPTH_PASS,
                GLES20.GL_STENCIL_BACK_WRITEMASK,
            )
        val BLEND =
            intArrayOf(
                GLES20.GL_BLEND_SRC_RGB,
                GLES20.GL_BLEND_DST_RGB,
                GLES20.GL_BLEND_SRC_ALPHA,
                GLES20.GL_BLEND_DST_ALPHA,
                GLES20.GL_BLEND_EQUATION_RGB,
                GLES20.GL_BLEND_EQUATION_ALPHA,
            )
    }
}

/**
 * Slim GL state save/restore for [app.omniroute.santiago.map.CityLayer]'s `prepare` pass. Only queries and restores
 * states that `prepare()` actually mutates and MapLibre's `mln::gl::Context` caches (`value.cpp` never uses `*Separate`
 * blend/stencil, `polygonOffset`, or a separate read FBO). Saves 50-75% of synchronous `glGet*` roundtrips compared to
 * [MapLayerState].
 */
internal class CityPrepareState {
    private val i = IntArray(4)
    private val f = FloatArray(4)
    private val b = BooleanArray(4)
    val viewport = IntArray(4)
    private var framebuffer = 0
    private val clearColor = FloatArray(4)
    private var clearDepth = 1f
    private var clearStencil = 0
    private val colorMask = BooleanArray(4)
    private var depthMask = true
    private var depthFunc = GLES20.GL_LESS
    private val depthRange = FloatArray(2)
    private var stencilMask = 0xff
    private val stencil = IntArray(STENCIL.size)
    private var blendSrc = GLES20.GL_ONE
    private var blendDst = GLES20.GL_ZERO
    private var blendEq = GLES20.GL_FUNC_ADD
    private var program = 0
    private var vertexArray = 0
    private var arrayBuffer = 0
    private var activeTexture = GLES20.GL_TEXTURE0
    private var texture0 = 0
    private val enabled = BooleanArray(ENABLES.size)
    private var savedBlend = false
    private var savedStencil = false
    private var savedTexture = false
    private var savedArrayBuffer = false

    private fun int(name: Int): Int {
        GLES20.glGetIntegerv(name, i, 0)
        return i[0]
    }

    private fun float(name: Int): Float {
        GLES20.glGetFloatv(name, f, 0)
        return f[0]
    }

    fun save(withBlend: Boolean, withStencil: Boolean, withTexture: Boolean, withArrayBuffer: Boolean) {
        savedBlend = withBlend
        savedStencil = withStencil
        savedTexture = withTexture
        savedArrayBuffer = withArrayBuffer
        framebuffer = int(GLES30.GL_DRAW_FRAMEBUFFER_BINDING)
        GLES20.glGetIntegerv(GLES20.GL_VIEWPORT, viewport, 0)
        GLES20.glGetFloatv(GLES20.GL_COLOR_CLEAR_VALUE, clearColor, 0)
        clearDepth = float(GLES20.GL_DEPTH_CLEAR_VALUE)
        clearStencil = int(GLES20.GL_STENCIL_CLEAR_VALUE)
        GLES20.glGetBooleanv(GLES20.GL_COLOR_WRITEMASK, colorMask, 0)
        GLES20.glGetBooleanv(GLES20.GL_DEPTH_WRITEMASK, b, 0)
        depthMask = b[0]
        depthFunc = int(GLES20.GL_DEPTH_FUNC)
        GLES20.glGetFloatv(GLES20.GL_DEPTH_RANGE, depthRange, 0)
        stencilMask = int(GLES20.GL_STENCIL_WRITEMASK)
        if (withStencil) {
            for (k in STENCIL.indices) stencil[k] = int(STENCIL[k])
        }
        if (withBlend) {
            blendSrc = int(GLES20.GL_BLEND_SRC_ALPHA)
            blendDst = int(GLES20.GL_BLEND_DST_ALPHA)
            blendEq = int(GLES20.GL_BLEND_EQUATION_RGB)
        }
        program = int(GLES20.GL_CURRENT_PROGRAM)
        vertexArray = int(GLES30.GL_VERTEX_ARRAY_BINDING)
        if (withArrayBuffer) arrayBuffer = int(GLES20.GL_ARRAY_BUFFER_BINDING)
        if (withTexture) {
            activeTexture = int(GLES20.GL_ACTIVE_TEXTURE)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            texture0 = int(GLES20.GL_TEXTURE_BINDING_2D)
        }
        for (k in ENABLES.indices) enabled[k] = GLES20.glIsEnabled(ENABLES[k])
    }

    fun restore() {
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, framebuffer)
        GLES20.glViewport(viewport[0], viewport[1], viewport[2], viewport[3])
        GLES20.glClearColor(clearColor[0], clearColor[1], clearColor[2], clearColor[3])
        GLES20.glClearDepthf(clearDepth)
        GLES20.glClearStencil(clearStencil)
        GLES20.glColorMask(colorMask[0], colorMask[1], colorMask[2], colorMask[3])
        GLES20.glDepthMask(depthMask)
        GLES20.glDepthFunc(depthFunc)
        GLES20.glDepthRangef(depthRange[0], depthRange[1])
        GLES20.glStencilMask(stencilMask)
        if (savedStencil) {
            GLES20.glStencilFunc(stencil[0], stencil[1], stencil[2])
            GLES20.glStencilOp(stencil[3], stencil[4], stencil[5])
        }
        if (savedBlend) {
            GLES20.glBlendFunc(blendSrc, blendDst)
            GLES20.glBlendEquation(blendEq)
        }
        GLES20.glUseProgram(program)
        GLES30.glBindVertexArray(vertexArray)
        if (savedArrayBuffer) GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, arrayBuffer)
        if (savedTexture) {
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture0)
            GLES20.glActiveTexture(activeTexture)
        }
        for (k in ENABLES.indices) if (enabled[k]) GLES20.glEnable(ENABLES[k]) else GLES20.glDisable(ENABLES[k])
    }

    private companion object {
        val ENABLES =
            intArrayOf(
                GLES20.GL_SCISSOR_TEST,
                GLES20.GL_DEPTH_TEST,
                GLES20.GL_STENCIL_TEST,
                GLES20.GL_BLEND,
                GLES20.GL_CULL_FACE,
            )
        val STENCIL =
            intArrayOf(
                GLES20.GL_STENCIL_FUNC,
                GLES20.GL_STENCIL_REF,
                GLES20.GL_STENCIL_VALUE_MASK,
                GLES20.GL_STENCIL_FAIL,
                GLES20.GL_STENCIL_PASS_DEPTH_FAIL,
                GLES20.GL_STENCIL_PASS_DEPTH_PASS,
            )
    }
}

/** Target sampling policy and GL-error drain helper. Pure, for the tests. */
internal object MapLayerTargetPolicy {
    const val WANTED = 4
    /** Explicit multisample buffers hold every sample in memory: colour and depth with stencil, 8 bytes a sample. */
    const val BYTES_A_SAMPLE = 8L
    const val MAX_EXPLICIT_BYTES = 96L shl 20
    /** Upper bound on draining pre-existing GL errors before allocating a target (lost contexts may never clear). */
    const val MAX_ERROR_DRAIN = 16

    /**
     * [implicit]: the GPU resolves into the texture itself (EXT_multisampled_render_to_texture) and keeps the samples
     * in tile memory, so only its limit counts. Otherwise the buffers must fit [MAX_EXPLICIT_BYTES].
     */
    fun samples(width: Int, height: Int, maxSamples: Int, implicit: Boolean, lowMemory: Boolean): Int {
        if (lowMemory || maxSamples < 2 || width <= 0 || height <= 0) return 0
        var samples = minOf(WANTED, maxSamples)
        if (implicit) return samples
        while (samples >= 2 && width.toLong() * height * samples * BYTES_A_SAMPLE > MAX_EXPLICIT_BYTES) samples /= 2
        return if (samples >= 2) samples else 0
    }

    /**
     * Drains up to [maxReads] pending GL errors from [nextError]. Returns true once [GLES20.GL_NO_ERROR] is seen, or
     * false when a clean status is unavailable within the bound.
     */
    inline fun drainErrors(maxReads: Int = MAX_ERROR_DRAIN, nextError: () -> Int): Boolean {
        repeat(maxReads) {
            if (nextError() == GLES20.GL_NO_ERROR) return true
        }
        return false
    }
}

/**
 * A transparent, anti-aliased colour target with depth and stencil of its own, the size of MapLibre's framebuffer. A
 * layer draws its 3D content here in [MapLayerRenderer.prepare] and lays the result over the map with [composite] in
 * [MapLayerRenderer.render]: MapLibre's framebuffer has no multisampling, and its depth and stencil buffers belong to
 * its own layers. Call everything on the render thread.
 */
internal class MapLayerTarget {
    var width = 0
        private set

    var height = 0
        private set

    var samples = 0
        private set

    private var texture = 0
    private var framebuffer = 0
    /** Explicit multisampling only: the framebuffer holding [texture], blitted into from [framebuffer]. */
    private var resolve = 0
    private var colorBuffer = 0
    private var depthBuffer = 0
    private var implicit = false
    private var canImplicit = false
    private var maxSamples = 0
    private var program = 0
    private var sceneUniform = -1
    private var vertexArray = 0
    private var failedWidth = 0
    private var failedHeight = 0
    private val ids = IntArray(1)

    /** A new context: nothing made before exists. */
    fun contextCreated() {
        forget()
        val extensions = GLES20.glGetString(GLES20.GL_EXTENSIONS).orEmpty()
        canImplicit = MapLayerBridge.available && "GL_EXT_multisampled_render_to_texture" in extensions
        GLES20.glGetIntegerv(GLES30.GL_MAX_SAMPLES, ids, 0)
        maxSamples = ids[0]
        program = MapLayerPrograms.build(TAG, COMPOSITE_VERTEX, COMPOSITE_FRAGMENT, emptyList())
        sceneUniform = if (program != 0) GLES20.glGetUniformLocation(program, "uScene") else -1
        GLES30.glGenVertexArrays(1, ids, 0)
        vertexArray = ids[0]
    }

    fun contextLost() = forget()

    private fun forget() {
        texture = 0
        framebuffer = 0
        resolve = 0
        colorBuffer = 0
        depthBuffer = 0
        program = 0
        sceneUniform = -1
        vertexArray = 0
        width = 0
        height = 0
        samples = 0
        failedWidth = 0
        failedHeight = 0
    }

    val ready
        get() = framebuffer != 0 && program != 0

    /** Makes the target [w] × [h] if it is not; false where this GPU gives none (told once a size). */
    fun ensure(w: Int, h: Int, lowMemory: Boolean): Boolean {
        if (w <= 0 || h <= 0 || program == 0) return false
        if (framebuffer != 0 && w == width && h == height) return true
        if (w == failedWidth && h == failedHeight) return false
        releaseBuffers()
        // (the gentlest first: implicit resolve, then buffers of its own, then no multisampling at all)
        val wanted = ArrayList<Pair<Boolean, Int>>(3)
        if (canImplicit)
            MapLayerTargetPolicy.samples(w, h, maxSamples, true, lowMemory).let { if (it > 0) wanted.add(true to it) }
        MapLayerTargetPolicy.samples(w, h, maxSamples, false, lowMemory).let { if (it > 0) wanted.add(false to it) }
        wanted.add(false to 0)
        for ((imp, n) in wanted) {
            if (build(w, h, imp, n)) {
                width = w
                height = h
                samples = n
                implicit = imp
                return true
            }
            releaseBuffers()
        }
        Log.w(TAG, "No $w x $h target for the map layer")
        failedWidth = w
        failedHeight = h
        return false
    }

    private fun gen(make: (Int, IntArray, Int) -> Unit): Int {
        make(1, ids, 0)
        return ids[0]
    }

    private fun build(w: Int, h: Int, imp: Boolean, n: Int): Boolean {
        // (errors left by whoever drew before are not this target's; give up before allocating if GL never clears)
        if (!MapLayerTargetPolicy.drainErrors { GLES20.glGetError() }) return false
        // Allocation runs only on first use or resize; keep renderbuffer and texture0 intact for callers that omit
        // them.
        GLES20.glGetIntegerv(GLES20.GL_RENDERBUFFER_BINDING, ids, 0)
        val prevRbo = ids[0]
        GLES20.glGetIntegerv(GLES20.GL_ACTIVE_TEXTURE, ids, 0)
        val prevActive = ids[0]
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glGetIntegerv(GLES20.GL_TEXTURE_BINDING_2D, ids, 0)
        val prevTex0 = ids[0]
        try {
            texture = gen(GLES20::glGenTextures)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
            GLES20.glTexImage2D(
                GLES20.GL_TEXTURE_2D,
                0,
                GLES30.GL_RGBA8,
                w,
                h,
                0,
                GLES20.GL_RGBA,
                GLES20.GL_UNSIGNED_BYTE,
                null,
            )
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_NEAREST)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_NEAREST)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            framebuffer = gen(GLES20::glGenFramebuffers)
            depthBuffer = gen(GLES20::glGenRenderbuffers)
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, framebuffer)
            GLES20.glBindRenderbuffer(GLES20.GL_RENDERBUFFER, depthBuffer)
            var ok = true
            if (imp) {
                ok =
                    MapLayerBridge.nativeRenderbufferStorageMultisample(
                        GLES20.GL_RENDERBUFFER,
                        n,
                        GLES30.GL_DEPTH24_STENCIL8,
                        w,
                        h,
                    ) &&
                        MapLayerBridge.nativeFramebufferTexture2DMultisample(
                            GLES20.GL_FRAMEBUFFER,
                            GLES20.GL_COLOR_ATTACHMENT0,
                            GLES20.GL_TEXTURE_2D,
                            texture,
                            0,
                            n,
                        )
            } else if (n > 0) {
                GLES30.glRenderbufferStorageMultisample(GLES20.GL_RENDERBUFFER, n, GLES30.GL_DEPTH24_STENCIL8, w, h)
                colorBuffer = gen(GLES20::glGenRenderbuffers)
                GLES20.glBindRenderbuffer(GLES20.GL_RENDERBUFFER, colorBuffer)
                GLES30.glRenderbufferStorageMultisample(GLES20.GL_RENDERBUFFER, n, GLES30.GL_RGBA8, w, h)
                GLES20.glFramebufferRenderbuffer(
                    GLES20.GL_FRAMEBUFFER,
                    GLES20.GL_COLOR_ATTACHMENT0,
                    GLES20.GL_RENDERBUFFER,
                    colorBuffer,
                )
            } else {
                GLES20.glRenderbufferStorage(GLES20.GL_RENDERBUFFER, GLES30.GL_DEPTH24_STENCIL8, w, h)
                GLES20.glFramebufferTexture2D(
                    GLES20.GL_FRAMEBUFFER,
                    GLES20.GL_COLOR_ATTACHMENT0,
                    GLES20.GL_TEXTURE_2D,
                    texture,
                    0,
                )
            }
            GLES20.glFramebufferRenderbuffer(
                GLES20.GL_FRAMEBUFFER,
                GLES30.GL_DEPTH_STENCIL_ATTACHMENT,
                GLES20.GL_RENDERBUFFER,
                depthBuffer,
            )
            ok = ok && GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER) == GLES20.GL_FRAMEBUFFER_COMPLETE
            if (ok && !imp && n > 0) {
                resolve = gen(GLES20::glGenFramebuffers)
                GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, resolve)
                GLES20.glFramebufferTexture2D(
                    GLES20.GL_FRAMEBUFFER,
                    GLES20.GL_COLOR_ATTACHMENT0,
                    GLES20.GL_TEXTURE_2D,
                    texture,
                    0,
                )
                ok = GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER) == GLES20.GL_FRAMEBUFFER_COMPLETE
            }
            return ok && GLES20.glGetError() == GLES20.GL_NO_ERROR
        } finally {
            GLES20.glBindRenderbuffer(GLES20.GL_RENDERBUFFER, prevRbo)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, prevTex0)
            GLES20.glActiveTexture(prevActive)
        }
    }

    /** Binds the target, cleared to transparent, depth at its farthest and an empty stencil. */
    fun begin() {
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, framebuffer)
        GLES20.glViewport(0, 0, width, height)
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glDepthMask(true)
        GLES20.glStencilMask(0xff)
        GLES20.glClearColor(0f, 0f, 0f, 0f)
        GLES20.glClearDepthf(1f)
        GLES20.glClearStencil(0)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT or GLES20.GL_STENCIL_BUFFER_BIT)
    }

    /** The drawing is over: the texture gets the resolved colour, depth and stencil need not be kept. */
    fun end() {
        if (resolve != 0) {
            GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, framebuffer)
            GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, resolve)
            GLES30.glBlitFramebuffer(
                0,
                0,
                width,
                height,
                0,
                0,
                width,
                height,
                GLES20.GL_COLOR_BUFFER_BIT,
                GLES20.GL_NEAREST,
            )
            GLES30.glInvalidateFramebuffer(GLES30.GL_READ_FRAMEBUFFER, 2, DISCARD_ALL, 0)
        } else {
            GLES30.glInvalidateFramebuffer(GLES20.GL_FRAMEBUFFER, 1, DISCARD_DEPTH, 0)
        }
    }

    /** Lays the target over whatever framebuffer is bound (premultiplied colour), touching no depth or stencil. */
    fun composite(viewportWidth: Int, viewportHeight: Int) {
        if (!ready) return
        GLES20.glViewport(0, 0, viewportWidth, viewportHeight)
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDepthMask(false)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
        GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
        if (sceneUniform >= 0) GLES20.glUniform1i(sceneUniform, 0)
        GLES30.glBindVertexArray(vertexArray)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, 3)
    }

    private fun releaseBuffers() {
        if (texture != 0) {
            ids[0] = texture
            GLES20.glDeleteTextures(1, ids, 0)
        }
        if (framebuffer != 0) {
            ids[0] = framebuffer
            GLES20.glDeleteFramebuffers(1, ids, 0)
        }
        if (resolve != 0) {
            ids[0] = resolve
            GLES20.glDeleteFramebuffers(1, ids, 0)
        }
        if (colorBuffer != 0) {
            ids[0] = colorBuffer
            GLES20.glDeleteRenderbuffers(1, ids, 0)
        }
        if (depthBuffer != 0) {
            ids[0] = depthBuffer
            GLES20.glDeleteRenderbuffers(1, ids, 0)
        }
        texture = 0
        framebuffer = 0
        resolve = 0
        colorBuffer = 0
        depthBuffer = 0
        width = 0
        height = 0
        samples = 0
    }

    /** Frees the buffers (they are large): made again by the next [ensure]. */
    fun trim() = releaseBuffers()

    fun release() {
        releaseBuffers()
        if (program != 0) GLES20.glDeleteProgram(program)
        if (vertexArray != 0) {
            ids[0] = vertexArray
            GLES30.glDeleteVertexArrays(1, ids, 0)
        }
        forget()
    }

    private companion object {
        val DISCARD_ALL = intArrayOf(GLES20.GL_COLOR_ATTACHMENT0, GLES30.GL_DEPTH_STENCIL_ATTACHMENT)
        val DISCARD_DEPTH = intArrayOf(GLES30.GL_DEPTH_STENCIL_ATTACHMENT)
        const val COMPOSITE_VERTEX =
            """#version 300 es
out vec2 vUv;
void main() {
    vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    vUv = p;
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
"""
        const val COMPOSITE_FRAGMENT =
            """#version 300 es
precision mediump float;
uniform sampler2D uScene;
in vec2 vUv;
out vec4 fragColor;
void main() { fragColor = texture(uScene, vUv); }
"""
    }
}

/** Compiles and links a program; 0 (and a log line) when the GPU refuses it. */
internal object MapLayerPrograms {
    fun build(tag: String, vertex: String, fragment: String, attributes: List<String>): Int {
        val vs = compile(tag, GLES20.GL_VERTEX_SHADER, vertex)
        val fs = compile(tag, GLES20.GL_FRAGMENT_SHADER, fragment)
        if (vs == 0 || fs == 0) {
            if (vs != 0) GLES20.glDeleteShader(vs)
            if (fs != 0) GLES20.glDeleteShader(fs)
            return 0
        }
        val program = GLES20.glCreateProgram()
        GLES20.glAttachShader(program, vs)
        GLES20.glAttachShader(program, fs)
        for ((index, name) in attributes.withIndex()) GLES20.glBindAttribLocation(program, index, name)
        GLES20.glLinkProgram(program)
        GLES20.glDeleteShader(vs)
        GLES20.glDeleteShader(fs)
        val status = IntArray(1)
        GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, status, 0)
        if (status[0] == 0) {
            Log.w(tag, "Link: ${GLES20.glGetProgramInfoLog(program)}")
            GLES20.glDeleteProgram(program)
            return 0
        }
        return program
    }

    private fun compile(tag: String, type: Int, source: String): Int {
        val shader = GLES20.glCreateShader(type)
        if (shader == 0) return 0
        GLES20.glShaderSource(shader, source)
        GLES20.glCompileShader(shader)
        val status = IntArray(1)
        GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, status, 0)
        if (status[0] == 0) {
            Log.w(tag, "Compile: ${GLES20.glGetShaderInfoLog(shader)}")
            GLES20.glDeleteShader(shader)
            return 0
        }
        return shader
    }

    fun uniforms(program: Int, names: List<String>) =
        IntArray(names.size) { GLES20.glGetUniformLocation(program, names[it]) }
}
