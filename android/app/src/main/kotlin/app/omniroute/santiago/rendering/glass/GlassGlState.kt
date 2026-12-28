package app.omniroute.santiago.rendering.glass

import android.opengl.GLES20
import android.opengl.GLES30

/**
 * The part of MapLibre's GL state that [GlassRenderer] must restore after its pass.
 *
 * Verified against MapLibre Android OpenGL 13.8.0 (`libmaplibre.so`): `RenderCustomLayer::render` calls
 * `gl::Context::setDirtyState()` right after `CustomLayerHost::render()`, which marks every cached GL state dirty
 * (active texture unit, scissor test, texture units 0..7, program, VAO/VBO/IBO/attribs, pixel store, stencil, depth,
 * blend, color mask, clears, line width, cull face) EXCEPT `bindFramebuffer` and `viewport`. MapLibre does not use
 * GL sampler objects (`glBindSampler` is absent) and only binds `GL_FRAMEBUFFER` (both draw and read together).
 *
 * Therefore [save] issues zero `glGet*` queries — it only remembers the framebuffer and viewport already read this
 * frame — and [restore] puts back `GL_FRAMEBUFFER` (both draw and read), `glViewport`, and resets samplers on units
 * 0 and 1 back to 0. Outside MapLibre (e.g. from a cached map replay), the caller saves and restores its own state
 * around the pass, while [GlassRenderer] sets every state it depends on before drawing.
 */
internal class GlassGlState {
    private var drawFramebuffer = 0
    private val viewport = IntArray(4)

    /**
     * Remembers the framebuffer and viewport the caller already read this frame. Issues no GL query and allocates
     * nothing.
     */
    fun save(drawFramebuffer: Int, viewport: IntArray) {
        this.drawFramebuffer = drawFramebuffer
        for (k in 0 until 4) this.viewport[k] = viewport[k]
    }

    /** Restores framebuffer (both draw and read), viewport, and untracked sampler bindings on units 0 and 1. */
    fun restore() {
        GLES30.glBindSampler(0, 0)
        GLES30.glBindSampler(1, 0)
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, drawFramebuffer)
        GLES20.glViewport(viewport[0], viewport[1], viewport[2], viewport[3])
    }
}
