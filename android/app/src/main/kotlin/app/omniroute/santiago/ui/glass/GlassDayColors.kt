package app.omniroute.santiago.ui.glass

import androidx.compose.ui.graphics.Color

/**
 * Shared daylight ink, control, and overlay tokens for opt-in light Liquid Glass surfaces.
 * Mirrors the dark-glass role of [LiquidGlassTokens] so chrome, search, vehicle, and preview
 * surfaces share one accessible palette without adding a separate theming layer.
 */
internal object GlassDayColors {
    val Surface = Color(0xFFF6F8FB)

    val Ink = Color(0xFF1A1D21)
    // Deepened from #3F434B so secondary text clears WCAG 4.5:1 even under 14% pressed overlay at tint 0.
    val InkSecondary = Color(0xFF31353D)

    // Deepened so colored text clears WCAG 4.5:1 across all slider extremes, fallback veils, and pressed overlays.
    val AccentInk = Color(0xFF0E3260)
    val Navy = Color(0xFF2B4673)
    val You = Color(0xFF0062CC)
    val Alert = Color(0xFF6E072D)
    val Open = Color(0xFF033D17)
    val Warn = Color(0xFF621B03)
    val Live = Color(0xFF023D21)
    val ControlMuted = Color(0xFF525863)

    val Hairline = Color(0x291A1D21) // 16% ink
    val Pressed = Color(0x241A1D21) // 14% ink
}
