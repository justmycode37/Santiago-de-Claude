package app.omniroute.santiago.ui.glass

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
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

/** The neck between the bar and the rising Map layers panel. Two pixels are one dp. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GlassNeckTest {
    @get:Rule
    val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val progress = mutableFloatStateOf(0f)
    private var glass by mutableStateOf(true)
    private var light by mutableStateOf(false)
    private var reduced by mutableStateOf(false)
    private var rtl by mutableStateOf(false)
    private var width by mutableStateOf(304.dp)
    private var compositions = 0

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    /** The bar's top edge is the scene's lower edge, 40 dp down. */
    private fun show() {
        host.get().setContent {
            CompositionLocalProvider(
                LocalLiquidGlassEnabled provides glass,
                LocalGlassLight provides light,
                LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
            ) {
                Box(
                    Modifier.size(width, 40.dp).background(ground()).testTag("scene"),
                    contentAlignment = Alignment.BottomCenter,
                ) {
                    SideEffect { compositions++ }
                    LayersPanelNeck(
                        progress = { progress.floatValue },
                        restGap = 10.dp,
                        travel = 24.dp,
                        reducedMotion = reduced,
                        opaqueBackdrop = false,
                    )
                }
            }
        }
        ui.waitForIdle()
    }

    private fun ground() = if (light) Color.White else Color.Black

    private fun at(p: Float): Bitmap {
        ui.runOnUiThread { progress.floatValue = p }
        ui.waitForIdle()
        return ui.onNodeWithTag("scene").captureToImage().asAndroidBitmap()
    }

    /** How far a pixel is from the plain ground. */
    private fun Bitmap.ink(x: Int, y: Int): Int {
        val pixel = getPixel(x, y)
        val luma = (AndroidColor.red(pixel) + AndroidColor.green(pixel) + AndroidColor.blue(pixel)) / 3
        return abs(luma - if (light) 255 else 0)
    }

    private fun Bitmap.inked(y: Int): Int = (0 until width).count { ink(it, y) > 2 }

    private fun Bitmap.bare() = (0 until height).all { inked(it) == 0 }

    private fun gapPx(p: Float) = 2f * (10f - 24f * (1f - p))

    @Test
    fun theOutlineThinsPartsAndIsGoneBeforeThePanelIsOpen() {
        val shape = NeckShape()
        fun update(p: Float) = shape.update(p, rest = 10f, travel = 24f, width = 304f, density = 1f)
        for (p in listOf(0f, 0.3f, 0.58f, NECK_GONE, 1f, Float.NaN)) assertFalse("nothing at $p", update(p))

        var waist = Float.MAX_VALUE
        var foot = 0f
        var tip = 0f
        for (i in 585..979) {
            val p = i / 1000f
            assertTrue("something at $p", update(p))
            assertTrue("only ever thinner at $p", shape.waist <= waist)
            assertTrue("inside the gap at $p", shape.tip * 2f <= shape.gap + 0.001f)
            assertEquals("joined until the pinch: $p", (p < NECK_PINCH), shape.waist > 0f)
            if (i > 585) {
                assertTrue("no step in the waist at $p", waist - shape.waist < 0.5f)
                assertTrue("no step in the foot at $p", abs(foot - shape.foot) < 0.5f)
                assertTrue("no step in the tip at $p", abs(tip - shape.tip) < 0.2f)
            }
            waist = shape.waist
            foot = shape.foot
            tip = shape.tip
        }
        assertTrue("it ends in nothing: $tip", tip < 0.01f)
    }

    @Test
    fun aNarrowBarKeepsTheFeetOffItsRoundEnds() {
        val shape = NeckShape()
        for (width in listOf(100f, 140f, 200f)) for (i in 59..97) {
            shape.update(i / 100f, rest = 10f, travel = 24f, width = width, density = 1f)
            assertTrue(shape.foot <= width / 2f - 30f)
            assertTrue(shape.waist <= shape.foot)
        }
        assertFalse(shape.update(0.7f, rest = 10f, travel = 24f, width = 60f, density = 1f))
    }

    @Test
    fun bothRestingPlacesAreUntouched() {
        show()
        for (day in listOf(false, true)) {
            light = day
            for (p in listOf(0f, 0.4f, 0.58f, NECK_GONE, 1f)) assertTrue("bare at $p, day $day", at(p).bare())
        }
    }

    @Test
    fun midwayItJoinsBothEdgesAndStaysInTheGap() {
        show()
        for (day in listOf(false, true)) {
            light = day
            val p = 0.78f
            val shot = at(p)
            val top = shot.height - gapPx(p)
            for (y in 0 until floor(top).toInt()) assertEquals("nothing over the panel, row $y", 0, shot.inked(y))
            val middle = shot.width / 2
            for (y in ceil(top).toInt() until shot.height) {
                assertTrue("one body from edge to edge, row $y, day $day", shot.ink(middle, y) > 4)
            }
            val waist = shot.inked(((top + shot.height) / 2f).toInt())
            assertTrue("narrower in the middle", waist < shot.inked(shot.height - 1))
            assertTrue("a neck, not a slab: $waist of ${shot.width}", waist in 8..shot.width / 4)
        }
    }

    @Test
    fun afterThePinchTheMiddleIsOpen() {
        show()
        val shot = at(0.94f)
        val middle = shot.width / 2
        val centre = (shot.height - gapPx(0.94f) / 2f).toInt()
        assertEquals(0, shot.inked(centre))
        assertTrue("a point is left on the bar", shot.ink(middle, shot.height - 1) > 4)
    }

    @Test
    fun aFingerThatTurnsBackRetracesItWithoutComposing() {
        show()
        val steps = listOf(0.62f, 0.7f, 0.8f, 0.89f, 0.93f)
        val composed = compositions
        val up = steps.map { at(it) }
        at(1f)
        val down = steps.reversed().map { at(it) }.reversed()
        for (i in steps.indices) assertTrue("the same at ${steps[i]}", up[i].sameAs(down[i]))
        assertEquals("draw phase only", composed, compositions)
    }

    @Test
    fun itStandsInTheMiddleInBothDirectionsAndOnNarrowBars() {
        show()
        for (w in listOf(304.dp, 220.dp)) {
            width = w
            rtl = false
            val ltr = at(0.75f)
            for (x in 0 until ltr.width / 2) {
                val y = ltr.height - 2
                assertEquals("mirrored at $x", ltr.ink(x, y).toFloat(), ltr.ink(ltr.width - 1 - x, y).toFloat(), 3f)
            }
            rtl = true
            assertTrue(at(0.75f).sameAs(ltr))
        }
    }

    @Test
    fun withoutGlassOrWithReducedMotionThereIsNone() {
        show()
        assertFalse(at(0.75f).bare())
        reduced = true
        assertTrue(at(0.75f).bare())
        reduced = false
        glass = false
        assertTrue(at(0.75f).bare())
    }
}
