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
            for (dp in listOf(8.0, 16.0, 60.0)) {
                val span = body.joint(i) - body.joint(i + 1)
                assertTrue(car.project(camera, body, i, dp, body.width, body.design!!.height,
                    -span / 2, 0.0, span / 2, 0.0))
                mesh.build(car, glass)
                assertTrue(car.depth > 0)
                assertEquals(0, mesh.count % 6)
                assertTrue(mesh.count in 6..mesh.vertices.size)
                assertTrue((0 until mesh.count).all { mesh.vertices[it].isFinite() })
                assertEquals(0, mesh.lineCount % 4)
                if (dp < 10) assertEquals(0, mesh.lineCount) else {
                    assertTrue(mesh.lineCount > 0)
                    assertTrue(mesh.lineCount < car.hull.edges.size * 2)
                }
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
}
