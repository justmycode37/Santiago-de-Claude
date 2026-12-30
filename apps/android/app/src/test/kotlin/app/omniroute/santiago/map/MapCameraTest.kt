package app.omniroute.santiago.map

import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Place
import kante.v1.Trip
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.min
import kotlin.math.tan
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MapCameraTest {
    private fun mercatorY(lat: Double): Double =
        (180.0 - Math.toDegrees(ln(tan(Math.PI / 4.0 + Math.toRadians(lat) / 2.0)))) / 360.0

    @Test
    fun narrowResultsViewportClearsPlannerPinHeadAndAttributionChip() {
        // 1080x1920 @ 3x (360x640 dp): 24dp status + 142dp expanded planner + 18dp = 184dp top,
        // 296dp half sheet + 24dp nav = 320dp bottom (504dp = 78.75% of viewport height).
        val width = 1080
        val height = 1920
        val density = 3f
        val top = 184f
        val bottom = 320f

        val insets = cameraInsets(width, height, density, top, bottom, controlsAtEnd = true)

        assertArrayEquals(intArrayOf(96, 660, 252, 1044), insets)
        // Pin tip at head leaves full 36dp above it so a 34dp pin head clears the expanded planner.
        val headDp = insets[1] / density
        assertTrue("head margin should clear 34dp pin head", headDp - top >= FIT_MIN_MARGIN_TOP)
        // Endpoint tip at height - foot clears the 24dp single-line attribution chip above the sheet.
        val footDp = insets[3] / density
        assertTrue("bottom margin should clear 24dp attribution chip", footDp - bottom >= FIT_MIN_MARGIN_BOTTOM)
        // Useful vertical route span remains so Bern -> Zurich fits above MIN_CAMERA_ZOOM (6.0).
        val freeHeightDp = (height - insets[1] - insets[3]) / density
        val freeWidthDp = (width - insets[0] - insets[2]) / density
        assertTrue("vertical span should remain useful", freeHeightDp >= FIT_MIN_VERTICAL_SPAN)

        val dLon = (8.5402 - 7.4391) / 360.0
        val dMercY = mercatorY(46.9488) - mercatorY(47.435)
        val fitZoom = min(ln(freeWidthDp / (512.0 * dLon)) / ln(2.0), ln(freeHeightDp / (512.0 * dMercY)) / ln(2.0))
        assertTrue("Bern -> Zurich fit zoom ($fitZoom) should stay above MIN_CAMERA_ZOOM", fitZoom > MIN_CAMERA_ZOOM)
    }

    @Test
    fun accessibilitySizeCreditsStayBelowTheBernPinOnANarrowPhone() {
        val insets = cameraInsets(1080, 1920, 3f, 228f, 264f, controlsAtEnd = true, creditHeightPx = 98)
        assertTrue(insets[1] >= (228 + 36) * 3)
        assertTrue(insets[3] >= 264 * 3 + 98 + 18)
        assertTrue(1920 - insets[1] - insets[3] >= 68 * 3)
    }

    @Test
    fun compactHeightWithThreeButtonNavOrDisplayCutoutStillProtectsEndpoints() {
        val density = 3f
        // 3-button nav (48dp) pushes bottomInset to 332dp; display cutout pushes topInset to 196dp.
        for ((top, bottom) in listOf(184f to 332f, 196f to 320f)) {
            val insets = cameraInsets(1080, 1920, density, top, bottom, controlsAtEnd = true)
            val headDp = insets[1] / density
            val footDp = insets[3] / density
            val freeHeightDp = (1920 - insets[1] - insets[3]) / density
            // Card bottom is 6dp above topInset; pin head is 34dp tall.
            assertTrue("pin head should clear planner card", headDp - (top - 6f) >= 34f)
            // Attribution chip is 24dp tall above bottomInset.
            assertTrue("endpoint should clear 24dp attribution chip", footDp - bottom >= 24f)
            assertTrue("vertical span should not collapse", freeHeightDp >= FIT_MIN_VERTICAL_SPAN - 0.5f)
        }
    }

    @Test
    fun insetsTransitionContinuouslyWithoutCliffAcrossSeventyEightPercentBoundary() {
        val density = 3f
        val height = 1920
        val top = 184f
        var prev = cameraInsets(1080, height, density, top, 280f, controlsAtEnd = true)
        for (bottomDp in 281..390) {
            val curr = cameraInsets(1080, height, density, top, bottomDp.toFloat(), controlsAtEnd = true)
            assertTrue("top inset jumped at bottom=$bottomDp: ${prev[1]} -> ${curr[1]}", abs(curr[1] - prev[1]) <= 6)
            assertTrue("bottom inset jumped at bottom=$bottomDp: ${prev[3]} -> ${curr[3]}", abs(curr[3] - prev[3]) <= 6)
            assertTrue(
                "total vertical inset regressed at bottom=$bottomDp",
                curr[1] + curr[3] >= prev[1] + prev[3] - 1,
            )
            val panels = (top + bottomDp) * density
            val tightCap = height - FIT_MIN_VERTICAL_SPAN * density
            if (panels <= tightCap) {
                assertTrue("point pushed behind top panel at bottom=$bottomDp", curr[1] >= (top * density).toInt())
                assertTrue("point pushed behind sheet at bottom=$bottomDp", curr[3] >= (bottomDp * density).toInt())
            }
            assertTrue(
                "minimum route span violated at bottom=$bottomDp",
                height - curr[1] - curr[3] >= (FIT_MIN_VERTICAL_SPAN * density).toInt() - 1,
            )
            prev = curr
        }
    }

    @Test
    fun spaciousAndFollowViewportsKeepFullMarginsAndTinyWindowsStayBounded() {
        // Spacious phone retains exact full 40dp / 48dp margins.
        assertArrayEquals(intArrayOf(64, 280, 64, 456), cameraInsets(720, 1600, 2f, 100f, 180f))
        assertArrayEquals(
            intArrayOf(96, (224 * 3), 252, (448 * 3)),
            cameraInsets(1080, 2400, 3f, 184f, 400f, controlsAtEnd = true),
        )
        // Travel follow (compact progress pill) and vehicle follow (no bottom sheet) stay unchanged.
        assertArrayEquals(intArrayOf(96, 414, 96, 1104), cameraInsets(1080, 1920, 3f, 98f, 320f))
        assertArrayEquals(intArrayOf(96, 480, 96, 144), cameraInsets(1080, 1920, 3f, 120f, 0f))
        // Tiny landscape/split height still scales panels to leave at least 22% free.
        val cramped = cameraInsets(360, 320, 3f, 200f, 500f)
        assertTrue(cramped[1] + cramped[3] <= 250)
        assertTrue(cramped.all { it >= 0 })
        // Defensive handling of degenerate inputs.
        assertArrayEquals(intArrayOf(0, 0, 0, 0), cameraInsets(0, 0, 3f, 184f, 320f))
        val nanSafe = cameraInsets(1080, 1920, Float.NaN, Float.NaN, -10f)
        assertEquals(32, nanSafe[0])
        assertEquals(40, nanSafe[1])
        assertEquals(32, nanSafe[2])
        assertEquals(48, nanSafe[3])
    }

    private fun testFrame(
        origin: Place? = null,
        destination: Place? = null,
        journey: Journey? = null,
        trip: Trip? = null,
        userLocation: Coord? = null,
        places: List<Place> = emptyList(),
        selectedPlace: Place? = null,
        platform: PlatformSelection? = null,
        topInset: Dp = 88.dp,
        bottomInset: Dp = 24.dp,
        trails: List<MapTrail> = emptyList(),
        hiking: Boolean = false,
        onPinMove: ((TripPin, Coord) -> Unit)? = { _, _ -> },
        hikePins: HikePins? = null,
        foreground: Boolean = true,
        communityPins: List<Place> = emptyList(),
        onBaseStop: ((String, Coord) -> Unit)? = { _, _ -> },
        searchPins: Boolean = false,
    ) =
        MapFrame(
            dark = false,
            satellite = false,
            origin = origin,
            destination = destination,
            route = RouteInput(journey, trip, false, null, SignText()),
            userLocation = userLocation,
            heading = null,
            vehicles = emptyList(),
            places = places,
            selectedPlace = selectedPlace,
            platform = platform,
            camera = MapCamera(1L, fit = true),
            topInset = topInset,
            bottomInset = bottomInset,
            trails = trails,
            vehicleTime = null,
            rotateGestures = true,
            buildings = true,
            hiking = hiking,
            stations3d = true,
            relief = true,
            accuracy = null,
            error = "",
            onTap = {},
            onPlace = {},
            onVehicle = {},
            onViewport = { _, _ -> },
            onGesture = {},
            onFailure = {},
            onLongPress = {},
            onMapReady = {},
            onCameraChanged = { _, _, _, _ -> },
            onPlatform = { _, _ -> },
            onPinMove = onPinMove,
            onStationCredits = {},
            explorer = null,
            overlay = null,
            hikePins = hikePins,
            foreground = foreground,
            communityPins = communityPins,
            onBaseStop = onBaseStop,
            searchPins = searchPins,
        )

    @Test
    fun emptyMainMapAllowsHomeOverlaysAndExcludesActiveFeatures() {
        val bern = Place.newBuilder().setId("bern").setPos(coord(46.9488, 7.4391)).build()
        val zurich = Place.newBuilder().setId("zh").setPos(coord(47.3769, 8.5417)).build()
        assertTrue(isEmptyMainMap(testFrame()))
        assertTrue(isEmptyMainMap(testFrame(communityPins = listOf(bern), userLocation = coord(46.95, 7.44))))
        assertFalse(isEmptyMainMap(testFrame(journey = Journey.getDefaultInstance())))
        assertFalse(isEmptyMainMap(testFrame(trip = Trip.getDefaultInstance())))
        assertFalse(isEmptyMainMap(testFrame(origin = bern)))
        assertFalse(isEmptyMainMap(testFrame(destination = zurich)))
        assertFalse(isEmptyMainMap(testFrame(trails = listOf(MapTrail(listOf(coord(46.95, 7.44)), "#ff0000")))))
        assertFalse(isEmptyMainMap(testFrame(places = listOf(bern))))
        assertFalse(isEmptyMainMap(testFrame(selectedPlace = bern)))
        assertFalse(isEmptyMainMap(testFrame(platform = PlatformSelection("8507000", "3"))))
        assertFalse(isEmptyMainMap(testFrame(hiking = true)))
        assertFalse(isEmptyMainMap(testFrame(hikePins = HikePins(bern, zurich))))
        assertFalse(isEmptyMainMap(testFrame(searchPins = true)))
        assertFalse(isEmptyMainMap(testFrame(foreground = false)))
        assertFalse(isEmptyMainMap(testFrame(onPinMove = null)))
        assertFalse(isEmptyMainMap(testFrame(onBaseStop = null)))
    }

    @Test
    fun routeFitBoundsClearOnlyForUnrelatedForegroundFeaturesWithoutRoute() {
        val bern = Place.newBuilder().setId("bern").setPos(coord(46.9488, 7.4391)).build()
        val home = testFrame()
        assertFalse(shouldClearRouteFitBounds(home, isEmptyMainMap(home)))
        val withJourney = testFrame(journey = Journey.getDefaultInstance(), searchPins = true)
        assertFalse(shouldClearRouteFitBounds(withJourney, isEmptyMainMap(withJourney)))
        val withEndpoints = testFrame(origin = bern, destination = bern)
        assertFalse(shouldClearRouteFitBounds(withEndpoints, isEmptyMainMap(withEndpoints)))
        val covered = testFrame(foreground = false, hiking = true)
        assertFalse(shouldClearRouteFitBounds(covered, isEmptyMainMap(covered)))
        for (other in
            listOf(
                testFrame(hiking = true),
                testFrame(onPinMove = null),
                testFrame(searchPins = true),
                testFrame(places = listOf(bern)),
                testFrame(selectedPlace = bern),
                testFrame(platform = PlatformSelection("8507000", "3")),
                testFrame(trails = listOf(MapTrail(listOf(coord(46.95, 7.44)), "#ff0000"))),
            )) {
            assertTrue(shouldClearRouteFitBounds(other, isEmptyMainMap(other)))
        }
    }

    @Test
    fun shouldReleaseRouteFitRunsOnlyForStillAutoFitRouteOnEmptyMainMap() {
        val fit = MapCamera(10L, fit = true)
        assertTrue(shouldReleaseRouteFit(fit, true, true, true, false, false))
        assertFalse(shouldReleaseRouteFit(fit, false, true, true, false, false))
        assertFalse(shouldReleaseRouteFit(fit, true, false, true, false, false))
        assertFalse(shouldReleaseRouteFit(fit, true, true, false, false, false))
        assertFalse(shouldReleaseRouteFit(fit, true, true, true, true, false))
        assertFalse(shouldReleaseRouteFit(fit, true, true, true, false, true))
        val searchFit = MapCamera(11L, fit = true, searchPoints = listOf(coord(46.95, 7.44)))
        assertFalse(shouldReleaseRouteFit(searchFit, true, true, true, false, false))
        val targetMove = MapCamera(12L, target = coord(46.95, 7.44), zoom = 15.0)
        assertFalse(shouldReleaseRouteFit(targetMove, true, true, true, false, false))
        val targetFit = MapCamera(13L, target = coord(46.95, 7.44), fit = true)
        assertFalse(shouldReleaseRouteFit(targetFit, true, true, true, false, false))
    }

    @Test
    fun resolveHomeTopInsetPrefersObservedCollapsedBarForSameViewport() {
        assertEquals(88f, resolveHomeTopInset(184f, 88f, sameViewport = true), 0f)
        assertEquals(80f, resolveHomeTopInset(80f, 88f, sameViewport = true), 0f)
        assertEquals(184f, resolveHomeTopInset(184f, 88f, sameViewport = false), 0f)
        assertEquals(184f, resolveHomeTopInset(184f, Float.NaN, sameViewport = true), 0f)
        assertEquals(184f, resolveHomeTopInset(184f, 24f, sameViewport = true), 0f)
        assertEquals(0f, resolveHomeTopInset(Float.NaN, 88f, sameViewport = true), 0f)
        assertEquals(0f, resolveHomeTopInset(-10f, 88f, sameViewport = true), 0f)
    }

    @Test
    fun narrowHomeExitInsetsRecoverUsefulCenterAndZoomForBernZurich() {
        val fullDetails = cameraInsets(1080, 1920, 3f, 88f, 604f, controlsAtEnd = true)
        val homeExit = cameraInsets(1080, 1920, 3f, 88f, 24f, controlsAtEnd = true)
        assertArrayEquals(intArrayOf(96, 218, 252, 1498), fullDetails)
        assertArrayEquals(intArrayOf(96, 384, 252, 216), homeExit)
        val detailsFreeH = (1920 - fullDetails[1] - fullDetails[3]) / 3f
        val homeFreeH = (1920 - homeExit[1] - homeExit[3]) / 3f
        assertTrue(homeFreeH > detailsFreeH * 5f)
        assertTrue(homeExit[1] >= (88 + FIT_MARGIN_TOP) * 3)
        val homeCenterY = (homeExit[1] + (1920 - homeExit[3])) / 2f
        val detailsCenterY = (fullDetails[1] + (1920 - fullDetails[3])) / 2f
        assertTrue(homeCenterY > detailsCenterY * 2.5f)
    }

    @Test
    fun routeReturnUsesObservedHomeTopInsetOnlyForPendingRestoreFromRouteFit() {
        val restore = MapCamera(20L, target = coord(46.9488, 7.4391), zoom = 15.5, bearing = 127.0, tilt = 42.0)
        assertTrue(
            shouldUseHomeTopInsetOnRouteReturn(
                command = restore,
                pending = true,
                fromRouteFit = true,
                emptyMainMap = true,
                vehicleActive = false,
            ),
        )
        // Non-pending commands, post-gesture exits (no route auto-fit), non-empty map, or active vehicle never alter
        // inset.
        assertFalse(
            shouldUseHomeTopInsetOnRouteReturn(
                restore,
                pending = false,
                fromRouteFit = true,
                emptyMainMap = true,
                vehicleActive = false,
            ),
        )
        assertFalse(
            shouldUseHomeTopInsetOnRouteReturn(
                restore,
                pending = true,
                fromRouteFit = false,
                emptyMainMap = true,
                vehicleActive = false,
            ),
        )
        assertFalse(
            shouldUseHomeTopInsetOnRouteReturn(
                restore,
                pending = true,
                fromRouteFit = true,
                emptyMainMap = false,
                vehicleActive = false,
            ),
        )
        assertFalse(
            shouldUseHomeTopInsetOnRouteReturn(
                restore,
                pending = true,
                fromRouteFit = true,
                emptyMainMap = true,
                vehicleActive = true,
            ),
        )
        assertFalse(shouldUseHomeTopInsetOnRouteReturn(MapCamera(21L, fit = true), true, true, true, false))
        assertFalse(shouldUseHomeTopInsetOnRouteReturn(MapCamera(22L, zoom = 15.0), true, true, true, false))
        assertFalse(shouldUseHomeTopInsetOnRouteReturn(restore.copy(revealOnly = true), true, true, true, false))
        assertFalse(
            shouldUseHomeTopInsetOnRouteReturn(
                restore.copy(searchPoints = listOf(coord(46.95, 7.44))),
                true,
                true,
                true,
                false,
            ),
        )

        // On close, the collapsing planner bar still reports ~184dp on frame 1; resolving against
        // observed home top (88dp) matches the pre-route home center instead of shifting ~48dp down.
        val beforeRoute = cameraInsets(1080, 2400, 3f, top = 88f, bottom = 24f, controlsAtEnd = false)
        val staleExpanded = cameraInsets(1080, 2400, 3f, top = 184f, bottom = 24f, controlsAtEnd = false)
        val resolvedTop = resolveHomeTopInset(currentTop = 184f, observedTop = 88f, sameViewport = true)
        val restoredHome = cameraInsets(1080, 2400, 3f, top = resolvedTop, bottom = 24f, controlsAtEnd = false)
        assertArrayEquals(beforeRoute, restoredHome)
        val staleShiftDp = ((staleExpanded[1] - beforeRoute[1]) / 2f) / 3f
        assertEquals(48f, staleShiftDp, 0.01f)
    }
}
