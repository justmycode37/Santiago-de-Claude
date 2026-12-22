package app.omniroute.santiago.rendering.glass

import android.opengl.GLES20
import android.opengl.GLES30

/**
 * The part of MapLibre's GL state that [GlassRenderer] changes, read before its pass and put back after it. MapLibre
 * keeps its own record of the state, so everything the renderer changes has to be here: a new kind of state-changing
 * call in the renderer needs its value saved and restored too (GlassGlStateTest runs the real pass and compares).
 *
 * Kept: draw and read framebuffer, viewport, colour and depth mask, both blend equations and all four factors,
 * program, vertex array, the active texture unit, the 2D texture and sampler of units 0 and 1, and the six enables in
 * [ENABLES]. The renderer changes nothing else (no clear, stencil, depth function, scissor box, renderbuffer or buffer
 * binding), so nothing else is asked for: every query can stall the render thread.
 *
 * Nothing is carried from one frame to the next, nothing is assumed to be at its GL default, nothing is allocated.
 */
internal class GlassGlState {
    private val ints = IntArray(4)
    private val flags = BooleanArray(4)
    private var drawFramebuffer = 0
    private var readFramebuffer = 0
    private val viewport = IntArray(4)
    private val colorMask = BooleanArray(4)
    private var depthMask = true
    private var blendSourceRgb = 0
    private var blendTargetRgb = 0
    private var blendSourceAlpha = 0
    private var blendTargetAlpha = 0
    private var blendEquationRgb = 0
    private var blendEquationAlpha = 0
    private var program = 0
    private var vertexArray = 0
    private var activeTexture = GLES20.GL_TEXTURE0
    private var texture0 = 0
    private var texture1 = 0
    private var sampler0 = 0
    private var sampler1 = 0
    private val enabled = BooleanArray(ENABLES.size)

    private fun query(name: Int): Int {
        GLES20.glGetIntegerv(name, ints, 0)
        return ints[0]
    }

    /**
     * Reads the state. [drawFramebuffer] and [viewport] are what GL reported to the caller this frame and are not asked
     * for again, so nothing between that read and this call may bind a draw framebuffer or set the viewport. Leaves
     * texture unit 0 active.
     */
    fun save(drawFramebuffer: Int, viewport: IntArray) {
        this.drawFramebuffer = drawFramebuffer
        for (k in 0 until 4) this.viewport[k] = viewport[k]
        readFramebuffer = query(GLES30.GL_READ_FRAMEBUFFER_BINDING)
        GLES20.glGetBooleanv(GLES20.GL_COLOR_WRITEMASK, colorMask, 0)
        GLES20.glGetBooleanv(GLES20.GL_DEPTH_WRITEMASK, flags, 0)
        depthMask = flags[0]
        blendSourceRgb = query(GLES20.GL_BLEND_SRC_RGB)
        blendTargetRgb = query(GLES20.GL_BLEND_DST_RGB)
        blendSourceAlpha = query(GLES20.GL_BLEND_SRC_ALPHA)
        blendTargetAlpha = query(GLES20.GL_BLEND_DST_ALPHA)
        blendEquationRgb = query(GLES20.GL_BLEND_EQUATION_RGB)
        blendEquationAlpha = query(GLES20.GL_BLEND_EQUATION_ALPHA)
        program = query(GLES20.GL_CURRENT_PROGRAM)
        vertexArray = query(GLES30.GL_VERTEX_ARRAY_BINDING)
        for (k in ENABLES.indices) enabled[k] = GLES20.glIsEnabled(ENABLES[k])
        activeTexture = query(GLES20.GL_ACTIVE_TEXTURE)
        // (texture and sampler bindings are read per unit, through the active one)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
        texture1 = query(GLES20.GL_TEXTURE_BINDING_2D)
        sampler1 = query(GLES30.GL_SAMPLER_BINDING)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        texture0 = query(GLES20.GL_TEXTURE_BINDING_2D)
        sampler0 = query(GLES30.GL_SAMPLER_BINDING)
    }

    /** Puts back what the last [save] read, whatever the pass got to in between. */
    fun restore() {
        GLES30.glBindSampler(0, sampler0)
        GLES30.glBindSampler(1, sampler1)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture1)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture0)
        GLES20.glActiveTexture(activeTexture)
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, drawFramebuffer)
        GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, readFramebuffer)
        GLES20.glViewport(viewport[0], viewport[1], viewport[2], viewport[3])
        GLES20.glColorMask(colorMask[0], colorMask[1], colorMask[2], colorMask[3])
        GLES20.glDepthMask(depthMask)
        GLES20.glBlendFuncSeparate(blendSourceRgb, blendTargetRgb, blendSourceAlpha, blendTargetAlpha)
        GLES20.glBlendEquationSeparate(blendEquationRgb, blendEquationAlpha)
        GLES20.glUseProgram(program)
        GLES30.glBindVertexArray(vertexArray)
        for (k in ENABLES.indices) if (enabled[k]) GLES20.glEnable(ENABLES[k]) else GLES20.glDisable(ENABLES[k])
    }

    private companion object {
        /** Every capability the glass pass switches on or off. */
        val ENABLES = intArrayOf(
            GLES20.GL_SCISSOR_TEST, GLES20.GL_DEPTH_TEST, GLES20.GL_STENCIL_TEST, GLES20.GL_BLEND,
            GLES20.GL_CULL_FACE, GLES20.GL_POLYGON_OFFSET_FILL,
        )
    }
}
