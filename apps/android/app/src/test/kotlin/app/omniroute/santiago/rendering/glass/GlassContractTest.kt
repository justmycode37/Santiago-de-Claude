package app.omniroute.santiago.rendering.glass

import app.omniroute.santiago.rendering.MapLayerFrame
import app.omniroute.santiago.rendering.MapLayerRenderer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GlassContractTest {
    @Test
    fun aRegionIsOpaqueAndUnpressedByDefault() {
        val r = GlassRegion(1f, 2f, 3f, 4f, 1.5f, 2.75f, GlassKind.PILL)
        assertEquals(1f, r.alpha, 0f)
        assertEquals(0f, r.press, 0f)
        assertEquals(0.5f, r.focusX, 0f)
        assertEquals(0.5f, r.focusY, 0f)
        assertEquals(listOf(GlassKind.BAR, GlassKind.CARD, GlassKind.PILL), GlassKind.values().toList())
    }

    @Test
    fun theSignalReportsOncePerChange() {
        val seen = ArrayList<Boolean>()
        val signal = GlassLiveSignal { seen.add(it) }
        assertTrue(signal.report(false)) // the first value always goes out
        assertFalse(signal.report(false))
        assertTrue(signal.report(true))
        assertFalse(signal.report(true))
        assertTrue(signal.live)
        assertTrue(signal.report(false))
        assertEquals(listOf(false, true, false), seen)
    }

    @Test
    fun aThrowingCallbackStaysInside() {
        val signal = GlassLiveSignal { throw IllegalStateException("ui gone") }
        signal.report(true)
        signal.report(false)
        assertEquals(2, signal.callbackFailures)
    }

    @Test
    fun noRegionsMeansNoWorkAndNoCallback() {
        var calls = 0
        val seen = ArrayList<Boolean>()
        val renderer: MapLayerRenderer =
            GlassRenderer(
                {
                    calls++
                    emptyList()
                },
                { seen.add(it) },
            )
        renderer.contextCreated()
        repeat(3) { renderer.render(MapLayerFrame()) }
        assertEquals(3, calls)
        assertTrue(seen.isEmpty())
        renderer.contextLost()
        assertEquals(listOf(false), seen)
    }

    @Test
    fun aGlFailureNeverLeavesTheRendererAndFallsBackOnce() {
        // On the plain JVM every GL call throws, as a broken driver might: the renderer must swallow it.
        var calls = 0
        val seen = ArrayList<Boolean>()
        val region = GlassRegion(10f, 10f, 200f, 100f, 50f, 2f, GlassKind.BAR)
        val renderer =
            GlassRenderer(
                {
                    calls++
                    listOf(region)
                },
                { seen.add(it) },
            )
        renderer.contextCreated()
        renderer.render(MapLayerFrame())
        renderer.render(MapLayerFrame())
        assertEquals(listOf(false), seen)
        assertEquals(1, calls) // disabled after the failure: no more work this context
        // A new context tries again.
        renderer.contextCreated()
        renderer.render(MapLayerFrame())
        assertEquals(2, calls)
        assertEquals(listOf(false), seen)
        renderer.contextDestroyed()
        assertEquals(listOf(false), seen)
    }

    @Test
    fun everyFrameThatReadRegionsSaysWhatItDrew() {
        val drawn = ArrayList<Long>()
        var failures = 0
        var list = emptyList<GlassRegion>()
        val renderer = GlassRenderer({ list }, {}, onDrawn = { drawn.add(it) }, onFailure = { failures++ })
        renderer.contextCreated()
        // No regions: no GL, and nothing drawn (a surface back after this frame waits for GL again).
        renderer.render(MapLayerFrame())
        assertEquals(listOf(0L), drawn)
        // On the plain JVM every GL call throws: the frame draws nothing, says so after it, and fails once.
        list = listOf(GlassRegion(10f, 10f, 200f, 100f, 50f, 2f, GlassKind.BAR))
        renderer.render(MapLayerFrame())
        assertEquals(listOf(0L, 0L), drawn)
        assertEquals(1, failures)
        // Disabled: no read, so no report, and the failure is not told again.
        renderer.render(MapLayerFrame())
        assertEquals(2, drawn.size)
        assertEquals(1, failures)
        // A normal teardown is not a failure.
        renderer.contextLost()
        renderer.contextCreated()
        renderer.contextDestroyed()
        assertEquals(1, failures)
    }

    @Test
    fun aThrowingCallbackNeverLeavesTheRenderThread() {
        val renderer = GlassRenderer({ emptyList() }, {}, onDrawn = { throw IllegalStateException("main gone") })
        renderer.contextCreated()
        renderer.render(MapLayerFrame())
        val failing =
            GlassRenderer(
                { listOf(GlassRegion(10f, 10f, 200f, 100f, 50f, 2f, GlassKind.BAR)) },
                {},
                onFailure = { throw IllegalStateException("main gone") },
            )
        failing.contextCreated()
        failing.render(MapLayerFrame())
        failing.trim()
        failing.render(MapLayerFrame())
    }

    @Test
    fun theCaptureMatchesAMultisampledFramebufferOrGivesUp() {
        val rgba8 = 0x8058
        val rgb8 = 0x8051
        val rgb565 = 0x8D62
        // Single-sampled: the copy converts, RGBA8 always works.
        assertEquals(listOf(rgba8), glassCaptureFormats(false, 5, 6, 5, 0).toList())
        // Multisampled: only the identical format resolves.
        assertEquals(listOf(rgba8), glassCaptureFormats(true, 8, 8, 8, 8).toList())
        assertEquals(listOf(rgb8, rgba8), glassCaptureFormats(true, 8, 8, 8, 0).toList())
        assertEquals(listOf(rgb565), glassCaptureFormats(true, 5, 6, 5, 0).toList())
        // Anything else (10-bit, float, unknown): no glass rather than garbage.
        assertTrue(glassCaptureFormats(true, 10, 10, 10, 2).isEmpty())
        assertTrue(glassCaptureFormats(true, 16, 16, 16, 16).isEmpty())
    }

    @Test
    fun theShaderToningMatchesTheCpuNearBlack() {
        val f = GlassShaders.COMPOSITE_FRAGMENT
        // The gain is the limit's own factor: 1 below the knee, as GlassOptics.limitGain, not limit(l) / max(l, eps).
        assertTrue(f.contains("float limitGain(float l, float cap, float knee)"))
        assertTrue(f.contains("float gain = limitGain(lm, uTone.y, uTone.z);"))
        assertTrue(f.contains("float gain = limitGain(im, 1.0 - uTone.y, uTone.z);"))
        assertFalse(f.contains("/ max(lm, 1e-4)"))
        assertFalse(f.contains("/ max(im, 1e-4)"))
        // Colour is clamped before it is premultiplied by coverage and fade.
        assertTrue(f.indexOf("acc = clamp(acc + dither, 0.0, 1.0);") in 0 until f.indexOf("outc = vec4(acc * cov"))
        for (lum in floatArrayOf(0f, 1e-6f, 5e-5f, 9e-5f)) {
            assertEquals(
                1f,
                GlassOptics.limitGain(lum, GlassMaterial.DARK_BAR.lumLimit, GlassMaterial.DARK_BAR.lumKnee),
                0f,
            )
        }
    }

    @Test
    fun aThrowingSnapshotIsAFailureToo() {
        val seen = ArrayList<Boolean>()
        val renderer = GlassRenderer({ throw ConcurrentModificationException() }, { seen.add(it) })
        renderer.contextCreated()
        renderer.render(MapLayerFrame())
        assertEquals(listOf(false), seen)
    }

    @Test
    fun theShadersDeclareEveryUniformTheRendererLooksUp() {
        val composite = GlassShaders.VERTEX + GlassShaders.COMPOSITE_FRAGMENT
        val shadow = GlassShaders.RING_VERTEX + GlassShaders.SHADOW_FRAGMENT
        val blur = GlassShaders.BLUR_VERTEX + GlassShaders.BLUR_FRAGMENT
        assertTrue(
            GlassShaders.COMPOSITE_FRAGMENT.contains(
                "uniform vec4 ${GlassShaders.COMPOSITE_DATA}[${GlassPlan.COMPOSITE}];",
            ),
        )
        assertTrue(
            GlassShaders.SHADOW_FRAGMENT.contains(
                "uniform vec4 ${GlassShaders.COMPOSITE_DATA}[${GlassPlan.COMPOSITE}];",
            ),
        )
        assertTrue(GlassShaders.VERTEX.contains("uniform vec4 ${GlassShaders.QUAD_UNIFORM};"))
        assertTrue(GlassShaders.RING_VERTEX.contains("uniform vec4 ${GlassShaders.RING_OUTER};"))
        assertTrue(GlassShaders.RING_VERTEX.contains("uniform vec4 ${GlassShaders.RING_INNER};"))
        assertTrue(GlassShaders.SHADOW_FRAGMENT.contains("uniform vec4 uView;"))
        for ((idx, name) in GlassShaders.COMPOSITE_VECTORS.withIndex()) {
            if (idx == GlassPlan.V_QUAD) {
                assertTrue(name, GlassShaders.VERTEX.contains("uniform vec4 $name;"))
            } else {
                assertTrue(
                    name,
                    Regex("#define\\s+$name\\s+${GlassShaders.COMPOSITE_DATA}\\[$idx\\]")
                        .containsMatchIn(GlassShaders.COMPOSITE_FRAGMENT),
                )
            }
        }
        for (name in GlassShaders.COMPOSITE_OTHERS) assertTrue(
            name,
            Regex("uniform (?:(?:lowp|mediump|highp) )?\\w+ $name;").containsMatchIn(composite),
        )
        assertTrue(GlassShaders.BLUR_VERTEX.contains("uniform vec4 ${GlassShaders.BLUR_PASS}[${GlassPlan.BLUR}];"))
        assertTrue(GlassShaders.BLUR_FRAGMENT.contains("uniform vec4 ${GlassShaders.BLUR_PASS}[${GlassPlan.BLUR}];"))
        for ((idx, name) in GlassShaders.BLUR_VECTORS.withIndex()) {
            if (idx == GlassPlan.P_QUAD) {
                assertTrue(name, GlassShaders.BLUR_VERTEX.contains("${GlassShaders.BLUR_PASS}[$idx]"))
            } else {
                assertTrue(
                    name,
                    Regex("#define\\s+$name\\s+${GlassShaders.BLUR_PASS}\\[$idx\\]")
                        .containsMatchIn(GlassShaders.BLUR_FRAGMENT),
                )
            }
        }
        for (name in GlassShaders.BLUR_OTHERS) assertTrue(
            name,
            Regex("uniform (?:(?:lowp|mediump|highp) )?\\w+ $name[;\\[]").containsMatchIn(blur),
        )
        // ES 3.00 defaults sampler2D to lowp; linear sRGB8_ALPHA8 blur reads need mediump to avoid dark-tone banding.
        assertTrue(Regex("uniform mediump sampler2D uSrc;").containsMatchIn(GlassShaders.BLUR_FRAGMENT))
        assertTrue(Regex("uniform mediump sampler2D uBlurred;").containsMatchIn(GlassShaders.COMPOSITE_FRAGMENT))
        assertFalse(Regex("uniform lowp sampler2D uSrc;").containsMatchIn(GlassShaders.BLUR_FRAGMENT))
        assertFalse(Regex("uniform lowp sampler2D uBlurred;").containsMatchIn(GlassShaders.COMPOSITE_FRAGMENT))
        assertFalse(shadow.contains("sampler2D"))
        assertTrue(GlassShaders.BLUR_FRAGMENT.contains("uTap[${GlassBlur.MAX_PAIRS}]"))
        val pre = GlassShaders.VERTEX + GlassShaders.PRE_FRAGMENT
        assertTrue(Regex("uniform vec4 uQuad;").containsMatchIn(pre))
        assertTrue(Regex("uniform ivec4 uBox;").containsMatchIn(pre))
        for (name in GlassShaders.PRE_OTHERS) assertTrue(name, Regex("uniform \\w+ $name;").containsMatchIn(pre))
        assertEquals(listOf("uQuad", "uBox"), GlassShaders.PRE_VECTORS)
        // The pre-downsample reads exact texels, decodes each, and stays inside the captured box.
        assertTrue(
            GlassShaders.PRE_FRAGMENT.contains(
                "linear(texelFetch(uSrc, clamp(base + ivec2(x, y), uBox.xy, uBox.zw), 0).rgb)",
            ),
        )
        // Shadow and surface partition exact gl_FragCoord pixels cleanly at d == 0.5; shadow needs no boxNormal.
        val comp = GlassShaders.COMPOSITE_FRAGMENT
        assertTrue(comp.contains("float d = sdDist(p - vec2(0.0, off), b, r);"))
        assertTrue(comp.indexOf("if (d >= 0.5) discard;") in 0 until comp.indexOf("vec2 n = boxNormal("))
        assertTrue(GlassShaders.SHADOW_FRAGMENT.contains("if (d < 0.5) discard;"))
        assertTrue(GlassShaders.SHADOW_FRAGMENT.contains("if (d >= 3.5 * s) return 0.0;"))
        assertFalse(GlassShaders.SHADOW_FRAGMENT.contains("boxNormal("))
        assertEquals(GlassPlan.SHADOW_TAIL_SIGMAS, 3.5f, 0f)
        // A centre-less (half-phase) lane reads no centre texel.
        assertTrue(GlassShaders.BLUR_FRAGMENT.contains("uCenter > 0.0 ?"))
        for (source in
            listOf(
                GlassShaders.VERTEX,
                GlassShaders.RING_VERTEX,
                GlassShaders.BLUR_VERTEX,
                GlassShaders.SHADOW_FRAGMENT,
                GlassShaders.BLUR_FRAGMENT,
                GlassShaders.COMPOSITE_FRAGMENT,
                GlassShaders.PRE_FRAGMENT,
            )) {
            assertTrue(source.startsWith("#version 300 es\n"))
        }
    }

    @Test
    fun thePlansVectorOrderIsTheShadersUniformOrder() {
        assertEquals(GlassPlan.COMPOSITE, GlassShaders.COMPOSITE_VECTORS.size)
        assertEquals(GlassPlan.BLUR, GlassShaders.BLUR_VECTORS.size)
        val v = GlassShaders.COMPOSITE_VECTORS
        assertEquals("uRect", v[GlassPlan.V_RECT])
        assertEquals("uShape", v[GlassPlan.V_SHAPE])
        assertEquals("uLens", v[GlassPlan.V_LENS])
        assertEquals("uTone", v[GlassPlan.V_TONE])
        assertEquals("uTone2", v[GlassPlan.V_TONE2])
        assertEquals("uMix", v[GlassPlan.V_MIX])
        assertEquals("uTint", v[GlassPlan.V_TINT])
        assertEquals("uRim", v[GlassPlan.V_RIM])
        assertEquals("uRim2", v[GlassPlan.V_RIM2])
        assertEquals("uGlow", v[GlassPlan.V_GLOW])
        assertEquals("uSheen", v[GlassPlan.V_SHEEN])
        assertEquals("uShadow", v[GlassPlan.V_SHADOW])
        assertEquals("uContact", v[GlassPlan.V_CONTACT])
        assertEquals("uSharpMap", v[GlassPlan.V_SHARP_MAP])
        assertEquals("uBlurMap", v[GlassPlan.V_BLUR_MAP])
        assertEquals("uSharpClamp", v[GlassPlan.V_SHARP_CLAMP])
        assertEquals("uBlurClamp", v[GlassPlan.V_BLUR_CLAMP])
        assertEquals("uQuad", v[GlassPlan.V_QUAD])
        assertEquals("uPress", v[GlassPlan.V_PRESS])
        val b = GlassShaders.BLUR_VECTORS
        assertEquals("uQuad", b[GlassPlan.P_QUAD])
        assertEquals("uMap", b[GlassPlan.P_MAP])
        assertEquals("uClamp", b[GlassPlan.P_CLAMP])
        assertEquals("uDir", b[GlassPlan.P_DIR])
    }

    private class FakeGlGlassRenderer(
        regions: () -> List<GlassRegion>,
        onLive: (Boolean) -> Unit,
        style: () -> GlassStyle = { GlassStyle.LIVE },
        onDrawn: (Long) -> Unit = {},
        onFailure: () -> Unit = {},
        holdTargets: () -> Boolean = { false },
    ) : GlassRenderer(regions, onLive, style, onDrawn, onFailure, holdTargets) {
        var vpW = 1080
        var vpH = 2400
        var drawFb = 0
        val errors = ArrayList<Int>()
        var errorQueries = 0
        var nextTexture = 1
        var nextFramebuffer = 101
        var captures = 0
        var blurs = 0
        var composites = 0
        val createdTextures = ArrayList<Int>()
        val createdFramebuffers = ArrayList<Int>()
        val deletedTextures = ArrayList<Int>()
        val deletedFramebuffers = ArrayList<Int>()
        var onTexture: (format: Int, w: Int, h: Int, id: Int) -> Unit = { _, _, _, _ -> }
        var onFramebuffer: (texture: Int, id: Int) -> Int = { _, id -> id }
        var onDelete: (texture: Int, framebuffer: Int) -> Unit = { _, _ -> }

        override fun readViewport(out: IntArray) {
            out[0] = 0
            out[1] = 0
            out[2] = vpW
            out[3] = vpH
        }

        override fun readDrawFramebuffer(): Int = drawFb

        override fun integer(name: Int): Int = 0

        override fun glError(): Int {
            errorQueries++
            return if (errors.isEmpty()) 0 else errors.removeAt(0)
        }

        override fun buildObjects() = Unit

        override fun save() = Unit

        override fun restore() = Unit

        override fun capture() {
            captures++
        }

        override fun passState() = Unit

        override fun blur() {
            blurs++
        }

        override fun composite() {
            composites++
        }

        override fun texture(format: Int, w: Int, h: Int): Int {
            val id = nextTexture++
            createdTextures += id
            onTexture(format, w, h, id)
            return id
        }

        override fun framebuffer(texture: Int): Int {
            if (texture == 0) return 0
            val id = nextFramebuffer++
            val result = onFramebuffer(texture, id)
            if (result != 0) createdFramebuffers += result
            return result
        }

        override fun deleteTarget(texture: Int, framebuffer: Int) {
            onDelete(texture, framebuffer)
            if (framebuffer != 0) deletedFramebuffers += framebuffer
            if (texture != 0) deletedTextures += texture
        }
    }

    @Test
    fun withheldGlassKeepsItsTargetsUntilATrimOrTheHoldEnds() {
        val dp = 2.625f
        val pill = GlassRegion(24f, 40f, 360f, 46f * dp, 23f * dp, dp, GlassKind.PILL)
        var list = listOf(pill)
        var hold = false
        val renderer = FakeGlGlassRenderer(regions = { list }, onLive = {}, holdTargets = { hold })
        renderer.contextCreated()
        renderer.render(MapLayerFrame())
        assertTrue(renderer.createdTextures.isNotEmpty())

        // Pacing withholds the glass under a finger for far longer than the idle run: nothing is freed.
        list = emptyList()
        hold = true
        repeat(3 * GlassRenderer.IDLE_RELEASE_FRAMES) { renderer.render(MapLayerFrame()) }
        assertTrue(renderer.deletedTextures.isEmpty())
        // The settle hands the glass back to the same targets: no new allocation.
        list = listOf(pill)
        hold = false
        val created = renderer.createdTextures.size
        renderer.render(MapLayerFrame())
        assertEquals(created, renderer.createdTextures.size)

        // Memory is short while withheld: the next glass-free frame frees them anyway.
        list = emptyList()
        hold = true
        renderer.trim()
        renderer.render(MapLayerFrame())
        assertEquals(renderer.createdTextures.sorted(), renderer.deletedTextures.sorted())

        // Without the hold, a long run without glass frees them as before.
        list = listOf(pill)
        hold = false
        renderer.render(MapLayerFrame())
        list = emptyList()
        repeat(GlassRenderer.IDLE_RELEASE_FRAMES - 1) { renderer.render(MapLayerFrame()) }
        val deleted = renderer.deletedTextures.size
        renderer.render(MapLayerFrame())
        assertTrue(renderer.deletedTextures.size > deleted)
        assertEquals(renderer.createdTextures.sorted(), renderer.deletedTextures.sorted())
    }

    @Test
    fun lazyTargetAllocationDrainsStaleErrorsWithoutQueryingSteadyFrames() {
        val dp = 2.625f
        val pill = GlassRegion(24f, 40f, 360f, 46f * dp, 23f * dp, dp, GlassKind.PILL)
        val card = GlassRegion(24f, 40f, 960f, 180f * dp, 22f * dp, dp, GlassKind.CARD)
        val secondCard = GlassRegion(24f, 1400f, 960f, 400f, 22f * dp, dp, GlassKind.CARD)
        var list = listOf(pill)
        var currentStyle = GlassStyle.LIVE
        val live = ArrayList<Boolean>()
        val drawn = ArrayList<Long>()
        var failures = 0
        val renderer =
            FakeGlGlassRenderer(
                regions = { list },
                onLive = { live += it },
                style = { currentStyle },
                onDrawn = { drawn += it },
                onFailure = { failures++ },
            )
        renderer.contextCreated()

        // Frame 1 (PILL): drains stale MapLibre error before build/allocation and goes live.
        renderer.errors += 0x0500
        renderer.render(MapLayerFrame())
        assertEquals(listOf(true), live)
        assertEquals(listOf(1L), drawn)
        assertEquals(0, failures)
        assertTrue(renderer.errors.isEmpty())

        // Frame 2 (steady PILL, verify == false): zero glGetError() queries; stale MapLibre error untouched.
        renderer.errors += 0x0500
        renderer.errorQueries = 0
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.errorQueries)
        assertEquals(listOf(0x0500), renderer.errors)
        assertEquals(1L, drawn.last())

        // Frame 3 (PILL -> CARD while verify == false): drains stale MapLibre error before lazy lane 1 / small /
        // capture alloc.
        list = listOf(card)
        renderer.render(MapLayerFrame())
        assertEquals(0, failures)
        assertEquals(listOf(true), live)
        assertEquals(1L, drawn.last())
        assertTrue(renderer.errors.isEmpty())
        assertTrue(renderer.errorQueries > 0)

        // Frame 4 (steady CARD): zero glGetError() queries again.
        renderer.errors += 0x0500
        renderer.errorQueries = 0
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.errorQueries)

        // Frame 5 (capture growth while verify == false): drains stale error before replacing capture.
        list = listOf(card, secondCard)
        renderer.render(MapLayerFrame())
        assertEquals(0, failures)
        assertEquals(listOf(true), live)
        assertEquals(0b11L, drawn.last())
        assertTrue(renderer.errors.isEmpty())

        // Frame 6 (steady two cards): zero glGetError() queries.
        renderer.errors += 0x0500
        renderer.errorQueries = 0
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.errorQueries)

        // Frame 7 (lane step/pre change LIVE -> CLEAR_DARK while verify == false): drains stale error before replacing
        // lane 0.
        list = listOf(pill)
        currentStyle = GlassStyle.CLEAR_DARK
        renderer.render(MapLayerFrame())
        assertEquals(0, failures)
        assertEquals(listOf(true), live)
        assertEquals(1L, drawn.last())
        assertTrue(renderer.errors.isEmpty())
    }

    @Test
    fun lazyTargetAllocationDoesNotMaskErrorsFromFirstAllocation() {
        val dp = 2.625f
        val pill = GlassRegion(24f, 40f, 360f, 46f * dp, 23f * dp, dp, GlassKind.PILL)
        val card = GlassRegion(24f, 40f, 960f, 180f * dp, 22f * dp, dp, GlassKind.CARD)
        var list = listOf(pill)
        val live = ArrayList<Boolean>()
        val drawn = ArrayList<Long>()
        var failures = 0
        val renderer =
            FakeGlGlassRenderer(
                regions = { list },
                onLive = { live += it },
                style = { GlassStyle.LIVE },
                onDrawn = { drawn += it },
                onFailure = { failures++ },
            )
        renderer.contextCreated()
        renderer.render(MapLayerFrame())
        assertEquals(listOf(true), live)

        // Stale MapLibre error queued before frame 2, then the FIRST new allocation (capture growth) produces
        // GL_OUT_OF_MEMORY
        // while subsequent allocations (small x4, lane 1 tmp/frost) also run in the same ensureTargets() call.
        renderer.errors += 0x0500
        var injected = false
        renderer.onTexture = { _, _, _, _ ->
            if (!injected) {
                injected = true
                renderer.errors += 0x0505 // GL_OUT_OF_MEMORY from our own first allocation
            }
        }
        list = listOf(card)
        renderer.render(MapLayerFrame())
        assertTrue(injected)
        assertEquals(1, failures)
        assertEquals(listOf(true, false), live)
        assertEquals(0L, drawn.last())
    }

    @Test
    fun storedTargetIdsAreClearedBeforeDeleteAndNewTextureIsFreedOnFramebufferFailure() {
        val dp = 2.625f
        val pill = GlassRegion(24f, 40f, 360f, 46f * dp, 23f * dp, dp, GlassKind.PILL)
        val bigCard = GlassRegion(24f, 40f, 960f, 1600f, 22f * dp, dp, GlassKind.CARD)

        // Case A: deleteTarget throws when replacing capture; fail() -> release() must never double-delete old IDs.
        var listA = listOf(pill)
        var failuresA = 0
        val rendererA = FakeGlGlassRenderer(regions = { listA }, onLive = {}, onFailure = { failuresA++ })
        rendererA.contextCreated()
        rendererA.render(MapLayerFrame())
        val initialCaptureTex = rendererA.createdTextures.first()
        val initialCaptureFb = rendererA.createdFramebuffers.first()
        val attemptedTexA = ArrayList<Int>()
        val attemptedFbA = ArrayList<Int>()
        rendererA.onDelete = { tex, fb ->
            if (tex != 0) attemptedTexA += tex
            if (fb != 0) attemptedFbA += fb
            if (tex == initialCaptureTex || fb == initialCaptureFb) throw RuntimeException("delete failed")
        }
        listA = listOf(bigCard)
        rendererA.render(MapLayerFrame())
        assertEquals(1, failuresA)
        assertEquals(rendererA.createdTextures.toSet(), attemptedTexA.toSet())
        assertEquals(attemptedTexA.size, attemptedTexA.toSet().size)
        assertEquals(rendererA.createdFramebuffers.toSet(), attemptedFbA.toSet())
        assertEquals(attemptedFbA.size, attemptedFbA.toSet().size)

        // Case B: lane replacement allocates a new texture whose framebuffer fails; old IDs are deleted once and new
        // texture is freed.
        var listB = listOf(pill, bigCard)
        var styleB = GlassStyle.LIVE
        var failuresB = 0
        val rendererB =
            FakeGlGlassRenderer(
                regions = { listB },
                onLive = {},
                style = { styleB },
                onFailure = { failuresB++ },
            )
        rendererB.contextCreated()
        rendererB.render(MapLayerFrame()) // populates capture, small x2/x4, lane 0 and lane 1
        val preFailureTextures = rendererB.createdTextures.size
        rendererB.onFramebuffer = { _, _ -> 0 } // fail framebuffer for the replacement lane 0 tmp texture
        listB = listOf(pill)
        styleB = GlassStyle.CLEAR_DARK
        rendererB.render(MapLayerFrame())
        assertEquals(1, failuresB)
        assertTrue(rendererB.createdTextures.size > preFailureTextures)
        assertEquals(rendererB.createdTextures.toSet(), rendererB.deletedTextures.toSet())
        assertEquals(rendererB.createdTextures.size, rendererB.deletedTextures.size)
        assertEquals(rendererB.createdFramebuffers.toSet(), rendererB.deletedFramebuffers.toSet())
        assertEquals(rendererB.createdFramebuffers.size, rendererB.deletedFramebuffers.size)
    }

    private fun rectsOverlap(ax0: Int, ay0: Int, ax1: Int, ay1: Int, bx0: Int, by0: Int, bx1: Int, by1: Int): Boolean =
        ax0 < bx1 && ax1 > bx0 && ay0 < by1 && ay1 > by0

    @Test
    fun replayBackdropReuseCoversDirtyTransitionsMovementInvalidationAndOverlap() {
        val dp = 2.625f
        val bar = GlassRegion(24f, 2100f, 1032f, 150f, 75f, dp, GlassKind.BAR)
        val pill = GlassRegion(24f, 60f, 400f, 110f, 55f, dp, GlassKind.PILL)
        var list = listOf(bar, pill)
        var style = GlassStyle.LIVE
        val renderer = FakeGlGlassRenderer(regions = { list }, onLive = {}, style = { style })
        renderer.contextCreated()

        var touchCalls = 0
        var markerX0 = 0
        var markerY0 = 0
        var markerX1 = 0
        var markerY1 = 0
        val touch = GlassBackdropTouch { x0, y0, x1, y1 ->
            touchCalls++
            markerX1 > markerX0 && rectsOverlap(x0, y0, x1, y1, markerX0, markerY0, markerX1, markerY1)
        }
        fun resetCounts() {
            renderer.captures = 0
            renderer.blurs = 0
            renderer.composites = 0
            touchCalls = 0
        }

        // 1. First replay frame of copy 1: captures & blurs; queries touched at most once per planned region.
        renderer.hintReplay(copy = 1, markersMoved = true, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)
        assertEquals(1, renderer.composites)
        assertEquals(2, touchCalls)

        // 2. Clean replay (markersMoved = false, e.g. finger pressing bar): skips capture & blur, 0 touched calls.
        resetCounts()
        list = listOf(bar.copy(press = 0.8f, focusX = 0.25f), pill)
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.captures)
        assertEquals(0, renderer.blurs)
        assertEquals(1, renderer.composites)
        assertEquals(0, touchCalls)

        // 3. Marker moves far from both surfaces (middle of screen): clean -> skips capture & blur.
        resetCounts()
        markerX0 = 400
        markerY0 = 1100
        markerX1 = 460
        markerY1 = 1160
        renderer.hintReplay(copy = 1, markersMoved = true, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.captures)
        assertEquals(0, renderer.blurs)
        assertEquals(1, renderer.composites)
        assertEquals(2, touchCalls)

        // 4. Marker enters bottom bar (GL y around 150..300): recaptures & reblurs.
        resetCounts()
        markerX0 = 300
        markerY0 = 180
        markerX1 = 360
        markerY1 = 240
        renderer.hintReplay(copy = 1, markersMoved = true, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)
        assertEquals(1, renderer.composites)
        assertEquals(2, touchCalls)

        // 5. Marker stays put while finger moves (markersMoved = false): reuses even though bar is dirty!
        resetCounts()
        list = listOf(bar.copy(press = 1f, focusX = 0.6f), pill)
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.captures)
        assertEquals(0, renderer.blurs)
        assertEquals(1, renderer.composites)
        assertEquals(0, touchCalls)

        // 6. Marker leaves bottom bar (dirty last frame -> clean now): recaptures ONCE to clear old marker!
        resetCounts()
        markerX0 = 0
        markerY0 = 0
        markerX1 = 0
        markerY1 = 0
        renderer.hintReplay(copy = 1, markersMoved = true, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)
        assertEquals(1, renderer.composites)
        assertEquals(2, touchCalls)

        // 7. Still clean on next frame -> reuses again!
        resetCounts()
        renderer.hintReplay(copy = 1, markersMoved = true, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.captures)
        assertEquals(0, renderer.blurs)
        assertEquals(1, renderer.composites)
        assertEquals(2, touchCalls)

        // 8. touched == null with markersMoved == true: unknown -> recaptures all.
        resetCounts()
        renderer.hintReplay(copy = 1, markersMoved = true, touched = null)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)
        // Because null recorded dirty=true, next clean frame recaptures once to clear dirty state, then reuses.
        resetCounts()
        renderer.hintReplay(copy = 1, markersMoved = true, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)
        resetCounts()
        renderer.hintReplay(copy = 1, markersMoved = true, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.captures)
        assertEquals(0, renderer.blurs)

        // 9. Surface moves outside its cached capture -> recaptures & reblurs, then reuses at new position.
        resetCounts()
        list = listOf(bar, pill.copy(left = 300f))
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)
        assertEquals(1, touchCalls) // only the moved uncached pill queried!
        resetCounts()
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.captures)
        assertEquals(0, renderer.blurs)
        assertEquals(0, touchCalls)

        // 10. Surface grows outside its cached capture -> recaptures & reblurs.
        resetCounts()
        list = listOf(bar, pill.copy(left = 300f, width = 700f, height = 220f))
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)

        // 11. Frost radius shrinks (capture covered, blur parameters change): skips capture, reblurs only!
        resetCounts()
        style = GlassStyle.adjusted(light = false, frost = 0.2f)
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.captures)
        assertEquals(1, renderer.blurs)
        assertEquals(1, renderer.composites)

        // 12. Overlapping thumb lens inside bar's existing capture: reuses cleanly; when lens sticks above bar,
        // recaptures.
        style = GlassStyle.LIVE
        list = listOf(bar)
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        val innerLens = GlassRegion(200f, 2110f, 220f, 130f, 65f, dp, GlassKind.PILL)
        resetCounts()
        list = listOf(bar, innerLens)
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.captures)
        assertEquals(0, renderer.blurs)
        assertEquals(1, renderer.composites)
        val tallLens = GlassRegion(200f, 2000f, 220f, 200f, 65f, dp, GlassKind.PILL)
        resetCounts()
        list = listOf(bar, tallLens)
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)
        assertEquals(1, touchCalls) // merged group queries touched once, not twice!

        // 13. MapLibre frame without hint (copy = 0) -> forgets cache even if next frame hints the old copy id!
        resetCounts()
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)
        assertEquals(0, touchCalls)
        resetCounts()
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)

        // 14. MapLibre frame without hint AND empty region list -> still forgets cache for next hinted frame!
        val savedList = list
        list = emptyList()
        renderer.render(MapLayerFrame())
        list = savedList
        resetCounts()
        renderer.hintReplay(copy = 1, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)

        // 15. Pin sheet / map copy change (copy = 2) -> recaptures all.
        resetCounts()
        renderer.hintReplay(copy = 2, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)
        resetCounts()
        renderer.hintReplay(copy = 2, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(0, renderer.captures)
        assertEquals(0, renderer.blurs)

        // 16. trim() forgets cache immediately (even without an idle frame in between).
        renderer.trim()
        resetCounts()
        renderer.hintReplay(copy = 2, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)

        // 17. contextLost() + contextCreated() forgets everything.
        renderer.contextLost()
        renderer.contextCreated()
        resetCounts()
        renderer.hintReplay(copy = 2, markersMoved = false, touched = touch)
        renderer.render(MapLayerFrame())
        assertEquals(1, renderer.captures)
        assertEquals(1, renderer.blurs)
    }
}
