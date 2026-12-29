package app.omniroute.santiago.storage

import androidx.compose.runtime.Immutable
import org.json.JSONObject

/** Which glass the user asked for. [Auto] follows the app's light or dark theme, never what is under the glass. */
internal enum class GlassTone(val stored: String) {
    Auto("auto"),
    Light("light"),
    Dark("dark"),
}

/**
 * The user's Liquid Glass tuning. Sliders run from 0 to 1 with 0.5 as the designed look. [calm] asks for reduced motion
 * while the glass is effectively on. Kept apart from the opt-in itself.
 */
@Immutable
internal data class GlassAppearance(
    val frost: Float = 0.5f,
    val tint: Float = 0.5f,
    val depth: Float = 0.5f,
    val tone: GlassTone = GlassTone.Auto,
    val calm: Boolean = false,
) {
    /** Sliders forced into range; a value that is not a finite number falls back to the default. */
    fun sanitized(): GlassAppearance = copy(frost = slider(frost), tint = slider(tint), depth = slider(depth))

    /** Stored names are fixed strings: renaming a property or enum entry must not lose saved tuning. */
    fun encode(): String =
        JSONObject()
            .put("frost", frost.toDouble())
            .put("tint", tint.toDouble())
            .put("depth", depth.toDouble())
            .put("tone", tone.stored)
            .put("calm", calm)
            .toString()

    companion object {
        /** Never fails: every missing or malformed field falls back to its default on its own. */
        fun decode(raw: String?): GlassAppearance {
            val json = raw?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return GlassAppearance()
            val defaults = GlassAppearance()
            fun number(name: String, fallback: Float) = (json.opt(name) as? Number)?.toFloat() ?: fallback
            val tone = json.opt("tone")
            return GlassAppearance(
                    frost = number("frost", defaults.frost),
                    tint = number("tint", defaults.tint),
                    depth = number("depth", defaults.depth),
                    tone = GlassTone.entries.firstOrNull { it.stored == tone } ?: defaults.tone,
                    calm = json.opt("calm") as? Boolean ?: defaults.calm,
                )
                .sanitized()
        }

        private fun slider(value: Float) = if (value.isFinite()) value.coerceIn(0f, 1f) else 0.5f
    }
}
