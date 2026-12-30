package app.omniroute.santiago.ui

import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.tracking.Follow
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import kotlin.math.abs
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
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
class MapSheetLayoutTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            Follow.stop(host.get().application)
            host.pause().stop().destroy()
        }
    }

    @Test
    fun mobileSheetFillsReservedBottomBarSpaceAndPreservesContentAndHeights() {
        val rootHeight = 800f
        val bottomReserve = 80f
        val available = rootHeight - bottomReserve
        val stops = SheetPositions(available = available, peek = 116f, middle = 0.5f, inset = 12f)
        val backdrop = Color.Magenta

        var fraction by mutableFloatStateOf(0.12f)
        var sheetBgArgb = 0
        var measuredContentHeight = -1

        host.get().setContent {
            SantiagoTheme("en", false) {
                sheetBgArgb = santiagoColors.sheetBg.toArgb()
                CompositionLocalProvider(LocalReducedMotion provides true) {
                    Box(Modifier.size(412.dp, rootHeight.dp).background(backdrop).testTag("sheet-root")) {
                        val target =
                            SheetTarget(
                                panel = Panel.Details,
                                fraction = fraction,
                                stops = stops,
                                side = 0.dp,
                                bottom = bottomReserve.dp,
                            )
                        MapSheet(target, onAdjust = {}) { _, modifier ->
                            Box(
                                modifier.testTag("sheet-content").onSizeChanged { measuredContentHeight = it.height },
                            )
                        }
                    }
                }
            }
        }

        fun verifyState(
            label: String,
            expectedHeight: Float,
            handleDesc: String,
            clearAboveY: Int,
            allowShadowAbove: Boolean = false,
        ) {
            ui.waitForIdle()

            val expectedTop = available - expectedHeight
            val expectedContentTop = expectedTop + 26f
            val expectedContentHeight = expectedHeight - 26f

            val handleBounds = ui.onNodeWithContentDescription(handleDesc).fetchSemanticsNode().boundsInRoot
            val contentBounds =
                ui.onNodeWithTag("sheet-content", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot

            assertEquals("$label handle top", expectedTop, handleBounds.top, 1f)
            assertEquals("$label content top", expectedContentTop, contentBounds.top, 1f)
            assertEquals("$label content bottom stays above bottom bar", available, contentBounds.bottom, 1f)
            assertEquals("$label measured content height", expectedContentHeight, measuredContentHeight.toFloat(), 1f)

            val bitmap = ui.onNodeWithTag("sheet-root").captureToImage().asAndroidBitmap()
            val x = bitmap.width / 2
            val insideSheetY = (expectedTop + 32f).toInt()
            val reserveMidY = (available + bottomReserve / 2f).toInt()
            val reserveBottomY = (rootHeight - 4f).toInt()

            val abovePixel = bitmap.getPixel(x, clearAboveY)
            if (allowShadowAbove) {
                // Close to the sheet's 11dp shadow, assert the pixel is clearly still backdrop and not sheetBg.
                assertTrue(
                    "$label above sheet ($clearAboveY) unexpectedly filled with sheetBg #${Integer.toHexString(abovePixel)}",
                    AndroidColor.red(abovePixel) - AndroidColor.green(abovePixel) > 100 &&
                        AndroidColor.blue(abovePixel) - AndroidColor.green(abovePixel) > 100,
                )
            } else {
                assertColorClose("$label above sheet ($clearAboveY)", backdrop.toArgb(), abovePixel)
            }
            assertColorClose("$label inside sheet ($insideSheetY)", sheetBgArgb, bitmap.getPixel(x, insideSheetY))
            assertColorClose(
                "$label reserved bottom bar mid ($reserveMidY)",
                sheetBgArgb,
                bitmap.getPixel(x, reserveMidY),
            )
            assertColorClose(
                "$label reserved bottom bar edge ($reserveBottomY)",
                sheetBgArgb,
                bitmap.getPixel(x, reserveBottomY),
            )
        }

        verifyState(
            label = "collapsed",
            expectedHeight = stops.height(0.12f),
            handleDesc = "Expand",
            clearAboveY = 540,
        )

        ui.runOnIdle { fraction = 0.97f }
        verifyState(
            label = "expanded",
            expectedHeight = stops.height(0.97f),
            handleDesc = "Collapse",
            clearAboveY = 2,
            allowShadowAbove = true,
        )
    }

    @Test
    fun darkSheetDraggingKeepsBottomFillerAnchoredWithoutGap() {
        val rootHeight = 800f
        val bottomReserve = 126f // 78dp floating bar + 48dp safe area
        val available = rootHeight - bottomReserve
        val stops = SheetPositions(available = available, peek = 116f, middle = 0.5f, inset = 74f)
        val backdrop = Color.Magenta

        var fraction by mutableFloatStateOf(0.5f)
        var darkSheetBg = 0

        host.get().setContent {
            SantiagoTheme("en", true) {
                darkSheetBg = santiagoColors.sheetBg.toArgb()
                CompositionLocalProvider(LocalReducedMotion provides true) {
                    Box(Modifier.size(412.dp, rootHeight.dp).background(backdrop).testTag("sheet-root")) {
                        val target =
                            SheetTarget(
                                panel = Panel.FollowRide,
                                fraction = fraction,
                                stops = stops,
                                side = 0.dp,
                                bottom = bottomReserve.dp,
                            )
                        MapSheet(target, onAdjust = { fraction = it }) { _, modifier ->
                            Box(modifier.testTag("sheet-content"))
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        fun assertAnchoredToBottom(label: String) {
            val contentBounds =
                ui.onNodeWithTag("sheet-content", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            val surfaceBounds =
                ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            assertEquals("$label content bottom stays above bottom reserve", available, contentBounds.bottom, 1f)
            assertEquals("$label sheet surface reaches viewport bottom", rootHeight, surfaceBounds.bottom, 1f)

            val bitmap = ui.onNodeWithTag("sheet-root").captureToImage().asAndroidBitmap()
            val x = bitmap.width / 2
            assertColorClose("$label above sheet", backdrop.toArgb(), bitmap.getPixel(x, 8))
            assertColorClose("$label bar zone mid", darkSheetBg, bitmap.getPixel(x, (available + 39f).toInt()))
            assertColorClose("$label safe area bottom", darkSheetBg, bitmap.getPixel(x, (rootHeight - 6f).toInt()))
        }

        assertAnchoredToBottom("mid")

        // Active drag upward (held mid-drag, not released)
        val handle = ui.onNodeWithContentDescription("Collapse")
        handle.performTouchInput {
            down(center)
            moveBy(Offset(0f, -120f))
        }
        ui.waitForIdle()
        assertAnchoredToBottom("dragging-up")

        // Active drag downward past low detent (elastic overscroll, still held)
        handle.performTouchInput {
            moveBy(Offset(0f, 380f))
        }
        ui.waitForIdle()
        assertAnchoredToBottom("dragging-down-elastic")

        handle.performTouchInput { up() }
        ui.waitForIdle()
        assertAnchoredToBottom("settled-compact")
    }

    @Test
    fun followSheetWithFloatingBarAndSafeAreaCoversGapInDarkAndLightThemes() {
        for (dark in listOf(true, false)) {
            val themeLabel = if (dark) "dark" else "light"
            val activity = host.get()
            activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
            val model = Planner(activity.application)
            model.ready = true
            model.settings.completeIntro()
            model.settings.chooseTheme(themeLabel)
            model.settings.update(model.settings.prefs.copy(alternativeSettings = true))

            val nowS = (System.currentTimeMillis() / 1_000L).toInt()
            val walk =
                Walk.newBuilder()
                    .setKind(WalkKind.WALK_KIND_ACCESS)
                    .setDep(nowS)
                    .setArr(nowS + 180)
                    .setDurationS(180)
                    .setDistanceM(61)
                    .setFrom(WalkPoint.newBuilder().setName("Your location").setPos(coord(47.404, 8.579)))
                    .setTo(WalkPoint.newBuilder().setName("Zürich, Schwamendingerplatz").setPos(coord(47.405, 8.580)))
                    .addSteps(
                        WalkStep.newBuilder()
                            .setKind(WalkStepKind.WALK_STEP_KIND_WALK)
                            .setText("Turn sharp left and walk 9 m along the platform"),
                    )
                    .build()
            val ride =
                RideLeg.newBuilder()
                    .setLine(Line.newBuilder().setName("7").setCategory("T").setMode(Mode.MODE_TRAM))
                    .setHeadsign("Wollishofen")
                    .setFrom(
                        StopCall.newBuilder()
                            .setDep(nowS + 300)
                            .setQuay(Quay.newBuilder().setStationName("Zürich, Schwamendingerplatz")),
                    )
                    .setTo(
                        StopCall.newBuilder().setArr(nowS + 900).setQuay(Quay.newBuilder().setStationName("Zürich HB")),
                    )
                    .build()
            val journey =
                Journey.newBuilder()
                    .setId("follow-gap-test-$themeLabel")
                    .setDep(nowS)
                    .setArr(nowS + 900)
                    .addLegs(Leg.newBuilder().setWalk(walk))
                    .addLegs(Leg.newBuilder().setRide(ride))
                    .build()

            Follow.preferences(
                tripNotice = false,
                alightBuzz = false,
                autoSpeed = false,
                context = activity.application,
            )
            Follow.start(activity.application, journey, "Your location", "Zürich HB")
            model.push(Panel.FollowRide)
            model.sheetFraction = 0.5f

            WindowCompat.setDecorFitsSystemWindows(activity.window, false)
            var sheetBgArgb = 0
            var expectedBarBgArgb = 0
            activity.setContent {
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark) {
                        sheetBgArgb = santiagoColors.sheetBg.toArgb()
                        expectedBarBgArgb =
                            mapBarSurfaceStyle(chromePalette(), overSheet = true).containerColor.toArgb()
                        CompositionLocalProvider(LocalReducedMotion provides true) {
                            Santiago(model, dark)
                        }
                    }
                }
            }
            ui.waitForIdle()

            // Simulate a 48dp bottom navigation bar inset (mdpi: 1dp = 1px)
            val insets =
                WindowInsetsCompat.Builder()
                    .setInsets(WindowInsetsCompat.Type.navigationBars(), Insets.of(0, 0, 0, 48))
                    .build()
            ViewCompat.dispatchApplyWindowInsets(activity.window.decorView, insets)
            ui.waitForIdle()

            ui.onNodeWithContentDescription("Stop guidance").assertIsDisplayed()
            ui.onNodeWithContentDescription("AR camera").assertIsDisplayed()
            ui.onNodeWithText("Details").assertIsDisplayed()

            val stopBounds = ui.onNodeWithContentDescription("Stop guidance").fetchSemanticsNode().boundsInRoot
            val arBounds = ui.onNodeWithContentDescription("AR camera").fetchSemanticsNode().boundsInRoot
            val detailsBounds = ui.onNodeWithText("Details").fetchSemanticsNode().boundsInRoot
            val barBounds = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            val sheetBounds =
                ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot

            assertTrue(
                "$themeLabel: Stop (${stopBounds.bottom}) must clear bar top (${barBounds.top})",
                stopBounds.bottom <= barBounds.top,
            )
            assertTrue(
                "$themeLabel: AR (${arBounds.bottom}) must clear bar top (${barBounds.top})",
                arBounds.bottom <= barBounds.top,
            )
            assertTrue(
                "$themeLabel: Details (${detailsBounds.bottom}) must clear bar top (${barBounds.top})",
                detailsBounds.bottom <= barBounds.top,
            )
            assertEquals(
                "$themeLabel: sheet surface must extend through bar and 48dp nav safe area to viewport bottom",
                892f,
                sheetBounds.bottom,
                1f,
            )

            val bitmap = ui.onRoot().captureToImage().asAndroidBitmap()
            val sideX = 12
            val barMidY = ((barBounds.top + barBounds.bottom) / 2f).toInt()
            val gapY = ((detailsBounds.bottom + barBounds.top) / 2f).toInt()
            val belowBarY = (barBounds.bottom + 4f).toInt()
            val safeAreaY = bitmap.height - 12

            assertColorClose("$themeLabel gap below Stop/AR/Details", sheetBgArgb, bitmap.getPixel(sideX, gapY))
            assertColorClose("$themeLabel left of floating bar", sheetBgArgb, bitmap.getPixel(sideX, barMidY))
            assertColorClose(
                "$themeLabel right of floating bar",
                sheetBgArgb,
                bitmap.getPixel(bitmap.width - sideX, barMidY),
            )
            assertColorClose("$themeLabel below floating bar margin", sheetBgArgb, bitmap.getPixel(sideX, belowBarY))
            assertColorClose("$themeLabel bottom safe area", sheetBgArgb, bitmap.getPixel(bitmap.width / 2, safeAreaY))
            if (!dark) {
                // Directly under the floating bar, the elevated shadow should visibly darken the white sheet filler
                val underBarShadow = bitmap.getPixel(bitmap.width / 2, belowBarY)
                assertTrue(
                    "light mode floating bar shadow (#${Integer.toHexString(underBarShadow)}) should darken sheet filler",
                    AndroidColor.red(underBarShadow) < AndroidColor.red(sheetBgArgb) - 8,
                )
            }

            // Floating bar surface must contrast clearly against the extended sheet filler
            val barSampleX = (barBounds.left + 16f).toInt()
            val barPixel = bitmap.getPixel(barSampleX, barMidY)
            assertColorClose("$themeLabel floating bar surface", expectedBarBgArgb, barPixel, tolerance = 10)
            assertTrue(
                "$themeLabel floating bar (#${Integer.toHexString(barPixel)}) must visually contrast with sheet (#${Integer.toHexString(sheetBgArgb)})",
                colorDelta(barPixel, sheetBgArgb) >= 12,
            )

            Follow.stop(activity.application)
            model.home()
        }
    }

    @Test
    @Config(sdk = [35], qualifiers = "w840dp-h760dp-mdpi")
    fun wideSideSheetKeepsDesktopLayoutAndBarStyleContracts() {
        val rootHeight = 760f
        val stops = SheetPositions(available = rootHeight, peek = 116f, middle = 0.5f, inset = 12f)
        host.get().setContent {
            SantiagoTheme("en", true) {
                CompositionLocalProvider(LocalReducedMotion provides true) {
                    Box(Modifier.size(840.dp, rootHeight.dp).testTag("wide-root")) {
                        val target =
                            SheetTarget(
                                panel = Panel.FollowRide,
                                fraction = 0.5f,
                                stops = stops,
                                side = 420.dp,
                                bottom = 0.dp,
                            )
                        MapSheet(target, onAdjust = {}) { _, modifier ->
                            Box(modifier.testTag("wide-content"))
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val surfaceBounds =
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val contentBounds = ui.onNodeWithTag("wide-content", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertEquals(420f, surfaceBounds.width, 1f)
        assertEquals(rootHeight, contentBounds.bottom, 1f)
        ui.onNodeWithTag(SHEET_BOTTOM_FILLER_TAG, useUnmergedTree = true).assertDoesNotExist()

        // Verify bar surface token contracts for light & dark themes (overSheet vs overMap)
        for (dark in listOf(true, false)) {
            val palette = if (dark) DarkSantiagoColors else LightSantiagoColors
            var overMap: MapBarSurfaceStyle? = null
            var overSheet: MapBarSurfaceStyle? = null
            host.get().setContent {
                SantiagoTheme("en", dark) {
                    val cp = chromePalette()
                    overMap = mapBarSurfaceStyle(cp, overSheet = false)
                    overSheet = mapBarSurfaceStyle(cp, overSheet = true)
                }
            }
            ui.waitForIdle()
            val mapStyle = overMap!!
            val sheetStyle = overSheet!!
            assertNotEquals(
                "overSheet bar must differ from sheetBg (dark=$dark)",
                palette.sheetBg,
                sheetStyle.containerColor,
            )
            assertNotEquals(
                "overSheet cursor must differ from bar container (dark=$dark)",
                sheetStyle.containerColor,
                sheetStyle.cursorColor,
            )
            assertTrue(
                "overSheet border must be crisper than default (dark=$dark)",
                sheetStyle.borderWidth > mapStyle.borderWidth,
            )
            assertTrue(
                "overSheet shadow must be stronger than default (dark=$dark)",
                sheetStyle.shadowElevation > mapStyle.shadowElevation,
            )
            assertTrue(
                "overSheet container must contrast with sheetBg (dark=$dark)",
                colorDelta(sheetStyle.containerColor.toArgb(), palette.sheetBg.toArgb()) >= 12,
            )
        }
    }

    private fun colorDelta(a: Int, b: Int): Int =
        maxOf(
            abs(AndroidColor.red(a) - AndroidColor.red(b)),
            abs(AndroidColor.green(a) - AndroidColor.green(b)),
            abs(AndroidColor.blue(a) - AndroidColor.blue(b)),
        )

    private fun assertColorClose(label: String, expected: Int, actual: Int, tolerance: Int = 6) {
        val dr = abs(AndroidColor.red(expected) - AndroidColor.red(actual))
        val dg = abs(AndroidColor.green(expected) - AndroidColor.green(actual))
        val db = abs(AndroidColor.blue(expected) - AndroidColor.blue(actual))
        assertTrue(
            "$label expected #${Integer.toHexString(expected)} but got #${Integer.toHexString(actual)}",
            dr <= tolerance && dg <= tolerance && db <= tolerance,
        )
    }
}
