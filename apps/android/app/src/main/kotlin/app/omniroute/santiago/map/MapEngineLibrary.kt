package app.omniroute.santiago.map

import android.view.Surface
import app.omniroute.santiago.kante.EngineLibrary

/**
 * The map's engine as the app's library has it (src/main/cpp/kante_map_jni.cpp;
 * apps/ios/KanteEngine/include/kante_map.h says what each function does). One thread at a time uses a map.
 */
internal object MapEngineLibrary {
    init {
        check(EngineLibrary.isThere) { "the map needs the app's library" }
    }

    external fun open(
        surface: Surface,
        width: Double,
        height: Double,
        ratio: Double,
        style: String,
        view: DoubleArray,
    ): Long

    external fun close(map: Long)

    external fun showOn(map: Long, surface: Surface?): Boolean

    /** The signs on a surface of their own, which is clear where there are none; null: with the ground. */
    external fun showAbove(map: Long, surface: Surface?): Boolean

    external fun resize(map: Long, width: Double, height: Double, ratio: Double)

    external fun style(map: Long, style: String): Boolean

    external fun update(map: Long, channel: String, json: ByteArray): Boolean

    external fun hit(map: Long, channel: String, x: Double, y: Double): ByteArray?

    external fun frame(map: Long, now: Double): Boolean

    /** After [frame]: not only the signs look unlike those of the frame before. */
    external fun groundChanged(map: Long): Boolean

    external fun ask(map: Long, what: IntArray): String?

    external fun answer(map: Long, id: Int, file: ByteArray?, failed: Boolean)

    external fun finger(map: Long, what: Int, id: Long, x: Double, y: Double, now: Double)

    external fun event(map: Long, at: DoubleArray): Int

    external fun view(map: Long, to: DoubleArray)

    external fun go(map: Long, view: DoubleArray, takes: Double)

    external fun tilt(map: Long, on: Boolean)

    external fun calm(map: Long, on: Boolean)
}
