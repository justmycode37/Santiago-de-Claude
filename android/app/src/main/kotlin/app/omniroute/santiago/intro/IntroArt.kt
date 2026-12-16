package app.omniroute.santiago.intro

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path as GPath
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.shape.RoundedCornerShape
import app.omniroute.santiago.ui.Navy
import app.omniroute.santiago.ui.Sun
import app.omniroute.santiago.ui.Tang
import app.omniroute.santiago.ui.tr
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.sin

internal val Ink = Color(0xFF14161A)
internal val You = Color(0xFF0A84FF)
internal val ArtRed = Color(0xFFD6001C)
private val ArtRose = Color(0xFFC55A82)

private fun path(d: String): GPath = PathParser().parsePathString(d).toPath()

/** The welcome page's drawing (src/onboarding.ts, ART): a walk to a tram stop, a ride, a walk to a pin. */
@Composable
internal fun WelcomeArt(modifier: Modifier = Modifier) {
    val dark = MaterialTheme.colorScheme.background.luminance() < .4f
    val ground = if (dark) Color(0xFF1C1C1E) else Color(0xFFE6EAF2)
    val blocks = if (dark) Color(0xFF2C2C2E) else Color(0xFFD5DBE8)
    val text = rememberTextMeasurer()
    val paths = remember {
        object {
            val block = path("M0 0h118l-14 52H0zM150 0h190v38H140zM0 118h62l-20 72H0zM214 142h126v48H200z")
            val case = path("M62 150C84 112 118 108 150 118s62 4 84-22 26-40 46-48")
            val way = path("M62 150C84 112 118 108 150 118M234 96C256 70 260 56 280 48")
            val tram = path("M150 118C182 128 212 122 234 96")
            val chev = path("M100 124l8-5-2 9")
            val you = path("M62 136l11 26-11-6-11 6z")
        }
    }
    Canvas(modifier.aspectRatio(340f / 190f).clip(RoundedCornerShape(28.dp)).clearAndSetSemantics { }) {
        drawRect(ground)
        val k = size.width / 340f
        scale(k, k, Offset.Zero) {
            drawPath(paths.block, blocks)
            drawRoundRect(Tang, Offset(96f, 76f), Size(18f, 18f), CornerRadius(5f))
            val round = { w: Float -> Stroke(w, cap = StrokeCap.Round, join = StrokeJoin.Round) }
            drawPath(paths.case, Ink, style = round(21f))
            drawPath(paths.way, Sun, style = round(15f))
            drawPath(paths.tram, ArtRed, style = Stroke(15f, join = StrokeJoin.Round))
            drawPath(paths.chev, Ink.copy(alpha = .55f), style = round(3.2f))
            for (c in listOf(Offset(150f, 118f), Offset(234f, 96f))) {
                drawCircle(Color.White, 6.5f, c)
                drawCircle(Ink, 6.5f, c, style = Stroke(3.5f))
            }
            rotate(32f, Offset(62f, 150f)) {
                drawPath(paths.you, You)
                drawPath(paths.you, Color.White, style = Stroke(3f, join = StrokeJoin.Round))
            }
            drawCircle(ArtRose, 9f, Offset(280f, 48f))
            drawCircle(Color.White, 9f, Offset(280f, 48f), style = Stroke(3f))
            drawRoundRect(Navy, Offset(136f, 134f), Size(26f, 26f), CornerRadius(7f))
            drawRoundRect(ArtRed, Offset(184f, 92f), Size(26f, 22f), CornerRadius(7f))
            drawRoundRect(Color.White, Offset(184f, 92f), Size(26f, 22f), CornerRadius(7f), style = Stroke(2.5f))
        }
        // letters at a fixed size in the drawing, not scaled by the font size setting (they are part of the picture)
        val style = TextStyle(color = Color.White, fontWeight = FontWeight.Bold, fontSize = (17f * k / density / fontScale).sp)
        for ((label, cx, cy) in listOf(Triple("B", 149f, 147f), Triple("9", 197f, 103f))) {
            val m = text.measure(label, style)
            drawText(m, topLeft = Offset(cx * k - m.size.width / 2f, cy * k - m.size.height / 2f))
        }
    }
}

/**
 * The demo without a map: where there is no OpenGL (previews, tests) or the map could not be loaded. The same journey,
 * drawn from the same metres and seen the same way (tilted, turning with you), so it still reads as the trip.
 * [youAt] is the point of the picture where you are, as on the map.
 */
@Composable
internal fun DemoSketch(frame: DemoFrame, rideColor: Color, youAt: (Size) -> Offset, modifier: Modifier = Modifier) {
    val dark = MaterialTheme.colorScheme.background.luminance() < .4f
    val ground = if (dark) Color(0xFF17191D) else Color(0xFFEEF0F4)
    val street = if (dark) Color(0xFF2A2E35) else Color(0xFFFFFFFF)
    val houses = if (dark) Color(0xFF30343B) else Color(0xFFDDE1E8)
    val text = rememberTextMeasurer()
    val names = listOf(tr("Hirschengraben"), tr("Bern, Bahnhof"), tr("Main entrance"))
    Canvas(modifier.fillMaxSize().clearAndSetSemantics { }) {
        drawRect(ground)
        val at = youAt(size)
        val lat = DemoRoute.lat(frame.you)
        // MapLibre's scale: 512 px tiles at zoom 0, in dp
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
            pts.forEachIndexed { i, p -> val o = project(p); if (i == 0) gp.moveTo(o.x, o.y) else gp.lineTo(o.x, o.y) }
            drawPath(gp, color, alpha, Stroke(width.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
        // a few streets and blocks of houses around the way, so that the picture moves as you do
        val grid = 24.0
        val cx = (frame.you.x / grid).toInt()
        val cy = (frame.you.y / grid).toInt()
        for (i in -9..9) for (j in -9..9) {
            val x0 = (cx + i) * grid
            val y0 = (cy + j) * grid
            if ((cx + i + 3 * (cy + j)) % 4 == 0) continue
            val block = GPath()
            listOf(P(x0 + 4, y0 + 4), P(x0 + grid - 4, y0 + 4), P(x0 + grid - 4, y0 + grid - 4), P(x0 + 4, y0 + grid - 4))
                .forEachIndexed { n, p -> val o = project(p); if (n == 0) block.moveTo(o.x, o.y) else block.lineTo(o.x, o.y) }
            block.close()
            drawPath(block, houses)
        }
        val ride = DemoRoute.ridePoints()
        line(DemoRoute.TRACK.points, street, 22.dp)
        val legAlpha = { leg: Int -> if (leg == frame.act) 1f else .45f }
        line(ride, if (dark) Ink else Color.White, 11.dp, legAlpha(2))
        line(ride, rideColor, 6.5.dp, legAlpha(2))
        for ((leg, walk) in listOf(1 to DemoRoute.WALK_1, 3 to DemoRoute.WALK_3)) {
            line(walk.points, Ink, 10.dp, legAlpha(leg))
            line(walk.points, Sun, 7.dp, legAlpha(leg))
        }
        val stops = listOf(DemoRoute.TRACK.at(DemoRoute.S0), DemoRoute.TRACK.at(DemoRoute.S1),
            DemoRoute.WALK_3.at(DemoRoute.WALK_3.total))
        val label = TextStyle(color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        stops.forEachIndexed { i, p ->
            val o = project(p)
            if (o.y < -40 || o.y > size.height + 40) return@forEachIndexed
            drawCircle(Color.White, 7.dp.toPx(), o)
            drawCircle(Ink, 7.dp.toPx(), o, style = Stroke(3.dp.toPx()))
            val m = text.measure(names[i], label)
            val pad = 8.dp.toPx()
            val left = if (i == 0) o.x - 13.dp.toPx() - m.size.width - 2 * pad else o.x + 13.dp.toPx()
            translate(left, o.y - m.size.height / 2f - 4.dp.toPx()) {
                drawRoundRect(Ink, Offset.Zero, Size(m.size.width + 2 * pad, m.size.height + 8.dp.toPx()), CornerRadius(9.dp.toPx()))
                drawText(m, topLeft = Offset(pad, 4.dp.toPx()))
            }
        }
    }
}

/** Where you are in the picture: the centre of the map's padded window (map/MapCamera.kt, cameraInsets). */
internal fun puckPoint(size: Size, density: Float, topInsetDp: Float): Offset {
    val insets = app.omniroute.santiago.map.cameraInsets(size.width.toInt(), size.height.toInt(), density, topInsetDp, 0f)
    val head = insets[1].toFloat()
    val foot = insets[3].toFloat()
    return Offset(size.width / 2f, head + (size.height - head - foot) / 2f)
}

/** The map's top inset that puts you about 62 % of the way down, so the tilted map shows more of the way ahead. */
internal fun demoTopInset(heightDp: Float): Float = (heightDp * .24f - 8f).coerceAtLeast(0f)
