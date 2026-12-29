package app.omniroute.santiago.sports

import android.content.Context
import android.content.SharedPreferences

/**
 * The few things kept on the device: the speed picked for each sport, whether lift status is read, and (when you switch
 * it on) the speeds measured. Never sent anywhere.
 */
internal class SportsStore(private val prefs: SharedPreferences?) {
    private val memory = HashMap<String, Any>()

    fun skiKmh(): Double = read("ski.kmh", SkiRouter.DEFAULT_KMH).takeIf { it in 5.0..80.0 } ?: SkiRouter.DEFAULT_KMH

    fun setSkiKmh(v: Double) = write("ski.kmh", v.toFloat())

    /** The bike speed preset's index (Relaxed, Steady, Fast); Steady when nothing valid is kept. */
    fun bikePreset(): Int = (read("bike.preset", 1.0)).toInt().takeIf { it in MtbRouter.PRESETS.indices } ?: 1

    fun setBikePreset(i: Int) = write("bike.preset", i.toFloat())

    fun liftStatus(): Boolean = prefs?.getBoolean("ski.status", false) ?: (memory["ski.status"] as? Boolean ?: false)

    fun setLiftStatus(on: Boolean) {
        memory["ski.status"] = on
        prefs?.edit()?.putBoolean("ski.status", on)?.apply()
    }

    /** Whether your speed is measured from the device's fixes: off until you switch it on. */
    fun tracking(sport: Sport): Boolean = bool("${sport.folder}.track")

    fun setTracking(sport: Sport, on: Boolean) = setBool("${sport.folder}.track", on)

    /** "Mine" picked as the speed: the measured one, while there is one. */
    fun useMine(sport: Sport): Boolean = bool("${sport.folder}.mine")

    fun setUseMine(sport: Sport, on: Boolean) = setBool("${sport.folder}.mine", on)

    /** What was measured, as JSON (SpeedTrack.toJson): sums per day and kind, no track. */
    fun history(sport: Sport): String? {
        val key = "${sport.folder}.history"
        // Another screen can delete a measurement. With persisted storage, a missing
        // entry is authoritative and must not resurrect a value from an older instance.
        return if (prefs != null) prefs.getString(key, null) else memory[key] as? String
    }

    fun setHistory(sport: Sport, json: String?) {
        if (prefs == null) {
            if (json == null) memory.remove("${sport.folder}.history") else memory["${sport.folder}.history"] = json
            return
        }
        prefs
            .edit()
            .apply {
                if (json == null) remove("${sport.folder}.history") else putString("${sport.folder}.history", json)
            }
            .apply()
    }

    private fun bool(key: String): Boolean = prefs?.getBoolean(key, false) ?: (memory[key] as? Boolean ?: false)

    private fun setBool(key: String, on: Boolean) {
        memory[key] = on
        prefs?.edit()?.putBoolean(key, on)?.apply()
    }

    private fun read(key: String, default: Double): Double {
        val p = prefs ?: return (memory[key] as? Float)?.toDouble() ?: default
        return runCatching { p.getFloat(key, default.toFloat()).toDouble() }.getOrDefault(default)
    }

    private fun write(key: String, v: Float) {
        memory[key] = v
        prefs?.edit()?.putFloat(key, v)?.apply()
    }

    companion object {
        fun of(context: Context) =
            SportsStore(context.applicationContext.getSharedPreferences("santiago_sports", Context.MODE_PRIVATE))
    }
}
