package app.omniroute.santiago.rendering

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MsaaFramebufferTest {

    // MARK: EGL context factory

    @Test
    fun contextFactoryTriesEs3FirstThenFallsBackToEs2() {
        assertEquals(listOf(3, 2), Es3FallbackContextFactory.preferredContextVersions().toList())

        val triedEs3 = mutableListOf<Int>()
        val es3 =
            Es3FallbackContextFactory.selectContext("NO_CTX") { v ->
                triedEs3 += v
                if (v == 3) "ES3_CTX" else "ES2_CTX"
            }
        assertEquals("ES3_CTX", es3)
        assertEquals(listOf(3), triedEs3)

        val triedFallback = mutableListOf<Int>()
        val es2 =
            Es3FallbackContextFactory.selectContext("NO_CTX") { v ->
                triedFallback += v
                if (v == 3) "NO_CTX" else "ES2_CTX"
            }
        assertEquals("ES2_CTX", es2)
        assertEquals(listOf(3, 2), triedFallback)

        val none = Es3FallbackContextFactory.selectContext("NO_CTX") { null }
        assertEquals("NO_CTX", none)
    }

    // MARK: Pure policy

    @Test
    fun policyParsesEsVersionsAndGatesCapabilities() {
        assertEquals(3, MsaaFallbackPolicy.parseEsMajorVersion("OpenGL ES 3.2 v1.r38p1"))
        assertEquals(3, MsaaFallbackPolicy.parseEsMajorVersion("OpenGL ES 3.0 SwiftShader 4.1"))
        assertEquals(2, MsaaFallbackPolicy.parseEsMajorVersion("OpenGL ES 2.0"))
        assertEquals(0, MsaaFallbackPolicy.parseEsMajorVersion("OpenGL ES-CM 1.1"))
        assertEquals(0, MsaaFallbackPolicy.parseEsMajorVersion(""))
        assertEquals(0, MsaaFallbackPolicy.parseEsMajorVersion(null))

        val es3NoMsaa = caps(esMajor = 3, windowSamples = 0, maxFboSamples = 4)
        // Standard 1080x2400 FHD+ fits 4x MSAA within 96 MiB and 4.0 MP caps.
        assertEquals(
            4,
            MsaaFallbackPolicy.chooseSamples(
                es3NoMsaa,
                1080,
                2400,
                targetSamples = 4,
                needStencil = false,
                lowMemory = false,
            ),
        )
        // Window already multisampled -> never take slow offscreen FBO path.
        assertEquals(
            0,
            MsaaFallbackPolicy.chooseSamples(
                es3NoMsaa.copy(windowSamples = 4),
                1080,
                2400,
                targetSamples = 4,
                needStencil = false,
                lowMemory = false,
            ),
        )
        assertEquals(
            0,
            MsaaFallbackPolicy.chooseSamples(
                es3NoMsaa.copy(windowSamples = 2),
                1080,
                2400,
                targetSamples = 4,
                needStencil = false,
                lowMemory = false,
            ),
        )
        // ES 2.0 context -> disabled.
        assertEquals(
            0,
            MsaaFallbackPolicy.chooseSamples(
                caps(esMajor = 2, windowSamples = 0, maxFboSamples = 0),
                1080,
                2400,
                targetSamples = 4,
                needStencil = false,
                lowMemory = false,
            ),
        )
        // Low memory -> disabled.
        assertEquals(
            0,
            MsaaFallbackPolicy.chooseSamples(
                es3NoMsaa,
                1080,
                2400,
                targetSamples = 4,
                needStencil = false,
                lowMemory = true,
            ),
        )
        // Degenerate or oversize renderbuffer dimensions -> disabled.
        assertEquals(
            0,
            MsaaFallbackPolicy.chooseSamples(
                es3NoMsaa,
                1,
                2400,
                targetSamples = 4,
                needStencil = false,
                lowMemory = false,
            ),
        )
        assertEquals(
            0,
            MsaaFallbackPolicy.chooseSamples(
                es3NoMsaa.copy(maxRenderbufferSize = 2048),
                1080,
                2400,
                targetSamples = 4,
                needStencil = false,
                lowMemory = false,
            ),
        )
    }

    @Test
    fun policyBoundsMemoryAndSkipsHugePixelCounts() {
        val es3 = caps(esMajor = 3, windowSamples = 0, maxFboSamples = 4)
        // 1280x2856 (~3.66 MP): 4x @ 8 B/sample is ~117 MB (> 96 MiB), so policy steps down to 2x (~58.5 MB) while
        // preserving D24.
        assertEquals(
            2,
            MsaaFallbackPolicy.chooseSamples(
                es3,
                1280,
                2856,
                targetSamples = 4,
                needStencil = false,
                lowMemory = false,
            ),
        )
        // QHD+ 1440x3120 (~4.49 MP) and 4K 3840x2160 (~8.29 MP) exceed MAX_FALLBACK_PIXELS (4.0 MP) -> skipped.
        assertEquals(
            0,
            MsaaFallbackPolicy.chooseSamples(
                es3,
                1440,
                3120,
                targetSamples = 4,
                needStencil = false,
                lowMemory = false,
            ),
        )
        assertEquals(
            0,
            MsaaFallbackPolicy.chooseSamples(
                es3,
                3840,
                2160,
                targetSamples = 4,
                needStencil = false,
                lowMemory = false,
            ),
        )
        // Tight custom memory cap rejects even 2x when it would exceed budget.
        assertEquals(
            0,
            MsaaFallbackPolicy.chooseSamples(
                es3,
                1080,
                2400,
                targetSamples = 4,
                needStencil = false,
                lowMemory = false,
                maxBytes = 16L shl 20,
            ),
        )
    }

    @Test
    fun policyMatchesFormatsAndMotionBypassRules() {
        assertEquals(listOf(MsaaGlConst.GL_RGBA8), MsaaFallbackPolicy.colorFormatCandidates(8, 8, 8, 8))
        assertEquals(
            listOf(MsaaGlConst.GL_RGB8, MsaaGlConst.GL_RGBA8),
            MsaaFallbackPolicy.colorFormatCandidates(8, 8, 8, 0),
        )
        assertEquals(listOf(MsaaGlConst.GL_RGB565), MsaaFallbackPolicy.colorFormatCandidates(5, 6, 5, 0))
        assertTrue(MsaaFallbackPolicy.colorFormatCandidates(10, 10, 10, 2).isEmpty())
        assertTrue(MsaaFallbackPolicy.colorFormatCandidates(0, 0, 0, 0).isEmpty())

        assertEquals(
            listOf(MsaaGlConst.GL_DEPTH24_STENCIL8),
            MsaaFallbackPolicy.depthFormatCandidates(needStencil = true, windowDepthBits = 24),
        )
        assertEquals(
            listOf(MsaaGlConst.GL_DEPTH_COMPONENT24, MsaaGlConst.GL_DEPTH_COMPONENT16),
            MsaaFallbackPolicy.depthFormatCandidates(needStencil = false, windowDepthBits = 24),
        )
        assertEquals(
            listOf(MsaaGlConst.GL_DEPTH_COMPONENT16),
            MsaaFallbackPolicy.depthFormatCandidates(needStencil = false, windowDepthBits = 16),
        )

        // Unknown/HDR window format disables fallback cleanly.
        val hdr = caps(esMajor = 3, windowSamples = 0, maxFboSamples = 4, r = 10, g = 10, b = 10, a = 2)
        assertEquals(0, MsaaFallbackPolicy.chooseSamples(hdr, 1080, 2400, 4, needStencil = false, lowMemory = false))

        // Motion bypass applies only while moving on non-HIGH tiers.
        assertTrue(MsaaFallbackPolicy.shouldBypassForMotion(moving = true, highTier = false))
        assertFalse(MsaaFallbackPolicy.shouldBypassForMotion(moving = true, highTier = true))
        assertFalse(MsaaFallbackPolicy.shouldBypassForMotion(moving = false, highTier = false))
    }

    // MARK: MsaaFramebuffer GL state machine

    @Test
    fun framebufferSkipsAllocationOnHardwareMsaaAndEs2() {
        val hwMsaaGl = FakeMsaaGlApi(version = "OpenGL ES 3.2", windowSamples = 4, maxFboSamples = 4)
        val hwFbo = MsaaFramebuffer(needStencil = false, gl = hwMsaaGl)
        hwFbo.onSurfaceCreated()
        hwFbo.onSurfaceChanged(1080, 2400)
        assertFalse(hwFbo.wouldUseFallback(1080, 2400, targetSamples = 4, lowMemory = false))
        assertFalse(hwFbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false))
        assertEquals(4, hwFbo.activeSamples)
        assertFalse(hwFbo.isAllocated)
        assertEquals(0, hwMsaaGl.fboAllocCount)
        assertEquals(0, hwMsaaGl.blitCalls.size)

        val es2Gl = FakeMsaaGlApi(version = "OpenGL ES 2.0", windowSamples = 0, maxFboSamples = 4)
        val es2Fbo = MsaaFramebuffer(needStencil = false, gl = es2Gl)
        es2Fbo.onSurfaceCreated()
        assertFalse(es2Gl.queriedMaxSamples)
        assertFalse(es2Fbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false))
        assertEquals(0, es2Fbo.activeSamples)
        assertEquals(0, es2Gl.fboAllocCount)
    }

    @Test
    fun framebufferAllocatesLazilyReusesWithoutStutterAndBindsCorrectly() {
        val gl =
            FakeMsaaGlApi(
                version = "OpenGL ES 3.0",
                windowSamples = 0,
                maxFboSamples = 4,
                alphaBits = 8,
                depthBits = 24,
            )
        val fbo = MsaaFramebuffer(needStencil = false, gl = gl)
        fbo.onSurfaceCreated()
        fbo.onSurfaceChanged(1080, 2400)
        // Lazy allocation: no GPU storage allocated before first draw.
        assertFalse(fbo.isAllocated)
        assertEquals(0, gl.fboAllocCount)

        // First frame allocates once, runs 1x1 probe blit, and leaves FBO bound.
        assertTrue(fbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false))
        assertTrue(fbo.isBound)
        assertEquals(4, fbo.activeSamples)
        assertEquals(1, gl.fboAllocCount)
        assertEquals(MsaaGlConst.GL_RGBA8, gl.lastColorFormat)
        assertEquals(MsaaGlConst.GL_DEPTH_COMPONENT24, gl.lastDepthFormat)
        assertEquals(MsaaGlConst.GL_DEPTH_ATTACHMENT, gl.lastDepthAttachment)
        assertTrue(gl.boundDrawFbo > 0 && gl.boundReadFbo == gl.boundDrawFbo)
        assertEquals(listOf(1 to 1), gl.blitCalls)

        // Resolve blits full surface, invalidates color+depth (no stencil), and restores framebuffer 0.
        fbo.resolveAndUnbind()
        assertFalse(fbo.isBound)
        assertEquals(0, gl.boundDrawFbo)
        assertEquals(0, gl.boundReadFbo)
        assertEquals(listOf(1 to 1, 1080 to 2400), gl.blitCalls)
        assertEquals(listOf(MsaaGlConst.GL_COLOR_ATTACHMENT0, MsaaGlConst.GL_DEPTH_ATTACHMENT), gl.lastInvalidated)
        assertTrue(gl.scissorDisabledBeforeBlit)
        assertTrue(gl.colorMaskResetBeforeBlit)

        // Second frame reuses cached FBO with zero reallocations.
        assertTrue(fbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false))
        assertEquals(1, gl.fboAllocCount)
        fbo.resolveAndUnbind()
        assertEquals(0, gl.boundDrawFbo)
    }

    @Test
    fun stencilFramebufferUsesDepth24Stencil8AndInvalidatesStencil() {
        val gl =
            FakeMsaaGlApi(
                version = "OpenGL ES 3.0",
                windowSamples = 0,
                maxFboSamples = 4,
                alphaBits = 8,
                depthBits = 24,
            )
        val fbo = MsaaFramebuffer(needStencil = true, gl = gl)
        fbo.onSurfaceCreated()
        assertTrue(fbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false))
        assertEquals(MsaaGlConst.GL_DEPTH24_STENCIL8, gl.lastDepthFormat)
        assertEquals(MsaaGlConst.GL_DEPTH_STENCIL_ATTACHMENT, gl.lastDepthAttachment)
        fbo.resolveAndUnbind()
        assertEquals(
            listOf(
                MsaaGlConst.GL_COLOR_ATTACHMENT0,
                MsaaGlConst.GL_DEPTH_ATTACHMENT,
                MsaaGlConst.GL_STENCIL_ATTACHMENT,
            ),
            gl.lastInvalidated,
        )
    }

    @Test
    fun opaqueWindowFallsBackFromRgb8ToRgba8WhenProbeBlitRejectsRgb8() {
        val gl =
            FakeMsaaGlApi(
                version = "OpenGL ES 3.0",
                windowSamples = 0,
                maxFboSamples = 4,
                alphaBits = 0,
                depthBits = 24,
                rejectBlitColorFormats = setOf(MsaaGlConst.GL_RGB8),
            )
        val fbo = MsaaFramebuffer(needStencil = false, gl = gl)
        fbo.onSurfaceCreated()
        assertTrue(fbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false))
        // Tried GL_RGB8 first (deleted cleanly), then succeeded with GL_RGBA8.
        assertEquals(MsaaGlConst.GL_RGBA8, gl.lastColorFormat)
        assertEquals(1, gl.liveFbos.size)
        assertEquals(2, gl.liveRbos.size)
        fbo.resolveAndUnbind()
        assertEquals(0, gl.boundDrawFbo)
    }

    @Test
    fun allocationStepsDownSamplesAndLatchesTotalFailureWithoutStutter() {
        val stepDownGl =
            FakeMsaaGlApi(
                version = "OpenGL ES 3.0",
                windowSamples = 0,
                maxFboSamples = 4,
                rejectStorageSamples = setOf(4),
            )
        val stepDownFbo = MsaaFramebuffer(needStencil = false, gl = stepDownGl)
        stepDownFbo.onSurfaceCreated()
        assertTrue(stepDownFbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false))
        assertEquals(2, stepDownFbo.activeSamples)
        val allocsAfterStepDown = stepDownGl.fboAllocCount
        stepDownFbo.resolveAndUnbind()
        // Subsequent frames requesting target=4 reuse the stepped-down 2x FBO without retrying 4x.
        assertTrue(stepDownFbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false))
        assertEquals(allocsAfterStepDown, stepDownGl.fboAllocCount)
        assertEquals(2, stepDownFbo.activeSamples)
        stepDownFbo.resolveAndUnbind()

        // Total driver failure latches per surface size so subsequent frames do zero allocation attempts.
        val failGl =
            FakeMsaaGlApi(
                version = "OpenGL ES 3.0",
                windowSamples = 0,
                maxFboSamples = 4,
                rejectBlitColorFormats = setOf(MsaaGlConst.GL_RGBA8, MsaaGlConst.GL_RGB8),
            )
        val failFbo = MsaaFramebuffer(needStencil = false, gl = failGl)
        failFbo.onSurfaceCreated()
        assertFalse(failFbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false))
        assertTrue(failGl.liveFbos.isEmpty())
        assertTrue(failGl.liveRbos.isEmpty())
        assertEquals(0, failGl.boundDrawFbo)
        val attemptsAfterFail = failGl.fboAllocCount
        assertFalse(failFbo.wouldUseFallback(1080, 2400, targetSamples = 4, lowMemory = false))
        assertFalse(failFbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false))
        assertEquals(attemptsAfterFail, failGl.fboAllocCount)
    }

    @Test
    fun motionBypassPreservesCachedFboAndReleasesOnLowMemoryResizeOrTrim() {
        val gl = FakeMsaaGlApi(version = "OpenGL ES 3.0", windowSamples = 0, maxFboSamples = 4)
        val fbo = MsaaFramebuffer(needStencil = false, gl = gl)
        fbo.onSurfaceCreated()

        // Settled frame allocates once.
        assertTrue(fbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false, bypass = false))
        fbo.resolveAndUnbind()
        assertEquals(1, gl.fboAllocCount)
        assertEquals(1, gl.liveFbos.size)

        // Moving frames bypass FBO (render directly to 0, no blit) WITHOUT destroying the cached FBO.
        val blitsBeforeMove = gl.blitCalls.size
        assertFalse(fbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false, bypass = true))
        assertEquals(0, gl.boundDrawFbo)
        assertTrue(fbo.isAllocated)
        assertEquals(1, gl.liveFbos.size)
        assertEquals(blitsBeforeMove, gl.blitCalls.size)

        // Settled again -> rebinds same cached FBO with zero reallocation stutter.
        assertTrue(fbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false, bypass = false))
        assertEquals(1, gl.fboAllocCount)
        fbo.resolveAndUnbind()

        // Error abort unbinds cleanly without blitting.
        assertTrue(fbo.beginFrame(1080, 2400, targetSamples = 4, lowMemory = false, bypass = false))
        val blitsBeforeAbort = gl.blitCalls.size
        fbo.unbindOnly()
        assertFalse(fbo.isBound)
        assertEquals(0, gl.boundDrawFbo)
        assertEquals(blitsBeforeAbort, gl.blitCalls.size)

        // Resize frees stale FBO immediately without eager reallocation.
        fbo.onSurfaceChanged(2400, 1080)
        assertFalse(fbo.isAllocated)
        assertTrue(gl.liveFbos.isEmpty())
        assertTrue(gl.liveRbos.isEmpty())

        // Reallocate at new size, then memory pressure frees immediately.
        assertTrue(fbo.beginFrame(2400, 1080, targetSamples = 4, lowMemory = false))
        fbo.resolveAndUnbind()
        assertEquals(1, gl.liveFbos.size)
        assertFalse(fbo.beginFrame(2400, 1080, targetSamples = 4, lowMemory = true))
        assertFalse(fbo.isAllocated)
        assertTrue(gl.liveFbos.isEmpty())
        assertTrue(gl.liveRbos.isEmpty())

        // Background trim / release frees handles; context loss resets without deleting stale IDs.
        assertTrue(fbo.beginFrame(2400, 1080, targetSamples = 4, lowMemory = false))
        fbo.resolveAndUnbind()
        fbo.release()
        assertFalse(fbo.isAllocated)
        assertTrue(gl.liveFbos.isEmpty())

        assertTrue(fbo.beginFrame(2400, 1080, targetSamples = 4, lowMemory = false))
        fbo.resolveAndUnbind()
        val deletesBeforeContextLoss = gl.fboDeleteCount
        fbo.onSurfaceCreated()
        assertFalse(fbo.isAllocated)
        assertEquals(deletesBeforeContextLoss, gl.fboDeleteCount)
    }

    private fun caps(
        esMajor: Int = 3,
        windowSamples: Int = 0,
        maxFboSamples: Int = 4,
        maxRboSize: Int = 4096,
        r: Int = 8,
        g: Int = 8,
        b: Int = 8,
        a: Int = 8,
        depth: Int = 24,
        stencil: Int = 0,
    ) =
        GlSurfaceCapabilities(
            esMajorVersion = esMajor,
            windowSamples = windowSamples,
            maxFboSamples = maxFboSamples,
            maxRenderbufferSize = maxRboSize,
            redBits = r,
            greenBits = g,
            blueBits = b,
            alphaBits = a,
            depthBits = depth,
            stencilBits = stencil,
        )

    private class FakeMsaaGlApi(
        private val version: String = "OpenGL ES 3.0",
        private val windowSamples: Int = 0,
        private val maxFboSamples: Int = 4,
        private val maxRenderbufferSize: Int = 4096,
        private val redBits: Int = 8,
        private val greenBits: Int = 8,
        private val blueBits: Int = 8,
        private val alphaBits: Int = 8,
        private val depthBits: Int = 24,
        private val stencilBits: Int = 0,
        private val rejectStorageSamples: Set<Int> = emptySet(),
        private val rejectBlitColorFormats: Set<Int> = emptySet(),
    ) : MsaaGlApi {
        private var nextFbo = 1
        private var nextRbo = 1
        private var error = MsaaGlConst.GL_NO_ERROR
        private var boundRbo = 0
        private val rboFormats = HashMap<Int, Int>()
        private val fboColorFormats = HashMap<Int, Int>()

        val liveFbos = LinkedHashSet<Int>()
        val liveRbos = LinkedHashSet<Int>()
        val blitCalls = mutableListOf<Pair<Int, Int>>()
        var fboAllocCount = 0
        var fboDeleteCount = 0
        var boundReadFbo = 0
        var boundDrawFbo = 0
        var queriedMaxSamples = false
        var lastColorFormat = 0
        var lastDepthFormat = 0
        var lastDepthAttachment = 0
        var lastInvalidated: List<Int> = emptyList()
        var scissorDisabledBeforeBlit = false
        var colorMaskResetBeforeBlit = false
        private var scissorDisabled = false
        private var colorMaskReset = false

        override fun getString(name: Int): String? = if (name == MsaaGlConst.GL_VERSION) version else null

        override fun getInteger(name: Int): Int =
            when (name) {
                MsaaGlConst.GL_SAMPLES -> windowSamples
                MsaaGlConst.GL_MAX_SAMPLES -> {
                    queriedMaxSamples = true
                    maxFboSamples
                }
                MsaaGlConst.GL_MAX_RENDERBUFFER_SIZE -> maxRenderbufferSize
                MsaaGlConst.GL_RED_BITS -> redBits
                MsaaGlConst.GL_GREEN_BITS -> greenBits
                MsaaGlConst.GL_BLUE_BITS -> blueBits
                MsaaGlConst.GL_ALPHA_BITS -> alphaBits
                MsaaGlConst.GL_DEPTH_BITS -> depthBits
                MsaaGlConst.GL_STENCIL_BITS -> stencilBits
                else -> 0
            }

        override fun getError(): Int {
            val e = error
            error = MsaaGlConst.GL_NO_ERROR
            return e
        }

        override fun genFramebuffer(): Int {
            val id = nextFbo++
            fboAllocCount++
            liveFbos += id
            return id
        }

        override fun genRenderbuffer(): Int {
            val id = nextRbo++
            liveRbos += id
            return id
        }

        override fun deleteFramebuffer(id: Int) {
            liveFbos -= id
            fboColorFormats -= id
            fboDeleteCount++
        }

        override fun deleteRenderbuffer(id: Int) {
            liveRbos -= id
            rboFormats -= id
        }

        override fun bindFramebuffer(target: Int, id: Int) {
            when (target) {
                MsaaGlConst.GL_FRAMEBUFFER -> {
                    boundReadFbo = id
                    boundDrawFbo = id
                }
                MsaaGlConst.GL_READ_FRAMEBUFFER -> boundReadFbo = id
                MsaaGlConst.GL_DRAW_FRAMEBUFFER -> boundDrawFbo = id
            }
        }

        override fun bindRenderbuffer(id: Int) {
            boundRbo = id
        }

        override fun renderbufferStorageMultisample(samples: Int, internalFormat: Int, width: Int, height: Int) {
            if (samples in rejectStorageSamples) {
                error = 0x0505 // GL_OUT_OF_MEMORY
                return
            }
            rboFormats[boundRbo] = internalFormat
        }

        override fun framebufferRenderbuffer(attachment: Int, renderbuffer: Int) {
            val fmt = rboFormats[renderbuffer] ?: 0
            if (attachment == MsaaGlConst.GL_COLOR_ATTACHMENT0) {
                fboColorFormats[boundDrawFbo] = fmt
                lastColorFormat = fmt
            } else {
                lastDepthAttachment = attachment
                lastDepthFormat = fmt
            }
        }

        override fun checkFramebufferStatus(): Int = MsaaGlConst.GL_FRAMEBUFFER_COMPLETE

        override fun disableScissorTest() {
            scissorDisabled = true
        }

        override fun colorMaskAll() {
            colorMaskReset = true
        }

        override fun blitColorFramebuffer(width: Int, height: Int) {
            scissorDisabledBeforeBlit = scissorDisabled
            colorMaskResetBeforeBlit = colorMaskReset
            val fmt = fboColorFormats[boundReadFbo] ?: 0
            if (fmt in rejectBlitColorFormats) {
                error = 0x0502 // GL_INVALID_OPERATION
                return
            }
            blitCalls += width to height
        }

        override fun invalidateReadFramebuffer(attachments: IntArray) {
            lastInvalidated = attachments.toList()
        }
    }
}
