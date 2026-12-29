package app.omniroute.santiago;

import android.content.Context;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;

import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

/**
 * Exposes the Android barometric pressure sensor to apps/web/src/indoorloc.ts (expects
 * window.Capacitor.Plugins.Barometer with startMeasurementUpdates, stopMeasurementUpdates, and
 * 'measurement' events carrying { pressure, hPa }).
 */
@CapacitorPlugin(name = "Barometer")
public class BarometerPlugin extends Plugin implements SensorEventListener {

    private static final long MIN_INTERVAL_NS = 250_000_000L; // ~4 Hz
    private final Object lock = new Object();
    private SensorManager sensorManager;
    private Sensor pressureSensor;
    private boolean active = false;
    private boolean resumed = false;
    private boolean registered = false;
    private long lastEmitNs = 0L;

    @Override
    public void load() {
        sensorManager = (SensorManager) getContext().getSystemService(Context.SENSOR_SERVICE);
        if (sensorManager != null) {
            pressureSensor = sensorManager.getDefaultSensor(Sensor.TYPE_PRESSURE);
        }
    }

    @PluginMethod
    public void startMeasurementUpdates(PluginCall call) {
        if (sensorManager == null || pressureSensor == null) {
            call.reject("Barometer sensor not available on this device");
            return;
        }
        synchronized (lock) {
            active = true;
            if (resumed) registerLocked();
        }
        call.resolve();
    }

    @PluginMethod
    public void stopMeasurementUpdates(PluginCall call) {
        synchronized (lock) {
            active = false;
            unregisterLocked();
        }
        call.resolve();
    }

    private void registerLocked() {
        if (registered || sensorManager == null || pressureSensor == null) return;
        lastEmitNs = 0L;
        // Ask the sensor hub for 4 Hz directly (250 ms) instead of waking the AP at SENSOR_DELAY_UI
        // (~16 Hz)
        // and discarding 3 of every 4 readings.
        registered = sensorManager.registerListener(this, pressureSensor, 250_000);
    }

    private void unregisterLocked() {
        if (!registered || sensorManager == null) return;
        sensorManager.unregisterListener(this);
        registered = false;
    }

    @Override
    protected void handleOnPause() {
        synchronized (lock) {
            resumed = false;
            unregisterLocked();
        }
    }

    @Override
    protected void handleOnResume() {
        synchronized (lock) {
            resumed = true;
            if (active) registerLocked();
        }
    }

    @Override
    protected void handleOnDestroy() {
        synchronized (lock) {
            active = false;
            resumed = false;
            unregisterLocked();
        }
    }

    @Override
    public void onSensorChanged(SensorEvent event) {
        if (event == null || event.values == null || event.values.length == 0) return;
        float hPa = event.values[0];
        if (Float.isNaN(hPa) || Float.isInfinite(hPa)) return;
        synchronized (lock) {
            if (!active || !resumed) return;
            long now = event.timestamp;
            if (lastEmitNs != 0L && (now - lastEmitNs) < MIN_INTERVAL_NS) return;
            lastEmitNs = now;
        }
        JSObject data = new JSObject();
        data.put("pressure", (double) hPa);
        data.put("hPa", (double) hPa);
        // Dispatch on Capacitor's plugin thread so Plugin.eventListeners is never read concurrently
        // with add/removeListener
        execute(() -> {
            synchronized (lock) {
                if (!active || !resumed) return;
            }
            notifyListeners("measurement", data);
        });
    }

    @Override
    public void onAccuracyChanged(Sensor sensor, int accuracy) {
        // No action required.
    }
}
