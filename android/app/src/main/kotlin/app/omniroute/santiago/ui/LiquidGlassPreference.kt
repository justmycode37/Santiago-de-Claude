package app.omniroute.santiago.ui

import android.app.UiModeManager
import android.content.Context
import android.os.Build
import android.provider.Settings as SystemSettings
import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ProvidableCompositionLocal
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import app.omniroute.santiago.storage.Settings

/**
 * Agreed composition local indicating whether the Liquid Glass UI treatment is effectively enabled
 * for map chrome, sheets, and surfaces.
 *
 * Defaults to `false` (opt-in OFF). Provided dynamically (`compositionLocalOf`) high in `Santiago`
 * so toggling the preference recomposes only composables that actually read this local.
 * Hardware/API-level rendering fallbacks are owned by renderer components.
 */
internal val LocalLiquidGlassEnabled: ProvidableCompositionLocal<Boolean> = compositionLocalOf { false }

internal val isLiquidGlassEnabled: Boolean
    @Composable
    @ReadOnlyComposable
    get() = LocalLiquidGlassEnabled.current

internal const val LIQUID_GLASS_DEV_SECTION_TAG = "settings-dev-section"
internal const val LIQUID_GLASS_TOGGLE_TAG = "settings-liquid-glass-toggle"

/** Android 14+ `UiModeManager.getContrast()` reports 0.0 (standard), 0.5 (medium), 1.0 (high). */
internal const val LIQUID_GLASS_HIGH_CONTRAST_THRESHOLD = 0.5f

private const val SECURE_HIGH_TEXT_CONTRAST = "high_text_contrast_enabled"

@Immutable
internal data class LiquidGlassPolicy(
    val highContrastActive: Boolean = false,
) {
    /**
     * Suppresses translucent glass when Android's high-contrast accessibility mode is active,
     * without altering or erasing the user's persisted opt-in preference.
     */
    fun effectiveEnabled(optedIn: Boolean): Boolean = optedIn && !highContrastActive
}

internal val LocalLiquidGlassPolicy: ProvidableCompositionLocal<LiquidGlassPolicy> =
    compositionLocalOf { LiquidGlassPolicy() }

internal fun readSystemHighContrast(context: Context): Boolean {
    val highTextContrast = runCatching {
        SystemSettings.Secure.getInt(context.contentResolver, SECURE_HIGH_TEXT_CONTRAST, 0) == 1
    }.getOrDefault(false)
    if (highTextContrast) return true
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
        val uiContrast = runCatching {
            context.getSystemService(UiModeManager::class.java)?.contrast ?: 0f
        }.getOrDefault(0f)
        if (uiContrast >= LIQUID_GLASS_HIGH_CONTRAST_THRESHOLD) return true
    }
    return false
}

@Composable
internal fun rememberLiquidGlassPolicy(): LiquidGlassPolicy {
    val context = LocalContext.current
    var highContrast by remember(context) { mutableStateOf(readSystemHighContrast(context)) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        highContrast = readSystemHighContrast(context)
    }
    return remember(highContrast) { LiquidGlassPolicy(highContrastActive = highContrast) }
}

/**
 * Isolated provider scope so reading [Settings.liquidGlass] does not invalidate `Santiago` itself.
 * Only descendant composables reading [LocalLiquidGlassEnabled] recompose when the switch changes.
 */
@Composable
internal fun ProvideLiquidGlassPreference(
    settings: Settings,
    policyOverride: LiquidGlassPolicy? = null,
    content: @Composable () -> Unit,
) {
    val policy = policyOverride ?: rememberLiquidGlassPolicy()
    val effective = policy.effectiveEnabled(settings.liquidGlass)
    CompositionLocalProvider(
        LocalLiquidGlassPolicy provides policy,
        LocalLiquidGlassEnabled provides effective,
        content = content,
    )
}

@Composable
internal fun LiquidGlassDevRow(
    checked: Boolean,
    highContrastActive: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(modifier = modifier) {
        Group {
            WebSettingsToggle(
                title = "Liquid Glass",
                checked = checked,
                iconPath = WebIcons.LiquidGlass,
                iconColor = santiagoColors.navy,
                detail = "Experimental translucent glass look for map controls and panels.",
                modifier = Modifier.testTag(LIQUID_GLASS_TOGGLE_TAG),
                onCheckedChange = onCheckedChange,
            )
        }
        if (checked && highContrastActive) {
            GroupFootnote(
                text = tr("Paused while Android high contrast is on. Your choice stays saved."),
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            )
        }
    }
}
