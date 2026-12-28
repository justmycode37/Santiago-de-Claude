package app.omniroute.santiago.rendering

import android.opengl.GLES20
import android.opengl.GLES30
import android.opengl.GLUtils
import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.IntBuffer

/** What a marker layer shows at one moment, written on the main thread and drawn on MapLibre's render thread. */
internal interface MarkerPicture {
    /** The [MarkerAtlas] generation its sprites were placed in. */
    val atlasGeneration: Int
    val empty: Boolean

    /** Render thread: the shapes for the pen's camera. [table] is null while the sprites cannot be drawn. */
    fun paint(pen: MarkerPen, atlas: MarkerAtlas, table: MarkerAtlas.Table?)
}

/**
 * Hands pictures from the main thread to the render thread without either waiting for the other's work: three pictures
 * change hands under a lock held only for the swap. The writer always has one to fill, the reader keeps the last one
 * published for as many frames as it likes.
 */
internal class MarkerPictures<T : MarkerPicture>(make: () -> T) {
    private var back = make()
    private var ready = make()
    private var front = make()
    private var fresh = false
    private var sent: T? = null
    /** The reader's thread: how many pictures [latest] has taken over. */
    var taken = 0
        private set

    /** Main thread: the picture to fill next. Nobody else touches it until [publish]. */
    fun next(): T = back

    /** Main thread: the picture from [next] is complete. */
    fun publish() {
        synchronized(this) {
            val t = ready
            ready = back
            back = t
            fresh = true
            sent = ready
        }
    }

    /**
     * Main thread: the last picture published, to be read only (null: none yet). It waits for the reader or is with it,
     * and turns up as [next] only after another one was published, so nobody writes to it meanwhile.
     */
    fun published(): T? = sent

    /** The reader's thread: the last picture published, its own until the next call. */
    fun latest(): T {
        synchronized(this) {
            if (fresh) {
                val t = front
                front = ready
                ready = t
                fresh = false
                taken++
            }
        }
        return front
    }
}

/**
 * Draws a marker layer's pictures inside MapLibre's frame, straight into its framebuffer: every frame the picture is
 * laid out for that frame's camera on the CPU and sent as one batch of triangles, so markers move with the map exactly
 * and no style source changes when they do. Nothing here reads or writes MapLibre's depth or stencil. While neither the
 * picture nor the camera changes (only the glass above moves), the batch on the GPU is drawn again.
 *
 * MapLibre lets a custom layer change the GL state while it renders and sets its own again afterwards, except the
 * framebuffer binding, the viewport and the scissor test: those three stay as they are here. So nothing is read back
 * and restored each frame, which would cost a round trip to the GPU for every value.
 */
internal class MarkerRenderer(
    private val tag: String,
    private val pictures: MarkerPictures<*>,
    private val atlas: MarkerAtlas,
    /** The context was replaced after sprites were uploaded: the atlas must be laid out again (render thread). */
    private val onSpritesLost: () -> Unit,
    /** This GPU refuses the program: nothing is drawn (render thread, once). */
    private val onUnsupported: () -> Unit,
) : MapLayerRenderer {
    /** MapLibre's viewport, its framebuffer's size in physical pixels, read again when the map's size changes. */
    private val viewport = IntArray(4)
    private var seenWidth = -1.0
    private var seenHeight = -1.0
    private val camera = MarkerCamera()
    private val batch = MarkerBatch()
    private val pen = MarkerPen(camera, batch)
    private val ops = ArrayList<MarkerAtlas.Op>()
    private val ids = IntArray(1)
    private var upload: IntBuffer = buffer(batch.data.size)
    private var built = false
    private var program = 0
    private var vertexArray = 0
    private var vertexBuffer = 0
    private var uAtlas = -1
    private var texture = 0
    private var textureSize = 0
    private var textureGeneration = -1
    /** The atlas counts on a texture of this context: it has to hear when that is gone. */
    private var uploaded = false
    private var refused = false
    /** What [batch] was laid out for. It is on the GPU as well, unless it is empty. */
    private var laidOut = false
    private var shownPicture = 0
    private val shownFrame = DoubleArray(MapLayerFrame.SIZE)
    override var repeats = false
        private set

    private fun buffer(ints: Int) = ByteBuffer.allocateDirect(ints * 4).order(ByteOrder.nativeOrder()).asIntBuffer()

    override fun contextCreated() {
        built = false
        program = 0
        vertexArray = 0
        vertexBuffer = 0
        texture = 0
        textureGeneration = -1
        seenWidth = -1.0
        laidOut = false
        if (uploaded) {
            uploaded = false
            onSpritesLost()
        }
    }

    override fun render(frame: MapLayerFrame) {
        if (refused) return
        val picture = pictures.latest()
        if (picture.empty) {
            repeats = batch.count == 0
            batch.clear()
            laidOut = false
            return
        }
        if (!built) build()
        if (program == 0) return
        val newSprites = sync(picture.atlasGeneration)
        repeats = laidOut && !newSprites && shownPicture == pictures.taken && frame.values.contentEquals(shownFrame)
        if (repeats) {
            if (batch.count > 0) draw(again = true)
            return
        }
        if (frame.width != seenWidth || frame.height != seenHeight) {
            GLES20.glGetIntegerv(GLES20.GL_VIEWPORT, viewport, 0)
            seenWidth = frame.width
            seenHeight = frame.height
        }
        camera.set(frame)
        camera.ratio = if (frame.width > 0.0) viewport[2] / frame.width else 1.0
        batch.clear()
        val table =
            atlas.table.takeIf { it.generation == picture.atlasGeneration && it.generation == textureGeneration }
        picture.paint(pen, atlas, table)
        if (batch.count > 0) draw(again = false)
        shownPicture = pictures.taken
        frame.values.copyInto(shownFrame)
        // (without its sprites the picture is not all there yet)
        laidOut = table != null
    }

    override fun touches(x0: Int, y0: Int, x1: Int, y1: Int): Boolean {
        if (batch.count == 0) return false
        val w = viewport[2] / 2f
        val h = viewport[3] / 2f
        return !(w > 0f && h > 0f) || batch.touches(x0 / w - 1f, y0 / h - 1f, x1 / w - 1f, y1 / h - 1f)
    }

    private fun build() {
        built = true
        program = MapLayerPrograms.build(tag, VERTEX, FRAGMENT, listOf("aPos", "aUv", "aColor", "aColor2", "aParams"))
        if (program == 0) {
            refused = true
            onUnsupported()
            return
        }
        uAtlas = GLES20.glGetUniformLocation(program, "uAtlas")
        GLES30.glGenVertexArrays(1, ids, 0)
        vertexArray = ids[0]
        GLES20.glGenBuffers(1, ids, 0)
        vertexBuffer = ids[0]
        GLES30.glBindVertexArray(vertexArray)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, vertexBuffer)
        val stride = MarkerBatch.STRIDE * 4
        for (i in 0..4) GLES20.glEnableVertexAttribArray(i)
        GLES20.glVertexAttribPointer(0, 4, GLES20.GL_FLOAT, false, stride, 0)
        GLES20.glVertexAttribPointer(1, 2, GLES20.GL_FLOAT, false, stride, 16)
        GLES20.glVertexAttribPointer(2, 4, GLES20.GL_UNSIGNED_BYTE, true, stride, 24)
        GLES20.glVertexAttribPointer(3, 4, GLES20.GL_UNSIGNED_BYTE, true, stride, 28)
        GLES20.glVertexAttribPointer(4, 4, GLES20.GL_FLOAT, false, stride, 32)
    }

    /**
     * Brings the texture up to the picture's [generation]: emptied for a new one, then every sprite queued for it.
     * False: it is as it was.
     */
    private fun sync(generation: Int): Boolean {
        ops.clear()
        atlas.drain(generation, ops)
        if (ops.isEmpty()) return false
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        for (op in ops) {
            val bitmap = op.bitmap
            if (bitmap == null) {
                empty(op.size)
                textureGeneration = if (texture != 0) op.generation else -1
                if (texture != 0) uploaded = true
            } else if (op.generation == textureGeneration && texture != 0 && !bitmap.isRecycled) {
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
                try {
                    GLUtils.texSubImage2D(GLES20.GL_TEXTURE_2D, 0, op.x, op.y, bitmap)
                } catch (e: RuntimeException) {
                    Log.w(tag, "A sprite could not be uploaded", e)
                }
            }
        }
        ops.clear()
        return true
    }

    /** A transparent texture [size] pixels square (cleared through a framebuffer: its storage starts undefined). */
    private fun empty(size: Int) {
        if (texture == 0 || textureSize != size) {
            if (texture != 0) {
                ids[0] = texture
                GLES20.glDeleteTextures(1, ids, 0)
            }
            GLES20.glGenTextures(1, ids, 0)
            texture = ids[0]
            textureSize = size
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
            GLES20.glTexImage2D(
                GLES20.GL_TEXTURE_2D,
                0,
                GLES20.GL_RGBA,
                size,
                size,
                0,
                GLES20.GL_RGBA,
                GLES20.GL_UNSIGNED_BYTE,
                null,
            )
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        }
        GLES20.glGetIntegerv(GLES30.GL_DRAW_FRAMEBUFFER_BINDING, ids, 0)
        val drawTo = ids[0]
        GLES20.glGetIntegerv(GLES30.GL_READ_FRAMEBUFFER_BINDING, ids, 0)
        val readFrom = ids[0]
        GLES20.glGenFramebuffers(1, ids, 0)
        val framebuffer = ids[0]
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, framebuffer)
        GLES20.glFramebufferTexture2D(
            GLES20.GL_FRAMEBUFFER,
            GLES20.GL_COLOR_ATTACHMENT0,
            GLES20.GL_TEXTURE_2D,
            texture,
            0,
        )
        if (GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER) == GLES20.GL_FRAMEBUFFER_COMPLETE) {
            val scissor = GLES20.glIsEnabled(GLES20.GL_SCISSOR_TEST)
            GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
            GLES20.glColorMask(true, true, true, true)
            GLES20.glClearColor(0f, 0f, 0f, 0f)
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
            if (scissor) GLES20.glEnable(GLES20.GL_SCISSOR_TEST)
        } else {
            Log.w(tag, "No $size px sprite texture")
            ids[0] = texture
            GLES20.glDeleteTextures(1, ids, 0)
            texture = 0
        }
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, drawTo)
        GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, readFrom)
        ids[0] = framebuffer
        GLES20.glDeleteFramebuffers(1, ids, 0)
    }

    /** Draws [batch]; [again]: as it was sent the last time. */
    private fun draw(again: Boolean) {
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDepthMask(false)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
        // (every colour leaves the shader multiplied by its alpha, as MapLibre's own do)
        GLES20.glBlendFuncSeparate(
            GLES20.GL_ONE,
            GLES20.GL_ONE_MINUS_SRC_ALPHA,
            GLES20.GL_ONE,
            GLES20.GL_ONE_MINUS_SRC_ALPHA,
        )
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
        GLES20.glUniform1i(uAtlas, 0)
        GLES30.glBindVertexArray(vertexArray)
        if (!again) {
            val ints = batch.count * MarkerBatch.STRIDE
            if (upload.capacity() < ints) upload = buffer(batch.data.size)
            upload.clear()
            upload.put(batch.data, 0, ints)
            upload.flip()
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, vertexBuffer)
            GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, ints * 4, upload, GLES20.GL_STREAM_DRAW)
        }
        GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, batch.count)
    }

    override fun contextLost() {
        built = false
        program = 0
        vertexArray = 0
        vertexBuffer = 0
        texture = 0
        textureGeneration = -1
        seenWidth = -1.0
        laidOut = false
    }

    override fun contextDestroyed() {
        if (program != 0) GLES20.glDeleteProgram(program)
        if (vertexArray != 0) {
            ids[0] = vertexArray
            GLES30.glDeleteVertexArrays(1, ids, 0)
        }
        if (vertexBuffer != 0) {
            ids[0] = vertexBuffer
            GLES20.glDeleteBuffers(1, ids, 0)
        }
        if (texture != 0) {
            ids[0] = texture
            GLES20.glDeleteTextures(1, ids, 0)
        }
        contextLost()
    }

    private companion object {
        const val VERTEX =
            """#version 300 es
in vec4 aPos;
in vec2 aUv;
in vec4 aColor;
in vec4 aColor2;
in vec4 aParams;
out vec2 vUv;
out vec4 vColor;
out vec4 vColor2;
flat out vec4 vParams;
void main() {
    vUv = aUv;
    vColor = aColor;
    vColor2 = aColor2;
    vParams = aParams;
    gl_Position = aPos;
}
"""

        // vParams.x says what the triangle is. Lengths in vParams are framebuffer pixels.
        //  0  a flat shape: vUv.x runs from 0 on an outer edge to 1 in the middle, vUv.y is the way along the edge.
        //     vColor fills it; vColor2 draws a line vParams.y wide centred on the edge (the shape reaches half the
        //     line's width beyond it), dashed when vParams.z (period) and vParams.w (drawn part) are set.
        //  1  a sprite from the atlas at vUv, as opaque as vColor.a.
        //  2  a circle: vUv is the place from its middle, vParams.y its radius in the same unit, vParams.z the width
        //     of a ring outside it. vColor fills the circle, vColor2 draws the ring.
        const val FRAGMENT =
            """#version 300 es
precision highp float;
uniform sampler2D uAtlas;
in vec2 vUv;
in vec4 vColor;
in vec4 vColor2;
flat in vec4 vParams;
out vec4 fragColor;
void main() {
    float edge = vUv.x / max(fwidth(vUv.x), 1e-6);
    float reach = length(vUv);
    float out_ = (reach - vParams.y) / max(fwidth(reach), 1e-6);
    vec4 texel = texture(uAtlas, vUv);
    if (vParams.x < 0.5) {
        float w = vParams.y;
        float fill = clamp(edge - 0.5 * w + 0.5, 0.0, 1.0);
        float line = step(0.01, w) * (1.0 - clamp(edge - w + 0.5, 0.0, 1.0));
        if (vParams.z > 0.0) {
            float d = mod(vUv.y, vParams.z);
            line *= clamp(d + 0.5, 0.0, 1.0) * (1.0 - clamp(d - vParams.w + 0.5, 0.0, 1.0));
        }
        vec4 l = vec4(vColor2.rgb, 1.0) * (vColor2.a * line);
        vec4 f = vec4(vColor.rgb, 1.0) * (vColor.a * fill);
        fragColor = (l + f * (1.0 - l.a)) * clamp(edge, 0.0, 1.0);
    } else if (vParams.x < 1.5) {
        fragColor = texel * vColor.a;
    } else {
        float fill = clamp(0.5 - out_, 0.0, 1.0);
        float ring = step(0.01, vParams.z) * clamp(out_ + 0.5, 0.0, 1.0) * clamp(vParams.z - out_ + 0.5, 0.0, 1.0);
        fragColor = vec4(vColor.rgb, 1.0) * (vColor.a * fill) + vec4(vColor2.rgb, 1.0) * (vColor2.a * ring);
    }
}
"""
    }
}
