package app.omniroute.santiago.terrain

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.MapSystemBars
import app.omniroute.santiago.ui.SantiagoTheme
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class TerrainControlsTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val defaultCamera =
        TerrainCamera(
            targetX = 0.0,
            targetY = 0.0,
            targetZ = 540.0,
            zoom = 13.0,
            pitchDeg = 55.0,
            bearingDeg = 35.0,
        )

    private val defaultCredit = "© swisstopo · © Mapterhorn (swissALTI3D)"

    private fun sampleReadout(
        satellite: Boolean = false,
        routeStats: RouteStats? = null,
        userMetres: Double? = null,
        statusText: String? = null,
        canRetry: Boolean = false,
    ) =
        TerrainReadoutState(
            groundMetres = 540.0,
            userMetres = userMetres,
            scaleBar = ScaleBar(metres = 200.0, widthDp = 64.0, label = "200 m"),
            routeStats = routeStats,
            statusText = statusText,
            canRetry = canRetry,
            satellite = satellite,
            attribution = defaultCredit,
        )

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun cameraMotionPlansShortFluidGlidesWithShortestBearingAndReducedMotion() {
        // Monotonic easing with zero overshoot
        assertEquals(0.0, TerrainCameraMotion.ease(0.0), 1e-9)
        assertEquals(1.0, TerrainCameraMotion.ease(1.0), 1e-9)
        var prev = -1.0
        for (i in 0..20) {
            val e = TerrainCameraMotion.ease(i / 20.0)
            assertTrue("ease out of [0,1]: $e", e in 0.0..1.0)
            assertTrue("ease not monotonic at $i: $prev -> $e", e >= prev)
            prev = e
        }

        // Shortest-angle wrap across north
        assertEquals(10.0, TerrainCameraMotion.shortestBearingDelta(350.0, 0.0), 1e-6)
        assertEquals(-20.0, TerrainCameraMotion.shortestBearingDelta(10.0, 350.0), 1e-6)
        val nearNorth = defaultCamera.copy(bearingDeg = 350.0)
        val resetNorth = TerrainCameraMotion.plan(nearNorth, nearNorth.copy(bearingDeg = 0.0))
        assertFalse(resetNorth.isInstant)
        assertTrue(resetNorth.durationMs in TerrainCameraMotion.MIN_DURATION_MS..TerrainCameraMotion.MAX_DURATION_MS)
        val mid = resetNorth.at(0.5)
        assertTrue("expected shortest arc through 350..360, got ${mid.bearingDeg}", mid.bearingDeg in 350.0..360.0)
        assertEquals(0.0, resetNorth.atElapsedMs(resetNorth.durationMs.toDouble()).bearingDeg, 1e-6)
        assertTrue(resetNorth.isDone(resetNorth.durationMs.toDouble()))

        // Reduced motion snaps immediately in 0 ms
        val reduced = TerrainCameraMotion.plan(defaultCamera, defaultCamera.zoomBy(1.0), reducedMotion = true)
        assertTrue(reduced.isInstant)
        assertEquals(0, reduced.durationMs)
        assertEquals(14.0, reduced.to.zoom, 1e-6)

        // Negligible delta skips animation loop altogether
        val noop = TerrainCameraMotion.plan(defaultCamera, defaultCamera)
        assertTrue(noop.isInstant)
        assertEquals(0, noop.durationMs)

        // Non-bearing zoom/tilt glide preserves live bearing (e.g. while orbiting) and chains targets
        val zoomGlide =
            TerrainCameraMotion.plan(
                from = defaultCamera,
                to = defaultCamera.zoomBy(1.0),
                reducedMotion = false,
                animatesBearing = false,
            )
        assertEquals(defaultCamera.bearingDeg, zoomGlide.at(0.5).bearingDeg, 1e-6)
        val orbitedMid = defaultCamera.copy(zoom = 13.4, bearingDeg = 82.0)
        val chainedBase = TerrainCameraMotion.baseCamera(orbitedMid, zoomGlide)
        assertEquals(14.0, chainedBase.zoom, 1e-6)
        assertEquals(82.0, chainedBase.bearingDeg, 1e-6)

        // Responsive rail layout picks SingleColumn in portrait and TwoColumn in tight landscape height
        assertEquals(
            TerrainRailLayout.SingleColumn,
            terrainRailLayout(
                availableHeight = 760.dp,
                hasUserLocation = true,
                hasRoute = true,
                showQuickStopOrbit = false,
            ),
        )
        assertEquals(
            TerrainRailLayout.TwoColumn,
            terrainRailLayout(
                availableHeight = 320.dp,
                hasUserLocation = false,
                hasRoute = false,
                showQuickStopOrbit = false,
            ),
        )
    }

    @Test
    fun collapsedOverlayHidesRareControlsAndExcessiveTelemetryWhileKeepingAttributionVisible() {
        var satellite by mutableStateOf(false)
        var backClicks = 0
        var northClicks = 0
        var zoomInClicks = 0
        var zoomOutClicks = 0

        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                Box(Modifier.fillMaxSize()) {
                    MapSystemBars()
                    TerrainControlsOverlay(
                        camera = defaultCamera,
                        satellite = satellite,
                        orbit = false,
                        hasRoute = false,
                        hasUserLocation = false,
                        readout = sampleReadout(satellite = satellite),
                        controlsExpanded = false,
                        onControlsExpandedChange = {},
                        detailsExpanded = false,
                        onDetailsExpandedChange = {},
                        onBack = { backClicks++ },
                        onResetNorth = { northClicks++ },
                        onZoomIn = { zoomInClicks++ },
                        onZoomOut = { zoomOutClicks++ },
                        onTiltMore = {},
                        onTiltLess = {},
                        onTurnLeft = {},
                        onTurnRight = {},
                        onToggleOrbit = {},
                        onFitRoute = {},
                        onCenterOnUser = {},
                        onToggleSatellite = { satellite = !satellite },
                        onRetry = {},
                    )
                }
            }
        }
        ui.waitForIdle()

        // Primary controls + compact readout + attribution are visible
        ui.onNodeWithText("Back to map").assertIsDisplayed().performClick()
        assertEquals(1, backClicks)

        val compass = ui.onNodeWithContentDescription("Turn to north").assertIsDisplayed()
        assertEquals("35° NE", compass.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        compass.performClick()
        assertEquals(1, northClicks)

        ui.onNodeWithContentDescription("Zoom in").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Zoom out").assertIsDisplayed().performClick()
        assertEquals(1, zoomInClicks)
        assertEquals(1, zoomOutClicks)

        ui.onNodeWithContentDescription("Show satellite images").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Show the map").assertIsDisplayed().assertIsSelected()

        val more = ui.onNodeWithContentDescription("More").assertIsDisplayed()
        assertEquals("Collapsed", more.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))

        // Compact bottom readout & attribution are visible without dumping excessive telemetry
        ui.onNodeWithText("200 m").assertIsDisplayed()
        ui.onNodeWithText("540 m").assertIsDisplayed()
        ui.onNodeWithText(defaultCredit).assertIsDisplayed()
        ui.onNodeWithText("Ground at centre: 540 m").assertDoesNotExist()
        ui.onNodeWithText("National map").assertDoesNotExist()

        // Rare 3D camera controls stay tucked inside the expandable group
        ui.onNodeWithContentDescription("Tilt more").assertDoesNotExist()
        ui.onNodeWithContentDescription("Tilt less").assertDoesNotExist()
        ui.onNodeWithContentDescription("Turn left").assertDoesNotExist()
        ui.onNodeWithContentDescription("Turn right").assertDoesNotExist()
        ui.onNodeWithText("Orbit").assertDoesNotExist()
    }

    @Test
    fun expandableCameraControlsAndQuickStopOrbitWorkWithCleanSemantics() {
        var controlsExpanded by mutableStateOf(false)
        var orbit by mutableStateOf(false)
        var tiltMore = 0
        var tiltLess = 0
        var turnLeft = 0
        var turnRight = 0
        var fitClicks = 0
        var locateClicks = 0

        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                TerrainControlsOverlay(
                    camera = defaultCamera,
                    satellite = false,
                    orbit = orbit,
                    hasRoute = true,
                    hasUserLocation = true,
                    readout = sampleReadout(),
                    controlsExpanded = controlsExpanded,
                    onControlsExpandedChange = { controlsExpanded = it },
                    detailsExpanded = false,
                    onDetailsExpandedChange = {},
                    onBack = {},
                    onResetNorth = {},
                    onZoomIn = {},
                    onZoomOut = {},
                    onTiltMore = { tiltMore++ },
                    onTiltLess = { tiltLess++ },
                    onTurnLeft = { turnLeft++ },
                    onTurnRight = { turnRight++ },
                    onToggleOrbit = { orbit = !orbit },
                    onFitRoute = { fitClicks++ },
                    onCenterOnUser = { locateClicks++ },
                    onToggleSatellite = {},
                    onRetry = {},
                )
            }
        }
        ui.waitForIdle()

        // Optional location & fit-route controls work directly from the rail
        ui.onNodeWithContentDescription("Show my position").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Show the whole route").assertIsDisplayed().performClick()
        assertEquals(1, locateClicks)
        assertEquals(1, fitClicks)

        // While collapsed, no ghost clickable accessibility nodes leak from the popover
        val collapsedClickables =
            ui.onAllNodes(
                    hasClickAction() and
                        SemanticsMatcher("visible to accessibility") {
                            SemanticsProperties.HideFromAccessibility !in it.config
                        },
                )
                .fetchSemanticsNodes()
        // Back + Compass + ZoomIn + ZoomOut + Layers + Locate + Fit + More + Compact readout toggle = 9
        assertEquals(9, collapsedClickables.size)

        // Open expandable camera controls group
        ui.onNodeWithContentDescription("More").performClick()
        assertEquals(
            "Expanded",
            ui.onNodeWithContentDescription("More")
                .fetchSemanticsNode()
                .config
                .getOrNull(SemanticsProperties.StateDescription),
        )
        ui.onNodeWithContentDescription("Tilt less").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Tilt more").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Turn left").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Turn right").assertIsDisplayed().performClick()
        assertEquals(1, tiltLess)
        assertEquals(1, tiltMore)
        assertEquals(1, turnLeft)
        assertEquals(1, turnRight)

        // Starting Orbit closes the group and reveals the active quick-stop orbit FAB
        ui.onNodeWithText("Orbit").assertIsDisplayed().performClick()
        assertTrue(orbit)
        assertFalse(controlsExpanded)
        ui.onNodeWithContentDescription("Stop orbiting").assertIsDisplayed().assertIsSelected().performClick()
        assertFalse(orbit)
        ui.onNodeWithContentDescription("Stop orbiting").assertDoesNotExist()
    }

    @Test
    fun readoutPillExpandsFullRouteAndPositionDetailsAndStatusRetryWorks() {
        var detailsExpanded by mutableStateOf(false)
        var retryClicks = 0
        val stats =
            RouteStats(
                metres = 4200.0,
                minM = 510.0,
                maxM = 680.0,
                ascentM = 170.0,
                descentM = 45.0,
                approximate = false,
                demZoom = 12,
            )

        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                TerrainControlsOverlay(
                    camera = defaultCamera.copy(bearingDeg = 45.0),
                    satellite = true,
                    orbit = false,
                    hasRoute = true,
                    hasUserLocation = true,
                    readout =
                        sampleReadout(
                            satellite = true,
                            routeStats = stats,
                            userMetres = 545.0,
                            statusText = "Some tiles could not be loaded.",
                            canRetry = true,
                        ),
                    controlsExpanded = false,
                    onControlsExpandedChange = {},
                    detailsExpanded = detailsExpanded,
                    onDetailsExpandedChange = { detailsExpanded = it },
                    onBack = {},
                    onResetNorth = {},
                    onZoomIn = {},
                    onZoomOut = {},
                    onTiltMore = {},
                    onTiltLess = {},
                    onTurnLeft = {},
                    onTurnRight = {},
                    onToggleOrbit = {},
                    onFitRoute = {},
                    onCenterOnUser = {},
                    onToggleSatellite = {},
                    onRetry = { retryClicks++ },
                )
            }
        }
        ui.waitForIdle()

        // Status banner carries polite live region and Retry action
        val statusNode = ui.onNodeWithText("Some tiles could not be loaded.").assertIsDisplayed()
        assertEquals(
            LiveRegionMode.Polite,
            statusNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.LiveRegion),
        )
        ui.onNodeWithText("Retry").assertIsDisplayed().performClick()
        assertEquals(1, retryClicks)

        // Attribution visible before expanding
        ui.onNodeWithText(defaultCredit).assertIsDisplayed()
        ui.onNodeWithText("4.2 km").assertIsDisplayed()

        // Expand full details card
        ui.onNodeWithText("200 m").performClick()
        ui.onNodeWithText("Ground at centre: 540 m").assertIsDisplayed()
        ui.onNodeWithText("Your position: 545 m").assertIsDisplayed()
        ui.onNodeWithText("Tilt 55° · Heading 45° NE").assertIsDisplayed()
        ui.onNodeWithText("Route: 4.2 km").assertIsDisplayed()
        ui.onNodeWithText("↑ 170 m  ↓ 45 m").assertIsDisplayed()
        ui.onNodeWithText("Lowest 510 m · Highest 680 m").assertIsDisplayed()
        ui.onNodeWithText("SWISSIMAGE aerial images").assertIsDisplayed()
        ui.onNodeWithText(defaultCredit).assertIsDisplayed()
    }

    @Test
    fun darkModeAndReducedMotionSnapPanelsCleanly() {
        var controlsExpanded by mutableStateOf(false)
        var detailsExpanded by mutableStateOf(false)
        var tiltClicks = 0

        host.get().setContent {
            SantiagoTheme("en", dark = true) {
                CompositionLocalProvider(LocalReducedMotion provides true) {
                    Box(Modifier.fillMaxSize()) {
                        MapSystemBars()
                        TerrainControlsOverlay(
                            camera = defaultCamera,
                            satellite = false,
                            orbit = false,
                            hasRoute = false,
                            hasUserLocation = false,
                            readout = sampleReadout(),
                            controlsExpanded = controlsExpanded,
                            onControlsExpandedChange = { controlsExpanded = it },
                            detailsExpanded = detailsExpanded,
                            onDetailsExpandedChange = { detailsExpanded = it },
                            onBack = {},
                            onResetNorth = {},
                            onZoomIn = {},
                            onZoomOut = {},
                            onTiltMore = { tiltClicks++ },
                            onTiltLess = {},
                            onTurnLeft = {},
                            onTurnRight = {},
                            onToggleOrbit = {},
                            onFitRoute = {},
                            onCenterOnUser = {},
                            onToggleSatellite = {},
                            onRetry = {},
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithContentDescription("Tilt more").assertIsDisplayed().performClick()
        assertEquals(1, tiltClicks)
        ui.onNodeWithText("200 m").performClick()
        ui.onNodeWithText("Ground at centre: 540 m").assertIsDisplayed()
        ui.onNodeWithText(defaultCredit).assertIsDisplayed()
    }

    @Test
    fun compactLandscapeHighFontScaleAndRtlKeepAllControlsInBoundsAndReachable() {
        var controlsExpanded by mutableStateOf(false)
        var orbitClicks = 0

        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                CompositionLocalProvider(
                    LocalDensity provides Density(density = 1f, fontScale = 2.0f),
                    LocalLayoutDirection provides LayoutDirection.Rtl,
                ) {
                    Box(Modifier.size(width = 360.dp, height = 320.dp)) {
                        TerrainControlsOverlay(
                            camera = defaultCamera,
                            satellite = false,
                            orbit = false,
                            hasRoute = true,
                            hasUserLocation = true,
                            readout = sampleReadout(),
                            controlsExpanded = controlsExpanded,
                            onControlsExpandedChange = { controlsExpanded = it },
                            detailsExpanded = false,
                            onDetailsExpandedChange = {},
                            onBack = {},
                            onResetNorth = {},
                            onZoomIn = {},
                            onZoomOut = {},
                            onTiltMore = {},
                            onTiltLess = {},
                            onTurnLeft = {},
                            onTurnRight = {},
                            onToggleOrbit = { orbitClicks++ },
                            onFitRoute = {},
                            onCenterOnUser = {},
                            onToggleSatellite = {},
                            onRetry = {},
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        val backNode = ui.onNodeWithText("Back to map").assertIsDisplayed().fetchSemanticsNode()
        val creditNode = ui.onNodeWithText(defaultCredit).assertIsDisplayed().fetchSemanticsNode()
        assertTrue(backNode.boundsInRoot.right <= 361f && backNode.boundsInRoot.bottom <= 321f)
        assertTrue(creditNode.boundsInRoot.bottom <= 321f)

        for (desc in
            listOf(
                "Turn to north",
                "Zoom in",
                "Zoom out",
                "Show satellite images",
                "Show my position",
                "Show the whole route",
                "More",
            )) {
            val bounds = ui.onNodeWithContentDescription(desc).assertIsDisplayed().fetchSemanticsNode().boundsInRoot
            assertTrue("$desc exceeded width: $bounds", bounds.left >= -1f && bounds.right <= 361f)
            assertTrue("$desc exceeded height: $bounds", bounds.top >= -1f && bounds.bottom <= 321f)
        }

        // Open More and verify all rare controls remain reachable without overlapping the Back pill
        ui.onNodeWithContentDescription("More").performClick()
        val tiltLessNode = ui.onNodeWithContentDescription("Tilt less").performScrollTo().assertIsDisplayed()
        assertTrue(
            "Popover overlapped Back pill: tiltLess.top=${tiltLessNode.fetchSemanticsNode().boundsInRoot.top} < back.bottom=${backNode.boundsInRoot.bottom}",
            tiltLessNode.fetchSemanticsNode().boundsInRoot.top >= backNode.boundsInRoot.bottom - 1f,
        )
        ui.onNodeWithContentDescription("Tilt more").performScrollTo().assertIsDisplayed()
        ui.onNodeWithContentDescription("Turn left").performScrollTo().assertIsDisplayed()
        ui.onNodeWithContentDescription("Turn right").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Orbit").performScrollTo().assertIsDisplayed().performClick()
        assertEquals(1, orbitClicks)
    }
}
