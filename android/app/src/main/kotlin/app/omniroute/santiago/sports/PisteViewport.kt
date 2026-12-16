package app.omniroute.santiago.sports

import kotlin.math.max
import kotlin.math.min

/**
 * Where a piste map picture sits in its viewport: drawn at scale [k] (viewport px per picture px), its top left corner at
 * ([x], [y]). Pure arithmetic, so it can be tested on the JVM.
 */
internal data class PisteViewport(val k: Float, val x: Float, val y: Float) {
    companion object {
        const val MAX_ZOOM = 10f
        const val STEP = 2f

        /** The scale that shows the whole picture in the viewport. */
        fun fitScale(vw: Float, vh: Float, iw: Int, ih: Int): Float =
            if (vw <= 0f || vh <= 0f || iw <= 0 || ih <= 0) 1f else min(vw / iw, vh / ih)

        /** The whole picture, centred. */
        fun fit(vw: Float, vh: Float, iw: Int, ih: Int): PisteViewport {
            val k = fitScale(vw, vh, iw, ih)
            return PisteViewport(k, (vw - iw * k) / 2, (vh - ih * k) / 2)
        }

        /** One axis: centred while the picture is narrower than the viewport, else kept so no empty edge shows. */
        fun clampAxis(o: Float, content: Float, view: Float): Float =
            if (content <= view) (view - content) / 2 else o.coerceIn(view - content, 0f)
    }

    /** This one with its scale kept between fit and fit × MAX_ZOOM and the picture never panned out of view. */
    fun bounded(vw: Float, vh: Float, iw: Int, ih: Int): PisteViewport {
        val fit = fitScale(vw, vh, iw, ih)
        val nk = k.coerceIn(fit, fit * MAX_ZOOM)
        return PisteViewport(nk, clampAxis(x, iw * nk, vw), clampAxis(y, ih * nk, vh))
    }

    /** Zoom to [to] keeping the picture point under ([cx], [cy]) where it is, as far as the bounds allow. */
    fun zoomAt(cx: Float, cy: Float, to: Float, vw: Float, vh: Float, iw: Int, ih: Int): PisteViewport {
        val fit = fitScale(vw, vh, iw, ih)
        val nk = to.coerceIn(fit, fit * MAX_ZOOM)
        val r = nk / k
        return PisteViewport(nk, cx - (cx - x) * r, cy - (cy - y) * r).bounded(vw, vh, iw, ih)
    }

    /** Move by ([dx], [dy]) within the bounds. */
    fun panBy(dx: Float, dy: Float, vw: Float, vh: Float, iw: Int, ih: Int): PisteViewport =
        copy(x = x + dx, y = y + dy).bounded(vw, vh, iw, ih)

    /** Picture point ([px], [py]) in the viewport's centre at scale at least [minK], within the bounds. */
    fun centreOn(px: Float, py: Float, minK: Float, vw: Float, vh: Float, iw: Int, ih: Int): PisteViewport {
        val nk = max(k, minK)
        return PisteViewport(nk, vw / 2 - px * nk, vh / 2 - py * nk).bounded(vw, vh, iw, ih)
    }

    /** Whether this shows the whole picture (to within rounding). */
    fun isFit(vw: Float, vh: Float, iw: Int, ih: Int): Boolean = k <= fitScale(vw, vh, iw, ih) * 1.001f
}
