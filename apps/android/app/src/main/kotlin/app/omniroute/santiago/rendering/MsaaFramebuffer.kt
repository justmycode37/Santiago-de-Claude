package app.omniroute.santiago.rendering

import android.opengl.GLES20
import android.opengl.GLES30
import android.opengl.GLSurfaceView
import javax.microedition.khronos.egl.EGL10
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.egl.EGLContext
import javax.microedition.khronos.egl.EGLDisplay

/**
 * Creates an OpenGL ES 3.0 context when supported (still running GLSL ES 1.00 shaders), falling back cleanly to OpenGL
 * ES 2.0 when ES 3.0 is unavailable.
 */
internal object Es3FallbackContextFactory : GLSurfaceView.EGLContextFactory {
    const val EGL_CONTEXT_CLIENT_VERSION = 0x3098

    /** Context client versions tried in order: ES 3.0 first (enables multisampled FBO fallback), then ES 2.0. */
    fun preferredContextVersions(): IntArray = intArrayOf(3, 2)

    /** Pure selection loop for unit testing without Android EGL stubs. */
    internal fun <T : Any> selectContext(noContext: T?, create: (version: Int) -> T?): T? {
        for (version in preferredContextVersions()) {
            val ctx = create(version)
            if (ctx != null && ctx != noContext) return ctx
        }
        return noContext
    }

    override fun createContext(egl: EGL10, display: EGLDisplay, config: EGLConfig): EGLContext =
        selectContext(EGL10.EGL_NO_CONTEXT) { version ->
            val attribs = intArrayOf(EGL_CONTEXT_CLIENT_VERSION, version, EGL10.EGL_NONE)
            egl.eglCreateContext(display, config, EGL10.EGL_NO_CONTEXT, attribs)
        } ?: EGL10.EGL_NO_CONTEXT

    override fun destroyContext(egl: EGL10, display: EGLDisplay, context: EGLContext) {
        if (context != EGL10.EGL_NO_CONTEXT) {
            egl.eglDestroyContext(display, context)
        }
    }
}

/** OpenGL ES 2.0/3.0 numeric constants kept as pure Kotlin constants so policy and state tests run on plain JVM. */
internal object MsaaGlConst {
    const val GL_NO_ERROR = 0x0000
    const val GL_VERSION = 0x1F02
    const val GL_SAMPLES = 0x80A9
    const val GL_MAX_SAMPLES = 0x8D57
    const val GL_MAX_RENDERBUFFER_SIZE = 0x84E8
    const val GL_RED_BITS = 0x0D52
    const val GL_GREEN_BITS = 0x0D53
    const val GL_BLUE_BITS = 0x0D54
    const val GL_ALPHA_BITS = 0x0D55
    const val GL_DEPTH_BITS = 0x0D56
    const val GL_STENCIL_BITS = 0x0D57

    const val GL_FRAMEBUFFER = 0x8D40
    const val GL_READ_FRAMEBUFFER = 0x8CA8
    const val GL_DRAW_FRAMEBUFFER = 0x8CA9
    const val GL_FRAMEBUFFER_COMPLETE = 0x8CD5

    const val GL_COLOR_ATTACHMENT0 = 0x8CE0
    const val GL_DEPTH_ATTACHMENT = 0x8D00
    const val GL_STENCIL_ATTACHMENT = 0x8D20
    const val GL_DEPTH_STENCIL_ATTACHMENT = 0x821A

    const val GL_RGBA8 = 0x8058
    const val GL_RGB8 = 0x8051
    const val GL_RGB565 = 0x8D62
    const val GL_DEPTH_COMPONENT16 = 0x81A5
    const val GL_DEPTH_COMPONENT24 = 0x81A6
    const val GL_DEPTH24_STENCIL8 = 0x88F0
}

/** Default-framebuffer and GL capability snapshot queried once per GL context creation. */
internal data class GlSurfaceCapabilities(
    val esMajorVersion: Int = 0,
    val windowSamples: Int = 0,
    val maxFboSamples: Int = 0,
    val maxRenderbufferSize: Int = 0,
    val redBits: Int = 0,
    val greenBits: Int = 0,
    val blueBits: Int = 0,
    val alphaBits: Int = 0,
    val depthBits: Int = 0,
    val stencilBits: Int = 0,
) {
    val isEs3: Boolean
        get() = esMajorVersion >= 3
}

/**
 * Pure, deterministic policy deciding whether and how to allocate an optional ES 3.0 multisampled renderbuffer fallback
 * when the window surface itself is non-multisampled (`0×`).
 */
internal object MsaaFallbackPolicy {
    /**
     * Skip per-frame FBO resolve copies on ultra-high-pixel surfaces (e.g. QHD+ > 4 MP or 4K), where sub-pixel density
     * is already high and full-screen blits burn memory bandwidth.
     */
    const val MAX_FALLBACK_PIXELS = 4_000_000L

    /**
     * Hard upper bound on estimated MSAA color + depth(/stencil) renderbuffer storage (96 MiB). Covers 1080×2400 @ 4×
     * (~79 MiB) and steps wider surfaces down to 2× automatically.
     */
    const val MAX_FALLBACK_BYTES = 96L shl 20

    /**
     * Parses the OpenGL ES major version from `GL_VERSION` (e.g. `"OpenGL ES 3.2 ..."` -> `3`, `"OpenGL ES 2.0"` ->
     * `2`).
     */
    fun parseEsMajorVersion(version: String?): Int {
        if (version.isNullOrEmpty()) return 0
        val marker = "OpenGL ES "
        val idx = version.indexOf(marker)
        if (idx < 0) return 0
        var pos = idx + marker.length
        var major = 0
        var digits = 0
        while (pos < version.length) {
            val ch = version[pos]
            if (ch in '0'..'9') {
                major = major * 10 + (ch - '0')
                digits++
                pos++
            } else {
                break
            }
        }
        return if (digits > 0) major else 0
    }

    /**
     * Capability-only check: activates only when the window is 0×/1× MSAA and the context supports ES 3.0 MSAA FBOs.
     */
    fun chooseSamplesForCapabilities(
        windowSamples: Int,
        isEs3: Boolean,
        targetSamples: Int,
        maxFboSamples: Int,
    ): Int {
        if (windowSamples >= 2 || !isEs3 || targetSamples < 2 || maxFboSamples < 2) return 0
        return minOf(targetSamples, maxFboSamples)
    }

    /**
     * Blit-compatible sized internal color formats to try in priority order for the default framebuffer's bit depths.
     *
     * In OpenGL ES 3.0, multisample `glBlitFramebuffer` requires matching read/draw color formats. For opaque `8/8/8/0`
     * surfaces, `GL_RGB8` is tried first and `GL_RGBA8` second (for drivers backed by RGBX8888); a 1×1 probe blit
     * verifies driver acceptance during allocation.
     */
    fun colorFormatCandidates(redBits: Int, greenBits: Int, blueBits: Int, alphaBits: Int): List<Int> =
        when {
            redBits == 8 && greenBits == 8 && blueBits == 8 && alphaBits == 8 -> listOf(MsaaGlConst.GL_RGBA8)
            redBits == 8 && greenBits == 8 && blueBits == 8 && alphaBits == 0 ->
                listOf(MsaaGlConst.GL_RGB8, MsaaGlConst.GL_RGBA8)
            redBits == 5 && greenBits == 6 && blueBits == 5 && alphaBits == 0 -> listOf(MsaaGlConst.GL_RGB565)
            else -> emptyList()
        }

    /** Sized depth(/stencil) renderbuffer formats to try in priority order. */
    fun depthFormatCandidates(needStencil: Boolean, windowDepthBits: Int): List<Int> =
        when {
            needStencil -> listOf(MsaaGlConst.GL_DEPTH24_STENCIL8)
            windowDepthBits >= 24 -> listOf(MsaaGlConst.GL_DEPTH_COMPONENT24, MsaaGlConst.GL_DEPTH_COMPONENT16)
            else -> listOf(MsaaGlConst.GL_DEPTH_COMPONENT16)
        }

    /** Conservative hardware storage estimate per pixel sample across color and depth(/stencil) renderbuffers. */
    fun bytesPerSample(colorFormat: Int, depthFormat: Int): Int {
        val colorBytes = if (colorFormat == MsaaGlConst.GL_RGB565) 2 else 4
        val depthBytes = if (depthFormat == MsaaGlConst.GL_DEPTH_COMPONENT16) 2 else 4
        return colorBytes + depthBytes
    }

    /** Descending sample ladder tried during allocation (e.g. 4× -> 2×). */
    fun sampleLadder(maxSamples: Int): List<Int> =
        when {
            maxSamples > 4 -> listOf(maxSamples, 4, 2)
            maxSamples >= 4 -> listOf(4, 2)
            maxSamples >= 2 -> listOf(maxSamples)
            else -> emptyList()
        }

    /**
     * Chooses the highest safe MSAA sample count within hardware, pixel-count, and VRAM bounds, or `0` to render
     * directly into the default window framebuffer.
     */
    fun chooseSamples(
        caps: GlSurfaceCapabilities,
        width: Int,
        height: Int,
        targetSamples: Int,
        needStencil: Boolean,
        lowMemory: Boolean,
        maxPixels: Long = MAX_FALLBACK_PIXELS,
        maxBytes: Long = MAX_FALLBACK_BYTES,
    ): Int {
        if (lowMemory) return 0
        val capSamples = chooseSamplesForCapabilities(caps.windowSamples, caps.isEs3, targetSamples, caps.maxFboSamples)
        if (capSamples < 2) return 0
        if (width <= 1 || height <= 1) return 0
        if (caps.maxRenderbufferSize > 0 && (width > caps.maxRenderbufferSize || height > caps.maxRenderbufferSize))
            return 0
        val pixels = width.toLong() * height.toLong()
        if (pixels > maxPixels) return 0
        val colorCandidates = colorFormatCandidates(caps.redBits, caps.greenBits, caps.blueBits, caps.alphaBits)
        if (colorCandidates.isEmpty()) return 0
        val depthCandidates = depthFormatCandidates(needStencil, caps.depthBits)
        val preferredBytesPerSample = bytesPerSample(colorCandidates.first(), depthCandidates.first()).toLong()
        for (samples in sampleLadder(capSamples)) {
            if (pixels * preferredBytesPerSample * samples <= maxBytes) return samples
        }
        return 0
    }

    /** On non-HIGH tiers, bypass MSAA FBO while the camera is actively moving to avoid extra GPU fill/resolve cost. */
    fun shouldBypassForMotion(moving: Boolean, highTier: Boolean): Boolean = moving && !highTier
}

/** Minimal GLES 2.0/3.0 surface for [MsaaFramebuffer], allowing deterministic JVM unit testing without a GPU. */
internal interface MsaaGlApi {
    fun getString(name: Int): String?

    fun getInteger(name: Int): Int

    fun getError(): Int

    fun genFramebuffer(): Int

    fun genRenderbuffer(): Int

    fun deleteFramebuffer(id: Int)

    fun deleteRenderbuffer(id: Int)

    fun bindFramebuffer(target: Int, id: Int)

    fun bindRenderbuffer(id: Int)

    fun renderbufferStorageMultisample(samples: Int, internalFormat: Int, width: Int, height: Int)

    fun framebufferRenderbuffer(attachment: Int, renderbuffer: Int)

    fun checkFramebufferStatus(): Int

    fun disableScissorTest()

    fun colorMaskAll()

    fun blitColorFramebuffer(width: Int, height: Int)

    fun invalidateReadFramebuffer(attachments: IntArray)
}

/** Thread-safe production [MsaaGlApi] backed by Android `GLES20`/`GLES30`. Zero allocations on per-frame hot path. */
internal object AndroidMsaaGlApi : MsaaGlApi {
    override fun getString(name: Int): String? = GLES20.glGetString(name)

    override fun getInteger(name: Int): Int {
        val out = IntArray(1)
        GLES20.glGetIntegerv(name, out, 0)
        return out[0]
    }

    override fun getError(): Int = GLES20.glGetError()

    override fun genFramebuffer(): Int {
        val ids = IntArray(1)
        GLES20.glGenFramebuffers(1, ids, 0)
        return ids[0]
    }

    override fun genRenderbuffer(): Int {
        val ids = IntArray(1)
        GLES20.glGenRenderbuffers(1, ids, 0)
        return ids[0]
    }

    override fun deleteFramebuffer(id: Int) {
        GLES20.glDeleteFramebuffers(1, intArrayOf(id), 0)
    }

    override fun deleteRenderbuffer(id: Int) {
        GLES20.glDeleteRenderbuffers(1, intArrayOf(id), 0)
    }

    override fun bindFramebuffer(target: Int, id: Int) {
        GLES20.glBindFramebuffer(target, id)
    }

    override fun bindRenderbuffer(id: Int) {
        GLES20.glBindRenderbuffer(GLES20.GL_RENDERBUFFER, id)
    }

    override fun renderbufferStorageMultisample(samples: Int, internalFormat: Int, width: Int, height: Int) {
        GLES30.glRenderbufferStorageMultisample(GLES20.GL_RENDERBUFFER, samples, internalFormat, width, height)
    }

    override fun framebufferRenderbuffer(attachment: Int, renderbuffer: Int) {
        GLES20.glFramebufferRenderbuffer(GLES20.GL_FRAMEBUFFER, attachment, GLES20.GL_RENDERBUFFER, renderbuffer)
    }

    override fun checkFramebufferStatus(): Int = GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER)

    override fun disableScissorTest() {
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
    }

    override fun colorMaskAll() {
        GLES20.glColorMask(true, true, true, true)
    }

    override fun blitColorFramebuffer(width: Int, height: Int) {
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
    }

    override fun invalidateReadFramebuffer(attachments: IntArray) {
        GLES30.glInvalidateFramebuffer(GLES30.GL_READ_FRAMEBUFFER, attachments.size, attachments, 0)
    }
}

/**
 * Shared optional OpenGL ES 3.0 multisampled offscreen framebuffer for views whose window surface is `0×` MSAA.
 *
 * - Never allocates when window MSAA is already >= 2×, when running on ES 2.0, on low-memory devices, or on huge
 *   surfaces exceeding [maxPixels] / [maxBytes].
 * - Verifies actual driver format compatibility via a 1×1 probe blit at allocation time and latches failure per
 *   `(width, height, target)` so broken drivers never cause per-frame reallocation stutter.
 * - Supports motion bypass (`bypass = true`) without destroying the cached FBO, eliminating reallocation stutter when
 *   camera movement settles.
 * - Must be called exclusively on the GL thread.
 */
internal class MsaaFramebuffer(
    private val needStencil: Boolean,
    private val gl: MsaaGlApi = AndroidMsaaGlApi,
    private val maxPixels: Long = MsaaFallbackPolicy.MAX_FALLBACK_PIXELS,
    private val maxBytes: Long = MsaaFallbackPolicy.MAX_FALLBACK_BYTES,
) {
    var capabilities: GlSurfaceCapabilities = GlSurfaceCapabilities()
        private set

    /** Effective hardware MSAA sample count for the latest frame (window MSAA or active FBO samples). */
    var activeSamples: Int = 0
        private set

    val isAllocated: Boolean
        get() = fbo != 0

    val isBound: Boolean
        get() = bound

    private var fbo = 0
    private var colorRbo = 0
    private var depthRbo = 0
    private var allocatedWidth = 0
    private var allocatedHeight = 0
    private var allocatedSamples = 0
    private var requestedSamples = 0
    private var bound = false

    private var allocationFailed = false
    private var failedWidth = 0
    private var failedHeight = 0
    private var failedTargetSamples = 0

    private val invalidateAttachments: IntArray =
        if (needStencil) {
            intArrayOf(
                MsaaGlConst.GL_COLOR_ATTACHMENT0,
                MsaaGlConst.GL_DEPTH_ATTACHMENT,
                MsaaGlConst.GL_STENCIL_ATTACHMENT,
            )
        } else {
            intArrayOf(MsaaGlConst.GL_COLOR_ATTACHMENT0, MsaaGlConst.GL_DEPTH_ATTACHMENT)
        }

    /**
     * Resets handles for a fresh GL context (never deletes stale handles from a lost context) and queries surface
     * traits.
     */
    fun onSurfaceCreated() {
        fbo = 0
        colorRbo = 0
        depthRbo = 0
        allocatedWidth = 0
        allocatedHeight = 0
        allocatedSamples = 0
        requestedSamples = 0
        bound = false
        allocationFailed = false
        failedWidth = 0
        failedHeight = 0
        failedTargetSamples = 0

        gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
        val esMajor = MsaaFallbackPolicy.parseEsMajorVersion(gl.getString(MsaaGlConst.GL_VERSION))
        val windowSamples = gl.getInteger(MsaaGlConst.GL_SAMPLES).coerceAtLeast(0)
        val maxRenderbufferSize = gl.getInteger(MsaaGlConst.GL_MAX_RENDERBUFFER_SIZE).coerceAtLeast(0)
        val redBits = gl.getInteger(MsaaGlConst.GL_RED_BITS).coerceAtLeast(0)
        val greenBits = gl.getInteger(MsaaGlConst.GL_GREEN_BITS).coerceAtLeast(0)
        val blueBits = gl.getInteger(MsaaGlConst.GL_BLUE_BITS).coerceAtLeast(0)
        val alphaBits = gl.getInteger(MsaaGlConst.GL_ALPHA_BITS).coerceAtLeast(0)
        val depthBits = gl.getInteger(MsaaGlConst.GL_DEPTH_BITS).coerceAtLeast(0)
        val stencilBits = gl.getInteger(MsaaGlConst.GL_STENCIL_BITS).coerceAtLeast(0)
        val maxFboSamples = if (esMajor >= 3) gl.getInteger(MsaaGlConst.GL_MAX_SAMPLES).coerceAtLeast(0) else 0

        capabilities =
            GlSurfaceCapabilities(
                esMajorVersion = esMajor,
                windowSamples = windowSamples,
                maxFboSamples = maxFboSamples,
                maxRenderbufferSize = maxRenderbufferSize,
                redBits = redBits,
                greenBits = greenBits,
                blueBits = blueBits,
                alphaBits = alphaBits,
                depthBits = depthBits,
                stencilBits = stencilBits,
            )
        activeSamples = windowSamples
    }

    /**
     * Drops any stale-sized FBO immediately and defers reallocation until a frame actually draws with MSAA, keeping
     * transient resizes and backgrounded surfaces frugal.
     */
    fun onSurfaceChanged(width: Int, height: Int) {
        if (fbo != 0 && (allocatedWidth != width || allocatedHeight != height)) {
            destroy()
            activeSamples = capabilities.windowSamples
        }
        if (allocationFailed && (failedWidth != width || failedHeight != height)) {
            allocationFailed = false
        }
    }

    /** True when a non-bypassed frame at `(width, height)` would use the MSAA FBO fallback. */
    fun wouldUseFallback(width: Int, height: Int, targetSamples: Int, lowMemory: Boolean): Boolean {
        val want =
            MsaaFallbackPolicy.chooseSamples(
                caps = capabilities,
                width = width,
                height = height,
                targetSamples = targetSamples,
                needStencil = needStencil,
                lowMemory = lowMemory,
                maxPixels = maxPixels,
                maxBytes = maxBytes,
            )
        if (want < 2) return false
        return !(allocationFailed && failedWidth == width && failedHeight == height && failedTargetSamples == want)
    }

    /**
     * Binds either the multisampled FBO (returns `true`) or the default window framebuffer `0` (returns `false`).
     *
     * When [bypass] is true (e.g. during camera movement on non-HIGH tiers), renders directly to framebuffer `0`
     * without destroying an already-allocated FBO of the same size, avoiding reallocation stutter when motion stops.
     */
    fun beginFrame(
        width: Int,
        height: Int,
        targetSamples: Int,
        lowMemory: Boolean,
        bypass: Boolean = false,
    ): Boolean {
        bound = false
        val want =
            MsaaFallbackPolicy.chooseSamples(
                caps = capabilities,
                width = width,
                height = height,
                targetSamples = targetSamples,
                needStencil = needStencil,
                lowMemory = lowMemory,
                maxPixels = maxPixels,
                maxBytes = maxBytes,
            )
        if (want < 2) {
            if (fbo != 0) destroy()
            gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
            activeSamples = capabilities.windowSamples
            return false
        }
        if (bypass) {
            if (fbo != 0 && (allocatedWidth != width || allocatedHeight != height)) destroy()
            gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
            activeSamples = capabilities.windowSamples
            return false
        }
        if (fbo != 0 && allocatedWidth == width && allocatedHeight == height && requestedSamples == want) {
            gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, fbo)
            bound = true
            activeSamples = allocatedSamples
            return true
        }
        if (allocationFailed && failedWidth == width && failedHeight == height && failedTargetSamples == want) {
            gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
            activeSamples = capabilities.windowSamples
            return false
        }
        return allocateAndBind(width, height, want)
    }

    /**
     * Resolves the bound multisampled FBO into default framebuffer `0`, invalidates transient tile buffers, and
     * unbinds.
     */
    fun resolveAndUnbind() {
        if (!bound || fbo == 0) {
            bound = false
            gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
            return
        }
        gl.disableScissorTest()
        gl.colorMaskAll()
        gl.bindFramebuffer(MsaaGlConst.GL_READ_FRAMEBUFFER, fbo)
        gl.bindFramebuffer(MsaaGlConst.GL_DRAW_FRAMEBUFFER, 0)
        gl.blitColorFramebuffer(allocatedWidth, allocatedHeight)
        gl.invalidateReadFramebuffer(invalidateAttachments)
        gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
        bound = false
    }

    /** Restores default framebuffer `0` without blitting (used when a frame aborts due to an error). */
    fun unbindOnly() {
        gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
        bound = false
    }

    /** Releases FBO and renderbuffer allocations on the GL thread (shutdown, background, or memory trim). */
    fun release() {
        if (bound) {
            gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
            bound = false
        }
        destroy()
        activeSamples = capabilities.windowSamples
    }

    private fun allocateAndBind(width: Int, height: Int, want: Int): Boolean {
        destroy()
        val colorCandidates =
            MsaaFallbackPolicy.colorFormatCandidates(
                capabilities.redBits,
                capabilities.greenBits,
                capabilities.blueBits,
                capabilities.alphaBits,
            )
        val depthCandidates = MsaaFallbackPolicy.depthFormatCandidates(needStencil, capabilities.depthBits)
        val depthAttachment =
            if (needStencil) MsaaGlConst.GL_DEPTH_STENCIL_ATTACHMENT else MsaaGlConst.GL_DEPTH_ATTACHMENT
        val pixels = width.toLong() * height.toLong()

        for (samples in MsaaFallbackPolicy.sampleLadder(want)) {
            for (colorFmt in colorCandidates) {
                for (depthFmt in depthCandidates) {
                    val estBytes = pixels * MsaaFallbackPolicy.bytesPerSample(colorFmt, depthFmt).toLong() * samples
                    if (estBytes > maxBytes) continue
                    if (tryAllocateCandidate(width, height, samples, want, colorFmt, depthFmt, depthAttachment)) {
                        return true
                    }
                }
            }
        }

        allocationFailed = true
        failedWidth = width
        failedHeight = height
        failedTargetSamples = want
        gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
        activeSamples = capabilities.windowSamples
        return false
    }

    private fun tryAllocateCandidate(
        width: Int,
        height: Int,
        samples: Int,
        want: Int,
        colorFormat: Int,
        depthFormat: Int,
        depthAttachment: Int,
    ): Boolean {
        drainErrors()
        val candidateFbo = gl.genFramebuffer()
        val candidateColor = gl.genRenderbuffer()
        val candidateDepth = gl.genRenderbuffer()
        if (candidateFbo == 0 || candidateColor == 0 || candidateDepth == 0) {
            deleteHandles(candidateFbo, candidateColor, candidateDepth)
            return false
        }

        gl.bindRenderbuffer(candidateColor)
        gl.renderbufferStorageMultisample(samples, colorFormat, width, height)
        gl.bindRenderbuffer(candidateDepth)
        gl.renderbufferStorageMultisample(samples, depthFormat, width, height)
        gl.bindRenderbuffer(0)

        gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, candidateFbo)
        gl.framebufferRenderbuffer(MsaaGlConst.GL_COLOR_ATTACHMENT0, candidateColor)
        gl.framebufferRenderbuffer(depthAttachment, candidateDepth)
        val status = gl.checkFramebufferStatus()
        val allocErr = gl.getError()
        if (status != MsaaGlConst.GL_FRAMEBUFFER_COMPLETE || allocErr != MsaaGlConst.GL_NO_ERROR) {
            gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
            deleteHandles(candidateFbo, candidateColor, candidateDepth)
            return false
        }

        // Verify actual driver blit compatibility against the default window framebuffer before committing.
        gl.disableScissorTest()
        gl.colorMaskAll()
        gl.bindFramebuffer(MsaaGlConst.GL_READ_FRAMEBUFFER, candidateFbo)
        gl.bindFramebuffer(MsaaGlConst.GL_DRAW_FRAMEBUFFER, 0)
        gl.blitColorFramebuffer(1, 1)
        val blitErr = gl.getError()
        if (blitErr != MsaaGlConst.GL_NO_ERROR) {
            gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, 0)
            deleteHandles(candidateFbo, candidateColor, candidateDepth)
            return false
        }

        fbo = candidateFbo
        colorRbo = candidateColor
        depthRbo = candidateDepth
        allocatedWidth = width
        allocatedHeight = height
        allocatedSamples = samples
        requestedSamples = want
        allocationFailed = false

        gl.bindFramebuffer(MsaaGlConst.GL_FRAMEBUFFER, fbo)
        bound = true
        activeSamples = samples
        return true
    }

    private fun destroy() {
        deleteHandles(fbo, colorRbo, depthRbo)
        fbo = 0
        colorRbo = 0
        depthRbo = 0
        allocatedWidth = 0
        allocatedHeight = 0
        allocatedSamples = 0
        requestedSamples = 0
    }

    private fun deleteHandles(fboId: Int, colorId: Int, depthId: Int) {
        if (fboId != 0) gl.deleteFramebuffer(fboId)
        if (colorId != 0) gl.deleteRenderbuffer(colorId)
        if (depthId != 0) gl.deleteRenderbuffer(depthId)
    }

    private fun drainErrors() {
        repeat(MAX_ERROR_DRAIN) {
            if (gl.getError() == MsaaGlConst.GL_NO_ERROR) return
        }
    }

    private companion object {
        const val MAX_ERROR_DRAIN = 16
    }
}
