package app.omniroute.santiago.map.glass

import android.app.UiModeManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.PowerManager
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.ui.readSystemHighContrast

/** PowerManager.THERMAL_STATUS_SEVERE: from here on the GPU work of glass is not worth the heat. */
internal const val GLASS_THERMAL_LIMIT = 3

/** What the device says right now about whether glass may be drawn. */
internal data class GlassConditions(
    val powerSave: Boolean = false,
    val thermalStatus: Int = 0,
    val highContrast: Boolean = false,
) {
    val allowed
        get() = glassAllowed(powerSave, thermalStatus, highContrast)
}

internal fun glassAllowed(powerSave: Boolean, thermalStatus: Int, highContrast: Boolean) =
    !powerSave && thermalStatus < GLASS_THERMAL_LIMIT && !highContrast

internal fun readGlassConditions(context: Context): GlassConditions {
    val power = context.getSystemService(PowerManager::class.java)
    val thermal =
        if (Build.VERSION.SDK_INT >= 29) runCatching { power?.currentThermalStatus ?: 0 }.getOrDefault(0) else 0
    // The same contrast rule as the preference (LiquidGlassPolicy), read again here: a contrast change while the
    // app runs reaches the map at once, before the policy reads it on the next resume.
    return GlassConditions(power?.isPowerSaveMode == true, thermal, readSystemHighContrast(context))
}

/**
 * Whether the device lets glass be drawn now (battery saver, thermal state, contrast settings). Listens to the system
 * while composed and reads again when the app comes back; compose it only while liquid glass is switched on.
 */
@Composable
internal fun rememberGlassAllowed(): Boolean {
    val context = LocalContext.current.applicationContext
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var conditions by remember(context) { mutableStateOf(readGlassConditions(context)) }
    DisposableEffect(context, lifecycle) {
        val refresh = { conditions = readGlassConditions(context) }
        val receiver =
            object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) = refresh()
            }
        ContextCompat.registerReceiver(
            context,
            receiver,
            IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        val main = ContextCompat.getMainExecutor(context)
        val power = context.getSystemService(PowerManager::class.java)
        val thermal =
            if (Build.VERSION.SDK_INT >= 29 && power != null) {
                PowerManager.OnThermalStatusChangedListener { refresh() }
                    .also {
                        runCatching { power.addThermalStatusListener(main, it) }
                    }
            } else null
        val uiMode = if (Build.VERSION.SDK_INT >= 34) context.getSystemService(UiModeManager::class.java) else null
        val contrast =
            if (Build.VERSION.SDK_INT >= 34 && uiMode != null) {
                UiModeManager.ContrastChangeListener { refresh() }
                    .also {
                        runCatching { uiMode.addContrastChangeListener(main, it) }
                    }
            } else null
        val resumed = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_RESUME) refresh() }
        lifecycle.addObserver(resumed)
        onDispose {
            lifecycle.removeObserver(resumed)
            runCatching { context.unregisterReceiver(receiver) }
            if (Build.VERSION.SDK_INT >= 29 && thermal != null) {
                runCatching { power?.removeThermalStatusListener(thermal) }
            }
            if (Build.VERSION.SDK_INT >= 34 && contrast != null) {
                runCatching { uiMode?.removeContrastChangeListener(contrast) }
            }
        }
    }
    return conditions.allowed
}
