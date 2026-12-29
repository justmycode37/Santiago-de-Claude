package app.omniroute.santiago.ui.glass

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.absoluteOffset
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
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
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.ui.LocalGlassAppearance
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.liquidGlassChromePalette
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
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

/** The matched veil between a surface's frosted look and the map's live glass. One pixel is one dp. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GlassVeilTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private lateinit var glass: GlassRegistry
    private var compositions = 0
    private var backdrop by mutableStateOf(Color.White)
    private var light by mutableStateOf(false)
    private var reduced by mutableStateOf(false)
    private var appearance by mutableStateOf(GlassAppearance())
    private var kind by mutableStateOf(GlassKind.BAR)
    private var active by mutableStateOf(true)
    private var opaque by mutableStateOf(false)
    private var minBody by mutableStateOf(0f)
    private var bodyState by mutableStateOf<(() -> Float)?>(null)
    private var press by mutableStateOf(0f)
    private var cover by mutableStateOf<(() -> Rect?)?>(null)
    private val shift = mutableFloatStateOf(0f)

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    /** A 300 x 60 surface at (40, 40) in the root, over a plain [backdrop]. */
    private fun show() {
        host.get().setContent {
            CompositionLocalProvider(
                LocalLiquidGlassEnabled provides true,
                LocalGlassLight provides light,
                LocalReducedMotion provides reduced,
                LocalGlassAppearance provides appearance,
            ) {
                GlassHost {
                    val registry = LocalGlassRegistry.current!!
                    SideEffect { glass = registry }
                    Box(Modifier.size(380.dp, 160.dp).background(backdrop).testTag("scene")) {
                        Surface()
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    @androidx.compose.runtime.Composable
    private fun Surface() {
        SideEffect { compositions++ }
        Box(
            Modifier.padding(start = 40.dp, top = 40.dp)
                .size(300.dp, 60.dp)
                .absoluteOffset { IntOffset(shift.floatValue.roundToInt(), 0) }
                .liquidGlassSurface(
                    kind = kind,
                    radius = 30.dp,
                    liveBackdrop = active,
                    press = press,
                    opaqueBackdrop = opaque,
                    cover = cover,
                    minBody = minBody,
                    body = bodyState,
                ),
        )
    }

    private fun shot(): Bitmap = ui.onNodeWithTag("scene").captureToImage().asAndroidBitmap()

    private fun Bitmap.luma(x: Int, y: Int): Int {
        val p = getPixel(x, y)
        return (AndroidColor.red(p) + AndroidColor.green(p) + AndroidColor.blue(p)) / 3
    }

    private fun body() = shot().luma(190, 80)

    private fun goLive(veiled: Boolean = false) = ui.runOnUiThread {
        glass.showLive(glass.registered.map { it.id }.toSet(), veiled)
    }

    private fun loseGlass() = ui.runOnUiThread { glass.showLive(emptySet()) }

    /** Body luma in each of the next [frames] frames, 16 ms apart. */
    private fun film(frames: Int): List<Int> =
        List(frames) {
            ui.mainClock.advanceTimeByFrame()
            body()
        }

    @Test
    fun theVeilClearsSmoothlyOverNewGlassAndIsGoneWithinTheHandoff() {
        show()
        val frosted = body()
        assertTrue("dark veil over white: $frosted", frosted < 90)
        ui.mainClock.autoAdvance = false
        goLive()
        val film = film(16)
        assertTrue("the first frame keeps the veil: $film", film.first() <= frosted + 6)
        for (i in 1 until film.size) {
            assertTrue("only ever clearer: $film", film[i] >= film[i - 1])
            assertTrue("no visible cut: $film", film[i] - film[i - 1] <= 40)
        }
        assertEquals("the glass is bare in the end: $film", 255, film.last())
        assertTrue("and not before 100 ms: $film", film[5] < 250)
    }

    @Test
    fun aPacedHandoffRisesFromWhereItIsAndTheGlassLeavesWithoutAStep() {
        show()
        val frosted = body()
        ui.mainClock.autoAdvance = false
        goLive()
        val clearing = film(6).last()
        assertTrue("caught mid-way: $clearing", clearing in frosted + 20..235)

        // The map wants its glass back while the veil still clears: it turns around on the spot.
        goLive(veiled = true)
        val rising = film(8)
        assertTrue("no jump at the turn: $clearing -> $rising", abs(rising.first() - clearing) <= 45)
        for (i in 1 until rising.size) assertTrue("only ever denser: $rising", rising[i] <= rising[i - 1] + 1)
        assertEquals("whole again in time: $rising", frosted, rising.last())

        // GL takes the glass away under a whole veil: the picture stays the same.
        loseGlass()
        assertEquals(frosted.toFloat(), film(1).last().toFloat(), 1f)

        // And a camera that rests first only lifts the veil.
        goLive()
        assertEquals(255, film(16).last())
        goLive(veiled = true)
        assertEquals(frosted.toFloat(), film(8).last().toFloat(), 1f)
        goLive()
        assertEquals(255, film(16).last())
    }

    @Test
    fun glassLostWithoutNoticeIsCoveredInTheVeryNextFrame() {
        show()
        val frosted = body()
        goLive()
        ui.waitForIdle()
        assertEquals(255, body())
        ui.mainClock.autoAdvance = false
        loseGlass()
        assertEquals("readable at once", frosted, film(1).last())

        // The same when the surface itself gives its glass up (a sheet, a panel).
        goLive()
        assertEquals(255, film(16).last())
        active = false
        film(2).last().let { assertEquals("readable at once", frosted, it) }
        assertTrue(glass.registered.isEmpty())
    }

    @Test
    fun aSurfaceThatChangesKindUnderItsGlassIsVeiledInTheFrameThatShowsIt() {
        show()
        ui.runOnUiThread {
            glass.attach(
                object : GlassRegistry.Listener {
                    override fun glassChanged(urgent: Boolean) = Unit // the map takes it up after that frame

                    override fun serves(entry: GlassEntry): Boolean = entry.kind == GlassKind.BAR
                },
            )
        }
        goLive()
        ui.waitForIdle()
        assertEquals(255, body())
        ui.mainClock.autoAdvance = false
        kind = GlassKind.CARD
        val shown = ArrayList<Int>()
        repeat(4) {
            ui.mainClock.advanceTimeByFrame()
            val drawn = body()
            if (glass.registered.single().kind == GlassKind.CARD) shown += drawn
        }
        assertTrue("the new kind is on screen", shown.isNotEmpty())
        val frosted = shown.last()
        assertTrue("the card's own veil: $frosted", frosted < 200)
        for (drawn in shown) assertEquals("no hole in any frame: $shown", frosted.toFloat(), drawn.toFloat(), 1f)
    }

    @Test
    fun withReducedMotionNothingFades() {
        reduced = true
        show()
        val frosted = body()
        ui.mainClock.autoAdvance = false
        goLive()
        assertEquals("bare at once", 255, film(2).last())
        goLive(veiled = true)
        assertEquals("whole at once", frosted, film(2).last())
        goLive()
        assertEquals(255, film(2).last())
    }

    @Test
    fun goingLiveAndBackRecomposesNothingAndARestingSurfaceAsksForNoFrame() {
        show()
        val composed = compositions
        goLive()
        ui.waitForIdle()
        goLive(veiled = true)
        ui.waitForIdle()
        loseGlass()
        ui.waitForIdle()
        goLive()
        // Idle means no one waits for a frame: an endless veil would never get here.
        ui.waitForIdle()
        assertEquals("draw phase only", composed, compositions)

        // A cover follows its state without composing, too.
        val edge = mutableFloatStateOf(-1f)
        cover = { if (edge.floatValue < 0f) null else Rect(edge.floatValue, 0f, 400f, 800f) }
        ui.waitForIdle()
        val covered = compositions
        for (x in listOf(300f, 200f, 100f, 200f, -1f)) {
            ui.runOnUiThread { edge.floatValue = x }
            ui.waitForIdle()
        }
        assertEquals(covered, compositions)
    }

    @Test
    fun theSurfacesOwnShadowStandsOnlyWhereTheMapDrawsNone() {
        show()
        val below = shot().luma(190, 106)
        assertTrue("the frosted surface has a shadow: $below", below < 240)
        ui.mainClock.autoAdvance = false
        goLive()
        // The map's glass brings the shadow in the same frame: two would darken the edge while the veil clears.
        ui.mainClock.advanceTimeByFrame()
        assertEquals(255, shot().luma(190, 106))
        goLive(veiled = true)
        film(8)
        assertEquals(255, shot().luma(190, 106))
        loseGlass()
        film(1)
        assertEquals(below, shot().luma(190, 106))
    }

    @Test
    fun aCoverVeilsItsPartOnlyAndTurnsBackWithTheFinger() {
        light = true
        backdrop = Color(0xFF406080)
        val map = 0x40 / 3 + 0x60 / 3 + 0x80 / 3
        val edge = mutableFloatStateOf(1000f)
        cover = { Rect(edge.floatValue, 0f, Float.POSITIVE_INFINITY, Float.POSITIVE_INFINITY) }
        show()
        goLive()
        ui.waitForIdle()
        assertEquals("no cover yet", map.toFloat(), body().toFloat(), 2f)

        fun at(x: Float): Bitmap {
            ui.runOnUiThread { edge.floatValue = x }
            ui.waitForIdle()
            return shot()
        }
        val half = at(190f)
        assertEquals("the map's side stays bare glass", map.toFloat(), half.luma(186, 80).toFloat(), 2f)
        assertTrue("the covered side is light and dense: ${half.luma(194, 80)}", half.luma(194, 80) > 215)
        assertEquals("the glass has the map side's shadow", map.toFloat(), half.luma(150, 106).toFloat(), 2f)
        assertTrue("the covered side needs its own", half.luma(230, 106) < map - 4)
        // The veil follows the round end of the surface, not its box.
        assertTrue(half.luma(336, 80) > 200)
        assertTrue("outside the corner there is only shadow", half.luma(338, 42) <= map)

        val further = at(120f)
        assertTrue(further.luma(150, 80) > 215)
        val back = at(260f)
        assertEquals("the finger turned: bare again", map.toFloat(), back.luma(194, 80).toFloat(), 2f)
        assertTrue(back.luma(270, 80) > 215)

        // All covered is exactly the look over opaque UI, so the owner can switch over without a step.
        val whole = at(-50f)
        opaque = true
        ui.waitForIdle()
        val switched = shot()
        for (x in 45..335 step 10) for (y in listOf(44, 60, 80, 98, 106)) {
            assertEquals("($x, $y)", whole.luma(x, y).toFloat(), switched.luma(x, y).toFloat(), 1f)
        }
        assertTrue(glass.registered.isEmpty())
    }

    @Test
    fun aCoverStaysWhereItIsWhenTheSurfaceMovesUnderIt() {
        cover = { Rect(200f, 0f, 1000f, 1000f) }
        show()
        goLive()
        ui.waitForIdle()
        fun seam(shot: Bitmap) = (60..320).first { shot.luma(it, 80) < 150 }
        assertEquals(200, seam(shot()))
        ui.runOnUiThread { shift.floatValue = 24f }
        ui.waitForIdle()
        assertEquals(200, seam(shot()))
        // Nonsense covers nothing.
        for (bad in
            listOf(
                Rect(Float.NaN, 0f, 300f, 300f),
                Rect(300f, 0f, 200f, 100f),
                Rect.Zero,
                Rect(0f, 500f, 400f, 600f),
            )) {
            cover = { bad }
            ui.waitForIdle()
            assertEquals("$bad", 255, body())
        }
    }

    @Test
    fun aCoverOutsideReachBuildsNoPainterOverBareLiveGlass() {
        val edge = mutableFloatStateOf(1000f)
        cover = { Rect(edge.floatValue, 0f, Float.POSITIVE_INFINITY, Float.POSITIVE_INFINITY) }
        show()
        goLive()
        ui.waitForIdle()
        // Invalidate any initial frosted painter by changing kind while live and bare.
        var builds = 0
        onVeilPainterCreated = { builds++ }
        try {
            kind = GlassKind.CARD
            ui.waitForIdle()
            // Live glass must serve the new kind so the surface is bare again.
            goLive()
            ui.waitForIdle()
            builds = 0
            // Force a painter invalidation (style change) while bare and cover does not reach the surface.
            appearance = GlassAppearance(tint = 0.8f)
            ui.waitForIdle()
            shot()
            assertEquals("cover outside reach must not build a painter over bare glass", 0, builds)

            // Moving the cover onto the surface builds the painter and draws the covered veil.
            ui.runOnUiThread { edge.floatValue = 190f }
            ui.waitForIdle()
            val half = shot()
            assertEquals("painter built once cover overlaps reach", 1, builds)
            assertTrue("covered side is veiled", half.luma(220, 80) < 120)
        } finally {
            onVeilPainterCreated = null
        }
    }

    @Test
    fun minBodyKeepsItsShareOfTheVeilOverLiveGlass() {
        show()
        val whole = body()
        minBody = 0.5f
        goLive()
        ui.waitForIdle()
        val half = body()
        assertEquals("half of the veil stays", (255 + whole) / 2f, half.toFloat(), 6f)
        minBody = 1f
        ui.waitForIdle()
        assertEquals(whole.toFloat(), body().toFloat(), 1f)
        minBody = Float.NaN
        ui.waitForIdle()
        assertEquals(255, body())
    }

    @Test
    fun bodyLambdaUpdatesTheVeilOverLiveGlassWithoutRecomposing() {
        val level = mutableFloatStateOf(0f)
        bodyState = { level.floatValue }
        show()
        val whole = body()
        goLive()
        ui.waitForIdle()
        assertEquals("bare when body() is 0", 255, body())

        val composed = compositions
        ui.runOnUiThread { level.floatValue = 0.5f }
        ui.waitForIdle()
        assertEquals("half of the veil stays", (255 + whole) / 2f, body().toFloat(), 6f)

        ui.runOnUiThread { level.floatValue = 1f }
        ui.waitForIdle()
        assertEquals(whole.toFloat(), body().toFloat(), 1f)

        ui.runOnUiThread { level.floatValue = Float.NaN }
        ui.waitForIdle()
        assertEquals("NaN treated as 0", 255, body())

        ui.runOnUiThread { level.floatValue = 0f }
        ui.waitForIdle()
        assertEquals("back to bare", 255, body())
        assertEquals("body lambda is read in draw phase only", composed, compositions)
    }

    @Test
    fun aPressShowsOnTheVeilAndCostsNothingUnderBareGlass() {
        backdrop = Color.Black
        show()
        val rest = body()
        press = 1f
        ui.waitForIdle()
        assertTrue("pressed veil lights up", body() > rest + 12)
        goLive()
        ui.waitForIdle()
        assertEquals("the map draws the press on its glass", 0, body())
    }

    @Test
    fun theVeilIsNeverDarkByDayAndCarriesItsInkInEveryTuning() {
        val levels = listOf(0f, 0.5f, 1f)
        for (day in listOf(true, false)) for (kind in GlassKind.entries) for (dense in listOf(false, true)) {
            for (frost in levels) for (tint in levels) for (depth in levels) {
                val spec = LiquidGlassTokens.specFor(kind, dense, GlassStyle.adjusted(day, frost, tint, depth))
                for (under in listOf(Color.White, Color.Black, Color(0xFF6FA0C8), Color(0xFF3B4A35))) {
                    for (y in listOf(0f, 0.5f, 1f)) {
                        val body = spec.bodyAt(y, 1f).compositeOver(under)
                        val lit = spec.bodyAt(y, 0f).compositeOver(under)
                        val name = "day=$day $kind dense=$dense f=$frost t=$tint d=$depth y=$y on $under"
                        if (day) {
                            assertTrue("$name is dark", body.luminance() > 0.5f)
                            assertTrue(name, min(contrast(DayInk, body), contrast(DayInk, lit)) >= 7.0)
                            assertTrue(name, contrast(DaySecondary, body) >= 4.5)
                        } else {
                            assertTrue(name, min(contrast(Color.White, body), contrast(Color.White, lit)) >= 6.5)
                            val secondary = LiquidGlassTokens.TextSecondary.compositeOver(body)
                            assertTrue(name, contrast(secondary, body) >= 4.5)
                        }
                    }
                }
            }
        }
    }

    @Test
    fun everySliderChangesTheVeilOnScreenInBothTones() {
        for (day in listOf(true, false)) {
            light = day
            backdrop = if (day) Color(0xFF203040) else Color(0xFFE8ECF0)
            active = false
            appearance = GlassAppearance()
            show()
            fun look(value: GlassAppearance): Bitmap {
                appearance = value
                ui.waitForIdle()
                return shot()
            }
            fun strongest(a: Bitmap, b: Bitmap): Int {
                var most = 0
                for (x in 45..335 step 5) for (y in 41..99 step 1) {
                    val p = a.getPixel(x, y)
                    val q = b.getPixel(x, y)
                    most =
                        maxOf(
                            most,
                            abs(AndroidColor.red(p) - AndroidColor.red(q)),
                            abs(AndroidColor.blue(p) - AndroidColor.blue(q)),
                        )
                }
                return most
            }
            val frost = strongest(look(GlassAppearance(frost = 0f)), look(GlassAppearance(frost = 1f)))
            val tint = strongest(look(GlassAppearance(tint = 0f)), look(GlassAppearance(tint = 1f)))
            val depth = strongest(look(GlassAppearance(depth = 0f)), look(GlassAppearance(depth = 1f)))
            assertTrue("day=$day frost $frost", frost >= 14)
            assertTrue("day=$day tint $tint", tint >= 8)
            assertTrue("day=$day depth $depth", depth >= 14)
        }
    }

    @Test
    fun theVeilTakesShadowAndTintFromTheGlassItStandsInFor() {
        for (day in listOf(true, false)) for (kind in GlassKind.entries) {
            val style = GlassStyle.adjusted(day, tint = 0.8f)
            val gl = GlassMaterial.of(kind, style)
            val veil = LiquidGlassTokens.specFor(kind, style = style)
            assertEquals(gl.shadowAlpha, veil.shadowAlpha, 0f)
            assertEquals(gl.shadowBlur.dp, veil.shadowBlur)
            assertEquals(gl.shadowOffset.dp, veil.shadowOffsetY)
            assertEquals(gl.contactAlpha, veil.contactAlpha, 0f)
            assertEquals(gl.contactOffset.dp, veil.contactOffsetY)
            assertEquals(Color(0xFF000000.toInt() or gl.tint), veil.tintColor)
            assertEquals(gl.tintAlpha, (veil.tintTopAlpha + veil.tintBottomAlpha) / 2f, 0.03f)
        }
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun aFadeTakesItsShareOfTheTimeAndSleepsAtItsGoal() = runTest {
        var frames = 0
        val clock =
            object : MonotonicFrameClock {
                private var nanos = 0L

                override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R {
                    delay(8L)
                    frames++
                    nanos += 8_000_000L
                    return onFrame(nanos)
                }
            }
        val scope = CoroutineScope(StandardTestDispatcher(testScheduler) + clock)
        try {
            val fade = GlassFade(1f)
            fade.ease(1f, VEIL_RISE_MS, scope)
            assertFalse("already there", fade.running)
            fade.ease(0f, VEIL_CLEAR_MS, scope)
            advanceTimeBy(88L)
            runCurrent()
            val middle = fade.value
            assertTrue("half way: $middle", middle in 0.4f..0.6f)
            fade.ease(1f, VEIL_RISE_MS, scope)
            assertEquals("turns on the spot", middle, fade.value, 0f)
            advanceTimeBy(64L)
            runCurrent()
            assertEquals("half the way in half the time", 1f, fade.value, 0f)
            assertFalse(fade.running)
            val spent = frames
            advanceTimeBy(500L)
            runCurrent()
            assertEquals("asleep", spent, frames)
            fade.ease(0f, VEIL_CLEAR_MS, scope)
            advanceTimeBy(40L)
            runCurrent()
            fade.snap(1f)
            advanceTimeBy(200L)
            runCurrent()
            assertEquals("a snap ends the fade", 1f, fade.value, 0f)
        } finally {
            scope.cancel()
        }
    }

    private fun contrast(a: Color, b: Color): Double {
        val x = a.luminance() + 0.05
        val y = b.luminance() + 0.05
        return max(x, y) / min(x, y)
    }

    private companion object {
        val DayInk = liquidGlassChromePalette(light = true).barText
        val DaySecondary = liquidGlassChromePalette(light = true).barSecondary
    }
}
