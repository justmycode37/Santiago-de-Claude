package app.omniroute.santiago.ui.glass

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.BAR_CURSOR_TAG
import app.omniroute.santiago.ui.BAR_SURFACE_TAG
import app.omniroute.santiago.ui.BarCursorState
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.MAP_BAR_HEIGHT
import app.omniroute.santiago.ui.MapBottomBar
import app.omniroute.santiago.ui.SantiagoTheme
import app.omniroute.santiago.ui.liquidGlassChromePalette
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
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
import org.junit.Assert.assertSame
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GlassSurfaceAndMotionTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().getSharedPreferences(PrefsValues.FILE, 0).edit().clear().commit()
        model = Planner(host.get().application)
        model.ready = true
        model.settings.completeIntro()
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun analyticalSpringMathHandlesUnderdampedCriticalVelocityAndNonFinite() {
        // Starts at exact initial position (target + offset)
        val start =
            sampleAnalyticalSpring(
                initialOffset = 1f,
                initialVelocity = 0f,
                target = 0f,
                elapsedSec = 0f,
                spec = GlassSprings.BarSelectionLensX,
            )
        assertEquals(1f, start.value, 0.0001f)
        assertEquals(0f, start.velocity, 0.0001f)
        assertFalse(start.settled)

        // Underdamped lens spring exhibits gentle organic overshoot then settles within 1.6s
        var minVal = Float.POSITIVE_INFINITY
        var settledAt = -1f
        var step = 0
        while (step <= 160) {
            val t = step * 0.01f
            val s = sampleAnalyticalSpring(1f, 0f, 0f, t, GlassSprings.BarSelectionLensX)
            minVal = min(minVal, s.value)
            if (s.settled && settledAt < 0f) settledAt = t
            step++
        }
        assertTrue("Expected subtle overshoot below 0, got $minVal", minVal < -0.01f && minVal > -0.08f)
        assertTrue("Expected settle well before 1.6s cap, got $settledAt", settledAt in 0.25f..1.0f)

        // Critically damped close spring never overshoots past target
        var criticalMin = Float.POSITIVE_INFINITY
        for (i in 0..80) {
            val s = sampleAnalyticalSpring(1f, 0f, 0f, i * 0.01f, GlassSprings.PopupCloseSpan)
            criticalMin = min(criticalMin, s.value)
        }
        assertTrue("Critically damped spring must not overshoot: $criticalMin", criticalMin >= -0.0001f)

        // Pure velocity kick at target does not prematurely sleep at t = 0
        val kick0 = sampleAnalyticalSpring(0f, 4f, 1f, 0f, GlassSprings.BarSelectionLensX)
        assertFalse(kick0.settled)
        val kickMid = sampleAnalyticalSpring(0f, 4f, 1f, 0.05f, GlassSprings.BarSelectionLensX)
        assertTrue("Expected kick to carry forward past target: ${kickMid.value}", kickMid.value > 1.05f)

        // Non-finite inputs safely snap to target
        val safe = sampleAnalyticalSpring(Float.NaN, 0f, 2f, 0.1f, GlassSprings.BarPressScale)
        assertTrue(safe.settled)
        assertEquals(2f, safe.value, 0.0001f)
    }

    @Test
    fun opticalInteractionMathMatchesSpecBoundsAndRtlMirroring() {
        // Rubber-band pull is odd-symmetric and bounded below element limit
        assertEquals(0f, rubberBandPull(0f, 300f, largeElement = true), 0.0001f)
        val pos = rubberBandPull(80f, 300f, largeElement = true)
        val neg = rubberBandPull(-80f, 300f, largeElement = true)
        assertEquals(-pos, neg, 0.0001f)
        val huge = rubberBandPull(10_000f, 300f, largeElement = true)
        assertTrue("Large rubber-band pull must stay under limit 49: $huge", huge < 49f && huge > 40f)
        val smallHuge = rubberBandPull(10_000f, 40f, largeElement = false)
        assertTrue("Small rubber-band pull must stay under limit 4.6: $smallHuge", smallHuge < 4.6f && smallHuge > 4f)

        // 3-tab overshoot mirrors cleanly across LTR and RTL
        assertEquals(0f, barOvershootPx(150f, 300f, rtl = false), 0.001f)
        assertEquals(-30f, barOvershootPx(20f, 300f, rtl = false), 0.001f)
        assertEquals(30f, barOvershootPx(280f, 300f, rtl = false), 0.001f)
        assertEquals(-30f, barOvershootPx(20f, 300f, rtl = true), 0.001f)
        assertEquals(30f, barOvershootPx(280f, 300f, rtl = true), 0.001f)

        // Selection lens swell respects flat rest and maxScaleY cap inside 60dp bar
        assertEquals(1f, selectionLensScaleX(0f), 0.0001f)
        assertEquals(1.12f, selectionLensScaleX(1f), 0.0001f)
        assertEquals(1.35f, selectionLensScaleY(1f), 0.0001f)
        assertEquals(56f / 46f, selectionLensScaleY(1f, maxScaleY = 56f / 46f), 0.0001f)

        // Icon magnification peaks at 1.12x under lens and returns to 1.0x at neighbors/rest
        assertEquals(1f, lensIconMagnification(1f, 1f, 0f), 0.0001f)
        assertEquals(1.12f, lensIconMagnification(1f, 1f, 1f), 0.0001f)
        assertEquals(1f, lensIconMagnification(0f, 1f, 1f), 0.0001f)
        val passing = lensIconMagnification(1f, 1.4f, 1f)
        assertTrue("Passing icon should partially magnify: $passing", passing > 1.01f && passing < 1.12f)

        // Press scale boosts +8% on compact tiles and caps at 12dp/widthDp on wide bars
        assertEquals(1f, glassPressScale(0f, 100f), 0.0001f)
        assertEquals(1.08f, glassPressScale(1f, 100f), 0.0001f)
        assertEquals(1f + 12f / 304f, glassPressScale(1f, 304f), 0.0001f)

        // Press contact light envelope attacks quickly, holds, then decays smoothly
        assertEquals(0f, pressContactEnvelope(0f), 0.0001f)
        val held = pressContactEnvelope(0.15f)
        val tail = pressContactEnvelope(0.55f)
        val late = pressContactEnvelope(1.5f)
        assertTrue("Held contact light should reach near 1: $held", held > 0.99f)
        assertTrue("Tail should decay after hold: $tail < $held", tail < held && tail > 0.1f)
        assertTrue("Late tail should settle near 0: $late", late < 0.02f)
    }

    @Test
    fun analyticalShadowErfAndLayerCompositionMatchGaussianTail() {
        assertEquals(0f, erfApprox(0f), 0.0001f)
        assertEquals(0.8427f, erfApprox(1f), 0.002f)
        assertEquals(-erfApprox(1f), erfApprox(-1f), 0.0001f)

        // Exact half-plane reference formula: 0.5 * (1 - erf(d / (sigma * sqrt(2))))
        assertEquals(0.5f, analyticalShadowCover(0f, 10f), 0.0001f)
        val atOneSigma = analyticalShadowCover(10f, 10f)
        assertEquals(0.5f * (1f - erfApprox(1f / 1.41421356f)), atOneSigma, 0.0002f)
        assertEquals(1f - atOneSigma, analyticalShadowCover(-10f, 10f), 0.0002f)

        // Layer composition matches 0.5 * (1 - erf) for default (6) and MapSheet (4, 2) layer counts.
        val total = 0.26f
        for (layers in listOf(6, 4, 2)) {
            val alphas = analyticalShadowLayerAlphas(total, layerCount = layers)
            assertEquals(layers, alphas.size)
            var prevRemaining = 1f
            var prevEffective = 0f
            for (i in alphas.indices.reversed()) {
                assertTrue("Layer alpha out of [0,1]: ${alphas[i]}", alphas[i] in 0f..1f)
                prevRemaining *= (1f - alphas[i])
                val effective = 1f - prevRemaining
                val z = ((i + 1).toFloat() / layers.toFloat()) * 2.5f
                val expected = total * 0.5f * (1f - erfApprox(z / 1.41421356f))
                assertEquals("Layer $i/$layers must match 0.5*(1-erf)", expected, effective, 0.0005f)
                assertTrue("Shadow tail must grow monotonically inward", effective >= prevEffective - 1e-5f)
                prevEffective = effective
            }
            assertTrue(
                "Innermost outer-tail shell ($prevEffective) must never exceed 0.5*total (${total * 0.5f})",
                prevEffective <= total * 0.5f + 0.0005f,
            )
            assertTrue("Outermost shell should fade softly near zero (${alphas.last()})", alphas.last() < 0.01f)
        }

        // Gradient stops stay ordered in [0,1] and taper cleanly to zero at the outer spread edge.
        val stops = analyticalShadowStops(totalAlpha = 0.32f, cornerRadiusPx = 30f, sigmaPx = 12f, spreadPx = 36f)
        assertEquals(0f, stops.positions.first(), 0.0001f)
        assertEquals(1f, stops.positions.last(), 0.0001f)
        assertEquals(0, stops.colors.last() ushr 24)
        for (i in 1 until stops.positions.size) {
            assertTrue("Shadow stops must be strictly increasing", stops.positions[i] > stops.positions[i - 1])
            assertTrue("Shadow stop alpha must decay outward", stops.colors[i] ushr 24 <= stops.colors[i - 1] ushr 24)
        }
    }

    @Test
    fun specularDiagonalNormalizesWideAspectRatiosAndPreservesSquare135Deg() {
        fun project(p: Offset, end: Offset): Float {
            val len2 = end.x * end.x + end.y * end.y
            return (p.x * end.x + p.y * end.y) / len2
        }

        val squareEnd = specularDiagonalEnd(100f, 100f)
        assertEquals(100f, squareEnd.x, 0.001f)
        assertEquals(100f, squareEnd.y, 0.001f)

        for ((w, h) in listOf(100f to 100f, 304f to 60f, 87f to 46f, 260f to 420f)) {
            val end = specularDiagonalEnd(w, h)
            assertEquals("(${w}x$h) top-left", 0f, project(Offset(0f, 0f), end), 0.0002f)
            assertEquals("(${w}x$h) top-right", 0.5f, project(Offset(w, 0f), end), 0.0002f)
            assertEquals("(${w}x$h) bottom-left", 0.5f, project(Offset(0f, h), end), 0.0002f)
            assertEquals("(${w}x$h) bottom-right", 1f, project(Offset(w, h), end), 0.0002f)
        }
        assertEquals(Offset.Zero, specularDiagonalEnd(0f, 60f))
        assertEquals(Offset.Zero, specularDiagonalEnd(Float.NaN, 60f))

        // Visual verification on a wide 304x60 fallback bar over black: highlights sit on the
        // 135° top-left and bottom-right arcs instead of flooding both entire ends.
        host.get().setContent {
            CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                Box(
                    Modifier.size(304.dp, 60.dp)
                        .background(Color.Black)
                        .liquidGlassSurface(
                            kind = GlassKind.BAR,
                            radius = 30.dp,
                            liveBackdrop = false,
                            opaqueBackdrop = true,
                        )
                        .testTag("wide-bar-rim"),
                )
            }
        }
        ui.waitForIdle()
        val barBmp = ui.onNodeWithTag("wide-bar-rim").captureToImage().asAndroidBitmap()
        val tl = peakLuma(barBmp, 9, 9)
        val bl = peakLuma(barBmp, 9, 51)
        val tr = peakLuma(barBmp, 295, 9)
        val br = peakLuma(barBmp, 295, 51)
        assertTrue("Expected top-left arc ($tl) much brighter than bottom-left ($bl)", tl > bl + 20)
        assertTrue("Expected bottom-right arc ($br) brighter than top-right ($tr)", br > tr + 15)
    }

    @Test
    fun fallbackShadowIsSmoothWithoutRingBandingAndMatchesHalfErfOnBrightWhite() {
        host.get().setContent {
            CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                Box(
                    Modifier.size(340.dp, 140.dp).background(Color.White).testTag("bright-shadow-root"),
                ) {
                    Box(
                        Modifier.align(Alignment.TopCenter)
                            .padding(top = 20.dp)
                            .size(304.dp, 60.dp)
                            .liquidGlassSurface(
                                kind = GlassKind.BAR,
                                radius = 30.dp,
                                liveBackdrop = false,
                                opaqueBackdrop = true,
                            ),
                    )
                }
            }
        }
        ui.waitForIdle()

        val bmp = ui.onNodeWithTag("bright-shadow-root").captureToImage().asAndroidBitmap()
        val cx = bmp.width / 2
        // Bar bottom is y=80; OpaqueBarSpec drop offset=9dp (d=0 at y=89, contact shadow already 0).
        // 0.5 * shadowAlpha (0.32) = 0.16 darkening -> 255 * 0.84 ≈ 214 (old 2x bug was ~173).
        val atDropEdge = AndroidColor.red(bmp.getPixel(cx, 89))
        assertTrue(
            "Shadow at d=0 should match 0.5*shadowAlpha (~214 on white, not 2x dark ~173), got $atDropEdge",
            atDropEdge in 204..224,
        )

        // Drop shadow tail (y=87..125, strictly outside the 6dp contact shadow) must decay smoothly
        // with no discrete concentric ring cliffs.
        var maxStep = 0
        var prev = AndroidColor.red(bmp.getPixel(cx, 87))
        for (y in 88..125) {
            val cur = AndroidColor.red(bmp.getPixel(cx, y))
            assertTrue("Shadow must lighten monotonically outward at y=$y ($prev -> $cur)", cur >= prev - 1)
            maxStep = max(maxStep, cur - prev)
            prev = cur
        }
        assertTrue("Expected smooth shadow gradient without discrete ring steps (<= 5/255), got $maxStep", maxStep <= 5)
        assertTrue("Shadow should fade back to white past 3*sigma", AndroidColor.red(bmp.getPixel(cx, 132)) >= 254)
    }

    @Test
    fun restingSelectionLensUsesDark22PercentFillWithDirectionalRimAndGlassBarUsesConcentric7dpInset() {
        for (isSheet in listOf(false, true)) {
            host.get().setContent {
                Box(
                    Modifier.size(88.dp, 46.dp)
                        .background(Color.Black)
                        .liquidSelectionLens(radius = 23.dp, openProvider = { 0f }, isSheet = isSheet)
                        .testTag("rest-lens"),
                )
            }
            ui.waitForIdle()
            val bmp = ui.onNodeWithTag("rest-lens").captureToImage().asAndroidBitmap()
            val center = AndroidColor.red(bmp.getPixel(44, 23))
            assertTrue("isSheet=$isSheet rest fill should be 22% white on black (~56), got $center", center in 54..58)
            // The rim is 1dp: it stands out on the outermost row and leaves the next one plain fill.
            for (edgeY in intArrayOf(0, 45)) {
                val edge = AndroidColor.red(bmp.getPixel(44, edgeY))
                assertTrue(
                    "isSheet=$isSheet rest edge y=$edgeY ($edge) must stand out from $center",
                    edge > center + 20,
                )
            }
            for (innerY in intArrayOf(1, 44)) {
                val inner = AndroidColor.red(bmp.getPixel(44, innerY))
                assertTrue("isSheet=$isSheet rest rim must stay 1dp, y=$innerY is $inner", abs(inner - center) <= 1)
            }
            // Directional along 135°: brightest at the top left, then the bottom right, faintest on the other two arcs.
            val restTl = peakLuma(bmp, 7, 7)
            val restBl = peakLuma(bmp, 7, 38)
            val restTr = peakLuma(bmp, 81, 7)
            val restBr = peakLuma(bmp, 81, 38)
            assertTrue("isSheet=$isSheet rim bottom-left ($restBl) must still show", restBl > center + 8)
            assertTrue("isSheet=$isSheet rim top-right ($restTr) must still show", restTr > center + 8)
            assertTrue(
                "isSheet=$isSheet rim top-left ($restTl) must exceed bottom-left ($restBl)",
                restTl > restBl + 12,
            )
            assertTrue(
                "isSheet=$isSheet rim bottom-right ($restBr) must exceed top-right ($restTr)",
                restBr > restTr + 6,
            )
        }

        // Moving selection lens shows aspect-normalized 135° specular rim on top-left & bottom-right arcs.
        host.get().setContent {
            Box(
                Modifier.size(88.dp, 46.dp)
                    .background(Color.Black)
                    .liquidSelectionLens(radius = 23.dp, openProvider = { 1f }, isSheet = false)
                    .testTag("moving-lens"),
            )
        }
        ui.waitForIdle()
        val movingBmp = ui.onNodeWithTag("moving-lens").captureToImage().asAndroidBitmap()
        val centerLuma = peakLuma(movingBmp, 44, 23)
        val tl = peakLuma(movingBmp, 7, 7)
        val bl = peakLuma(movingBmp, 7, 39)
        val tr = peakLuma(movingBmp, 81, 7)
        val br = peakLuma(movingBmp, 81, 39)
        assertTrue("Moving lens top-left rim ($tl) must lift sharply above center ($centerLuma)", tl > centerLuma + 40)
        assertTrue("Moving lens top-left ($tl) must exceed bottom-left ($bl)", tl > bl + 30)
        assertTrue("Moving lens bottom-right ($br) must exceed top-right ($tr)", br > tr + 25)

        // Concentric 7dp inset applies in glass mode only without shifting tab hit bounds or off-mode layout.
        var glassEnabled by mutableStateOf(true)
        var settingsOpen by mutableStateOf(false)
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(
                        LocalLiquidGlassEnabled provides glassEnabled,
                        LocalReducedMotion provides true,
                    ) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                            MapBottomBar(model = model, settingsOpen = settingsOpen)
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val glassTabBounds =
            listOf("Satellite", "Maps", "Settings").map {
                ui.onNodeWithContentDescription(it).fetchSemanticsNode().boundsInRoot
            }
        ui.onNodeWithContentDescription("Satellite").performClick()
        ui.waitForIdle()
        val glassBar = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val satCursor = ui.onNodeWithTag(BAR_CURSOR_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertEquals("Glass mode left gap must be concentric 7dp", 7f, satCursor.left - glassBar.left, 1f)
        assertEquals("Glass mode top gap must be 7dp", 7f, satCursor.top - glassBar.top, 1f)
        assertEquals("Glass mode bottom gap must be 7dp", 7f, glassBar.bottom - satCursor.bottom, 1f)

        ui.runOnIdle { settingsOpen = true }
        ui.waitForIdle()
        val setCursor = ui.onNodeWithTag(BAR_CURSOR_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertEquals("Glass mode right gap must be concentric 7dp", 7f, glassBar.right - setCursor.right, 1f)

        ui.runOnIdle { glassEnabled = false }
        ui.waitForIdle()
        val offTabBounds =
            listOf("Satellite", "Maps", "Settings").map {
                ui.onNodeWithContentDescription(it).fetchSemanticsNode().boundsInRoot
            }
        for (i in glassTabBounds.indices) {
            assertEquals(
                "Tab $i left must not shift between glass and off modes",
                offTabBounds[i].left,
                glassTabBounds[i].left,
                0.5f,
            )
            assertEquals(
                "Tab $i right must not shift between glass and off modes",
                offTabBounds[i].right,
                glassTabBounds[i].right,
                0.5f,
            )
        }
        val offBar = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val offCursor = ui.onNodeWithTag(BAR_CURSOR_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertEquals("Off mode must retain existing 10dp side gap", 10f, offBar.right - offCursor.right, 1f)
        assertEquals("Off mode must retain existing 7dp vertical gap", 7f, offCursor.top - offBar.top, 1f)
    }

    @Test
    fun fallbackGlassSurfaceProtectsWcagContrastOverPureWhiteMap() {
        val white = Color.White
        val barSpec = LiquidGlassTokens.specFor(GlassKind.BAR)
        val barBase = composite(barSpec.baseColor, barSpec.fallbackAlpha, white)
        val barTop = composite(barSpec.tintColor, barSpec.tintTopAlpha, barBase)
        val barTopSheen = composite(Color.White, barSpec.sheenAlpha, barTop)
        val barSelected = composite(Color.White, 0.16f, barTop)
        val barPressed = composite(Color.White, 0.25f, barTop)

        assertTrue("Bar primary on white >= 7:1", contrastRatio(LiquidGlassTokens.TextPrimary, barTopSheen) >= 7.0)
        assertTrue(
            "Bar secondary on white >= 4.75:1",
            contrastRatio(composite(LiquidGlassTokens.TextSecondary, 1f, barTop), barTop) >= 4.75,
        )
        assertTrue(
            "Bar selected pill primary >= 4.5:1",
            contrastRatio(LiquidGlassTokens.TextPrimary, barSelected) >= 4.5,
        )
        assertTrue("Bar pressed pill primary >= 4.5:1", contrastRatio(LiquidGlassTokens.TextPrimary, barPressed) >= 4.5)

        val cardSpec = LiquidGlassTokens.specFor(GlassKind.CARD)
        val cardBase = composite(cardSpec.baseColor, cardSpec.fallbackAlpha, white)
        val cardTop = composite(cardSpec.tintColor, cardSpec.tintTopAlpha, cardBase)
        assertTrue("Card primary on white >= 9:1", contrastRatio(LiquidGlassTokens.TextPrimary, cardTop) >= 9.0)
        assertTrue(
            "Card secondary on white >= 6:1",
            contrastRatio(composite(LiquidGlassTokens.TextSecondary, 1f, cardTop), cardTop) >= 6.0,
        )

        val pillSpec = LiquidGlassTokens.specFor(GlassKind.PILL)
        val pillBase = composite(pillSpec.baseColor, pillSpec.fallbackAlpha, white)
        val pillTop = composite(pillSpec.tintColor, pillSpec.tintTopAlpha, pillBase)
        assertTrue("Pill primary on white >= 9:1", contrastRatio(LiquidGlassTokens.TextPrimary, pillTop) >= 9.0)

        // Spec worst-case dark glass surface (#555555)
        val worstGlass = Color(0xFF555555)
        val glassPalette = liquidGlassChromePalette()
        assertTrue("AccentText on #555555 >= 4.5:1", contrastRatio(glassPalette.accentInk, worstGlass) >= 4.5)
        assertTrue("Primary on #555555 >= 7:1", contrastRatio(glassPalette.barText, worstGlass) >= 7.0)
        assertTrue(
            "Secondary on #555555 >= 4.75:1",
            contrastRatio(composite(glassPalette.barSecondary, 1f, worstGlass), worstGlass) >= 4.75,
        )
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun analyticalSpringAndCursorSpringPreserveVelocityAndSleepAtRest() = runTest {
        val frameClock =
            object : MonotonicFrameClock {
                private var nanos = 0L

                override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R {
                    delay(16L)
                    nanos += 16_000_000L
                    return onFrame(nanos)
                }
            }
        val animScope = CoroutineScope(StandardTestDispatcher(testScheduler) + frameClock)
        try {
            val spring = AnalyticalSpring(0f, GlassSprings.BarPressScale)
            spring.retarget(1f, reducedMotion = false, scope = animScope)
            assertTrue(spring.running)
            advanceTimeBy(80L)
            runCurrent()
            val mid = spring.value
            assertTrue("Expected spring mid-flight in (0, 1.15), got $mid", mid > 0.1f && mid < 1.15f)

            // Reversing mid-flight starts smoothly at mid without jumping back
            spring.retarget(0f, reducedMotion = false, scope = animScope)
            runCurrent()
            assertEquals(mid, spring.value, 0.01f)
            advanceTimeBy(1600L)
            runCurrent()
            assertFalse("Spring must sleep at 0 Hz once settled", spring.running)
            assertEquals(0f, spring.value, 0.0001f)
            assertEquals(0f, spring.velocity, 0.0001f)

            // Reduced motion snaps instantaneously
            spring.retarget(1f, reducedMotion = true, scope = animScope)
            assertFalse(spring.running)
            assertEquals(1f, spring.value, 0.0001f)

            // BarCursorState spring mode carries fresh drag velocity and ignores stale pause velocity
            val cursor = BarCursorState(initialPosition = 0f)
            cursor.dragTo(0.8f, timeNanos = 100_000_000L)
            cursor.dragTo(1.2f, timeNanos = 132_000_000L)
            cursor.settleTo(
                1f,
                reducedMotion = false,
                scope = animScope,
                useSpring = true,
                releaseTimeNanos = 140_000_000L,
            )
            assertTrue(cursor.settling)
            advanceTimeBy(48L)
            runCurrent()
            assertTrue(
                "Expected spring fling to carry cursor forward initially: ${cursor.position}",
                cursor.position > 1.2f,
            )
            advanceTimeBy(1600L)
            runCurrent()
            assertFalse(cursor.settling)
            assertEquals(1f, cursor.position, 0.001f)

            // Stationary pause > 120ms drops stale velocity
            cursor.dragTo(1.2f, timeNanos = 100_000_000L)
            cursor.dragTo(1.4f, timeNanos = 116_000_000L)
            cursor.settleTo(
                1f,
                reducedMotion = false,
                scope = animScope,
                useSpring = true,
                releaseTimeNanos = 400_000_000L,
            )
            advanceTimeBy(48L)
            runCurrent()
            assertTrue(
                "Stale pause velocity must not push away from target: ${cursor.position}",
                cursor.position < 1.4f,
            )
        } finally {
            animScope.cancel()
        }
    }

    @Test
    fun disabledGlassReturnsUnmodifiedModifierAndOptInBarKeeps60dpFitAndSwitchSemantics() {
        val base = Modifier.fillMaxSize()
        var disabledResult: Modifier? = null
        var expectedBarPx = 0f

        host.get().setContent {
            expectedBarPx = with(LocalDensity.current) { MAP_BAR_HEIGHT.toPx() }
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalLiquidGlassEnabled provides false,
            ) {
                disabledResult = base.liquidGlassSurface(kind = GlassKind.BAR, radius = 30.dp)
            }
        }
        ui.waitForIdle()
        assertSame("liquidGlassSurface must return unmodified Modifier when preference is off", base, disabledResult)

        // Exercise the off-to-on state change independently of the first-use preference.
        ui.runOnIdle { model.settings.update(model.settings.prefs.copy(liveVehicles = false)) }
        // Opt-in Liquid Glass on light theme keeps 60dp bar fit and proper Switch semantics on popover rows
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(
                        LocalLiquidGlassEnabled provides true,
                        LocalReducedMotion provides true,
                    ) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                            MapBottomBar(model = model, overSheet = true)
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val barBounds = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertEquals("Liquid Glass bar must preserve exact 60dp height", expectedBarPx, barBounds.height, 1f)

        ui.onNodeWithContentDescription("Maps").performClick()
        ui.waitForIdle()
        val vehiclesRow = ui.onNodeWithText("Live vehicles").assertIsDisplayed()
        vehiclesRow
            .assert(isToggleable())
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Switch))
            .assertIsOff()
        assertEquals("Off", vehiclesRow.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))

        vehiclesRow.performClick()
        ui.waitForIdle()
        vehiclesRow.assertIsOn().assertIsSelected()
        assertEquals("On", vehiclesRow.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
    }

    @Test
    fun opaqueBackdropFallbackBlocksSharpTextBleedWhilePreservingContrastAndRichness() {
        val standardBar = LiquidGlassTokens.specFor(GlassKind.BAR, opaqueBackdrop = false)
        val opaqueBar = LiquidGlassTokens.specFor(GlassKind.BAR, opaqueBackdrop = true)
        val opaqueCard = LiquidGlassTokens.specFor(GlassKind.CARD, opaqueBackdrop = true)
        val opaquePill = LiquidGlassTokens.specFor(GlassKind.PILL, opaqueBackdrop = true)

        assertTrue("Opaque bar fallback must be much denser than map fallback", opaqueBar.fallbackAlpha >= 0.97f)
        assertTrue(opaqueBar.fallbackAlpha > standardBar.fallbackAlpha)
        assertTrue(opaqueCard.fallbackAlpha >= 0.96f)
        assertTrue(opaquePill.fallbackAlpha >= 0.96f)

        val residualTransmittance = (1f - opaqueBar.fallbackAlpha) * (1f - opaqueBar.tintBottomAlpha)
        assertTrue(
            "Residual backdrop bleed ($residualTransmittance) must stay <= 2.5% to hide sharp text",
            residualTransmittance <= 0.025f,
        )
        // Tactile richness: sheen, the glass's own edge light and contour, and grounding shadow remain active.
        assertTrue(opaqueBar.sheenAlpha > 0f)
        assertTrue(opaqueBar.glass.rimLit > 0f)
        assertTrue(opaqueBar.glass.edgeAlpha > 0f)
        assertTrue(opaqueBar.shadowAlpha >= standardBar.shadowAlpha)
        assertTrue(opaqueBar.contactAlpha >= standardBar.contactAlpha)

        // Contrast holds over both pure white and pure black opaque backdrops, including lifted selection lens.
        for (backdrop in listOf(Color.White, Color.Black)) {
            val base = composite(opaqueBar.baseColor, opaqueBar.fallbackAlpha, backdrop)
            val top = composite(opaqueBar.tintColor, opaqueBar.tintTopAlpha, base)
            val topSheen = composite(Color.White, opaqueBar.sheenAlpha, top)
            val sheetRestSelected = composite(LiquidGlassTokens.Selected, 1f, top)
            val sheetMovingSelected = composite(Color(0x3DFFFFFF), 1f, top)
            assertTrue("Primary on opaque bar >= 7:1", contrastRatio(LiquidGlassTokens.TextPrimary, topSheen) >= 7.0)
            assertTrue(
                "Secondary on opaque bar >= 4.75:1",
                contrastRatio(composite(LiquidGlassTokens.TextSecondary, 1f, top), top) >= 4.75,
            )
            assertTrue(
                "Sheet rest pill primary >= 4.5:1",
                contrastRatio(LiquidGlassTokens.TextPrimary, sheetRestSelected) >= 4.5,
            )
            assertTrue(
                "Sheet moving pill primary >= 4.5:1",
                contrastRatio(LiquidGlassTokens.TextPrimary, sheetMovingSelected) >= 4.5,
            )
        }

        // Pixel & GL-gating verification: high-contrast black/white split behind bar must not bleed sharply,
        // bar must stay lifted off pure black with top sheen, and opaqueBackdrop never registers in GL.
        var registry: GlassRegistry? = null
        host.get().setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                    Box(Modifier.size(304.dp, 60.dp).testTag("opaque-bar-bleed")) {
                        Row(Modifier.fillMaxSize()) {
                            Box(Modifier.weight(1f).fillMaxHeight().background(Color.Black))
                            Box(Modifier.weight(1f).fillMaxHeight().background(Color.White))
                        }
                        Box(
                            Modifier.fillMaxSize()
                                .liquidGlassSurface(
                                    kind = GlassKind.BAR,
                                    radius = 30.dp,
                                    liveBackdrop = true,
                                    opaqueBackdrop = true,
                                ),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()
        assertTrue("opaqueBackdrop must never register a live GL region", registry!!.registered.isEmpty())

        val bitmap = ui.onNodeWithTag("opaque-bar-bleed").captureToImage().asAndroidBitmap()
        val midY = bitmap.height / 2
        val overBlack = bitmap.getPixel(bitmap.width / 4, midY)
        val overWhite = bitmap.getPixel(bitmap.width * 3 / 4, midY)
        val maxDelta =
            maxOf(
                abs(AndroidColor.red(overWhite) - AndroidColor.red(overBlack)),
                abs(AndroidColor.green(overWhite) - AndroidColor.green(overBlack)),
                abs(AndroidColor.blue(overWhite) - AndroidColor.blue(overBlack)),
            )
        assertTrue(
            "Expected near-zero sharp bleed across black/white edge (<= 8/255), got $maxDelta " +
                "(#${Integer.toHexString(overBlack)} vs #${Integer.toHexString(overWhite)})",
            maxDelta <= 8,
        )
        assertTrue(
            "Bar over pure black should stay lifted smoked charcoal, got #${Integer.toHexString(overBlack)}",
            AndroidColor.red(overBlack) >= 24 && AndroidColor.blue(overBlack) >= 28,
        )
        val topSheenPx = bitmap.getPixel(bitmap.width / 4, 4)
        val lowerBodyPx = bitmap.getPixel(bitmap.width / 4, bitmap.height - 10)
        val topAvg = (AndroidColor.red(topSheenPx) + AndroidColor.green(topSheenPx) + AndroidColor.blue(topSheenPx)) / 3
        val lowerAvg =
            (AndroidColor.red(lowerBodyPx) + AndroidColor.green(lowerBodyPx) + AndroidColor.blue(lowerBodyPx)) / 3
        assertTrue(
            "Expected top sheen/tint to lift upper bar luminance above lower body ($topAvg vs $lowerAvg)",
            topAvg > lowerAvg,
        )
    }

    private fun peakLuma(bitmap: Bitmap, cx: Int, cy: Int): Int {
        var best = 0
        for (y in (cy - 2).coerceAtLeast(0)..(cy + 2).coerceAtMost(bitmap.height - 1)) {
            for (x in (cx - 2).coerceAtLeast(0)..(cx + 2).coerceAtMost(bitmap.width - 1)) {
                val px = bitmap.getPixel(x, y)
                val luma = (AndroidColor.red(px) + AndroidColor.green(px) + AndroidColor.blue(px)) / 3
                if (luma > best) best = luma
            }
        }
        return best
    }

    private fun composite(fg: Color, fgAlphaOverride: Float, bg: Color): Color {
        val a = (fg.alpha * fgAlphaOverride).coerceIn(0f, 1f)
        return Color(
            red = fg.red * a + bg.red * (1f - a),
            green = fg.green * a + bg.green * (1f - a),
            blue = fg.blue * a + bg.blue * (1f - a),
            alpha = 1f,
        )
    }

    private fun relativeLuminance(c: Color): Double {
        fun channel(v: Float): Double {
            val d = v.toDouble().coerceIn(0.0, 1.0)
            return if (d <= 0.04045) d / 12.92 else ((d + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * channel(c.red) + 0.7152 * channel(c.green) + 0.0722 * channel(c.blue)
    }

    private fun contrastRatio(fg: Color, bg: Color): Double {
        val l1 = relativeLuminance(fg)
        val l2 = relativeLuminance(bg)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}
