package app.omniroute.santiago.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.BorderStroke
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
import androidx.compose.ui.draw.drawWithCache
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
import androidx.compose.ui.graphics.graphicsLayer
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

internal enum class AppearanceStatus {
    Off,
    Paused,
    On,
}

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
    val status =
        when {
            !liquidGlassEnabled -> AppearanceStatus.Off
            highContrastActive -> AppearanceStatus.Paused
            else -> AppearanceStatus.On
        }
    return AppearanceCardState(
        status = status,
        preset = GlassPreset.of(clean),
        spokenKeys =
            when (status) {
                AppearanceStatus.Off -> emptyList()
                AppearanceStatus.Paused -> listOf("Paused by high contrast")
                AppearanceStatus.On ->
                    listOfNotNull(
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
    val look =
        when (status) {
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
 * Prominent top card in Settings previewing Santiago's map chrome appearance with native miniature Swiss transit-map
 * artwork and a single accessible 48dp+ entry action.
 */
@Composable
internal fun SettingsAppearanceCard(
    liquidGlassEnabled: Boolean,
    highContrastActive: Boolean,
    appearance: GlassAppearance,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    availableWidth: Dp = Dp.Unspecified,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val hPad = settingsHorizontalPadding()
    val fontScale = LocalDensity.current.fontScale

    val cleanAppearance = remember(appearance) { appearance.sanitized() }
    val state =
        remember(liquidGlassEnabled, highContrastActive, cleanAppearance) {
            resolveAppearanceCardState(liquidGlassEnabled, highContrastActive, cleanAppearance)
        }
    val effectiveGlass = state.status == AppearanceStatus.On
    val effectiveLightGlass =
        when (cleanAppearance.tone) {
            GlassTone.Auto -> !colors.isDark
            GlassTone.Light -> true
            GlassTone.Dark -> false
        }

    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScaleState =
        animateFloatAsState(
            targetValue = if (pressed && !reduced) 0.985f else 1f,
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "appearanceCardScale",
        )
    val baseCardBg = if (pressed) appearancePressedCard(colors) else colors.settingsCard
    val animatedCardBgState =
        animateColorAsState(
            targetValue = baseCardBg,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "appearanceCardBg",
        )
    val cardBorderColor =
        when {
            effectiveGlass && colors.isDark -> Color.White.copy(alpha = 0.14f)
            effectiveGlass -> colors.navy.copy(alpha = 0.18f)
            colors.isDark -> Color.White.copy(alpha = 0.08f)
            else -> colors.hair
        }
    val washColor = if (effectiveGlass) appearanceCardWash(colors) else Color.Transparent

    val statusLabel = state.statusLabel()
    val translator = currentTranslator()
    val spokenState = state.spokenKeys.joinToString(separator = ", ") { translator(it) }

    val cardShape = RoundedCornerShape(22.dp)
    Surface(
        modifier =
            modifier
                .fillMaxWidth()
                .padding(horizontal = hPad)
                .graphicsLayer {
                    val s = pressScaleState.value
                    scaleX = s
                    scaleY = s
                }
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
        color = Color.Transparent,
        border = BorderStroke(0.75.dp, cardBorderColor),
    ) {
        val innerMod =
            Modifier.fillMaxWidth()
                .drawWithCache {
                    val washBrush =
                        if (effectiveGlass) {
                            Brush.linearGradient(colors = listOf(washColor, Color.Transparent))
                        } else {
                            null
                        }
                    onDrawBehind {
                        drawRect(animatedCardBgState.value)
                        if (washBrush != null) drawRect(washBrush)
                    }
                }
                .padding(14.dp)

        @Composable
        fun CardBody(innerWidth: Dp) {
            val stackedLayout = innerWidth < 288.dp || fontScale >= 1.35f
            val artworkWidth = appearanceArtworkWidth(innerWidth)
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
                        modifier = Modifier.fillMaxWidth().height(ArtworkHeight),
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
                        modifier = Modifier.width(artworkWidth).height(ArtworkHeight),
                    )
                }
            }
        }

        if (availableWidth != Dp.Unspecified) {
            Box(modifier = innerMod) {
                CardBody((availableWidth - hPad * 2 - 28.dp).coerceAtLeast(0.dp))
            }
        } else {
            BoxWithConstraints(modifier = innerMod) {
                CardBody(maxWidth)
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
 * Miniature native Swiss transit-map artwork topped with either a frosted/refracted Liquid Glass capsule sample or a
 * crisp matte bar capsule matching the user's current settings.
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
        modifier = modifier.clip(frameShape).border(0.75.dp, frameBorder, frameShape).clearAndSetSemantics {},
    ) {
        Spacer(
            modifier =
                Modifier.matchParentSize().drawWithCache {
                    val w = size.width
                    val h = size.height
                    if (w <= 1f || h <= 1f) {
                        return@drawWithCache onDrawBehind {}
                    }

                    val palette = if (darkMap) DarkPreviewPalette else LightPreviewPalette
                    val mapGeom = buildMiniTransitMapGeometry(w, h, density)
                    val landBrush =
                        Brush.linearGradient(
                            colors = listOf(palette.landTop, palette.landBottom),
                            start = Offset.Zero,
                            end = Offset(w, h),
                        )
                    val sharpStrokes = buildMiniTransitStrokes(h, density, softness = 0f)

                    val capW = (w * 0.78f).coerceAtMost(148.dp.toPx())
                    val capH = (h * 0.34f).coerceIn(26.dp.toPx().coerceAtMost(h), 34.dp.toPx())
                    val capLeft = (w - capW) * 0.5f
                    val capTop = (h - capH - (h * 0.15f).coerceAtLeast(8.dp.toPx())).coerceAtLeast(0f)
                    val capRadius = capH * 0.5f
                    val capCenter = Offset(capLeft + capW * 0.5f, capTop + capH * 0.5f)
                    val capsulePath =
                        Path().apply {
                            addRoundRect(
                                RoundRect(
                                    rect = Rect(capLeft, capTop, capLeft + capW, capTop + capH),
                                    cornerRadius = CornerRadius(capRadius, capRadius),
                                ),
                            )
                        }
                    val chromeGeom = buildPreviewBarChromeGeometry(capLeft, capTop, capW, capH, density)

                    val blurSpread = 0.45f + frost * 1.45f
                    val softStrokes = if (glassOn) buildMiniTransitStrokes(h, density, softness = blurSpread) else null
                    val softAlphaScale = 0.55f + (1f - frost) * 0.35f

                    val shadowDrop = (1.5f + depth * 4.5f).dp.toPx()
                    val shadowAlphaBase = 0.045f + depth * 0.055f
                    val shadowSpreadUnit = (0.9f + depth * 0.9f).dp.toPx()
                    val lensMag = 1.03f + depth * 0.12f
                    val lensShiftY = -(depth - 0.5f) * 3.5.dp.toPx()

                    val washBrush =
                        if (glassOn) {
                            val washBase = if (lightGlass) GlassDayColors.Surface else Color(0xFF1D222D)
                            val washTopAlpha =
                                when {
                                    lightGlass && darkMap -> 0.74f + frost * 0.10f + tint * 0.06f
                                    lightGlass -> 0.28f + frost * 0.24f + tint * 0.18f
                                    else -> 0.32f + frost * 0.20f + tint * 0.22f
                                }.coerceIn(0.18f, 0.90f)
                            val washBottomAlpha =
                                when {
                                    lightGlass && darkMap -> washTopAlpha - 0.06f
                                    else -> washTopAlpha * 0.68f
                                }.coerceIn(0.12f, 0.84f)
                            Brush.verticalGradient(
                                colors =
                                    listOf(
                                        washBase.copy(alpha = washTopAlpha),
                                        washBase.copy(alpha = washBottomAlpha),
                                    ),
                                startY = capTop,
                                endY = capTop + capH,
                            )
                        } else null

                    val dispBrush =
                        if (glassOn) {
                            val dispAlpha = 0.08f + depth * 0.12f
                            Brush.linearGradient(
                                colors =
                                    listOf(
                                        LiquidGlassTokens.DispersionCool.copy(alpha = dispAlpha),
                                        Color.Transparent,
                                        LiquidGlassTokens.DispersionWarm.copy(alpha = dispAlpha * 0.85f),
                                    ),
                                start = Offset(capLeft, capTop),
                                end = Offset(capLeft + capW, capTop + capH),
                            )
                        } else null

                    val sheenBrush =
                        if (glassOn) {
                            val sheenAlpha = (if (lightGlass) 0.52f else 0.26f) * (0.65f + depth * 0.35f)
                            Brush.verticalGradient(
                                colors =
                                    listOf(
                                        Color.White.copy(alpha = sheenAlpha),
                                        Color.White.copy(alpha = sheenAlpha * 0.22f),
                                        Color.Transparent,
                                    ),
                                startY = capTop,
                                endY = capTop + capH * 0.58f,
                            )
                        } else null

                    val rimBrush =
                        if (glassOn) {
                            val rimScale = if (lightGlass) 0.92f else 0.68f
                            val rimStops =
                                Array(LiquidGlassTokens.RimStops.size) { i ->
                                    val alpha = LiquidGlassTokens.RimAlphas[i]
                                    LiquidGlassTokens.RimStops[i] to
                                        Color.White.copy(
                                            alpha = (alpha * rimScale * (0.75f + depth * 0.25f)).coerceIn(0f, 1f),
                                        )
                                }
                            Brush.linearGradient(
                                colorStops = rimStops,
                                start = Offset(capLeft, capTop),
                                end = Offset(capLeft + capW, capTop + capH),
                            )
                        } else null

                    val glassRimStroke = Stroke(width = 1.15.dp.toPx())
                    val glassHairStroke = Stroke(width = 0.65.dp.toPx())
                    val solidHairStroke = Stroke(width = 0.85.dp.toPx())
                    val hairInset = 0.35.dp.toPx()
                    val solidShadowDrop = 2.dp.toPx()

                    onDrawBehind {
                        drawMiniTransitMap(
                            w = w,
                            h = h,
                            palette = palette,
                            landBrush = landBrush,
                            geom = mapGeom,
                            strokes = sharpStrokes,
                            soft = false,
                            alphaScale = 1f,
                        )

                        if (glassOn) {
                            val shadowSteps = 4
                            for (i in shadowSteps downTo 1) {
                                val spread = i * shadowSpreadUnit
                                val yOffset = shadowDrop * (i / shadowSteps.toFloat())
                                drawRoundRect(
                                    color = Color.Black.copy(alpha = shadowAlphaBase / i),
                                    topLeft = Offset(capLeft - spread * 0.45f, capTop + yOffset),
                                    size = Size(capW + spread * 0.9f, capH + spread * 0.5f),
                                    cornerRadius = CornerRadius(capRadius + spread * 0.4f, capRadius + spread * 0.4f),
                                )
                            }

                            clipPath(capsulePath) {
                                withTransform({
                                    translate(left = 0f, top = lensShiftY)
                                    scale(scaleX = lensMag, scaleY = lensMag, pivot = capCenter)
                                }) {
                                    drawMiniTransitMap(
                                        w = w,
                                        h = h,
                                        palette = palette,
                                        landBrush = landBrush,
                                        geom = mapGeom,
                                        strokes = softStrokes!!,
                                        soft = true,
                                        alphaScale = softAlphaScale,
                                    )
                                }

                                drawRect(
                                    brush = washBrush!!,
                                    topLeft = Offset(capLeft, capTop),
                                    size = Size(capW, capH),
                                )
                                drawRect(
                                    brush = dispBrush!!,
                                    topLeft = Offset(capLeft, capTop),
                                    size = Size(capW, capH),
                                )
                                drawRect(
                                    brush = sheenBrush!!,
                                    topLeft = Offset(capLeft, capTop),
                                    size = Size(capW, capH * 0.58f),
                                )

                                drawPreviewBarChrome(
                                    geom = chromeGeom,
                                    lightSurface = lightGlass,
                                    glassOn = true,
                                )
                            }

                            drawRoundRect(
                                brush = rimBrush!!,
                                topLeft = Offset(capLeft, capTop),
                                size = Size(capW, capH),
                                cornerRadius = CornerRadius(capRadius, capRadius),
                                style = glassRimStroke,
                            )

                            drawRoundRect(
                                color = if (lightGlass) Color(0x281D2B44) else Color(0x3D000000),
                                topLeft = Offset(capLeft - hairInset, capTop - hairInset),
                                size = Size(capW + hairInset * 2f, capH + hairInset * 2f),
                                cornerRadius = CornerRadius(capRadius + hairInset, capRadius + hairInset),
                                style = glassHairStroke,
                            )
                        } else {
                            drawRoundRect(
                                color = Color.Black.copy(alpha = if (darkMap) 0.34f else 0.11f),
                                topLeft = Offset(capLeft, capTop + solidShadowDrop),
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
                                style = solidHairStroke,
                            )
                            drawPreviewBarChrome(
                                geom = chromeGeom,
                                lightSurface = !darkMap,
                                glassOn = false,
                            )
                        }
                    }
                },
        )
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

private val LightPreviewPalette =
    MiniMapPalette(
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

private val DarkPreviewPalette =
    MiniMapPalette(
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

private class MiniTransitMapGeometry(
    val parkLeft: Path,
    val parkRight: Path,
    val riverPath: Path,
    val ferryPath: Path,
    val railPath: Path,
    val regionalPath: Path,
    val tramPath: Path,
    val blockCorner: CornerRadius,
    val hubA: Offset,
    val hubB: Offset,
    val hubC: Offset,
    val hubStroke: Stroke,
)

private class MiniTransitStrokes(
    val riverEdge: Stroke,
    val riverFill: Stroke,
    val streetWidth: Float,
    val ferry: Stroke,
    val regionalOuter: Stroke?,
    val regionalMid: Stroke?,
    val regionalCore: Stroke,
    val tramOuter: Stroke?,
    val tramMid: Stroke?,
    val tramCore: Stroke,
    val railOuter: Stroke?,
    val railMid: Stroke?,
    val railCore: Stroke,
    val rMain: Float,
    val rSmall: Float,
)

private fun buildMiniTransitMapGeometry(w: Float, h: Float, density: Float): MiniTransitMapGeometry {
    val parkLeft =
        Path().apply {
            moveTo(0f, h * 0.56f)
            lineTo(w * 0.27f, h * 0.48f)
            lineTo(w * 0.34f, h * 0.72f)
            lineTo(w * 0.16f, h)
            lineTo(0f, h)
            close()
        }
    val parkRight =
        Path().apply {
            moveTo(w * 0.74f, 0f)
            lineTo(w, 0f)
            lineTo(w, h * 0.34f)
            lineTo(w * 0.80f, h * 0.28f)
            close()
        }
    val riverPath =
        Path().apply {
            moveTo(-w * 0.08f, h * 0.26f)
            cubicTo(w * 0.22f, h * 0.14f, w * 0.34f, h * 0.62f, w * 0.64f, h * 0.56f)
            cubicTo(w * 0.82f, h * 0.52f, w * 0.90f, h * 0.76f, w * 1.08f, h * 0.70f)
        }
    val ferryPath =
        Path().apply {
            moveTo(w * 0.04f, h * 0.23f)
            cubicTo(w * 0.24f, h * 0.17f, w * 0.37f, h * 0.58f, w * 0.63f, h * 0.56f)
        }
    val railPath =
        Path().apply {
            moveTo(-w * 0.04f, h * 0.76f)
            lineTo(w * 0.36f, h * 0.76f)
            lineTo(w * 0.62f, h * 0.24f)
            lineTo(w * 1.04f, h * 0.24f)
        }
    val regionalPath =
        Path().apply {
            moveTo(w * 0.26f, -h * 0.06f)
            lineTo(w * 0.26f, h * 0.36f)
            lineTo(w * 0.54f, h * 0.66f)
            lineTo(w * 0.54f, h * 1.06f)
        }
    val tramPath =
        Path().apply {
            moveTo(w * 0.08f, h * 1.04f)
            lineTo(w * 0.48f, h * 0.44f)
            lineTo(w * 0.96f, h * 0.54f)
        }
    val cornerPx = 2f * density
    return MiniTransitMapGeometry(
        parkLeft = parkLeft,
        parkRight = parkRight,
        riverPath = riverPath,
        ferryPath = ferryPath,
        railPath = railPath,
        regionalPath = regionalPath,
        tramPath = tramPath,
        blockCorner = CornerRadius(cornerPx, cornerPx),
        hubA = Offset(w * 0.52f, h * 0.44f),
        hubB = Offset(w * 0.26f, h * 0.36f),
        hubC = Offset(w * 0.72f, h * 0.24f),
        hubStroke = Stroke(width = 1.6f * density),
    )
}

private fun buildMiniTransitStrokes(h: Float, density: Float, softness: Float): MiniTransitStrokes {
    val riverBaseWidth = (h * 0.21f).coerceAtLeast(14f * density)
    val extraSpread = softness * 6f * density
    val dash = 3f * density
    fun lineCore(baseDp: Float) =
        Stroke(
            width = baseDp * density + softness * 0.8f * density,
            cap = StrokeCap.Round,
            join = StrokeJoin.Round,
        )
    fun lineMid(baseDp: Float) =
        if (softness > 0f) {
            Stroke(width = baseDp * density + softness * 3f * density, cap = StrokeCap.Round, join = StrokeJoin.Round)
        } else null
    fun lineOuter(baseDp: Float) =
        if (softness > 0f) {
            Stroke(width = baseDp * density + softness * 6.5f * density, cap = StrokeCap.Round, join = StrokeJoin.Round)
        } else null
    return MiniTransitStrokes(
        riverEdge = Stroke(width = riverBaseWidth + 2f * density + extraSpread, cap = StrokeCap.Round),
        riverFill = Stroke(width = riverBaseWidth + extraSpread * 0.45f, cap = StrokeCap.Round),
        streetWidth = 1f * density + softness * 1.4f * density,
        ferry =
            Stroke(
                width = 1.6f * density + softness * 2f * density,
                cap = StrokeCap.Round,
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(dash, dash)),
            ),
        regionalOuter = lineOuter(2.7f),
        regionalMid = lineMid(2.7f),
        regionalCore = lineCore(2.7f),
        tramOuter = lineOuter(2.4f),
        tramMid = lineMid(2.4f),
        tramCore = lineCore(2.4f),
        railOuter = lineOuter(3.0f),
        railMid = lineMid(3.0f),
        railCore = lineCore(3.0f),
        rMain = 4.0f * density + softness * 1.2f * density,
        rSmall = 3.0f * density + softness * 0.8f * density,
    )
}

private fun DrawScope.drawMiniTransitMap(
    w: Float,
    h: Float,
    palette: MiniMapPalette,
    landBrush: Brush,
    geom: MiniTransitMapGeometry,
    strokes: MiniTransitStrokes,
    soft: Boolean,
    alphaScale: Float,
) {
    drawRect(brush = landBrush, size = Size(w, h))

    drawPath(geom.parkLeft, color = palette.park.copy(alpha = alphaScale))
    drawPath(geom.parkRight, color = palette.parkAlt.copy(alpha = alphaScale))

    drawPath(
        path = geom.riverPath,
        color = palette.waterEdge.copy(alpha = alphaScale * (if (soft) 0.55f else 0.9f)),
        style = strokes.riverEdge,
    )
    drawPath(
        path = geom.riverPath,
        color = palette.water.copy(alpha = alphaScale),
        style = strokes.riverFill,
    )

    val blockColor = palette.block.copy(alpha = alphaScale * (if (soft) 0.45f else 0.9f))
    drawRoundRect(
        color = blockColor,
        topLeft = Offset(w * 0.39f, h * 0.10f),
        size = Size(w * 0.14f, h * 0.16f),
        cornerRadius = geom.blockCorner,
    )
    drawRoundRect(
        color = blockColor,
        topLeft = Offset(w * 0.56f, h * 0.14f),
        size = Size(w * 0.12f, h * 0.19f),
        cornerRadius = geom.blockCorner,
    )
    drawRoundRect(
        color = blockColor,
        topLeft = Offset(w * 0.40f, h * 0.72f),
        size = Size(w * 0.18f, h * 0.18f),
        cornerRadius = geom.blockCorner,
    )

    val streetColor = palette.street.copy(alpha = palette.street.alpha * alphaScale)
    drawLine(streetColor, Offset(w * 0.18f, 0f), Offset(w * 0.31f, h), strokeWidth = strokes.streetWidth)
    drawLine(streetColor, Offset(w * 0.55f, 0f), Offset(w * 0.68f, h), strokeWidth = strokes.streetWidth)
    drawLine(streetColor, Offset(0f, h * 0.44f), Offset(w, h * 0.36f), strokeWidth = strokes.streetWidth)

    drawPath(
        path = geom.ferryPath,
        color = palette.ferry.copy(alpha = alphaScale * (if (soft) 0.55f else 0.9f)),
        style = strokes.ferry,
    )

    fun drawTransitLine(path: Path, color: Color, outer: Stroke?, mid: Stroke?, core: Stroke) {
        if (outer != null && mid != null) {
            drawPath(path = path, color = color.copy(alpha = alphaScale * 0.22f), style = outer)
            drawPath(path = path, color = color.copy(alpha = alphaScale * 0.42f), style = mid)
        }
        drawPath(path = path, color = color.copy(alpha = alphaScale), style = core)
    }

    drawTransitLine(
        geom.regionalPath,
        palette.regional,
        strokes.regionalOuter,
        strokes.regionalMid,
        strokes.regionalCore,
    )
    drawTransitLine(geom.tramPath, palette.tram, strokes.tramOuter, strokes.tramMid, strokes.tramCore)
    drawTransitLine(geom.railPath, palette.rail, strokes.railOuter, strokes.railMid, strokes.railCore)

    val fill = palette.stationFill.copy(alpha = alphaScale)
    val ring = palette.stationRing.copy(alpha = alphaScale)
    drawCircle(color = fill, radius = strokes.rMain, center = geom.hubA)
    drawCircle(color = ring, radius = strokes.rMain, center = geom.hubA, style = geom.hubStroke)
    drawCircle(color = fill, radius = strokes.rSmall, center = geom.hubB)
    drawCircle(color = ring, radius = strokes.rSmall, center = geom.hubB, style = geom.hubStroke)
    drawCircle(color = fill, radius = strokes.rSmall, center = geom.hubC)
    drawCircle(color = ring, radius = strokes.rSmall, center = geom.hubC, style = geom.hubStroke)
}

private class PreviewBarChromeGeometry(
    val activePillTopLeft: Offset,
    val activePillSize: Size,
    val activePillCorner: CornerRadius,
    val activePillStroke: Stroke,
    val diamond: Path,
    val diamondStroke: Stroke,
    val pinCenter: Offset,
    val pinOuterR: Float,
    val pinInnerR: Float,
    val pinStroke: Stroke,
    val settingsCenter: Offset,
    val settingsOuterR: Float,
    val settingsInnerR: Float,
    val settingsStroke: Stroke,
)

private fun buildPreviewBarChromeGeometry(
    capLeft: Float,
    capTop: Float,
    capW: Float,
    capH: Float,
    density: Float,
): PreviewBarChromeGeometry {
    val activePillW = capW * 0.32f
    val activePillH = capH * 0.70f
    val activePillTop = capTop + (capH - activePillH) * 0.5f
    val activePillLeft = capLeft + capW - activePillW - (capH - activePillH) * 0.5f
    val cy = capTop + capH * 0.5f
    val slotW = capW / 3f
    val s1x = capLeft + slotW * 0.5f
    val d = 3.2f * density
    val diamond =
        Path().apply {
            moveTo(s1x, cy - d)
            lineTo(s1x + d, cy)
            lineTo(s1x, cy + d)
            lineTo(s1x - d, cy)
            close()
        }
    val s2x = capLeft + slotW * 1.5f
    val s3x = activePillLeft + activePillW * 0.5f
    return PreviewBarChromeGeometry(
        activePillTopLeft = Offset(activePillLeft, activePillTop),
        activePillSize = Size(activePillW, activePillH),
        activePillCorner = CornerRadius(activePillH * 0.5f, activePillH * 0.5f),
        activePillStroke = Stroke(width = 0.7f * density),
        diamond = diamond,
        diamondStroke = Stroke(width = 1.3f * density, join = StrokeJoin.Round),
        pinCenter = Offset(s2x, cy - 0.8f * density),
        pinOuterR = 3.1f * density,
        pinInnerR = 1.1f * density,
        pinStroke = Stroke(width = 1.3f * density),
        settingsCenter = Offset(s3x, cy),
        settingsOuterR = 3.5f * density,
        settingsInnerR = 1.25f * density,
        settingsStroke = Stroke(width = 1.5f * density),
    )
}

private fun DrawScope.drawPreviewBarChrome(
    geom: PreviewBarChromeGeometry,
    lightSurface: Boolean,
    glassOn: Boolean,
) {
    val activeFill =
        when {
            glassOn && lightSurface -> Color.White.copy(alpha = 0.58f)
            glassOn -> Color.White.copy(alpha = 0.18f)
            lightSurface -> Color(0x20344D77)
            else -> Color(0xFF3A3D45)
        }
    drawRoundRect(
        color = activeFill,
        topLeft = geom.activePillTopLeft,
        size = geom.activePillSize,
        cornerRadius = geom.activePillCorner,
    )
    if (glassOn) {
        drawRoundRect(
            color = Color.White.copy(alpha = if (lightSurface) 0.72f else 0.28f),
            topLeft = geom.activePillTopLeft,
            size = geom.activePillSize,
            cornerRadius = geom.activePillCorner,
            style = geom.activePillStroke,
        )
    }

    val mutedInk =
        when {
            lightSurface && glassOn -> GlassDayColors.InkSecondary
            lightSurface -> Color(0x8C1C1C1E)
            else -> Color(0x99FFFFFF)
        }
    val activeInk =
        when {
            lightSurface && glassOn -> GlassDayColors.AccentInk
            lightSurface -> Color(0xFF284169)
            else -> Color.White
        }

    drawPath(geom.diamond, color = mutedInk, style = geom.diamondStroke)
    drawCircle(color = mutedInk, radius = geom.pinOuterR, center = geom.pinCenter, style = geom.pinStroke)
    drawCircle(color = mutedInk, radius = geom.pinInnerR, center = geom.pinCenter)
    drawCircle(
        color = activeInk,
        radius = geom.settingsOuterR,
        center = geom.settingsCenter,
        style = geom.settingsStroke,
    )
    drawCircle(color = activeInk, radius = geom.settingsInnerR, center = geom.settingsCenter)
}
