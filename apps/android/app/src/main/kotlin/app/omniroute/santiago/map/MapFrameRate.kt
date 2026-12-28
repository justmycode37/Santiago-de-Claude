package app.omniroute.santiago.map

import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View

/**
 * Tells the display that 60 Hz will do while nothing but vehicles moves on the map, so that a 120 Hz screen need not
 * run at its full rate for them.
 *
 * SurfaceFlinger guesses the rate of a surface that says nothing. Vehicle steps come from a timer and miss a frame now
 * and then, and a surface that is drawn often but not evenly counts as one that wants the highest rate there is. The
 * hint is that of a video (FIXED_SOURCE): every multiple of the rate suits it, a touch still raises the display to its
 * full rate, and other surfaces' wishes come first.
 *
 * Not 30 Hz, though vehicles step no faster: Android also holds the whole app's frame callbacks to the hint until
 * another of its windows has drawn several frames in a row, so every animation that starts without a touch would start
 * at that rate. And steps that do not fall on the display's frames would be shown up to 33 ms late.
 *
 * It stands only while steps really come that fast. A standing hint would keep the display from slowing down further
 * once nothing moves. A finger, the camera and glass that changes take it back at once ([busy]).
 *
 * Main thread only.
 */
internal class MapFrameRate(
    private val uptime: () -> Long = SystemClock::uptimeMillis,
    private val later: (Runnable, Long) -> Unit =
        Handler(Looper.getMainLooper()).let { main -> { r, ms -> main.postDelayed(r, ms) } },
    private val hint: (Float) -> Unit,
) {
    private var hinted = false
    private var watching = false
    private var lastBusy = Long.MIN_VALUE / 2
    private var lastStep = Long.MIN_VALUE / 2
    private var steps = 0

    /** The markers moved, and nothing else did. */
    fun stepped() {
        val now = uptime()
        steps = if (now - lastStep <= STEADY_MS) steps + 1 else 0
        lastStep = now
        if (hinted || steps < STEADY_STEPS || now - lastBusy < CALM_MS) return
        hinted = true
        hint(RATE)
        watch()
    }

    /** Something needs the display's full rate. */
    fun busy() {
        lastBusy = uptime()
        clear()
    }

    /** The surface is a new one, without a hint. */
    fun surfaceCreated() {
        hinted = false
        steps = 0
    }

    private fun clear() {
        steps = 0
        if (!hinted) return
        hinted = false
        hint(0f)
    }

    private fun watch() {
        if (watching) return
        watching = true
        later(
            Runnable {
                watching = false
                if (hinted && uptime() - lastStep > STEADY_MS) clear()
                if (hinted) watch()
            },
            WATCH_MS,
        )
    }

    companion object {
        const val RATE = 60f
        /** Steps no farther apart than this are motion; slower ones need no rate. */
        const val STEADY_MS = 100L
        const val STEADY_STEPS = 15
        /** The display keeps its own rate this long after a finger, the camera or the glass. */
        const val CALM_MS = 1_000L
        const val WATCH_MS = 1_000L

        /** For the map drawn in [view]; null where Android takes no hint, or the map is no surface of its own. */
        fun of(view: View?): MapFrameRate? {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || view !is SurfaceView) return null
            val holder = view.holder
            val rate = MapFrameRate { fps ->
                val surface = holder.surface
                try {
                    if (surface != null && surface.isValid)
                        surface.setFrameRate(fps, Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE)
                } catch (_: IllegalStateException) {
                    // (gone in the meantime: the next one starts without a hint)
                }
            }
            holder.addCallback(
                object : SurfaceHolder.Callback {
                    override fun surfaceCreated(holder: SurfaceHolder) = rate.surfaceCreated()

                    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit

                    override fun surfaceDestroyed(holder: SurfaceHolder) = Unit
                },
            )
            return rate
        }
    }
}
