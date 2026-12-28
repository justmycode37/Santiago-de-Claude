package app.omniroute.santiago.ui.glass

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.absoluteOffset
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassMaterial
import app.omniroute.santiago.rendering.glass.GlassOptics
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalReducedMotion
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The travelling droplet: its inertia, its shape and its presence on dark and on light glass. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GlassSelectionLensTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val x = mutableFloatStateOf(0f)
    private val open = mutableFloatStateOf(1f)
    private var light by mutableStateOf(false)
    private var reduced by mutableStateOf(false)
    private var ground by mutableStateOf(Color.Black)

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    /** An 88 x 46 lens in a 330 x 70 strip, 20 from the left and 12 from the top when [x] is 0. */
    private fun show() {
        host.get().setContent {
            CompositionLocalProvider(LocalGlassLight provides light, LocalReducedMotion provides reduced) {
                Box(Modifier.size(330.dp, 70.dp).background(ground).testTag("strip")) {
                    Box(
                        Modifier.absoluteOffset { IntOffset(20 + x.floatValue.roundToInt(), 12) }
                            .size(88.dp, 46.dp)
                            .liquidSelectionLens(23.dp, { open.floatValue }),
                    )
                }
            }
        }
        ui.waitForIdle()
    }

    /**
     * Moves the lens [by] a frame and lays every frame out, as a display does: only a layout tells it that it moved.
     */
    private fun drag(by: Float, frames: Int): Bitmap {
        repeat(frames) {
            ui.runOnUiThread { x.floatValue += by }
            ui.mainClock.advanceTimeByFrame()
            shot()
        }
        return shot()
    }

    private fun shot(): Bitmap = ui.onNodeWithTag("strip").captureToImage().asAndroidBitmap()

    private fun Bitmap.luma(x: Int, y: Int): Int {
        val p = getPixel(x, y)
        return (AndroidColor.red(p) + AndroidColor.green(p) + AndroidColor.blue(p)) / 3
    }

    /** Where the lens starts and ends on its middle line (x of the first and last pixel that is not [ground]). */
    private fun Bitmap.span(y: Int = 35): IntRange {
        val bare = luma(width - 1, y)
        val lit = (0 until width).filter { luma(it, y) > bare + 10 }
        return lit.first()..lit.last()
    }

    /** Rows of the lens in column [x]. */
    private fun Bitmap.thickness(x: Int): Int = (0 until height).count { luma(x, it) > 10 }

    private fun Bitmap.peakLuma(cx: Int, cy: Int): Int {
        var best = 0
        for (y in (cy - 2).coerceAtLeast(0)..(cy + 2).coerceAtMost(height - 1)) {
            for (x in (cx - 2).coerceAtLeast(0)..(cx + 2).coerceAtMost(width - 1)) {
                best = max(best, luma(x, y))
            }
        }
        return best
    }

    private fun Bitmap.minLuma(cx: Int, cy: Int): Int {
        var best = 255
        for (y in (cy - 2).coerceAtLeast(0)..(cy + 2).coerceAtMost(height - 1)) {
            for (x in (cx - 2).coerceAtLeast(0)..(cx + 2).coerceAtMost(width - 1)) {
                best = min(best, luma(x, y))
            }
        }
        return best
    }

    @Test
    fun theDropletFollowsItsSpeedTurnsWithTheFingerAndWobblesOnceToRest() {
        val flow = DropletFlow()
        val dt = 1f / 60f
        repeat(12) { assertTrue(flow.step(10f, dt)) }
        assertTrue("stretched along: ${flow.value}", flow.value in 0.4f..0.95f)
        repeat(12) { flow.step(-10f, dt) }
        assertTrue("turned over: ${flow.value}", flow.value in -0.95f..-0.4f)

        // Let go: past the round shape at most a little, once, and still within half a second.
        var steps = 0
        var other = 0f
        while (flow.step(0f, dt)) {
            other = max(other, flow.value)
            steps++
            assertTrue("never endless", steps < 45)
        }
        assertTrue("one soft wobble: $other", other in 0.02f..0.2f)
        assertEquals(0f, flow.value, 0f)
        assertFalse("asleep", flow.step(0f, dt))

        // The frame rate changes nothing about the shape a steady speed gives.
        val smooth = DropletFlow().also { f -> repeat(48) { f.step(5f, 1f / 120f) } }
        val coarse = DropletFlow().also { f -> repeat(12) { f.step(20f, 1f / 30f) } }
        assertEquals(smooth.value, coarse.value, 0.02f)
        assertEquals(0f, dropletPull(Float.NaN), 0f)
        assertTrue(dropletPull(50_000f) <= 1f)
    }

    @Test
    fun theOutlineIsThePlainPillAtRestAndASmoothDropAtAnyTaper() {
        val plain = Path().apply { droplet(88f, 46f, 23f, 0f, inset = 0f) }
        assertEquals(88f, plain.getBounds().width, 0.1f)
        assertEquals(46f, plain.getBounds().height, 0.1f)
        val pill = PathMeasure().apply { setPath(plain, false) }.length
        assertEquals(2f * 42f + Math.PI.toFloat() * 46f, pill, 1.5f)

        for (taper in listOf(-0.15f, -0.05f, 0.03f, 0.15f)) for (corner in listOf(23f, 14f)) {
            val drop = Path().apply { droplet(88f, 46f, corner, taper, inset = 0.5f) }
            val measure = PathMeasure().apply { setPath(drop, false) }
            val line = List(600) { measure.getPosition(measure.length * it / 600f) }
            assertEquals("the head keeps the full height", 45f, line.maxOf { it.y } - line.minOf { it.y }, 0.2f)
            assertEquals(87f, line.maxOf { it.x } - line.minOf { it.x }, 0.2f)
            val tail = line.filter { if (taper > 0f) it.x < 8f else it.x > 80f }
            assertTrue("the tail does not", tail.maxOf { it.y } - tail.minOf { it.y } < 45f - 46f * abs(taper))
            // No corner anywhere: the direction turns by small steps all the way round.
            var last = Float.NaN
            var at = 0.25f
            while (at < measure.length - 0.25f) {
                val t = measure.getTangent(at)
                val angle = Math.toDegrees(atan2(t.y, t.x).toDouble()).toFloat()
                if (!last.isNaN()) {
                    val turn = abs((angle - last + 540f) % 360f - 180f)
                    assertTrue("kink of $turn° at $at (taper $taper, corner $corner)", turn < 5f)
                }
                last = angle
                at += 0.5f
            }
        }
    }

    @Test
    fun underTheFingerItTrailsATailThatFlipsWithTheDirectionAndRestsWhenHeldStill() {
        show()
        val still = shot()
        assertEquals("round while held still", 20..107, still.span())
        assertEquals(still.thickness(34).toFloat(), still.thickness(93).toFloat(), 1f)

        ui.mainClock.autoAdvance = false
        val right = drag(12f, 12)
        val head = 20 + x.floatValue.roundToInt()
        assertEquals("the head stays under the finger", head + 87f, right.span().last.toFloat(), 2f)
        assertTrue("the tail trails: ${right.span()} for $head", right.span().first <= head - 5)
        assertTrue(
            "and is narrower than the head",
            right.thickness(right.span().first + 10) + 4 <= right.thickness(right.span().last - 10),
        )

        val left = drag(-12f, 12)
        val back = 20 + x.floatValue.roundToInt()
        assertEquals(back.toFloat(), left.span().first.toFloat(), 2f)
        assertTrue("the tail flipped: ${left.span()} for $back", left.span().last >= back + 87 + 5)

        // Held still again: it settles, and then nothing asks for a frame any more.
        ui.mainClock.autoAdvance = true
        ui.waitForIdle()
        assertEquals(back..back + 87, shot().span())
    }

    @Test
    fun withReducedMotionOrAtRestMovingNeverDeformsIt() {
        for (calm in listOf(true, false)) {
            reduced = calm
            x.floatValue = 0f
            open.floatValue = if (calm) 1f else 0f
            show()
            ui.mainClock.autoAdvance = false
            assertEquals("calm=$calm", 20 + 112..20 + 112 + 87, drag(14f, 8).span())
            ui.mainClock.autoAdvance = true
            ui.waitForIdle()
        }
    }

    @Test
    fun itStandsOutOnLightAndOnDarkGlassAtRestAndLifted() {
        for (day in listOf(true, false)) for (sheet in listOf(true, false)) {
            val spec = LiquidGlassTokens.specFor(GlassKind.BAR, sheet, GlassStyle.adjusted(day))
            val glass = spec.bodyAt(0.5f, 1f).compositeOver(if (day) Color(0xFFD5D8DE) else Color(0xFF1B1E24))
            val rest = selectionRestFill(day).compositeOver(glass)
            val lifted = selectionLiftedFill(day, sheet).compositeOver(glass)
            assertTrue("day=$day sheet=$sheet rest", abs(rest.red - glass.red) > 0.06f)
            assertTrue("by day it shades, at night it lights", (rest.red < glass.red) == day)
            val ink = if (day) Color(0xFF1C1C1E) else Color.White
            for (fill in listOf(rest, lifted)) assertTrue("ink on it", contrast(ink, fill) >= 7.0)
        }

        light = true
        ground = Color(0xFFE8EAED)
        show()
        val day = shot()
        val bare = day.luma(320, 35)
        assertTrue("the droplet is brighter than the light glass", day.luma(64, 35) > bare + 8)
        val edge = (12..30).minOf { day.luma(it, 35) }
        assertTrue("a thin shade draws its edge: $edge vs $bare", edge < bare - 12)
        assertTrue("and a soft shadow lies under it", day.luma(64, 61) < bare - 4)
    }

    @Test
    fun restingPillHasRestrainedDirectionalRimTunedFillAndCleanIdleInDayAndNight() {
        // Live bar glass contrast improves clearly past a smudge while preserving icon contrast.
        val mapTiles = intArrayOf(0x141820, 0x7F7F7F, 0xF2EFE9)
        for (day in listOf(true, false)) {
            val material = GlassMaterial.of(GlassKind.BAR, GlassStyle.adjusted(day))
            val ink = if (day) Color(0xFF1A1D21) else Color.White
            for (tile in mapTiles) {
                val linear =
                    floatArrayOf(
                        GlassOptics.toLinear(((tile shr 16) and 0xFF) / 255f),
                        GlassOptics.toLinear(((tile shr 8) and 0xFF) / 255f),
                        GlassOptics.toLinear((tile and 0xFF) / 255f),
                    )
                val out = FloatArray(3)
                GlassOptics.interiorSrgb(linear, material, out)
                val glass = Color(out[0].coerceIn(0f, 1f), out[1].coerceIn(0f, 1f), out[2].coerceIn(0f, 1f), 1f)
                val rest = selectionRestFill(day).compositeOver(glass)
                val pillContrast = contrast(rest, glass)
                val minPillContrast = if (day) 1.38 else 1.75
                assertTrue(
                    "day=$day tile=#%06X pill contrast=$pillContrast".format(tile),
                    pillContrast >= minPillContrast,
                )
                val inkContrast = contrast(ink, rest)
                val minInkContrast = if (day) 7.5 else 4.5
                assertTrue("day=$day tile=#%06X ink contrast=$inkContrast".format(tile), inkContrast >= minInkContrast)
            }
        }

        // Night resting pill: ~22% white lift + restrained 1dp directional white rim, dimmer than lifted droplet.
        light = false
        x.floatValue = 0f
        open.floatValue = 0f
        ground = Color(0xFF22262E)
        show()
        val nightRest = shot()
        val nightBare = nightRest.luma(320, 35)
        val nightCenter = nightRest.luma(64, 35)
        assertTrue("night rest fill lifts above dark glass: $nightCenter vs $nightBare", nightCenter >= nightBare + 38)
        val nightTop = nightRest.luma(64, 12)
        val nightBot = nightRest.luma(64, 57)
        assertTrue(
            "night resting rim defines top and bottom edges ($nightTop, $nightBot vs $nightCenter)",
            nightTop > nightCenter + 12 && nightBot > nightCenter + 12,
        )
        val nightTl = nightRest.peakLuma(27, 19)
        val nightBl = nightRest.peakLuma(27, 51)
        val nightTr = nightRest.peakLuma(101, 19)
        val nightBr = nightRest.peakLuma(101, 51)
        assertTrue(
            "night resting rim is 135° directional: tl=$nightTl bl=$nightBl tr=$nightTr br=$nightBr",
            nightTl > nightBl + 12 && nightBr > nightTr + 8,
        )

        // Idle stability at rest: advancing frames without movement does not perturb resting pixels.
        ui.mainClock.autoAdvance = false
        repeat(4) { ui.mainClock.advanceTimeByFrame() }
        val nightAfterIdle = shot()
        assertEquals(nightCenter, nightAfterIdle.luma(64, 35))
        assertEquals(nightTop, nightAfterIdle.luma(64, 12))
        ui.mainClock.autoAdvance = true
        ui.waitForIdle()

        // Active lifted droplet keeps clear specular headroom above the restrained resting rim.
        ui.runOnUiThread { open.floatValue = 1f }
        ui.waitForIdle()
        val nightLifted = shot()
        val liftedTl = nightLifted.peakLuma(27, 19)
        assertTrue(
            "active night droplet must lift clearly past resting rim ($liftedTl vs $nightTl)",
            liftedTl > nightTl + 20,
        )

        // Day resting pill: ~18% ink shade + 1dp directional slate rim + subtle top-left inner glint.
        light = true
        x.floatValue = 0f
        open.floatValue = 0f
        ground = Color(0xFFE1E3E8)
        show()
        val dayRest = shot()
        val dayBare = dayRest.luma(320, 35)
        val dayCenter = dayRest.luma(64, 35)
        assertTrue("day rest fill shades below light glass: $dayCenter vs $dayBare", dayBare - dayCenter >= 28)
        val dayTopRim = dayRest.luma(64, 12)
        val dayBotRim = dayRest.luma(64, 57)
        assertTrue(
            "day resting slate rim defines top and bottom edges ($dayTopRim, $dayBotRim vs $dayCenter)",
            dayTopRim < dayCenter - 18 && dayBotRim < dayCenter - 28,
        )
        assertTrue("day slate rim shades stronger on bottom edge ($dayBotRim < $dayTopRim)", dayBotRim < dayTopRim - 6)
        val dayTlRim = dayRest.minLuma(27, 19)
        val dayBrRim = dayRest.minLuma(101, 51)
        assertTrue(
            "day diagonal slate rim deepens toward bottom-right ($dayBrRim < $dayTlRim)",
            dayBrRim < dayTlRim - 8,
        )
        val dayTopGlint = dayRest.luma(64, 13)
        val dayBotInner = dayRest.luma(64, 56)
        assertTrue(
            "day resting pill catches a subtle inner top glint ($dayTopGlint vs center=$dayCenter, bottom=$dayBotInner)",
            dayTopGlint > dayCenter + 8 && dayTopGlint > dayBotInner + 8,
        )

        // Active lifted day droplet still flips bright above the light glass.
        ui.runOnUiThread { open.floatValue = 1f }
        ui.waitForIdle()
        val dayLifted = shot()
        assertTrue("lifted day droplet stays bright above light glass", dayLifted.luma(64, 35) > dayBare + 8)
    }

    private fun contrast(a: Color, b: Color): Double {
        val p = a.luminance() + 0.05
        val q = b.luminance() + 0.05
        return max(p, q) / min(p, q)
    }
}
