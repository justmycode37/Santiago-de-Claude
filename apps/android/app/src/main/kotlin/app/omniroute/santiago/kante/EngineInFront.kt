package app.omniroute.santiago.kante

import android.app.ActivityManager
import android.app.ApplicationExitInfo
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
 * The engine in the app is open while the app is in front. In the background, also where a trip is followed there, the
 * server answers.
 */
internal class EngineInFront private constructor(private val app: Context, private val engine: LocalEngine) {
    // One thing after the other.
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1, "engine in front"))
    private val kept by lazy { app.getSharedPreferences("santiago.engine", Context.MODE_PRIVATE) }
    private var ends: EngineEnds? = null
    private var turning: Job? = null

    @Volatile private var isInFront = false

    init {
        scope.launch { engine.opened.collect { mark() } }
    }

    fun started() {
        isInFront = true
        turn {
            mark()
            // (not before the page has what it starts with)
            if (!engine.isReady) delay(AFTER_MS)
            val ends = ends ?: startedEnds().also { ends = it }
            if (ends.isTooOften) return@turn
            engine.isInFront(true)
            while (isActive) {
                delay(LOOK_MS)
                if (engine.isReady && EngineRoom.isShort(app)) memoryIsShort()
            }
        }
    }

    fun stopped() {
        isInFront = false
        turn {
            mark()
            // (a look at another app; after ten seconds Android may stop everything here, with the memory still taken)
            delay(LEAVE_MS)
            engine.isInFront(false)
        }
    }

    /** Android says so. */
    fun short() {
        scope.launch { memoryIsShort() }
    }

    private suspend fun memoryIsShort() {
        engine.memoryIsShort()
        mark()
    }

    private fun turn(body: suspend CoroutineScope.() -> Unit) {
        turning?.cancel()
        turning = scope.launch(block = body)
    }

    /** (only what ends it on the screen counts: in the background Android ends every app at some time) */
    private fun mark() {
        val now = ends ?: return
        val isOpen = isInFront && engine.isReady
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

        /** One for the process, as the engine is; null where there is none. */
        @Synchronized
        fun of(context: Context): EngineInFront? {
            val sides = OwnEngine.of(context) ?: return null
            return one ?: EngineInFront(context.applicationContext, sides.local).also { one = it }
        }

        private const val ENDS = "ends"
        private const val AFTER_MS = 3_000L
        private const val LEAVE_MS = 5_000L
        private const val LOOK_MS = 10_000L
    }
}
