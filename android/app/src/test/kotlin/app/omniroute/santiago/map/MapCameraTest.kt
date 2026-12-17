package app.omniroute.santiago.map

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.min
import kotlin.math.tan

class MapCameraTest {
    private fun mercatorY(lat: Double): Double =
        (180.0 - Math.toDegrees(ln(tan(Math.PI / 4.0 + Math.toRadians(lat) / 2.0)))) / 360.0

    @Test fun narrowResultsViewportClearsPlannerPinHeadAndAttributionChip() {
        // 1080x1920 @ 3x (360x640 dp): 24dp status + 142dp expanded planner + 18dp = 184dp top,
        // 296dp half sheet + 24dp nav = 320dp bottom (504dp = 78.75% of viewport height).
        val width = 1080
        val height = 1920
        val density = 3f
        val top = 184f
        val bottom = 320f

        val insets = cameraInsets(width, height, density, top, bottom, controlsAtEnd = true)

        assertArrayEquals(intArrayOf(96, 660, 252, 1044), insets)
        // Pin tip at head leaves full 36dp above it so a 34dp pin head clears the expanded planner.
        val headDp = insets[1] / density
        assertTrue("head margin should clear 34dp pin head", headDp - top >= FIT_MIN_MARGIN_TOP)
        // Endpoint tip at height - foot clears the 24dp single-line attribution chip above the sheet.
        val footDp = insets[3] / density
        assertTrue("bottom margin should clear 24dp attribution chip", footDp - bottom >= FIT_MIN_MARGIN_BOTTOM)
        // Useful vertical route span remains so Bern -> Zurich fits above MIN_CAMERA_ZOOM (6.0).
        val freeHeightDp = (height - insets[1] - insets[3]) / density
        val freeWidthDp = (width - insets[0] - insets[2]) / density
        assertTrue("vertical span should remain useful", freeHeightDp >= FIT_MIN_VERTICAL_SPAN)

        val dLon = (8.5402 - 7.4391) / 360.0
        val dMercY = mercatorY(46.9488) - mercatorY(47.435)
        val fitZoom = min(ln(freeWidthDp / (512.0 * dLon)) / ln(2.0), ln(freeHeightDp / (512.0 * dMercY)) / ln(2.0))
        assertTrue("Bern -> Zurich fit zoom ($fitZoom) should stay above MIN_CAMERA_ZOOM", fitZoom > MIN_CAMERA_ZOOM)
    }

    @Test fun accessibilitySizeCreditsStayBelowTheBernPinOnANarrowPhone() {
        val insets = cameraInsets(1080, 1920, 3f, 228f, 264f, controlsAtEnd = true, creditHeightPx = 98)
        assertTrue(insets[1] >= (228 + 36) * 3)
        assertTrue(insets[3] >= 264 * 3 + 98 + 18)
        assertTrue(1920 - insets[1] - insets[3] >= 68 * 3)
    }

    @Test fun compactHeightWithThreeButtonNavOrDisplayCutoutStillProtectsEndpoints() {
        val density = 3f
        // 3-button nav (48dp) pushes bottomInset to 332dp; display cutout pushes topInset to 196dp.
        for ((top, bottom) in listOf(184f to 332f, 196f to 320f)) {
            val insets = cameraInsets(1080, 1920, density, top, bottom, controlsAtEnd = true)
            val headDp = insets[1] / density
            val footDp = insets[3] / density
            val freeHeightDp = (1920 - insets[1] - insets[3]) / density
            // Card bottom is 6dp above topInset; pin head is 34dp tall.
            assertTrue("pin head should clear planner card", headDp - (top - 6f) >= 34f)
            // Attribution chip is 24dp tall above bottomInset.
            assertTrue("endpoint should clear 24dp attribution chip", footDp - bottom >= 24f)
            assertTrue("vertical span should not collapse", freeHeightDp >= FIT_MIN_VERTICAL_SPAN - 0.5f)
        }
    }

    @Test fun insetsTransitionContinuouslyWithoutCliffAcrossSeventyEightPercentBoundary() {
        val density = 3f
        val height = 1920
        val top = 184f
        var prev = cameraInsets(1080, height, density, top, 280f, controlsAtEnd = true)
        for (bottomDp in 281..390) {
            val curr = cameraInsets(1080, height, density, top, bottomDp.toFloat(), controlsAtEnd = true)
            assertTrue("top inset jumped at bottom=$bottomDp: ${prev[1]} -> ${curr[1]}", abs(curr[1] - prev[1]) <= 6)
            assertTrue("bottom inset jumped at bottom=$bottomDp: ${prev[3]} -> ${curr[3]}", abs(curr[3] - prev[3]) <= 6)
            assertTrue(
                "total vertical inset regressed at bottom=$bottomDp",
                curr[1] + curr[3] >= prev[1] + prev[3] - 1,
            )
            val panels = (top + bottomDp) * density
            val tightCap = height - FIT_MIN_VERTICAL_SPAN * density
            if (panels <= tightCap) {
                assertTrue("point pushed behind top panel at bottom=$bottomDp", curr[1] >= (top * density).toInt())
                assertTrue("point pushed behind sheet at bottom=$bottomDp", curr[3] >= (bottomDp * density).toInt())
            }
            assertTrue(
                "minimum route span violated at bottom=$bottomDp",
                height - curr[1] - curr[3] >= (FIT_MIN_VERTICAL_SPAN * density).toInt() - 1,
            )
            prev = curr
        }
    }

    @Test fun spaciousAndFollowViewportsKeepFullMarginsAndTinyWindowsStayBounded() {
        // Spacious phone retains exact full 40dp / 48dp margins.
        assertArrayEquals(intArrayOf(64, 280, 64, 456), cameraInsets(720, 1600, 2f, 100f, 180f))
        assertArrayEquals(
            intArrayOf(96, (224 * 3), 252, (448 * 3)),
            cameraInsets(1080, 2400, 3f, 184f, 400f, controlsAtEnd = true),
        )
        // Travel follow (compact progress pill) and vehicle follow (no bottom sheet) stay unchanged.
        assertArrayEquals(intArrayOf(96, 414, 96, 1104), cameraInsets(1080, 1920, 3f, 98f, 320f))
        assertArrayEquals(intArrayOf(96, 480, 96, 144), cameraInsets(1080, 1920, 3f, 120f, 0f))
        // Tiny landscape/split height still scales panels to leave at least 22% free.
        val cramped = cameraInsets(360, 320, 3f, 200f, 500f)
        assertTrue(cramped[1] + cramped[3] <= 250)
        assertTrue(cramped.all { it >= 0 })
        // Defensive handling of degenerate inputs.
        assertArrayEquals(intArrayOf(0, 0, 0, 0), cameraInsets(0, 0, 3f, 184f, 320f))
        val nanSafe = cameraInsets(1080, 1920, Float.NaN, Float.NaN, -10f)
        assertEquals(32, nanSafe[0])
        assertEquals(40, nanSafe[1])
        assertEquals(32, nanSafe[2])
        assertEquals(48, nanSafe[3])
    }
}
