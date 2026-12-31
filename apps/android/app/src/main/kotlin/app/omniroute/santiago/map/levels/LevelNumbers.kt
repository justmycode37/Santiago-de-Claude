package app.omniroute.santiago.map.levels

import kotlin.math.abs
import kotlin.math.round

/** How the number of a floor is written. */
internal object LevelNumbers {
    /** Short floor tag for the picker button and badges ("0", "−1", "0.5"), using a typographic minus sign. */
    fun tag(level: Double): String {
        val v = normZero(level)
        val absVal = abs(v)
        val rounded = round(absVal)
        val digits =
            if (abs(absVal - rounded) < 1e-6) {
                rounded.toLong().toString()
            } else {
                absVal.toString().trimEnd('0').trimEnd('.')
            }
        return if (v < 0.0) "−$digits" else digits
    }

    /** Positive magnitude string for translated templates ("Level −{1}" / "Level {1}"). */
    fun absDigits(level: Double): String {
        val absVal = abs(normZero(level))
        val rounded = round(absVal)
        return if (abs(absVal - rounded) < 1e-6) {
            rounded.toLong().toString()
        } else {
            absVal.toString().trimEnd('0').trimEnd('.')
        }
    }

    fun normZero(value: Double): Double = if (value == 0.0 || abs(value) < 1e-9) 0.0 else value
}
