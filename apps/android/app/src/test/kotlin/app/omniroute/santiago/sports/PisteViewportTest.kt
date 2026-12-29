package app.omniroute.santiago.sports

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PisteViewportTest {
    // a wide map (Saas Fee like) in a portrait viewport
    private val vw = 1080f
    private val vh = 1800f
    private val iw = 4000
    private val ih = 2000
    private val eps = 0.01f

    @Test
    fun fitCentresTheWideMapVertically() {
        val v = PisteViewport.fit(vw, vh, iw, ih)
        assertEquals(0.27f, v.k, eps)
        assertEquals(0f, v.x, eps)
        assertEquals((vh - ih * v.k) / 2, v.y, eps)
        assertTrue(v.isFit(vw, vh, iw, ih))
    }

    @Test
    fun panningNeverLeavesTheViewport() {
        val fit = PisteViewport.fit(vw, vh, iw, ih)
        val z = fit.zoomAt(vw / 2, vh / 2, fit.k * 4, vw, vh, iw, ih)
        val far = z.panBy(1e6f, 1e6f, vw, vh, iw, ih)
        assertEquals(0f, far.x, eps)
        assertEquals(0f, far.y, eps)
        val other = z.panBy(-1e6f, -1e6f, vw, vh, iw, ih)
        assertEquals(vw - iw * z.k, other.x, eps)
        assertEquals(vh - ih * z.k, other.y, eps)
    }

    @Test
    fun anAxisSmallerThanTheViewportStaysCentred() {
        val fit = PisteViewport.fit(vw, vh, iw, ih)
        val moved = fit.panBy(0f, -500f, vw, vh, iw, ih)
        assertEquals(fit.y, moved.y, eps)
        assertEquals(fit.x, moved.x, eps)
    }

    @Test
    fun zoomKeepsThePointUnderTheFingers() {
        val fit = PisteViewport.fit(vw, vh, iw, ih)
        val z = fit.zoomAt(vw / 2, vh / 2, fit.k * 3, vw, vh, iw, ih)
        val c = z.zoomAt(500f, 900f, z.k * 2, vw, vh, iw, ih)
        // picture point under (500, 900) is the same before and after
        assertEquals((500f - z.x) / z.k, (500f - c.x) / c.k, 0.5f)
        assertEquals((900f - z.y) / z.k, (900f - c.y) / c.k, 0.5f)
    }

    @Test
    fun zoomIsBoundedAndZoomingOutRestoresTheCentredFit() {
        val fit = PisteViewport.fit(vw, vh, iw, ih)
        val max = fit.zoomAt(0f, 0f, 1e6f, vw, vh, iw, ih)
        assertEquals(fit.k * PisteViewport.MAX_ZOOM, max.k, eps)
        val back = max.panBy(-300f, -200f, vw, vh, iw, ih).zoomAt(100f, 100f, 0f, vw, vh, iw, ih)
        assertTrue(back.isFit(vw, vh, iw, ih))
        assertEquals(fit.x, back.x, eps)
        assertEquals(fit.y, back.y, eps)
    }

    @Test
    fun rotationRefitsAndReboundsTheView() {
        val z = PisteViewport.fit(vw, vh, iw, ih).zoomAt(vw / 2, vh / 2, 1f, vw, vh, iw, ih)
        val land = z.bounded(vh, vw, iw, ih)
        assertTrue(land.x <= 0f && land.x >= vh - iw * land.k)
        assertTrue(land.y <= 0f && land.y >= vw - ih * land.k)
        val small = PisteViewport(0.01f, 0f, 0f).bounded(vh, vw, iw, ih)
        assertTrue(small.isFit(vh, vw, iw, ih))
        assertEquals(PisteViewport.fit(vh, vw, iw, ih).y, small.y, eps)
    }

    @Test
    fun centreOnPutsTheDotInTheMiddleWhereTheMapAllows() {
        val fit = PisteViewport.fit(vw, vh, iw, ih)
        val c = fit.centreOn(2000f, 1000f, fit.k * 3, vw, vh, iw, ih)
        assertEquals(vw / 2, c.x + 2000f * c.k, eps)
        assertEquals(vh / 2, c.y + 1000f * c.k, eps)
        val edge = fit.centreOn(0f, 0f, fit.k * 3, vw, vh, iw, ih)
        assertEquals(0f, edge.x, eps)
        assertFalse(edge.isFit(vw, vh, iw, ih))
    }

    @Test
    fun degenerateSizesDoNotDivideByZero() {
        assertEquals(1f, PisteViewport.fitScale(0f, 100f, 10, 10), eps)
        assertEquals(1f, PisteViewport.fitScale(100f, 100f, 0, 10), eps)
    }
}
