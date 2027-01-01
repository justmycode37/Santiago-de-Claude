package app.omniroute.santiago.map

import android.view.Surface
import app.omniroute.santiago.kante.EngineLibrary

/**
 * The map's engine as the app's library has it (src/main/cpp/kante_map_jni.cpp;
 * apps/ios/KanteEngine/include/kante_map.h says what each function does). One thread at a time uses a map; those that
 * begin with `now` need none.
 */
internal object MapEngineLibrary {
    init {
        check(EngineLibrary.isThere) { "the map needs the app's library" }
    }

    external fun open(ratio: Double, style: String, view: DoubleArray): Long

    external fun close(map: Long)

    external fun showOn(map: Long, surface: Surface?): Boolean

    external fun resize(map: Long, width: Double, height: Double, ratio: Double)

    external fun style(map: Long, style: String): Boolean

    external fun update(map: Long, channel: String, json: ByteArray): Boolean

    external fun hit(map: Long, channel: String, x: Double, y: Double): ByteArray?

    external fun frame(map: Long, now: Double): Boolean

    /** The map keeps what its last picture needs, and gives back the rest. */
    external fun trim(map: Long)

    external fun ask(map: Long, what: IntArray): String?

    external fun answer(map: Long, id: Int, file: ByteArray?, failed: Boolean)

    external fun finger(map: Long, what: Int, id: Long, x: Double, y: Double, now: Double)

    external fun wheel(map: Long, x: Double, y: Double, dx: Double, dy: Double, now: Double)

    external fun event(map: Long, at: DoubleArray): Int

    external fun now(map: Long, to: DoubleArray)

    external fun error(map: Long): String

    external fun travel(map: Long, view: DoubleArray, how: Int, seconds: Double): Double

    external fun follow(map: Long, lon: Double, lat: Double, zoom: Double, takes: Double)

    external fun fit(
        map: Long,
        places: DoubleArray,
        apart: DoubleArray,
        nearest: Double,
        bearing: Double,
        how: Int,
        seconds: Double,
    ): Double

    external fun cover(map: Long, covered: DoubleArray)

    external fun choose(map: Long, lon: Double, lat: Double, isNew: Boolean)

    external fun grip(map: Long, lon: Double, lat: Double): Boolean

    external fun pan(map: Long, dx: Double, dy: Double, takes: Double)

    external fun zoom(map: Long, steps: Double, x: Double, y: Double, takes: Double, now: Double)

    external fun tilt(map: Long, on: Boolean)

    external fun calm(map: Long, on: Boolean)

    external fun nowSpot(now: DoubleArray, lon: Double, lat: Double, to: DoubleArray): Boolean

    external fun nowPlace(now: DoubleArray, x: Double, y: Double, to: DoubleArray): Boolean

    external fun nowBounds(now: DoubleArray, to: DoubleArray)

    external fun nowMisses(now: DoubleArray, places: DoubleArray, edges: DoubleArray): Boolean
}
