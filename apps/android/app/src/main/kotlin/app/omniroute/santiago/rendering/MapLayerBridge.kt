package app.omniroute.santiago.rendering

import android.opengl.GLES20
import android.util.Log
import kotlin.math.PI
import kotlin.math.asinh
import kotlin.math.pow
import kotlin.math.tan
import org.maplibre.android.style.layers.CustomLayer

private const val TAG = "MapLayerBridge"
private const val EARTH_RADIUS = 6_378_137.0
private const val METRES_AROUND = 2 * PI * EARTH_RADIUS

/**
 * One frame of the map as MapLibre draws it. Sizes are MapLibre's logical pixels (physical pixels divided by the pixel
 * ratio). [projection] maps world pixels to clip space: x east and y south from the north-west corner of the world at
 * this zoom ([worldX], [worldY]), z in metres up.
 */
internal class MapLayerFrame {
    internal var values = DoubleArray(SIZE)
    val width
        get() = values[0]

    val height
        get() = values[1]

    val latitude
        get() = values[2]

    val longitude
        get() = values[3]

    val zoom
        get() = values[4]

    /** Degrees clockwise from north, as CameraPosition has it. */
    val bearing
        get() = values[5]

    /** Degrees from straight down (MapLibre hands this one over in radians). */
    val pitch
        get() = Math.toDegrees(values[6])

    /** Vertical field of view in radians. */
    val fieldOfView
        get() = values[7]

    /** Column-major, element [index] of 16. */
    fun projection(index: Int) = values[8 + index]

    /** World pixels at this zoom (512 px a tile, as MapLibre counts them). */
    val worldSize
        get() = 512.0 * 2.0.pow(zoom)

    fun worldX(longitude: Double) = (longitude + 180.0) / 360.0 * worldSize

    fun worldY(latitude: Double) = (0.5 - asinh(tan(Math.toRadians(latitude))) / (2 * PI)) * worldSize

    /** World pixels a Web Mercator metre. */
    val pixelsPerMercatorMetre
        get() = worldSize / METRES_AROUND

    companion object {
        const val SIZE = 40
    }
}

/**
 * Something drawn inside MapLibre's own frame through [MapLayerBridge]. Every call arrives on MapLibre's render thread
 * with its GL context current. MapLibre promises nothing about the GL state on entry. Leave its framebuffer bound and
 * restore whatever [prepare] changes, the program included. What [render] changes MapLibre sets again by itself, and
 * the bridge sees to the program.
 */
internal interface MapLayerRenderer {
    /** The context is new, at first and after a loss: every earlier GL name is void. */
    fun contextCreated()

    /** Before MapLibre draws the frame's layers: the place for passes into framebuffers of one's own. */
    fun prepare(frame: MapLayerFrame) {}

    /** The layer's turn in the frame, with MapLibre's framebuffer bound. */
    fun render(frame: MapLayerFrame)

    /** The last [render] drew exactly what the one before it drew. */
    val repeats: Boolean
        get() = false

    /** Whether the last [render] drew anything within these pixels of the viewport (y up, ends excluded). */
    fun touches(x0: Int, y0: Int, x1: Int, y1: Int): Boolean = true

    /** The context went away with everything in it. Delete nothing. */
    fun contextLost()

    /** The context is about to go, or the layer left the style: delete what was made. */
    fun contextDestroyed()
}

/** The shader program GL draws with. */
internal interface GlProgram {
    fun current(): Int

    fun use(program: Int)
}

private class AndroidGlProgram : GlProgram {
    private val id = IntArray(1)

    override fun current(): Int {
        GLES20.glGetIntegerv(GLES20.GL_CURRENT_PROGRAM, id, 0)
        return id[0]
    }

    override fun use(program: Int) = GLES20.glUseProgram(program)
}

/**
 * Lets Kotlin draw a MapLibre style layer. MapLibre Android only takes custom layers as a native `CustomLayerHost`, so
 * a small native library (src/main/cpp) forwards its callbacks here.
 *
 * A style owns its layers and drops them when it is replaced, so ask [layer] for a new one after every style load.
 * Several layers of one bridge share the renderer and its GL objects.
 */
internal class MapLayerBridge(
    private val renderer: MapLayerRenderer,
    private val program: GlProgram = AndroidGlProgram(),
    /** The renderer threw and draws no more (told once, on the render thread). */
    private val onFailed: () -> Unit = {},
) {
    val repeats
        get() = renderer.repeats

    fun touches(x0: Int, y0: Int, x1: Int, y1: Int) = renderer.touches(x0, y0, x1, y1)

    /** Asked when the layer's turn in MapLibre's frame has come. False: it is drawn later in the frame ([replay]). */
    @Volatile var turn: (() -> Boolean)? = null
    private val frame = MapLayerFrame()
    private var hosts = 0
    private var created = false
    private var failed = false

    /** A layer to add to a style, or null where the native library is missing from the build. */
    fun layer(id: String): CustomLayer? {
        if (!available) return null
        val host = nativeCreateHost()
        if (host == 0L) return null
        return try {
            CustomLayer(id, host)
        } catch (e: RuntimeException) {
            nativeDestroyHost(host)
            Log.w(TAG, "No custom layer", e)
            null
        }
    }

    /**
     * Draws the layer once more outside MapLibre's frame, for the camera in [values] ([MapReplay], render thread).
     * Nothing without a layer that MapLibre has already given its turn.
     */
    fun replay(values: DoubleArray) {
        if (failed || !created) return
        frame.values = values
        guard { renderer.render(frame) }
    }

    private fun create() {
        if (created) return
        created = true
        guard { renderer.contextCreated() }
    }

    @Suppress("unused") // called by the native host
    private fun onInitialize() {
        hosts++
        create()
    }

    @Suppress("unused")
    private fun onPrepare(values: DoubleArray) {
        if (failed) return
        create()
        frame.values = values
        guard { renderer.prepare(frame) }
    }

    @Suppress("unused")
    private fun onRender(values: DoubleArray) {
        if (failed) return
        create()
        if (turn?.invoke() == false) return
        frame.values = values
        // After a custom layer MapLibre sets all its GL state again, except the program: when its next piece needs the
        // one it used last, it trusts its own record (DrawableGL::draw) and draws with whatever is current. Left with
        // ours, that piece of the map would be missing, and its texture units would be written into our samplers for
        // good.
        val maps = program.current()
        guard { renderer.render(frame) }
        program.use(maps)
    }

    @Suppress("unused")
    private fun onContextLost() {
        hosts = (hosts - 1).coerceAtLeast(0)
        if (!created) return
        created = false
        guard { renderer.contextLost() }
    }

    @Suppress("unused")
    private fun onDeinitialize() {
        hosts = (hosts - 1).coerceAtLeast(0)
        // Another layer of this bridge still draws with the same GL objects.
        if (hosts > 0 || !created) return
        created = false
        guard { renderer.contextDestroyed() }
    }

    // An exception must not unwind into MapLibre's render loop. Stop drawing instead.
    private inline fun guard(block: () -> Unit) {
        try {
            block()
        } catch (e: RuntimeException) {
            Log.e(TAG, "Map layer renderer failed", e)
            if (!failed) {
                failed = true
                onFailed()
            }
        }
    }

    private external fun nativeCreateHost(): Long

    private external fun nativeDestroyHost(host: Long)

    companion object {
        /** False when the native library for this device's ABI is not in the APK. */
        val available: Boolean =
            try {
                System.loadLibrary("santiagomaplayer")
                true
            } catch (e: UnsatisfiedLinkError) {
                Log.w(TAG, "Native map layer unavailable", e)
                false
            }

        /** glFramebufferTexture2DMultisampleEXT. False when the GPU lacks the extension. */
        @JvmStatic
        external fun nativeFramebufferTexture2DMultisample(
            target: Int,
            attachment: Int,
            textarget: Int,
            texture: Int,
            level: Int,
            samples: Int,
        ): Boolean

        /** glRenderbufferStorageMultisampleEXT. False when the GPU lacks the extension. */
        @JvmStatic
        external fun nativeRenderbufferStorageMultisample(
            target: Int,
            samples: Int,
            internalFormat: Int,
            width: Int,
            height: Int,
        ): Boolean
    }
}
