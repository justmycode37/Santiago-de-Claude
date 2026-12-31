package app.omniroute.santiago.intro

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path as GPath
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.Navy
import app.omniroute.santiago.ui.SantiagoColors
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.Sun
import app.omniroute.santiago.ui.Tang
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.rememberSystemReducedMotion
import app.omniroute.santiago.ui.santiagoColors
import app.omniroute.santiago.ui.tr
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.sin

internal val Ink = Color(0xFF14161A)
internal val You = Color(0xFF0A84FF)
internal val ArtRed = Color(0xFFD6001C)
internal val ObRail = Color(0xFF8E8E93)
private val ArtRose = Color(0xFFC55A82)
private val PulseEaseOut = CubicBezierEasing(0f, 0f, 0.58f, 1f)

/** Secondary instructional ink (`--ob-dim` in `onboarding.css`: darker than `--bar-secondary` in light mode). */
internal fun SantiagoColors.obDim(): Color = if (isDark) Color(0xFFAEAEB2) else Color(0xFF636366)

/** Exact SVG path strings from `apps/web/src/onboarding.ts` and `onboarding.css`. */
internal object IntroVectorPaths {
    const val ArtBlock = "M0 0h118l-14 52H0zM150 0h190v38H140zM0 118h62l-20 72H0zM214 142h126v48H200z"
    const val ArtCase = "M62 150C84 112 118 108 150 118s62 4 84-22 26-40 46-48"
    const val ArtWay1 = "M62 150C84 112 118 108 150 118"
    const val ArtWay2 = "M234 96C256 70 260 56 280 48"
    const val ArtTram = "M150 118C182 128 212 122 234 96"
    const val ArtChev = "M100 124l8-5-2 9"
    const val ArtYou = "M62 136l11 26-11-6-11 6z"

    const val Walk =
        "M12.5 8.2l-2.6 5 3.1 2.6.6 5M9.9 13.2l-1.2 3.6-2.4 3M12.5 8.2l3.2 2.6 2.8.6M12.3 8.4l-3.6 1.4-.9 3"
    const val TramDetails = "M5.5 11.5h13M9 20.5l1.5-3M15 20.5l-1.5-3M9 5l3-2.5L15 5"
    const val WaitHand = "M12 7.5V12l3 2"
    const val OffPin = "M12 21s-6.5-5.6-6.5-10.5a6.5 6.5 0 0 1 13 0C18.5 15.4 12 21 12 21z"
    const val Fast = "M4 6.5l7 5.5-7 5.5zM13 6.5l7 5.5-7 5.5z"
    const val SpeedCheck = "M2.5 7.5l3 3 6-7"

    val allPaths: List<String> =
        listOf(
            ArtBlock,
            ArtCase,
            ArtWay1,
            ArtWay2,
            ArtTram,
            ArtChev,
            ArtYou,
            Walk,
            TramDetails,
            WaitHand,
            OffPin,
            Fast,
            SpeedCheck,
        ) + Need.entries.map { it.iconPath }
}

internal enum class DemoGlyphKind {
    Walk,
    Tram,
    Wait,
    Off,
    Fast,
}

private fun path(d: String): GPath = PathParser().parsePathString(d).toPath()

private fun trimmedSegment(source: GPath, fraction: Float, measure: PathMeasure, scratch: GPath): GPath {
    scratch.reset()
    if (fraction <= 0f) return scratch
    if (fraction >= 0.999f) return source
    measure.setPath(source, false)
    measure.getSegment(0f, measure.length * fraction.coerceIn(0f, 1f), scratch, true)
    return scratch
}

private fun popScale(progress: Float, threshold: Float, span: Float = 0.18f): Float {
    if (progress <= threshold) return 0f
    val raw = ((progress - threshold) / span).coerceIn(0f, 1f)
    return SantiagoMotion.BounceEasing.transform(raw).coerceAtLeast(0f)
}

/**
 * The welcome page's drawing (`apps/web/src/onboarding.ts`, ART; `onboarding.css`, `.ob-art`), with smooth spring route
 * draw-in.
 */
@Composable
internal fun WelcomeArt(modifier: Modifier = Modifier) {
    val colors = santiagoColors
    val dark = colors.isDark
    val reduced = isReducedMotion || rememberSystemReducedMotion()
    val inspection = LocalInspectionMode.current
    val ground = if (dark) Color(0xFF1C1C1E) else Color(0xFFE6EAF2)
    val blocks = if (dark) Color(0xFF2C2C2E) else Color(0xFFD5DBE8)
    val text = rememberTextMeasurer()

    val drawProgress = remember { Animatable(if (reduced) 1f else 0f) }
    LaunchedEffect(reduced) {
        if (reduced) {
            drawProgress.snapTo(1f)
        } else if (drawProgress.value < 1f) {
            drawProgress.animateTo(1f, tween(durationMillis = 720, easing = SantiagoMotion.SpringEasing))
        }
    }
    val pulse =
        if (reduced || inspection) 0f
        else
            rememberInfiniteTransition(label = "welcomeYouPulse")
                .animateFloat(
                    initialValue = 0f,
                    targetValue = 1f,
                    animationSpec = infiniteRepeatable(tween(1800, easing = PulseEaseOut), RepeatMode.Restart),
                    label = "welcomePulse",
                )
                .value

    val paths = remember {
        object {
            val block = path(IntroVectorPaths.ArtBlock)
            val case = path(IntroVectorPaths.ArtCase)
            val way1 = path(IntroVectorPaths.ArtWay1)
            val way2 = path(IntroVectorPaths.ArtWay2)
            val tram = path(IntroVectorPaths.ArtTram)
            val chev = path(IntroVectorPaths.ArtChev)
            val you = path(IntroVectorPaths.ArtYou)
            val measure = PathMeasure()
            val scratch = GPath()
        }
    }

    val p = drawProgress.value
    Canvas(modifier.aspectRatio(340f / 190f).clip(RoundedCornerShape(28.dp)).clearAndSetSemantics {}) {
        drawRect(ground)
        val k = size.width / 340f
        val way1Frac = (p / 0.38f).coerceIn(0f, 1f)
        val tramFrac = ((p - 0.34f) / 0.36f).coerceIn(0f, 1f)
        val way2Frac = ((p - 0.68f) / 0.32f).coerceIn(0f, 1f)
        val youScale = if (reduced) 1f else popScale(p, 0.0f, 0.22f)
        val stop1Scale = if (reduced) 1f else popScale(p, 0.30f, 0.20f)
        val badge9Scale = if (reduced) 1f else popScale(p, 0.48f, 0.20f)
        val stop2Scale = if (reduced) 1f else popScale(p, 0.66f, 0.20f)
        val pinScale = if (reduced) 1f else popScale(p, 0.84f, 0.16f)

        scale(k, k, Offset.Zero) {
            drawPath(paths.block, blocks)
            drawRoundRect(Tang, Offset(96f, 76f), Size(18f, 18f), CornerRadius(5f))
            val round = { w: Float -> Stroke(w, cap = StrokeCap.Round, join = StrokeJoin.Round) }

            if (p >= 0.999f) {
                drawPath(paths.case, Ink, style = round(21f))
                drawPath(paths.way1, Sun, style = round(15f))
                drawPath(paths.way2, Sun, style = round(15f))
                drawPath(paths.tram, ArtRed, style = Stroke(15f, join = StrokeJoin.Round))
            } else {
                if (p > 0f) {
                    drawPath(trimmedSegment(paths.case, p, paths.measure, paths.scratch), Ink, style = round(21f))
                }
                if (way1Frac > 0f) {
                    drawPath(
                        trimmedSegment(paths.way1, way1Frac, paths.measure, paths.scratch),
                        Sun,
                        style = round(15f),
                    )
                }
                if (way2Frac > 0f) {
                    drawPath(
                        trimmedSegment(paths.way2, way2Frac, paths.measure, paths.scratch),
                        Sun,
                        style = round(15f),
                    )
                }
                if (tramFrac > 0f) {
                    drawPath(
                        trimmedSegment(paths.tram, tramFrac, paths.measure, paths.scratch),
                        ArtRed,
                        style = Stroke(15f, join = StrokeJoin.Round),
                    )
                }
            }

            if (way1Frac > 0.55f) {
                drawPath(
                    paths.chev,
                    Ink.copy(alpha = 0.55f * ((way1Frac - 0.55f) / 0.45f).coerceIn(0f, 1f)),
                    style = round(3.2f),
                )
            }

            if (stop1Scale > 0f) {
                val c1 = Offset(150f, 118f)
                scale(stop1Scale, stop1Scale, c1) {
                    drawCircle(Color.White, 6.5f, c1)
                    drawCircle(Ink, 6.5f, c1, style = Stroke(3.5f))
                }
            }
            if (stop2Scale > 0f) {
                val c2 = Offset(234f, 96f)
                scale(stop2Scale, stop2Scale, c2) {
                    drawCircle(Color.White, 6.5f, c2)
                    drawCircle(Ink, 6.5f, c2, style = Stroke(3.5f))
                }
            }

            if (youScale > 0f) {
                val youCenter = Offset(62f, 150f)
                if (!reduced && !inspection) {
                    val pulseRadius = 11f + 15f * pulse
                    drawCircle(colors.you.copy(alpha = 0.26f * (1f - pulse)), pulseRadius, youCenter)
                }
                withTransform({
                    scale(youScale, youScale, youCenter)
                    rotate(32f, youCenter)
                }) {
                    drawPath(paths.you, colors.you)
                    drawPath(paths.you, Color.White, style = Stroke(3f, join = StrokeJoin.Round))
                }
            }

            if (pinScale > 0f) {
                val pinCenter = Offset(280f, 48f)
                scale(pinScale, pinScale, pinCenter) {
                    drawCircle(ArtRose, 9f, pinCenter)
                    drawCircle(Color.White, 9f, pinCenter, style = Stroke(3f))
                }
            }
            if (stop1Scale > 0f) {
                scale(stop1Scale, stop1Scale, Offset(149f, 147f)) {
                    drawRoundRect(Navy, Offset(136f, 134f), Size(26f, 26f), CornerRadius(7f))
                }
            }
            if (badge9Scale > 0f) {
                scale(badge9Scale, badge9Scale, Offset(197f, 103f)) {
                    drawRoundRect(ArtRed, Offset(184f, 92f), Size(26f, 22f), CornerRadius(7f))
                    drawRoundRect(
                        Color.White,
                        Offset(184f, 92f),
                        Size(26f, 22f),
                        CornerRadius(7f),
                        style = Stroke(2.5f),
                    )
                }
            }
        }
        // Letters at a fixed size in the drawing, not scaled by the font size setting (they are part of the picture)
        val style =
            TextStyle(color = Color.White, fontWeight = FontWeight.Bold, fontSize = (17f * k / density / fontScale).sp)
        for ((label, cx, cy, badgeScale) in
            listOf(
                BadgeLabel("B", 149f, 147f, stop1Scale),
                BadgeLabel("9", 197f, 103f, badge9Scale),
            )) {
            if (badgeScale > 0.05f) {
                val m = text.measure(label, style)
                scale(badgeScale, badgeScale, Offset(cx * k, cy * k)) {
                    drawText(m, topLeft = Offset(cx * k - m.size.width / 2f, cy * k - m.size.height / 2f))
                }
            }
        }
    }
}

private data class BadgeLabel(val text: String, val cx: Float, val cy: Float, val scale: Float)

/**
 * Web `.ob-pick` (`onboarding.css:104-121`): 26dp circular radio indicator with a 2dp `#8e8e93` ring when unticked,
 * filling with `--user-blue` and drawing a 14×14 white checkmark when ticked.
 */
@Composable
internal fun IntroSpeedCheck(selected: Boolean, reduced: Boolean, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    val fill by
        animateColorAsState(
            targetValue = if (selected) colors.userBlue else Color.Transparent,
            animationSpec = if (reduced) snap() else tween(200, easing = SantiagoMotion.EaseEasing),
            label = "speedPickFill",
        )
    val border by
        animateColorAsState(
            targetValue = if (selected) colors.userBlue else ObRail,
            animationSpec = if (reduced) snap() else tween(200, easing = SantiagoMotion.EaseEasing),
            label = "speedPickBorder",
        )
    val checkProgress by
        animateFloatAsState(
            targetValue = if (selected) 1f else 0f,
            animationSpec = if (reduced) snap() else tween(240, easing = SantiagoMotion.SpringEasing),
            label = "speedPickCheck",
        )
    val pop by
        animateFloatAsState(
            targetValue = if (selected) 1f else 0.9f,
            animationSpec = if (reduced) snap() else tween(260, easing = SantiagoMotion.BounceEasing),
            label = "speedPickPop",
        )
    val checkData = remember {
        object {
            val check = path(IntroVectorPaths.SpeedCheck)
            val measure = PathMeasure()
            val scratch = GPath()
        }
    }
    Canvas(modifier.size(26.dp).clearAndSetSemantics {}) {
        val center = Offset(size.width / 2f, size.height / 2f)
        val radius = size.minDimension / 2f - 1.dp.toPx()
        scale(if (reduced) 1f else pop, if (reduced) 1f else pop, center) {
            if (fill.alpha > 0f) {
                drawCircle(fill, radius = size.minDimension / 2f, center = center)
            }
            drawCircle(border, radius = radius, center = center, style = Stroke(width = 2.dp.toPx()))
            if (checkProgress > 0.01f) {
                val iconPx = 14.dp.toPx()
                val offset = (size.minDimension - iconPx) / 2f
                val k = iconPx / 14f
                withTransform({
                    translate(offset, offset)
                    scale(k, k, Offset.Zero)
                }) {
                    val seg = trimmedSegment(checkData.check, checkProgress, checkData.measure, checkData.scratch)
                    drawPath(
                        path = seg,
                        color = Color.White,
                        style = Stroke(width = 2.4f, cap = StrokeCap.Round, join = StrokeJoin.Round),
                    )
                }
            }
        }
    }
}

/**
 * Web `.set-ic` tile (`32x32dp`, `border-radius: 9px`) rendering the exact 24×24 SVG icon of [Need]
 * (`apps/web/src/onboarding.ts:34-44`).
 */
@Composable
internal fun IntroNeedTile(need: Need, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    val tileColor =
        when (need.colorToken) {
            "sun" -> colors.sun
            "tang" -> colors.tang
            "rose" -> colors.rose
            else -> colors.navy
        }
    val ink = if (need.colorToken == "sun") colors.onSun else Color.White
    val parsed = remember(need.iconPath) { path(need.iconPath) }
    Box(
        modifier = modifier.size(32.dp).background(tileColor, RoundedCornerShape(9.dp)).clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.size(20.dp)) {
            val k = size.minDimension / 24f
            val stroke = Stroke(width = 2.1f, cap = StrokeCap.Round, join = StrokeJoin.Round)
            scale(k, k, Offset.Zero) {
                need.iconCircle?.let { c ->
                    if (c.filled) {
                        drawCircle(ink, radius = c.r, center = Offset(c.cx, c.cy))
                    } else {
                        drawCircle(ink, radius = c.r, center = Offset(c.cx, c.cy), style = stroke)
                    }
                }
                drawPath(parsed, ink, style = stroke)
            }
        }
    }
}

/**
 * Exact 24×24 SVG glyphs of the demo (`ICON_WALK`, `ICON_TRAM`, `ICON_WAIT`, `ICON_OFF`, `ICON_FAST` in
 * `apps/web/src/onboarding.ts`).
 */
@Composable
internal fun DemoGlyph(kind: DemoGlyphKind, tint: Color, modifier: Modifier = Modifier) {
    val parsed =
        remember(kind) {
            when (kind) {
                DemoGlyphKind.Walk -> path(IntroVectorPaths.Walk)
                DemoGlyphKind.Tram -> path(IntroVectorPaths.TramDetails)
                DemoGlyphKind.Wait -> path(IntroVectorPaths.WaitHand)
                DemoGlyphKind.Off -> path(IntroVectorPaths.OffPin)
                DemoGlyphKind.Fast -> path(IntroVectorPaths.Fast)
            }
        }
    Canvas(modifier.clearAndSetSemantics {}) {
        val k = size.minDimension / 24f
        val stroke = Stroke(width = 2f, cap = StrokeCap.Round, join = StrokeJoin.Round)
        scale(k, k, Offset.Zero) {
            when (kind) {
                DemoGlyphKind.Walk -> {
                    drawCircle(tint, radius = 1.8f, center = Offset(12.5f, 4.6f))
                    drawPath(parsed, tint, style = stroke)
                }
                DemoGlyphKind.Tram -> {
                    drawRoundRect(tint, Offset(5.5f, 5f), Size(13f, 12.5f), CornerRadius(3f), style = stroke)
                    drawPath(parsed, tint, style = stroke)
                    drawCircle(tint, radius = 0.9f, center = Offset(9f, 14.5f))
                    drawCircle(tint, radius = 0.9f, center = Offset(15f, 14.5f))
                }
                DemoGlyphKind.Wait -> {
                    drawCircle(tint, radius = 8.5f, center = Offset(12f, 12f), style = stroke)
                    drawPath(parsed, tint, style = stroke)
                }
                DemoGlyphKind.Off -> {
                    drawPath(parsed, tint, style = stroke)
                    drawCircle(tint, radius = 2.4f, center = Offset(12f, 10.5f), style = stroke)
                }
                DemoGlyphKind.Fast -> {
                    drawPath(parsed, tint)
                }
            }
        }
    }
}

/**
 * The demo without a map: where the engine cannot draw (previews, tests) or the map could not be loaded. The same journey,
 * drawn from the same metres and seen the same way (tilted, with extruded house blocks, turning with you), so it still
 * reads as the trip. [youAt] is the point of the picture where you are, as on the map.
 */
@Composable
internal fun DemoSketch(frame: DemoFrame, rideColor: Color, youAt: (Size) -> Offset, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    val dark = colors.isDark
    val ground = if (dark) Color(0xFF14161B) else Color(0xFFECEEF3)
    val street = if (dark) Color(0xFF282C34) else Color(0xFFFFFFFF)
    val houseWall = if (dark) Color(0xFF2E313A) else Color(0xFFDADEE6)
    val houseRoof = if (dark) Color(0xFF3A3D47) else Color(0xFFE9E6E0)
    val text = rememberTextMeasurer()
    val names = listOf(tr("Hirschengraben"), tr("Bern, Bahnhof"), tr("Main entrance"))
    Canvas(modifier.fillMaxSize().clearAndSetSemantics {}) {
        drawRect(ground)
        val at = youAt(size)
        val lat = DemoRoute.lat(frame.you)
        // the map's scale: 512 px tiles at zoom 0, in dp
        val perMetre = (512.0 * 2.0.pow(frame.zoom) / (40_075_016.686 * cos(lat * PI / 180))).toFloat() * density
        val b = frame.bearing * PI / 180
        val fx = sin(b).toFloat()
        val fy = cos(b).toFloat()
        fun project(p: P): Offset {
            val dx = (p.x - frame.you.x).toFloat()
            val dy = (p.y - frame.you.y).toFloat()
            val right = dx * fy - dy * fx
            val ahead = dx * fx + dy * fy
            val depth = ahead * perMetre
            val k = (1f / (1f + depth / (size.height * 1.6f))).coerceIn(.35f, 2.2f)
            return Offset(at.x + right * perMetre * k, at.y - depth * .62f * k)
        }
        fun line(pts: List<P>, color: Color, width: Dp, alpha: Float = 1f) {
            if (pts.size < 2) return
            val gp = GPath()
            pts.forEachIndexed { i, p ->
                val o = project(p)
                if (i == 0) gp.moveTo(o.x, o.y) else gp.lineTo(o.x, o.y)
            }
            drawPath(gp, color, alpha, Stroke(width.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
        // Tilted street blocks and extruded houses around the way, so the scene reads as a 3D place
        val grid = 24.0
        val cx = (frame.you.x / grid).toInt()
        val cy = (frame.you.y / grid).toInt()
        val lift = 6.dp.toPx()
        for (i in -9..9) for (j in -9..9) {
            val x0 = (cx + i) * grid
            val y0 = (cy + j) * grid
            if ((cx + i + 3 * (cy + j)) % 4 == 0) continue
            val corners =
                listOf(
                    project(P(x0 + 4, y0 + 4)),
                    project(P(x0 + grid - 4, y0 + 4)),
                    project(P(x0 + grid - 4, y0 + grid - 4)),
                    project(P(x0 + 4, y0 + grid - 4)),
                )
            val base =
                GPath().apply {
                    corners.forEachIndexed { n, o -> if (n == 0) moveTo(o.x, o.y) else lineTo(o.x, o.y) }
                    close()
                }
            drawPath(base, houseWall)
            val roof =
                GPath().apply {
                    corners.forEachIndexed { n, o -> if (n == 0) moveTo(o.x, o.y - lift) else lineTo(o.x, o.y - lift) }
                    close()
                }
            drawPath(roof, houseRoof)
        }
        val ride = DemoRoute.ridePoints()
        line(DemoRoute.TRACK.points, street, 22.dp)
        val legAlpha = { leg: Int -> if (leg == frame.act) 1f else .45f }
        line(ride, if (dark) Color(0xFF1C1C1E) else Color.White, 11.dp, legAlpha(2))
        line(ride, rideColor, 6.5.dp, legAlpha(2))
        for ((leg, walk) in listOf(1 to DemoRoute.WALK_1, 3 to DemoRoute.WALK_3)) {
            line(walk.points, Ink, 10.dp, legAlpha(leg))
            line(walk.points, Sun, 7.dp, legAlpha(leg))
        }
        val stops =
            listOf(
                DemoRoute.TRACK.at(DemoRoute.S0),
                DemoRoute.TRACK.at(DemoRoute.S1),
                DemoRoute.WALK_3.at(DemoRoute.WALK_3.total),
            )
        val pillFontSp = (13f / fontScale.coerceAtLeast(1f) * fontScale.coerceAtMost(1.25f)).sp
        val label = TextStyle(color = Color.White, fontSize = pillFontSp, fontWeight = FontWeight.SemiBold)
        stops.forEachIndexed { i, p ->
            val o = project(p)
            if (o.y < -40 || o.y > size.height + 40) return@forEachIndexed
            drawCircle(Color.White, 7.dp.toPx(), o)
            drawCircle(Ink, 7.dp.toPx(), o, style = Stroke(3.dp.toPx()))
            val m = text.measure(names[i], label)
            val padX = 9.dp.toPx()
            val padY = 4.dp.toPx()
            val boxW = m.size.width + 2 * padX
            val boxH = m.size.height + 2 * padY
            val rawLeft = if (i == 0) o.x - 13.dp.toPx() - boxW else o.x + 13.dp.toPx()
            val clampedLeft =
                rawLeft.coerceIn(6.dp.toPx(), (size.width - boxW - 6.dp.toPx()).coerceAtLeast(6.dp.toPx()))
            translate(clampedLeft, o.y - boxH / 2f) {
                drawRoundRect(Ink, Offset.Zero, Size(boxW, boxH), CornerRadius(9.dp.toPx()))
                drawText(m, topLeft = Offset(padX, padY))
            }
        }
    }
}

/** Where you are in the picture: the centre of the map's padded window (map/MapCamera.kt, cameraInsets). */
internal fun puckPoint(size: Size, density: Float, topInsetDp: Float): Offset {
    val insets =
        app.omniroute.santiago.map.cameraInsets(size.width.toInt(), size.height.toInt(), density, topInsetDp, 0f)
    val head = insets[1].toFloat()
    val foot = insets[3].toFloat()
    return Offset(size.width / 2f, head + (size.height - head - foot) / 2f)
}

/** The map's top inset that puts you about 62 % of the way down, so the tilted map shows more of the way ahead. */
internal fun demoTopInset(heightDp: Float): Float = (heightDp * .24f - 8f).coerceAtLeast(0f)
