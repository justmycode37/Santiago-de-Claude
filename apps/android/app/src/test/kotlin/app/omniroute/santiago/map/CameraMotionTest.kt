package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraMotionTest {
    private val bern = coord(46.9480, 7.4474)
    private val width = 1080
    private val height = 2400
    private val density = 3f
    // Typical portrait phone with search bar at top, end controls, and mid bottom sheet.
    private val padding = intArrayOf(96, 420, 252, 1080)
    private val paddingDoubles = DoubleArray(4) { padding[it].toDouble() }

    private fun pose(
        lat: Double = bern.lat,
        lon: Double = bern.lon,
        zoom: Double = 16.0,
        bearing: Double = 0.0,
        tilt: Double = 0.0,
        insets: DoubleArray? = paddingDoubles,
    ) = CameraPose(lat, lon, zoom, bearing, tilt, insets)

    @Test
    fun localPanAndOrientationChangesUseShortEase() {
        // ~120 m move within the visible neighbourhood at street zoom (< 1 view width).
        val nearby = coord(46.9490, 7.4480)
        val local =
            cameraMotion(
                from = pose(zoom = 16.0),
                to = pose(lat = nearby.lat, lon = nearby.lon, zoom = 16.0),
                command = MapCamera(1L, target = nearby, zoom = 16.0),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, SHORT_EASE_MS), local)

        // Compass heading toggle at the current location.
        val turned =
            cameraMotion(
                from = pose(bearing = 0.0),
                to = pose(bearing = 135.0),
                command = MapCamera(2L, target = bern, bearing = 135.0),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, SHORT_EASE_MS), turned)

        // Pitch change in place.
        val tilted =
            cameraMotion(
                from = pose(tilt = 0.0),
                to = pose(tilt = 45.0),
                command = MapCamera(3L, tilt = 45.0),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, SHORT_EASE_MS), tilted)
    }

    @Test
    fun acrossTownMovesFlyWithSmoothDurationUpTo2500Ms() {
        // ~1.4 km across Bern (e.g. Bahnhof -> Breitenrain) at street zoom.
        val medium = coord(46.9595, 7.4565)
        val mediumMotion =
            cameraMotion(
                from = pose(zoom = 16.0),
                to = pose(lat = medium.lat, lon = medium.lon, zoom = 16.0),
                command = MapCamera(4L, target = medium, zoom = 16.0),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMoveKind.FLY, mediumMotion.kind)
        assertTrue(mediumMotion.durationMs in (SHORT_EASE_MS + 1)..MAX_FLY_MS)

        // ~3.2 km across Bern (e.g. Bahnhof -> Wankdorf/Ostermundigen) flies longer, still <= 2500 ms.
        val farther = coord(46.9685, 7.4775)
        val fartherMotion =
            cameraMotion(
                from = pose(zoom = 15.5),
                to = pose(lat = farther.lat, lon = farther.lon, zoom = 16.0),
                command = MapCamera(5L, target = farther, zoom = 16.0),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMoveKind.FLY, fartherMotion.kind)
        assertTrue(fartherMotion.durationMs > mediumMotion.durationMs)
        assertTrue(fartherMotion.durationMs <= MAX_FLY_MS)

        // From startup overview zoom 13 to a station ~5 km across the metro area.
        val metro = coord(46.9200, 7.4000)
        val fromOverview =
            cameraMotion(
                from = pose(zoom = 13.0),
                to = pose(lat = metro.lat, lon = metro.lon, zoom = 16.2),
                command = MapCamera(6L, target = metro, zoom = 16.2),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMoveKind.FLY, fromOverview.kind)
        assertTrue(fromOverview.durationMs in 1200..MAX_FLY_MS)
    }

    @Test
    fun excessivelyFarMovesAcrossCountryJumpInsteadOfEasingOrFlying() {
        // Bern -> Zurich (~95 km) at street zoom.
        val zurich = coord(47.3769, 8.5417)
        val acrossCountry =
            cameraMotion(
                from = pose(zoom = 16.0),
                to = pose(lat = zurich.lat, lon = zurich.lon, zoom = 16.0),
                command = MapCamera(7L, target = zurich, zoom = 16.0),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.JUMP), acrossCountry)

        // Geneva -> St. Gallen (~275 km) even when starting from minimum country overview zoom 6.
        val geneva = coord(46.2044, 6.1432)
        val stGallen = coord(47.4245, 9.3767)
        val countryZoomIn =
            cameraMotion(
                from = pose(lat = geneva.lat, lon = geneva.lon, zoom = 6.0),
                to = pose(lat = stGallen.lat, lon = stGallen.lon, zoom = 16.2),
                command = MapCamera(8L, target = stGallen, zoom = 16.2),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.JUMP), countryZoomIn)
    }

    @Test
    fun routeAndSearchFitsKeep480MsEaseAndRespectResizeJump() {
        val target = coord(47.10, 7.80)
        val fitted =
            cameraMotion(
                from = pose(zoom = 15.0),
                to = pose(lat = target.lat, lon = target.lon, zoom = 10.5),
                command = MapCamera(9L, fit = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, FIT_EASE_MS), fitted)

        val resizedRefit =
            cameraMotion(
                from = pose(zoom = 10.5),
                to = pose(lat = target.lat, lon = target.lon, zoom = 9.8),
                command = MapCamera(9L, fit = true, animate = false),
                width = height,
                height = width,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.JUMP), resizedRefit)
    }

    @Test
    fun disabledUserAnimationsOrCommandAnimateFalseJumpWithoutAnimating() {
        val acrossTown = coord(46.960, 7.460)
        val systemDisabled =
            cameraMotion(
                from = pose(zoom = 16.0),
                to = pose(lat = acrossTown.lat, lon = acrossTown.lon, zoom = 16.0),
                command = MapCamera(10L, target = acrossTown, zoom = 16.0, animate = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
                animationsEnabled = false,
            )
        assertEquals(CameraMotion(CameraMoveKind.JUMP), systemDisabled)

        val fitDisabled =
            cameraMotion(
                from = pose(zoom = 16.0),
                to = pose(lat = acrossTown.lat, lon = acrossTown.lon, zoom = 13.0),
                command = MapCamera(11L, fit = true, animate = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
                animationsEnabled = false,
            )
        assertEquals(CameraMotion(CameraMoveKind.JUMP), fitDisabled)

        val revealDisabledWhenHidden =
            cameraMotion(
                from = pose(zoom = 15.5),
                to = pose(lat = acrossTown.lat, lon = acrossTown.lon, zoom = 15.5),
                command = MapCamera(12L, target = acrossTown, zoom = 15.5, revealOnly = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
                animationsEnabled = false,
                targetX = 500.0,
                targetY = 1800.0,
            )
        assertEquals(CameraMotion(CameraMoveKind.JUMP), revealDisabledWhenHidden)
    }

    @Test
    fun revealOnlyHoldsWhenInsidePaddedFreeAreaAndEases600MsOrFliesOtherwise() {
        // Free box is x in 96..828, y in 420..1320.
        val pin = coord(46.9495, 7.4488)
        val visible =
            cameraMotion(
                from = pose(zoom = 14.0),
                to = pose(lat = pin.lat, lon = pin.lon, zoom = 15.5),
                command = MapCamera(13L, target = pin, zoom = 15.5, revealOnly = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
                targetX = 480.0,
                targetY = 900.0,
            )
        assertEquals(CameraMotion(CameraMoveKind.HOLD), visible)

        // Still holds without displacing a visible marker when system animations are off.
        val visibleNoAnim =
            cameraMotion(
                from = pose(zoom = 14.0),
                to = pose(lat = pin.lat, lon = pin.lon, zoom = 15.5),
                command = MapCamera(14L, target = pin, zoom = 15.5, revealOnly = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
                animationsEnabled = false,
                targetX = 480.0,
                targetY = 900.0,
            )
        assertEquals(CameraMotion(CameraMoveKind.HOLD), visibleNoAnim)

        // Obscured by bottom sheet (y = 1900 > 1320): 600 ms reveal ease.
        val underSheet = coord(46.9445, 7.4474)
        val revealUnderSheet =
            cameraMotion(
                from = pose(zoom = 15.5),
                to = pose(lat = underSheet.lat, lon = underSheet.lon, zoom = 15.5),
                command = MapCamera(15L, target = underSheet, zoom = 15.5, revealOnly = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
                targetX = 500.0,
                targetY = 1900.0,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, REVEAL_EASE_MS), revealUnderSheet)

        // Obscured by end controls (x = 920 > 828): 600 ms reveal ease.
        val underControls =
            cameraMotion(
                from = pose(zoom = 15.5),
                to = pose(lat = pin.lat, lon = pin.lon, zoom = 15.5),
                command = MapCamera(16L, target = pin, zoom = 15.5, revealOnly = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
                targetX = 920.0,
                targetY = 800.0,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, REVEAL_EASE_MS), underControls)

        // Far across town (~2.5 km at zoom 15.5): flies instead of dragging tiles for 600 ms.
        val acrossTown = coord(46.968, 7.465)
        val revealFar =
            cameraMotion(
                from = pose(zoom = 15.5),
                to = pose(lat = acrossTown.lat, lon = acrossTown.lon, zoom = 15.5),
                command = MapCamera(17L, target = acrossTown, zoom = 15.5, revealOnly = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
                targetX = 4000.0,
                targetY = -2800.0,
            )
        assertEquals(CameraMoveKind.FLY, revealFar.kind)
        assertTrue(revealFar.durationMs in (REVEAL_EASE_MS + 1)..MAX_FLY_MS)

        // Excessively far (another city): jumps.
        val geneva = coord(46.2044, 6.1432)
        val revealVeryFar =
            cameraMotion(
                from = pose(zoom = 15.5),
                to = pose(lat = geneva.lat, lon = geneva.lon, zoom = 15.5),
                command = MapCamera(18L, target = geneva, zoom = 15.5, revealOnly = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.JUMP), revealVeryFar)
    }

    @Test
    fun zoomOnlyAndPaddingOnlyEdgeCasesNeverJumpOrDivideByZero() {
        // Large zoom-only jump at the same target (e.g. country zoom 6 -> street zoom 18) eases locally.
        val largeZoomIn =
            cameraMotion(
                from = pose(zoom = 6.0),
                to = pose(zoom = 18.0),
                command = MapCamera(19L, zoom = 18.0),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, SHORT_EASE_MS), largeZoomIn)

        val largeZoomOut =
            cameraMotion(
                from = pose(zoom = 18.0),
                to = pose(zoom = 7.0),
                command = MapCamera(20L, zoom = 7.0),
                width = width,
                height = height,
                padding = padding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, SHORT_EASE_MS), largeZoomOut)

        // Pure padding shift (sheet opening while keeping the geographic target) eases locally.
        val newInsets = doubleArrayOf(96.0, 420.0, 252.0, 1440.0)
        val paddingShift =
            cameraMotion(
                from = pose(insets = doubleArrayOf(96.0, 420.0, 96.0, 144.0)),
                to = pose(insets = newInsets),
                command = MapCamera(21L, target = bern),
                width = width,
                height = height,
                padding = intArrayOf(96, 420, 252, 1440),
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, SHORT_EASE_MS), paddingShift)

        // Collapsed padding box never falsely counts a point as visible.
        assertFalse(isPointInFreeArea(540.0, 1200.0, width, height, intArrayOf(600, 1300, 600, 1300)))
        assertFalse(isPointInFreeArea(Double.NaN, 800.0, width, height, padding))
    }

    @Test
    fun densityScalesPixelsAndViewWidthsConsistentlyWithNativeMapLibre() {
        val dest = coord(46.9600, 7.4580)
        // Same logical 360x800 dp viewport at 1x vs 3x density yields identical view widths & duration.
        val pad1x = intArrayOf(32, 140, 84, 360)
        val vw1x = distanceInViewWidths(bern.lat, bern.lon, dest.lat, dest.lon, 16.0, 360, 800, pad1x, 1f)
        val vw3x = distanceInViewWidths(bern.lat, bern.lon, dest.lat, dest.lon, 16.0, 1080, 2400, padding, 3f)
        assertEquals(vw1x, vw3x, 1e-6)

        val dur1x = flyDurationMs(bern.lat, bern.lon, 16.0, dest.lat, dest.lon, 16.0, 360, 800, 1f)
        val dur3x = flyDurationMs(bern.lat, bern.lon, 16.0, dest.lat, dest.lon, 16.0, 1080, 2400, 3f)
        assertEquals(dur1x, dur3x)

        // At fixed 1080x2400 pixels, a 3x phone shows 1/3 the map width of a 1x monitor:
        // a 500 m move is local (< 1 view width) at 1x density, but flies (> 1 view width) at 3x density.
        val fiveHundredM = coord(46.9525, 7.4474)
        val onLarge1x =
            cameraMotion(
                from = pose(zoom = 16.0, insets = DoubleArray(4)),
                to = pose(lat = fiveHundredM.lat, lon = fiveHundredM.lon, zoom = 16.0, insets = DoubleArray(4)),
                command = MapCamera(22L, target = fiveHundredM, zoom = 16.0),
                width = 1080,
                height = 2400,
                padding = intArrayOf(32, 140, 84, 360),
                density = 1f,
            )
        val onPhone3x =
            cameraMotion(
                from = pose(zoom = 16.0),
                to = pose(lat = fiveHundredM.lat, lon = fiveHundredM.lon, zoom = 16.0),
                command = MapCamera(23L, target = fiveHundredM, zoom = 16.0),
                width = 1080,
                height = 2400,
                padding = padding,
                density = 3f,
            )
        assertEquals(CameraMoveKind.EASE, onLarge1x.kind)
        assertEquals(CameraMoveKind.FLY, onPhone3x.kind)
    }

    @Test
    fun midFlightTransitionAndUnchangedPoseEdgeCasesBehaveSafely() {
        // Tapping a place while another camera transition is still in flight must not ignore the tap
        // even if the marker transiently projects inside the free box mid-arc.
        val tappedMidFlight = coord(46.9510, 7.4500)
        val inFlightReveal =
            cameraMotion(
                from = pose(zoom = 12.5),
                to = pose(lat = tappedMidFlight.lat, lon = tappedMidFlight.lon, zoom = 15.5),
                command = MapCamera(24L, target = tappedMidFlight, zoom = 15.5, revealOnly = true),
                width = width,
                height = height,
                padding = padding,
                density = density,
                targetX = 500.0,
                targetY = 850.0,
                inFlight = true,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, REVEAL_EASE_MS), inFlightReveal)

        // Identical pose (including 360° vs 0° bearing wrap and null vs zero padding) holds without re-animating.
        val unchanged =
            cameraMotion(
                from = pose(bearing = 0.0, insets = null),
                to = pose(bearing = 360.0, insets = DoubleArray(4)),
                command = MapCamera(25L, target = bern, zoom = 16.0, bearing = 360.0),
                width = width,
                height = height,
                padding = IntArray(4),
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.HOLD), unchanged)
    }

    @Test
    fun compactViewportInsetsPreserveDistanceMotionAndRevealObscuredPins() {
        val compactHeight = 1920
        val compactPadding = cameraInsets(width, compactHeight, density, 184f, 320f, controlsAtEnd = true)
        val compactDoubles = DoubleArray(4) { compactPadding[it].toDouble() }
        // Free width (732px) dominates vertical span, so view-width distance motion is unchanged.
        assertEquals(732.0, freeViewSpanPx(width, compactHeight, compactPadding), 1e-6)

        val nearby = coord(46.9490, 7.4480)
        val turned =
            cameraMotion(
                from = pose(bearing = 0.0, insets = compactDoubles),
                to = pose(bearing = 90.0, insets = compactDoubles),
                command = MapCamera(26L, target = bern, bearing = 90.0),
                width = width,
                height = compactHeight,
                padding = compactPadding,
                density = density,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, SHORT_EASE_MS), turned)

        // Pin tip behind the attribution chip (y = 920 > 1920 - 1044 = 876) is revealed.
        val behindChip =
            cameraMotion(
                from = pose(zoom = 15.5, insets = compactDoubles),
                to = pose(lat = nearby.lat, lon = nearby.lon, zoom = 15.5, insets = compactDoubles),
                command = MapCamera(27L, target = nearby, zoom = 15.5, revealOnly = true),
                width = width,
                height = compactHeight,
                padding = compactPadding,
                density = density,
                targetX = 360.0,
                targetY = 920.0,
            )
        assertEquals(CameraMotion(CameraMoveKind.EASE, REVEAL_EASE_MS), behindChip)

        // Pin tip cleanly inside the revealed vertical strip (660..876) holds without moving.
        val clearPin =
            cameraMotion(
                from = pose(zoom = 15.5, insets = compactDoubles),
                to = pose(lat = nearby.lat, lon = nearby.lon, zoom = 15.5, insets = compactDoubles),
                command = MapCamera(28L, target = nearby, zoom = 15.5, revealOnly = true),
                width = width,
                height = compactHeight,
                padding = compactPadding,
                density = density,
                targetX = 360.0,
                targetY = 760.0,
            )
        assertEquals(CameraMotion(CameraMoveKind.HOLD), clearPin)
    }

    @Test
    fun routeExitFitEasesToHomeInsetsAndRespectsReducedMotionOrSamePose() {
        val compactHeight = 1920
        val midpoint = coord(47.1919, 7.9896)
        val fullDetailsInsets = doubleArrayOf(96.0, 218.0, 252.0, 1498.0)
        val homePadding = intArrayOf(96, 384, 252, 216)
        val homeInsets = doubleArrayOf(96.0, 384.0, 252.0, 216.0)
        val fromDetails = pose(midpoint.lat, midpoint.lon, zoom = 6.1, insets = fullDetailsInsets)
        val toHome = pose(midpoint.lat, midpoint.lon, zoom = 7.3, insets = homeInsets)

        assertEquals(
            CameraMotion(CameraMoveKind.EASE, FIT_EASE_MS),
            cameraMotion(
                from = fromDetails,
                to = toHome,
                command = MapCamera(29L, fit = true),
                width = width,
                height = compactHeight,
                padding = homePadding,
                density = density,
            ),
        )
        assertEquals(
            CameraMotion(CameraMoveKind.JUMP),
            cameraMotion(
                from = fromDetails,
                to = toHome,
                command = MapCamera(29L, fit = true),
                width = width,
                height = compactHeight,
                padding = homePadding,
                density = density,
                animationsEnabled = false,
            ),
        )
        assertEquals(
            CameraMotion(CameraMoveKind.HOLD),
            cameraMotion(
                from = toHome,
                to = toHome,
                command = MapCamera(29L, fit = true),
                width = width,
                height = compactHeight,
                padding = homePadding,
                density = density,
            ),
        )
    }
}
