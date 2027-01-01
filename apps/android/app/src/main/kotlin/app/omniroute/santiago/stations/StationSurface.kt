package app.omniroute.santiago.stations

import android.annotation.SuppressLint
import android.content.Context
import android.util.Log
import android.view.MotionEvent
import android.view.SurfaceView
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.map.BaseMap
import app.omniroute.santiago.map.MapEngineEvents
import app.omniroute.santiago.map.MapEngineLook
import app.omniroute.santiago.map.MapEngineView
import app.omniroute.santiago.map.MapState
import app.omniroute.santiago.map.SurfaceHost
import org.json.JSONArray
import org.json.JSONObject

/**
 * A station by itself, drawn by an engine of its own (docs/map-engine.md, "One station by itself"). Fingers go to it,
 * and what it shows to [state].
 */
@SuppressLint("ViewConstructor")
internal class StationSurface(context: Context, style: BaseMap, private val state: StationViewState) :
    SurfaceView(context) {
    private var covered = IntArray(4)
    private val engine: MapEngineView =
        MapEngineView(
            context,
            style.styleName,
            MapEngineLook(0.0, 0.0, 15.0, 0.0, 0.0),
            object : MapEngineEvents {
                override fun onTap(x: Float, y: Float) = pick(x, y)

                override fun onState(state: MapState, error: String?) {
                    if (state == MapState.FAILED) fails(error)
                }
            },
        )
    private val host = SurfaceHost(engine)

    init {
        state.attach(engine::update)
        engine.watch("station.state", state::told)
        holder.addCallback(host)
    }

    private fun fails(why: String?) {
        Log.w("StationSurface", "the engine cannot draw: $why")
        state.loadError = "The 3D view could not be shown"
    }

    private fun pick(x: Float, y: Float) = engine.pick(listOf("station"), x, y) { state.tap(it["station"]) }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent) = engine.onTouchEvent(event)

    override fun onGenericMotionEvent(event: MotionEvent) =
        engine.onGenericMotionEvent(event) || super.onGenericMotionEvent(event)

    fun show(style: BaseMap) = engine.show(style.styleName)

    /** What lies over it: pixels from left, top, right and bottom. */
    fun cover(edges: IntArray) {
        if (edges.contentEquals(covered)) return
        covered = edges
        engine.cover(DoubleArray(4) { edges[it] / resources.displayMetrics.density.toDouble() })
    }

    /** So many steps nearer to the middle of what is free. */
    fun zoom(steps: Double) {
        val (left, top, right, bottom) = covered
        engine.zoom(steps, (left + width - right) / 2f, (top + height - bottom) / 2f, ZOOM_S)
    }

    /** What is written in the station, in [language]. */
    fun speak(language: String) =
        engine.read("station.words") { said ->
            val words = JSONObject()
            JSONArray(said ?: "[]").let { all ->
                for (i in 0 until all.length()) {
                    val english = all.getString(i)
                    stationWord(english, language)?.let { words.put(english, it) }
                }
            }
            state.post("station.words", JSONObject().put("words", words))
        }

    fun running(on: Boolean) {
        engine.running(on)
        if (!on) engine.trim()
    }

    fun close() {
        state.detach()
        holder.removeCallback(host)
        engine.hide()
        engine.close()
    }

    private companion object {
        const val ZOOM_S = 0.25
    }
}

private val GAP = Regex("""\{\}""")

/** One of the engine's words in the reader's language: a phrase with `{}` for what it fills in, or a place's name. */
internal fun stationWord(english: String, language: String): String? {
    var gaps = 0
    val ours = GAP.replace(english) { "{${++gaps}}" }
    val said =
        AppLocalization.translate(ours).takeIf { it != ours }
            ?: translateStationUiString(ours, language).takeIf { it != ours }
            ?: translateStationLevelName(ours, language)
            ?: translateStationEntranceName(ours, language)
            ?: return null
    // (the engine fills them in the order they stand in)
    return said.replace(Regex("""\{\d\}"""), "{}")
}
