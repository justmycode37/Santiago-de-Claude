package app.omniroute.santiago.map.levels

import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.stations.translateStationLevelName

/**
 * What there is to read on a level. The shared rules say what stands where, and from which zoom to which it is read.
 */
internal class LevelSign(
    /** `platform`, `island` ("41/42"), `sector`, `passage`, `exit`, `up` (a flight that comes out there), `shop`… */
    val kind: String,
    val text: String,
    val xy: XY,
    /** Of a platform: the number (UIC) of its stop. */
    val stop: String?,
    val fromZoom: Double,
    val toZoom: Double?,
) {
    val isPlatform: Boolean
        get() = kind == "platform"

    fun said(language: String): String = if (kind in NAMES) translateStationLevelName(text, language) ?: text else text

    companion object {
        private val NAMES = setOf("passage", "exit", "up")
    }
}

/** What a floor is called in a list: by its platforms, which is what one looks for; else as the station calls it. */
internal data class LevelName(
    /** `platform`, `platforms`, `place` (a name of the station's) or `level` (its number). */
    val kind: String,
    val text: String,
) {
    /** [translate] resolves "Platform {1}", "Platforms {1}" and "Level {1}". */
    fun said(language: String, translate: (String, String) -> String): String =
        when (kind) {
            "platform" -> translate("Platform {1}", text)
            "platforms" -> translate("Platforms {1}", text)
            "level" -> translate("Level {1}", text)
            else -> translateStationLevelName(text, language) ?: text
        }
}
