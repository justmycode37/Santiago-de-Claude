package app.omniroute.santiago.map

import kante.v1.Line
import kante.v1.Mode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VehicleMeshTest {
    private fun stock(mode: Mode, operator: String = "", name: String = "") =
        VehicleBodies.forLine(Line.newBuilder().setMode(mode).setName(name).setOperator(operator).build())

    private fun view(bearing: Double = 0.0, pitch: Double = 45.0) = MapProjection3d(
        900, 1600, 2.0, 7.4391, 46.9488, 18.0, bearing, pitch, 36.86989764584402, 415.0, 599.0,
    )

    @Test fun fleetProfilesUseActualArticulationCentresInTravelOrder() {
        val bern = stock(Mode.MODE_TRAM, "BERNMOBIL", "6")
        assertEquals(7, bern.cars)
        assertTrue(bern.twoCabs)
        assertEquals(7.30, bern.joint(0) - bern.joint(1), 1e-8)
        assertEquals(7.35, bern.joint(6) - bern.joint(7), 1e-8)
        assertEquals(5, stock(Mode.MODE_TRAM, "BVB", "16").cars)
        assertEquals(7, stock(Mode.MODE_TRAM, "BVB", "8").cars)
        assertEquals(7, stock(Mode.MODE_TRAM, "Verkehrsbetriebe Zürich", "14").cars)
        assertEquals(5, stock(Mode.MODE_TRAM, "VBG", "12").cars)
        assertEquals(30.0, stock(Mode.MODE_METRO, "Transports publics région lausannoise", "M2").length, 0.0)
        assertEquals(12.0, stock(Mode.MODE_BUS, "CarPostal", "101").length, 0.0)
        assertEquals(18.3, stock(Mode.MODE_BUS).length, 1e-8)
        assertEquals(102.7, stock(Mode.MODE_RAIL).length, 1e-8)
        assertNull(stock(Mode.MODE_BOAT).design)
    }

    @Test fun stationAndVehicleProjectionsAgreeAtEveryPitch() {
        val frame = StationFrame(7.4391, 46.9488)
        for (angle in listOf(0.0, 15.0, 45.0, 60.0)) {
            val camera = view(127.0, angle)
            val vehicle = FloatArray(2)
            val station = FloatArray(2)
            val x = camera.east(frame.longitude(20.0))
            val y = camera.north(frame.latitude(11.0))
            assertTrue(camera.projectMetres(x, y, 4.1, vehicle, 0) > 0)
            val vertex = floatArrayOf(frame.x(20.0).toFloat(), frame.y(11.0).toFloat(), 4.1f)
            assertTrue(camera.project(frame, vertex, station, IntArray(1)))
            assertEquals(station[0], vehicle[0], 0.001f)
            assertEquals(station[1], vehicle[1], 0.001f)
        }
    }

    @Test fun allCabArrangementsAndDetailLevelsProduceBoundedVisibleTriangles() {
        val car = ProjectedCar()
        val mesh = VehicleMesh()
        val glass = 0xff1c2a3d.toInt()
        car.color = 0xffde2340.toInt()
        val bodies = listOf(
            stock(Mode.MODE_RAIL), stock(Mode.MODE_TRAM), stock(Mode.MODE_BUS),
            stock(Mode.MODE_BUS, "PostAuto"), stock(Mode.MODE_FUNICULAR),
        )
        for (body in bodies) for (i in 0 until body.cars) for (bearing in 0 until 360 step 15) {
            val camera = view(bearing.toDouble(), if (bearing % 2 == 0) 45.0 else 60.0)
            for (dp in listOf(3.0, 8.0, 60.0)) {
                val span = body.joint(i) - body.joint(i + 1)
                assertTrue(car.project(camera, body, i, dp, body.width, body.design!!.height,
                    -span / 2, 0.0, span / 2, 0.0))
                mesh.build(car, glass)
                assertTrue(car.depth > 0)
                assertEquals(0, mesh.count % 6)
                assertTrue(mesh.count in 6..mesh.vertices.size)
                assertTrue((0 until mesh.count).all { mesh.vertices[it].isFinite() })
                assertEquals(0, mesh.lineCount % 4)
                assertTrue(mesh.lineCount > 0)
                assertTrue(mesh.lineCount < car.hull.edges.size * 2)
            }
        }
    }

    @Test fun raisedCarriagesTaperAtTheCabAndHideWindowDetailInATunnel() {
        val train = stock(Mode.MODE_RAIL)
        val camera = view()
        val mesh = VehicleMesh()
        val car = ProjectedCar().apply { color = 0xffdd3344.toInt() }
        assertTrue(car.project(camera, train, 0, 100.0, 2.9, 4.1, -12.5, 0.0, 12.5, 0.0))
        assertTrue(car.hull.front)
        assertFalse(car.hull.rear)
        val stride = car.hull.stride
        val top = (stride / 2) * 3 + 2
        assertTrue(car.xyz[top] > car.xyz[top + 2 * stride * 3])
        val glass = 0xff1c2a3d.toInt()
        mesh.build(car, glass)
        assertTrue((0 until mesh.count / 2).any { mesh.colors[it] == glass })
        car.underground = true
        mesh.build(car, glass)
        assertFalse((0 until mesh.count / 2).any { mesh.colors[it] == glass })
    }

    @Test fun degenerateBehindCameraAndUnsupportedBodiesAreSkipped() {
        val train = stock(Mode.MODE_RAIL)
        val camera = view()
        val car = ProjectedCar()
        assertNotNull(train.design)
        assertFalse(car.project(camera, train, 0, 80.0, 2.9, 4.1, 0.0, 1.0, 0.0, 1.0))
        assertFalse(car.project(camera, train, 0, 80.0, 2.9, 4.1, 0.0, -4000.0, 24.0, -4000.0))
        assertFalse(car.project(camera, stock(Mode.MODE_BOAT), 0, 80.0, 8.0, 0.0, 0.0, 0.0, 50.0, 0.0))
    }

    @Test fun publishedDoorsAndRigidPartLengthsMatchWebFleetData() {
        val bern = stock(Mode.MODE_TRAM, "BERNMOBIL", "9")
        assertEquals(7, bern.doors?.size)
        assertEquals(2.2, bern.doors!![0], 1e-8)
        assertEquals(38.7, bern.doors!!.last(), 1e-8)
        assertNull(stock(Mode.MODE_TRAM, "BERNMOBIL", "6").doors)
        assertEquals(6, stock(Mode.MODE_TRAM, "BVB", "15").doors?.size)
        assertEquals(8, stock(Mode.MODE_TRAM, "BVB", "8").doors?.size)
        assertEquals(8, stock(Mode.MODE_TRAM, "VBZ", "11").doors?.size)
        assertNull(stock(Mode.MODE_TRAM, "VBG", "12").doors)

        for (body in listOf(bern, stock(Mode.MODE_RAIL), stock(Mode.MODE_BUS), stock(Mode.MODE_BUS, "PostAuto"))) {
            val parts = (0 until body.cars).sumOf { body.partLength(it) }
            assertEquals(body.length, parts + (body.cars - 1) * body.gap, 1e-8)
        }
    }

    @Test fun shadeVehicleDarkensTowardsBlackAndLightensTowardsWhite() {
        val sbbRed = 0xffeb0000.toInt()
        val darkened = shadeVehicle(sbbRed, 0.55f)
        assertEquals(129, (darkened ushr 16) and 255)
        assertEquals(0, (darkened ushr 8) and 255)
        assertEquals(0, darkened and 255)

        val lightened = shadeVehicle(sbbRed, 1.22f)
        assertEquals(239, (lightened ushr 16) and 255)
        assertEquals(56, (lightened ushr 8) and 255)
        assertEquals(56, lightened and 255)
    }

    @Test fun roofSegmentCoversRoofAndVisibleSides() {
        val train = stock(Mode.MODE_RAIL)
        val camera = view(bearing = 35.0, pitch = 45.0)
        val car = ProjectedCar().apply { color = 0xffeb0000.toInt() }
        assertTrue(car.project(camera, train, 0, 80.0, 2.9, 4.1, -12.5, 0.0, 12.5, 0.0))
        val seg = FloatArray(4)
        val half = car.roofSegment(seg, 0)
        assertTrue(seg.all { it.isFinite() })
        assertTrue(half > 1f)
        assertTrue(kotlin.math.hypot(seg[2] - seg[0], seg[3] - seg[1]) > 10f)
    }

    @Test fun tinyDetailStillShadesFacesAndEmitsSilhouetteOutline() {
        val bern = stock(Mode.MODE_TRAM, "BERNMOBIL", "9")
        val camera = view(bearing = 20.0, pitch = 45.0)
        val mesh = VehicleMesh()
        val glass = 0xff9fc3ea.toInt()
        val car = ProjectedCar().apply { color = 0xfffdc300.toInt() }
        val span = bern.joint(0) - bern.joint(1)
        assertTrue(car.project(camera, bern, 0, 3.0, bern.width, bern.design!!.height, -span / 2, 0.0, span / 2, 0.0))
        assertEquals(0, car.hull.detail)
        mesh.build(car, glass)
        val colors = (0 until mesh.count / 2).map { mesh.colors[it] }.toSet()
        assertTrue("tiny detail should shade roof and sides distinctly, got $colors", colors.size >= 2)
        assertFalse("tiny detail should not collapse to flat unshaded fill only", colors == setOf(car.color))
        assertTrue("tiny detail should still outline its silhouette", mesh.lineCount > 0)
    }

    @Test fun cityScaleShortCarriagesKeepWindowsShadingAndOutline() {
        val bern = stock(Mode.MODE_TRAM, "BERNMOBIL", "9")
        val bus = stock(Mode.MODE_BUS, "BERNMOBIL", "10")
        val camera = view(bearing = 0.0, pitch = 50.0)
        val mesh = VehicleMesh()
        val glass = 0xff9fc3ea.toInt()
        for ((body, carIndex, color) in listOf(
            Triple(bern, 2, 0xfffdc300.toInt()),
            Triple(bern, 0, 0xfffdc300.toInt()),
            Triple(bus, 1, 0xff00963f.toInt()),
        )) {
            val car = ProjectedCar().apply { this.color = color }
            val span = body.joint(carIndex) - body.joint(carIndex + 1)
            assertTrue(car.project(camera, body, carIndex, 6.0, body.width, body.design!!.height,
                -span / 2, 0.0, span / 2, 0.0))
            assertEquals(1, car.hull.detail)
            mesh.build(car, glass)
            val colors = (0 until mesh.count / 2).map { mesh.colors[it] }.toSet()
            assertTrue("expected window glass at 6 dp", glass in colors)
            assertTrue("expected shaded body faces alongside glass", (colors - glass).size >= 2)
            assertTrue("expected silhouette outline at 6 dp", mesh.lineCount > 0)
        }
    }
}
