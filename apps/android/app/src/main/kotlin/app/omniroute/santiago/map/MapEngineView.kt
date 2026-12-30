package app.omniroute.santiago.map

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.view.Choreographer
import android.view.MotionEvent
import android.view.Surface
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
 * The map's engine (docs/map-engine.md) for an Android host. All that is decided about the map is decided in Rust. Here
 * it gets what only Android has: surfaces, fingers, files from the network, and the time of the next frame. It draws on
 * a thread of its own, so that neither waits for the other: the app's work for the map, and the map for the app's.
 *
 * It is in no window itself. The app's map has it draw into [EnginePictures]; a [SurfaceView][android.view.SurfaceView]
 * would do as well ([show], [hide]).
 */
class MapEngineView(
    private val context: Context,
    private var style: String,
    private var look: MapEngineLook,
    private val onGesture: () -> Unit = {},
    private val onFailure: () -> Unit = {},
    private val onTap: (x: Float, y: Float) -> Unit = { _, _ -> },
    private val onLook: (MapEngineLook) -> Unit = {},
    /**
     * A picture is on its way to the surfaces, right after its [onLook]. The next one is drawn once it was [taken].
     * `ground`: not only the signs over it are new. Null: nobody takes them, and each frame follows the last.
     */
    private val onPicture: ((ground: Boolean) -> Unit)? = null,
) {
    private val density = context.resources.displayMetrics.density.toDouble()
    private val thread = HandlerThread("map").apply { start() }
    private val draws = Handler(thread.looper)
    private val main = Handler(Looper.getMainLooper())
    private val files by lazy { MapFiles.of(context) }

    // ---- Of the map's thread alone ----
    private var map = 0L
    private var isDue = false
    private var visible = false
    private var active = true
    /** What it draws on: the ground, and the signs where they have a surface of their own. */
    private var lower: Surface? = null
    private var upper: Surface? = null
    /** Nothing of the ground was drawn on these surfaces yet. */
    private var fresh = true
    /** The last picture was not [taken] yet, and whether a frame was wanted since. */
    private var waits = false
    private var wanted = false
    private val pending = mutableMapOf<String, String>()
    private val questions = mutableMapOf<String, (String?) -> Unit>()
    private val calls = HashMap<Int, Call>()
    private val what = IntArray(2)
    private val place = DoubleArray(2)
    private val numbers = DoubleArray(5)
    private val onFrame = Choreographer.FrameCallback { at -> frame(at / 1e9) }

    // ---- The surfaces ----

    /**
     * Draws on [ground] from now on, and the signs on [signs], or with the ground without one. The same surfaces again:
     * they have another size (in pixels). [then], on the map's thread: those before are not used any more.
     */
    fun show(ground: Surface, signs: Surface?, width: Int, height: Int, then: () -> Unit = {}) {
        val isCalm =
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        draws.post {
            val isOther = lower !== ground || upper !== signs
            visible = true
            lower = ground
            upper = signs
            val (w, h) = width / density to height / density
            if (map == 0L) {
                map = MapEngineLibrary.open(ground, w, h, density, style, look.numbers())
                if (map == 0L) {
                    then()
                    main.post { onFailure() }
                    return@post
                }
                MapEngineLibrary.calm(map, isCalm)
                pending.forEach { (channel, json) -> MapEngineLibrary.update(map, channel, json.encodeToByteArray()) }
                pending.clear()
                if (signs != null) MapEngineLibrary.showAbove(map, signs)
            } else {
                MapEngineLibrary.resize(map, w, h, density)
                if (isOther) {
                    MapEngineLibrary.showOn(map, ground)
                    MapEngineLibrary.showAbove(map, signs)
                }
            }
            if (isOther) {
                fresh = true
                waits = false
            }
            then()
            questions.forEach { (channel, answer) -> ask(channel, answer) }
            questions.clear()
            wake()
        }
    }

    /** The surfaces go away: nothing uses them any more when this returns. */
    fun hide() = wait {
        visible = false
        if (map != 0L) {
            MapEngineLibrary.showAbove(map, null)
            MapEngineLibrary.showOn(map, null)
        }
        lower = null
        upper = null
    }

    /** The host has the last picture: the next one may come. Any thread. */
    fun taken() {
        draws.post {
            waits = false
            if (wanted) wake()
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

    /** Ends it. [then], on the map's thread: its surfaces are not used any more. */
    fun close(then: () -> Unit = {}) {
        draws.post {
            Choreographer.getInstance().removeFrameCallback(onFrame)
            calls.values.forEach(Call::cancel)
            calls.clear()
            if (map != 0L) MapEngineLibrary.close(map)
            map = 0L
            then()
        }
        thread.quitSafely()
    }

    // ---- Frames ----

    private fun wake() {
        if (isDue || map == 0L || !visible || !active) return
        wanted = waits
        if (waits) return
        isDue = true
        Choreographer.getInstance().postFrameCallback(onFrame)
    }

    private fun frame(now: Double) {
        isDue = false
        if (map == 0L || !visible || !active) return
        if (waits) {
            wanted = true
            return
        }
        val goesOn = MapEngineLibrary.frame(map, now)
        fetch()
        while (true) {
            val event = MapEngineLibrary.event(map, place)
            if (event == 0) break
            if (event == 2) main.post { onGesture() }
            if (event == TAP) {
                val (x, y) = (place[0] * density).toFloat() to (place[1] * density).toFloat()
                main.post { onTap(x, y) }
            }
        }
        MapEngineLibrary.view(map, numbers)
        val shown = MapEngineLook(numbers[0], numbers[1], numbers[2], numbers[3], numbers[4])
        if (shown != look) {
            look = shown
            main.post { onLook(shown) }
        }
        onPicture?.let { told ->
            val ground = MapEngineLibrary.groundChanged(map) || fresh
            fresh = false
            waits = true
            main.post { told(ground) }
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

    fun onTouchEvent(event: MotionEvent): Boolean {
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

    /** What a layer has ([channel], as `transit.lines`), said on the main thread; the last question of each counts. */
    fun read(channel: String, answer: (String?) -> Unit) {
        draws.post { if (map == 0L) questions[channel] = answer else ask(channel, answer) }
    }

    private fun ask(channel: String, answer: (String?) -> Unit) {
        val said = MapEngineLibrary.hit(map, channel, 0.0, 0.0)?.decodeToString()
        main.post { answer(said) }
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
