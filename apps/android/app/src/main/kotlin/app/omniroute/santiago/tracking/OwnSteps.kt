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
import app.omniroute.santiago.indoor.StepDetector

/**
 * Steps and height near the stop where they get off: below ground, where fixes are rough or none, only these tell that
 * somebody has left the vehicle. Counted from the accelerometer as in the 3D stations, which needs no permission, and
 * only in the last two minutes of a ride. Nothing is recorded.
 */
internal class OwnSteps(private val app: Context, private val onStep: (n: Int, up: Double?, atS: Double) -> Unit) :
    SensorEventListener {
    private val main = Handler(Looper.getMainLooper())
    private var thread: HandlerThread? = null
    private var detector = StepDetector()
    private var pressure = PressureSmoother()
    private var ground = Double.NaN
    @Volatile private var up: Double? = null
    private var n = 0

    fun start() {
        if (thread != null) return
        val manager = app.getSystemService(SensorManager::class.java) ?: return
        val motion = manager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
        val t = HandlerThread("own-steps").also { it.start() }
        thread = t
        detector = StepDetector()
        pressure = PressureSmoother()
        ground = Double.NaN
        up = null
        val handler = Handler(t.looper)
        manager.registerListener(this, motion, SensorManager.SENSOR_DELAY_GAME, handler)
        manager.getDefaultSensor(Sensor.TYPE_PRESSURE)?.let {
            manager.registerListener(this, it, SensorManager.SENSOR_DELAY_NORMAL, handler)
        }
        // (where the counting begins: the steps are those since)
        onStep(n, null, System.currentTimeMillis() / 1000.0)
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
        val t = e.timestamp / 1e9
        when (e.sensor.type) {
            Sensor.TYPE_ACCELEROMETER -> {
                detector.sample(e.values[0].toDouble(), e.values[1].toDouble(), e.values[2].toDouble(), t) ?: return
                val ago = (SystemClock.elapsedRealtimeNanos() - e.timestamp).coerceIn(0L, 10_000_000_000L) / 1e9
                val at = System.currentTimeMillis() / 1000.0 - ago
                val high = up
                main.post { if (thread != null) onStep(++n, high, at) }
            }
            Sensor.TYPE_PRESSURE -> {
                val high = pressure.sample(e.values[0].toDouble(), t) ?: return
                val metres = SensorManager.getAltitude(SensorManager.PRESSURE_STANDARD_ATMOSPHERE, high.toFloat())
                if (ground.isNaN()) ground = metres.toDouble()
                up = metres - ground
            }
        }
    }
}
