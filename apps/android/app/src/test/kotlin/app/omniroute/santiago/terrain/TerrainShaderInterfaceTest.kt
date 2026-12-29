package app.omniroute.santiago.terrain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * GLSL ES 1.00 link rules the host cannot check by compiling: a uniform declared in both stages must have the same type
 * and precision (vertex floats default to highp, fragment ones here to mediump, so sharing one fails to link on many
 * phones), and every varying the fragment stage reads must be written by the vertex stage with the same type.
 */
class TerrainShaderInterfaceTest {
    private val decl =
        Regex("""^\s*(uniform|varying)\s+(?:(lowp|mediump|highp)\s+)?(\w+)\s+(\w+)\s*;""", RegexOption.MULTILINE)

    private class Decl(val precision: String?, val type: String)

    private fun declared(source: String, kind: String): Map<String, Decl> =
        decl
            .findAll(source)
            .filter { it.groupValues[1] == kind }
            .associate { it.groupValues[4] to Decl(it.groupValues[2].ifEmpty { null }, it.groupValues[3]) }

    private val programs =
        mapOf(
            "terrain" to (TerrainShaders.TERRAIN_VERTEX to TerrainShaders.TERRAIN_FRAGMENT),
            "line" to (TerrainShaders.LINE_VERTEX to TerrainShaders.LINE_FRAGMENT),
            "sky" to (TerrainShaders.SKY_VERTEX to TerrainShaders.SKY_FRAGMENT),
        )

    @Test
    fun uniformsSharedBetweenStagesWouldNotLink() {
        for ((name, stages) in programs) {
            val vertex = declared(stages.first, "uniform")
            val fragment = declared(stages.second, "uniform")
            for (shared in vertex.keys intersect fragment.keys) {
                val v = vertex.getValue(shared)
                val f = fragment.getValue(shared)
                assertEquals("$name: $shared type", v.type, f.type)
                // Without explicit, equal precision on both sides the defaults differ for floats.
                val floaty =
                    !v.type.startsWith("sampler") &&
                        !v.type.startsWith("int") &&
                        !v.type.startsWith("bool") &&
                        !v.type.startsWith("ivec") &&
                        !v.type.startsWith("bvec")
                if (floaty)
                    assertTrue(
                        "$name: $shared needs one explicit precision in both stages",
                        v.precision != null && v.precision == f.precision,
                    )
            }
        }
    }

    @Test
    fun everyVaryingReadIsWrittenWithTheSameType() {
        for ((name, stages) in programs) {
            val vertex = declared(stages.first, "varying")
            val fragment = declared(stages.second, "varying")
            for ((v, d) in fragment) {
                val written = vertex[v]
                assertTrue("$name: $v read but not declared in the vertex shader", written != null)
                assertEquals("$name: $v type", written!!.type, d.type)
                assertTrue("$name: $v never assigned", Regex("""\b$v\s*=""").containsMatchIn(stages.first))
            }
        }
    }

    @Test
    fun parserSeesTheDeclarations() {
        // Guards the two tests above against a regex that silently matches nothing.
        assertTrue(
            declared(TerrainShaders.TERRAIN_FRAGMENT, "uniform")
                .keys
                .containsAll(listOf("uTex", "uUnder", "uFade", "uView")),
        )
        assertTrue(
            declared(TerrainShaders.TERRAIN_VERTEX, "varying")
                .keys
                .containsAll(listOf("vUv", "vUv2", "vNormal", "vFog")),
        )
        assertTrue(declared(TerrainShaders.LINE_FRAGMENT, "varying").keys.containsAll(listOf("vSide", "vDist", "vFog")))
    }
}
