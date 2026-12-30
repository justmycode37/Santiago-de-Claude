package app.omniroute.santiago.indoor

import android.content.Context
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Handler
import android.os.HandlerThread
import kotlin.math.abs

/**
 * The phone's motion sensors feeding an [IndoorSession] (the Android side of `INDOORLOC.Sensors`): steps from the
 * accelerometer, the heading from the gyroscope pulled to the rotation-vector compass (true north via the declination
 * at the station), and the barometer where the phone has one. None of these sensors needs a permission; the
 * step-detector sensor (which would need activity recognition) is not used. Nothing is recorded.
 *
 * Call [start] when the station view is visible and the session has been placed, [stop] when it is not: the listeners
 * are registered only in between. Events are handled on a background thread; every call into the session holds [lock],
 * and [onUpdate] is called on that thread after each change.
 */
class IndoorSensors(
    context: Context,
    private val session: IndoorSession,
    private val lock: Any,
    private val onUpdate: () -> Unit,
) : SensorEventListener {
    /** What the phone has: for a read-out. */
    data class Available(val motion: Boolean, val heading: Boolean, val pressure: Boolean)

    private val sm = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager?
    private val accel = sm?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
    private val gyro = sm?.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
    private val rotation = sm?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
    private val baro = sm?.getDefaultSensor(Sensor.TYPE_PRESSURE)
    val available = Available(accel != null, rotation != null, baro != null)

    private val steps = StepDetector()
    private val heading = HeadingFusion()
    private val pressure = PressureSmoother()
    private val declination: Double = run {
        val (lat, lng) = session.model.toLatLng(0.0, 0.0)
        // the station's own position; the field barely changes with altitude, so sea level is used, not a guess of
        // yours
        GeomagneticField(lat.toFloat(), lng.toFloat(), 0f, System.currentTimeMillis()).declination.toDouble()
    }
    private var up = doubleArrayOf(0.0, 0.0, 1.0)
    private var lastGyroNs: Long? = null
    private var handHeld = true
    private var thread: HandlerThread? = null
    private val rot = FloatArray(9)
    private val ori = FloatArray(3)
    @Volatile
    var running = false
        private set

    fun start() {
        if (running || sm == null) return
        val t = HandlerThread("indoor-sensors").also { it.start() }
        thread = t
        val h = Handler(t.looper)
        accel?.let { sm.registerListener(this, it, SensorManager.SENSOR_DELAY_GAME, h) }
        gyro?.let { sm.registerListener(this, it, SensorManager.SENSOR_DELAY_GAME, h) }
        rotation?.let { sm.registerListener(this, it, SensorManager.SENSOR_DELAY_UI, h) }
        baro?.let { sm.registerListener(this, it, SensorManager.SENSOR_DELAY_NORMAL, h) }
        // time alone moves you on escalators and in lifts: a tick every second while running
        h.postDelayed(
            object : Runnable {
                override fun run() {
                    if (!running) return
                    synchronized(lock) { session.tick(android.os.SystemClock.elapsedRealtime()) }
                    onUpdate()
                    h.postDelayed(this, 1000)
                }
            },
            1000,
        )
        running = true
    }

    fun stop() {
        if (!running) return
        running = false
        sm?.unregisterListener(this)
        thread?.quitSafely()
        thread = null
        running = false
        lastGyroNs = null
        heading.reset()
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    override fun onSensorChanged(ev: SensorEvent) {
        if (!running) return
        // the session's clock is elapsedRealtime (as the screen's); event timestamps only time the sensors themselves
        val tMs = android.os.SystemClock.elapsedRealtime()
        val t = ev.timestamp / 1e9
        when (ev.sensor.type) {
            Sensor.TYPE_ACCELEROMETER -> {
                val ax = ev.values[0].toDouble()
                val ay = ev.values[1].toDouble()
                val az = ev.values[2].toDouble()
                val g = kotlin.math.sqrt(ax * ax + ay * ay + az * az)
                if (g > 0)
                    up =
                        doubleArrayOf(
                            up[0] + 0.05 * (ax / g - up[0]),
                            up[1] + 0.05 * (ay / g - up[1]),
                            up[2] + 0.05 * (az / g - up[2]),
                        )
                val s = steps.sample(ax, ay, az, t) ?: return
                val h = if (handHeld) heading.heading else null
                synchronized(lock) { session.step(tMs, s.length, h, h?.let { maxOf(20.0, heading.sigma) }) }
                onUpdate()
            }
            Sensor.TYPE_GYROSCOPE -> {
                val last = lastGyroNs
                lastGyroNs = ev.timestamp
                if (last == null) return
                val dt = ((ev.timestamp - last) / 1e9).coerceIn(0.0, 0.2)
                // rate about the vertical (counter-clockwise positive, seen from above) → compass degrees (clockwise)
                val n = kotlin.math.sqrt(up[0] * up[0] + up[1] * up[1] + up[2] * up[2]).takeIf { it > 0 } ?: return
                val yaw = (ev.values[0] * up[0] + ev.values[1] * up[1] + ev.values[2] * up[2]) / n
                heading.gyro(-Math.toDegrees(yaw) * dt)
            }
            Sensor.TYPE_ROTATION_VECTOR -> {
                SensorManager.getRotationMatrixFromVector(rot, ev.values)
                SensorManager.getOrientation(rot, ori)
                // phone roughly flat or tilted towards you = in hand; upright and swinging = pocket (as the web's
                // |beta| < 80°)
                handHeld = abs(Math.toDegrees(ori[1].toDouble())) < 80
                val az = (Math.toDegrees(ori[0].toDouble()) + declination + 360) % 360
                val acc = if (ev.values.size > 4 && ev.values[4] > 0) Math.toDegrees(ev.values[4].toDouble()) else null
                heading.compass(az, t, acc)
            }
            Sensor.TYPE_PRESSURE -> {
                val p = pressure.sample(ev.values[0].toDouble(), t) ?: return
                synchronized(lock) { session.pressure(tMs, p) }
                onUpdate()
            }
        }
    }
}
