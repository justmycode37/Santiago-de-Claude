package app.omniroute.santiago.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.os.Bundle
import android.os.Parcel
import app.omniroute.santiago.community.communityPinBitmap
import app.omniroute.santiago.kante.coord
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.Vehicle
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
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
    @Test fun cameraSurvivesAPanelAndAParcelWithoutRepeatingAnOldCommand() {
        val snapshot = Bundle().apply { putLong("command", 21L) }
        val insets = doubleArrayOf(70.0, 250.0, 70.0, 850.0)
        val pose = CameraPosition.Builder().target(LatLng(46.9488, 7.4391))
            .zoom(17.25).tilt(47.5).bearing(123.0).padding(insets).build()
        CameraState(snapshot).save(pose)
        val parcel = Parcel.obtain()
        val restored = try {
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

    @Test fun spritesHaveVisibleCentresAndClearCorners() {
        val event = Place.newBuilder().setId("ev:bern").setIcon("food").build()
        val pin = checkNotNull(communityPinBitmap(event, 96))
        val images = listOf(pin, roadPortalIcon(true), roadPortalIcon(false))
        for (image in images) {
            assertEquals(0, Color.alpha(image.getPixel(0, 0)))
            assertEquals(255, Color.alpha(image.getPixel(image.width / 2, image.height / 2)))
        }
        assertEquals(320, images[1].density)
    }

    @Test fun vehicleTriangleAndLineBuffersRenderWithAndroidCanvas() {
        val motion = VehicleMotion(Vehicle.newBuilder()
            .setLine(Line.newBuilder().setMode(Mode.MODE_BUS).setOperator("PostAuto"))
            .setPoint(coord(46.95, 7.44)).setHeading(90f).build(), null)
        val coordinates = DoubleArray(motion.len)
        motion.sample(0.0, coordinates, 0)
        val camera = MapProjection3d(512, 512, 2.0, 7.44, 46.95, 18.0, 5.0, 45.0, 36.87, 256.0, 256.0)
        val ground = DoubleArray(motion.len)
        val point = FloatArray(2)
        for (i in coordinates.indices step 2) {
            camera.projectMetres(camera.east(coordinates[i + 1]), camera.north(coordinates[i]), 0.0, point, 0)
            ground[i] = point[0].toDouble()
            ground[i + 1] = point[1].toDouble()
        }
        val renderer = VehicleRenderer3d(2f)
        renderer.begin()
        val radius = renderer.add(camera, motion, Color.RED, 0, coordinates, ground, 9.8f, 18.0, 512, 512, null)
        assertTrue(radius > 0)
        val image = Bitmap.createBitmap(512, 512, Bitmap.Config.ARGB_8888)
        renderer.draw(Canvas(image), false, 255)
        val pixels = IntArray(image.width * image.height)
        image.getPixels(pixels, 0, image.width, 0, 0, image.width, image.height)
        assertTrue(pixels.count { Color.alpha(it) > 0 } > 500)
        assertTrue(pixels.any { Color.red(it) > Color.green(it) })
    }
}
