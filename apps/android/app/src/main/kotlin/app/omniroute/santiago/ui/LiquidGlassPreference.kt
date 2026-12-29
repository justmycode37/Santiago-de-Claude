package app.omniroute.santiago.ui

import android.app.UiModeManager
import android.content.ContentResolver
import android.content.Context
import android.database.ContentObserver
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings as SystemSettings
import androidx.annotation.RequiresApi
import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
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
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.journeys.LocalFewerStairs
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.storage.GlassTone
import app.omniroute.santiago.storage.Settings

/**
 * Agreed composition local indicating whether the Liquid Glass UI treatment is effectively enabled for map chrome,
 * sheets, and surfaces.
 *
 * Defaults to `false` (opt-in OFF). Provided dynamically (`compositionLocalOf`) high in `Santiago` so toggling the
 * preference recomposes only composables that actually read this local. Hardware/API-level rendering fallbacks are
 * owned by renderer components.
 */
internal val LocalLiquidGlassEnabled: ProvidableCompositionLocal<Boolean> = compositionLocalOf { false }

/**
 * The glass tuning to draw with, previews included. Provided whether or not the glass is on, so read
 * [LocalLiquidGlassEnabled] to decide whether to use it.
 */
internal val LocalGlassAppearance: ProvidableCompositionLocal<GlassAppearance> = compositionLocalOf {
    GlassAppearance()
}

/**
 * True when light glass is asked for: [GlassTone.Light], or [GlassTone.Auto] in the light app theme. The map under the
 * glass (satellite, tiles) does not change it.
 */
internal val LocalGlassLight: ProvidableCompositionLocal<Boolean> = compositionLocalOf { false }

internal val isLiquidGlassEnabled: Boolean
    @Composable @ReadOnlyComposable get() = LocalLiquidGlassEnabled.current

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
     * Suppresses translucent glass when Android's high-contrast accessibility mode is active, without altering or
     * erasing the user's persisted opt-in preference.
     */
    fun effectiveEnabled(optedIn: Boolean): Boolean = optedIn && !highContrastActive
}

private val DefaultLiquidGlassPolicy = LiquidGlassPolicy()

internal val LocalLiquidGlassPolicy: ProvidableCompositionLocal<LiquidGlassPolicy> = compositionLocalOf {
    DefaultLiquidGlassPolicy
}

@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
private object Api34ContrastObserver {
    fun readContrast(context: Context): Float = runCatching {
        context.getSystemService(UiModeManager::class.java)?.contrast ?: 0f
    }
        .getOrDefault(0f)

    fun register(context: Context, onChanged: () -> Unit): (() -> Unit)? {
        val uiMode =
            runCatching {
                context.getSystemService(UiModeManager::class.java)
            }
                .getOrNull() ?: return null
        val executor = runCatching { context.mainExecutor }.getOrNull() ?: return null
        val listener = UiModeManager.ContrastChangeListener { onChanged() }
        val registered = runCatching {
            uiMode.addContrastChangeListener(executor, listener)
            true
        }
            .getOrDefault(false)
        if (!registered) return null
        return { runCatching { uiMode.removeContrastChangeListener(listener) } }
    }
}

internal fun readSystemHighContrast(context: Context): Boolean {
    val highTextContrast = runCatching {
        SystemSettings.Secure.getInt(context.contentResolver, SECURE_HIGH_TEXT_CONTRAST, 0) == 1
    }
        .getOrDefault(false)
    if (highTextContrast) return true
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
        if (Api34ContrastObserver.readContrast(context) >= LIQUID_GLASS_HIGH_CONTRAST_THRESHOLD) {
            return true
        }
    }
    return false
}

/**
 * Tracks Android high-contrast accessibility state while [observe] is true and the host lifecycle is at least
 * [Lifecycle.State.STARTED]. Observes `high_text_contrast_enabled` and Android 14+
 * `UiModeManager.ContrastChangeListener` for immediate mid-session updates (multi-window, accessibility shortcuts)
 * while keeping an `ON_RESUME` safety net and zero device listeners when Liquid Glass is off or stopped.
 */
@Composable
internal fun rememberLiquidGlassPolicy(observe: Boolean = true): LiquidGlassPolicy {
    if (!observe) return DefaultLiquidGlassPolicy
    val rawContext = LocalContext.current
    val context = remember(rawContext) { rawContext.applicationContext ?: rawContext }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var highContrast by remember(context) { mutableStateOf(readSystemHighContrast(context)) }
    DisposableEffect(context, lifecycle) {
        var active = true
        var textResolver: ContentResolver? = null
        var textObserver: ContentObserver? = null
        var removeContrastListener: (() -> Unit)? = null

        val refresh = {
            if (active) highContrast = readSystemHighContrast(context)
        }

        fun attachListeners() {
            if (!active) return
            if (textObserver == null) {
                val resolver = runCatching { context.contentResolver }.getOrNull()
                val uri = runCatching {
                    SystemSettings.Secure.getUriFor(SECURE_HIGH_TEXT_CONTRAST)
                }
                    .getOrNull()
                if (resolver != null && uri != null) {
                    val observer =
                        object : ContentObserver(Handler(Looper.getMainLooper())) {
                            override fun onChange(selfChange: Boolean) = refresh()
                        }
                    val registered = runCatching {
                        resolver.registerContentObserver(uri, false, observer)
                        true
                    }
                        .getOrDefault(false)
                    if (registered) {
                        textResolver = resolver
                        textObserver = observer
                    }
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && removeContrastListener == null) {
                removeContrastListener = Api34ContrastObserver.register(context, refresh)
            }
        }

        fun detachListeners() {
            textObserver?.let { observer ->
                runCatching { textResolver?.unregisterContentObserver(observer) }
            }
            textObserver = null
            textResolver = null
            removeContrastListener?.invoke()
            removeContrastListener = null
        }

        val lifecycleObserver = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> {
                    attachListeners()
                    refresh()
                }
                Lifecycle.Event.ON_RESUME -> refresh()
                Lifecycle.Event.ON_STOP -> detachListeners()
                else -> Unit
            }
        }
        lifecycle.addObserver(lifecycleObserver)
        onDispose {
            active = false
            lifecycle.removeObserver(lifecycleObserver)
            detachListeners()
        }
    }
    return remember(highContrast) { LiquidGlassPolicy(highContrastActive = highContrast) }
}

/**
 * Isolated provider scope so reading [Settings.liquidGlass] does not invalidate `Santiago` itself. Only descendant
 * composables reading [LocalLiquidGlassEnabled], [LocalGlassAppearance] or [LocalGlassLight] recompose when those
 * change. [LocalReducedMotion] is a static local, so the whole content recomposes (keeping its state) when calm glass
 * starts or stops reducing motion.
 */
@Composable
internal fun ProvideLiquidGlassPreference(
    settings: Settings,
    policyOverride: LiquidGlassPolicy? = null,
    content: @Composable () -> Unit,
) {
    val optedIn = settings.liquidGlass
    val policy = policyOverride ?: rememberLiquidGlassPolicy(observe = optedIn)
    val effective = policy.effectiveEnabled(optedIn)
    val appearance = settings.glassAppearance
    val light =
        when (appearance.tone) {
            GlassTone.Auto -> !santiagoColors.isDark
            GlassTone.Light -> true
            GlassTone.Dark -> false
        }
    CompositionLocalProvider(
        LocalLiquidGlassPolicy provides policy,
        LocalLiquidGlassEnabled provides effective,
        LocalGlassAppearance provides appearance,
        LocalGlassLight provides light,
        // Always provided: adding or removing a provider would rebuild the content.
        LocalFewerStairs provides settings.prefs.fewerStairs,
        LocalReducedMotion provides (isReducedMotion || effective && appearance.calm),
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
