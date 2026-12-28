package app.omniroute.santiago.search

import app.omniroute.santiago.inSwitzerland
import app.omniroute.santiago.map.contains
import app.omniroute.santiago.storage.metres
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place

/** Match the visible map. Only destination queries are relative to a manually selected start. */
internal fun searchOrigin(
    center: Coord,
    bounds: BBox?,
    gps: Coord?,
    origin: Place?,
    pickingDestination: Boolean,
): Coord {
    if (pickingDestination && origin != null && origin.hasPos() && bounds?.contains(origin.pos) == true)
        return origin.pos
    return gps?.takeIf { it.inSwitzerland() && (bounds?.contains(it) ?: (metres(it, center) < 5000)) } ?: center
}

/** Narrow ordinary suggestions during debounce, dropping old category and network status. */
internal fun SearchResults.narrowed(text: String, area: BBox?): SearchResults? {
    if (category != null || text.isBlank()) return null
    val tokens = tokenizeWords(text)
    if (tokens.isEmpty()) return null
    val kept = items.filter { p ->
        (area == null || area.holds(p)) &&
            (matchesTokens(p.name, tokens) || matchesTokens(p.name + " " + p.detail, tokens))
    }
    return kept.takeIf { it.isNotEmpty() }?.let { SearchResults(it) }
}
