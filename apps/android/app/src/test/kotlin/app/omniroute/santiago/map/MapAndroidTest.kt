package app.omniroute.santiago.map

import android.graphics.Color
import android.os.Bundle
import android.os.Parcel
import app.omniroute.santiago.community.communityPinBitmap
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import kante.v1.HopWay
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Vehicle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Check the real Android parcel and graphics APIs without the engine. */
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
        assertEquals(listOf(first, next).map { it.key to it.from }, ride.legs.map { it.key to it.from })
        assertEquals("A", ride.activeAt(150).key.tripId)
        assertEquals("B", ride.activeAt(250).key.tripId)
        state.followRide(first, journey)
        assertFalse(state.active)
    }

    @Test
    fun aRouteFitIsKnownUntilThePassengerMovesTheMap() {
        val snapshot = Bundle()
        val fit = MapCamera(17, fit = true)
        CameraState(snapshot).record(fit)
        val again = CameraState(snapshot)
        assertFalse(again.pending(fit))
        assertTrue(again.hasAutoFit())
        again.keepManualView()
        assertFalse(CameraState(snapshot).hasAutoFit())
        assertTrue(again.pending(fit.copy(id = 18)))
        again.record(MapCamera(19, zoom = 17.0))
        assertFalse(again.hasAutoFit())
    }

    @Test
    fun cameraSurvivesAPanelAndAParcelWithoutRepeatingAnOldCommand() {
        val snapshot = Bundle().apply { putLong("command", 21L) }
        val look = MapEngineLook(lon = 7.4391, lat = 46.9488, zoom = 17.25, bearing = 123.0, pitch = 47.5)
        CameraState(snapshot).save(look)
        val parcel = Parcel.obtain()
        val restored =
            try {
                parcel.writeBundle(snapshot)
                parcel.setDataPosition(0)
                CameraState(checkNotNull(parcel.readBundle(javaClass.classLoader)))
            } finally {
                parcel.recycle()
            }
        assertEquals(look, restored.look)
        assertFalse(restored.pending(MapCamera(21)))
        assertTrue(restored.pending(MapCamera(22)))
    }

    @Test
    fun aPinHasAVisibleCentreAndClearCorners() {
        val event = Place.newBuilder().setId("ev:bern").setIcon("food").build()
        val pin = checkNotNull(communityPinBitmap(event, 96))
        assertEquals(0, Color.alpha(pin.getPixel(0, 0)))
        assertEquals(255, Color.alpha(pin.getPixel(pin.width / 2, pin.height / 2)))
    }
}
