package app.omniroute.santiago.map

import android.content.Context
import android.content.res.AssetManager
import android.database.ContentObserver
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.Choreographer
import android.view.InputDevice
import android.view.MotionEvent
import android.view.Surface
import app.omniroute.santiago.kante.EngineLibrary
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.tracking.LL
import java.io.DataInputStream
import java.io.IOException
import java.io.InputStream
import java.util.Base64
import java.util.concurrent.CountDownLatch
import kante.v1.Coord
import kante.v1.VehiclesRequest
import kante.v1.VehiclesResponse
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Request
import okhttp3.Response
import org.json.JSONObject

/** What a hand does to the map. */
enum class MapHand {
    DRAGS,
    ZOOMS,
    TURNS,
    TILTS,
}

/** Whom the camera goes along with (docs/map-engine.md, "Along with somebody"), as the engine numbers them. */
enum class MapFollows {
    NOBODY,
    /** Where the traveller is; and turned as they are. */
    HERE,
    FACING,
    VEHICLE,
    /** The trip that is followed; and that before anybody knows where they are on it. */
    TRIP,
    START,
    /** A trip goes on, and a hand or something else has the map. */
    AWAY;

    val isTraveller
        get() = this == HERE || this == FACING || isTrip

    val isTrip
        get() = this == TRIP || this == START
}

/** What the camera is told to go along with. */
enum class MapAlong(internal val wireJson: String) {
    /** The button that leads to the traveller: again, and the map turns with them. During a trip it leads to that. */
    PRESS("\"press\""),
    HERE("""{"follow":{"who":"here"}}"""),
    FACING("""{"follow":{"who":"facing"}}"""),
    /** One that is not known yet takes the camera by itself as soon as it is. */
    TRIP("""{"follow":{"who":"trip"}}"""),
    NOBODY("""{"follow":{"who":"nobody"}}"""),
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

/** What becomes of something a finger has hold of ([MapEngineView.grip]). */
sealed interface MapHeld {
    data class Carried(val at: Coord) : MapHeld

    data class Dropped(val at: Coord) : MapHeld

    /** It stands where it did. [tapped]: it was not moved at all. */
    data class PutBack(val tapped: Boolean) : MapHeld
}

/** What the map says, on the main thread. */
interface MapEngineEvents {
    /** The map as it was drawn last: its camera has moved, or it has got further. */
    fun onLook(now: MapNow) = Unit

    /** The camera begins to move, whoever moves it, or it has come to rest, after the last [onLook] of it. */
    fun onMotion(moving: Boolean) = Unit

    /** A hand begins to move the map. */
    fun onHand(hand: MapHand) = Unit

    /** The camera goes along with somebody else from now on, or with nobody. */
    fun onFollows(who: MapFollows) = Unit

    fun onHeld(now: MapHeld) = Unit

    fun onTap(x: Float, y: Float) = Unit

    /** A frame was drawn in which the camera stood still: something moves on the map. Not for each of them. */
    fun onStep() = Unit

    /** It has other vehicles than before, or knows more of them (`vehicles.…` in docs/map-engine.md). */
    fun onVehicles() = Unit

    /** What the map asked about vehicles was answered, or could not be. */
    fun onAsked(answered: Boolean) = Unit

    /** With [MapState.FAILED]: why. */
    fun onState(state: MapState, error: String?) = Unit
}

/** A file that comes with the app, or its bytes from one to before another (docs/map-engine.md, "Files of the app"). */
private val OWN = Regex("app:([^#]+)(?:#(\\d+)-(\\d+))?")
/** A question for the engine on this phone: a [VehiclesRequest] follows. */
private const val ASKS = "kante:vehicles/"

/**
 * The map's engine (docs/map-engine.md) for an Android host. All that is decided about the map is decided in Rust. Here
 * it gets what only Android has: surfaces, fingers, files from the network, and the time of the next frame. It draws on
 * a thread of its own, so that neither waits for the other: the app's work for the map, and the map for the app's.
 *
 * It is in no window itself: it draws on the surface that its host hands to it ([show], [hide]).
 */
internal class MapEngineView(
    private val context: Context,
    private var style: String,
    look: MapEngineLook,
    private val events: MapEngineEvents,
    /** Who has a say before each frame. */
    private val rider: MapRider? = null,
    /** Answers what the map asks about vehicles, on this phone. */
    private val vehicles: suspend (VehiclesRequest) -> VehiclesResponse = { throw IOException("nobody knows") },
) {
    private val density = context.resources.displayMetrics.density.toDouble()
    private val thread = HandlerThread("map").apply { start() }
    private val draws = Handler(thread.looper)
    private val main = Handler(Looper.getMainLooper())
    private val files by lazy { MapFiles.of(context) }
    private val asking = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var closed = false
    private val shown = HashMap<String, String?>()
    private val toldAlong = HashMap<String, String>()

    /** The map after its last frame; none before the first. Main thread. */
    var now: MapNow? = null
        private set

    // ---- Of the map's thread alone ----
    private var map = 0L
    private var isDue = false
    private var visible = false
    private var active = true
    private var on: Surface? = null
    private val questions = HashMap<String, (String?) -> Unit>()
    private val calls = HashMap<Int, Call>()
    private val what = IntArray(2)
    private val place = DoubleArray(2)
    private var last: MapNow? = null
    private var watched: Pair<String, (String) -> Unit>? = null
    private var lookedAt = 0.0
    private var told: String? = null
    private var isRefused = false
    private var sawAt = 0.0
    private var steppedAt = 0.0
    private val onFrame = Choreographer.FrameCallback { at -> frame(at / 1e9) }
    private val alarm = Runnable { wake() }

    private val calmChanged =
        object : ContentObserver(main) {
            override fun onChange(selfChange: Boolean) = tellCalm()
        }

    init {
        // (it has no surface yet, and keeps what it is told until then)
        draws.post {
            if (EngineLibrary.isThere) map = MapEngineLibrary.open(density, this.style, look.numbers())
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

    /** Draws on [surface] from now on. The same one again: it has another size (in pixels). */
    fun show(surface: Surface, width: Int, height: Int) {
        draws.post {
            visible = true
            if (map != 0L) {
                MapEngineLibrary.resize(map, width / density, height / density, density)
                if (on !== surface) MapEngineLibrary.showOn(map, surface)
            }
            on = surface
            questions.forEach { (channel, answer) -> ask(channel, answer) }
            questions.clear()
            wake()
        }
    }

    /** The surface goes away: nothing uses it any more when this returns. */
    fun hide() = wait {
        visible = false
        if (map != 0L) MapEngineLibrary.showOn(map, null)
        on = null
    }

    /** Draws at once. [then], on the map's thread: it is done, or cannot be. */
    fun draw(then: Runnable) {
        val isPosted = draws.post {
            Choreographer.getInstance().removeFrameCallback(onFrame)
            frame(System.nanoTime() / 1e9)
            then.run()
        }
        if (!isPosted) then.run()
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

    /** Ends it. */
    fun close() {
        closed = true
        asking.cancel()
        context.contentResolver.unregisterContentObserver(calmChanged)
        draws.post {
            Choreographer.getInstance().removeFrameCallback(onFrame)
            draws.removeCallbacks(alarm)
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
        rider?.let { ride(it, at) }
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
        } else if (goesOn && at - steppedAt > STEP_S) {
            steppedAt = at
            main.post { if (!closed) events.onStep() }
        }
        if (!goesOn || at - lookedAt > LOOK_S) look(at)
        draws.removeCallbacks(alarm)
        if (goesOn) wake()
        // (nothing moves, but a file is to be asked for again, or the camera goes back to what it follows)
        else if (seen.due > 0) draws.postDelayed(alarm, ((seen.due - at) * 1e3).toLong().coerceAtLeast(0) + 1)
    }

    private fun ride(rider: MapRider, at: Double) {
        rider.tells(isRefused)?.let { isRefused = !MapEngineLibrary.update(map, LIVE, it.encodeToByteArray()) }
        if (at - sawAt < SEES_S) return
        sawAt = at
        rider.sees(at("vehicles.shown", -1.0, -1.0), at(ALONG, -1.0, -1.0))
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
                FOLLOWS -> MapFollows.entries.getOrNull(e.x.toInt())?.let(events::onFollows)
                CARRIED -> if (e.x.isFinite()) events.onHeld(MapHeld.Carried(coord(e.y, e.x)))
                DROPPED -> events.onHeld(MapHeld.Dropped(coord(e.y, e.x)))
                PUT_BACK -> events.onHeld(MapHeld.PutBack(tapped = e.x > 0))
                VEHICLES -> events.onVehicles()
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
        if (address.startsWith(ASKS)) return loadVehicles(id, address.substring(ASKS.length))
        OWN.matchEntire(address)?.destructured?.let { (name, from, to) ->
            return loadOwn(id, name, if (to.isEmpty()) null else from.toLong() until to.toLong())
        }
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

    private fun loadOwn(id: Int, name: String, part: LongRange?) {
        val from = map
        files.client.dispatcher.executorService.execute {
            val file =
                try {
                    context.assets.read(name, part)
                } catch (_: IOException) {
                    null
                }
            answer(id, from, file, false)
        }
    }

    private fun loadVehicles(id: Int, question: String) {
        val from = map
        asking.launch {
            val answer =
                try {
                    vehicles(VehiclesRequest.parseFrom(Base64.getUrlDecoder().decode(question))).toByteArray()
                } catch (_: IOException) {
                    null
                }
            answer(id, from, answer, answer == null)
            main.post { if (!closed) events.onAsked(answer != null) }
        }
    }

    private fun answer(id: Int, from: Long, file: ByteArray?, failed: Boolean) {
        draws.post {
            if (map == 0L || map != from) return@post
            MapEngineLibrary.answer(map, id, file, failed)
            wake()
        }
    }

    private fun answer(id: Int, call: Call, file: ByteArray?, failed: Boolean) {
        draws.post {
            if (map == 0L || !calls.remove(id, call)) return@post
            MapEngineLibrary.answer(map, id, file, failed)
            wake()
        }
    }

    // ---- What it is told ----

    fun onTouchEvent(event: MotionEvent): Boolean {
        val now = event.eventTime / 1e3
        val index = event.actionIndex
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN,
            MotionEvent.ACTION_POINTER_DOWN -> finger(if (event.turns()) TURNS else DOWN, event, index, now)
            MotionEvent.ACTION_MOVE -> repeat(event.pointerCount) { finger(MOVED, event, it, now) }
            MotionEvent.ACTION_UP,
            MotionEvent.ACTION_POINTER_UP -> finger(UP, event, index, now)
            MotionEvent.ACTION_CANCEL -> finger(TAKEN, event, 0, now)
        }
        return true
    }

    /** A mouse with its second button down. */
    private fun MotionEvent.turns() =
        isFromSource(InputDevice.SOURCE_MOUSE) && buttonState and MotionEvent.BUTTON_SECONDARY != 0

    /** A mouse's wheel, up: nearer to where it points. */
    fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (event.actionMasked != MotionEvent.ACTION_SCROLL || !event.isFromSource(InputDevice.SOURCE_CLASS_POINTER))
            return false
        val (x, y) = event.x / density to event.y / density
        val across = event.getAxisValue(MotionEvent.AXIS_HSCROLL) * NOTCH
        val down = -event.getAxisValue(MotionEvent.AXIS_VSCROLL) * NOTCH
        val now = event.eventTime / 1e3
        tell { MapEngineLibrary.wheel(map, x, y, across, down, now) }
        return true
    }

    private fun finger(what: Int, event: MotionEvent, index: Int, now: Double) {
        val id = event.getPointerId(index).toLong()
        val (x, y) = event.getX(index) / density to event.getY(index) / density
        tell { MapEngineLibrary.finger(map, what, id, x, y, now) }
    }

    private fun tell(what: () -> Unit) {
        if (closed) return // (who shares the map says goodbye after it)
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

    /**
     * What a layer has ([channel], as `transit`), or all of its marks that were seen in the last frame (`transit`):
     * [answer] gets it on the main thread. Before there is a map it waits; the last question of each counts.
     */
    fun read(channel: String, answer: (String?) -> Unit) {
        draws.post { if (on == null) questions[channel] = answer else ask(channel, answer) }
    }

    /** The vehicles round a place, for the rules of the one that somebody sits in; NaN: only that one. */
    fun near(at: LL, answer: (String?) -> Unit) {
        draws.post { ask("vehicles.near", answer, at.lon, at.lat) }
    }

    private fun ask(channel: String, answer: (String?) -> Unit, x: Double = -1.0, y: Double = -1.0) {
        val said = if (map == 0L) null else at(channel, x, y)
        main.post { answer(said) }
    }

    /** All that a layer showed when this was last called, for who asks again and again: a screen reader. */
    fun shows(channel: String): String? {
        draws.post {
            val all = if (map == 0L) null else at(channel, -1.0, -1.0)
            main.post { shown[channel] = all }
        }
        return shown[channel]
    }

    /** What a layer has to say ([channel], as `levels.state`), now and whenever it changes: on the main thread. */
    fun watch(channel: String, then: (String) -> Unit) {
        draws.post { watched = channel to then }
    }

    private fun look(at: Double) {
        lookedAt = at
        val (channel, then) = watched ?: return
        val said = at(channel, -1.0, -1.0)?.takeIf { it != told } ?: return
        told = said
        main.post { if (!closed) then(said) }
    }

    private fun at(channel: String, x: Double, y: Double) = MapEngineLibrary.hit(map, channel, x, y)?.decodeToString()

    fun running(on: Boolean) {
        draws.post {
            active = on
            if (on) wake() else rider?.sees(null, null)
        }
    }

    /** The phone is short of memory, or the app is not seen any more. */
    fun trim() {
        draws.post { if (map != 0L) MapEngineLibrary.trim(map) }
    }

    fun show(style: String) = draws.post {
        if (this.style == style) return@post
        this.style = style
        if (map != 0L) MapEngineLibrary.style(map, style)
        wake()
    }

    // ---- The camera ----

    /** Goes there, and stays there while something comes over the map ([cover]). */
    fun travel(to: MapEngineLook, how: MapWay = MapWay.AT_ONCE, seconds: Double = 0.0) = tell {
        MapEngineLibrary.travel(map, to.numbers(), how.ordinal, seconds)
    }

    /**
     * The same, to where all [places] are seen, no nearer than [nearest]. [apart]: dp between them and what covers the
     * edges. [bearing]: NaN is as now.
     */
    fun fit(
        places: List<Coord>,
        apart: DoubleArray,
        nearest: Double,
        bearing: Double,
        how: MapWay,
        seconds: Double,
    ) = tell { MapEngineLibrary.fit(map, places.numbers(), apart, nearest, bearing, how.ordinal, seconds) }

    /** From now on it goes along with them. */
    fun goAlong(with: MapAlong) = update(ALONG, with.wireJson)

    /** …with a vehicle. [near]: it was not chosen where the map is, which goes near it. */
    fun goAlong(vehicle: String, near: Boolean) {
        // (it forgets where the last one was)
        toldAlong.remove("at")
        val who = JSONObject().put("who", "vehicle").put("id", vehicle).put("near", near)
        update(ALONG, JSONObject().put("follow", who).toString())
    }

    /**
     * What the camera has to know of those it goes along with: `here`, `compass`, `trip` (in the words of the rules)
     * and `at`, the vehicle's place while the map has none such. null: nobody knows.
     */
    fun tellAlong(what: String, known: JSONObject?) =
        tellAlong(what, JSONObject().put(what, known ?: JSONObject.NULL).toString())

    fun tellAlong(what: String, message: String) {
        if (toldAlong.put(what, message) != message) update(ALONG, message)
    }

    /** What lies over the edges now, dp from left, top, right and bottom. */
    fun cover(edges: DoubleArray) = tell { MapEngineLibrary.cover(map, edges) }

    /** What is chosen on the map stays in sight; null: nothing is. */
    fun choose(at: Coord?, isNew: Boolean) = tell {
        MapEngineLibrary.choose(map, at?.lon ?: Double.NaN, at?.lat ?: Double.NaN, isNew)
    }

    /** The finger that has just come down has hold of what stands at a place ([MapEngineEvents.onHeld]). */
    fun grip(at: Coord) = tell { MapEngineLibrary.grip(map, at.lon, at.lat) }

    /** What was in the middle is seen so many pixels from it. */
    fun pan(dx: Float, dy: Float) = tell { MapEngineLibrary.pan(map, dx / density, dy / density, 0.0) }

    /** So many steps nearer about a point. */
    fun zoom(steps: Double, x: Float, y: Float, seconds: Double) = tell {
        MapEngineLibrary.zoom(map, steps, x / density, y / density, seconds, SystemClock.uptimeMillis() / 1e3)
    }

    fun tilt(on: Boolean) = tell { MapEngineLibrary.tilt(map, on) }

    private companion object {
        const val ALONG = "along"
        const val LIVE = "live"
        const val TAP = 1
        const val HAND = 2
        const val STARTS = 5
        const val RESTS = 6
        const val FOLLOWS = 7
        const val CARRIED = 8
        const val DROPPED = 9
        const val PUT_BACK = 10
        const val VEHICLES = 11
        const val DROP = 2
        /** Seconds between two looks at what is watched while the map moves. */
        const val LOOK_S = 0.1
        /** Seconds between two looks at where the vehicles are drawn: a fix comes once a second. */
        const val SEES_S = 0.25
        const val STEP_S = 0.08
        const val DOWN = 0
        const val MOVED = 1
        const val UP = 2
        const val TAKEN = 3
        const val TURNS = 4
        const val NOTCH = 100.0
        const val NOTHING = 204
        const val TOO_MANY = 429
        const val SERVER_FAILS = 500
    }
}

/** All of a file, or [part] of it: read where it lies if it is not compressed, as in build.gradle. */
internal fun AssetManager.read(name: String, part: LongRange?): ByteArray {
    if (part == null) return open(name).use { it.readBytes() }
    val bytes = ByteArray((part.last - part.first + 1).toInt())
    openFd(name).use { file ->
        if (part.last >= file.length) throw IOException("$name has no $part")
        file.createInputStream().use {
            DataInputStream(it).run {
                skipFully(part.first)
                readFully(bytes)
            }
        }
    }
    return bytes
}

private fun InputStream.skipFully(bytes: Long) {
    var left = bytes
    while (left > 0) {
        val gone = skip(left)
        if (gone <= 0) throw IOException("It ends before that")
        left -= gone
    }
}
