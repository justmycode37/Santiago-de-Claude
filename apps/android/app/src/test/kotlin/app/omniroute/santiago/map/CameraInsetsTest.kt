package app.omniroute.santiago.map

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraInsetsTest {
    @Test
    fun fitLeavesRoomForTheEndControlsInBothDirections() {
        val ltr = cameraInsets(1080, 2400, 3f, 50f, 420f, controlsAtEnd = true)
        val rtl = cameraInsets(1080, 2400, 3f, 50f, 420f, controlsAtEnd = true, rtl = true)
        assertEquals(84 * 3, ltr[2])
        assertEquals(32 * 3, ltr[0])
        assertArrayEquals(intArrayOf(ltr[2], ltr[1], ltr[0], ltr[3]), rtl)
        val narrow = cameraInsets(480, 900, 3f, 0f, 0f, controlsAtEnd = true)
        assertTrue(narrow[0] + narrow[2] <= 250)
    }

    @Test
    fun routeFitKeepsEndpointsClearOfPanelsAndCredit() {
        // Pixel-like portrait phone, planner header and a tall result sheet (Bern-Zurich screenshot).
        val density = 2.625f
        val (top, bottom) = 170f to 480f
        val insets = cameraInsets(1080, 2400, density, top, bottom)
        // The fitted origin sits above the panel by at least the credit chip (two lines, about 36dp).
        assertTrue(insets[3] >= ((bottom + 36f) * density).toInt())
        assertTrue(insets[1] >= ((top + 24f) * density).toInt())
        assertTrue(insets[1] + insets[3] <= 2400 * 0.86f + 1)
        // Margins shrink before the panels: a point is never fitted under the sheet while the sheet fits.
        for (sheet in listOf(0f, 200f, 500f, 560f, 600f)) {
            val fitted = cameraInsets(1080, 2400, density, top, sheet)
            if ((top + sheet) * density <= 2400 * 0.78f) {
                assertTrue(fitted[3] >= (sheet * density).toInt())
                assertTrue(fitted[1] >= (top * density).toInt())
            }
        }
    }

    @Test
    fun restoredPaddingKeepsTheTargetAlignedAndFitsTheNewWindow() {
        val portrait = doubleArrayOf(64.0, 250.0, 64.0, 720.0)
        assertArrayEquals(portrait, restoredInsets(portrait, 1080, 1920), 0.0001)
        val landscape = restoredInsets(portrait, 1920, 800)!!
        assertEquals(624.0, landscape[1] + landscape[3], 0.0001)
        assertEquals(portrait[1] / portrait[3], landscape[1] / landscape[3], 0.0001)
        assertNull(restoredInsets(doubleArrayOf(0.0, 2.0), 1080, 1920))
        assertNull(restoredInsets(doubleArrayOf(0.0, 0.0, Double.NaN, 0.0), 1080, 1920))
        assertNull(restoredInsets(null, 1080, 1920))
    }

    @Test
    fun landscapeAndTallSheetsAlwaysLeaveRoomForTheCamera() {
        assertArrayEquals(intArrayOf(64, 280, 64, 456), cameraInsets(720, 1600, 2f, 100f, 180f))
        val cramped = cameraInsets(360, 320, 3f, 200f, 500f)
        assertTrue(cramped[1] + cramped[3] <= 250)
        assertTrue(cramped[0] + cramped[2] < 360)
        assertTrue(cramped.all { it >= 0 })
    }
}
