package app.omniroute.santiago.kante

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.ComponentCallbacks2
import android.content.Context
import android.os.Build
import app.omniroute.santiago.BuildConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONException
import org.json.JSONObject

/** Action to take on the on-device engine for a given [ComponentCallbacks2] trim level. */
internal enum class TrimAction {
    Ignore,
    Rest,
    CloseForeground,
    CloseBackground,
    CloseBackgroundHard,
}

@Suppress("DEPRECATION")
internal fun trimAction(level: Int, inFront: Boolean): TrimAction =
    when {
        level == ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN -> TrimAction.Ignore
        // (one of the levels for the background that comes late: the app is back in front)
        level >= ComponentCallbacks2.TRIM_MEMORY_COMPLETE ->
            if (inFront) TrimAction.Ignore else TrimAction.CloseBackgroundHard
        level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND ->
            if (inFront) TrimAction.Ignore else TrimAction.CloseBackground
        level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL -> TrimAction.CloseForeground
        level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW -> TrimAction.Rest
        else -> TrimAction.Ignore
    }

/**
 * How often the app ended unasked with the engine open and in front, as it does when it takes too much memory: twice in
 * a week, and it is left alone for one.
 */
internal data class EngineEnds(
    val isOpen: Boolean = false,
    val times: Int = 0,
    val sinceMs: Long = 0,
    val build: Int = 0,
) {
    val isTooOften
        get() = times >= MOST

    /**
     * The app starts. [isOpen] says that it ended with the engine open; [unasked]: and not because somebody ended it.
     * Another build has its own chance (and to install it ended the one before).
     */
    fun started(nowMs: Long, build: Int, unasked: () -> Boolean): EngineEnds {
        val now =
            if (nowMs - sinceMs !in 0..WEEK_MS || build != this.build) EngineEnds(false, 0, nowMs, build) else this
        return if (now.isOpen) now.copy(isOpen = false, times = now.times + if (unasked()) 1 else 0) else now
    }

    fun json(): String =
        JSONObject().put("open", isOpen).put("times", times).put("since", sinceMs).put("build", build).toString()

    companion object {
        const val MOST = 2
        const val WEEK_MS = 7 * 86_400_000L

        fun read(json: String?): EngineEnds =
            try {
                JSONObject(json.orEmpty()).let {
                    EngineEnds(it.getBoolean("open"), it.getInt("times"), it.getLong("since"), it.getInt("build"))
                }
            } catch (_: JSONException) {
                EngineEnds()
            }
    }
}

/**
 * When the engine is opened again that was closed on the screen for want of memory: once there is room, but not within
 * a minute, or it would open and close all the time.
 */
internal class RoomAgain(private val clockMs: () -> Long = EngineClock::elapsedMs) {
    private var sinceMs: Long? = null

    /** Asked now and then. [hasRoom] is only looked at when it matters. */
    fun isDue(isClosedForMemory: Boolean, hasRoom: () -> Boolean): Boolean {
        if (!isClosedForMemory) {
            sinceMs = null
            return false
        }
        val since = sinceMs ?: clockMs().also { sinceMs = it }
        if (clockMs() - since < PAUSE_MS || !hasRoom()) return false
        sinceMs = null
        return true
    }

    companion object {
        const val PAUSE_MS = 60_000L
    }
}

/**
 * The engine in the app is open while the app is in front. In the background it stays closed unless a followed trip or
 * the departure bell refreshes its kept timetable.
 */
internal class EngineInFront private constructor(private val app: Context, private val engine: LocalEngine) {
    // One thing after the other.
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1, "engine in front"))
    private val kept by lazy { app.getSharedPreferences(PREFS, Context.MODE_PRIVATE) }
    private var ends: EngineEnds? = null
    private var turning: Job? = null

    @Volatile private var isInFront = false
    @Volatile private var firstFrame = false
    @Volatile private var pendingClose = false

    init {
        scope.launch { engine.state.collect { mark() } }
    }

    /** Called once the first UI frame has been posted so opening the kept timetable never steals frame-1 time. */
    fun firstFrameDrawn() {
        firstFrame = true
        engine.wakeSoon()
    }

    fun started() {
        isInFront = true
        pendingClose = false
        turn {
            mark()
            // Wait until the first frame commits (at most AFTER_MS) so launch loses zero frames while still opening
            // an already-loaded timetable well within 1 s.
            if (!engine.isReady && !firstFrame) engine.notYet(AFTER_MS)
            // Warm the native library on this IO worker so UI-thread Rules calls never stall on dlopen.
            EngineLibrary.isThere
            val ends = ends ?: startedEnds().also { ends = it }
            if (ends.isTooOften) return@turn engine.leaveAlone()
            engine.isInFront(true)
            val room = RoomAgain()
            while (isActive) {
                delay(LOOK_MS)
                if (isOpen && EngineRoom.isShort(app)) engine.memoryIsShort()
                val isClosed = !engine.isReady && engine.closedReason.value == LocalEngine.ClosedReason.LowMemory
                if (room.isDue(isClosed, engine::hasRoom)) engine.isInFront(true)
            }
        }
    }

    fun stopped() {
        isInFront = false
        pendingClose = true
        turn {
            mark()
            // (a look at another app; after ten seconds Android may stop everything here, with the memory still taken)
            delay(LEAVE_MS)
            pendingClose = false
            engine.isInFront(false)
        }
    }

    /**
     * Reacts to Android's trim levels without killing the engine on mild advisory callbacks or waking it when closed.
     */
    fun onTrimMemory(level: Int) {
        when (trimAction(level, isInFront)) {
            TrimAction.Ignore -> {}
            TrimAction.Rest -> if (isOpen) engine.memoryIsShort()
            TrimAction.CloseForeground ->
                if (isInFront) {
                    // Two short signals in the same window tell the session to drop its engine (or abort opening)
                    // immediately while keeping foreground recovery clean when the app returns.
                    engine.memoryIsShort()
                    engine.memoryIsShort()
                }
            TrimAction.CloseBackground -> closeBackground(hard = false)
            TrimAction.CloseBackgroundHard -> closeBackground(hard = true)
        }
    }

    private fun closeBackground(hard: Boolean) {
        if (!pendingClose && !engine.isReady) return
        val wasOpen = isOpen
        pendingClose = false
        turn {
            mark()
            engine.isInFront(false)
            if (hard && wasOpen) engine.memoryIsShort()
        }
    }

    private val isOpen
        get() = engine.state.value == LocalEngine.State.Open

    private fun turn(body: suspend CoroutineScope.() -> Unit) {
        turning?.cancel()
        turning = scope.launch(block = body)
    }

    /** (only what ends it on the screen counts: in the background Android ends every app at some time) */
    private fun mark() {
        val now = ends ?: return
        val isOpen = isInFront && isOpen
        if (now.isOpen != isOpen) write(now.copy(isOpen = isOpen))
    }

    /** (at once: the app may end the next moment) */
    private fun write(now: EngineEnds) {
        ends = now
        kept.edit().putString(ENDS, now.json()).commit()
    }

    private fun startedEnds(): EngineEnds {
        val now =
            EngineEnds.read(kept.getString(ENDS, null))
                .started(System.currentTimeMillis(), BuildConfig.VERSION_CODE, ::endedUnasked)
        write(now)
        return now
    }

    /** Not by the one who uses the phone, an update or the system's own reasons; where Android does not say, it was. */
    private fun endedUnasked(): Boolean {
        if (Build.VERSION.SDK_INT < 30) return true
        val last =
            app.getSystemService(ActivityManager::class.java).getHistoricalProcessExitReasons(null, 0, 8).firstOrNull {
                it.processName == app.packageName
            } ?: return true
        return last.reason in
            setOf(
                ApplicationExitInfo.REASON_LOW_MEMORY,
                ApplicationExitInfo.REASON_CRASH_NATIVE,
                ApplicationExitInfo.REASON_SIGNALED,
                ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE,
                ApplicationExitInfo.REASON_UNKNOWN,
            )
    }

    companion object {
        private var one: EngineInFront? = null

        /** Returns the active controller without constructing one (for background trim / stop). */
        @Synchronized fun existing(): EngineInFront? = one

        /**
         * For a job of the system. Where the app has been on the screen in this process it has said how it is itself,
         * and where the engine is left alone it stays so.
         */
        fun wakeForJob(context: Context, engine: LocalEngine) {
            if (existing() != null) return
            val kept = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val ends = EngineEnds.read(kept.getString(ENDS, null))
            if (ends.started(System.currentTimeMillis(), BuildConfig.VERSION_CODE) { false }.isTooOften) return
            engine.wokenInBackground()
        }

        /** One for the process, as the engine is; null where there is none. */
        @Synchronized
        fun of(context: Context): EngineInFront? {
            val local = OwnEngine.of(context) ?: return null
            return one ?: EngineInFront(context.applicationContext, local).also { one = it }
        }

        private const val PREFS = "santiago.engine"
        private const val ENDS = "ends"
        private const val AFTER_MS = 250L
        private const val LEAVE_MS = 5_000L
        private const val LOOK_MS = 10_000L
    }
}
