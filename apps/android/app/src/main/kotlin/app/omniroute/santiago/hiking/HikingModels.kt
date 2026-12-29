package app.omniroute.santiago.hiking

/** A point along a hike: WGS84 longitude, latitude, and optional elevation in metres. */
data class HikePoint(
    val lon: Double,
    val lat: Double,
    val ele: Double? = null,
)

/** Classification of a signed SchweizMobil hiking route by its route number. */
enum class RouteKind(val label: String) {
    NATIONAL("National"),
    REGIONAL("Regional"),
    LOCAL("Local"),
}

/** A signed SchweizMobil route number and its hierarchy tier. */
data class RouteSign(
    val number: Int,
    val kind: RouteKind,
)

/**
 * A hiking trail: either a signed SchweizMobil route (`id` starts with `"s:"`) or an imported GPX hike (`id` starts
 * with `"g:"`).
 */
data class Hike(
    val id: String,
    val name: String,
    val stretch: String,
    val points: List<HikePoint>,
    /** The way between the parts of an imported file, which nobody walked: not part of its length. */
    val gapKm: Double = 0.0,
) {
    val isImported: Boolean
        get() = id.startsWith("g:")

    val isSigned: Boolean
        get() = id.startsWith("s:")
}

/** Lightweight listing entry for a signed route before its GeoJSON geometry is fetched. */
data class RouteRow(
    val id: String,
    val name: String,
    val stretch: String,
)

/** Cumulative ascent and descent in metres along an elevation profile. */
data class ClimbStats(
    val up: Int,
    val down: Int,
)

/** Computed display metrics for a hike card. */
data class HikeStats(
    val distanceKm: Double,
    val climb: ClimbStats?,
    val walkingMinutes: Int,
    val minEle: Double?,
    val maxEle: Double?,
)

/** Elevation profile fetch/availability status for the currently open hike card. */
enum class HeightsStatus {
    LOADING,
    READY,
    UNAVAILABLE,
}

/** Result of parsing a GPX document. */
data class ParsedGpx(
    val name: String,
    val points: List<HikePoint>,
    val gapKm: Double = 0.0,
)

/** Split SchweizMobil title into main route name and optional `"From – To"` stretch. */
data class SplitTitle(
    val name: String,
    val stretch: String,
)

/** Trail highlight color matching `apps/web/src/extensions/hiking/index.ts` and `hiking.css`. */
const val HIKE_TRAIL_COLOR = "#C55A82"

/** Swiss hiking signpost green (Pantone 368 C, `#4AAC24`). */
const val HIKING_SIGN_GREEN_ARGB = 0xFF4AAC24L

/** FSDI attribution string required by swisstopo / SchweizMobil terms. */
const val HIKE_ATTRIBUTION = "Routes © FEDRO, cantons, SchweizMobil · heights © swisstopo"

/** Attribution note shown on imported GPX hike cards. */
const val HIKE_GPX_NOTE = "From your GPX file. Heights © swisstopo where the file has none."

/** Maximum GPX file size accepted for import (50 MB, matching `docs/hiking.md`). */
const val MAX_IMPORT_FILE_BYTES = 50_000_000L

/** Maximum points retained per imported hike on device. */
const val KEEP_POINTS = 1500

/** Maximum serialized JSON characters across all stored hikes (~40 hikes of 1,500 points). */
const val KEEP_CHARS = 2_000_000

/** Maximum profile sample points requested from swisstopo or retained from GPX `<ele>`. */
const val PROFILE_MAX_POINTS = 300

/** Maximum GPX points parsed from a single file to bound memory on adversarial inputs. */
const val MAX_PARSED_GPX_POINTS = 500_000

/** Maximum GPX text length accepted by [parseGpx]. */
const val MAX_GPX_TEXT_CHARS = 52_000_000
