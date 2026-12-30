package app.omniroute.santiago.map

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.Choreographer
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Request
import okhttp3.Response

/** What the map looks at. Degrees, but for the zoom. */
data class MapEngineLook(
    val lon: Double,
    val lat: Double,
    val zoom: Double,
    val bearing: Double = 0.0,
    val pitch: Double = 0.0,
) {
    internal fun numbers() = doubleArrayOf(lon, lat, zoom, bearing, pitch)
}

/**
 * The map's engine (docs/map-engine.md) in a view. All that is decided about the map is decided in Rust. Here it gets
 * what only Android has: a surface, fingers, files from the network, and the time of the next frame. It draws on a
 * thread of its own, so that neither waits for the other: the app's work for the map, and the map for the app's.
 */
@SuppressLint("ViewConstructor")
class MapEngineView(
    context: Context,
    private var style: String,
    private var look: MapEngineLook,
    private val onGesture: () -> Unit = {},
    private val onFailure: () -> Unit = {},
    private val onTap: (x: Float, y: Float) -> Unit = { _, _ -> },
    private val onLook: (MapEngineLook) -> Unit = {},
) : SurfaceView(context), SurfaceHolder.Callback {
    private val density = resources.displayMetrics.density.toDouble()
    private val thread = HandlerThread("map").apply { start() }
    private val draws = Handler(thread.looper)
    private val files by lazy { MapFiles.of(context) }

    // ---- Of the map's thread alone ----
    private var map = 0L
    private var isDue = false
    private var visible = false
    private var active = true
    private val pending = mutableMapOf<String, String>()
    private val calls = HashMap<Int, Call>()
    private val what = IntArray(2)
    private val place = DoubleArray(2)
    private val numbers = DoubleArray(5)
    private val onFrame = Choreographer.FrameCallback { at -> frame(at / 1e9) }

    init {
        holder.addCallback(this)
    }

    // ---- The surface ----

    override fun surfaceCreated(holder: SurfaceHolder) = Unit

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        val surface = holder.surface
        val isCalm =
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        // (waited for: a surface without its first picture is black)
        wait {
            visible = true
            val (w, h) = width / density to height / density
            if (map == 0L) {
                map = MapEngineLibrary.open(surface, w, h, density, style, look.numbers())
                if (map == 0L) {
                    post { onFailure() }
                    return@wait
                }
                MapEngineLibrary.calm(map, isCalm)
                pending.forEach { (channel, json) -> MapEngineLibrary.update(map, channel, json.encodeToByteArray()) }
                pending.clear()
            } else {
                MapEngineLibrary.resize(map, w, h, density)
                MapEngineLibrary.showOn(map, surface)
            }
            frame(SystemClock.uptimeMillis() / 1e3)
        }
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        // (it is gone when this returns)
        wait {
            visible = false
            if (map != 0L) MapEngineLibrary.showOn(map, null)
        }
    }

    private fun wait(work: () -> Unit) {
        val done = CountDownLatch(1)
        val isPosted = draws.post {
            try {
                work()
            } finally {
                done.countDown()
            }
        }
        if (isPosted) done.await()
    }

    /** Ends it: the view shows nothing any more. */
    fun close() {
        draws.post {
            Choreographer.getInstance().removeFrameCallback(onFrame)
            calls.values.forEach(Call::cancel)
            calls.clear()
            if (map != 0L) MapEngineLibrary.close(map)
            map = 0L
        }
        thread.quitSafely()
    }

    // ---- Frames ----

    private fun wake() {
        if (isDue || map == 0L || !visible || !active) return
        isDue = true
        Choreographer.getInstance().postFrameCallback(onFrame)
    }

    private fun frame(now: Double) {
        isDue = false
        if (map == 0L || !visible || !active) return
        val goesOn = MapEngineLibrary.frame(map, now)
        fetch()
        while (true) {
            val event = MapEngineLibrary.event(map, place)
            if (event == 0) break
            if (event == 2) post { onGesture() }
            if (event == TAP) {
                val (x, y) = (place[0] * density).toFloat() to (place[1] * density).toFloat()
                post { onTap(x, y) }
            }
        }
        MapEngineLibrary.view(map, numbers)
        val shown = MapEngineLook(numbers[0], numbers[1], numbers[2], numbers[3], numbers[4])
        if (shown != look) {
            look = shown
            post { onLook(shown) }
        }
        if (goesOn) wake()
    }

    // ---- Files ----

    private fun fetch() {
        while (true) {
            val address = MapEngineLibrary.ask(map, what)
            val id = what[1]
            when (what[0]) {
                0 -> return
                DROP -> calls.remove(id)?.cancel()
                else -> address?.let { load(id, it) }
            }
        }
    }

    private fun load(id: Int, address: String) {
        val call = files.client.newCall(Request.Builder().url(address).build())
        calls[id] = call
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) = answer(id, call, null, true)

                override fun onResponse(call: Call, response: Response) {
                    val isThere = response.isSuccessful && response.code != NOTHING
                    val file =
                        try {
                            response.use { if (isThere) it.body?.bytes() else null }
                        } catch (e: IOException) {
                            Log.i("map", "a file broke off", e)
                            return answer(id, call, null, true)
                        }
                    answer(id, call, file, response.code >= SERVER_FAILS || response.code == TOO_MANY)
                }
            },
        )
    }

    private fun answer(id: Int, call: Call, file: ByteArray?, failed: Boolean) {
        draws.post {
            if (map == 0L || !calls.remove(id, call)) return@post
            MapEngineLibrary.answer(map, id, file, failed)
            wake()
            // (it is asked for again some seconds later, which a map at rest would not notice)
            if (failed) draws.postDelayed(::wake, TimeUnit.SECONDS.toMillis(RETRY_S))
        }
    }

    // ---- What it is told ----

    @SuppressLint(
        "ClickableViewAccessibility",
    ) // (a tap means a place on the map: what stands there is read out by the views over it)
    override fun onTouchEvent(event: MotionEvent): Boolean {
        val now = event.eventTime / 1e3
        val index = event.actionIndex
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN,
            MotionEvent.ACTION_POINTER_DOWN -> finger(DOWN, event, index, now)
            MotionEvent.ACTION_MOVE -> repeat(event.pointerCount) { finger(MOVED, event, it, now) }
            MotionEvent.ACTION_UP,
            MotionEvent.ACTION_POINTER_UP -> finger(UP, event, index, now)
            MotionEvent.ACTION_CANCEL -> finger(TAKEN, event, 0, now)
        }
        return true
    }

    private fun finger(what: Int, event: MotionEvent, index: Int, now: Double) {
        val id = event.getPointerId(index).toLong()
        val (x, y) = event.getX(index) / density to event.getY(index) / density
        tell { MapEngineLibrary.finger(map, what, id, x, y, now) }
    }

    private fun tell(what: () -> Unit) {
        draws.post {
            if (map != 0L) {
                what()
                wake()
            }
        }
    }

    fun update(channel: String, json: String) {
        draws.post {
            if (map == 0L) pending[channel] = json
            else if (MapEngineLibrary.update(map, channel, json.encodeToByteArray())) wake()
        }
    }

    fun hit(channel: String, x: Float, y: Float): String? {
        var result: ByteArray? = null
        wait { if (map != 0L) result = MapEngineLibrary.hit(map, channel, x / density, y / density) }
        return result?.decodeToString()
    }

    fun running(on: Boolean) {
        draws.post {
            active = on
            if (on) wake()
        }
    }

    fun show(style: String) = draws.post {
        if (this.style == style) return@post
        this.style = style
        if (map != 0L) MapEngineLibrary.style(map, style)
        wake()
    }

    /** [seconds]: 0: at once. */
    fun go(to: MapEngineLook, seconds: Double = 0.0) {
        draws.post {
            if (map == 0L) look = to
            else {
                MapEngineLibrary.go(map, to.numbers(), seconds)
                wake()
            }
        }
    }

    fun tilt(on: Boolean) = tell { MapEngineLibrary.tilt(map, on) }

    private companion object {
        const val TAP = 1
        const val DROP = 2
        const val DOWN = 0
        const val MOVED = 1
        const val UP = 2
        const val TAKEN = 3
        const val NOTHING = 204
        const val TOO_MANY = 429
        const val SERVER_FAILS = 500
        const val RETRY_S = 3L
    }
}
