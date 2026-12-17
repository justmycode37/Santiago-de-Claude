package app.omniroute.santiago.ui

import android.provider.Settings as SystemSettings
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.IntSize

/**
 * Web palette, typography helpers, and motion curves mirrored from `index.html` (`:root`, `.kj`, `.set-page`).
 */
@Immutable
internal data class SantiagoColors(
    val isDark: Boolean,
    val navy: Color,
    val rose: Color,
    val sun: Color,
    val onSun: Color,
    val tang: Color,
    val you: Color,
    val userBlue: Color,
    val accentInk: Color,
    val alert: Color,
    val warn: Color,
    val pageBg: Color,
    val sheetBg: Color,
    val barBg: Color,
    val barText: Color,
    val barSecondary: Color,
    val pressed: Color,
    val rowBg: Color,
    val hair: Color,
    val clearBg: Color,
    val settingsBg: Color,
    val settingsCard: Color,
    val settingsFill: Color,
    val settingsOff: Color,
    val settingsRail: Color,
) {
    fun iconTintFor(tileColor: Color): Color =
        if (tileColor.luminance() > 0.55f) Navy else Color.White
}

internal val LightSantiagoColors = SantiagoColors(
    isDark = false,
    navy = Color(0xFF344D77),
    rose = Color(0xFFC55A82),
    sun = Color(0xFFFFD34B),
    onSun = Color(0xFF344D77),
    tang = Color(0xFFFF7241),
    you = Color(0xFF0A84FF),
    userBlue = Color(0xFF344D77),
    accentInk = Color(0xFF344D77),
    alert = Color(0xFFA8456B),
    warn = Color(0xFFA64826),
    pageBg = Color(0xFFFCFCFC),
    sheetBg = Color(0xFFFFFFFF),
    barBg = Color(0xFFFFFFFF),
    barText = Color(0xFF1C1C1E),
    barSecondary = Color(0xFF6C6C70),
    pressed = Color(0xFFF2F2F7),
    rowBg = Color(0xFFF2F2F7),
    hair = Color(0x1F3C3C43),
    clearBg = Color(0xFFC7C7CC),
    settingsBg = Color(0xFFF2F2F7),
    settingsCard = Color(0xFFFFFFFF),
    settingsFill = Color(0x29787880),
    settingsOff = Color(0x29787880),
    settingsRail = Color(0xFFD1D1D6),
)

internal val DarkSantiagoColors = SantiagoColors(
    isDark = true,
    navy = Color(0xFF4A6AA3),
    rose = Color(0xFFC55A82),
    sun = Color(0xFFFFD34B),
    onSun = Color(0xFF344D77),
    tang = Color(0xFFFF7241),
    you = Color(0xFF0A84FF),
    userBlue = Color(0xFF4A6AA3),
    accentInk = Color(0xFF9DB4DD),
    alert = Color(0xFFE28CAD),
    warn = Color(0xFFFF7241),
    pageBg = Color(0xFF1C1F24),
    sheetBg = Color(0xFF1C1C1E),
    barBg = Color(0xFF2C2C2E),
    barText = Color(0xFFFFFFFF),
    barSecondary = Color(0xFFAEAEB2),
    pressed = Color(0xFF3A3A3C),
    rowBg = Color(0xFF3A3A3C),
    hair = Color(0x1AFFFFFF),
    clearBg = Color(0xFF636366),
    settingsBg = Color(0xFF000000),
    settingsCard = Color(0xFF1C1C1E),
    settingsFill = Color(0x3D787880),
    settingsOff = Color(0x52787880),
    settingsRail = Color(0xFF3A3A3C),
)

internal val LocalSantiagoColors = staticCompositionLocalOf { LightSantiagoColors }
internal val LocalReducedMotion = staticCompositionLocalOf { false }

internal val santiagoColors: SantiagoColors
    @Composable
    @ReadOnlyComposable
    get() = LocalSantiagoColors.current

internal val isReducedMotion: Boolean
    @Composable
    @ReadOnlyComposable
    get() = LocalReducedMotion.current

internal object SantiagoMotion {
    val SpringEasing = CubicBezierEasing(0.32f, 0.72f, 0f, 1f)
    val BounceEasing = CubicBezierEasing(0.34f, 1.45f, 0.64f, 1f)
    val EaseEasing = CubicBezierEasing(0.2f, 0.8f, 0.2f, 1f)

    fun <T> springTween(durationMs: Int = 300, reducedMotion: Boolean = false): FiniteAnimationSpec<T> =
        if (reducedMotion) snap() else tween(durationMillis = durationMs, easing = SpringEasing)

    fun <T> easeTween(durationMs: Int = 220, reducedMotion: Boolean = false): FiniteAnimationSpec<T> =
        if (reducedMotion) snap() else tween(durationMillis = durationMs, easing = EaseEasing)

    fun sizeSpring(reducedMotion: Boolean): FiniteAnimationSpec<IntSize> =
        if (reducedMotion) snap() else tween(durationMillis = 280, easing = SpringEasing)
}

@Composable
internal fun rememberSystemReducedMotion(): Boolean {
    val context = LocalContext.current
    return remember(context) {
        runCatching {
            SystemSettings.Global.getFloat(
                context.contentResolver,
                SystemSettings.Global.ANIMATOR_DURATION_SCALE,
                1f,
            ) == 0f
        }.getOrDefault(false)
    }
}

@Composable
internal fun rememberPressScale(
    interactionSource: InteractionSource,
    pressedScale: Float = 0.96f,
): Float {
    val pressed by interactionSource.collectIsPressedAsState()
    val reduced = isReducedMotion
    if (!pressed || reduced) return 1f
    return pressedScale
}

@Composable
internal fun SantiagoSectionVisibility(
    visible: Boolean,
    content: @Composable () -> Unit,
) {
    val reduced = isReducedMotion
    val enter: EnterTransition = if (reduced) {
        fadeIn(tween(150))
    } else {
        expandVertically(SantiagoMotion.sizeSpring(false)) + fadeIn(tween(180))
    }
    val exit: ExitTransition = if (reduced) {
        fadeOut(tween(150))
    } else {
        shrinkVertically(SantiagoMotion.sizeSpring(false)) + fadeOut(tween(140))
    }
    AnimatedVisibility(visible = visible, enter = enter, exit = exit) {
        content()
    }
}
