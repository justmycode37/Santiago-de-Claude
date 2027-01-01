package app.omniroute.santiago.map

import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Place
import kante.v1.Trip
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MapCameraTest {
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

    /** What becomes of them where there is not enough is the engine's (crates/map/src/aim.rs). */
    @Test
    fun whatIsFittedKeepsClearOfControlsAndOfTheCredit() {
        assertArrayEquals(doubleArrayOf(32.0, 40.0, 84.0, 48.0), fitRoom(), 0.0)
        assertArrayEquals(doubleArrayOf(84.0, 40.0, 32.0, 66.0), fitRoom(rtl = true, credit = 60f), 0.0)
        assertArrayEquals(doubleArrayOf(32.0, 40.0, 32.0, 48.0), fitRoom(controls = false), 0.0)
        assertArrayEquals(doubleArrayOf(0.0, 88.0, 0.0, 24.0), testFrame().edges(), 0.0)
        assertArrayEquals(DoubleArray(4), testFrame(topInset = Float.NaN.dp, bottomInset = (-3).dp).edges(), 0.0)
    }
}
