package app.omniroute.santiago.terrain

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.bridges.RealBridge
import app.omniroute.santiago.bridges.DeckIndex
import app.omniroute.santiago.bridges.DeckProfile
import app.omniroute.santiago.map.contains
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Vehicle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class TerrainFleetTest {
    private val frame = WorldFrame(47.37, 8.54)
    private val ground = 400.0

    private fun vehicle(mode: Mode, lat: Double = 47.37, lon: Double = 8.54, category: String = "", name: String = "31") =
        Vehicle.newBuilder().setLine(Line.newBuilder().setMode(mode).setName(name).setCategory(category).setOperator("VBZ"))
            .setFrom(coord(lat, lon)).setTo(coord(lat + 0.003, lon)).setDep(100).setArr(160).setFrac(0.5f).build()

    private fun camera(lat: Double = 47.3715, lon: Double = 8.54, zoom: Double = 17.0, pitch: Double = 60.0): TerrainCamera {
        val y = frame.y(lat)
        return TerrainCamera(frame.x(lon), y, frame.z(ground, y), zoom, pitch, 0.0)
    }

    private fun matrix(cam: TerrainCamera) = cam.viewProjection(1080, 2000, 2.75f).let { m -> FloatArray(16) { m[it].toFloat() } }

    private fun entries(vararg v: Vehicle, received: Long = 0L) =
        TerrainFleetMotions().update(v.toList(), 130, 47.3715, 8.54, 900.0, 120, received)

    private val flat: (Double, Double, Boolean) -> Double? = { _, _, _ -> ground }

    @Test fun streamWindowIsStableOnRotationAndStopsOnZoomOut() {
        val cam = camera()
        val a = requireNotNull(TerrainFleetRules.area(cam, frame))
        assertTrue(a.contains(coord(47.3715, 8.54)))
        assertEquals(a, TerrainFleetRules.area(cam.rotateBy(87.0).panBy(1.0, 1.0), frame))
        assertEquals(null, TerrainFleetRules.area(camera(zoom = 14.99), frame))
        assertEquals(null, TerrainFleetRules.area(camera(pitch = 0.0), frame))
        assertFalse(a == TerrainFleetRules.area(camera(lat = 47.39), frame))
    }

    @Test fun roadBridgeLiftsABusButNotTheBoatBeneathItOrACrossingBus() {
        val cam = camera()
        fun street(along: Boolean): DeckIndex {
            val lon = if (along) doubleArrayOf(8.54, 8.54) else doubleArrayOf(8.539, 8.541)
            val lat = if (along) doubleArrayOf(47.37, 47.373) else doubleArrayOf(47.3715, 47.3715)
            val b = RealBridge(1, "road", null, lon, lat, doubleArrayOf(414.0, 414.0), doubleArrayOf(0.0, 334.0))
            return DeckIndex.Builder().apply { add(b, DeckProfile(false, false, false) { 414.0 }) }.build()
        }
        fun lowest(mode: Mode, along: Boolean): Double {
            val mesh = TerrainFleetGeometry()
            mesh.build(entries(vehicle(mode)), frame, cam, matrix(cam), flat, 130.0, 1000, decks = street(along))
            assertTrue(mesh.triangleVertices > 0)
            return (0 until mesh.triangleVertices).minOf { mesh.triangles[it * TerrainFleetGeometry.STRIDE + 2] }.toDouble()
        }
        assertEquals(frame.z(414.0, cam.targetY), lowest(Mode.MODE_BUS, true), 0.06)
        assertEquals(frame.z(ground, cam.targetY), lowest(Mode.MODE_BUS, false), 0.06)
        assertEquals(frame.z(ground, cam.targetY), lowest(Mode.MODE_BOAT, true), 0.06)
    }

    @Test fun showsBodiesOnlyInACloseTiltedView() {
        assertTrue(TerrainFleetRules.visible(camera()))
        assertFalse(TerrainFleetRules.visible(camera(pitch = 0.0)))
        assertFalse(TerrainFleetRules.visible(camera(zoom = 14.0)))
        assertTrue(TerrainFleetRules.maxCars(true) < TerrainFleetRules.maxCars(false))
    }

    @Test fun readsLineColoursWithoutAndroidGraphics() {
        assertEquals(0x12abef, FleetEntry.parseRgb("#12ABEF"))
        assertEquals(0x112233, FleetEntry.parseRgb("#123"))
        assertEquals(0x12abef, FleetEntry.parseRgb("#ff12abef"))
        assertEquals(0x5a6270, FleetEntry.parseRgb("nonsense"))
    }

    @Test fun standsABusOnTheGroundAlongItsHeadingAndKeepsAnimatingWhileItMoves() {
        val cam = camera()
        val mesh = TerrainFleetGeometry()
        val moving = mesh.build(entries(vehicle(Mode.MODE_BUS)), frame, cam, matrix(cam), flat, 130.0, 1000L)
        assertTrue(moving)
        assertEquals(1, mesh.vehicles)
        assertEquals(2, mesh.cars)
        assertTrue(mesh.triangleVertices > 0 && mesh.lineVertices > 0)
        var minX = Double.MAX_VALUE; var maxX = -Double.MAX_VALUE
        var minY = Double.MAX_VALUE; var maxY = -Double.MAX_VALUE
        var minZ = Double.MAX_VALUE; var maxZ = -Double.MAX_VALUE
        val s = TerrainFleetGeometry.STRIDE
        for (i in 0 until mesh.triangleVertices) {
            val x = mesh.triangles[i * s].toDouble(); val y = mesh.triangles[i * s + 1].toDouble(); val z = mesh.triangles[i * s + 2].toDouble()
            minX = minOf(minX, x); maxX = maxOf(maxX, x)
            minY = minOf(minY, y); maxY = maxOf(maxY, y)
            minZ = minOf(minZ, z); maxZ = maxOf(maxZ, z)
            assertEquals(1f, mesh.triangles[i * s + 6], 0f)
        }
        val stretch = Mercator.stretch(47.3715)
        // Heading north: about 18 m long (10.5 + 7.2 + gap) and 2.55 m wide, standing 3.1 m on the ground.
        assertEquals(18.3, (maxY - minY) / stretch, 0.5)
        assertEquals(2.55, (maxX - minX) / stretch, 0.05)
        assertEquals(frame.z(ground, cam.targetY), minZ, 0.05)
        assertEquals(3.1, (maxZ - minZ) / stretch, 0.05)
        // After arrival it stands still: no more frame-rate redraws.
        assertFalse(mesh.build(entries(vehicle(Mode.MODE_BUS)), frame, cam, matrix(cam), flat, 200.0, 1000L))
    }

    @Test fun drawsNothingOverUnloadedLandOutOfViewOrPastExpiry() {
        val cam = camera()
        val mesh = TerrainFleetGeometry()
        val list = entries(vehicle(Mode.MODE_TRAM))
        mesh.build(list, frame, cam, matrix(cam), { _, _, _ -> null }, 130.0, 0L)
        assertEquals(0, mesh.triangleVertices)
        val away = camera(lat = 47.41)
        mesh.build(list, frame, away, matrix(away), flat, 130.0, 0L)
        assertEquals(0, mesh.cars)
        mesh.build(list, frame, cam, matrix(cam), flat, 130.0, 121_000L)
        assertEquals(0, mesh.cars)
        // Dimmed after 45 s, as on the main map.
        mesh.build(list, frame, cam, matrix(cam), flat, 130.0, 50_000L)
        assertEquals(135f / 255f, mesh.triangles[6], 1e-6f)
    }

    @Test fun borrowsANeighboursHeightForAJointOverMissingLand() {
        val cam = camera()
        val mesh = TerrainFleetGeometry()
        val north = 47.3715
        mesh.build(entries(vehicle(Mode.MODE_BUS)), frame, cam, matrix(cam),
            { _, lat, _ -> if (lat > north) ground else null }, 130.0, 0L)
        assertEquals(2, mesh.cars)
        var minZ = Double.MAX_VALUE
        for (i in 0 until mesh.triangleVertices) minZ = minOf(minZ, mesh.triangles[i * TerrainFleetGeometry.STRIDE + 2].toDouble())
        assertEquals(frame.z(ground, cam.targetY), minZ, 0.05)
    }

    @Test fun staysInsideItsBoundedBuffersAndCarLimit() {
        val cam = camera(zoom = 16.0)
        val buses = Array(30) { vehicle(Mode.MODE_BUS, lon = 8.5395 + it * 0.00004) }
        val small = TerrainFleetGeometry(maxCars = 5)
        small.build(TerrainFleetMotions().update(buses.toList(), 130, 47.3715, 8.54, 1500.0, 120, 0L),
            frame, cam, matrix(cam), flat, 130.0, 0L)
        assertTrue(small.cars <= 5)
        assertTrue(small.triangleVertices <= 5 * FLEET_CAR_TRIANGLE_VERTICES)
        // A twelve-coach express is drawn whole or not at all.
        val express = TerrainFleetMotions().update(listOf(vehicle(Mode.MODE_RAIL, category = "IC", name = "IC1")),
            130, 47.3715, 8.54, 1500.0, 120, 0L)
        val mesh = TerrainFleetGeometry()
        mesh.build(express, frame, cam, matrix(cam), flat, 130.0, 0L, carLimit = 6)
        assertEquals(0, mesh.cars)
        mesh.build(express, frame, cam, matrix(cam), flat, 130.0, 0L)
        assertTrue(mesh.cars in 1..12)
        for (i in 0 until mesh.triangleVertices * TerrainFleetGeometry.STRIDE) assertTrue(mesh.triangles[i].isFinite())
    }

    @Test fun keepsMotionsForAListAndRebuildsForANewOneNearestFirst() {
        val motions = TerrainFleetMotions()
        val list = listOf(vehicle(Mode.MODE_BUS, lat = 47.38), vehicle(Mode.MODE_TRAM), vehicle(Mode.MODE_BUS, lat = 47.6))
        val first = motions.update(list, 130, 47.37, 8.54, 900.0, 120, 0L)
        assertEquals(2, first.size)
        assertEquals(Mode.MODE_TRAM, first[0].motion.vehicle.line.mode)
        assertSame(first, motions.update(list, 130, 47.3701, 8.54, 900.0, 120, 500L))
        assertEquals(0L, first[0].receivedAt)
        val next = motions.update(list.toList(), 131, 47.37, 8.54, 900.0, 1, 2000L)
        assertEquals(1, next.size)
        assertEquals(2000L, next[0].receivedAt)
    }

    @Test fun cullsSpheresOutsideTheFrustumCheaply() {
        val cam = camera()
        val m = matrix(cam)
        assertTrue(TerrainFleetGeometry.inView(m, cam.targetX, cam.targetY, cam.targetZ, 5.0))
        // Behind the camera (bearing 0 looks north, so far south is behind) and far to one side.
        assertFalse(TerrainFleetGeometry.inView(m, cam.targetX, cam.targetY - 20_000, cam.targetZ, 5.0))
        assertFalse(TerrainFleetGeometry.inView(m, cam.targetX + 5_000, cam.targetY, cam.targetZ, 5.0))
        assertTrue(abs(TerrainFleetGeometry.clipW(m, cam.targetX, cam.targetY, cam.targetZ)) > 0)
    }
}
