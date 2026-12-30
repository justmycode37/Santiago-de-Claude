package app.omniroute.santiago.terrain

import java.io.File
import kotlin.math.abs
import kotlin.math.sqrt
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class BuildingLightingTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    private class FakeGl : ShaderApi {
        var next = 1
        val live = HashSet<Int>()
        val bound = ArrayList<Pair<Int, String>>()

        override fun createShader(type: Int) = next++.also { live += it }

        override fun shaderSource(shader: Int, source: String) = Unit

        override fun compileShader(shader: Int) = Unit

        override fun compiled(shader: Int) = true

        override fun shaderLog(shader: Int) = ""

        override fun deleteShader(shader: Int) {
            live -= shader
        }

        override fun createProgram() = next++.also { live += it }

        override fun attachShader(program: Int, shader: Int) = Unit

        override fun bindAttribute(program: Int, index: Int, name: String) {
            bound += index to name
        }

        override fun linkProgram(program: Int) = Unit

        override fun linked(program: Int) = true

        override fun programLog(program: Int) = ""

        override fun deleteProgram(program: Int) {
            live -= program
        }
    }

    private fun luminance(rgb: FloatArray): Double = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]

    private fun fixture(): ByteArray? {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val f = File(dir, "shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm")
            if (f.isFile) return f.readBytes()
            dir = dir.parentFile
        }
        return null
    }

    @Test
    fun buildingShadersDeclareAllBindingsWithoutEs2PrecisionOrExtensionHazards() {
        val gl = FakeGl()
        val r =
            ProgramBuilder.build(
                gl,
                BuildingShaders.VERTEX,
                BuildingShaders.FRAGMENT,
                listOf("aPos", "aLift", "aNormal"),
            )
        assertTrue(r is ProgramResult.Ok)
        assertEquals(listOf(0 to "aPos", 1 to "aLift", 2 to "aNormal"), gl.bound)
        assertEquals(setOf((r as ProgramResult.Ok).program), gl.live)

        val vs = BuildingShaders.VERTEX
        val fs = BuildingShaders.FRAGMENT
        assertTrue(fs.startsWith("precision mediump float;\n"))
        assertTrue(fs.contains(TerrainShaders.HAZE))
        assertTrue(fs.contains(TerrainShaders.SOLID_LIGHT))
        for (a in listOf("attribute vec3 aPos;", "attribute float aLift;", "attribute vec4 aNormal;")) {
            assertTrue("missing $a", vs.contains(a))
        }
        val vsUniforms = listOf("uMvp", "uFogCenter", "uFogRange", "uRise", "uEdge", "uEye", "uGeom", "uBudget")
        val fsUniforms = listOf("uWall", "uRoof", "uGround", "uLine", "uView", "uNight")
        for (u in vsUniforms) {
            assertTrue("VS missing $u", vs.contains("uniform ") && vs.contains(" $u;"))
            // GLSL ES 1.00 rejects a uniform declared in both vertex (highp) and fragment (mediump) shaders.
            assertFalse("uniform $u must not collide across stages", fs.contains(" $u;"))
        }
        for (u in fsUniforms) {
            assertTrue("FS missing $u", fs.contains(" $u;"))
            assertFalse("uniform $u must not collide across stages", vs.contains(" $u;"))
        }
        for (v in
            listOf(
                "varying vec3 vNormal;",
                "varying vec3 vToEye;",
                "varying float vHeight;",
                "varying float vFar;",
                "varying float vFog;",
            )) {
            assertTrue("VS missing $v", vs.contains(v))
            assertTrue("FS missing $v", fs.contains(v))
        }
        // Pure GLSL ES 1.00: no derivative extensions and no per-fragment loops.
        for (forbidden in listOf("#extension", "dFdx", "dFdy", "for (", "for(", "while (", "while(")) {
            assertFalse("VS must not contain $forbidden", vs.contains(forbidden))
            assertFalse("FS must not contain $forbidden", fs.contains(forbidden))
        }
    }

    @Test
    fun eyeFromMvpRecoversExactCameraEyeAcrossAngles() {
        for (pitch in listOf(12.0, 45.0, 62.0)) {
            for (bearing in listOf(0.0, 37.0, 145.0, 278.0)) {
                val cam =
                    TerrainCamera(
                        targetX = 185.0,
                        targetY = -420.0,
                        targetZ = 792.0,
                        zoom = 16.3,
                        pitchDeg = pitch,
                        bearingDeg = bearing,
                    )
                val mvp = Mat4.toFloat(cam.viewProjection(widthPx = 1080, heightPx = 2400, density = 3f))
                val expected = cam.eye(heightDp = 800.0)
                val actual = BuildingShaders.eyeFromMvp(mvp)
                for (k in 0..2) {
                    assertEquals("pitch=$pitch bearing=$bearing axis=$k", expected[k], actual[k].toDouble(), 0.05)
                }
            }
        }
        val fallback = BuildingShaders.eyeFromMvp(FloatArray(16), fallbackX = 12f, fallbackY = -34f)
        assertArrayEquals(floatArrayOf(12f, -34f, 1000f), fallback, 0f)
    }

    @Test
    fun oppositeWindingCoplanarTrianglesPackAndShadeIdentically() {
        // Two triangles forming one vertical SSE Bern facade, wound in opposite directions.
        val triA =
            floatArrayOf(
                0f,
                0f,
                700f,
                0f,
                0.8f,
                14f,
                3.8f,
                700f,
                0f,
                0.8f,
                14f,
                3.8f,
                700f,
                28f,
                0.8f,
            )
        val triB =
            floatArrayOf(
                0f,
                0f,
                700f,
                0f,
                0.8f,
                14f,
                3.8f,
                700f,
                28f,
                0.8f,
                0f,
                0f,
                700f,
                28f,
                0.8f,
            )
        val packedA = SolidPacker.packTriangleNormal(triA, 0)
        val packedB = SolidPacker.packTriangleNormal(triB, 0)
        assertEquals("Coplanar opposite-winding triangles must share identical packed normal", packedA, packedB)

        val nx = SolidPacker.unpackByte(packedA, 0).toDouble()
        val ny = SolidPacker.unpackByte(packedA, 1).toDouble()
        val nz = SolidPacker.unpackByte(packedA, 2).toDouble()
        val look = BuildingShaders.look(satellite = false, dark = false)
        val shadeFromPos = TerrainShaders.shadeSolid(nx, ny, nz, 30.0, -120.0, 80.0, 10.0, look.wall, look.roof)
        val shadeFromNeg = TerrainShaders.shadeSolid(-nx, -ny, -nz, 30.0, -120.0, 80.0, 10.0, look.wall, look.roof)
        assertArrayEquals(shadeFromPos, shadeFromNeg, 1e-6f)

        // Endianness helpers round-trip signed bytes cleanly on both byte orders.
        for (le in listOf(true, false)) {
            val p = SolidPacker.packBytes(-91, 0, 88, -127, littleEndian = le)
            assertEquals(-91, SolidPacker.unpackByte(p, 0, littleEndian = le))
            assertEquals(0, SolidPacker.unpackByte(p, 1, littleEndian = le))
            assertEquals(88, SolidPacker.unpackByte(p, 2, littleEndian = le))
            assertEquals(-127, SolidPacker.unpackByte(p, 3, littleEndian = le))
        }
    }

    @Test
    fun variedRoofsAndFourWallOrientationsSeparateCleanlyInModernAndHistoricBern() {
        val look = BuildingShaders.look(satellite = false, dark = false)
        // Camera looking NNE across Bern (comparable to probe17-bern-relief).
        val eyeX = -60.0
        val eyeY = -260.0
        val eyeZ = 220.0

        val flat20 = TerrainShaders.shadeSolid(0.0, 0.0, 1.0, eyeX, eyeY, eyeZ, 20.0, look.wall, look.roof)
        // Flat roofs must be neutral architectural stone (not sandy cream) and clearly darker than 0.906 3D relief
        // ground.
        val chroma = flat20.max() - flat20.min()
        assertTrue("flat roof chroma $chroma should stay neutral, not sandy", chroma < 0.025f)
        val flatLum = luminance(flat20)
        assertTrue("flat roof luminance $flatLum should separate from 0.906 relief ground", flatLum in 0.72..0.82)

        // Pitched and shallow roofs order monotonically from sunlit NW down to shaded SE at equal viewing angle,
        // without clipping.
        val roofNw35 = TerrainShaders.shadeSolid(-0.36, 0.44, 0.822, 0.0, 0.0, 300.0, 20.0, look.wall, look.roof)
        val roofN30 = TerrainShaders.shadeSolid(0.0, 0.50, 0.866, 0.0, 0.0, 300.0, 20.0, look.wall, look.roof)
        val roofW30 = TerrainShaders.shadeSolid(-0.50, 0.0, 0.866, 0.0, 0.0, 300.0, 20.0, look.wall, look.roof)
        val roofNw8 = TerrainShaders.shadeSolid(-0.09, 0.11, 0.990, 0.0, 0.0, 300.0, 20.0, look.wall, look.roof)
        val roofFlatOverhead = TerrainShaders.shadeSolid(0.0, 0.0, 1.0, 0.0, 0.0, 300.0, 20.0, look.wall, look.roof)
        val roofSe8 = TerrainShaders.shadeSolid(0.09, -0.11, 0.990, 0.0, 0.0, 300.0, 20.0, look.wall, look.roof)
        val roofE30 = TerrainShaders.shadeSolid(0.50, 0.0, 0.866, 0.0, 0.0, 300.0, 20.0, look.wall, look.roof)
        val roofS30 = TerrainShaders.shadeSolid(0.0, -0.50, 0.866, 0.0, 0.0, 300.0, 20.0, look.wall, look.roof)
        val roofSe35 = TerrainShaders.shadeSolid(0.36, -0.44, 0.822, 0.0, 0.0, 300.0, 20.0, look.wall, look.roof)

        assertTrue("NW sunlit roof must not clip to white", roofNw35.all { it < 0.985f })
        val orderedRoofs =
            listOf(roofNw35, roofN30, roofW30, roofNw8, roofFlatOverhead, roofSe8, roofE30, roofS30, roofSe35)
                .map(::luminance)
        for (i in 0 until orderedRoofs.lastIndex) {
            assertTrue(
                "roof[$i]=${orderedRoofs[i]} should exceed roof[${i + 1}]=${orderedRoofs[i + 1]}",
                orderedRoofs[i] > orderedRoofs[i + 1] + 0.012,
            )
        }
        assertTrue("shallow 8deg modern ridge must be legible", luminance(roofNw8) - luminance(roofSe8) > 0.08)

        // Grazing view-angle separation: a receding roof facet seen nearly edge-on darkens gently against one facing
        // the eye.
        val roofNReceding = TerrainShaders.shadeSolid(0.0, 0.50, 0.866, eyeX, eyeY, eyeZ, 20.0, look.wall, look.roof)
        assertTrue("grazing facet darkens softly", luminance(roofN30) > luminance(roofNReceding) + 0.03)

        // Modern Bern stepped flat roofs (station canopy -> podium -> recessed deck -> main block -> penthouse).
        val heights = listOf(4.5, 12.0, 18.0, 22.0, 27.0)
        val stepped = heights.map { h ->
            luminance(TerrainShaders.shadeSolid(0.0, 0.0, 1.0, eyeX, eyeY, eyeZ, h, look.wall, look.roof))
        }
        for (i in 0 until stepped.lastIndex) {
            assertTrue("stepped flat roof ${heights[i]}m -> ${heights[i + 1]}m", stepped[i + 1] > stepped[i] + 0.01)
        }
        assertTrue("tallest flat roof stays darker than 0.906 relief land", stepped.last() < 0.84)

        // All four 90-degree Bern block walls (each seen from an appropriate camera side) separate, including ENE vs
        // SSE shadow walls.
        val wallNnw =
            luminance(TerrainShaders.shadeSolid(-0.26, 0.966, 0.0, -50.0, 200.0, 120.0, 12.0, look.wall, look.roof))
        val wallWsw =
            luminance(TerrainShaders.shadeSolid(-0.966, -0.26, 0.0, -200.0, -50.0, 120.0, 12.0, look.wall, look.roof))
        val wallEne =
            luminance(TerrainShaders.shadeSolid(0.966, 0.26, 0.0, 200.0, 50.0, 120.0, 12.0, look.wall, look.roof))
        val wallSse =
            luminance(TerrainShaders.shadeSolid(0.26, -0.966, 0.0, 50.0, -200.0, 120.0, 12.0, look.wall, look.roof))
        assertTrue(
            "NNW ($wallNnw) > flat roof ($flatLum) > SSE ($wallSse)",
            wallNnw > flatLum + 0.08 && flatLum > wallSse + 0.12,
        )
        assertTrue(
            "NNW > WSW > ENE > SSE: $wallNnw, $wallWsw, $wallEne, $wallSse",
            wallNnw > wallWsw + 0.08 && wallWsw > wallEne + 0.08 && wallEne > wallSse + 0.03,
        )
    }

    @Test
    fun contactShadowStartsAtStreetLevelNotUndergroundSkirt() {
        val stretch = Mercator.stretch(46.948) // Bern
        val invStretch = (1.0 / stretch).toFloat()
        val skirtWorld = (BuildingShaders.SKIRT_METRES * stretch).toFloat()

        // Bottom of the 6 m underground skirt has aLift = 0; street contact (0 m above ground) has aLift = 6 * stretch.
        assertEquals(-6f, BuildingShaders.heightMetres(0f, 1f, invStretch), 1e-4f)
        assertEquals(0f, BuildingShaders.heightMetres(skirtWorld, 1f, invStretch), 1e-4f)
        assertEquals(20f, BuildingShaders.heightMetres(((20.0 + 6.0) * stretch).toFloat(), 1f, invStretch), 1e-3f)
        // Halfway through rising (scale = 0.5), the point currently crossing groundZ has 0.5 * aLift == skirtWorld ->
        // still 0 m!
        assertEquals(0f, BuildingShaders.heightMetres(skirtWorld * 2f, 0.5f, invStretch), 1e-4f)
        // Bridges (skirt = 0) never apply building foot darkening.
        assertEquals(18f, BuildingShaders.heightMetres(0f, 1f, invStretch, skirtMetres = 0f), 0f)

        val look = BuildingShaders.look(satellite = false, dark = false)
        val atStreet =
            luminance(TerrainShaders.shadeSolid(0.26, -0.966, 0.0, 40.0, -180.0, 110.0, 0.0, look.wall, look.roof))
        val atFirstStorey =
            luminance(TerrainShaders.shadeSolid(0.26, -0.966, 0.0, 40.0, -180.0, 110.0, 3.0, look.wall, look.roof))
        val atUpperWall =
            luminance(TerrainShaders.shadeSolid(0.26, -0.966, 0.0, 40.0, -180.0, 110.0, 12.0, look.wall, look.roof))
        assertEquals(0.78, atStreet / atUpperWall, 0.005)
        // More than half of the contact shadow recovers within the first 3 m above the street.
        assertTrue((atFirstStorey - atStreet) > 0.55 * (atUpperWall - atStreet))
    }

    @Test
    fun grazingPartyWallsReceiveBoundedBackBiasWhileFrontFacesAndCablesStayExact() {
        assertEquals(0.0, BuildingShaders.grazeDepthBias(0.25), 0.0)
        assertEquals(0.0, BuildingShaders.grazeDepthBias(0.85), 0.0)
        assertEquals(0.0, BuildingShaders.grazeDepthBias(0.01, isLine = true), 0.0)
        val partyWallBias = BuildingShaders.grazeDepthBias(0.03)
        // Must exceed one 16-bit NDC depth ULP (~3.05e-5) while staying strictly bounded (<= 6e-5).
        assertTrue("partyWallBias=$partyWallBias", partyWallBias in 3.5e-5..6.0e-5)
    }

    @Test
    fun satelliteDarkModeAndRealCellPreserveMeasuredGeometryAcrossChunkSplits() {
        for (mode in listOf(true to false, false to true)) {
            val look = BuildingShaders.look(satellite = mode.first, dark = mode.second)
            val night = if (mode.second && !mode.first) 1.0 else 0.0
            val litWall =
                luminance(
                    TerrainShaders.shadeSolid(-0.63, 0.77, 0.0, -140.0, 170.0, 90.0, 14.0, look.wall, look.roof, night),
                )
            val flatRoof =
                luminance(
                    TerrainShaders.shadeSolid(0.0, 0.0, 1.0, -140.0, 170.0, 90.0, 14.0, look.wall, look.roof, night),
                )
            val darkWall =
                luminance(
                    TerrainShaders.shadeSolid(0.63, -0.77, 0.0, 140.0, -170.0, 90.0, 14.0, look.wall, look.roof, night),
                )
            assertTrue(
                "mode=$mode: $litWall > $flatRoof > $darkWall",
                litWall > flatRoof + 0.04 && flatRoof > darkWall + 0.04,
            )
        }
        assertEquals(0f, BuildingShaders.look(satellite = true, dark = false).groundMix, 0f)

        val bytes = fixture()
        assumeTrue("fixture not found", bytes != null)
        val frame = WorldFrame(47.3975, 8.5263)
        val cell = CellBuildings.of(B3dm.parse(bytes!!), frame)
        val vertices = cell.ground(frame, { _, _ -> 400.0 })!!

        // Pack in one shot vs split right through the middle of a triangle (chunk = 17 floats, not divisible by 15).
        val whole = IntArray(vertices.size)
        SolidPacker.packChunk(vertices, 0, vertices.size, lines = false, kindByte = 127, out = whole)
        val chunked = IntArray(vertices.size)
        val part = IntArray(17)
        var offset = 0
        while (offset < vertices.size) {
            val size = minOf(17, vertices.size - offset)
            SolidPacker.packChunk(vertices, offset, size, lines = false, kindByte = 127, out = part)
            part.copyInto(chunked, destinationOffset = offset, startIndex = 0, endIndex = size)
            offset += size
        }
        assertArrayEquals("Chunk splits must produce bit-identical GPU buffers", whole, chunked)

        // Every measured x, y, foot z and lift float is preserved bit-for-bit; real roofs and walls are both detected.
        var roofFaces = 0
        var wallFaces = 0
        for (i in vertices.indices) {
            if (i % BuildingMesh.STRIDE != 4) {
                assertEquals(java.lang.Float.floatToRawIntBits(vertices[i]), whole[i])
            } else if ((i / BuildingMesh.STRIDE) % 3 == 0) {
                val nx = SolidPacker.unpackByte(whole[i], 0).toDouble()
                val ny = SolidPacker.unpackByte(whole[i], 1).toDouble()
                val nz = SolidPacker.unpackByte(whole[i], 2).toDouble()
                val len = sqrt(nx * nx + ny * ny + nz * nz)
                assertTrue("normal length $len", len in 110.0..130.0)
                if (abs(nz) / len > 0.7) roofFaces++ else if (abs(nz) / len < 0.2) wallFaces++
                assertEquals(127, SolidPacker.unpackByte(whole[i], 3))
            }
        }
        assertTrue(
            "expected real roof and wall triangles: roofs=$roofFaces walls=$wallFaces",
            roofFaces > 20 && wallFaces > 100,
        )
    }

    @Test
    fun budgetCutoffSoftensFarEdgeWithoutSinkingBuildingsUnderground() {
        val unclipped = BuildingShaders.budgetRange(950f, Float.POSITIVE_INFINITY)
        assertTrue(unclipped[0] >= 1e7f && unclipped[1] > unclipped[0])

        val band = BuildingShaders.budgetRange(nearEyeFlat = 950f, cutoff = 2650f)
        // Front half of visible depth (foreground through target) stays completely untouched; smoothstep band is
        // well-ordered.
        assertTrue(
            "band=${band.contentToString()}",
            band[0] >= 950f + (2650f - 950f) * 0.5f && band[1] == 2650f && band[1] - band[0] >= 180f,
        )
        val tight = BuildingShaders.budgetRange(nearEyeFlat = 1200f, cutoff = 1220f)
        assertTrue("tight=${tight.contentToString()}", tight[1] > tight[0] + 30f)

        val stretch = Mercator.stretch(46.948)
        val invStretch = (1.0 / stretch).toFloat()
        val skirtWorld = (BuildingShaders.SKIRT_METRES * stretch).toFloat()
        // Newly available neighbours must not change the height of the roof.
        assertTrue(BuildingShaders.VERTEX.contains("float lift = aLift * scale;"))
        assertEquals(0f, BuildingShaders.heightMetres(skirtWorld, 1f, invStretch), 1e-4f)
        for (h in listOf(2.0, 6.0, 14.0, 28.0)) {
            val liftWorld = ((h + BuildingShaders.SKIRT_METRES) * stretch).toFloat()
            assertEquals(h.toFloat(), BuildingShaders.heightMetres(liftWorld, 1f, invStretch), 1e-3f)
        }
    }
}
