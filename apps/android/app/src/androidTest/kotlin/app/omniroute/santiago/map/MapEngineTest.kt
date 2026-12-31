package app.omniroute.santiago.map

import android.content.Intent
import android.graphics.Bitmap
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.view.InputDevice
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.ViewGroup
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * The map's engine on a real surface (docs/map-engine.md). It needs the network. The pictures are in the app's files,
 * under `map-engine`.
 */
@RunWith(AndroidJUnit4::class)
class MapEngineTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val copier = Handler(HandlerThread("copy").apply { start() }.looper)

    @Test
    fun itDrawsTheMapAndFollowsAFinger() {
        val activity = open("light")
        val view = activity.findViewById<ViewGroup>(android.R.id.content).getChildAt(0) as MapEngineSurface
        val first = settled(view, "light")
        assertTrue("only ${colours(first)} colours", colours(first) > SOME)

        // (dragged and held at the end, so that it does not go on)
        val (w, h) = view.width / 2f to view.height / 2f
        drag(view, w, h, w + STEP, h)
        val moved = settled(view, "dragged")
        // What was in the middle is now a step further right.
        var same = 0
        var all = 0
        for (y in first.height / 4 until first.height * 3 / 4 step 7) {
            for (x in first.width / 4 until first.width / 2 step 7) {
                all++
                if (first.getPixel(x, y) == moved.getPixel(x + STEP.toInt(), y)) same++
            }
        }
        Log.i("map", "$same of $all are where the finger took them")
        assertTrue("$same of $all", same > all / 2)
        instrumentation.runOnMainSync(activity::finish)
    }

    @Test
    fun itComesBackAfterTheAppWasAway() {
        val activity = open("dark")
        val view = activity.findViewById<ViewGroup>(android.R.id.content).getChildAt(0) as MapEngineSurface
        val before = settled(view, "dark")
        // Its surface goes, and another comes.
        instrumentation.runOnMainSync { view.visibility = android.view.View.GONE }
        SystemClock.sleep(PAUSE)
        instrumentation.runOnMainSync { view.visibility = android.view.View.VISIBLE }
        SystemClock.sleep(PAUSE)
        assertEquals(colours(before) > SOME, colours(settled(view, "dark-again")) > SOME)
        assertTrue(colours(before) > SOME)
        instrumentation.runOnMainSync(activity::finish)
    }

    private fun open(style: String): MapEngineActivity {
        val intent =
            Intent(instrumentation.targetContext, MapEngineActivity::class.java)
                .putExtra("style", style)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return instrumentation.startActivitySync(intent) as MapEngineActivity
    }

    private fun drag(view: MapEngineSurface, x0: Float, y0: Float, x1: Float, y1: Float) {
        val down = SystemClock.uptimeMillis()
        fun send(what: Int, x: Float, y: Float) {
            val e = MotionEvent.obtain(down, SystemClock.uptimeMillis(), what, x, y, 0)
            e.source = InputDevice.SOURCE_TOUCHSCREEN
            instrumentation.runOnMainSync { view.dispatchTouchEvent(e) }
            e.recycle()
        }
        send(MotionEvent.ACTION_DOWN, x0, y0)
        // (the first points only say that it is no tap)
        val from = x0 - SHAKE
        send(MotionEvent.ACTION_MOVE, from, y0)
        for (i in 1..STEPS) {
            SystemClock.sleep(16)
            send(MotionEvent.ACTION_MOVE, from + (x1 - x0) * i / STEPS, y0 + (y1 - y0) * i / STEPS)
        }
        SystemClock.sleep(PAUSE)
        send(MotionEvent.ACTION_UP, x1 - SHAKE, y1)
    }

    /** The picture once it has stayed the same for a second. */
    private fun settled(view: MapEngineSurface, name: String): Bitmap {
        var last = copy(view)
        var since = SystemClock.uptimeMillis()
        val end = since + TimeUnit.SECONDS.toMillis(40)
        while (SystemClock.uptimeMillis() < end) {
            SystemClock.sleep(200)
            val now = copy(view)
            if (!now.sameAs(last)) since = SystemClock.uptimeMillis()
            last = now
            if (SystemClock.uptimeMillis() - since > 1500 && colours(last) > SOME) break
        }
        val folder = File(instrumentation.targetContext.getExternalFilesDir(null), "map-engine").apply { mkdirs() }
        File(folder, "$name.png").outputStream().use { last.compress(Bitmap.CompressFormat.PNG, 100, it) }
        return last
    }

    private fun copy(view: MapEngineSurface): Bitmap {
        val to = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        val done = CountDownLatch(1)
        PixelCopy.request(view, to, { done.countDown() }, copier)
        assertTrue(done.await(5, TimeUnit.SECONDS))
        return to
    }

    private fun colours(of: Bitmap): Int {
        val pixels = IntArray(of.width * of.height)
        of.getPixels(pixels, 0, of.width, 0, 0, of.width, of.height)
        return pixels.toHashSet().size
    }

    private companion object {
        const val SOME = 200
        const val STEP = 200f
        const val SHAKE = 60f
        const val STEPS = 12
        const val PAUSE = 500L
    }
}
