package app.omniroute.santiago.tracking

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import app.omniroute.santiago.indoor.PressureSmoother
import app.omniroute.santiago.kante.OwnWire

/** What the accelerometer feels, handed on in pieces of [PIECE_S] seconds. */
internal class MotionPieces {
    private var piece = mutableListOf<OwnWire.Felt>()

    /** One sample including gravity (m/s², device axes) at [t] seconds: the piece that ends with it, or null. */
    fun sample(t: Double, x: Float, y: Float, z: Float): List<OwnWire.Felt>? {
        piece += OwnWire.Felt(t, x.toDouble(), y.toDouble(), z.toDouble())
        if (t - piece.first().t < PIECE_S) return null
        return piece.also { piece = mutableListOf() }
    }

    private companion object {
        const val PIECE_S = 0.4
    }
}

/**
 * What the phone feels, and its height, near the stop where they get off: below ground, where fixes are rough or none,
 * only the steps in it tell that somebody has left the vehicle. The rules all apps share count them. It needs no
 * permission, and is on only in the last two minutes of a ride. Nothing is recorded.
 */
internal class OwnSteps(
    private val app: Context,
    private val onMotion: (felt: List<OwnWire.Felt>, up: Double?) -> Unit,
) : SensorEventListener {
    private val main = Handler(Looper.getMainLooper())
    private var thread: HandlerThread? = null
    private var pieces = MotionPieces()
    private var pressure = PressureSmoother()
    private var ground = Double.NaN
    @Volatile private var up: Double? = null

    fun start() {
        if (thread != null) return
        val manager = app.getSystemService(SensorManager::class.java) ?: return
        val motion = manager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
        val t = HandlerThread("own-steps").also { it.start() }
        thread = t
        pieces = MotionPieces()
        pressure = PressureSmoother()
        ground = Double.NaN
        up = null
        val handler = Handler(t.looper)
        manager.registerListener(this, motion, SensorManager.SENSOR_DELAY_GAME, handler)
        manager.getDefaultSensor(Sensor.TYPE_PRESSURE)?.let {
            manager.registerListener(this, it, SensorManager.SENSOR_DELAY_NORMAL, handler)
        }
    }

    fun stop() {
        val t = thread ?: return
        thread = null
        app.getSystemService(SensorManager::class.java)?.unregisterListener(this)
        t.quitSafely()
        main.removeCallbacksAndMessages(null)
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    override fun onSensorChanged(e: SensorEvent) {
        when (e.sensor.type) {
            Sensor.TYPE_ACCELEROMETER -> {
                // (when it was felt, by the clock the fixes go by)
                val ago = (SystemClock.elapsedRealtimeNanos() - e.timestamp).coerceIn(0L, 10_000_000_000L) / 1e9
                val at = System.currentTimeMillis() / 1000.0 - ago
                val felt = pieces.sample(at, e.values[0], e.values[1], e.values[2]) ?: return
                val high = up
                main.post { if (thread != null) onMotion(felt, high) }
            }
            Sensor.TYPE_PRESSURE -> {
                val high = pressure.sample(e.values[0].toDouble(), e.timestamp / 1e9) ?: return
                val metres = SensorManager.getAltitude(SensorManager.PRESSURE_STANDARD_ATMOSPHERE, high.toFloat())
                if (ground.isNaN()) ground = metres.toDouble()
                up = metres - ground
            }
        }
    }
}
