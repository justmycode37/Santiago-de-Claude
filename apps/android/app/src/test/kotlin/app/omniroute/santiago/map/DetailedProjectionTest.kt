package app.omniroute.santiago.map

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.cosh
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.tan
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DetailedProjectionTest {
    /** A camera as MapProjection3d takes it: physical pixels, degrees. */
    private class Camera(
        val width: Int,
        val height: Int,
        val ratio: Double,
        val longitude: Double,
        val latitude: Double,
        val zoom: Double,
        val bearing: Double,
        val tilt: Double,
        val fov: Double,
        val targetX: Double,
        val targetY: Double,
    )

    private val cameras =
        listOf(
            Camera(1080, 2340, 2.75, 8.5402, 47.3782, 16.2, 0.0, 0.0, 36.87, 540.0, 1170.0),
            Camera(1080, 2340, 2.75, 8.5402, 47.3782, 17.4, 33.0, 58.0, 36.87, 540.0, 1400.0),
            Camera(1440, 3120, 3.5, 6.6323, 46.5197, 15.6, -120.0, 45.0, 36.87, 700.0, 1900.0),
            Camera(720, 1280, 2.0, 7.4391, 46.9490, 18.5, 271.0, 60.0, 36.87, 360.0, 880.0),
        )

    private fun mp(camera: Camera): MapProjection3d =
        MapProjection3d(
            camera.width,
            camera.height,
            camera.ratio,
            camera.longitude,
            camera.latitude,
            camera.zoom,
            camera.bearing,
            camera.tilt,
            camera.fov,
            camera.targetX,
            camera.targetY,
        )

    /**
     * The matrix MapLibre hands a custom layer for [camera], written out from the same camera model the markers use
     * (MapProjection3d): world pixels (x east, y south, z metres up) to clip space, w the depth in logical pixels.
     */
    private fun frameMatrix(camera: Camera): DoubleArray {
        val radius = 6_378_137.0
        val around = 2 * Math.PI * radius
        val size = 512 * 2.0.pow(camera.zoom)
        val world = size / around
        val field = Math.toRadians(camera.fov)
        val focal = 0.5 * ceil(camera.height / camera.ratio) / tan(field / 2)
        val sinB = sin(Math.toRadians(camera.bearing))
        val cosB = cos(Math.toRadians(camera.bearing))
        val sinP = sin(Math.toRadians(camera.tilt))
        val cosP = cos(Math.toRadians(camera.tilt))
        val y0 = cityMercY(camera.latitude)
        val vertical = world * cosh((y0 - focal * sinP * cosB / world) / radius)
        val cx = (camera.longitude + 180.0) / 360.0 * size
        val cy = (0.5 - y0 / around) * size
        // Rows over (x, y, z, 1): east = x - cx, north = cy - y, up = z * vertical.
        val k = -cx * sinB + cy * cosB
        val depth = doubleArrayOf(sinP * sinB, -sinP * cosB, -cosP * vertical, focal + sinP * k)
        val right = doubleArrayOf(cosB, sinB, 0.0, -cx * cosB - cy * sinB)
        val upward = doubleArrayOf(cosP * sinB, -cosP * cosB, sinP * vertical, cosP * k)
        val w = camera.width / camera.ratio
        val h = camera.height / camera.ratio
        val a = 2 * (camera.targetX / camera.ratio) / w - 1
        val b = 1 - 2 * (camera.targetY / camera.ratio) / h
        val p = DoubleArray(16)
        for (c in 0..3) {
            p[4 * c] = a * depth[c] + 2 * focal / w * right[c]
            p[4 * c + 1] = b * depth[c] + 2 * focal / h * upward[c]
            p[4 * c + 2] = depth[c]
            p[4 * c + 3] = depth[c]
        }
        return p
    }

    private fun view(camera: Camera) =
        CityView().apply {
            set(
                frameMatrix(camera),
                0,
                camera.longitude,
                camera.latitude,
                camera.zoom,
                camera.tilt,
                ceil(camera.height / camera.ratio),
                Math.toRadians(camera.fov),
            )
        }

    /** MapProjection3d's metres east and north of the target for a point given round [origin] (true metres there). */
    private fun mpMetres(camera: Camera, origin: CityOrigin, x: Double, y: Double): Pair<Double, Double> {
        val local = cosh(cityMercY(camera.latitude) / 6_378_137.0)
        val e = (cityMercX(origin.longitude) - cityMercX(camera.longitude) + x * origin.stretch) / local
        val n = (cityMercY(origin.latitude) - cityMercY(camera.latitude) + y * origin.stretch) / local
        return e to n
    }

    @Test
    fun aBuildingLandsWhereTheMarkersProjectionPutsIt() {
        val out = DoubleArray(2)
        val ref = FloatArray(2)
        for (camera in cameras) {
            val view = view(camera)
            val reference = mp(camera)
            for (dLon in doubleArrayOf(-0.004, 0.0, 0.0021)) for (dLat in doubleArrayOf(-0.003, 0.0, 0.0017)) {
                val origin = CityOrigin(camera.longitude + dLon, camera.latitude + dLat)
                for ((x, y, up) in
                    listOf(Triple(0.0, 0.0, 0.0), Triple(37.5, -12.25, 18.0), Triple(-80.0, 64.0, 92.5))) {
                    val d = view.project(origin.longitude, origin.latitude, x, y, up, out)
                    val (e, n) = mpMetres(camera, origin, x, y)
                    val dr = reference.projectMetres(e, n, up, ref, 0)
                    assertEquals(dr < 0, d < view.near)
                    if (dr < 0) continue
                    // (the markers count depth in physical pixels)
                    assertEquals(dr, d * camera.ratio, 1e-6 * dr)
                    assertEquals(ref[0].toDouble(), (out[0] + 1) / 2 * camera.width, 0.01)
                    assertEquals(ref[1].toDouble(), (1 - out[1]) / 2 * camera.height, 0.01)
                }
            }
        }
    }

    @Test
    fun aStationLandsWhereTheMarkersProjectionPutsIt() {
        val out = DoubleArray(2)
        for (camera in cameras) {
            val view = view(camera)
            val reference = mp(camera)
            val frame = StationFrame(camera.longitude + 0.0007, camera.latitude - 0.0004)
            // Web Mercator metres east and north of the station's origin, plain metres up (StationMesh.vertices).
            val xyz = floatArrayOf(0f, 0f, 0f, 41.5f, -18.25f, 6f, -70f, 33f, -7.5f, 12f, 90f, 21f)
            val xy = FloatArray(8)
            val clip = IntArray(4)
            reference.project(frame, xyz, xy, clip)
            for (i in 0 until 4) {
                if (clip[i] == BEHIND_EYE) continue
                val d =
                    view.project(
                        frame.longitude,
                        frame.latitude,
                        xyz[3 * i].toDouble(),
                        xyz[3 * i + 1].toDouble(),
                        xyz[3 * i + 2].toDouble(),
                        out,
                        mercator = true,
                    )
                assertTrue(d >= view.near)
                assertEquals(xy[2 * i].toDouble(), (out[0] + 1) / 2 * camera.width, 0.02)
                assertEquals(xy[2 * i + 1].toDouble(), (1 - out[1]) / 2 * camera.height, 0.02)
            }
        }
    }

    @Test
    fun theMatrixPutsCornersWhereTheProjectionDoes() {
        val m = FloatArray(16)
        val out = DoubleArray(2)
        for (camera in cameras) {
            val view = view(camera)
            val origin = CityOrigin(camera.longitude + 0.0012, camera.latitude - 0.0008)
            val scale = 0.02
            val far = view.near * 240
            view.matrix(origin.longitude, origin.latitude, scale, view.near, far, m)
            for ((x, y, up) in listOf(Triple(0.0, 0.0, 0.0), Triple(41.3, 7.7, 22.0), Triple(-55.0, -30.0, 4.0))) {
                val qx = x / scale
                val qy = y / scale
                val qz = up / scale
                val cx = m[0] * qx + m[4] * qy + m[8] * qz + m[12]
                val cy = m[1] * qx + m[5] * qy + m[9] * qz + m[13]
                val cz = m[2] * qx + m[6] * qy + m[10] * qz + m[14]
                val cw = m[3] * qx + m[7] * qy + m[11] * qz + m[15]
                val d = view.project(origin.longitude, origin.latitude, x, y, up, out)
                if (d < view.near || d > far) continue
                assertEquals(d, cw, 1e-3 * d)
                // (a float matrix of a whole city: within a twentieth of a pixel on the screen)
                assertEquals(out[0], cx / cw, 0.1 / camera.width)
                assertEquals(out[1], cy / cw, 0.1 / camera.height)
                assertTrue("depth in range", cz / cw in -1.0..1.0)
            }
        }
    }

    @Test
    fun depthRunsFromTheNearestToTheFarthestGiven() {
        val view = view(cameras[1])
        val m = FloatArray(16)
        val origin = CityOrigin(cameras[1].longitude, cameras[1].latitude)
        val out = DoubleArray(2)
        val d = view.project(origin.longitude, origin.latitude, 0.0, 0.0, 0.0, out)
        view.matrix(origin.longitude, origin.latitude, 1.0, d, d * 2, m)
        // The map's middle lies at the nearest depth given: -1 in clip space.
        assertEquals(-1.0, (m[14] / m[15]).toDouble(), 1e-4)
    }

    @Test
    fun theEyeIsAboveTheTargetFlatAndBehindItTilted() {
        val flat = view(cameras[0])
        val eye = DoubleArray(3)
        flat.eyeIn(CityOrigin(cameras[0].longitude, cameras[0].latitude), eye)
        assertEquals(0.0, eye[0], 1e-6)
        assertEquals(0.0, eye[1], 1e-6)
        assertTrue(eye[2] > 100)
        // Tilted, looking north-east (bearing 33°): the eye stands south-west of the target, lower.
        val tilted = view(cameras[1])
        tilted.eyeIn(CityOrigin(cameras[1].longitude, cameras[1].latitude), eye)
        assertTrue(eye[0] < 0 && eye[1] < 0 && eye[1] < eye[0])
        assertTrue(eye[2] > 0)
    }

    @Test
    fun boxesOnTheScreenAreKeptAndThoseBehindTheEyeAreNot() {
        val range = DoubleArray(2)
        val camera = cameras[1]
        val view = view(camera)
        assertTrue(view.box(camera.longitude, camera.latitude, -20.0, -20.0, 20.0, 20.0, 0.0, 30.0, range))
        assertTrue(range[0] > 0 && range[1] >= range[0])
        // Far behind the camera (it looks north-east from the south-west).
        val behind = CityOrigin(camera.longitude - 0.06, camera.latitude - 0.05)
        assertFalse(view.box(behind.longitude, behind.latitude, -20.0, -20.0, 20.0, 20.0, 0.0, 30.0, range))
        // Off to the side of a map seen from straight above.
        val flat = view(cameras[0])
        assertFalse(
            flat.box(cameras[0].longitude + 0.02, cameras[0].latitude, -20.0, -20.0, 20.0, 20.0, 0.0, 30.0, range),
        )
    }

    @Test
    fun theMiddleIsGivenRoundAnOrigin() {
        val camera = cameras[2]
        val view = view(camera)
        val out = DoubleArray(2)
        val origin = CityOrigin(camera.longitude - 0.001, camera.latitude)
        view.middleIn(origin, out)
        assertEquals(origin.x(camera.longitude), out[0], 1e-9)
        assertEquals(0.0, out[1], 1e-9)
        assertTrue(out[0] in 70.0..80.0)
    }

    @Test
    fun originMetresAreTrueMetres() {
        val o = CityOrigin(8.54, 47.378)
        // 0.001° of longitude at 47.378° N is about 75.4 m; of latitude about 111.2 m.
        assertEquals(75.47, o.x(8.541), 0.2)
        assertEquals(111.2, o.y(47.379), 0.3)
        assertEquals(0.0, o.x(8.54), 1e-9)
    }

    @Test
    fun rulesFollowTheWebApp() {
        assertEquals(0f, DetailedRules.visibility(16.0, 2.0), 0f)
        assertEquals(0f, DetailedRules.visibility(14.0, 50.0), 0f)
        assertEquals(1f, DetailedRules.visibility(16.0, 40.0), 1e-6f)
        assertEquals(1.0, DetailedRules.rise(0, animate = false), 0.0)
        assertEquals(0.0, DetailedRules.rise(0, animate = true), 0.0)
        assertEquals(1.0, DetailedRules.rise(10_000, animate = true), 0.0)
        assertTrue(abs(DetailedRules.rise(225, animate = true) - 0.5) < 1e-9)
        assertEquals(1100.0, DetailedRules.radius(16.0, false), 1e-9)
        assertEquals(300.0, DetailedRules.radius(16.0, true), 1e-9)
        // The blocks step aside later than they come back, so a camera resting at the edge sets no filter twice.
        assertTrue(DetailedRules.STAND_LEAVE < DetailedRules.STAND)
    }
}
