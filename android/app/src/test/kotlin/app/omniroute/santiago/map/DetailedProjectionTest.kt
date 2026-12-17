package app.omniroute.santiago.map

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.cosh

class DetailedProjectionTest {
    private val cameras = listOf(
        CityCamera(1080, 2340, 2.75, 8.5402, 47.3782, 16.2, 0.0, 0.0, 36.87, 540.0, 1170.0),
        CityCamera(1080, 2340, 2.75, 8.5402, 47.3782, 17.4, 33.0, 58.0, 36.87, 540.0, 1400.0),
        CityCamera(1440, 3120, 3.5, 6.6323, 46.5197, 15.6, -120.0, 45.0, 36.87, 700.0, 1900.0),
        CityCamera(720, 1280, 2.0, 7.4391, 46.9490, 18.5, 271.0, 60.0, 36.87, 360.0, 880.0),
    )

    /** MapProjection3d's metres east and north of the target for a point given round [origin] (true metres there). */
    private fun mp(camera: CityCamera): MapProjection3d = MapProjection3d(
        camera.width, camera.height, camera.ratio, camera.longitude, camera.latitude, camera.zoom, camera.bearing,
        camera.tilt, camera.fov, camera.targetX, camera.targetY,
    )

    private fun mpMetres(camera: CityCamera, origin: CityOrigin, x: Double, y: Double): Pair<Double, Double> {
        val local = cosh(cityMercY(camera.latitude) / 6_378_137.0)
        val e = (cityMercX(origin.longitude) - cityMercX(camera.longitude) + x * origin.stretch) / local
        val n = (cityMercY(origin.latitude) - cityMercY(camera.latitude) + y * origin.stretch) / local
        return e to n
    }

    @Test fun projectsExactlyAsMapProjection3d() {
        val px = DoubleArray(2)
        val ref = FloatArray(2)
        for (camera in cameras) {
            val view = DetailedView(camera)
            val reference = mp(camera)
            for (dLon in doubleArrayOf(-0.004, 0.0, 0.0021)) for (dLat in doubleArrayOf(-0.003, 0.0, 0.0017)) {
                val origin = CityOrigin(camera.longitude + dLon, camera.latitude + dLat)
                for ((x, y, up) in listOf(Triple(0.0, 0.0, 0.0), Triple(37.5, -12.25, 18.0), Triple(-80.0, 64.0, 92.5))) {
                    val d = view.project(origin.longitude, origin.latitude, x, y, up, px)
                    val (e, n) = mpMetres(camera, origin, x, y)
                    val dr = reference.projectMetres(e, n, up, ref, 0)
                    assertEquals(dr < 0, d < 0)
                    if (d < 0) continue
                    assertEquals(dr, d, 1e-6 * dr)
                    assertEquals(ref[0].toDouble(), px[0], 0.01)
                    assertEquals(ref[1].toDouble(), px[1], 0.01)
                }
            }
        }
    }

    @Test fun theMatrixPutsCornersWhereTheProjectionDoes() {
        val m = FloatArray(16)
        val px = DoubleArray(2)
        for (camera in cameras) {
            val view = DetailedView(camera)
            val origin = CityOrigin(camera.longitude + 0.0012, camera.latitude - 0.0008)
            val scale = 0.02
            view.matrix(origin.longitude, origin.latitude, scale, view.near, view.focal * 6, m)
            for ((x, y, up) in listOf(Triple(0.0, 0.0, 0.0), Triple(41.3, 7.7, 22.0), Triple(-55.0, -30.0, 4.0))) {
                val qx = x / scale; val qy = y / scale; val qz = up / scale
                val cx = m[0] * qx + m[4] * qy + m[8] * qz + m[12]
                val cy = m[1] * qx + m[5] * qy + m[9] * qz + m[13]
                val cz = m[2] * qx + m[6] * qy + m[10] * qz + m[14]
                val cw = m[3] * qx + m[7] * qy + m[11] * qz + m[15]
                val d = view.project(origin.longitude, origin.latitude, x, y, up, px)
                if (d < 0) continue
                assertEquals(d, cw, 1e-3 * d)
                val sx = (cx / cw + 1) / 2 * camera.width
                val sy = (1 - cy / cw) / 2 * camera.height
                assertEquals(px[0], sx, 0.05)
                assertEquals(px[1], sy, 0.05)
                assertTrue("depth in range", cz / cw in -1.0..1.0)
            }
        }
    }

    @Test fun theEyeIsAboveTheTargetFlatAndBehindItTilted() {
        val flat = DetailedView(cameras[0])
        val at = CityOrigin(cameras[0].longitude, cameras[0].latitude)
        val eye = DoubleArray(3)
        flat.eyeIn(at, eye)
        assertEquals(0.0, eye[0], 1e-6)
        assertEquals(0.0, eye[1], 1e-6)
        assertTrue(eye[2] > 100)
        // Tilted, looking north-east (bearing 33°): the eye stands south-west of the target, lower.
        val tilted = DetailedView(cameras[1])
        tilted.eyeIn(CityOrigin(cameras[1].longitude, cameras[1].latitude), eye)
        assertTrue(eye[0] < 0 && eye[1] < 0 && eye[1] < eye[0])
        assertTrue(eye[2] > 0)
    }

    @Test fun boxesOnTheScreenAreKeptAndThoseBehindTheEyeAreNot() {
        val range = DoubleArray(2)
        val camera = cameras[1]
        val view = DetailedView(camera)
        assertTrue(view.box(camera.longitude, camera.latitude, -20.0, -20.0, 20.0, 20.0, 30.0, range))
        assertTrue(range[0] > 0 && range[1] >= range[0])
        // Far behind the camera (it looks north-east from the south-west).
        val behind = CityOrigin(camera.longitude - 0.06, camera.latitude - 0.05)
        assertFalse(view.box(behind.longitude, behind.latitude, -20.0, -20.0, 20.0, 20.0, 30.0, range))
    }

    @Test fun originMetresAreTrueMetres() {
        val o = CityOrigin(8.54, 47.378)
        // 0.001° of longitude at 47.378° N is about 75.4 m; of latitude about 111.2 m.
        assertEquals(75.47, o.x(8.541), 0.2)
        assertEquals(111.2, o.y(47.379), 0.3)
        assertEquals(0.0, o.x(8.54), 1e-9)
    }

    @Test fun rulesFollowTheWebApp() {
        assertEquals(0f, DetailedRules.visibility(16.0, 2.0), 0f)
        assertEquals(0f, DetailedRules.visibility(14.0, 50.0), 0f)
        assertEquals(1f, DetailedRules.visibility(16.0, 40.0), 1e-6f)
        assertEquals(1.0, DetailedRules.sink(0.0, 1000.0), 0.0)
        assertEquals(0.0, DetailedRules.sink(1200.0, 1000.0), 0.0)
        assertEquals(1.0, DetailedRules.rise(0, animate = false), 0.0)
        assertEquals(0.0, DetailedRules.rise(0, animate = true), 0.0)
        assertEquals(1.0, DetailedRules.rise(10_000, animate = true), 0.0)
        assertTrue(abs(DetailedRules.rise(225, animate = true) - 0.5) < 1e-9)
        assertNotNull(DetailedRules.radius(16.0, false))
        assertEquals(1100.0, DetailedRules.radius(16.0, false), 1e-9)
        assertEquals(300.0, DetailedRules.radius(16.0, true), 1e-9)
    }
}
