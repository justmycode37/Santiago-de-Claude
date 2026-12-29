package app.omniroute.santiago.ui

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassMaterial
import app.omniroute.santiago.rendering.glass.GlassOptics
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import app.omniroute.santiago.ui.glass.bodyAt
import kotlin.math.abs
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
class MapFabGlassFeedbackTest {
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun flushPausedFrame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun lumaAt(bitmap: Bitmap, x: Int, y: Int): Int {
        val px =
            bitmap.getPixel(
                x.coerceIn(0, bitmap.width - 1),
                y.coerceIn(0, bitmap.height - 1),
            )
        return (AndroidColor.red(px) + AndroidColor.green(px) + AndroidColor.blue(px)) / 3
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun contactCenterClampsInsideDiscAndFeedbackStateSleepsAtRestAndWhileHeld() = runTest {
        val fabSize = Size(44f, 44f)
        assertEquals(Offset(22f, 22f), mapFabContactCenter(Offset.Unspecified, fabSize))
        assertEquals(Offset(22f, 22f), mapFabContactCenter(Offset.Zero, fabSize))
        assertEquals(Offset(16f, 18f), mapFabContactCenter(Offset(16f, 18f), fabSize))
        val clamped = mapFabContactCenter(Offset(0f, 22f), fabSize)
        assertEquals(22f - 22f * MAP_FAB_CONTACT_MAX_OFFSET_RATIO, clamped.x, 0.01f)
        assertEquals(22f, clamped.y, 0.01f)

        val frameClock =
            object : MonotonicFrameClock {
                override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R {
                    delay(16L)
                    return onFrame(testScheduler.currentTime * 1_000_000L)
                }
            }
        val scope = CoroutineScope(StandardTestDispatcher(testScheduler) + frameClock)
        try {
            val state = MapFabGlassFeedbackState()

            // Quick tap: down for 32ms then release still produces visible lift + contact envelope, then sleeps at 0
            // Hz.
            state.onPress(Offset(12f, 12f), reducedMotion = false, scope = scope)
            assertTrue("Expected immediate contact attack on press", state.contactLight > 0.5f)
            assertTrue(state.contactRunning)
            advanceTimeBy(32L)
            runCurrent()
            state.onRelease(reducedMotion = false, scope = scope)
            advanceTimeBy(48L)
            runCurrent()
            assertTrue(
                "Quick tap should sustain tactile lift briefly (${state.pressSpring.value})",
                state.pressSpring.value > 0.2f,
            )
            assertTrue(
                "Quick tap should keep contact light lit during hold (${state.contactLight})",
                state.contactLight > 0.8f,
            )

            advanceTimeBy(1800L)
            runCurrent()
            assertFalse("Press spring must sleep at rest", state.pressSpring.running)
            assertEquals(0f, state.pressSpring.value, 0.0001f)
            assertFalse("Contact light must sleep at rest", state.contactRunning)
            assertEquals(0f, state.contactLight, 0.0001f)

            // Long hold: reaches plateau and sleeps at 0 Hz while finger rests, then decays cleanly on release.
            state.onPress(Offset(22f, 22f), reducedMotion = false, scope = scope)
            advanceTimeBy(500L)
            runCurrent()
            assertEquals(1f, state.contactLight, 0.001f)
            assertFalse("Steady hold must sleep contact coroutine at 0 Hz", state.contactRunning)
            assertTrue("Held press spring should settle near full lift", state.pressSpring.value > 0.9f)

            state.onRelease(reducedMotion = false, scope = scope)
            advanceTimeBy(128L)
            runCurrent()
            assertTrue(
                "Contact light should decay after hold release (${state.contactLight})",
                state.contactLight in 0.2f..0.95f,
            )
            advanceTimeBy(1800L)
            runCurrent()
            assertFalse(state.contactRunning)
            assertEquals(0f, state.contactLight, 0.0001f)
            assertFalse(state.pressSpring.running)
            assertEquals(0f, state.pressSpring.value, 0.0001f)

            // Reduced motion never activates spring or contact glow.
            state.onPress(Offset(12f, 12f), reducedMotion = true, scope = scope)
            assertEquals(0f, state.contactLight, 0.0001f)
            assertFalse(state.contactRunning)
            assertEquals(0f, state.pressSpring.value, 0.0001f)
            assertFalse(state.pressSpring.running)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun quickTapShowsLocalizedWhiteLightScalesInnerContentKeepsGlAlignedAndAvoidsRecomposition() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        var clicks = 0
        var contentRecompositions = 0
        var capturedRegistry: GlassRegistry? = null

        host.get().setContent {
            GlassHost {
                capturedRegistry = LocalGlassRegistry.current
                CompositionLocalProvider(
                    LocalInspectionMode provides true,
                    LocalLiquidGlassEnabled provides true,
                    LocalReducedMotion provides false,
                ) {
                    MaterialTheme(colorScheme = darkColorScheme()) {
                        Box(
                            modifier = Modifier.size(80.dp).background(Color.Black),
                            contentAlignment = Alignment.Center,
                        ) {
                            MapFab(
                                description = "Test glass fab",
                                onClick = { clicks++ },
                                modifier = Modifier.testTag("glass-fab"),
                            ) {
                                SideEffect { contentRecompositions++ }
                                Box(Modifier.size(22.dp).testTag("glass-fab-icon"))
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val registry = requireNotNull(capturedRegistry)
        val entry = registry.registered.single()
        assertEquals(GlassKind.PILL, entry.kind)
        assertEquals(0f, entry.press, 0.0001f)

        val fabNode = ui.onNodeWithTag("glass-fab", useUnmergedTree = true)
        val iconNode = ui.onNodeWithTag("glass-fab-icon", useUnmergedTree = true)
        val restFabBounds = fabNode.fetchSemanticsNode().boundsInRoot
        val restIconBounds = iconNode.fetchSemanticsNode().boundsInRoot
        val restEntryRect = floatArrayOf(entry.left, entry.top, entry.right, entry.bottom)
        val restBmp = fabNode.captureToImage().asAndroidBitmap()
        val restTouchLuma = lumaAt(restBmp, 12, 12)
        val restOppositeLuma = lumaAt(restBmp, 32, 32)
        val restCenterLuma = lumaAt(restBmp, 22, 22)
        val restEdgeLuma = lumaAt(restBmp, 22, 4)
        val initialRecompositions = contentRecompositions

        ui.mainClock.autoAdvance = false

        // Off-center quick tap lights the touch spot without washing the opposite side into a uniform white disc.
        fabNode.performTouchInput {
            down(Offset(11f, 11f))
            advanceEventTime(32L)
            up()
        }
        flushPausedFrame()
        ui.mainClock.advanceTimeBy(64L)
        flushPausedFrame()

        assertEquals(1, clicks)
        assertEquals(
            "Tap animation must not recompose MapFab content per frame",
            initialRecompositions,
            contentRecompositions,
        )
        assertEquals("GL press must stay 0 so GL never paints a uniform white disc", 0f, entry.press, 0.0001f)
        assertEquals(restFabBounds, fabNode.fetchSemanticsNode().boundsInRoot)
        assertEquals(restEntryRect[0], entry.left, 0.5f)
        assertEquals(restEntryRect[1], entry.top, 0.5f)
        assertEquals(restEntryRect[2], entry.right, 0.5f)
        assertEquals(restEntryRect[3], entry.bottom, 0.5f)

        val liftedIconBounds = iconNode.fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Inner icon should lift slightly on quick tap (${liftedIconBounds.width} vs ${restIconBounds.width})",
            liftedIconBounds.width > restIconBounds.width + 0.3f,
        )

        val tapBmp = fabNode.captureToImage().asAndroidBitmap()
        val touchLift = lumaAt(tapBmp, 12, 12) - restTouchLuma
        val oppositeLift = abs(lumaAt(tapBmp, 32, 32) - restOppositeLuma)
        assertTrue("Expected bright localized white contact light at touch point (+$touchLift)", touchLift >= 25)
        assertTrue("Opposite side must stay near rest, not a uniform white disc ($oppositeLift)", oppositeLift <= 6)

        // Settles completely back to rest with zero extra recompositions.
        ui.mainClock.advanceTimeBy(1800L)
        repeat(2) { flushPausedFrame() }
        assertEquals(initialRecompositions, contentRecompositions)
        assertEquals(restIconBounds.width, iconNode.fetchSemanticsNode().boundsInRoot.width, 0.1f)
        val settledBmp = fabNode.captureToImage().asAndroidBitmap()
        assertTrue("Touch spot should return to rest after decay", abs(lumaAt(settledBmp, 12, 12) - restTouchLuma) <= 2)

        // Center tap still fades rapidly toward the rim instead of filling a uniform disc.
        fabNode.performTouchInput {
            down(Offset(22f, 22f))
            advanceEventTime(32L)
            up()
        }
        flushPausedFrame()
        ui.mainClock.advanceTimeBy(48L)
        flushPausedFrame()
        assertEquals(2, clicks)
        val centerBmp = fabNode.captureToImage().asAndroidBitmap()
        val centerLift = lumaAt(centerBmp, 22, 22) - restCenterLuma
        val edgeLift = lumaAt(centerBmp, 22, 4) - restEdgeLuma
        assertTrue("Center tap should lift center brightness (+$centerLift)", centerLift >= 25)
        assertTrue("Center tap must taper before the rim ($centerLift vs $edgeLift)", centerLift > edgeLift + 20)

        // Dragging off cancels tap semantics cleanly without invoking onClick.
        ui.mainClock.advanceTimeBy(1800L)
        repeat(2) { flushPausedFrame() }
        fabNode.performTouchInput {
            down(Offset(22f, 22f))
            moveTo(Offset(140f, 140f))
            up()
        }
        flushPausedFrame()
        assertEquals(2, clicks)
        assertEquals(initialRecompositions, contentRecompositions)
    }

    @Test
    fun systemReducedMotionSuppressesGlowAndScaleAndOffModeKeepsChromeFabIntact() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val resolver = host.get().contentResolver
        val previousScale = runCatching {
            Settings.Global.getFloat(resolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
        }
            .getOrDefault(1f)
        Settings.Global.putFloat(resolver, Settings.Global.ANIMATOR_DURATION_SCALE, 0f)

        var glassEnabled by mutableStateOf(true)
        var clicks = 0
        var capturedRegistry: GlassRegistry? = null
        try {
            host.get().setContent {
                GlassHost {
                    capturedRegistry = LocalGlassRegistry.current
                    CompositionLocalProvider(LocalLiquidGlassEnabled provides glassEnabled) {
                        MaterialTheme(colorScheme = lightColorScheme()) {
                            Box(
                                modifier = Modifier.size(80.dp).background(Color.Black),
                                contentAlignment = Alignment.Center,
                            ) {
                                MapFab(
                                    description = "Reduced motion fab",
                                    onClick = { clicks++ },
                                    toggleSelected = true,
                                    modifier = Modifier.testTag("rm-fab"),
                                ) {
                                    Box(Modifier.size(22.dp).testTag("rm-fab-icon"))
                                }
                            }
                        }
                    }
                }
            }
            ui.waitForIdle()

            val fabNode = ui.onNodeWithTag("rm-fab", useUnmergedTree = true)
            val iconNode = ui.onNodeWithTag("rm-fab-icon", useUnmergedTree = true)
            val restIconBounds = iconNode.fetchSemanticsNode().boundsInRoot
            val restBmp = fabNode.captureToImage().asAndroidBitmap()
            val restTouchLuma = lumaAt(restBmp, 12, 12)

            ui.mainClock.autoAdvance = false
            fabNode.performTouchInput {
                down(Offset(12f, 12f))
                advanceEventTime(32L)
                up()
            }
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(48L)
            flushPausedFrame()

            assertEquals(1, clicks)
            assertEquals(restIconBounds.width, iconNode.fetchSemanticsNode().boundsInRoot.width, 0.05f)
            val afterBmp = fabNode.captureToImage().asAndroidBitmap()
            assertTrue(
                "System reduced motion must suppress contact glow (${lumaAt(afterBmp, 12, 12)} vs $restTouchLuma)",
                abs(lumaAt(afterBmp, 12, 12) - restTouchLuma) <= 2,
            )

            // Ordinary theme (Liquid Glass off) unregisters GL and delegates cleanly to ChromeFab.
            ui.mainClock.autoAdvance = true
            ui.runOnIdle { glassEnabled = false }
            ui.waitForIdle()
            assertTrue(requireNotNull(capturedRegistry).registered.isEmpty())
            ui.onNodeWithContentDescription("Reduced motion fab").assertIsSelected().performClick()
            assertEquals(2, clicks)
        } finally {
            Settings.Global.putFloat(resolver, Settings.Global.ANIMATOR_DURATION_SCALE, previousScale)
        }
    }

    @Test
    fun nightGlassFabIconsStayReadableAtThePeakOfThePressLight() {
        val palette = liquidGlassChromePalette(light = false)
        val pressLight =
            mapFabContactTint(lightGlass = false, active = false).copy(alpha = mapFabContactPeakAlpha(active = false))
        // The night glass that leaves a map button the least room: the brightest neutrals and a saturated red.
        for (glass in listOf(Color(0xFF485C58), Color(0xFF585856), Color(0xFFB10404))) {
            val pressed = pressLight.compositeOver(glass)
            for ((name, ink) in listOf("icon" to palette.icon, "locked locate accent" to palette.accentInk)) {
                val ratio = chromeContrastRatio(ink, pressed)
                assertTrue("$name on pressed $glass is $ratio:1", ratio >= 3f)
            }
        }
    }

    @Test
    fun lightGlassFabUsesRestrainedNavyContactFeedbackKeepsGlStableAndSwitchesCleanlyAcrossThemes() {
        // Pure contact tint, peak alpha, and active fill contrast contract for light & dark glass.
        assertEquals(Color.White, mapFabContactTint(lightGlass = false, active = false))
        assertEquals(Color(0xFF1A1D21), mapFabContactTint(lightGlass = true, active = false))
        assertEquals(Color.White, mapFabContactTint(lightGlass = true, active = true))
        assertEquals(0.18f, mapFabContactPeakAlpha(active = false), 0.0001f)
        // Lowered from 0.34 so active navy pills keep white icons >= 3.2:1 at press peak on bright backdrops.
        assertEquals(0.25f, mapFabContactPeakAlpha(active = true), 0.0001f)

        val lightPalette = liquidGlassChromePalette(light = true)
        val darkPalette = liquidGlassChromePalette(light = false)
        assertTrue(
            chromeContrastRatio(
                Color.White,
                mapFabActiveBackground(lightPalette, lightGlass = true).compositeOver(Color.White),
            ) >= 4.5f,
        )
        assertTrue(
            chromeContrastRatio(
                Color.White,
                mapFabActiveBackground(darkPalette, lightGlass = false).compositeOver(Color(0xFF48484A)),
            ) >= 4.5f,
        )
        // Peak light-glass contact press over worst-case black-map light glass still preserves >= 4.5:1 ink and accent.
        val peakPressedLight =
            mapFabContactTint(lightGlass = true, active = false)
                .copy(alpha = mapFabContactPeakAlpha(active = false))
                .compositeOver(Color(0xFFCDCDCE))
        assertTrue(chromeContrastRatio(lightPalette.icon, peakPressedLight) >= 4.5f)
        assertTrue(chromeContrastRatio(lightPalette.accentInk, peakPressedLight) >= 4.5f)

        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        var glassLight by mutableStateOf(true)
        var active by mutableStateOf(false)
        var clicks = 0
        var contentRecompositions = 0
        var observedInk = Color.Unspecified
        var capturedRegistry: GlassRegistry? = null

        host.get().setContent {
            GlassHost {
                capturedRegistry = LocalGlassRegistry.current
                CompositionLocalProvider(
                    LocalInspectionMode provides true,
                    LocalLiquidGlassEnabled provides true,
                    LocalGlassLight provides glassLight,
                    LocalReducedMotion provides false,
                ) {
                    MaterialTheme(colorScheme = darkColorScheme()) {
                        Box(
                            modifier = Modifier.size(80.dp).background(Color(0xFFF2EFE9)),
                            contentAlignment = Alignment.Center,
                        ) {
                            MapFab(
                                description = "Light glass fab",
                                onClick = { clicks++ },
                                active = active,
                                modifier = Modifier.testTag("light-glass-fab"),
                            ) {
                                observedInk = LocalContentColor.current
                                SideEffect { contentRecompositions++ }
                                Box(Modifier.size(22.dp).testTag("light-glass-fab-icon"))
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val registry = requireNotNull(capturedRegistry)
        val entry = registry.registered.single()
        assertEquals(GlassKind.PILL, entry.kind)
        assertEquals(0f, entry.press, 0.0001f)
        assertEquals(Color(0xFF1A1D21), observedInk)

        val fabNode = ui.onNodeWithTag("light-glass-fab", useUnmergedTree = true)
        val iconNode = ui.onNodeWithTag("light-glass-fab-icon", useUnmergedTree = true)
        val restIconBounds = iconNode.fetchSemanticsNode().boundsInRoot
        val restEntryRect = floatArrayOf(entry.left, entry.top, entry.right, entry.bottom)
        val restBmp = fabNode.captureToImage().asAndroidBitmap()
        val restTouchLuma = lumaAt(restBmp, 12, 12)
        val restOppositeLuma = lumaAt(restBmp, 32, 32)
        val initialRecompositions = contentRecompositions

        ui.mainClock.autoAdvance = false
        fabNode.performTouchInput {
            down(Offset(11f, 11f))
            advanceEventTime(32L)
            up()
        }
        flushPausedFrame()
        ui.mainClock.advanceTimeBy(64L)
        flushPausedFrame()

        assertEquals(1, clicks)
        assertEquals(initialRecompositions, contentRecompositions)
        assertEquals(0f, entry.press, 0.0001f)
        assertEquals(restEntryRect[0], entry.left, 0.5f)
        assertEquals(restEntryRect[1], entry.top, 0.5f)
        assertEquals(restEntryRect[2], entry.right, 0.5f)
        assertEquals(restEntryRect[3], entry.bottom, 0.5f)
        assertTrue(iconNode.fetchSemanticsNode().boundsInRoot.width > restIconBounds.width + 0.3f)

        val tapBmp = fabNode.captureToImage().asAndroidBitmap()
        val oppositeDelta = abs(lumaAt(tapBmp, 32, 32) - restOppositeLuma)
        assertTrue("Opposite side must stay near rest ($oppositeDelta)", oppositeDelta <= 6)
        // Over luminous light glass fallback, restrained navy contact shade visibly darkens only the touch spot.
        if (restTouchLuma >= 180) {
            val touchDrop = restTouchLuma - lumaAt(tapBmp, 12, 12)
            assertTrue("Expected restrained localized contact shade on light glass (-$touchDrop)", touchDrop >= 20)
        }

        // Switching LocalGlassLight updates ink immediately without unregistering or churning GL.
        ui.mainClock.autoAdvance = true
        ui.runOnIdle { glassLight = false }
        ui.waitForIdle()
        assertEquals(Color.White, observedInk)
        assertSame(entry, registry.registered.single())

        ui.runOnIdle { glassLight = true }
        ui.waitForIdle()
        assertEquals(Color(0xFF1A1D21), observedInk)
        assertSame(entry, registry.registered.single())

        // Active FAB on light glass uses white ink over the navy glass pill.
        ui.runOnIdle { active = true }
        ui.waitForIdle()
        assertEquals(Color.White, observedInk)
        assertSame(entry, registry.registered.single())
    }

    @Test
    fun activeGlassFabWhiteIconClearsContrastAtPressPeakInBothTones() {
        val steps = floatArrayOf(0f, 0.5f, 1f)
        val sweeps = floatArrayOf(-1.4143f, 0f, 1.4143f)
        val localLumas = floatArrayOf(0f, 0.1f, 0.5f, 1f)
        val backdrops = intArrayOf(0x000000, 0x808080, 0xFFFFFF, 0xFF0000, 0x00FF00, 0xFFFF00, 0xF2EFE9)
        fun linear(hex: Int): FloatArray =
            floatArrayOf(
                GlassOptics.toLinear(((hex shr 16) and 0xFF) / 255f),
                GlassOptics.toLinear(((hex shr 8) and 0xFF) / 255f),
                GlassOptics.toLinear((hex and 0xFF) / 255f),
            )

        for (lightGlass in listOf(false, true)) {
            val palette = liquidGlassChromePalette(light = lightGlass)
            val activeBg = mapFabActiveBackground(palette, lightGlass = lightGlass)
            val contactTint = mapFabContactTint(lightGlass = lightGlass, active = true)
            assertEquals(Color.White, contactTint)
            val contactPeak = contactTint.copy(alpha = mapFabContactPeakAlpha(active = true))

            val surfaces = mutableListOf<Pair<String, Color>>()
            if (lightGlass) {
                surfaces += "pure white" to Color.White
                surfaces += "day surface" to Color(0xFFF6F8FB)
                surfaces += "light milk" to Color(0xFFE6E8EC)
                surfaces += "black" to Color.Black
            } else {
                surfaces += "egl02 max L #485C58" to Color(0xFF485C58)
                surfaces += "egl02 neutral #585856" to Color(0xFF585856)
                surfaces += "egl02 #55585F" to Color(0xFF55585F)
                surfaces += "egl02 #575859" to Color(0xFF575859)
                surfaces += "egl02 red #B10404" to Color(0xFFB10404)
                surfaces += "test backdrop #48484A" to Color(0xFF48484A)
                surfaces += "black" to Color.Black
            }

            // Live GL PILL interior surfaces (MapFab keeps GL press = 0).
            val out = FloatArray(3)
            for (t in steps) {
                for (d in steps) {
                    val m = GlassMaterial.of(GlassKind.PILL, GlassStyle.adjusted(lightGlass, 0.5f, t, d))
                    for (high in floatArrayOf(0f, GlassOptics.mostHighlight(m, 0f))) {
                        for (sweep in sweeps) {
                            for (hex in backdrops) {
                                val rgb = linear(hex)
                                val selfLm = GlassOptics.luma(rgb[0], rgb[1], rgb[2])
                                for (lm in localLumas + selfLm) {
                                    GlassOptics.interiorSrgb(rgb, lm, m, high, sweep, out)
                                    val c =
                                        Color(
                                            out[0].coerceIn(0f, 1f),
                                            out[1].coerceIn(0f, 1f),
                                            out[2].coerceIn(0f, 1f),
                                            1f,
                                        )
                                    surfaces += "GL(light=$lightGlass,t=$t,d=$d,bg=${hex.toString(16)})" to c
                                }
                            }
                        }
                    }
                }
            }

            // Frosted fallback veil surfaces over bright white across all slider extremes.
            for (f in steps) {
                for (t in steps) {
                    for (d in steps) {
                        val spec =
                            LiquidGlassTokens.specFor(
                                GlassKind.PILL,
                                opaqueBackdrop = false,
                                GlassStyle.adjusted(lightGlass, f, t, d),
                            )
                        for (y in steps) {
                            for (sheen in floatArrayOf(0f, 1f)) {
                                val veilOverWhite = spec.bodyAt(y, sheen).compositeOver(Color.White)
                                surfaces += "veil(light=$lightGlass,f=$f,t=$t,d=$d,y=$y,s=$sheen)" to veilOverWhite
                            }
                        }
                    }
                }
            }

            var worstPeak = Float.POSITIVE_INFINITY
            var worstDesc = ""
            for ((desc, glassSurface) in surfaces) {
                val rest = activeBg.compositeOver(glassSurface)
                val restRatio = chromeContrastRatio(Color.White, rest)
                assertTrue("Active rest contrast on $desc was $restRatio:1 (< 4.5)", restRatio >= 4.5f)
                val pressed = contactPeak.compositeOver(rest)
                val peakRatio = chromeContrastRatio(Color.White, pressed)
                if (peakRatio < worstPeak) {
                    worstPeak = peakRatio
                    worstDesc = "$desc -> $pressed"
                }
            }
            assertTrue(
                "Active press peak contrast for lightGlass=$lightGlass was $worstPeak:1 (< 3.2) on $worstDesc",
                worstPeak >= 3.2f,
            )
        }
    }

    @Test
    fun activeGlassFabRenderedPixelsClearContrastAndShowContactLiftOnBrightBackdrop() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        var glassLight by mutableStateOf(false)
        var appearance by mutableStateOf(GlassAppearance())
        var observedInk = Color.Unspecified

        host.get().setContent {
            GlassHost {
                CompositionLocalProvider(
                    LocalInspectionMode provides true,
                    LocalLiquidGlassEnabled provides true,
                    LocalGlassLight provides glassLight,
                    LocalGlassAppearance provides appearance,
                    LocalReducedMotion provides false,
                ) {
                    MaterialTheme(colorScheme = darkColorScheme()) {
                        Box(
                            modifier = Modifier.size(80.dp).background(Color.White),
                            contentAlignment = Alignment.Center,
                        ) {
                            MapFab(
                                description = "Active glass fab",
                                onClick = {},
                                active = true,
                                modifier = Modifier.testTag("active-glass-fab"),
                            ) {
                                observedInk = LocalContentColor.current
                                Box(Modifier.size(22.dp))
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val fabNode = ui.onNodeWithTag("active-glass-fab", useUnmergedTree = true)
        val brightExtreme = GlassAppearance(frost = 0f, tint = 0f, depth = 1f)
        for ((light, look) in
            listOf(
                false to GlassAppearance(),
                false to brightExtreme,
                true to GlassAppearance(),
                true to brightExtreme,
            )) {
            ui.mainClock.autoAdvance = true
            ui.runOnIdle {
                glassLight = light
                appearance = look
            }
            ui.waitForIdle()
            assertEquals(Color.White, observedInk)

            val restBmp = fabNode.captureToImage().asAndroidBitmap()
            val restCenterColor = Color(restBmp.getPixel(22, 22))
            val restRatio = chromeContrastRatio(Color.White, restCenterColor)
            assertTrue(
                "Rendered active rest center contrast (light=$light, look=$look) was $restRatio:1",
                restRatio >= 4.5f,
            )
            val restCenterLuma = lumaAt(restBmp, 22, 22)
            val restEdgeLuma = lumaAt(restBmp, 22, 4)

            ui.mainClock.autoAdvance = false
            fabNode.performTouchInput { down(Offset(22f, 22f)) }
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(16L)
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(200L)
            repeat(2) { flushPausedFrame() }

            val peakBmp = fabNode.captureToImage().asAndroidBitmap()
            var worstRatio = Float.POSITIVE_INFINITY
            var worstColor = Color.Transparent
            for (x in 20..24) {
                for (y in 20..24) {
                    val pxColor = Color(peakBmp.getPixel(x, y))
                    val ratio = chromeContrastRatio(Color.White, pxColor)
                    if (ratio < worstRatio) {
                        worstRatio = ratio
                        worstColor = pxColor
                    }
                }
            }
            assertTrue(
                "Rendered active press peak contrast (light=$light, look=$look) was $worstRatio:1 (< 3.2) on $worstColor",
                worstRatio >= 3.2f,
            )

            val centerLift = lumaAt(peakBmp, 22, 22) - restCenterLuma
            val edgeLift = lumaAt(peakBmp, 22, 4) - restEdgeLuma
            assertTrue(
                "Active press should keep a visible localized lift (light=$light, look=$look, +$centerLift)",
                centerLift >= 25,
            )
            assertTrue(
                "Active press lift should taper toward the rim (light=$light, $centerLift vs $edgeLift)",
                centerLift > edgeLift + 20,
            )

            fabNode.performTouchInput { up() }
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(1800L)
            repeat(2) { flushPausedFrame() }
            val settledBmp = fabNode.captureToImage().asAndroidBitmap()
            assertTrue(
                "Active press should return to rest after release (light=$light)",
                abs(lumaAt(settledBmp, 22, 22) - restCenterLuma) <= 2,
            )
        }
    }
}
