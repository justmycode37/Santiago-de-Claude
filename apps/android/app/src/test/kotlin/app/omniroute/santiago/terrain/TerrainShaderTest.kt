package app.omniroute.santiago.terrain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TerrainShaderTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    private class FakeGl(val failCompile: Int? = null, val failLink: Boolean = false, val log: String = "") :
        ShaderApi {
        var next = 1
        val live = HashSet<Int>()
        val bound = ArrayList<Pair<Int, String>>()
        val types = HashMap<Int, Int>()

        override fun createShader(type: Int) =
            next++.also {
                live += it
                types[it] = type
            }

        override fun shaderSource(shader: Int, source: String) = Unit

        override fun compileShader(shader: Int) = Unit

        override fun compiled(shader: Int) = types[shader] != failCompile

        override fun shaderLog(shader: Int) = log

        override fun deleteShader(shader: Int) {
            live -= shader
        }

        override fun createProgram() = next++.also { live += it }

        override fun attachShader(program: Int, shader: Int) = Unit

        override fun bindAttribute(program: Int, index: Int, name: String) {
            bound += index to name
        }

        override fun linkProgram(program: Int) = Unit

        override fun linked(program: Int) = !failLink

        override fun programLog(program: Int) = log

        override fun deleteProgram(program: Int) {
            live -= program
        }
    }

    @Test
    fun buildsAndBindsAttributesInOrder() {
        val gl = FakeGl()
        val r =
            ProgramBuilder.build(
                gl,
                TerrainShaders.TERRAIN_VERTEX,
                TerrainShaders.TERRAIN_FRAGMENT,
                listOf("aPos", "aUv", "aNormal"),
            )
        assertTrue(r is ProgramResult.Ok)
        assertEquals(listOf(0 to "aPos", 1 to "aUv", 2 to "aNormal"), gl.bound)
        assertEquals(setOf((r as ProgramResult.Ok).program), gl.live) // shaders freed after linking
    }

    @Test
    fun compileErrorsAreReportedAndFreed() {
        val gl =
            FakeGl(
                failCompile = GL_FRAGMENT_SHADER,
                log = "\n\n0:3: 'mod' : no matching overloaded function found\nmore\n",
            )
        val r = ProgramBuilder.build(gl, "v", "f", emptyList()) as ProgramResult.Error
        assertEquals("fragment", r.stage)
        assertEquals("0:3: 'mod' : no matching overloaded function found", r.log)
        assertTrue(gl.live.isEmpty())
    }

    @Test
    fun linkErrorsAreReportedAndFreed() {
        val gl = FakeGl(failLink = true)
        val r = ProgramBuilder.build(gl, "v", "f", listOf("aPos")) as ProgramResult.Error
        assertEquals("link", r.stage)
        assertEquals("no driver log", r.log)
        assertTrue(gl.live.isEmpty())
    }

    @Test
    fun longLogsAreCut() {
        assertEquals(200, ProgramBuilder.clean("x".repeat(5000)).length)
    }

    @Test
    fun shadersDeclareWhatTheRendererBinds() {
        for (a in listOf("aPos", "aUv", "aNormal")) assertTrue(
            a,
            TerrainShaders.TERRAIN_VERTEX.contains("attribute") && TerrainShaders.TERRAIN_VERTEX.contains(a),
        )
        for (u in listOf("uMvp", "uFogCenter", "uFogRange", "uUv", "uUv2")) assertTrue(
            u,
            TerrainShaders.TERRAIN_VERTEX.contains(u),
        )
        for (u in listOf("uTex", "uUnder", "uFade", "uLight", "uShade", "uView", "haze()")) assertTrue(
            u,
            TerrainShaders.TERRAIN_FRAGMENT.contains(u),
        )
        for (v in listOf("varying vec2 vUv;", "varying vec2 vUv2;", "varying vec3 vNormal;", "varying float vFog;")) {
            assertTrue("vertex $v", TerrainShaders.TERRAIN_VERTEX.contains(v))
            assertTrue("fragment $v", TerrainShaders.TERRAIN_FRAGMENT.contains(v))
        }
        for (u in listOf("uFogCenter", "uFogRange")) assertTrue(u, TerrainShaders.LINE_VERTEX.contains(u))
        assertTrue(
            TerrainShaders.SKY_FRAGMENT.contains("precision mediump float") &&
                TerrainShaders.SKY_FRAGMENT.contains("uView"),
        )
        assertTrue(TerrainShaders.SKY_VERTEX.contains("aPos"))
        for (u in listOf("uMvp", "uHalfWidth", "uLift", "aDir", "aSide", "aDist")) assertTrue(
            u,
            TerrainShaders.LINE_VERTEX.contains(u),
        )
        for (u in listOf("uColor", "uDash")) assertTrue(u, TerrainShaders.LINE_FRAGMENT.contains(u))
        // GLSL ES 1.00 fragment shaders must choose a float precision.
        assertTrue(TerrainShaders.TERRAIN_FRAGMENT.contains("precision mediump float"))
        assertTrue(TerrainShaders.LINE_FRAGMENT.contains("precision mediump float"))
    }

    @Test
    fun meshIsWatertightWithSkirts() {
        val frame = WorldFrame(46.5, 8.0)
        val tile = TileMath.tile(frame.ox, frame.oy, 14)
        val grid = 8
        val data = TileMesh.build(frame, tile, grid) { x, y -> 1000.0 + x * 0.01 + y * 0.02 }!!
        assertEquals(TileMesh.vertexCount(grid) * TileMesh.STRIDE, data.size)
        val idx = TileMesh.indices(grid)
        assertEquals(grid * grid * 6 + 4 * grid * 6, idx.size)
        assertTrue(idx.all { it in 0 until TileMesh.vertexCount(grid) })
        val b = TileMath.bounds(tile, frame)
        assertEquals(b[0], data[0].toDouble(), 0.01)
        assertEquals(b[1], data[1].toDouble(), 0.01)
        assertEquals(0f, data[3])
        assertEquals(0f, data[4])
        val last = ((grid + 1) * (grid + 1) - 1) * TileMesh.STRIDE
        assertEquals(1f, data[last + 3])
        assertEquals(1f, data[last + 4])
        // Normals are unit length and tilt against the slope (height grows east, so the normal leans west).
        assertEquals(1.0, Math.sqrt((data[5] * data[5] + data[6] * data[6] + data[7] * data[7]).toDouble()), 1e-5)
        assertTrue(data[5] < 0)
        // Skirt vertices hang below their edge.
        val skirt = (grid + 1) * (grid + 1) * TileMesh.STRIDE
        assertTrue(data[skirt + 2] < data[2])
    }

    @Test
    fun meshWithAnUnknownHeightIsNotBuilt() {
        val frame = WorldFrame(46.5, 8.0)
        val tile = TileMath.tile(frame.ox, frame.oy, 14)
        var n = 0
        assertEquals(null, TileMesh.build(frame, tile, 4) { _, _ -> if (n++ == 7) null else 10.0 })
    }

    @Test
    fun highTierMeshFitsShortIndicesAndDeepSkirtClosesMixedLodSteps() {
        val frame = WorldFrame(46.5, 8.0)
        val tile = TileMath.tile(frame.ox, frame.oy, 15)
        for (tier in TerrainTier.entries) {
            val g = tier.grid
            val count = TileMesh.vertexCount(g)
            assertTrue("grid $g fits 16-bit signed short", count <= Short.MAX_VALUE)
            val idx = TileMesh.indices(g)
            assertTrue(idx.all { it.toInt() in 0 until count })
        }
        val g = TerrainTier.HIGH.grid
        val data = TileMesh.build(frame, tile, g) { _, _ -> 1200.0 }!!
        val b = TileMath.bounds(tile, frame)
        // Row-wise Mercator stretch matches frame.z at every corner.
        assertEquals(frame.z(1200.0, b[1]), data[2].toDouble(), 0.05)
        val skirtStart = (g + 1) * (g + 1) * TileMesh.STRIDE
        val drop = data[2] - data[skirtStart + 2]
        assertTrue("skirt $drop should cover mixed-level neighbour step", drop >= (b[2] - b[0]) * 0.08 - 1e-2)
    }
}
