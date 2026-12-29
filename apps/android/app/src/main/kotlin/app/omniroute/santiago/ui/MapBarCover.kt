package app.omniroute.santiago.ui

import androidx.compose.ui.geometry.Rect
import kotlin.math.max
import kotlin.math.min

/*
 * Where opaque UI lies behind the floating bar. The bar keeps its live glass the whole time; only the part of it
 * that a page or sheet has reached shows the dense veil (the `cover` of liquidGlassSurface). All in root pixels.
 */

/** How far Settings is in (0..1), as `settingsPeekSurface` places it. Without a [peek] it is either there or not. */
internal fun settingsShownSlide(settingsOpen: Boolean, peek: SettingsPeekState?, reducedMotion: Boolean): Float =
    when {
        // Without motion only a finger moves the page. Otherwise it is committed or gone, whatever the slide says.
        peek == null || reducedMotion && !peek.peeking -> if (settingsOpen) 1f else 0f
        else -> peek.slide
    }

/**
 * The part of a window [rootWidth] wide that Settings covers at [slide]: from the page's leading edge outward to the
 * side it came from, over the whole height. Null while no part of it is in.
 */
internal fun settingsCover(slide: Float, rootWidth: Float, rtl: Boolean): Rect? {
    if (!(slide > 0f)) return null
    // All in, or no window measured yet: rather too much veil than a page showing through.
    if (slide >= 1f || !(rootWidth > 0f)) return EVERYTHING
    val offset = settingsHorizontalOffsetPx(slide, rootWidth, rtl)
    return if (rtl) EVERYTHING.copy(right = rootWidth + offset) else EVERYTHING.copy(left = offset)
}

/**
 * One cover for a surface at [area] out of what a Settings [page] and a [sheet] cover. Only what touches the surface
 * counts, so a side pane next to the bar never joins in. Where both cover a different part of it, the box around the
 * two does: a corner of map with too much veil for a moment, never a page or sheet showing through.
 */
internal fun barCover(page: Rect?, sheet: Rect?, area: Rect): Rect? =
    when {
        page == null || sheet == null -> page ?: sheet
        !sheet.overlaps(area) || page.covers(area) -> page
        !page.overlaps(area) || sheet.covers(area) -> sheet
        else ->
            Rect(
                min(page.left, sheet.left),
                min(page.top, sheet.top),
                max(page.right, sheet.right),
                max(page.bottom, sheet.bottom),
            )
    }

private fun Rect.covers(area: Rect) =
    left <= area.left && top <= area.top && right >= area.right && bottom >= area.bottom

private val EVERYTHING =
    Rect(
        Float.NEGATIVE_INFINITY,
        Float.NEGATIVE_INFINITY,
        Float.POSITIVE_INFINITY,
        Float.POSITIVE_INFINITY,
    )
