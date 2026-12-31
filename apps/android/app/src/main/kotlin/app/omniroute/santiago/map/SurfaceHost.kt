package app.omniroute.santiago.map

import android.view.SurfaceHolder

/** Hands the surface of a view to the engine, for as long as there is one. */
internal class SurfaceHost(private val engine: MapEngineView) : SurfaceHolder.Callback2 {
    override fun surfaceCreated(holder: SurfaceHolder) = Unit

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) =
        engine.show(holder.surface, width, height)

    override fun surfaceDestroyed(holder: SurfaceHolder) = engine.hide()

    override fun surfaceRedrawNeeded(holder: SurfaceHolder) = Unit

    // (the window comes back with the map in it; a first map is not waited for)
    override fun surfaceRedrawNeededAsync(holder: SurfaceHolder, drawn: Runnable) =
        if (engine.now == null) drawn.run() else engine.draw(drawn)
}
