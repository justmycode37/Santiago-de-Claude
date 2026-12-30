package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationTrain.Coach
import app.omniroute.santiago.stations.StationTrain.CoachKind
import kotlin.math.abs
import kotlin.math.sqrt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Focused geometry and efficiency invariants for [StationCoachMesh]. */
class StationCoachMeshTest {
    @get:org.junit.Rule val formationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val F
        get() = StationRouterTest.F

    @Test
    fun allDoubleDeckDeclassedFormationHasCleanWindingNoDupesAndBudgetHeadroom() {
        val coaches =
            listOf(
                Coach(11, 1, listOf("A"), declassed = true),
                Coach(12, 12, listOf("A")),
                Coach(13, 2, listOf("B"), recommended = true),
                Coach(14, 1, listOf("B"), declassed = true),
                Coach(15, 2, listOf("C")),
            )
        val t = requireNotNull(StationTrain.layout(F, "1", coaches, listOf("A", "B", "C")))
        val mesh = StationTrain.mesh(F, t, StationPalette.LIGHT, selected = 2, focusSector = "B")
        assertEquals(0, mesh.vertexCount % 3)
        val tris = mesh.vertexCount / 3
        assertTrue("all-DD declassed formation $tris tris exceeds 450/car headroom", tris < t.cars.size * 450)

        val seen = HashSet<String>(tris)
        var wheelFaces = 0
        var lampLensTris = 0
        for (ti in 0 until tris) {
            val o0 = (ti * 3) * MeshData.STRIDE
            val o1 = (ti * 3 + 1) * MeshData.STRIDE
            val o2 = (ti * 3 + 2) * MeshData.STRIDE
            val x0 = mesh.data[o0]
            val y0 = mesh.data[o0 + 1]
            val z0 = mesh.data[o0 + 2]
            val x1 = mesh.data[o1]
            val y1 = mesh.data[o1 + 1]
            val z1 = mesh.data[o1 + 2]
            val x2 = mesh.data[o2]
            val y2 = mesh.data[o2 + 1]
            val z2 = mesh.data[o2 + 2]
            val ux = x1 - x0
            val uy = y1 - y0
            val uz = z1 - z0
            val vx = x2 - x0
            val vy = y2 - y0
            val vz = z2 - z0
            val cx = uy * vz - uz * vy
            val cy = uz * vx - ux * vz
            val cz = ux * vy - uy * vx
            val cl = sqrt(cx * cx + cy * cy + cz * cz)
            assertTrue("degenerate triangle $ti", cl.isFinite() && cl > 1e-6f)

            val anx = (mesh.data[o0 + 3] + mesh.data[o1 + 3] + mesh.data[o2 + 3]) / 3f
            val any = (mesh.data[o0 + 4] + mesh.data[o1 + 4] + mesh.data[o2 + 4]) / 3f
            val anz = (mesh.data[o0 + 5] + mesh.data[o1 + 5] + mesh.data[o2 + 5]) / 3f
            val al = sqrt(anx * anx + any * any + anz * anz)
            val align = (cx * anx + cy * any + cz * anz) / (cl * al)
            assertTrue("inverted triangle $ti (align=$align)", align > 0.8f)

            val key =
                listOf(
                        "%.3f,%.3f,%.3f".format(x0, y0, z0),
                        "%.3f,%.3f,%.3f".format(x1, y1, z1),
                        "%.3f,%.3f,%.3f".format(x2, y2, z2),
                    )
                    .sorted()
                    .joinToString("|")
            assertTrue("duplicate coplanar triangle $ti", seen.add(key))

            // Exposed outer steel wheel faces sit at lat = gauge + 0.09 (0.81 m from track centreline y = 22)
            val lat = abs(z0 - (-22f))
            if (y0 < -0.45f && lat in 0.78f..0.84f && mesh.data[o0 + 6] in 0.30f..0.40f) wheelFaces++
            // Only the 3 front headlight lenses per cab end are unlit cream-white (6 tris per cab end -> 12 for 2 ends)
            if (
                mesh.data[o0 + 12] >= 6.5f &&
                    mesh.data[o0 + 6] > 0.95f &&
                    mesh.data[o0 + 7] > 0.95f &&
                    mesh.data[o0 + 8] > 0.85f
            ) {
                lampLensTris++
            }
        }
        assertTrue("expected exposed wheel faces, got $wheelFaces", wheelFaces >= t.cars.size * 16)
        assertEquals("expected 6 unlit front lens tris per cab end (2 ends)", 12, lampLensTris)
    }

    @Test
    fun locomotiveAndLuggageKeepValidMeshWithoutExcessiveGeometry() {
        val coaches =
            listOf(
                Coach(null, null, listOf("A"), kind = CoachKind.LOCO),
                Coach(1, null, listOf("B"), kind = CoachKind.LUGGAGE),
                Coach(2, null, listOf("C"), kind = CoachKind.SLEEPER),
            )
        val t = requireNotNull(StationTrain.layout(F, "1", coaches, listOf("A", "B", "C")))
        val mesh = StationTrain.mesh(F, t, StationPalette.DARK)
        assertEquals(0, mesh.vertexCount % 3)
        val tris = mesh.vertexCount / 3
        assertTrue("loco+luggage+sleeper $tris tris exceeds budget", tris < t.cars.size * 500)
    }
}
