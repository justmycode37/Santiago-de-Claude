package app.omniroute.santiago.sports

import android.content.Context
import android.content.SharedPreferences

/** The few things kept on the device: the speed picked for each sport and whether lift status is read. Never sent anywhere. */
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

    private fun read(key: String, default: Double): Double {
        val p = prefs ?: return (memory[key] as? Float)?.toDouble() ?: default
        return runCatching { p.getFloat(key, default.toFloat()).toDouble() }.getOrDefault(default)
    }

    private fun write(key: String, v: Float) {
        memory[key] = v
        prefs?.edit()?.putFloat(key, v)?.apply()
    }

    companion object {
        fun of(context: Context) = SportsStore(context.applicationContext.getSharedPreferences("santiago_sports", Context.MODE_PRIVATE))
    }
}
