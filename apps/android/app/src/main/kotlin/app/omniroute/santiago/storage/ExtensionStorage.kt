package app.omniroute.santiago.storage

import android.content.Context
import app.omniroute.santiago.fares.FARES_PREFERENCES_NAME
import app.omniroute.santiago.fares.FareHistoryRevision
import app.omniroute.santiago.fares.PROFILE_STORAGE_KEY
import app.omniroute.santiago.fares.TRIPS_STORAGE_KEY
import app.omniroute.santiago.hiking.FileHikeStore
import app.omniroute.santiago.hiking.KEEP_CHARS
import app.omniroute.santiago.hiking.StorageWriteResult
import app.omniroute.santiago.hiking.parseHikesJson
import app.omniroute.santiago.sports.MtbRouter
import app.omniroute.santiago.sports.Sport
import app.omniroute.santiago.sports.SportsStore
import java.io.File
import java.io.IOException
import org.json.JSONArray
import org.json.JSONObject

/**
 * Read add-on data at the app boundary, never on a map frame. Imported files remain in their individual private stores,
 * not a second preferences file.
 */
internal class ExtensionStorage(private val context: Context) {
    private val fares = context.getSharedPreferences(FARES_PREFERENCES_NAME, Context.MODE_PRIVATE)
    private val sports = SportsStore.of(context)
    private val sportPrefs = context.getSharedPreferences("santiago_sports", Context.MODE_PRIVATE)

    private fun flag(value: Boolean): String? = "1".takeIf { value }

    fun read(key: String): String? =
        when (key) {
            PROFILE_STORAGE_KEY,
            TRIPS_STORAGE_KEY -> fares.getString(key, null)
            HIKES_KEY -> {
                val file = File(context.filesDir, FileHikeStore.STORE_FILE_NAME)
                if (!file.isFile) null
                else {
                    if (file.length() > KEEP_CHARS * 4L) throw IOException("Oversized hiking data")
                    file.readText().takeUnless { it == "[]" }
                }
            }
            "ext:ski:busy" -> flag(sports.liftStatus())
            "ext:ski:track" -> flag(sports.tracking(Sport.SKI))
            "ext:mtb:track" -> flag(sports.tracking(Sport.BIKE))
            "ext:ski:history" -> sports.history(Sport.SKI)
            "ext:mtb:history2" -> sports.history(Sport.BIKE)
            "ext:ski:kmh" ->
                when {
                    sports.useMine(Sport.SKI) -> "mine"
                    !sportPrefs.contains("ski.kmh") -> null
                    else -> JSONObject.numberToString(sports.skiKmh())
                }
            "ext:mtb:kmh",
            "ext:mtb:climb" ->
                when {
                    sports.useMine(Sport.BIKE) -> "mine".takeIf { key.endsWith(":kmh") }
                    !sportPrefs.contains("bike.preset") -> null
                    else ->
                        MtbRouter.PRESETS[sports.bikePreset()].let { preset ->
                            JSONObject.numberToString(if (key.endsWith(":kmh")) preset.kmh else preset.climb)
                        }
                }
            else -> error("Unknown add-on key")
        }

    fun write(key: String, raw: String?) {
        when (key) {
            PROFILE_STORAGE_KEY,
            TRIPS_STORAGE_KEY -> {
                if (raw != null) {
                    if (key == TRIPS_STORAGE_KEY) JSONArray(raw) else JSONObject(raw)
                }
                if (!fares.edit().putString(key, raw).commit()) throw IOException("Could not store trip history")
                FareHistoryRevision.bump()
            }
            HIKES_KEY -> {
                require(raw == null || raw.length <= KEEP_CHARS)
                // Classic drops a hike that is not whole and shows the rest.
                // Do the same instead of rejecting every GPX in the list, but
                // never treat unreadable text as an empty list.
                val count = raw?.let { JSONArray(it).length() } ?: 0
                val hikes = raw?.let(::parseHikesJson).orEmpty()
                require(count == 0 || hikes.isNotEmpty())
                if (FileHikeStore(context).saveAll(hikes) != StorageWriteResult.Saved)
                    throw IOException("Could not store imported hikes")
            }
            "ext:ski:busy" -> sports.setLiftStatus(raw == "1")
            "ext:ski:track" -> sports.setTracking(Sport.SKI, raw == "1")
            "ext:mtb:track" -> sports.setTracking(Sport.BIKE, raw == "1")
            "ext:ski:history",
            "ext:mtb:history2" -> {
                raw?.let { JSONObject(it) }
                sports.setHistory(if (key.endsWith(":history")) Sport.SKI else Sport.BIKE, raw)
            }
            "ext:ski:kmh" -> {
                sports.setUseMine(Sport.SKI, raw == "mine")
                val speed = raw?.toDoubleOrNull()
                if (speed != null && speed in 5.0..80.0) sports.setSkiKmh(speed)
                else if (raw == null) sportPrefs.edit().remove("ski.kmh").apply()
            }
            "ext:mtb:kmh" -> {
                sports.setUseMine(Sport.BIKE, raw == "mine")
                val index = MtbRouter.PRESETS.indexOfFirst { it.kmh == raw?.toDoubleOrNull() }
                if (index >= 0) sports.setBikePreset(index)
                else if (raw == null) sportPrefs.edit().remove("bike.preset").apply()
            }
            // The native riding preset already encodes its matching climb rate.
            "ext:mtb:climb" -> Unit
            else -> error("Unknown add-on key")
        }
    }
}
