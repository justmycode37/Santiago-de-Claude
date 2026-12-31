package app.omniroute.santiago.map

import android.graphics.Color
import android.os.Bundle
import android.os.Parcel
import app.omniroute.santiago.community.communityPinBitmap
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.glass.GlassLayer
import kante.v1.HopWay
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Vehicle
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.geometry.LatLng
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Check the real Android parcel and graphics APIs without creating a MapView or loading JNI. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapAndroidTest {
    @get:Rule val rules = SharedRules.use()

    @Test
    fun cameraSubscriptionStaysStableAcrossPanAndBackReturnsToTheOriginalLine() {
        val state = VehicleExplorer()
        val line = Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").build()
        val center = coord(46.95, 7.44)
        val box = vehicleWindow(center)
        val vehicle =
            Vehicle.newBuilder()
                .setLine(line)
                .setTripId("A")
                .setServiceDate("2026-12-16")
                .setPoint(center)
                .setHeading(90f)
                .build()
        assertFalse(state.active)
        state.explore(line, listOf(vehicle), box)
        assertEquals(box, state.queryBounds(null))
        state.follow(vehicle)
        assertTrue(state.following)
        state.recenter(coord(46.956, 7.448))
        assertEquals(box, state.queryBounds(vehicleWindow(coord(46.96, 7.47))))
        val outside = coord(46.99, 7.44)
        state.recenter(outside)
        assertEquals(vehicleWindow(outside), state.queryBounds(null))
        val late = VehicleOverlay(null, null, vehicle.key, true, emptyList(), state.session)
        assertTrue(state.back())
        assertTrue(state.active)
        assertFalse(state.following)
        assertEquals(box, state.queryBounds(null))
        state.publish(late)
        assertTrue(state.overlay == null)
        assertTrue(state.back())
        assertFalse(state.active)
        assertFalse(state.back())
    }

    @Test
    fun throughRideFollowsTheActualServiceAndTappingTheRideAgainReleasesIt() {
        val state = VehicleExplorer()
        val first =
            RideLeg.newBuilder()
                .setTripId("A")
                .setServiceDate("2026-12-16")
                .setFrom(StopCall.newBuilder().setSeq(3).setDep(100))
                .build()
        val next =
            first
                .toBuilder()
                .setStayOnBoard(true)
                .setTripId("B")
                .setFrom(StopCall.newBuilder().setSeq(0).setDep(200))
                .build()
        val other = first.toBuilder().setTripId("C").build()
        val journey =
            Journey.newBuilder()
                .addLegs(Leg.newBuilder().setRide(first))
                .addLegs(Leg.newBuilder().setRide(next))
                .addLegs(Leg.newBuilder().setRide(other))
                .build()
        state.followRide(next, journey)
        val ride = checkNotNull(state.selection)
        assertEquals(listOf(first, next), ride.legs)
        assertEquals("A", ride.activeAt(150).key.tripId)
        assertEquals("B", ride.activeAt(250).key.tripId)
        state.followRide(first, journey)
        assertFalse(state.active)
    }

    @Test
    fun cameraAndMarkerUseTheSameCurvedPathAndIgnoreUnrelatedVehicles() {
        val now = EngineClock.nowS()
        val vehicle =
            Vehicle.newBuilder()
                .setTripId("A")
                .setServiceDate("2026-12-17")
                .setFrom(coord(46.0, 7.0))
                .setTo(coord(46.01, 7.0))
                .setFrac(.5f)
                .setWay(HopWay.newBuilder().setPath("_kwwG_evi@g^gEg^fE"))
                .setDep(now - 50)
                .setArr(now + 50)
                .build()
        val clock = android.os.SystemClock.elapsedRealtime()
        val fleet = Fleet().told(listOf(vehicle), now, clock, selected = vehicle.tripId)
        fleet.step(FleetView(null, 16.0, clock, now.toDouble()))
        val current = checkNotNull(fleet.followPoint(vehicle.key, 0.0, clock, false))
        val ahead = checkNotNull(fleet.followPoint(vehicle.key, 0.52, clock, false))
        assertTrue(ahead.latE7 > current.latE7)
        assertTrue(ahead.lonE7 < current.lonE7)
        assertTrue(ahead.lonE7 > vehicle.to.lonE7)
        assertTrue(fleet.followPoint(vehicle.key.copy(tripId = "B"), 0.0, clock, false) == null)
        fleet.step(FleetView(null, 16.0, clock + VEHICLE_EXPIRE_MS, now + 120.0))
        assertTrue(fleet.followPoint(vehicle.key, 0.0, clock, false) == null)
    }

    @Test
    fun routeFitUsesTheResizedMapAndMeasuredBarUntilThePassengerMovesIt() {
        val snapshot = Bundle()
        val fit = MapCamera(17, fit = true)
        val initial = CameraState(snapshot)
        initial.record(fit, 1080, 2400, 167f)
        val rotated = CameraState(snapshot)
        assertFalse(rotated.pending(fit))
        assertFalse(rotated.needsRefit(fit, 1080, 2400, 167f))
        assertTrue(rotated.needsRefit(fit, 1160, 1080, 145f))
        rotated.record(fit, 1160, 1080, 145f)
        assertTrue(rotated.needsRefit(fit, 1160, 1080, 185f))
        rotated.record(fit, 1160, 1080, 185f)
        assertFalse(rotated.needsRefit(fit, 1160, 1080, 185f))
        rotated.keepManualView()
        val portrait = CameraState(snapshot)
        assertFalse(portrait.needsRefit(fit, 1080, 2400, 167f))
        assertTrue(portrait.pending(fit.copy(id = 18)))
        val point = MapCamera(19, zoom = 17.0)
        portrait.record(point, 1080, 2400, 167f)
        assertFalse(portrait.needsRefit(point, 1160, 1080, 145f))
    }

    @Test
    fun cameraSurvivesAPanelAndAParcelWithoutRepeatingAnOldCommand() {
        val snapshot = Bundle().apply { putLong("command", 21L) }
        val insets = doubleArrayOf(70.0, 250.0, 70.0, 850.0)
        val pose =
            CameraPosition.Builder()
                .target(LatLng(46.9488, 7.4391))
                .zoom(17.25)
                .tilt(47.5)
                .bearing(123.0)
                .padding(insets)
                .build()
        CameraState(snapshot).save(pose)
        val parcel = Parcel.obtain()
        val restored =
            try {
                parcel.writeBundle(snapshot)
                parcel.setDataPosition(0)
                CameraState(checkNotNull(parcel.readBundle(javaClass.classLoader)))
            } finally {
                parcel.recycle()
            }
        val camera = restored.initial(1080, 1920)
        assertEquals(pose.target, camera.target)
        assertEquals(pose.zoom, camera.zoom, 0.0)
        assertEquals(pose.tilt, camera.tilt, 0.0)
        assertEquals(pose.bearing, camera.bearing, 0.0)
        assertArrayEquals(insets, camera.padding, 0.0001)
        assertFalse(restored.pending(MapCamera(21)))
        assertTrue(restored.pending(MapCamera(22)))
        val rotated = restored.initial(1920, 900).padding!!
        assertTrue(rotated[1] + rotated[3] < 900)
    }

    @Test
    fun spritesHaveVisibleCentresAndClearCorners() {
        val event = Place.newBuilder().setId("ev:bern").setIcon("food").build()
        val pin = checkNotNull(communityPinBitmap(event, 96))
        val images = listOf(pin, roadPortalIcon(true), roadPortalIcon(false))
        for (image in images) {
            assertEquals(0, Color.alpha(image.getPixel(0, 0)))
            assertEquals(255, Color.alpha(image.getPixel(image.width / 2, image.height / 2)))
        }
        assertEquals(320, images[1].density)
    }

    @Test
    fun glassLayerTrimMemoryIsSafeWhenDisabledOrReleased() {
        val glass = GlassLayer()
        glass.trimMemory()
        assertTrue(glass.liveRegions.isEmpty())
        glass.bind(null)
        glass.trimMemory()
        assertTrue(glass.liveRegions.isEmpty())
        glass.release()
        glass.trimMemory()
        assertTrue(glass.liveRegions.isEmpty())
    }
}
