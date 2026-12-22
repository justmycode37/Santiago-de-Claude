package app.omniroute.santiago.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.storage.GlassTone
import app.omniroute.santiago.ui.glass.GlassDayColors
import app.omniroute.santiago.ui.glass.LiquidGlassTokens

internal const val SETTINGS_APPEARANCE_CARD_TAG = "settings-appearance-card"

private val ArtworkHeight = 88.dp

internal enum class AppearanceStatus { Off, Paused, On }

/** What the card says about the glass. [preset] is null for tuning that matches no named look. */
@Immutable
internal data class AppearanceCardState(
    val status: AppearanceStatus,
    val preset: GlassPreset?,
    /** English keys read out by screen readers only: what the short visible label leaves out. */
    val spokenKeys: List<String> = emptyList(),
)

internal fun resolveAppearanceCardState(
    liquidGlassEnabled: Boolean,
    highContrastActive: Boolean,
    appearance: GlassAppearance,
): AppearanceCardState {
    val clean = appearance.sanitized()
    val status = when {
        !liquidGlassEnabled -> AppearanceStatus.Off
        highContrastActive -> AppearanceStatus.Paused
        else -> AppearanceStatus.On
    }
    return AppearanceCardState(
        status = status,
        preset = GlassPreset.of(clean),
        spokenKeys = when (status) {
            AppearanceStatus.Off -> emptyList()
            AppearanceStatus.Paused -> listOf("Paused by high contrast")
            AppearanceStatus.On -> listOfNotNull(
                when (clean.tone) {
                    GlassTone.Auto -> null
                    GlassTone.Light -> "Light glass"
                    GlassTone.Dark -> "Dark glass"
                },
                "Calm motion".takeIf { clean.calm },
            )
        },
    )
}

/** One line for the feature and its look, so no node reads just "Liquid Glass" like the switch under Dev. */
@Composable
private fun AppearanceCardState.statusLabel(): String {
    val look = when (status) {
        AppearanceStatus.Off -> tr("Off")
        AppearanceStatus.Paused -> tr("Paused")
        AppearanceStatus.On -> preset?.label() ?: tr("Custom")
    }
    return "${tr("Liquid Glass")} · $look"
}

/** The artwork takes the room a wide screen has to spare, but never squeezes the text on a phone. */
internal fun appearanceArtworkWidth(contentWidth: Dp): Dp = (contentWidth * 0.42f).coerceIn(132.dp, 260.dp)

/** Start color of the wash behind the text while glass shows; it fades out across the card. */
internal fun appearanceCardWash(colors: SantiagoColors): Color =
    if (colors.isDark) colors.navy.copy(alpha = 0.20f) else colors.you.copy(alpha = 0.055f)

internal fun appearancePressedCard(colors: SantiagoColors): Color =
    if (colors.isDark) Color(0xFF25262A) else Color(0xFFF6F7FA)

/**
 * Prominent top card in Settings previewing Santiago's map chrome appearance with native
 * miniature Swiss transit-map artwork and a single accessible 48dp+ entry action.
 */
@Composable
internal fun SettingsAppearanceCard(
    liquidGlassEnabled: Boolean,
    highContrastActive: Boolean,
    appearance: GlassAppearance,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val hPad = settingsHorizontalPadding()
    val fontScale = LocalDensity.current.fontScale

    val cleanAppearance = remember(appearance) { appearance.sanitized() }
    val state = remember(liquidGlassEnabled, highContrastActive, cleanAppearance) {
        resolveAppearanceCardState(liquidGlassEnabled, highContrastActive, cleanAppearance)
    }
    val effectiveGlass = state.status == AppearanceStatus.On
    val effectiveLightGlass = when (cleanAppearance.tone) {
        GlassTone.Auto -> !colors.isDark
        GlassTone.Light -> true
        GlassTone.Dark -> false
    }

    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        targetValue = rememberPressScale(interaction, pressedScale = 0.985f),
        animationSpec = SantiagoMotion.springTween(180, reduced),
        label = "appearanceCardScale",
    )
    val baseCardBg = if (pressed) appearancePressedCard(colors) else colors.settingsCard
    val animatedCardBg by animateColorAsState(
        targetValue = baseCardBg,
        animationSpec = SantiagoMotion.easeTween(120, reduced),
        label = "appearanceCardBg",
    )
    val cardBorderColor = when {
        effectiveGlass && colors.isDark -> Color.White.copy(alpha = 0.14f)
        effectiveGlass -> colors.navy.copy(alpha = 0.18f)
        colors.isDark -> Color.White.copy(alpha = 0.08f)
        else -> colors.hair
    }
    val heroTintBrush = if (effectiveGlass) {
        Brush.linearGradient(colors = listOf(appearanceCardWash(colors), Color.Transparent))
    } else {
        null
    }

    val statusLabel = state.statusLabel()
    val translator = currentTranslator()
    val spokenState = state.spokenKeys.joinToString(separator = ", ") { translator(it) }

    val cardShape = RoundedCornerShape(22.dp)
    Surface(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = hPad)
            .scale(pressScale)
            .testTag(SETTINGS_APPEARANCE_CARD_TAG)
            .semantics { if (spokenState.isNotEmpty()) stateDescription = spokenState }
            .clip(cardShape)
            .clickable(
                role = Role.Button,
                interactionSource = interaction,
                indication = null,
                onClick = onClick,
            )
            .heightIn(min = 48.dp),
        shape = cardShape,
        color = animatedCardBg,
        border = BorderStroke(0.75.dp, cardBorderColor),
    ) {
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxWidth()
                .then(if (heroTintBrush != null) Modifier.background(heroTintBrush) else Modifier)
                .padding(14.dp),
        ) {
            val stackedLayout = maxWidth < 288.dp || fontScale >= 1.35f
            val artworkWidth = appearanceArtworkWidth(maxWidth)
            if (stackedLayout) {
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    TransitGlassPreviewCanvas(
                        darkMap = colors.isDark,
                        glassOn = effectiveGlass,
                        lightGlass = effectiveLightGlass,
                        appearance = cleanAppearance,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(ArtworkHeight),
                    )
                    AppearanceCardCopy(statusLabel)
                }
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    AppearanceCardCopy(statusLabel, Modifier.weight(1f))
                    TransitGlassPreviewCanvas(
                        darkMap = colors.isDark,
                        glassOn = effectiveGlass,
                        lightGlass = effectiveLightGlass,
                        appearance = cleanAppearance,
                        modifier = Modifier
                            .width(artworkWidth)
                            .height(ArtworkHeight),
                    )
                }
            }
        }
    }
}

@Composable
private fun AppearanceCardCopy(statusLabel: String, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    Column(modifier = modifier) {
        Text(
            text = tr("Appearance"),
            style = MaterialTheme.typography.titleMedium,
            fontSize = 19.sp,
            lineHeight = 23.sp,
            letterSpacing = (-0.25).sp,
            fontWeight = FontWeight.Bold,
            color = colors.barText,
        )
        Spacer(Modifier.height(2.dp))
        Text(
            text = statusLabel,
            style = MaterialTheme.typography.bodySmall,
            color = colors.barSecondary,
        )
        Spacer(Modifier.height(8.dp))
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                text = tr("Customize"),
                // Yields to the arrow, so a long translation wraps instead of pushing it out.
                modifier = Modifier.weight(1f, fill = false),
                style = MaterialTheme.typography.labelLarge,
                fontSize = 13.5.sp,
                fontWeight = FontWeight.SemiBold,
                color = colors.accentInk,
            )
            Icon(
                imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                contentDescription = null,
                tint = colors.accentInk,
                modifier = Modifier.size(16.dp),
            )
        }
    }
}

/**
 * Miniature native Swiss transit-map artwork topped with either a frosted/refracted Liquid Glass
 * capsule sample or a crisp matte bar capsule matching the user's current settings.
 */
@Composable
private fun TransitGlassPreviewCanvas(
    darkMap: Boolean,
    glassOn: Boolean,
    lightGlass: Boolean,
    appearance: GlassAppearance,
    modifier: Modifier = Modifier,
) {
    val frameShape = RoundedCornerShape(16.dp)
    val frameBorder = if (darkMap) Color.White.copy(alpha = 0.14f) else Color(0x1F202938)
    val frost = appearance.frost.coerceIn(0f, 1f)
    val tint = appearance.tint.coerceIn(0f, 1f)
    val depth = appearance.depth.coerceIn(0f, 1f)

    Box(
        modifier = modifier
            .clip(frameShape)
            .border(0.75.dp, frameBorder, frameShape)
            .clearAndSetSemantics {},
    ) {
        Canvas(modifier = Modifier.matchParentSize()) {
            val w = size.width
            val h = size.height
            if (w <= 1f || h <= 1f) return@Canvas

            val palette = if (darkMap) DarkPreviewPalette else LightPreviewPalette
            drawMiniTransitMap(w = w, h = h, palette = palette, softness = 0f, alphaScale = 1f)

            val capW = (w * 0.78f).coerceAtMost(148.dp.toPx())
            val capH = (h * 0.34f).coerceIn(26.dp.toPx().coerceAtMost(h), 34.dp.toPx())
            val capLeft = (w - capW) * 0.5f
            val capTop = (h - capH - (h * 0.15f).coerceAtLeast(8.dp.toPx())).coerceAtLeast(0f)
            val capRadius = capH * 0.5f
            val capCenter = Offset(capLeft + capW * 0.5f, capTop + capH * 0.5f)
            val capsulePath = Path().apply {
                addRoundRect(
                    RoundRect(
                        rect = Rect(capLeft, capTop, capLeft + capW, capTop + capH),
                        cornerRadius = CornerRadius(capRadius, capRadius),
                    ),
                )
            }

            if (glassOn) {
                // Depth-driven ambient elevation shadows beneath the glass lens capsule.
                val shadowSteps = 4
                val shadowDrop = (1.5f + depth * 4.5f).dp.toPx()
                val shadowAlphaBase = 0.045f + depth * 0.055f
                for (i in shadowSteps downTo 1) {
                    val spread = (i * (0.9f + depth * 0.9f)).dp.toPx()
                    val yOffset = shadowDrop * (i / shadowSteps.toFloat())
                    drawRoundRect(
                        color = Color.Black.copy(alpha = shadowAlphaBase / i),
                        topLeft = Offset(capLeft - spread * 0.45f, capTop + yOffset),
                        size = Size(capW + spread * 0.9f, capH + spread * 0.5f),
                        cornerRadius = CornerRadius(capRadius + spread * 0.4f, capRadius + spread * 0.4f),
                    )
                }

                // Optical refraction + simulated frost diffusion inside the clipped lens capsule.
                val lensMag = 1.03f + depth * 0.12f
                val lensShiftY = -(depth - 0.5f) * 3.5.dp.toPx()
                clipPath(capsulePath) {
                    withTransform({
                        translate(left = 0f, top = lensShiftY)
                        scale(scaleX = lensMag, scaleY = lensMag, pivot = capCenter)
                    }) {
                        // Broad soft halo simulates frosted blur without requiring API 31+ RenderEffect.
                        val blurSpread = 0.45f + frost * 1.45f
                        drawMiniTransitMap(
                            w = w,
                            h = h,
                            palette = palette,
                            softness = blurSpread,
                            alphaScale = 0.55f + (1f - frost) * 0.35f,
                        )
                    }

                    // Tone + tint glass wash. Lift light glass over the dark mini-map so preview glyphs stay legible without going opaque.
                    val washBase = if (lightGlass) GlassDayColors.Surface else Color(0xFF1D222D)
                    val washTopAlpha = when {
                        lightGlass && darkMap -> 0.74f + frost * 0.10f + tint * 0.06f
                        lightGlass -> 0.28f + frost * 0.24f + tint * 0.18f
                        else -> 0.32f + frost * 0.20f + tint * 0.22f
                    }.coerceIn(0.18f, 0.90f)
                    val washBottomAlpha = when {
                        lightGlass && darkMap -> washTopAlpha - 0.06f
                        else -> washTopAlpha * 0.68f
                    }.coerceIn(0.12f, 0.84f)
                    drawRect(
                        brush = Brush.verticalGradient(
                            colors = listOf(
                                washBase.copy(alpha = washTopAlpha),
                                washBase.copy(alpha = washBottomAlpha),
                            ),
                            startY = capTop,
                            endY = capTop + capH,
                        ),
                        topLeft = Offset(capLeft, capTop),
                        size = Size(capW, capH),
                    )

                    // Subtle chromatic edge dispersion inspired by LiquidGlassTokens.
                    val dispAlpha = 0.08f + depth * 0.12f
                    drawRect(
                        brush = Brush.linearGradient(
                            colors = listOf(
                                LiquidGlassTokens.DispersionCool.copy(alpha = dispAlpha),
                                Color.Transparent,
                                LiquidGlassTokens.DispersionWarm.copy(alpha = dispAlpha * 0.85f),
                            ),
                            start = Offset(capLeft, capTop),
                            end = Offset(capLeft + capW, capTop + capH),
                        ),
                        topLeft = Offset(capLeft, capTop),
                        size = Size(capW, capH),
                    )

                    // Top specular gloss sheen.
                    val sheenAlpha = (if (lightGlass) 0.52f else 0.26f) * (0.65f + depth * 0.35f)
                    drawRect(
                        brush = Brush.verticalGradient(
                            colors = listOf(
                                Color.White.copy(alpha = sheenAlpha),
                                Color.White.copy(alpha = sheenAlpha * 0.22f),
                                Color.Transparent,
                            ),
                            startY = capTop,
                            endY = capTop + capH * 0.58f,
                        ),
                        topLeft = Offset(capLeft, capTop),
                        size = Size(capW, capH * 0.58f),
                    )

                    // Miniature capsule chrome items (mirrors Santiago's 3-slot bottom bar).
                    drawPreviewBarChrome(
                        capLeft = capLeft,
                        capTop = capTop,
                        capW = capW,
                        capH = capH,
                        lightSurface = lightGlass,
                        glassOn = true,
                    )
                }

                // 135° directional specular rim around the glass capsule.
                val rimScale = if (lightGlass) 0.92f else 0.68f
                val rimStops = Array(LiquidGlassTokens.RimStops.size) { i ->
                    val alpha = LiquidGlassTokens.RimAlphas[i]
                    LiquidGlassTokens.RimStops[i] to Color.White.copy(
                        alpha = (alpha * rimScale * (0.75f + depth * 0.25f)).coerceIn(0f, 1f),
                    )
                }
                drawRoundRect(
                    brush = Brush.linearGradient(
                        colorStops = rimStops,
                        start = Offset(capLeft, capTop),
                        end = Offset(capLeft + capW, capTop + capH),
                    ),
                    topLeft = Offset(capLeft, capTop),
                    size = Size(capW, capH),
                    cornerRadius = CornerRadius(capRadius, capRadius),
                    style = Stroke(width = 1.15.dp.toPx()),
                )

                // Hairline outer definition keeps glass crisp over bright river or snow zones.
                drawRoundRect(
                    color = if (lightGlass) Color(0x281D2B44) else Color(0x3D000000),
                    topLeft = Offset(capLeft - 0.35.dp.toPx(), capTop - 0.35.dp.toPx()),
                    size = Size(capW + 0.7.dp.toPx(), capH + 0.7.dp.toPx()),
                    cornerRadius = CornerRadius(capRadius + 0.35.dp.toPx(), capRadius + 0.35.dp.toPx()),
                    style = Stroke(width = 0.65.dp.toPx()),
                )
            } else {
                // Standard solid matte capsule when Liquid Glass is OFF.
                drawRoundRect(
                    color = Color.Black.copy(alpha = if (darkMap) 0.34f else 0.11f),
                    topLeft = Offset(capLeft, capTop + 2.dp.toPx()),
                    size = Size(capW, capH),
                    cornerRadius = CornerRadius(capRadius, capRadius),
                )
                val solidBg = if (darkMap) Color(0xFF282B31) else Color.White
                drawRoundRect(
                    color = solidBg,
                    topLeft = Offset(capLeft, capTop),
                    size = Size(capW, capH),
                    cornerRadius = CornerRadius(capRadius, capRadius),
                )
                drawRoundRect(
                    color = if (darkMap) Color.White.copy(alpha = 0.14f) else Color(0x243C3C43),
                    topLeft = Offset(capLeft, capTop),
                    size = Size(capW, capH),
                    cornerRadius = CornerRadius(capRadius, capRadius),
                    style = Stroke(width = 0.85.dp.toPx()),
                )
                drawPreviewBarChrome(
                    capLeft = capLeft,
                    capTop = capTop,
                    capW = capW,
                    capH = capH,
                    lightSurface = !darkMap,
                    glassOn = false,
                )
            }
        }
    }
}

private data class MiniMapPalette(
    val landTop: Color,
    val landBottom: Color,
    val park: Color,
    val parkAlt: Color,
    val block: Color,
    val water: Color,
    val waterEdge: Color,
    val street: Color,
    val rail: Color,
    val tram: Color,
    val regional: Color,
    val ferry: Color,
    val stationFill: Color,
    val stationRing: Color,
)

private val LightPreviewPalette = MiniMapPalette(
    landTop = Color(0xFFF6F3EC),
    landBottom = Color(0xFFEBE7DD),
    park = Color(0xFFD6E6CB),
    parkAlt = Color(0xFFC9DFBC),
    block = Color(0xFFE2DCD0),
    water = Color(0xFFB7DBF2),
    waterEdge = Color(0xFF9AC6E5),
    street = Color(0xC9FFFFFF),
    rail = Color(0xFFC55A82),
    tram = Color(0xFFFF7241),
    regional = Color(0xFF344D77),
    ferry = Color(0xFFCE9A14),
    stationFill = Color(0xFFFFFFFF),
    stationRing = Color(0xFF284169),
)

private val DarkPreviewPalette = MiniMapPalette(
    landTop = Color(0xFF1D2431),
    landBottom = Color(0xFF141923),
    park = Color(0xFF1F302B),
    parkAlt = Color(0xFF243933),
    block = Color(0xFF222A37),
    water = Color(0xFF163652),
    waterEdge = Color(0xFF214E73),
    street = Color(0x992D3849),
    rail = Color(0xFFE0789F),
    tram = Color(0xFFFF8A60),
    regional = Color(0xFF7298D8),
    ferry = Color(0xFFFFD34B),
    stationFill = Color(0xFF141923),
    stationRing = Color(0xFFE6ECF7),
)

private fun DrawScope.drawMiniTransitMap(
    w: Float,
    h: Float,
    palette: MiniMapPalette,
    softness: Float,
    alphaScale: Float,
) {
    // Base cartographic paper / midnight slate.
    drawRect(
        brush = Brush.linearGradient(
            colors = listOf(palette.landTop, palette.landBottom),
            start = Offset.Zero,
            end = Offset(w, h),
        ),
        size = Size(w, h),
    )

    // Subtle Alpine green park polygons.
    val parkLeft = Path().apply {
        moveTo(0f, h * 0.56f)
        lineTo(w * 0.27f, h * 0.48f)
        lineTo(w * 0.34f, h * 0.72f)
        lineTo(w * 0.16f, h)
        lineTo(0f, h)
        close()
    }
    drawPath(parkLeft, color = palette.park.copy(alpha = alphaScale))

    val parkRight = Path().apply {
        moveTo(w * 0.74f, 0f)
        lineTo(w, 0f)
        lineTo(w, h * 0.34f)
        lineTo(w * 0.80f, h * 0.28f)
        close()
    }
    drawPath(parkRight, color = palette.parkAlt.copy(alpha = alphaScale))

    // Winding Swiss river / lake band crossing beneath the floating capsule.
    val riverPath = Path().apply {
        moveTo(-w * 0.08f, h * 0.26f)
        cubicTo(w * 0.22f, h * 0.14f, w * 0.34f, h * 0.62f, w * 0.64f, h * 0.56f)
        cubicTo(w * 0.82f, h * 0.52f, w * 0.90f, h * 0.76f, w * 1.08f, h * 0.70f)
    }
    val riverBaseWidth = (h * 0.21f).coerceAtLeast(14.dp.toPx())
    val extraSpread = softness * 6.dp.toPx()
    drawPath(
        path = riverPath,
        color = palette.waterEdge.copy(alpha = alphaScale * (if (softness > 0f) 0.55f else 0.9f)),
        style = Stroke(width = riverBaseWidth + 2.dp.toPx() + extraSpread, cap = StrokeCap.Round),
    )
    drawPath(
        path = riverPath,
        color = palette.water.copy(alpha = alphaScale),
        style = Stroke(width = riverBaseWidth + extraSpread * 0.45f, cap = StrokeCap.Round),
    )

    // Subtle urban block footprints & street grid.
    val blockColor = palette.block.copy(alpha = alphaScale * (if (softness > 0f) 0.45f else 0.9f))
    drawRoundRect(
        color = blockColor,
        topLeft = Offset(w * 0.39f, h * 0.10f),
        size = Size(w * 0.14f, h * 0.16f),
        cornerRadius = CornerRadius(2.dp.toPx(), 2.dp.toPx()),
    )
    drawRoundRect(
        color = blockColor,
        topLeft = Offset(w * 0.56f, h * 0.14f),
        size = Size(w * 0.12f, h * 0.19f),
        cornerRadius = CornerRadius(2.dp.toPx(), 2.dp.toPx()),
    )
    drawRoundRect(
        color = blockColor,
        topLeft = Offset(w * 0.40f, h * 0.72f),
        size = Size(w * 0.18f, h * 0.18f),
        cornerRadius = CornerRadius(2.dp.toPx(), 2.dp.toPx()),
    )

    val streetColor = palette.street.copy(alpha = palette.street.alpha * alphaScale)
    val streetWidth = 1.dp.toPx() + softness * 1.4.dp.toPx()
    drawLine(streetColor, Offset(w * 0.18f, 0f), Offset(w * 0.31f, h), strokeWidth = streetWidth)
    drawLine(streetColor, Offset(w * 0.55f, 0f), Offset(w * 0.68f, h), strokeWidth = streetWidth)
    drawLine(streetColor, Offset(0f, h * 0.44f), Offset(w, h * 0.36f), strokeWidth = streetWidth)

    // Dashed lake/river ferry route.
    val ferryPath = Path().apply {
        moveTo(w * 0.04f, h * 0.23f)
        cubicTo(w * 0.24f, h * 0.17f, w * 0.37f, h * 0.58f, w * 0.63f, h * 0.56f)
    }
    drawPath(
        path = ferryPath,
        color = palette.ferry.copy(alpha = alphaScale * (if (softness > 0f) 0.55f else 0.9f)),
        style = Stroke(
            width = 1.6.dp.toPx() + softness * 2.dp.toPx(),
            cap = StrokeCap.Round,
            pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 3.dp.toPx())),
        ),
    )

    // Primary Swiss transit lines crossing behind the capsule sample.
    val railPath = Path().apply {
        moveTo(-w * 0.04f, h * 0.76f)
        lineTo(w * 0.36f, h * 0.76f)
        lineTo(w * 0.62f, h * 0.24f)
        lineTo(w * 1.04f, h * 0.24f)
    }
    val regionalPath = Path().apply {
        moveTo(w * 0.26f, -h * 0.06f)
        lineTo(w * 0.26f, h * 0.36f)
        lineTo(w * 0.54f, h * 0.66f)
        lineTo(w * 0.54f, h * 1.06f)
    }
    val tramPath = Path().apply {
        moveTo(w * 0.08f, h * 1.04f)
        lineTo(w * 0.48f, h * 0.44f)
        lineTo(w * 0.96f, h * 0.54f)
    }

    fun drawTransitLine(path: Path, color: Color, baseDp: Float) {
        val core = baseDp.dp.toPx()
        if (softness > 0f) {
            // Layered translucent strokes evoke diffused glass refraction.
            drawPath(
                path = path,
                color = color.copy(alpha = alphaScale * 0.22f),
                style = Stroke(width = core + softness * 6.5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
            )
            drawPath(
                path = path,
                color = color.copy(alpha = alphaScale * 0.42f),
                style = Stroke(width = core + softness * 3.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
            )
        }
        drawPath(
            path = path,
            color = color.copy(alpha = alphaScale),
            style = Stroke(width = core + softness * 0.8.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
        )
    }

    drawTransitLine(regionalPath, palette.regional, 2.7f)
    drawTransitLine(tramPath, palette.tram, 2.4f)
    drawTransitLine(railPath, palette.rail, 3.0f)

    // Crisp interchange station hubs.
    val hubA = Offset(w * 0.52f, h * 0.44f)
    val hubB = Offset(w * 0.26f, h * 0.36f)
    val hubC = Offset(w * 0.72f, h * 0.24f)
    val rMain = 4.0.dp.toPx() + softness * 1.2.dp.toPx()
    val rSmall = 3.0.dp.toPx() + softness * 0.8.dp.toPx()
    for ((center, radius) in listOf(hubA to rMain, hubB to rSmall, hubC to rSmall)) {
        drawCircle(
            color = palette.stationFill.copy(alpha = alphaScale),
            radius = radius,
            center = center,
        )
        drawCircle(
            color = palette.stationRing.copy(alpha = alphaScale),
            radius = radius,
            center = center,
            style = Stroke(width = 1.6.dp.toPx()),
        )
    }
}

private fun DrawScope.drawPreviewBarChrome(
    capLeft: Float,
    capTop: Float,
    capW: Float,
    capH: Float,
    lightSurface: Boolean,
    glassOn: Boolean,
) {
    val activePillW = capW * 0.32f
    val activePillH = capH * 0.70f
    val activePillTop = capTop + (capH - activePillH) * 0.5f
    val activePillLeft = capLeft + capW - activePillW - (capH - activePillH) * 0.5f
    val activeFill = when {
        glassOn && lightSurface -> Color.White.copy(alpha = 0.58f)
        glassOn -> Color.White.copy(alpha = 0.18f)
        lightSurface -> Color(0x20344D77)
        else -> Color(0xFF3A3D45)
    }
    drawRoundRect(
        color = activeFill,
        topLeft = Offset(activePillLeft, activePillTop),
        size = Size(activePillW, activePillH),
        cornerRadius = CornerRadius(activePillH * 0.5f, activePillH * 0.5f),
    )
    if (glassOn) {
        drawRoundRect(
            color = Color.White.copy(alpha = if (lightSurface) 0.72f else 0.28f),
            topLeft = Offset(activePillLeft, activePillTop),
            size = Size(activePillW, activePillH),
            cornerRadius = CornerRadius(activePillH * 0.5f, activePillH * 0.5f),
            style = Stroke(width = 0.7.dp.toPx()),
        )
    }

    val cy = capTop + capH * 0.5f
    val slotW = capW / 3f
    val mutedInk = when {
        lightSurface && glassOn -> GlassDayColors.InkSecondary
        lightSurface -> Color(0x8C1C1C1E)
        else -> Color(0x99FFFFFF)
    }
    val activeInk = when {
        lightSurface && glassOn -> GlassDayColors.AccentInk
        lightSurface -> Color(0xFF284169)
        else -> Color.White
    }

    // Slot 1: satellite diamond glyph.
    val s1x = capLeft + slotW * 0.5f
    val d = 3.2.dp.toPx()
    val diamond = Path().apply {
        moveTo(s1x, cy - d)
        lineTo(s1x + d, cy)
        lineTo(s1x, cy + d)
        lineTo(s1x - d, cy)
        close()
    }
    drawPath(diamond, color = mutedInk, style = Stroke(width = 1.3.dp.toPx(), join = StrokeJoin.Round))

    // Slot 2: map pin glyph.
    val s2x = capLeft + slotW * 1.5f
    drawCircle(color = mutedInk, radius = 3.1.dp.toPx(), center = Offset(s2x, cy - 0.8.dp.toPx()), style = Stroke(width = 1.3.dp.toPx()))
    drawCircle(color = mutedInk, radius = 1.1.dp.toPx(), center = Offset(s2x, cy - 0.8.dp.toPx()))

    // Slot 3: active settings/appearance lens ring.
    val s3x = activePillLeft + activePillW * 0.5f
    drawCircle(color = activeInk, radius = 3.5.dp.toPx(), center = Offset(s3x, cy), style = Stroke(width = 1.5.dp.toPx()))
    drawCircle(color = activeInk, radius = 1.25.dp.toPx(), center = Offset(s3x, cy))
}
