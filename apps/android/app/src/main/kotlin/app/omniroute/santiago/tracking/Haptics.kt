package app.omniroute.santiago.tracking

import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager

/** The buzzes of following a trip: each its own rhythm, so you can tell them in a pocket. */
internal enum class Buzz(val pattern: LongArray) {
    /** On to the next leg (boarded, got off, the walk began). */
    LEG(longArrayOf(0, 40, 80, 40)),
    /** A turn of the walk coming up. */
    TURN(longArrayOf(0, 30)),
    /** Get off at the next stop. */
    GET_OFF(longArrayOf(0, 180, 120, 60, 120, 180)),
    /** Off the route, a ride missed, a change too tight. */
    WARN(longArrayOf(0, 60, 60, 60, 60, 60)),
    ARRIVED(longArrayOf(0, 120, 100, 240)),
}

internal object Haptics {
    @Suppress("DEPRECATION")
    private fun vibrator(context: Context): Vibrator? =
        if (Build.VERSION.SDK_INT >= 31) context.getSystemService(VibratorManager::class.java)?.defaultVibrator
        else context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator

    @Suppress("DEPRECATION")
    fun play(context: Context, buzz: Buzz) {
        val v = vibrator(context) ?: return
        if (!v.hasVibrator()) return
        val attrs =
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
        try {
            v.vibrate(VibrationEffect.createWaveform(buzz.pattern, -1), attrs)
        } catch (_: SecurityException) {
            // no VIBRATE permission in this build: silent
        }
    }
}
