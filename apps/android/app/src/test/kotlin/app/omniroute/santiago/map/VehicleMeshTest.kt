package app.omniroute.santiago.map

import kante.v1.Line
import kante.v1.Mode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VehicleMeshTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()

    private fun stock(mode: Mode, operator: String = "", name: String = "") =
        VehicleBodies.forLine(Line.newBuilder().setMode(mode).setName(name).setOperator(operator).build())

    private fun view(bearing: Double = 0.0, pitch: Double = 45.0) =
        MapProjection3d(
            900,
            1600,
            2.0,
            7.4391,
            46.9488,
            18.0,
            bearing,
            pitch,
            36.86989764584402,
            415.0,
            599.0,
        )

    @Test
    fun fleetProfilesUseActualArticulationCentresInTravelOrder() {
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

    @Test
    fun stationAndVehicleProjectionsAgreeAtEveryPitch() {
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

    @Test
    fun publishedDoorsAndRigidPartLengthsMatchWebFleetData() {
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

    @Test
    fun shadeVehicleDarkensTowardsBlackAndLightensTowardsWhite() {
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
}
