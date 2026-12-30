package app.omniroute.santiago.stations

import javax.microedition.khronos.egl.EGL10
import kotlin.math.floor
import kotlin.math.pow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pure-logic tests for [StationGlSetup], linear color math, [StationRenderer] lighting profiles & GLSL ES 1.00
 * contracts, and [StationGeometry] / [StationFirstPersonDress] material tagging.
 */
class StationRenderingQualityTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    // MARK: MSAA & EGL config selection

    @Test
    fun msaaPolicyAndFallbackLadderRespectLowMemory() {
        assertEquals(4, StationGlSetup.recommendedSamples(lowMemory = false))
        assertEquals(2, StationGlSetup.recommendedSamples(lowMemory = true))
        assertEquals(listOf(3, 2), StationGlSetup.preferredContextVersions().toList())
        // ES 3.0 multisampled FBO activates whenever window MSAA is 0x, and stays off when window MSAA is already >=2x
        assertEquals(
            4,
            StationGlSetup.shouldUseMsaaFbo(windowSamples = 0, isEs3 = true, targetSamples = 4, maxFboSamples = 8),
        )
        assertEquals(
            2,
            StationGlSetup.shouldUseMsaaFbo(windowSamples = 0, isEs3 = true, targetSamples = 4, maxFboSamples = 2),
        )
        assertEquals(
            0,
            StationGlSetup.shouldUseMsaaFbo(windowSamples = 4, isEs3 = true, targetSamples = 4, maxFboSamples = 8),
        )
        assertEquals(
            0,
            StationGlSetup.shouldUseMsaaFbo(windowSamples = 0, isEs3 = false, targetSamples = 4, maxFboSamples = 0),
        )
        assertEquals(listOf(4, 2, 0), StationGlSetup.sampleFallbackLadder(4))
        assertEquals(listOf(2, 0), StationGlSetup.sampleFallbackLadder(2))
        assertEquals(listOf(0), StationGlSetup.sampleFallbackLadder(0))

        val specs = StationGlSetup.querySpecs(4)
        assertTrue(specs.size >= 4)
        for (spec in specs) {
            assertEquals(EGL10.EGL_NONE, spec.last())
            val map = (0 until spec.size - 1 step 2).associate { spec[it] to spec[it + 1] }
            assertNull(map[EGL10.EGL_STENCIL_SIZE])
            assertTrue((map[EGL10.EGL_DEPTH_SIZE] ?: 0) >= 16)
            assertEquals(StationGlSetup.EGL_OPENGL_ES2_BIT, map[EGL10.EGL_RENDERABLE_TYPE])
            // Never force alpha size in queries so both RGBA8888 (emulator/ANGLE) and RGB888 configs match
            assertFalse(map.containsKey(EGL10.EGL_ALPHA_SIZE))
        }
    }

    @Test
    fun eglSelectorRanksMsaaDepthCaveatAndFallbacksDeterministically() {
        val d24NoMsaa = StationEglTraits(8, 8, 8, 8, depth = 24, stencil = 8, sampleBuffers = 0, samples = 0)
        val d24Msaa2 = StationEglTraits(8, 8, 8, 8, depth = 24, stencil = 8, sampleBuffers = 1, samples = 2)
        val d24Msaa4 = StationEglTraits(8, 8, 8, 8, depth = 24, stencil = 8, sampleBuffers = 1, samples = 4)
        val d24Msaa8 = StationEglTraits(8, 8, 8, 8, depth = 24, stencil = 8, sampleBuffers = 1, samples = 8)
        val d24Csaa =
            StationEglTraits(
                8,
                8,
                8,
                8,
                depth = 24,
                stencil = 8,
                sampleBuffers = 0,
                samples = 0,
                coverageBuffers = 1,
                coverageSamples = 2,
            )
        val d16Msaa4 = StationEglTraits(8, 8, 8, 8, depth = 16, stencil = 8, sampleBuffers = 1, samples = 4)
        val slowMsaa4 = d24Msaa4.copy(caveat = StationGlSetup.EGL_SLOW_CONFIG)
        val noStencil = StationEglTraits(8, 8, 8, 8, depth = 24, stencil = 0, sampleBuffers = 1, samples = 4)

        // Exact 4x MSAA beats 2x, 8x, CSAA and 0x
        assertEquals(2, StationGlSetup.selectBestIndex(listOf(d24NoMsaa, d24Msaa2, d24Msaa4, d24Msaa8, d24Csaa), 4))
        // Without 4x, falls back gracefully: 2x > 8x > CSAA > 0x
        assertEquals(1, StationGlSetup.selectBestIndex(listOf(d24NoMsaa, d24Msaa2, d24Msaa8, d24Csaa), 4))
        assertEquals(1, StationGlSetup.selectBestIndex(listOf(d24NoMsaa, d24Csaa), 4))
        // 24-bit depth beats 16-bit depth + 4x MSAA to avoid Z-fighting across large stations
        assertEquals(0, StationGlSetup.selectBestIndex(listOf(d24NoMsaa, d16Msaa4), 4))
        // Low-memory target=2 prefers 2x over 4x to cap tile memory
        assertEquals(0, StationGlSetup.selectBestIndex(listOf(d24Msaa2, d24Msaa4), 2))
        // Hardware-conformant config beats slow caveat, yet slow config is still accepted when it is the only option
        // (SwiftShader)
        assertEquals(0, StationGlSetup.selectBestIndex(listOf(d24NoMsaa, slowMsaa4), 4))
        assertEquals(0, StationGlSetup.selectBestIndex(listOf(slowMsaa4), 4))
        // Explicit target=0 prefers non-MSAA
        assertEquals(1, StationGlSetup.selectBestIndex(listOf(d24Msaa4, d24NoMsaa), 0))
        // Rust pre-cuts floor openings, so a stencil buffer is optional.
        assertEquals(0, StationGlSetup.selectBestIndex(listOf(noStencil, d24Msaa4), 4))
        assertNull(StationGlSetup.selectBestIndex(emptyList(), 4))
    }

    // MARK: Linear vs sRGB colour & elevation ramp

    @Test
    fun linearColorHelpersMatchPhysicalSrgbTransferAndElevationRamp() {
        for (i in 0..20) {
            val v = i / 20.0
            assertEquals(v, StationGeometry.linearToSrgb(StationGeometry.srgbToLinear(v)), 1e-6)
        }
        // Linear midpoint of black and white is ~188 (0xBC), brighter than naive sRGB midpoint (128)
        val mid = StationGeometry.mixColor(0x80000000.toInt(), 0xFFFFFFFF.toInt(), 0.5)
        assertEquals(0x80, (mid ushr 24) and 0xFF)
        assertTrue(((mid shr 16) and 0xFF) in 185..190)

        // Linear scaling of 0.5 corresponds to ~0.735 in sRGB (~187)
        val half = StationGeometry.scaleColor(0xFFFFFFFF.toInt(), 0.5)
        assertTrue(((half shr 16) and 0xFF) in 185..190)

        // Multi-level ramp separates below-ground levels AND upper decks while staying darker than the light backdrop
        val levels =
            listOf(
                Station3D.Level(-2.0, -9.0, "RBS"),
                Station3D.Level(-1.0, -4.5, "Passage"),
                Station3D.Level(0.0, 0.0, "Street"),
                Station3D.Level(1.0, 4.5, "Bridge"),
                Station3D.Level(2.0, 9.0, "Deck"),
            )
        val lightColors = levels.map { StationGeometry.levelColour(levels, it.id, StationPalette.LIGHT) }
        assertEquals(levels.size, lightColors.distinct().size)
        val bgLum = luminance(StationPalette.LIGHT.background)
        for (k in 1 until lightColors.size) {
            assertTrue(
                "Expected ascending luminance from level ${levels[k - 1].id} to ${levels[k].id}",
                luminance(lightColors[k]) > luminance(lightColors[k - 1]),
            )
        }
        assertTrue(
            "Topmost deck must remain visually separated from light backdrop",
            bgLum - luminance(lightColors.last()) > 0.04,
        )

        val darkColors = levels.map { StationGeometry.levelColour(levels, it.id, StationPalette.DARK) }
        assertEquals(levels.size, darkColors.distinct().size)
    }

    // MARK: Lighting profile & shader GLSL contract

    @Test
    fun lightOverheadLightingAvoidsBlowoutAndPovSeparatesOutdoorFromUnderground() {
        val lightMsaa = StationRenderer.lightingFor(pov = false, dark = false, msaaSamples = 4)
        val lightNoMsaa = StationRenderer.lightingFor(pov = false, dark = false, msaaSamples = 0)
        val darkOver = StationRenderer.lightingFor(pov = false, dark = true, msaaSamples = 4)
        val povLightOutdoor = StationRenderer.lightingFor(pov = true, dark = false, msaaSamples = 4, underground = 0f)
        val povLightUnder = StationRenderer.lightingFor(pov = true, dark = false, msaaSamples = 4, underground = 1f)
        val povDarkOutdoor = StationRenderer.lightingFor(pov = true, dark = true, msaaSamples = 4, underground = 0f)
        val povDarkUnder = StationRenderer.lightingFor(pov = true, dark = true, msaaSamples = 4, underground = 1f)

        // Overhead profiles remain untouched
        assertEquals(1.0f, lightMsaa.lightOverhead, 1e-6f)
        assertEquals(1.0f, lightMsaa.lineSoften, 1e-6f)
        assertTrue(lightNoMsaa.lineSoften < 1.0f)
        assertEquals(0.0f, darkOver.lightOverhead, 1e-6f)
        assertEquals(2.2f, darkOver.hemiIntensity, 1e-6f)
        assertEquals(1.4f, darkOver.sunIntensity, 1e-6f)

        // First-person outdoor has crisp daylight sun + cool fill; underground softens sun while keeping orthogonal
        // corner separation
        assertTrue(povLightOutdoor.sunIntensity > 1.1f)
        assertTrue(povLightOutdoor.sunIntensity > povLightUnder.sunIntensity)
        assertTrue(povLightUnder.sunIntensity > 0.7f)
        assertTrue(povLightOutdoor.fillIntensity >= 0.24f)
        assertTrue(povLightUnder.fillIntensity >= 0.20f)
        assertTrue(povDarkOutdoor.sunIntensity > povDarkUnder.sunIntensity)

        // Horizontal irradiance in both light overhead and light outdoor POV stays below 1.0 so stone floors never blow
        // out
        val horizOverhead =
            (0.975f * lightMsaa.hemiIntensity + 0.67f * lightMsaa.sunIntensity + 0.22f * lightMsaa.fillIntensity) /
                3.14159f
        val horizPovOut =
            (0.98f * povLightOutdoor.hemiIntensity +
                0.67f * povLightOutdoor.sunIntensity +
                0.22f * povLightOutdoor.fillIntensity) / 3.14159f
        assertTrue("Overhead irradiance $horizOverhead should stay well below 1.0", horizOverhead in 0.72f..0.90f)
        assertTrue("Outdoor POV irradiance $horizPovOut should stay well below 1.0", horizPovOut in 0.72f..0.90f)

        // Vertical sunlit vs shadowed face contrast in light POV exceeds 14% sRGB (eliminating flat uniform
        // walls/beams)
        val sunlitVert =
            ((0.5f * (povLightOutdoor.hemiG + 0.98f)) * povLightOutdoor.hemiIntensity +
                0.64f * povLightOutdoor.sunIntensity) / 3.14159f
        val shadedVert = ((0.5f * (povLightOutdoor.hemiG + 0.98f)) * povLightOutdoor.hemiIntensity) / 3.14159f
        val srgbDiff = sunlitVert.toDouble().pow(0.4545) - shadedVert.toDouble().pow(0.4545)
        assertTrue("Expected >= 0.14 sRGB directional contrast on POV walls, got $srgbDiff", srgbDiff >= 0.14)

        // Shader declares anti-aliased uniforms, eliminates hard step branches on ceiling LED strips, and obeys strict
        // GLSL ES 1.00 float literals
        val fs = StationRenderer.FRAGMENT
        assertTrue(Regex("""uniform\s+vec4\s+uStyle\s*;""").containsMatchIn(fs))
        assertTrue(Regex("""uniform\s+vec2\s+uLineFade\s*;""").containsMatchIn(fs))
        assertTrue(Regex("""uniform\s+vec4\s+uFogColor\s*;""").containsMatchIn(fs))
        assertTrue(fs.contains("aniso"))
        assertFalse(
            "Ceiling light strips must use smoothstep rather than hard if (d < 0.0)",
            fs.contains("if (d < 0.0)"),
        )
        val codeOnly =
            (StationRenderer.VERTEX + "\n" + fs)
                .lines()
                .map { it.substringBefore("//") }
                .filter { !it.trimStart().startsWith("#") }
                .joinToString("\n")
        val numbers =
            Regex("""(?<![A-Za-z_.\d])\d+(?:\.\d*)?(?:[eE][+-]?\d+)?(?![A-Za-z_.\d])""")
                .findAll(codeOnly)
                .map { it.value }
                .toList()
        for (lit in numbers) {
            assertTrue("Bare integer literal '$lit' in GLSL ES 1.00 shader", '.' in lit || 'e' in lit || 'E' in lit)
        }
    }

    @Test
    fun atmosphereKeepsOutdoorPlatformsClearOfPaleFogAndDarkensUndergroundTunnels() {
        val povCam =
            StationFirstPerson.camera(doubleArrayOf(0.0, 1.65, 0.0), StationFirstPerson.Look(1.0, 0.0, 0.0), 60.0)
        val baseFrame =
            StationFrame(
                camera = povCam,
                stretch = 1f,
                background = StationPalette.LIGHT.background,
                fogNear = StationFirstPerson.FOG_NEAR.toFloat(),
                fogFar = StationFirstPerson.FOG_FAR.toFloat(),
            )
        // Level 0 outdoor platform (z = 0, eyeY = 1.65): zero underground darkening, cool daylight sky, zero fog within
        // 130 m
        val outdoor = StationRenderer.atmosphereFor(baseFrame, eyeY = 1.65f)
        assertEquals(0f, outdoor.underground, 1e-6f)
        assertTrue(
            "Outdoor sky should be cool daylight (blue > red), not muddy grey",
            outdoor.bgB > outdoor.bgR && outdoor.bgR > 0.85f,
        )
        assertTrue("Outdoor fog must not start within 130 m: ${outdoor.fogNear}", outdoor.fogNear >= 130f)
        assertTrue("Outdoor fog far plane should cover >= 350 m platforms: ${outdoor.fogFar}", outdoor.fogFar >= 350f)
        assertTrue("Outdoor haze cap must stay gentle (< 0.65): ${outdoor.fogMax}", outdoor.fogMax < 0.65f)

        // Level -1 underground passage (z = -5.0, eyeY = -3.35): full underground enclosure with dark distance fog
        val under = StationRenderer.atmosphereFor(baseFrame, eyeY = -3.35f)
        assertEquals(1f, under.underground, 1e-6f)
        assertTrue("Underground backdrop must be dark (< 0.25): ${under.bgR}", under.bgR < 0.25f && under.bgG < 0.25f)
        assertEquals(StationFirstPerson.FOG_NEAR.toFloat(), under.fogNear, 1e-4f)
        assertEquals(StationFirstPerson.FOG_FAR.toFloat(), under.fogFar, 1e-4f)
        assertEquals(1.0f, under.fogMax, 1e-6f)

        // Dark mode & overhead frame contracts remain intact
        val darkOut =
            StationRenderer.atmosphereFor(baseFrame.copy(background = StationPalette.DARK.background), eyeY = 1.65f)
        assertTrue(darkOut.bgR < 0.15f && darkOut.bgB < 0.15f)
        val over =
            StationRenderer.atmosphereFor(
                StationFrame(camera = StationCamera(), background = StationPalette.LIGHT.background),
            )
        assertEquals(0f, over.fogFar, 1e-6f)
        assertEquals(((StationPalette.LIGHT.background shr 16) and 0xFF) / 255f, over.bgR, 1e-6f)
    }

    @Test
    fun atmosphereRelievesAscendingShallowRampPortalWhileKeepingDeepLevelsDark() {
        val upCam =
            StationFirstPerson.camera(
                doubleArrayOf(0.0, -3.35, 0.0),
                StationFirstPerson.Look(0.993, 0.115, 0.0),
                60.0,
            )
        val upFrame =
            StationFrame(
                camera = upCam,
                stretch = 1f,
                background = StationPalette.LIGHT.background,
                fogNear = StationFirstPerson.FOG_NEAR.toFloat(),
                fogFar = StationFirstPerson.FOG_FAR.toFloat(),
            )
        // Ascending from shallow level -1 (z = -5.0) toward surface: portal daylight sky & extended sightline fog
        val ascending = StationRenderer.atmosphereFor(upFrame, eyeY = -3.35f)
        assertTrue(
            "Ascending shallow ramp should relieve underground darkness (< 0.25): ${ascending.underground}",
            ascending.underground < 0.25f,
        )
        assertTrue(
            "Ascending shallow ramp sky should be cool bright daylight: (${ascending.bgR}, ${ascending.bgB})",
            ascending.bgB > ascending.bgR && ascending.bgR > 0.72f,
        )
        assertTrue(
            "Ascending ramp fog should open past 90 m to show upper platform: ${ascending.fogNear}",
            ascending.fogNear > 90f,
        )

        // Deep underground (z = -8.5, level -2) stays fully enclosed even when looking upward
        val deepUp = StationRenderer.atmosphereFor(upFrame, eyeY = -6.85f)
        assertEquals(1f, deepUp.underground, 1e-6f)
        assertTrue("Deep underground must keep dark backdrop (< 0.25): ${deepUp.bgR}", deepUp.bgR < 0.25f)

        // Descending ramp from level 0 -> -1 transitions monotonically without early darkening while eyes are above
        // platform
        val downCam =
            StationFirstPerson.camera(
                doubleArrayOf(0.0, 1.65, 0.0),
                StationFirstPerson.Look(0.993, -0.115, 0.0),
                60.0,
            )
        val downFrame = upFrame.copy(camera = downCam)
        val topDown = StationRenderer.atmosphereFor(downFrame, eyeY = 0.45f) // z = -1.2 m (eyes still above platform)
        val midDown = StationRenderer.atmosphereFor(downFrame, eyeY = -1.15f) // z = -2.8 m
        val botDown = StationRenderer.atmosphereFor(downFrame, eyeY = -3.35f) // z = -5.0 m
        assertEquals(0f, topDown.underground, 1e-6f)
        assertTrue(
            "Mid-ramp descent should blend smoothly between outdoor and underground: ${midDown.underground}",
            midDown.underground in 0.35f..0.65f,
        )
        assertEquals(1f, botDown.underground, 1e-6f)
    }

    // MARK: Geometry material tagging (unlit lines, Fresnel glass, contact-AO walls/rooms)

    @Test
    fun sceneTagsUnlitLinesFresnelGlassAndContactOccludedArchitecture() {
        val levels = listOf(Station3D.Level(-1.0, -4.5, "Passage"), Station3D.Level(0.0, 0.0, "Platforms"))
        val rect = listOf(XY(0.0, 0.0), XY(20.0, 0.0), XY(20.0, 12.0), XY(0.0, 12.0))
        val roomRing = listOf(XY(2.0, 2.0), XY(6.0, 2.0), XY(6.0, 5.0), XY(2.0, 5.0))
        val solid =
            StationSolid(
                key = "t",
                name = "T",
                levels = levels,
                slabs = listOf(StationSolid.Slab(0.0, 0.0, listOf(rect))),
                walls =
                    listOf(
                        StationSolid.Wall(0.0, 0.0, listOf(XY(0.0, 6.0), XY(10.0, 6.0)), "wall"),
                        StationSolid.Wall(0.0, 0.0, listOf(XY(10.0, 6.0), XY(16.0, 6.0)), "rail"),
                    ),
                rooms = listOf(StationSolid.Room(0.0, 0.0, roomRing, "Shop", "shop", 2.0)),
                pins = emptyList(),
                connectors =
                    listOf(
                        StationSolid.Connector(
                            kind = "elevator",
                            pts = emptyList(),
                            width = 2.0,
                            dir = null,
                            levels = listOf(-1.0, 0.0),
                            steep = false,
                            steps = null,
                            xy = XY(14.0, 8.0),
                            zs = listOf(-4.5, 0.0),
                        ),
                    ),
                tracks = listOf(StationSolid.Track(-1.1, listOf(XY(0.0, 14.0), XY(20.0, 14.0)), null)),
                labels = emptyList(),
                shell =
                    listOf(
                        StationSolid.Shell(
                            "building",
                            listOf(XY(-10.0, -10.0), XY(-2.0, -10.0), XY(-2.0, -2.0), XY(-10.0, -2.0)),
                            0.0,
                            12.0,
                            "Ctx",
                        ),
                    ),
                attribution = emptyList(),
            )
        val model =
            Station3D.Model(
                key = "t",
                name = "T",
                levels = levels,
                areas = listOf(Station3D.Area(0.0, Station3D.AreaKind.PLATFORM, rect, emptyList(), listOf("1"))),
                graph = Station3D.Graph(emptyList(), emptyList()),
            )
        val scene = StationGeometry.build(solid, model, StationPalette.LIGHT, buildings = false)

        // Every line vertex must be UNLIT with a valid distance-fade floor and blended (<1.0) alpha
        assertTrue(scene.lines.vertexCount > 0 && scene.lines.vertexCount % 2 == 0)
        for (i in 0 until scene.lines.vertexCount) {
            val o = i * MeshData.STRIDE
            val matId = floor(scene.lines.data[o + 12].toDouble() + 0.01).toInt()
            assertEquals("Line vertex $i must be UNLIT", StationMat.UNLIT, matId)
            assertTrue("Line vertex $i fade floor out of bounds", scene.lines.data[o + 13] in 0.2f..1.0f)
            assertTrue("Line vertex $i should be alpha-blended (<0.985)", scene.lines.data[o + 9] < 0.985f)
        }

        // Overhead mesh must contain both Fresnel glass markers (AUX_GLASS) and vertical contact-AO tagged walls/rooms
        var overGlassVerts = 0
        var overAoVerts = 0
        for (i in 0 until scene.over.vertexCount) {
            val o = i * MeshData.STRIDE
            val mat = scene.over.data[o + 12]
            val aux = scene.over.data[o + 13]
            if (floor(mat + 0.01f).toInt() == StationMat.PLAIN) {
                if (aux < -0.5f) overGlassVerts++
                if (mat > 0.008f && aux >= 0f) overAoVerts++
            }
        }
        assertTrue("Expected Fresnel glass vertices in overhead mesh", overGlassVerts > 0)
        assertTrue("Expected contact-AO vertices on walls/slabs/rooms in overhead mesh", overAoVerts > 0)

        // POV mesh must also tag glass railings / lift shaft with AUX_GLASS
        var povGlassVerts = 0
        for (i in 0 until scene.pov.vertexCount) {
            val o = i * MeshData.STRIDE
            if (floor(scene.pov.data[o + 12] + 0.01f).toInt() == StationMat.PLAIN && scene.pov.data[o + 13] < -0.5f) {
                povGlassVerts++
            }
        }
        assertTrue("Expected Fresnel glass vertices in POV mesh", povGlassVerts > 0)

        // Light-mode partition wall is distinct from the light backdrop (no longer washed-out white)
        assertNotEquals(StationPalette.LIGHT.background, StationPalette.LIGHT.partition)
        assertTrue(luminance(StationPalette.LIGHT.background) - luminance(StationPalette.LIGHT.partition) > 0.08)
    }

    private fun luminance(argb: Int): Double {
        val r = (((argb shr 16) and 0xFF) / 255.0).pow(2.2)
        val g = (((argb shr 8) and 0xFF) / 255.0).pow(2.2)
        val b = ((argb and 0xFF) / 255.0).pow(2.2)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}
