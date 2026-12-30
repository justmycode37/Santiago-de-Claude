package app.omniroute.santiago.map

import android.app.Activity
import android.os.Bundle
import android.util.Log
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView

/**
 * The map's engine alone, for looking at it and measuring it before the app uses it: `adb shell am start -n
 * app.omniroute.santiago/.map.MapEngineActivity --es style dark --ef zoom 15`.
 */
class MapEngineActivity : Activity() {
    private var engine: MapEngineView? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val name = intent.getStringExtra("style") ?: "light"
        val style = assets.open("ground-$name.json").bufferedReader().use { it.readText() }
        fun number(key: String, or: Float) = intent.getFloatExtra(key, or).toDouble()
        val look = MapEngineLook(number("lon", 7.4474f), number("lat", 46.948f), number("zoom", 14f))
        val engine =
            MapEngineView(
                this,
                style,
                look,
                onTap = { x, y -> Log.i("map", "tap $x $y") },
                onLook = { Log.d("map", "$it") },
            )
        this.engine = engine
        setContentView(MapEngineSurface(this, engine))
    }

    override fun onDestroy() {
        engine?.close()
        super.onDestroy()
    }
}

/** The engine in a surface of its own, signs and ground in one. */
class MapEngineSurface(activity: Activity, private val engine: MapEngineView) :
    SurfaceView(activity), SurfaceHolder.Callback {
    init {
        holder.addCallback(this)
    }

    override fun surfaceCreated(holder: SurfaceHolder) = Unit

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) =
        engine.show(holder.surface, null, width, height)

    override fun surfaceDestroyed(holder: SurfaceHolder) = engine.hide()

    @Suppress("ClickableViewAccessibility") override fun onTouchEvent(event: MotionEvent) = engine.onTouchEvent(event)
}
