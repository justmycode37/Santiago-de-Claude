package app.omniroute.santiago.rendering.glass

import android.opengl.GLES20
import android.opengl.GLES30
import app.omniroute.santiago.rendering.MapLayerFrame
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements

/**
 * The real [GlassRenderer] pass (capture, blur, composite, save and restore, nothing faked) on a recording GL context
 * that starts from a state far from every default:
 * - Framebuffer (both draw and read) and viewport are restored to MapLibre's values, and untracked samplers on units 0
 *   and 1 are reset to 0.
 * - Untracked states the renderer must not touch (polygon offset, scissor box, stencil/depth func, buffers, units >= 2)
 *   are left alone.
 * - A steady frame issues only the two queries it actually needs (`GL_VIEWPORT` and `GL_DRAW_FRAMEBUFFER_BINDING`).
 * - Before every blit and draw, the pass sets all state it relies on regardless of entry state (safe outside MapLibre).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], shadows = [ShadowGlassGles20::class, ShadowGlassGles30::class])
class GlassGlStateTest {
    private val dp = 2.625f
    private val pill = GlassRegion(24f, 40f, 360f, 46f * dp, 23f * dp, dp, GlassKind.PILL)
    private val card = GlassRegion(24f, 1400f, 960f, 400f, 22f * dp, dp, GlassKind.CARD)

    private val drawn = ArrayList<Long>()
    private var failures = 0

    private fun renderer() =
        GlassRenderer(
                regions = { listOf(pill, card) },
                onLive = {},
                onDrawn = { drawn += it },
                onFailure = { failures++ },
            )
            .also { it.contextCreated() }

    /** Keys the pass must restore/reset or leave untouched (MapLibre's `setDirtyState()` handles the rest). */
    private fun assertRestored(before: Map<String, Int>, after: Map<String, Int>, why: String) {
        val drawFb = before.getValue("drawFramebuffer")
        assertEquals("$why: drawFramebuffer", drawFb, after.getValue("drawFramebuffer"))
        assertEquals("$why: readFramebuffer", drawFb, after.getValue("readFramebuffer"))
        for (k in 0 until 4) assertEquals(
            "$why: viewport$k",
            before.getValue("viewport$k"),
            after.getValue("viewport$k"),
        )
        assertEquals("$why: sampler0", 0, after.getValue("sampler0"))
        assertEquals("$why: sampler1", 0, after.getValue("sampler1"))
        // Untracked by MapLibre: must remain completely untouched.
        assertEquals(
            "$why: polygon offset enable",
            before.getValue("enable${GLES20.GL_POLYGON_OFFSET_FILL}"),
            after.getValue("enable${GLES20.GL_POLYGON_OFFSET_FILL}"),
        )
        assertEquals("$why: texture unit 5", before.getValue("texture5"), after.getValue("texture5"))
        assertEquals("$why: sampler unit 5", before.getValue("sampler5"), after.getValue("sampler5"))
        assertEquals("$why: state the pass must not touch", emptyList<String>(), RecordingGl.outside)
    }

    private fun frame(renderer: GlassRenderer, why: String) {
        val before = RecordingGl.snapshot()
        renderer.render(MapLayerFrame())
        assertRestored(before, RecordingGl.snapshot(), why)
    }

    @Test
    fun everyRequiredValueIsRestoredAndPassSetsItsOwnDrawState() {
        for (flags in FlagPattern.entries) for (multisampled in listOf(false, true)) {
            val why = "$flags multisampled=$multisampled"
            RecordingGl.reset(flags, multisampled)
            var checkedBlit = 0
            var checkedDraw = 0
            RecordingGl.onBlit = {
                checkedBlit++
                val s = RecordingGl.snapshot()
                assertEquals("$why: scissor off before blit", 0, s.getValue("enable${GLES20.GL_SCISSOR_TEST}"))
                for (k in 0 until 4) assertEquals("$why: colorMask$k on before blit", 1, s.getValue("colorMask$k"))
            }
            RecordingGl.onDraw = {
                checkedDraw++
                val s = RecordingGl.snapshot()
                assertEquals("$why: scissor off before draw", 0, s.getValue("enable${GLES20.GL_SCISSOR_TEST}"))
                assertEquals("$why: depth off before draw", 0, s.getValue("enable${GLES20.GL_DEPTH_TEST}"))
                assertEquals("$why: stencil off before draw", 0, s.getValue("enable${GLES20.GL_STENCIL_TEST}"))
                assertEquals("$why: cull off before draw", 0, s.getValue("enable${GLES20.GL_CULL_FACE}"))
                assertEquals("$why: depthMask false before draw", 0, s.getValue("depthMask"))
                for (k in 0 until 4) assertEquals("$why: colorMask$k on before draw", 1, s.getValue("colorMask$k"))
                assertEquals("$why: sampler0 cleared before draw", 0, s.getValue("sampler0"))
                assertEquals("$why: sampler1 cleared before draw", 0, s.getValue("sampler1"))
                assertTrue("$why: program bound before draw", s.getValue("program") > 0)
                assertTrue("$why: vao bound before draw", s.getValue("vertexArray") > 0)
                if (s.getValue("enable${GLES20.GL_BLEND}") == 1) {
                    assertEquals("$why: blendEqRgb", GLES20.GL_FUNC_ADD, s.getValue("blendEquationRgb"))
                    assertEquals("$why: blendEqAlpha", GLES20.GL_FUNC_ADD, s.getValue("blendEquationAlpha"))
                    assertEquals("$why: blendSrcRgb", GLES20.GL_ONE, s.getValue("blendSourceRgb"))
                    assertEquals("$why: blendDstRgb", GLES20.GL_ONE_MINUS_SRC_ALPHA, s.getValue("blendTargetRgb"))
                    assertEquals("$why: blendSrcAlpha", GLES20.GL_ONE, s.getValue("blendSourceAlpha"))
                    assertEquals("$why: blendDstAlpha", GLES20.GL_ONE_MINUS_SRC_ALPHA, s.getValue("blendTargetAlpha"))
                }
            }
            drawn.clear()
            val renderer = renderer()
            frame(renderer, "$why, first frame")
            // Scramble MapLibre-dirty states before the steady frame too, simulating replay outside MapLibre.
            RecordingGl.scrambleCallerState(flags)
            frame(renderer, "$why, steady frame")
            assertEquals(why, listOf(0b11L, 0b11L), drawn)
            assertTrue("$why: copied and drew", checkedBlit > 0 && checkedDraw > 0)
        }
        assertEquals(0, failures)
    }

    @Test
    fun aSteadyFrameAsksOnlyForViewportAndDrawFramebuffer() {
        RecordingGl.reset(FlagPattern.ON, false)
        val renderer = renderer()
        renderer.render(MapLayerFrame())
        RecordingGl.queries.clear()
        renderer.render(MapLayerFrame())
        assertEquals(
            listOf(GLES20.GL_VIEWPORT, GLES30.GL_DRAW_FRAMEBUFFER_BINDING),
            RecordingGl.queries,
        )
    }

    @Test
    fun aRefusedCopyRestores() {
        RecordingGl.reset(FlagPattern.MIXED, true)
        RecordingGl.onBlit = { RecordingGl.errors += GLES20.GL_INVALID_OPERATION }
        frame(renderer(), "refused copy")
        assertEquals(listOf(0L), drawn)
        assertEquals(0, RecordingGl.draws)
    }

    @Test
    fun aTargetThatCannotBeMadeRestores() {
        RecordingGl.reset(FlagPattern.MIXED, false)
        RecordingGl.framebufferStatus = 0
        frame(renderer(), "no framebuffer")
        assertEquals(listOf(0L), drawn)
        assertEquals(1, failures)
    }

    @Test
    fun aGlErrorWhileDrawingRestores() {
        RecordingGl.reset(FlagPattern.OFF, false)
        RecordingGl.onDraw = { RecordingGl.errors += GLES20.GL_INVALID_VALUE }
        frame(renderer(), "GL error")
        assertEquals(listOf(0L), drawn)
        assertEquals(1, failures)
    }

    @Test
    fun anExceptionWhileDrawingRestores() {
        RecordingGl.reset(FlagPattern.OFF, false)
        val renderer = renderer()
        renderer.render(MapLayerFrame())
        RecordingGl.onDraw = { throw IllegalStateException("driver") }
        frame(renderer, "exception")
        assertEquals(listOf(0b11L, 0L), drawn)
        assertEquals(1, failures)
    }

    @Test
    fun replayReuseSkipsOffscreenPassesAndPreservesCleanRegionsOnPartialRecapture() {
        val topPill = GlassRegion(24f, 40f, 360f, 46f * dp, 23f * dp, dp, GlassKind.PILL)
        val lowBar = GlassRegion(24f, 2100f, 1032f, 60f * dp, 30f * dp, dp, GlassKind.BAR)
        var regions = listOf(topPill, lowBar)
        RecordingGl.reset(FlagPattern.ON, false)
        val renderer =
            GlassRenderer(
                    regions = { regions },
                    onLive = {},
                    onDrawn = { drawn += it },
                    onFailure = { failures++ },
                )
                .also { it.contextCreated() }

        // Frame 1 (copy 1): full capture + blur + composite.
        renderer.hintReplay(copy = 1)
        frame(renderer, "replay initial")
        val fullBlits = RecordingGl.blits
        val fullDraws = RecordingGl.draws
        val fullInvalidations = RecordingGl.invalidations.toList()
        assertTrue("initial frame blitted both regions", fullBlits == 2)
        assertTrue("initial frame invalidated capture, small, tmp and frost", fullInvalidations.size >= 4)

        // Frame 2 (copy 1, clean, scrambled caller state with scissor ON): 0 blits, 0 offscreen binds/invalidations!
        RecordingGl.scrambleCallerState(FlagPattern.ON)
        RecordingGl.blits = 0
        RecordingGl.draws = 0
        RecordingGl.invalidations.clear()
        RecordingGl.drawFramebuffers.clear()
        RecordingGl.onDraw = {
            assertEquals(
                "scissor disabled even when capture skipped",
                0,
                RecordingGl.snapshot().getValue("enable${GLES20.GL_SCISSOR_TEST}"),
            )
        }
        renderer.hintReplay(copy = 1)
        frame(renderer, "replay clean")
        assertEquals("clean replay skips capture blits", 0, RecordingGl.blits)
        assertEquals("clean replay skips offscreen invalidations", emptyList<Int>(), RecordingGl.invalidations)
        assertEquals("clean replay draws only to mapFramebuffer (7)", setOf(7), RecordingGl.drawFramebuffers.toSet())
        assertTrue("clean replay skips blur draws", RecordingGl.draws < fullDraws)

        // Frame 3 (copy 1, only lowBar moves out of its capture, between the two): 1 blit, fewer draws, NO invalidation
        // of capture or frost! (Past the outer edges of the first capture everything would be copied again.)
        RecordingGl.onDraw = {}
        RecordingGl.blits = 0
        RecordingGl.draws = 0
        RecordingGl.invalidations.clear()
        val movedBar = lowBar.copy(top = 2000f)
        regions = listOf(topPill, movedBar)
        renderer.hintReplay(copy = 1)
        frame(renderer, "replay partial")
        assertEquals("partial replay blits only the moved lowBar", 1, RecordingGl.blits)
        assertTrue("partial replay does fewer blur draws than full", RecordingGl.draws < fullDraws)
        // Capture FBO (first created FBO) and lane-0 frost FBO must NOT be invalidated so topPill stays intact!
        val captureFb = fullInvalidations.first()
        val frostFb = fullInvalidations.last()
        assertTrue("partial replay preserves capture FBO", captureFb !in RecordingGl.invalidations)
        assertTrue("partial replay preserves lane frost FBO", frostFb !in RecordingGl.invalidations)

        // Frame 4 (overlapping thumb lens added over lowBar): still restores and draws interleaved without failure.
        val lens = GlassRegion(120f, 1900f, 220f, 160f, 60f, dp, GlassKind.PILL)
        regions = listOf(topPill, movedBar, lens)
        RecordingGl.blits = 0
        renderer.hintReplay(copy = 1)
        frame(renderer, "replay overlap")
        assertTrue("expanded overlapping lens recaptured", RecordingGl.blits >= 1)
        assertEquals(0, failures)
    }
}

/** Which of the map's flags are on before the pass, so that each one is seen both ways. */
internal enum class FlagPattern {
    ON,
    OFF,
    MIXED,
}

/** A GL context reduced to what a pass can leave behind: every value by name, plus what it asked for. */
internal object RecordingGl {
    private val CAPABILITIES =
        intArrayOf(
            GLES20.GL_SCISSOR_TEST,
            GLES20.GL_DEPTH_TEST,
            GLES20.GL_STENCIL_TEST,
            GLES20.GL_BLEND,
            GLES20.GL_CULL_FACE,
            GLES20.GL_POLYGON_OFFSET_FILL,
        )

    private val state = HashMap<String, Int>()
    val queries = ArrayList<Int>()
    /** Calls that read or change state GlassGlState does not keep. */
    val outside = ArrayList<String>()
    val errors = ArrayList<Int>()
    val invalidations = ArrayList<Int>()
    val drawFramebuffers = ArrayList<Int>()
    var draws = 0
    var blits = 0
    var onDraw: () -> Unit = {}
    var onBlit: () -> Unit = {}
    var framebufferStatus = GLES20.GL_FRAMEBUFFER_COMPLETE
    private var multisampled = false
    private var names = 1000

    fun reset(flags: FlagPattern, multisampled: Boolean) {
        this.multisampled = multisampled
        queries.clear()
        outside.clear()
        errors.clear()
        invalidations.clear()
        drawFramebuffers.clear()
        draws = 0
        blits = 0
        onDraw = {}
        onBlit = {}
        framebufferStatus = GLES20.GL_FRAMEBUFFER_COMPLETE
        state.clear()
        fun on(k: Int) = if (flags == FlagPattern.ON || (flags == FlagPattern.MIXED && k % 2 == 0)) 1 else 0
        state["drawFramebuffer"] = 7
        state["readFramebuffer"] = 8
        // (a multisampled copy wants origin = -viewport on both sides, so give the viewport a real origin)
        intArrayOf(3, 5, 1080, 2400).forEachIndexed { k, v -> state["viewport$k"] = v }
        for (k in 0 until 4) state["colorMask$k"] = on(k + 1)
        state["depthMask"] = on(0)
        CAPABILITIES.forEachIndexed { k, cap -> state["enable$cap"] = on(k) }
        state["blendSourceRgb"] = GLES20.GL_SRC_ALPHA
        state["blendTargetRgb"] = GLES20.GL_ONE
        state["blendSourceAlpha"] = GLES20.GL_DST_COLOR
        state["blendTargetAlpha"] = GLES20.GL_ZERO
        state["blendEquationRgb"] = GLES20.GL_FUNC_SUBTRACT
        state["blendEquationAlpha"] = GLES20.GL_FUNC_REVERSE_SUBTRACT
        state["program"] = 11
        state["vertexArray"] = 12
        state["activeTexture"] = GLES20.GL_TEXTURE5
        for (unit in intArrayOf(0, 1, 5)) {
            state["texture$unit"] = 21 + unit
            state["sampler$unit"] = 31 + unit
        }
    }

    /**
     * Scrambles every GL state outside framebuffer and viewport, simulating an arbitrary caller before a steady frame.
     */
    fun scrambleCallerState(flags: FlagPattern) {
        fun on(k: Int) = if (flags == FlagPattern.ON || (flags == FlagPattern.MIXED && k % 2 == 0)) 1 else 0
        for (k in 0 until 4) state["colorMask$k"] = on(k + 1)
        state["depthMask"] = on(0)
        CAPABILITIES.forEachIndexed { k, cap -> state["enable$cap"] = on(k) }
        state["blendSourceRgb"] = GLES20.GL_SRC_ALPHA
        state["blendTargetRgb"] = GLES20.GL_ONE
        state["blendSourceAlpha"] = GLES20.GL_DST_COLOR
        state["blendTargetAlpha"] = GLES20.GL_ZERO
        state["blendEquationRgb"] = GLES20.GL_FUNC_SUBTRACT
        state["blendEquationAlpha"] = GLES20.GL_FUNC_REVERSE_SUBTRACT
        state["program"] = 11
        state["vertexArray"] = 12
        state["activeTexture"] = GLES20.GL_TEXTURE5
        for (unit in intArrayOf(0, 1, 5)) {
            state["texture$unit"] = 21 + unit
            state["sampler$unit"] = 31 + unit
        }
    }

    fun snapshot(): Map<String, Int> = HashMap(state)

    private fun unit() = state.getValue("activeTexture") - GLES20.GL_TEXTURE0

    fun set(key: String, value: Int) {
        state[key] = value
    }

    fun flag(key: String, value: Boolean) = set(key, if (value) 1 else 0)

    fun bindTexture(texture: Int) = set("texture${unit()}", texture)

    fun newNames(count: Int, out: IntArray, offset: Int) {
        for (k in 0 until count) out[offset + k] = ++names
    }

    fun newName(): Int = ++names

    /** Deleting a bound object leaves 0 in every binding point of its [kind]. */
    fun unbind(kinds: List<String>, count: Int, ids: IntArray, offset: Int) {
        val gone = ids.copyOfRange(offset, offset + count)
        for (key in state.keys.toList()) {
            if (kinds.any { key.startsWith(it) } && state.getValue(key) in gone) state[key] = 0
        }
    }

    fun integers(name: Int, out: IntArray, offset: Int) {
        queries += name
        val value =
            when (name) {
                GLES20.GL_VIEWPORT -> {
                    for (k in 0 until 4) out[offset + k] = state.getValue("viewport$k")
                    return
                }
                // what the framebuffer is, asked once per framebuffer and size
                GLES20.GL_SAMPLE_BUFFERS -> if (multisampled) 1 else 0
                GLES20.GL_RED_BITS,
                GLES20.GL_GREEN_BITS,
                GLES20.GL_BLUE_BITS,
                GLES20.GL_ALPHA_BITS -> 8
                GLES30.GL_DRAW_FRAMEBUFFER_BINDING -> state.getValue("drawFramebuffer")
                GLES30.GL_READ_FRAMEBUFFER_BINDING -> state.getValue("readFramebuffer")
                GLES20.GL_BLEND_SRC_RGB -> state.getValue("blendSourceRgb")
                GLES20.GL_BLEND_DST_RGB -> state.getValue("blendTargetRgb")
                GLES20.GL_BLEND_SRC_ALPHA -> state.getValue("blendSourceAlpha")
                GLES20.GL_BLEND_DST_ALPHA -> state.getValue("blendTargetAlpha")
                GLES20.GL_BLEND_EQUATION_RGB -> state.getValue("blendEquationRgb")
                GLES20.GL_BLEND_EQUATION_ALPHA -> state.getValue("blendEquationAlpha")
                GLES20.GL_CURRENT_PROGRAM -> state.getValue("program")
                GLES30.GL_VERTEX_ARRAY_BINDING -> state.getValue("vertexArray")
                GLES20.GL_ACTIVE_TEXTURE -> state.getValue("activeTexture")
                GLES20.GL_TEXTURE_BINDING_2D -> state["texture${unit()}"] ?: 0
                GLES30.GL_SAMPLER_BINDING -> state["sampler${unit()}"] ?: 0
                else -> {
                    outside += "glGetIntegerv(0x${Integer.toHexString(name)})"
                    0
                }
            }
        out[offset] = value
    }

    fun booleans(name: Int, out: BooleanArray, offset: Int) {
        queries += name
        when (name) {
            GLES20.GL_COLOR_WRITEMASK -> for (k in 0 until 4) out[offset + k] = state.getValue("colorMask$k") == 1
            GLES20.GL_DEPTH_WRITEMASK -> out[offset] = state.getValue("depthMask") == 1
            else -> outside += "glGetBooleanv(0x${Integer.toHexString(name)})"
        }
    }

    fun isEnabled(capability: Int): Boolean {
        queries += capability
        return state["enable$capability"] == 1
    }
}

@Implements(GLES20::class)
class ShadowGlassGles20 {
    companion object {
        @JvmStatic
        @Implementation
        fun glGetIntegerv(name: Int, out: IntArray, offset: Int) {
            RecordingGl.integers(name, out, offset)
        }

        @JvmStatic
        @Implementation
        fun glGetBooleanv(name: Int, out: BooleanArray, offset: Int) {
            RecordingGl.booleans(name, out, offset)
        }

        @JvmStatic @Implementation fun glIsEnabled(capability: Int): Boolean = RecordingGl.isEnabled(capability)

        @JvmStatic
        @Implementation
        fun glGetError(): Int = if (RecordingGl.errors.isEmpty()) 0 else RecordingGl.errors.removeAt(0)

        @JvmStatic
        @Implementation
        fun glEnable(capability: Int) {
            RecordingGl.set("enable$capability", 1)
        }

        @JvmStatic
        @Implementation
        fun glDisable(capability: Int) {
            RecordingGl.set("enable$capability", 0)
        }

        @JvmStatic
        @Implementation
        fun glColorMask(red: Boolean, green: Boolean, blue: Boolean, alpha: Boolean) {
            RecordingGl.flag("colorMask0", red)
            RecordingGl.flag("colorMask1", green)
            RecordingGl.flag("colorMask2", blue)
            RecordingGl.flag("colorMask3", alpha)
        }

        @JvmStatic
        @Implementation
        fun glDepthMask(flag: Boolean) {
            RecordingGl.flag("depthMask", flag)
        }

        @JvmStatic
        @Implementation
        fun glViewport(x: Int, y: Int, width: Int, height: Int) {
            RecordingGl.set("viewport0", x)
            RecordingGl.set("viewport1", y)
            RecordingGl.set("viewport2", width)
            RecordingGl.set("viewport3", height)
        }

        @JvmStatic
        @Implementation
        fun glBindFramebuffer(target: Int, framebuffer: Int) {
            if (target != GLES30.GL_READ_FRAMEBUFFER) RecordingGl.set("drawFramebuffer", framebuffer)
            if (target != GLES30.GL_DRAW_FRAMEBUFFER) RecordingGl.set("readFramebuffer", framebuffer)
        }

        @JvmStatic
        @Implementation
        fun glActiveTexture(unit: Int) {
            RecordingGl.set("activeTexture", unit)
        }

        @JvmStatic
        @Implementation
        fun glBindTexture(target: Int, texture: Int) {
            if (target == GLES20.GL_TEXTURE_2D) RecordingGl.bindTexture(texture)
            else RecordingGl.outside += "glBindTexture"
        }

        @JvmStatic
        @Implementation
        fun glUseProgram(program: Int) {
            RecordingGl.set("program", program)
        }

        @JvmStatic
        @Implementation
        fun glBlendEquation(mode: Int) {
            RecordingGl.set("blendEquationRgb", mode)
            RecordingGl.set("blendEquationAlpha", mode)
        }

        @JvmStatic
        @Implementation
        fun glBlendEquationSeparate(rgb: Int, alpha: Int) {
            RecordingGl.set("blendEquationRgb", rgb)
            RecordingGl.set("blendEquationAlpha", alpha)
        }

        @JvmStatic
        @Implementation
        fun glBlendFuncSeparate(sourceRgb: Int, targetRgb: Int, sourceAlpha: Int, targetAlpha: Int) {
            RecordingGl.set("blendSourceRgb", sourceRgb)
            RecordingGl.set("blendTargetRgb", targetRgb)
            RecordingGl.set("blendSourceAlpha", sourceAlpha)
            RecordingGl.set("blendTargetAlpha", targetAlpha)
        }

        @JvmStatic
        @Implementation
        fun glDrawArrays(mode: Int, first: Int, count: Int) {
            RecordingGl.draws++
            RecordingGl.drawFramebuffers += RecordingGl.snapshot().getValue("drawFramebuffer")
            RecordingGl.onDraw()
        }

        @JvmStatic
        @Implementation
        fun glGenTextures(count: Int, out: IntArray, offset: Int) {
            RecordingGl.newNames(count, out, offset)
        }

        @JvmStatic
        @Implementation
        fun glGenFramebuffers(count: Int, out: IntArray, offset: Int) {
            RecordingGl.newNames(count, out, offset)
        }

        @JvmStatic
        @Implementation
        fun glDeleteTextures(count: Int, names: IntArray, offset: Int) {
            RecordingGl.unbind(listOf("texture"), count, names, offset)
        }

        @JvmStatic
        @Implementation
        fun glDeleteFramebuffers(count: Int, names: IntArray, offset: Int) {
            RecordingGl.unbind(listOf("drawFramebuffer", "readFramebuffer"), count, names, offset)
        }

        @JvmStatic @Implementation fun glCheckFramebufferStatus(target: Int): Int = RecordingGl.framebufferStatus

        @JvmStatic @Implementation fun glCreateShader(type: Int): Int = RecordingGl.newName()

        @JvmStatic @Implementation fun glCreateProgram(): Int = RecordingGl.newName()

        @JvmStatic
        @Implementation
        fun glGetShaderiv(shader: Int, name: Int, out: IntArray, offset: Int) {
            out[offset] = 1
        }

        @JvmStatic
        @Implementation
        fun glGetProgramiv(program: Int, name: Int, out: IntArray, offset: Int) {
            out[offset] = 1
        }

        // State that GlassGlState does not keep: the pass must leave these alone.

        @JvmStatic
        @Implementation
        fun glScissor(x: Int, y: Int, width: Int, height: Int) {
            RecordingGl.outside += "glScissor"
        }

        @JvmStatic
        @Implementation
        fun glClear(mask: Int) {
            RecordingGl.outside += "glClear"
        }

        @JvmStatic
        @Implementation
        fun glClearColor(red: Float, green: Float, blue: Float, alpha: Float) {
            RecordingGl.outside += "glClearColor"
        }

        @JvmStatic
        @Implementation
        fun glClearDepthf(depth: Float) {
            RecordingGl.outside += "glClearDepthf"
        }

        @JvmStatic
        @Implementation
        fun glClearStencil(value: Int) {
            RecordingGl.outside += "glClearStencil"
        }

        @JvmStatic
        @Implementation
        fun glDepthFunc(function: Int) {
            RecordingGl.outside += "glDepthFunc"
        }

        @JvmStatic
        @Implementation
        fun glDepthRangef(near: Float, far: Float) {
            RecordingGl.outside += "glDepthRangef"
        }

        @JvmStatic
        @Implementation
        fun glStencilFunc(function: Int, reference: Int, mask: Int) {
            RecordingGl.outside += "glStencilFunc"
        }

        @JvmStatic
        @Implementation
        fun glStencilFuncSeparate(face: Int, function: Int, reference: Int, mask: Int) {
            RecordingGl.outside += "glStencilFuncSeparate"
        }

        @JvmStatic
        @Implementation
        fun glStencilMask(mask: Int) {
            RecordingGl.outside += "glStencilMask"
        }

        @JvmStatic
        @Implementation
        fun glStencilMaskSeparate(face: Int, mask: Int) {
            RecordingGl.outside += "glStencilMaskSeparate"
        }

        @JvmStatic
        @Implementation
        fun glStencilOp(fail: Int, depthFail: Int, pass: Int) {
            RecordingGl.outside += "glStencilOp"
        }

        @JvmStatic
        @Implementation
        fun glStencilOpSeparate(face: Int, fail: Int, depthFail: Int, pass: Int) {
            RecordingGl.outside += "glStencilOpSeparate"
        }

        @JvmStatic
        @Implementation
        fun glBlendColor(red: Float, green: Float, blue: Float, alpha: Float) {
            RecordingGl.outside += "glBlendColor"
        }

        @JvmStatic
        @Implementation
        fun glBlendFunc(source: Int, target: Int) {
            RecordingGl.outside += "glBlendFunc"
        }

        @JvmStatic
        @Implementation
        fun glCullFace(mode: Int) {
            RecordingGl.outside += "glCullFace"
        }

        @JvmStatic
        @Implementation
        fun glFrontFace(mode: Int) {
            RecordingGl.outside += "glFrontFace"
        }

        @JvmStatic
        @Implementation
        fun glPolygonOffset(factor: Float, units: Float) {
            RecordingGl.outside += "glPolygonOffset"
        }

        @JvmStatic
        @Implementation
        fun glBindBuffer(target: Int, buffer: Int) {
            RecordingGl.outside += "glBindBuffer"
        }

        @JvmStatic
        @Implementation
        fun glBindRenderbuffer(target: Int, renderbuffer: Int) {
            RecordingGl.outside += "glBindRenderbuffer"
        }
    }
}

@Implements(GLES30::class)
class ShadowGlassGles30 {
    companion object {
        @JvmStatic
        @Implementation
        fun glBindVertexArray(vertexArray: Int) {
            RecordingGl.set("vertexArray", vertexArray)
        }

        @JvmStatic
        @Implementation
        fun glBindSampler(unit: Int, sampler: Int) {
            RecordingGl.set("sampler$unit", sampler)
        }

        @JvmStatic
        @Implementation
        fun glGenVertexArrays(count: Int, out: IntArray, offset: Int) {
            RecordingGl.newNames(count, out, offset)
        }

        @JvmStatic
        @Implementation
        fun glGenSamplers(count: Int, out: IntArray, offset: Int) {
            RecordingGl.newNames(count, out, offset)
        }

        @JvmStatic
        @Implementation
        fun glDeleteVertexArrays(count: Int, names: IntArray, offset: Int) {
            RecordingGl.unbind(listOf("vertexArray"), count, names, offset)
        }

        @JvmStatic
        @Implementation
        fun glDeleteSamplers(count: Int, names: IntArray, offset: Int) {
            RecordingGl.unbind(listOf("sampler"), count, names, offset)
        }

        @JvmStatic
        @Implementation
        fun glBlitFramebuffer(
            sourceX0: Int,
            sourceY0: Int,
            sourceX1: Int,
            sourceY1: Int,
            targetX0: Int,
            targetY0: Int,
            targetX1: Int,
            targetY1: Int,
            mask: Int,
            filter: Int,
        ) {
            RecordingGl.blits++
            RecordingGl.onBlit()
        }

        @JvmStatic
        @Implementation
        fun glInvalidateFramebuffer(target: Int, numAttachments: Int, attachments: IntArray, offset: Int) {
            val key = if (target == GLES30.GL_READ_FRAMEBUFFER) "readFramebuffer" else "drawFramebuffer"
            RecordingGl.invalidations += RecordingGl.snapshot().getValue(key)
        }
    }
}
