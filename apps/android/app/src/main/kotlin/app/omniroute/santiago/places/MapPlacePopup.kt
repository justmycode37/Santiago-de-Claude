package app.omniroute.santiago.places

import app.omniroute.santiago.community.COMMUNITY_PLACE_PREFIX
import app.omniroute.santiago.community.LocatedPlace
import app.omniroute.santiago.community.PlaceCatalog
import app.omniroute.santiago.community.PlaceStore
import app.omniroute.santiago.community.parsePlaceId
import kante.v1.Place

// Pure model & fast lookup for bundled map places (toilets, drinking water, pharmacies, etc.),
// matching apps/web/src/app/map-places.ts openPlace() 1-to-1. Zero Android/Compose dependencies so every
// rule and timing path is directly unit-testable.

/**
 * A tag pill on the map-place popup (`.pl-tags`): [key] is localized; optional [suffix] (e.g. "CHF 1.00") stays
 * verbatim.
 */
internal data class MapPlaceTag(val key: String, val suffix: String = "") {
    fun format(localize: (String) -> String): String =
        if (suffix.isEmpty()) localize(key) else "${localize(key)} $suffix"
}

/** A detail row on the map-place popup (`.pl-rows`). */
internal data class MapPlaceRowItem(
    val label: String,
    val value: String,
    val link: String? = null,
    /** True when [value] is a known UI phrase ("Day and night") rather than a proper name/address. */
    val translateValue: Boolean = false,
    /**
     * Non-null when [value] is a raw OSM opening_hours string that can show live open/closed state + expandable week.
     */
    val openingHoursRaw: String? = null,
    /** Optional verbatim price prefix for mixed-fee rows ("CHF 1.00" + "for some of the toilets"). */
    val pricePrefix: String? = null,
)

/** Everything the web map-place popup (`openPlace()` in apps/web/src/app/map-places.ts) renders. */
internal data class MapPlacePopupModel(
    val title: String,
    /** True when [title] is the category label (unnamed place) and should be localized. */
    val titleIsKind: Boolean,
    /** The category label shown under a proper name; null when unnamed (never repeats the title). */
    val subtitle: String?,
    val groupKey: String,
    val colorName: String,
    val glyphPath: String,
    val fillArgb: Long,
    val inkArgb: Long,
    val tags: List<MapPlaceTag>,
    val rows: List<MapPlaceRowItem>,
    val source: String,
    /** True once backed by the tile's full record; false for an immediate cold-start pin preview. */
    val enriched: Boolean,
)

private val MAP_PLACE_WHEELCHAIR =
    mapOf(
        "yes" to "Wheelchair accessible",
        "limited" to "Partly wheelchair accessible",
        "no" to "Not wheelchair accessible",
    )

private val MAP_PLACE_ACCESS =
    mapOf(
        "customers" to "Customers only",
        "private" to "Private",
        "permit" to "Permit needed",
        "key" to "Key needed",
        "permissive" to "Open to the public",
        "wheelchair" to "Wheelchair users only",
        "unsure" to "May be closed or locked",
    )

private const val DEFAULT_NAVY_FILL = 0xFF344D77L
private const val DEFAULT_INK = 0xFFFFFFFFL

/** True for a bundled map-places pin (`pl:<group>:<lon µ°>:<lat µ°>`), e.g. public toilets and fountains. */
internal fun isBundledMapPlace(place: Place): Boolean = place.id.startsWith(COMMUNITY_PLACE_PREFIX)

private fun groupVisual(groupKey: String, glyphKey: String): Triple<String, Pair<Long, Long>, String> {
    val group = PlaceCatalog.groups.firstOrNull { it.key == groupKey }
    val colorName = group?.color ?: "navy"
    val colors = PlaceCatalog.colors[colorName] ?: (DEFAULT_NAVY_FILL to DEFAULT_INK)
    val glyphPath = PlaceCatalog.glyphs[glyphKey] ?: group?.let { PlaceCatalog.glyphs[it.glyph] } ?: ""
    return Triple(colorName, colors, glyphPath)
}

/** Builds the exact web popup model (`apps/web/src/app/map-places.ts` `openPlace()`) from a full tile record. */
internal fun mapPlacePopupFromLocated(located: LocatedPlace, source: String): MapPlacePopupModel {
    val row = located.row
    val cat = located.category
    fun s(key: String) = row.text(key)

    val named = !row.name.isNullOrBlank()
    val title = if (named) row.name!! else cat.label
    val (colorName, colors, glyphPath) = groupVisual(cat.group, cat.glyph)

    val tags = ArrayList<MapPlaceTag>(6)
    when (s("f")) {
        "no" -> tags += MapPlaceTag("Free")
        "yes" -> tags += MapPlaceTag("Fee", s("pr").orEmpty())
        "mixed" -> tags += MapPlaceTag("Partly free")
    }
    val w = s("w")
    val tw = s("tw")
    if (w != null || (tw != null && tw != "yes")) {
        MAP_PLACE_WHEELCHAIR[w ?: tw]?.let { tags += MapPlaceTag(it) }
    }
    if (tw == "yes") tags += MapPlaceTag("Wheelchair toilet")
    if (tw == "no" && w != null && w != "no") tags += MapPlaceTag("No wheelchair toilet")
    if (row.flag("e")) tags += MapPlaceTag("Eurokey")
    if (row.flag("c")) tags += MapPlaceTag("Baby changing")
    s("k")?.let { MAP_PLACE_ACCESS[it] }?.let { tags += MapPlaceTag(it) }

    val rows = ArrayList<MapPlaceRowItem>(6)
    s("a")?.let { rows += MapPlaceRowItem("Address", it) }
    s("h")?.let { hours ->
        if (hours == "24/7") {
            rows += MapPlaceRowItem("Open", "Day and night", translateValue = true)
        } else {
            rows += MapPlaceRowItem("Opening hours", hours, openingHoursRaw = hours)
        }
    }
    val feeText = s("ft")
    val mixedPrice = if (feeText == null && s("f") == "mixed") s("pr") else null
    when {
        feeText != null -> rows += MapPlaceRowItem("Fee", feeText)
        mixedPrice != null ->
            rows +=
                MapPlaceRowItem(
                    label = "Fee",
                    value = "for some of the toilets",
                    translateValue = true,
                    pricePrefix = mixedPrice,
                )
    }
    s("l")?.let { rows += MapPlaceRowItem("Floor", it) }
    s("d")?.let { rows += MapPlaceRowItem("About", it) }
    s("o")?.let { rows += MapPlaceRowItem("Run by", it) }
    s("p")?.let { rawPhone ->
        rows += MapPlaceRowItem("Phone", phoneText(rawPhone), link = phoneUri(rawPhone))
    }
    s("u")?.let { rawUrl ->
        val safeUrl = websiteUrl(rawUrl)
        val display = if (safeUrl != null) websiteHost(safeUrl) else rawUrl
        rows += MapPlaceRowItem("Website", display, link = safeUrl)
    }

    return MapPlacePopupModel(
        title = title,
        titleIsKind = !named,
        subtitle = if (named) cat.label else null,
        groupKey = cat.group,
        colorName = colorName,
        glyphPath = glyphPath,
        fillArgb = colors.first,
        inkArgb = colors.second,
        tags = tags,
        rows = rows,
        source = source.ifBlank { "OpenStreetMap" },
        enriched = true,
    )
}

/**
 * Immediate Frame-0 popup model built solely from the tapped `Place` pin (zero disk/tile I/O). Used on cold starts
 * before the tile has finished loading, then seamlessly replaced by [mapPlacePopupFromLocated].
 */
internal fun mapPlacePopupFromPin(place: Place): MapPlacePopupModel {
    val ref = parsePlaceId(place.id)
    val groupKey = ref?.group.orEmpty()
    val (colorName, colors, glyphPath) = groupVisual(groupKey, place.icon)
    val label =
        place.category.ifBlank {
            PlaceCatalog.groups.firstOrNull { it.key == groupKey }?.label.orEmpty()
        }
    val title = place.name.ifBlank { label }
    val titleIsKind = label.isNotEmpty() && title.equals(label, ignoreCase = true)
    val subtitle = if (!titleIsKind && label.isNotEmpty()) label else null

    val tags = ArrayList<MapPlaceTag>(2)
    val w = place.info.wheelchair.trim().lowercase(java.util.Locale.ROOT)
    MAP_PLACE_WHEELCHAIR[w]?.let { tags += MapPlaceTag(it) }

    val rows = ArrayList<MapPlaceRowItem>(4)
    val split = kindAndAddress(place.name, place.category, place.detail)
    if (split.address.isNotBlank()) {
        rows += MapPlaceRowItem("Address", split.address)
    }
    val hours = place.info.openingHours.trim()
    if (hours.isNotEmpty()) {
        if (hours == "24/7") {
            rows += MapPlaceRowItem("Open", "Day and night", translateValue = true)
        } else {
            rows += MapPlaceRowItem("Opening hours", hours, openingHoursRaw = hours)
        }
    }
    val rawPhone = place.info.phone.trim()
    if (rawPhone.isNotEmpty()) {
        rows += MapPlaceRowItem("Phone", phoneText(rawPhone), link = phoneUri(rawPhone))
    }
    val rawUrl = place.info.website.trim()
    if (rawUrl.isNotEmpty()) {
        val safeUrl = websiteUrl(rawUrl)
        rows += MapPlaceRowItem("Website", if (safeUrl != null) websiteHost(safeUrl) else rawUrl, link = safeUrl)
    }

    return MapPlacePopupModel(
        title = title,
        titleIsKind = titleIsKind,
        subtitle = subtitle,
        groupKey = groupKey,
        colorName = colorName,
        glyphPath = glyphPath,
        fillArgb = colors.first,
        inkArgb = colors.second,
        tags = tags,
        rows = rows,
        source = "OpenStreetMap",
        enriched = false,
    )
}

/**
 * Lock-free, zero-I/O Frame-0 lookup for a tapped map place. When the pin's tile is already in memory (the common case
 * for tapping a visible map pin), returns the full enriched [MapPlacePopupModel] synchronously in microseconds. Returns
 * null immediately if cold (no file I/O, no lock contention) or if no row matches the pin's group.
 */
internal fun cachedMapPlacePopup(store: PlaceStore, place: Place): MapPlacePopupModel? {
    val ref = parsePlaceId(place.id) ?: return null
    val found =
        store.cachedPlaceAt(
            lon = ref.lon,
            lat = ref.lat,
            group = ref.group,
            expectedName = place.name,
        ) ?: return null
    return mapPlacePopupFromLocated(found, store.sourceOf(found.row))
}

/**
 * Background (`Dispatchers.IO`) loader for a cold-started map place tap. Falls back to [mapPlacePopupFromPin] when the
 * tile or record is unavailable or wrong group.
 */
internal fun loadMapPlacePopup(store: PlaceStore, place: Place): MapPlacePopupModel {
    val ref = parsePlaceId(place.id) ?: return mapPlacePopupFromPin(place)
    val found =
        store.placeAt(
            lon = ref.lon,
            lat = ref.lat,
            group = ref.group,
            expectedName = place.name,
        ) ?: return mapPlacePopupFromPin(place)
    return mapPlacePopupFromLocated(found, store.sourceOf(found.row))
}
