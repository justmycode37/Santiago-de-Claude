package app.omniroute.santiago.map

import android.app.Activity
import android.os.Bundle
import android.util.Log

/**
 * The map's engine alone, for looking at it and measuring it before the app uses it: `adb shell am start -n
 * app.omniroute.santiago/.map.MapEngineActivity --es style dark --ef zoom 15`.
 */
class MapEngineActivity : Activity() {
    private var view: MapEngineView? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val name = intent.getStringExtra("style") ?: "light"
        val style = assets.open("ground-$name.json").bufferedReader().use { it.readText() }
        fun number(key: String, or: Float) = intent.getFloatExtra(key, or).toDouble()
        val look = MapEngineLook(number("lon", 7.4474f), number("lat", 46.948f), number("zoom", 14f))
        view =
            MapEngineView(
                this,
                style,
                look,
                object : MapEngineEvents {
                    override fun onTap(x: Float, y: Float) {
                        Log.i("map", "tap $x $y")
                    }

                    override fun onLook(now: MapNow) {
                        Log.d("map", "${now.look}")
                    }

                    override fun onState(state: MapState, error: String?) {
                        Log.i("map", "$state ${error.orEmpty()}")
                    }
                },
            )
        setContentView(view)
    }

    override fun onDestroy() {
        view?.close()
        super.onDestroy()
    }
}
