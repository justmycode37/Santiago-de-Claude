package app.omniroute.santiago.map

import android.annotation.SuppressLint
import android.content.Context
import android.database.ContentObserver
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.Choreographer
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import app.omniroute.santiago.kante.EngineLibrary
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.network.SharedHttp
import java.io.IOException
import java.util.concurrent.CountDownLatch
import kante.v1.Coord
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Request
import okhttp3.Response

/** What a hand does to the map. */
enum class MapHand {
    DRAGS,
    ZOOMS,
    TURNS,
    TILTS,
}

/** How the camera gets somewhere (`kante_map_travel`). */
enum class MapWay {
    AT_ONCE,
    /** Straight there, in the seconds given. */
    GLIDES,
    /** In a flight of so many seconds at most; 0: the usual. */
    FLIES,
    /** As suits the way. */
    SUITS,
    /** The same, but only if it is not seen already. */
    REVEALS,
}

/** What the map says, on the main thread. */
interface MapEngineEvents {
    /** The map as it was drawn last: its camera has moved, or it has got further. */
    fun onLook(now: MapNow) = Unit

    /** The camera begins to move, whoever moves it, or it has come to rest, after the last [onLook] of it. */
    fun onMotion(moving: Boolean) = Unit

    /** A hand begins to move the map. */
    fun onHand(hand: MapHand) = Unit

    /** The camera went along with something ([MapEngineView.follow]), and a hand took it away. */
    fun onReleased() = Unit

    fun onTap(x: Float, y: Float) = Unit

    /** With [MapState.FAILED]: why. */
    fun onState(state: MapState, error: String?) = Unit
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
    look: MapEngineLook,
    private val events: MapEngineEvents,
) : SurfaceView(context), SurfaceHolder.Callback2 {
    private val density = resources.displayMetrics.density.toDouble()
    private val thread = HandlerThread("map").apply { start() }
    private val draws = Handler(thread.looper)
    private val main = Handler(Looper.getMainLooper())
    private var closed = false
    private val shown = HashMap<String, String?>()

    /** The map after its last frame; none before the first. Main thread. */
    var now: MapNow? = null
        private set

    // ---- Of the map's thread alone ----
    private var map = 0L
    private var isDue = false
    private var visible = false
    private var active = true
    private val calls = HashMap<Int, Call>()
    private val what = IntArray(2)
    private val place = DoubleArray(2)
    private var last: MapNow? = null
    private val onFrame = Choreographer.FrameCallback { at -> frame(at / 1e9) }
    private val alarm = Runnable { wake() }

    private val calmChanged =
        object : ContentObserver(main) {
            override fun onChange(selfChange: Boolean) = tellCalm()
        }

    init {
        holder.addCallback(this)
        // (it has no surface yet, and keeps what it is told until then)
        draws.post {
            if (EngineLibrary.isThere) map = MapEngineLibrary.open(null, 1.0, 1.0, density, this.style, look.numbers())
            if (map == 0L) main.post { if (!closed) events.onState(MapState.FAILED, "the app's library is not there") }
        }
        tellCalm()
        val scale = Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE)
        context.contentResolver.registerContentObserver(scale, false, calmChanged)
    }

    /** Animations switched off: nothing glides, from now on. */
    private fun tellCalm() {
        val isCalm =
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        tell { MapEngineLibrary.calm(map, isCalm) }
    }

    // ---- The surface ----

    override fun surfaceCreated(holder: SurfaceHolder) = Unit

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        val surface = holder.surface
        draws.post {
            visible = true
            if (map == 0L) return@post
            MapEngineLibrary.resize(map, width / density, height / density, density)
            MapEngineLibrary.showOn(map, surface)
            frame(SystemClock.uptimeMillis() / 1e3)
        }
    }

    override fun surfaceRedrawNeeded(holder: SurfaceHolder) = Unit

    /** The window is shown when the picture is there, and nothing waits for it on the main thread. */
    override fun surfaceRedrawNeededAsync(holder: SurfaceHolder, drawn: Runnable) {
        if (!draws.post(drawn)) drawn.run()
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
        closed = true
        context.contentResolver.unregisterContentObserver(calmChanged)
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

    private fun frame(at: Double) {
        isDue = false
        if (map == 0L || !visible || !active) return
        val goesOn = MapEngineLibrary.frame(map, at)
        fetch()
        val happened = events()
        val numbers = DoubleArray(MapNow.NUMBERS)
        MapEngineLibrary.now(map, numbers)
        val seen = MapNow(numbers, density)
        val before = last
        if (seen != before || happened.isNotEmpty()) {
            last = seen
            val error = if (seen.state == MapState.FAILED) MapEngineLibrary.error(map) else null
            main.post { if (!closed) say(seen, before?.state, error, happened) }
        }
        draws.removeCallbacks(alarm)
        if (goesOn) wake()
        // (nothing moves, but a file is to be asked for again, or the camera goes back to what it follows)
        else if (seen.due > 0) draws.postDelayed(alarm, ((seen.due - at) * 1e3).toLong().coerceAtLeast(0) + 1)
    }

    private class Happened(val what: Int, val x: Double, val y: Double)

    private fun events(): List<Happened> {
        var what = MapEngineLibrary.event(map, place)
        if (what == 0) return emptyList()
        val all = ArrayList<Happened>(2)
        while (what != 0) {
            all.add(Happened(what, place[0], place[1]))
            what = MapEngineLibrary.event(map, place)
        }
        return all
    }

    private fun say(seen: MapNow, before: MapState?, error: String?, happened: List<Happened>) {
        now = seen
        var rests = false
        for (e in happened) {
            when (e.what) {
                TAP -> events.onTap((e.x * density).toFloat(), (e.y * density).toFloat())
                HAND -> events.onHand(MapHand.entries[e.x.toInt()])
                STARTS -> events.onMotion(true)
                RESTS -> rests = true
                RELEASED -> events.onReleased()
            }
        }
        events.onLook(seen)
        if (rests) events.onMotion(false)
        if (seen.state != before) events.onState(seen.state, error)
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
        val call = SharedHttp.client.newCall(Request.Builder().url(address).build())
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

    fun update(channel: String, json: String) = tell {
        MapEngineLibrary.update(map, channel, json.encodeToByteArray())
    }

    /**
     * What of each layer is at a point, by the last picture: [then] gets it on the main thread, which does not wait for
     * it. What it is told before that comes first.
     */
    fun pick(channels: List<String>, x: Float, y: Float, then: (Map<String, String>) -> Unit) {
        val isPosted = draws.post {
            val found = HashMap<String, String>()
            if (map != 0L) for (c in channels) at(c, x / density, y / density)?.let { found[c] = it }
            main.post { then(found) }
        }
        if (!isPosted) main.post { then(emptyMap()) }
    }

    /** All that a layer showed when this was last called, for who asks again and again: a screen reader. */
    fun shows(channel: String): String? {
        draws.post {
            val all = if (map == 0L) null else at(channel, -1.0, -1.0)
            main.post { shown[channel] = all }
        }
        return shown[channel]
    }

    private fun at(channel: String, x: Double, y: Double) = MapEngineLibrary.hit(map, channel, x, y)?.decodeToString()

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

    // ---- The camera ----

    /** Goes there. [covered]: what covers the edges there, pixels from left, top, right and bottom; null: as now. */
    fun travel(to: MapEngineLook, covered: IntArray? = null, how: MapWay = MapWay.AT_ONCE, seconds: Double = 0.0) =
        tell {
            MapEngineLibrary.travel(map, to.numbers(), covered?.let(::points), how.ordinal, seconds)
        }

    /** Goes along with a place, to be told again as that moves on. [seconds] until it is there, about. */
    fun follow(at: Coord, zoom: Double, covered: IntArray, seconds: Double) = tell {
        MapEngineLibrary.follow(map, at.lon, at.lat, zoom, points(covered), seconds)
    }

    fun letGo() = tell { MapEngineLibrary.follow(map, Double.NaN, Double.NaN, Double.NaN, null, 0.0) }

    /** Something else covers the edges, and the picture stays where it is. */
    fun recentre(covered: DoubleArray) = tell {
        MapEngineLibrary.recentre(map, DoubleArray(4) { covered[it] / density })
    }

    /** What was in the middle is seen so many pixels from it. */
    fun pan(dx: Float, dy: Float) = tell { MapEngineLibrary.pan(map, dx / density, dy / density, 0.0) }

    /** So many steps nearer about a point. */
    fun zoom(steps: Double, x: Float, y: Float, seconds: Double) = tell {
        MapEngineLibrary.zoom(map, steps, x / density, y / density, seconds, SystemClock.uptimeMillis() / 1e3)
    }

    fun tilt(on: Boolean) = tell { MapEngineLibrary.tilt(map, on) }

    private fun points(pixels: IntArray) = DoubleArray(4) { pixels[it] / density }

    private companion object {
        const val TAP = 1
        const val HAND = 2
        const val STARTS = 5
        const val RESTS = 6
        const val RELEASED = 7
        const val DROP = 2
        const val DOWN = 0
        const val MOVED = 1
        const val UP = 2
        const val TAKEN = 3
        const val NOTHING = 204
        const val TOO_MANY = 429
        const val SERVER_FAILS = 500
    }
}
