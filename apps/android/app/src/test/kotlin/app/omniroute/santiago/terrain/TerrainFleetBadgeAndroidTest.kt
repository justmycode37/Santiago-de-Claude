package app.omniroute.santiago.terrain

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.VehicleGlyphCache
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Vehicle
import kotlin.math.abs
import kotlin.math.roundToInt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Verifies that 3D terrain fleet badge planning reuses [VehicleGlyphCache]'s shared map badge sprites across modes
 * without recycling shared bitmaps or mis-sizing collision boxes.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class TerrainFleetBadgeAndroidTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    private val frame = WorldFrame(46.9488, 7.4391)
    private val ground = 540.0

    @Before
    fun resetCache() {
        VehicleGlyphCache.configure(lowMemory = false)
        VehicleGlyphCache.trim()
    }

    private fun vehicle(
        id: String,
        mode: Mode,
        category: String,
        name: String,
        operator: String,
        lonOffset: Double,
    ): Vehicle =
        Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate("2026-12-17")
            .setLine(Line.newBuilder().setMode(mode).setCategory(category).setName(name).setOperator(operator))
            .setFrom(coord(46.9480, 7.4391 + lonOffset))
            .setTo(coord(46.9505, 7.4391 + lonOffset))
            .setDep(100)
            .setArr(160)
            .setFrac(0.45f)
            .build()

    @Test
    fun reusesSharedVehicleGlyphCacheSpritesAndMatchesExactPillDimensions() {
        val density = 2.5f
        val y = frame.y(46.9491)
        val cam = TerrainCamera(frame.x(7.4391), y, frame.z(ground, y), zoom = 16.5, pitchDeg = 55.0, bearingDeg = 0.0)
        val matrix = cam.viewProjection(1080, 2200, density).let { m -> FloatArray(16) { m[it].toFloat() } }

        val vehicles =
            listOf(
                vehicle("ic61", Mode.MODE_RAIL, "IC", "IC 61", "SBB", -0.0014),
                vehicle("tram9", Mode.MODE_TRAM, "T", "9", "BERNMOBIL", 0.0),
                vehicle("bus12", Mode.MODE_BUS, "B", "12", "BERNMOBIL", 0.0014),
            )
        val entries = TerrainFleetMotions().update(vehicles, 128, 46.9491, 7.4391, 1500.0, 120, 1000L)
        val mesh = TerrainFleetGeometry()
        mesh.build(entries, frame, cam, matrix, { _, _, _ -> ground }, 128.0, 1000L)

        // Prewarm shared map cache and confirm TerrainFleetBadgeGl's lookup reads exact cached dimensions.
        val prewarmed =
            entries
                .map { entry ->
                    entry.pillKey to checkNotNull(VehicleGlyphCache.badge(entry.pillKey, density))
                }
                .toMap()
        val badgeGl = TerrainFleetBadgeGl()
        val lookup = badgeGl.dimensionLookup(density)
        val planner = TerrainFleetBadgePlanner()

        val count =
            planner.plan(
                geometry = mesh,
                cam = cam,
                matrix = matrix,
                widthPx = 1080,
                heightPx = 2200,
                density = density,
                lowMemory = false,
                frameNumber = 1L,
                dimensions = lookup,
            )
        assertEquals(3, count)
        assertEquals(
            (VehicleGlyphCache.spriteRatio(density) * 4f).roundToInt(),
            TerrainFleetBadgeRules.densityBucket(density),
        )

        for (i in 0 until count) {
            val slot = planner.placed[i]
            val key = checkNotNull(slot.key)
            val sprite = checkNotNull(prewarmed[key])
            assertFalse("shared sprite bitmap must never be recycled", sprite.bitmap.isRecycled)
            assertSame(sprite, VehicleGlyphCache.peekBadge(key, density))
            assertTrue("placed pill must stay inside left viewport margin", slot.visualLeftPx >= 4f * density - 0.05f)
            assertTrue(
                "placed pill must stay inside right viewport margin",
                slot.visualRightPx <= 1080f - 4f * density + 0.05f,
            )

            val expectedWidthPx = sprite.widthDp * slot.scale * density
            val actualWidthPx = slot.spriteRightPx - slot.spriteLeftPx
            assertEquals(expectedWidthPx, actualWidthPx, 0.05f)
            // Pure-JVM width estimator stays close to Skia's actual measured pill width.
            assertTrue(abs(TerrainFleetBadgeRules.estimatedSpriteWidthDp(key.label) - sprite.widthDp) < 8f)
        }
    }
}
