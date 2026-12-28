package app.omniroute.santiago.terrain

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.Platforms
import java.text.Normalizer
import java.util.Locale
import java.util.WeakHashMap
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Vehicle
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * Pure 3D relief transit station indexing, viewport framing, hierarchical thinning, multi-anchor collision placement,
 * ridge occlusion, contrast palettes, and hit-testing.
 *
 * Free of Android graphics and Compose types so all invariants run directly in plain JVM unit tests.
 */
internal enum class TerrainStopMode(
    val proto: Mode,
    val bit: Int,
    val baseImportance: Float,
) {
    RAIL(Mode.MODE_RAIL, 1 shl 0, 210f),
    CABLEWAY(Mode.MODE_CABLEWAY, 1 shl 1, 144f),
    BOAT(Mode.MODE_BOAT, 1 shl 2, 138f),
    TRAM(Mode.MODE_TRAM, 1 shl 3, 120f),
    BUS(Mode.MODE_BUS, 1 shl 4, 88f);

    companion object {
        fun from(mode: Mode?): TerrainStopMode =
            when (mode) {
                Mode.MODE_RAIL,
                Mode.MODE_RACK -> RAIL
                Mode.MODE_CABLEWAY,
                Mode.MODE_FUNICULAR,
                Mode.MODE_LIFT -> CABLEWAY
                Mode.MODE_BOAT -> BOAT
                Mode.MODE_TRAM,
                Mode.MODE_METRO -> TRAM
                else -> BUS
            }

        fun modesFor(primary: TerrainStopMode, mask: Int): List<Mode> {
            val out = ArrayList<Mode>(5)
            out += primary.proto
            for (entry in entries) {
                if (entry != primary && (mask and entry.bit) != 0) out += entry.proto
            }
            return out
        }
    }
}

/** Input seed for constructing a [TerrainStopIndex] without requiring binary PLF2 encoding in tests. */
internal data class TerrainStopSeed(
    val id: String,
    val name: String,
    val lat: Double,
    val lon: Double,
    val mode: Mode,
    val quayCount: Int = 1,
    val namedQuays: Int = quayCount,
    val hasSectors: Boolean = false,
)

/** One deduplicated Swiss transit station or local stop in [TerrainStopIndex]. */
internal class TerrainStopRecord(
    val id: String,
    val name: String,
    val lat: Double,
    val lon: Double,
    val primaryMode: TerrainStopMode,
    val modeMask: Int,
    val quayCount: Int,
    val isInterchange: Boolean,
    val shadowedByRail: Boolean,
    val importance: Float,
    val line1: String,
    val line2: String?,
) {
    val isMajor: Boolean
        get() = primaryMode == TerrainStopMode.RAIL || isInterchange

    val eligibleMajorZoom: Boolean
        get() = isMajor && !shadowedByRail

    val modeCount: Int
        get() = Integer.bitCount(modeMask).coerceAtLeast(1)

    val stableHash: Int = (id.hashCode() * 31) xor name.hashCode()

    @Volatile private var cachedPlace: Place? = null

    fun toPlace(): Place {
        cachedPlace?.let {
            return it
        }
        val built =
            Place.newBuilder()
                .setId(id)
                .setName(name)
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setIcon("station")
                .addAllModes(TerrainStopMode.modesFor(primaryMode, modeMask))
                .setPos(coord(lat, lon))
                .build()
        cachedPlace = built
        return built
    }
}

/** Zero-allocation text width measurement interface (Skia Paint on Android, calibrated estimator in JVM tests). */
internal fun interface StopTextMeasurer {
    fun measureWidthDp(text: String, fontSizeDp: Float, bold: Boolean): Float

    companion object {
        val ESTIMATE = StopTextMeasurer { text, fontSizeDp, _ ->
            TerrainStopRules.estimateTextWidthDp(text, fontSizeDp)
        }
    }
}

/** High-contrast Swiss cartographic label & symbol palette tuned for daylight topo, night theme, and orthophotos. */
internal data class StopLabelPalette(
    val darkGround: Boolean,
    val textInkArgb: Int,
    val haloStrokeArgb: Int,
    val outerKeylineArgb: Int,
    val symbolRimArgb: Int,
    val symbolOuterArgb: Int,
) {
    fun symbolFillArgb(mode: TerrainStopMode): Int =
        when (mode) {
            TerrainStopMode.RAIL -> if (darkGround) 0xFFE01E26.toInt() else 0xFFD4141B.toInt()
            TerrainStopMode.TRAM -> if (darkGround) 0xFF1E6EC2.toInt() else 0xFF15589C.toInt()
            TerrainStopMode.BUS -> if (darkGround) 0xFF3E5C8F.toInt() else 0xFF344D77.toInt()
            TerrainStopMode.BOAT -> if (darkGround) 0xFF1180A1.toInt() else 0xFF0B6C8A.toInt()
            TerrainStopMode.CABLEWAY -> if (darkGround) 0xFF237566.toInt() else 0xFF1B5E51.toInt()
        }
}

/** Pure zoom, hierarchy, contrast, typography, and collision constants for 3D terrain station labels. */
internal object TerrainStopRules {
    const val MAJOR_MIN_ZOOM = 12.8
    const val LOCAL_MIN_ZOOM = 15.5
    const val LOCAL_PREWARM_ZOOM = 15.3

    const val MAX_PLACED_STOPS = 20
    const val MAX_WINDOW_MAJOR = 84
    const val MAX_WINDOW_LOCAL = 72

    const val COLLISION_PAD_X_DP = 8f
    const val COLLISION_PAD_Y_DP = 6f
    const val SYMBOL_PAD_DP = 5f
    const val SCREEN_MARGIN_DP = 6f
    const val SYMBOL_TEXT_GAP_DP = 4f
    const val HYSTERESIS_BONUS = 26f
    const val TOUCH_PAD_DP = 10f
    const val MIN_TOUCH_RADIUS_DP = 22f

    private val hubSuffix = Regex("(?:\\s+(?:HB|SBB|CFF|FFS|Bahnhof|Gare|Stazione))$", RegexOption.IGNORE_CASE)
    private val combiningMarks = Regex("\\p{M}+")
    private val nonAlphaNum = Regex("[^\\p{L}\\p{N}]+")

    fun normalizeName(value: String): String =
        Normalizer.normalize(value.lowercase(Locale.ROOT), Normalizer.Form.NFD)
            .replace(combiningMarks, "")
            .replace(nonAlphaNum, " ")
            .trim()

    fun isMainHubName(name: String, mode: TerrainStopMode): Boolean {
        val trimmed = name.trim()
        if (hubSuffix.containsMatchIn(trimmed)) return true
        return mode == TerrainStopMode.RAIL && ',' !in trimmed && trimmed.length in 3..22
    }

    fun eligibleAtZoom(zoom: Double, record: TerrainStopRecord): Boolean {
        if (!zoom.isFinite() || zoom < MAJOR_MIN_ZOOM) return false
        if (zoom >= LOCAL_MIN_ZOOM) return true
        return record.eligibleMajorZoom
    }

    /** Sparse label ceiling by zoom and memory tier so tilted relief stays calm and readable. */
    fun maxLabels(zoom: Double, lowMemory: Boolean = false): Int =
        when {
            zoom < MAJOR_MIN_ZOOM -> 0
            zoom < 13.6 -> if (lowMemory) 5 else 8
            zoom < 14.6 -> if (lowMemory) 7 else 10
            zoom < LOCAL_MIN_ZOOM -> if (lowMemory) 8 else 12
            zoom < 16.3 -> if (lowMemory) 10 else 14
            else -> if (lowMemory) 12 else 17
        }.coerceAtMost(MAX_PLACED_STOPS)

    /** Minimum screen separation between placed station anchors so clusters never bunch together. */
    fun minAnchorSpacingDp(zoom: Double, isMajor: Boolean): Float =
        when {
            zoom < 13.6 -> 94f
            zoom < 14.6 -> 82f
            zoom < LOCAL_MIN_ZOOM -> 72f
            zoom < 16.3 -> if (isMajor) 60f else 76f
            else -> if (isMajor) 50f else 64f
        }

    /** Radius in real metres around the camera target within which local z15.5+ stops are shown. */
    fun localRadiusMetres(zoom: Double): Double =
        when {
            zoom < LOCAL_PREWARM_ZOOM -> 0.0
            zoom < 16.0 -> 950.0
            zoom < 16.7 -> 1_250.0
            else -> 1_550.0
        }

    /** Max eye-to-station distance in multiples of camera target distance before horizon haze hides labels. */
    fun majorReachFactor(pitchDeg: Double): Double {
        val p = pitchDeg.coerceIn(0.0, MAX_PITCH) * PI / 180.0
        return 2.55 + 1.15 * sin(p)
    }

    fun fontSizeDp(isMajor: Boolean, importance: Float): Float =
        when {
            isMajor && importance >= 305f -> 13.2f
            isMajor -> 12.2f
            else -> 11.4f
        }

    fun lineHeightDp(fontSizeDp: Float): Float = fontSizeDp * 1.22f

    fun symbolSizeDp(isMajor: Boolean, importance: Float): Float =
        when {
            isMajor && importance >= 305f -> 19.5f
            isMajor -> 17.5f
            else -> 15.0f
        }

    fun haloWidthDp(isMajor: Boolean, darkGround: Boolean): Float =
        when {
            darkGround && isMajor -> 3.6f
            darkGround -> 3.2f
            isMajor -> 3.5f
            else -> 3.1f
        }

    /** Subtle depth taper so midground stations sit behind foreground hubs without shrinking unreadable. */
    fun perspectiveScale(perspRatio: Double, isMajor: Boolean): Float {
        val curved = perspRatio.coerceIn(0.30, 1.55).pow(0.18)
        return if (isMajor) {
            curved.coerceIn(0.86, 1.06).toFloat()
        } else {
            curved.coerceIn(0.82, 1.02).toFloat()
        }
    }

    /** Opacity ramp across zoom entry and far aerial haze; already legible (>= 0.82) right at threshold zooms. */
    fun labelAlpha(zoom: Double, isMajor: Boolean, eyeDistWorld: Double, maxReachWorld: Double): Float {
        val minZ = if (isMajor) MAJOR_MIN_ZOOM else LOCAL_MIN_ZOOM
        if (zoom < minZ || maxReachWorld <= 0.0 || eyeDistWorld > maxReachWorld) return 0f
        val zoomEntry = (0.82 + (zoom - minZ) / 0.25 * 0.18).coerceIn(0.82, 1.0)
        val fadeStart = maxReachWorld * 0.76
        val distFade =
            if (eyeDistWorld <= fadeStart) {
                1.0
            } else {
                ((maxReachWorld - eyeDistWorld) / max(1e-6, maxReachWorld - fadeStart)).coerceIn(0.0, 1.0)
            }
        return (zoomEntry * distFade).toFloat().coerceIn(0f, 1f)
    }

    /**
     * Contrast-tuned palette:
     * - Over orthophotos ([satellite] == true) or dark theme ([dark] == true): crisp bright ink with a deep
     *   charcoal-navy halo so text pops over both bright snow/glaciers and dark forest shadows.
     * - Over daylight topographic map: deep slate-black ink with a strong opaque white halo and subtle outer keyline.
     */
    fun palette(dark: Boolean, satellite: Boolean): StopLabelPalette {
        val darkGround = dark || satellite
        return if (darkGround) {
            StopLabelPalette(
                darkGround = true,
                textInkArgb = 0xFFF8FAFC.toInt(),
                haloStrokeArgb = 0xF20B0F17.toInt(),
                outerKeylineArgb = 0x5205070B,
                symbolRimArgb = 0xFFFFFFFF.toInt(),
                symbolOuterArgb = 0x6606080D,
            )
        } else {
            StopLabelPalette(
                darkGround = false,
                textInkArgb = 0xFF131720.toInt(),
                haloStrokeArgb = 0xF7FFFFFF.toInt(),
                outerKeylineArgb = 0x2610151E,
                symbolRimArgb = 0xFFFFFFFF.toInt(),
                symbolOuterArgb = 0x4710151E,
            )
        }
    }

    /** WCAG 2.x luminance contrast ratio (1..21) between two 0xAARRGGBB / 0xRRGGBB colors. */
    fun contrastRatio(aArgb: Int, bArgb: Int): Double {
        fun channel(rgb: Int, shift: Int): Double {
            val x = ((rgb ushr shift) and 0xff) / 255.0
            return if (x <= 0.03928) x / 12.92 else ((x + 0.055) / 1.055).pow(2.4)
        }
        fun lum(rgb: Int) = 0.2126 * channel(rgb, 16) + 0.7152 * channel(rgb, 8) + 0.0722 * channel(rgb, 0)
        val la = lum(aArgb)
        val lb = lum(bArgb)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /**
     * Splits long Swiss transit names into at most two compact balanced lines (e.g. `"Zürich,\nParadeplatz"`) so labels
     * stay narrow over steep valleys while preserving full station names.
     */
    fun splitDisplayLines(rawName: String): Pair<String, String?> {
        val clean = rawName.trim()
        if (clean.length <= 17) return truncateLine(clean, 20) to null

        val comma = clean.indexOf(", ")
        if (comma in 2..(clean.length - 3)) {
            val first = clean.substring(0, comma + 1).trim()
            val second = clean.substring(comma + 2).trim()
            if (first.length <= 20) {
                return first to truncateLine(second, 20)
            }
        }

        val mid = clean.length / 2
        var bestSplit = -1
        var bestDist = Int.MAX_VALUE
        for (i in 3 until clean.length - 3) {
            val ch = clean[i]
            if (ch == ' ' || ch == '/' || ch == '-') {
                val dist = abs(i - mid)
                if (dist < bestDist) {
                    bestDist = dist
                    bestSplit = i
                }
            }
        }
        if (bestSplit > 0) {
            val sep = clean[bestSplit]
            val line1 =
                if (sep == ' ') clean.substring(0, bestSplit).trim() else clean.substring(0, bestSplit + 1).trim()
            val line2 = clean.substring(bestSplit + 1).trim()
            if (line1.isNotEmpty() && line2.isNotEmpty()) {
                return truncateLine(line1, 20) to truncateLine(line2, 20)
            }
        }
        return truncateLine(clean, 22) to null
    }

    private fun truncateLine(text: String, maxChars: Int): String {
        if (text.length <= maxChars) return text
        return text.take(maxChars - 1).trimEnd { it.isWhitespace() || it.isHighSurrogate() } + "…"
    }

    /** Pure-JVM character width estimate in dp matching bold/semibold sans-serif closely. */
    fun estimateTextWidthDp(text: String, fontSizeDp: Float): Float {
        if (text.isEmpty()) return 0f
        var em = 0f
        for (i in 0 until text.length) {
            em +=
                when (text[i]) {
                    ' ' -> 0.28f
                    ',',
                    '.',
                    '\'',
                    ':',
                    ';',
                    '!',
                    '|',
                    'i',
                    'l',
                    'I',
                    '1' -> 0.32f
                    '-',
                    '/',
                    '(',
                    ')',
                    'f',
                    'j',
                    'r',
                    't' -> 0.42f
                    'm',
                    'w',
                    'M',
                    'W' -> 0.86f
                    in 'A'..'Z',
                    'Ä',
                    'Ö',
                    'Ü' -> 0.68f
                    else -> 0.58f
                }
        }
        return em * fontSizeDp + 2f
    }

    fun metresBetween(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val dx = (lon2 - lon1) * cos(Math.toRadians((lat1 + lat2) * 0.5))
        return 111_195.0 * hypot(dx, lat2 - lat1)
    }
}

/** Geographic query window for bounded background extraction from [TerrainStopIndex]. */
internal data class TerrainStopBounds(
    val westLon: Double,
    val southLat: Double,
    val eastLon: Double,
    val northLat: Double,
    val targetLat: Double,
    val targetLon: Double,
    val includeLocal: Boolean,
    val localRadiusMetres: Double,
) {
    fun covers(required: TerrainStopBounds): Boolean {
        if (required.includeLocal && !includeLocal) return false
        if (
            westLon > required.westLon ||
                eastLon < required.eastLon ||
                southLat > required.southLat ||
                northLat < required.northLat
        ) {
            return false
        }
        // Re-query when zooming in substantially so smaller stations excluded by wide-view caps enter the window.
        val myLonSpan = max(1e-5, eastLon - westLon)
        val reqLonSpan = max(1e-5, required.eastLon - required.westLon)
        val myLatSpan = max(1e-5, northLat - southLat)
        val reqLatSpan = max(1e-5, required.northLat - required.southLat)
        if (myLonSpan > reqLonSpan * 3.4 || myLatSpan > reqLatSpan * 3.4) return false

        if (required.includeLocal) {
            val drift = TerrainStopRules.metresBetween(targetLat, targetLon, required.targetLat, required.targetLon)
            if (drift + required.localRadiusMetres > localRadiusMetres) return false
        }
        return true
    }
}

/** Computes bounded geographic query windows from a 3D [TerrainCamera] without horizon runaway. */
internal object TerrainStopFraming {
    fun requiredBounds(
        cam: TerrainCamera,
        frame: WorldFrame,
        widthPx: Int,
        heightPx: Int,
        density: Float,
    ): TerrainStopBounds? {
        if (cam.zoom < TerrainStopRules.MAJOR_MIN_ZOOM || widthPx <= 0 || heightPx <= 0) return null
        val dp = density.coerceAtLeast(0.5f)
        val hDp = max(1.0, heightPx / dp.toDouble())
        val maxReach = cam.distance(hDp) * TerrainStopRules.majorReachFactor(cam.pitchDeg)
        val fp = ViewCoverage.footprint(cam, widthPx, heightPx, dp)

        var minX = cam.targetX
        var maxX = cam.targetX
        var minY = cam.targetY
        var maxY = cam.targetY

        fun includeClamped(wx: Double, wy: Double) {
            val dx = wx - fp.eyeX
            val dy = wy - fp.eyeY
            val d = hypot(dx, dy)
            val scale = if (d > maxReach && d > 1e-6) maxReach / d else 1.0
            val cx = fp.eyeX + dx * scale
            val cy = fp.eyeY + dy * scale
            minX = min(minX, cx)
            maxX = max(maxX, cx)
            minY = min(minY, cy)
            maxY = max(maxY, cy)
        }

        includeClamped(fp.eyeX, fp.eyeY)
        for (i in fp.xs.indices) includeClamped(fp.xs[i], fp.ys[i])

        val targetLat = frame.lat(cam.targetY)
        val targetLon = frame.lon(cam.targetX)
        val includeLocal = cam.zoom >= TerrainStopRules.LOCAL_PREWARM_ZOOM
        val localRadius = if (includeLocal) TerrainStopRules.localRadiusMetres(cam.zoom) else 0.0
        if (includeLocal && localRadius > 0.0) {
            val rWorld = frame.z(localRadius, cam.targetY)
            minX = min(minX, cam.targetX - rWorld)
            maxX = max(maxX, cam.targetX + rWorld)
            minY = min(minY, cam.targetY - rWorld)
            maxY = max(maxY, cam.targetY + rWorld)
        }

        val westLon = frame.lon(minX).coerceIn(-180.0, 180.0)
        val eastLon = frame.lon(maxX).coerceIn(-180.0, 180.0)
        val southLat = frame.lat(minY).coerceIn(-MAX_LATITUDE, MAX_LATITUDE)
        val northLat = frame.lat(maxY).coerceIn(-MAX_LATITUDE, MAX_LATITUDE)
        return TerrainStopBounds(
            westLon = min(westLon, eastLon),
            southLat = min(southLat, northLat),
            eastLon = max(westLon, eastLon),
            northLat = max(southLat, northLat),
            targetLat = targetLat,
            targetLon = targetLon,
            includeLocal = includeLocal,
            localRadiusMetres = localRadius,
        )
    }

    /** Expands [required] with pan/orbit hysteresis so small camera gestures need zero re-queries. */
    fun paddedWindow(required: TerrainStopBounds, padFraction: Double = 0.38): TerrainStopBounds {
        val rawLonSpan = max(1e-5, required.eastLon - required.westLon)
        val rawLatSpan = max(1e-5, required.northLat - required.southLat)
        val lonSpan = max(0.008, rawLonSpan)
        val latSpan = max(0.006, rawLatSpan)
        val cosLat = cos(Math.toRadians(required.targetLat)).coerceAtLeast(0.2)
        // Tilted portrait frustums are elongated along the view axis; add a cross-axis margin from
        // the longer axis (clamped below covers()'s span-shrinkage threshold) so modest orbits hold.
        val crossMetric = max(lonSpan * cosLat, latSpan) * (padFraction * 0.72)
        val padLon = max(lonSpan * padFraction, min(rawLonSpan * 1.15, crossMetric / cosLat))
        val padLat = max(latSpan * padFraction, min(rawLatSpan * 1.15, crossMetric))
        return TerrainStopBounds(
            westLon = (required.westLon - padLon).coerceIn(-180.0, 180.0),
            southLat = (required.southLat - padLat).coerceIn(-MAX_LATITUDE, MAX_LATITUDE),
            eastLon = (required.eastLon + padLon).coerceIn(-180.0, 180.0),
            northLat = (required.northLat + padLat).coerceIn(-MAX_LATITUDE, MAX_LATITUDE),
            targetLat = required.targetLat,
            targetLon = required.targetLon,
            includeLocal = required.includeLocal,
            localRadiusMetres = if (required.includeLocal) required.localRadiusMetres * 1.45 + 220.0 else 0.0,
        )
    }
}

/** Pre-projected, pre-measured candidate inside a bounded [TerrainStopWindow] for fast per-frame layout. */
internal class TerrainStopWindowItem(
    val record: TerrainStopRecord,
    val worldX: Double,
    val worldY: Double,
    val fontSizeDp: Float,
    val lineHeightDp: Float,
    val symbolSizeDp: Float,
    val line1WidthDp: Float,
    val line2WidthDp: Float,
    val textWidthDp: Float,
    val textHeightDp: Float,
)

/** Immutable bounded candidate set around the active 3D viewport, built off the UI thread. */
internal class TerrainStopWindow(
    val bounds: TerrainStopBounds,
    val items: List<TerrainStopWindowItem>,
)

/**
 * Compact spatial-grid station index built once from bundled ATLAS [Platforms] on a background dispatcher. Subsequent
 * viewport queries inspect only the overlapping grid cells, never walking the full 27,000-stop dataset on camera moves
 * or render frames.
 */
internal class TerrainStopIndex
private constructor(
    val stopCount: Int,
    private val majorCells: Array<List<TerrainStopRecord>>,
    private val localCells: Array<List<TerrainStopRecord>>,
    private val outsideMajor: List<TerrainStopRecord>,
    private val outsideLocal: List<TerrainStopRecord>,
) {
    /** Queries bounded candidates inside [bounds], precomputing [frame] world coordinates and text metrics. */
    fun queryWindow(
        bounds: TerrainStopBounds,
        frame: WorldFrame,
        measurer: StopTextMeasurer = StopTextMeasurer.ESTIMATE,
    ): TerrainStopWindow {
        val c0 = lonCol(bounds.westLon)
        val c1 = lonCol(bounds.eastLon)
        val r0 = latRow(bounds.southLat)
        val r1 = latRow(bounds.northLat)
        val touchesOutside =
            bounds.westLon < GRID_MIN_LON ||
                bounds.eastLon > GRID_MAX_LON ||
                bounds.southLat < GRID_MIN_LAT ||
                bounds.northLat > GRID_MAX_LAT

        val majors = ArrayList<TerrainStopRecord>(96)
        for (r in r0..r1) {
            val rowOffset = r * GRID_COLS
            for (c in c0..c1) {
                val cell = majorCells[rowOffset + c]
                for (i in cell.indices) {
                    val s = cell[i]
                    if (s.lon in bounds.westLon..bounds.eastLon && s.lat in bounds.southLat..bounds.northLat) {
                        majors += s
                    }
                }
            }
        }
        if (touchesOutside) {
            for (s in outsideMajor) {
                if (s.lon in bounds.westLon..bounds.eastLon && s.lat in bounds.southLat..bounds.northLat) {
                    majors += s
                }
            }
        }
        majors.sortWith(recordImportanceComparator)

        val locals = ArrayList<TerrainStopRecord>(if (bounds.includeLocal) 96 else 0)
        if (bounds.includeLocal && bounds.localRadiusMetres > 0.0) {
            val dLat = bounds.localRadiusMetres / 111_195.0
            val cosLat = cos(Math.toRadians(bounds.targetLat)).coerceAtLeast(0.2)
            val dLon = dLat / cosLat
            val lWest = max(bounds.westLon, bounds.targetLon - dLon)
            val lEast = min(bounds.eastLon, bounds.targetLon + dLon)
            val lSouth = max(bounds.southLat, bounds.targetLat - dLat)
            val lNorth = min(bounds.northLat, bounds.targetLat + dLat)
            if (lWest <= lEast && lSouth <= lNorth) {
                val lc0 = lonCol(lWest)
                val lc1 = lonCol(lEast)
                val lr0 = latRow(lSouth)
                val lr1 = latRow(lNorth)
                for (r in lr0..lr1) {
                    val rowOffset = r * GRID_COLS
                    for (c in lc0..lc1) {
                        val cell = localCells[rowOffset + c]
                        for (i in cell.indices) {
                            val s = cell[i]
                            if (
                                s.lon in lWest..lEast &&
                                    s.lat in lSouth..lNorth &&
                                    TerrainStopRules.metresBetween(bounds.targetLat, bounds.targetLon, s.lat, s.lon) <=
                                        bounds.localRadiusMetres
                            ) {
                                locals += s
                            }
                        }
                    }
                }
                if (touchesOutside) {
                    for (s in outsideLocal) {
                        if (
                            s.lon in lWest..lEast &&
                                s.lat in lSouth..lNorth &&
                                TerrainStopRules.metresBetween(bounds.targetLat, bounds.targetLon, s.lat, s.lon) <=
                                    bounds.localRadiusMetres
                        ) {
                            locals += s
                        }
                    }
                }
                locals.sortWith(recordImportanceComparator)
            }
        }

        val majorCap = min(majors.size, TerrainStopRules.MAX_WINDOW_MAJOR)
        val localCap = min(locals.size, TerrainStopRules.MAX_WINDOW_LOCAL)
        val out = ArrayList<TerrainStopWindowItem>(majorCap + localCap)
        for (i in 0 until majorCap) out += toWindowItem(majors[i], frame, measurer)
        for (i in 0 until localCap) out += toWindowItem(locals[i], frame, measurer)
        return TerrainStopWindow(bounds, out)
    }

    private fun toWindowItem(
        record: TerrainStopRecord,
        frame: WorldFrame,
        measurer: StopTextMeasurer,
    ): TerrainStopWindowItem {
        val fontDp = TerrainStopRules.fontSizeDp(record.isMajor, record.importance)
        val lhDp = TerrainStopRules.lineHeightDp(fontDp)
        val symDp = TerrainStopRules.symbolSizeDp(record.isMajor, record.importance)
        val w1 = measurer.measureWidthDp(record.line1, fontDp, bold = record.isMajor)
        val w2 = record.line2?.let { measurer.measureWidthDp(it, fontDp, bold = record.isMajor) } ?: 0f
        val textW = max(w1, w2)
        val textH = if (record.line2 != null) lhDp * 2f else lhDp
        return TerrainStopWindowItem(
            record = record,
            worldX = frame.x(record.lon),
            worldY = frame.y(record.lat),
            fontSizeDp = fontDp,
            lineHeightDp = lhDp,
            symbolSizeDp = symDp,
            line1WidthDp = w1,
            line2WidthDp = w2,
            textWidthDp = textW,
            textHeightDp = textH,
        )
    }

    companion object {
        private const val GRID_MIN_LON = 5.2
        private const val GRID_MAX_LON = 11.2
        private const val GRID_MIN_LAT = 45.2
        private const val GRID_MAX_LAT = 48.2
        private const val GRID_STEP_LON = 0.04
        private const val GRID_STEP_LAT = 0.03
        private const val GRID_COLS = 150
        private const val GRID_ROWS = 100

        private const val TWIN_MERGE_METRES = 140.0
        private const val INTERCHANGE_RADIUS_METRES = 185.0
        private const val RAIL_SHADOW_METRES = 225.0

        private val worldBox: BBox by lazy {
            BBox.newBuilder().setSouthWest(coord(-85.0, -180.0)).setNorthEast(coord(85.0, 180.0)).build()
        }

        private val recordImportanceComparator =
            Comparator<TerrainStopRecord> { a, b ->
                val cmp = b.importance.compareTo(a.importance)
                if (cmp != 0) cmp else a.id.compareTo(b.id)
            }

        private fun lonCol(lon: Double): Int =
            floor((lon - GRID_MIN_LON) / GRID_STEP_LON).toInt().coerceIn(0, GRID_COLS - 1)

        private fun latRow(lat: Double): Int =
            floor((lat - GRID_MIN_LAT) / GRID_STEP_LAT).toInt().coerceIn(0, GRID_ROWS - 1)

        private fun inGrid(lat: Double, lon: Double): Boolean =
            lon in GRID_MIN_LON..GRID_MAX_LON && lat in GRID_MIN_LAT..GRID_MAX_LAT

        /** Extracts all stations once from bundled [Platforms] using only its existing public/internal APIs. */
        fun fromPlatforms(platforms: Platforms): TerrainStopIndex {
            val edgeCount = platforms.edgeCount
            if (edgeCount <= 0 || platforms.size <= 0) return fromSeeds(emptyList())

            val edgeLons = DoubleArray(edgeCount)
            val edgeLats = DoubleArray(edgeCount)
            val edgeHasRef = BooleanArray(edgeCount)
            platforms.visible(worldBox) { edge, lon, lat, ref ->
                if (edge in 0 until edgeCount) {
                    edgeLons[edge] = lon
                    edgeLats[edge] = lat
                    edgeHasRef[edge] = ref.isNotBlank()
                }
            }

            val seeds = ArrayList<TerrainStopSeed>(platforms.size)
            var edge = 0
            while (edge < edgeCount) {
                val sample = platforms.at(edge) ?: break
                val range = platforms.edges(sample.id)
                val first = if (!range.isEmpty() && edge in range) range.first else edge
                val last = if (!range.isEmpty() && edge in range) range.last else edge
                val count = (last - first + 1).coerceAtLeast(1)
                var sumLat = 0.0
                var sumLon = 0.0
                var valid = 0
                var namedQuays = 0
                for (e in first..last) {
                    val la = edgeLats[e]
                    val lo = edgeLons[e]
                    if (la != 0.0 || lo != 0.0) {
                        sumLat += la
                        sumLon += lo
                        valid++
                    }
                    if (edgeHasRef[e]) namedQuays++
                }
                val cLat = if (valid > 0) sumLat / valid else sample.pos.lat
                val cLon = if (valid > 0) sumLon / valid else sample.pos.lon
                if (cLat.isFinite() && cLon.isFinite() && (cLat != 0.0 || cLon != 0.0)) {
                    val hasSectors = platforms.details.signsAt(sample.pos) != null
                    seeds +=
                        TerrainStopSeed(
                            id = sample.id,
                            name = sample.name,
                            lat = cLat,
                            lon = cLon,
                            mode = sample.modesList.firstOrNull() ?: Mode.MODE_BUS,
                            quayCount = count,
                            namedQuays = namedQuays,
                            hasSectors = hasSectors,
                        )
                }
                edge = last + 1
            }
            return fromSeeds(seeds)
        }

        /** Builds the deduplicated, multimodal-classified spatial station index from [seeds]. */
        fun fromSeeds(seeds: List<TerrainStopSeed>): TerrainStopIndex {
            if (seeds.isEmpty()) {
                return TerrainStopIndex(
                    stopCount = 0,
                    majorCells = Array(GRID_COLS * GRID_ROWS) { emptyList() },
                    localCells = Array(GRID_COLS * GRID_ROWS) { emptyList() },
                    outsideMajor = emptyList(),
                    outsideLocal = emptyList(),
                )
            }

            class WorkingStop(
                val id: String,
                val name: String,
                val normName: String,
                val lat: Double,
                val lon: Double,
                val mode: TerrainStopMode,
                var modeMask: Int,
                var quayCount: Int,
                var namedQuays: Int,
                var hasSectors: Boolean,
            )

            val raw = ArrayList<WorkingStop>(seeds.size)
            for (seed in seeds) {
                val trimmed = seed.name.trim()
                if (trimmed.isEmpty() || !seed.lat.isFinite() || !seed.lon.isFinite()) continue
                if (seed.lat !in -MAX_LATITUDE..MAX_LATITUDE || seed.lon !in -180.0..180.0) continue
                val m = TerrainStopMode.from(seed.mode)
                raw +=
                    WorkingStop(
                        id = seed.id,
                        name = trimmed,
                        normName = TerrainStopRules.normalizeName(trimmed),
                        lat = seed.lat,
                        lon = seed.lon,
                        mode = m,
                        modeMask = m.bit,
                        quayCount = seed.quayCount.coerceAtLeast(1),
                        namedQuays = seed.namedQuays.coerceAtLeast(0),
                        hasSectors = seed.hasSectors,
                    )
            }
            // Highest-priority mode and largest quay count first so co-named twins merge into the main stop.
            raw.sortWith(
                compareByDescending<WorkingStop> { it.mode.baseImportance }
                    .thenByDescending { it.quayCount }
                    .thenBy { it.id },
            )

            // Fine ~2 km spatial hash for O(1) neighbor lookups across 27,000 stops.
            val fineBuckets = HashMap<Long, MutableList<WorkingStop>>(raw.size / 2 + 16)
            fun fineKey(lat: Double, lon: Double): Long {
                val gx = floor(lon / 0.025).toLong()
                val gy = floor(lat / 0.018).toLong()
                return (gx shl 32) or (gy and 0xffffffffL)
            }

            // Pass 1: Merge co-named duplicate UIC stops within 140 m (e.g. tram + bus records sharing a square name).
            val merged = ArrayList<WorkingStop>(raw.size)
            for (stop in raw) {
                val gx = floor(stop.lon / 0.025).toLong()
                val gy = floor(stop.lat / 0.018).toLong()
                var twin: WorkingStop? = null
                if (stop.normName.isNotEmpty()) {
                    outer@ for (dx in -1L..1L) for (dy in -1L..1L) {
                        val bucket = fineBuckets[((gx + dx) shl 32) or ((gy + dy) and 0xffffffffL)] ?: continue
                        for (existing in bucket) {
                            if (
                                existing.normName == stop.normName &&
                                    TerrainStopRules.metresBetween(stop.lat, stop.lon, existing.lat, existing.lon) <=
                                        TWIN_MERGE_METRES
                            ) {
                                twin = existing
                                break@outer
                            }
                        }
                    }
                }
                if (twin != null) {
                    twin.modeMask = twin.modeMask or stop.modeMask
                    twin.quayCount += stop.quayCount
                    twin.namedQuays += stop.namedQuays
                    twin.hasSectors = twin.hasSectors || stop.hasSectors
                } else {
                    merged += stop
                    fineBuckets.getOrPut(fineKey(stop.lat, stop.lon)) { ArrayList(4) }.add(stop)
                }
            }

            // Pass 2: Evaluate multimodal interchanges (185 m), rail shadowing (225 m), and Swiss importance scores.
            val majorBuilders = Array(GRID_COLS * GRID_ROWS) { ArrayList<TerrainStopRecord>() }
            val localBuilders = Array(GRID_COLS * GRID_ROWS) { ArrayList<TerrainStopRecord>() }
            val outsideMajor = ArrayList<TerrainStopRecord>()
            val outsideLocal = ArrayList<TerrainStopRecord>()

            for (stop in merged) {
                val gx = floor(stop.lon / 0.025).toLong()
                val gy = floor(stop.lat / 0.018).toLong()
                var clusterModes = stop.modeMask
                var clusterQuays = stop.quayCount
                var shadowedByRail = false

                for (dx in -1L..1L) for (dy in -1L..1L) {
                    val bucket = fineBuckets[((gx + dx) shl 32) or ((gy + dy) and 0xffffffffL)] ?: continue
                    for (other in bucket) {
                        if (other === stop) continue
                        val dist = TerrainStopRules.metresBetween(stop.lat, stop.lon, other.lat, other.lon)
                        if (dist <= INTERCHANGE_RADIUS_METRES) {
                            clusterModes = clusterModes or other.modeMask
                            clusterQuays += other.quayCount
                        }
                        if (
                            stop.mode != TerrainStopMode.RAIL &&
                                other.mode == TerrainStopMode.RAIL &&
                                dist <= RAIL_SHADOW_METRES
                        ) {
                            shadowedByRail = true
                        }
                    }
                }

                val modeCount = Integer.bitCount(clusterModes).coerceAtLeast(1)
                val isRail = stop.mode == TerrainStopMode.RAIL
                val isInterchange =
                    when {
                        isRail -> modeCount >= 2 || stop.quayCount >= 4 || stop.hasSectors
                        modeCount >= 3 -> true
                        (stop.mode == TerrainStopMode.BOAT || stop.mode == TerrainStopMode.CABLEWAY) &&
                            (modeCount >= 2 || stop.quayCount >= 2) -> true
                        stop.mode == TerrainStopMode.TRAM && modeCount >= 2 && clusterQuays >= 6 -> true
                        stop.mode == TerrainStopMode.BUS &&
                            ((modeCount >= 2 && clusterQuays >= 7) || stop.quayCount >= 6) -> true
                        else -> false
                    }

                var importance = stop.mode.baseImportance
                importance += (modeCount - 1) * 26f
                importance += min(stop.quayCount, 24) * 5.5f
                importance += min(stop.namedQuays, 16) * 1.5f
                if (stop.hasSectors) importance += 35f
                if (isInterchange) importance += 22f
                if (TerrainStopRules.isMainHubName(stop.name, stop.mode)) importance += 24f

                val (line1, line2) = TerrainStopRules.splitDisplayLines(stop.name)
                val record =
                    TerrainStopRecord(
                        id = stop.id,
                        name = stop.name,
                        lat = stop.lat,
                        lon = stop.lon,
                        primaryMode = stop.mode,
                        modeMask = clusterModes,
                        quayCount = stop.quayCount,
                        isInterchange = isInterchange,
                        shadowedByRail = shadowedByRail,
                        importance = importance,
                        line1 = line1,
                        line2 = line2,
                    )

                if (inGrid(record.lat, record.lon)) {
                    val idx = latRow(record.lat) * GRID_COLS + lonCol(record.lon)
                    if (record.eligibleMajorZoom) majorBuilders[idx] += record else localBuilders[idx] += record
                } else {
                    if (record.eligibleMajorZoom) outsideMajor += record else outsideLocal += record
                }
            }

            val majorCells =
                Array<List<TerrainStopRecord>>(GRID_COLS * GRID_ROWS) { idx ->
                    val list = majorBuilders[idx]
                    if (list.isEmpty()) emptyList() else list.apply { sortWith(recordImportanceComparator) }
                }
            val localCells =
                Array<List<TerrainStopRecord>>(GRID_COLS * GRID_ROWS) { idx ->
                    val list = localBuilders[idx]
                    if (list.isEmpty()) emptyList() else list.apply { sortWith(recordImportanceComparator) }
                }
            outsideMajor.sortWith(recordImportanceComparator)
            outsideLocal.sortWith(recordImportanceComparator)

            return TerrainStopIndex(
                stopCount = merged.size,
                majorCells = majorCells,
                localCells = localCells,
                outsideMajor = outsideMajor,
                outsideLocal = outsideLocal,
            )
        }
    }
}

/** Screen-space axis-aligned bounding box in pixels. */
internal data class ScreenRect(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float,
) {
    fun intersects(l: Float, t: Float, r: Float, b: Float): Boolean = l < right && r > left && t < bottom && b > top
}

/**
 * HUD chrome, route-end marker, and live-vehicle badge keepout builders for [TerrainStopPlacer] and
 * [TerrainFleetBadgePlanner].
 */
internal object TerrainStopObstacles {
    /**
     * Builds screen-space keepout boxes matching `TerrainControlsOverlay` (top-start Back pill, top-end
     * single/two-column control rail, optional expanded camera controls popover, bottom-start readout/attribution card,
     * and system bars).
     */
    fun hudKeepouts(
        widthPx: Int,
        heightPx: Int,
        density: Float,
        sysLeftPx: Int = 0,
        sysTopPx: Int = 0,
        sysRightPx: Int = 0,
        sysBottomPx: Int = 0,
        twoColumnRail: Boolean = false,
        optionalRailButtons: Int = 0,
        isRtl: Boolean = false,
        controlsExpanded: Boolean = false,
        bottomCardWidthPx: Int = 0,
        bottomCardHeightPx: Int = 0,
    ): List<ScreenRect> {
        if (widthPx <= 0 || heightPx <= 0) return emptyList()
        val dp = density.coerceAtLeast(0.5f)
        val w = widthPx.toFloat()
        val h = heightPx.toFloat()
        val out = ArrayList<ScreenRect>(8)

        if (sysTopPx > 0) out += ScreenRect(0f, 0f, w, min(h, sysTopPx + 4f * dp))
        if (sysBottomPx > 0) out += ScreenRect(0f, max(0f, h - sysBottomPx - 4f * dp), w, h)
        if (sysLeftPx > 0) out += ScreenRect(0f, 0f, min(w, sysLeftPx + 4f * dp), h)
        if (sysRightPx > 0) out += ScreenRect(max(0f, w - sysRightPx - 4f * dp), 0f, w, h)

        // Top-start "Back to map" pill
        val backWidthPx = 188f * dp
        val backBottomPx = min(h, sysTopPx + 64f * dp)
        if (!isRtl) {
            out +=
                ScreenRect(
                    left = 0f,
                    top = 0f,
                    right = min(w, sysLeftPx + backWidthPx),
                    bottom = backBottomPx,
                )
        } else {
            out +=
                ScreenRect(
                    left = max(0f, w - sysRightPx - backWidthPx),
                    top = 0f,
                    right = w,
                    bottom = backBottomPx,
                )
        }

        // Top-end primary control rail:
        // SingleColumn: 12dp top pad + Compass(44) + 10 + Zoom(89) + 10 + Layers(44) + optional*54 + 10 + More(44) =
        // 263 + optional*54 dp.
        // TwoColumn: col2 = 197dp (Compass+Zoom+More), col1 = 44 + optional*54 dp.
        val optCount = optionalRailButtons.coerceIn(0, 3)
        val railWidthPx = (if (twoColumnRail) 116f else 62f) * dp
        val railHeightDp =
            if (twoColumnRail) {
                max(197f, 44f + optCount * 54f) + 18f
            } else {
                267f + optCount * 54f
            }
        val railBottomPx = min(h, sysTopPx + railHeightDp * dp)
        if (!isRtl) {
            val railLeft = max(0f, w - sysRightPx - railWidthPx)
            out +=
                ScreenRect(
                    left = railLeft,
                    top = 0f,
                    right = w,
                    bottom = railBottomPx,
                )
            if (controlsExpanded) {
                out +=
                    ScreenRect(
                        left = max(0f, railLeft - 278f * dp),
                        top = min(h, sysTopPx + 62f * dp),
                        right = railLeft,
                        bottom = min(h, sysTopPx + 364f * dp),
                    )
            }
        } else {
            val railRight = min(w, sysLeftPx + railWidthPx)
            out +=
                ScreenRect(
                    left = 0f,
                    top = 0f,
                    right = railRight,
                    bottom = railBottomPx,
                )
            if (controlsExpanded) {
                out +=
                    ScreenRect(
                        left = railRight,
                        top = min(h, sysTopPx + 62f * dp),
                        right = min(w, railRight + 278f * dp),
                        bottom = min(h, sysTopPx + 364f * dp),
                    )
            }
        }

        // Bottom-start scale/elevation pill & swisstopo attribution
        val cardSpanW = if (bottomCardWidthPx > 0) bottomCardWidthPx + 20f * dp else 276f * dp
        val cardSpanH = if (bottomCardHeightPx > 0) bottomCardHeightPx + 20f * dp else 102f * dp
        if (!isRtl) {
            out +=
                ScreenRect(
                    left = 0f,
                    top = max(0f, h - sysBottomPx - cardSpanH),
                    right = min(w, sysLeftPx + cardSpanW),
                    bottom = h,
                )
        } else {
            out +=
                ScreenRect(
                    left = max(0f, w - sysRightPx - cardSpanW),
                    top = max(0f, h - sysBottomPx - cardSpanH),
                    right = w,
                    bottom = h,
                )
        }
        return out
    }

    /** Keepouts for `TerrainScreen` `Markers` (`Start` and `End` circles + bold text above them). */
    fun routeEndKeepouts(
        paths: List<TerrainPath>,
        frame: WorldFrame,
        cam: TerrainCamera,
        proj: Projector,
        density: Float,
        heightMetres: (worldX: Double, worldY: Double) -> Double?,
    ): List<ScreenRect> {
        if (paths.isEmpty()) return emptyList()
        val dp = density.coerceAtLeast(0.5f)
        val out = ArrayList<ScreenRect>(2)
        fun addPoint(lat: Double, lon: Double) {
            val x = frame.x(lon)
            val y = frame.y(lat)
            val z = heightMetres(x, y)?.let { frame.z(it, y) } ?: cam.targetZ
            val p = proj.project(x, y, z) ?: return
            val sx = p[0].toFloat()
            val sy = p[1].toFloat()
            if (sx < -50f || sy < -50f || sx > proj.widthPx + 50f || sy > proj.heightPx + 50f) return
            out += ScreenRect(sx - 26f * dp, sy - 28f * dp, sx + 26f * dp, sy + 12f * dp)
        }
        val first = paths.first()
        if (first.size > 0) addPoint(first.lats[0], first.lons[0])
        val last = paths.last()
        if (last.size > 0) addPoint(last.lats[last.size - 1], last.lons[last.size - 1])
        return out
    }

    /**
     * Extracts up to [limit] nearest live vehicle `[worldX, worldY, ...]` pairs once per `VehiclesResponse` snapshot so
     * steady-state frames do zero protobuf list scans.
     */
    fun extractVehicleWorldPoints(
        vehicles: List<Vehicle>,
        frame: WorldFrame,
        targetX: Double,
        targetY: Double,
        maxRadiusWorld: Double,
        limit: Int = 96,
        engineTime: Int? = null,
        engineNowS: Double = Double.NaN,
    ): DoubleArray {
        if (vehicles.isEmpty() || limit <= 0) return DoubleArray(0)
        val rSq = maxRadiusWorld * maxRadiusWorld
        val dtS =
            if (engineTime != null && engineNowS.isFinite()) (engineNowS - engineTime).coerceIn(0.0, 90.0) else 0.0
        class Candidate(val distSq: Double, val wx: Double, val wy: Double)
        val near = ArrayList<Candidate>(min(vehicles.size, 96))
        for (v in vehicles) {
            val pos = estimateVehicleCoord(v, dtS) ?: continue
            val la = pos.lat
            val lo = pos.lon
            if (la !in -MAX_LATITUDE..MAX_LATITUDE || lo !in -180.0..180.0 || (pos.latE7 == 0 && pos.lonE7 == 0))
                continue
            val wx = frame.x(lo)
            val wy = frame.y(la)
            val dx = wx - targetX
            val dy = wy - targetY
            val dSq = dx * dx + dy * dy
            if (dSq <= rSq) near += Candidate(dSq, wx, wy)
        }
        if (near.isEmpty()) return DoubleArray(0)
        near.sortBy { it.distSq }
        val n = min(near.size, limit)
        val out = DoubleArray(n * 2)
        for (i in 0 until n) {
            out[i * 2] = near[i].wx
            out[i * 2 + 1] = near[i].wy
        }
        return out
    }

    private fun estimateVehicleCoord(v: Vehicle, dtS: Double = 0.0): Coord? =
        when {
            dtS > 0.2 &&
                (v.from.latE7 != 0 || v.from.lonE7 != 0) &&
                (v.to.latE7 != 0 || v.to.lonE7 != 0) &&
                v.arr > v.dep -> {
                val baseFrac = v.frac.takeIf { it.isFinite() }?.coerceIn(0f, 1f) ?: 0f
                val advance = (dtS / (v.arr - v.dep).toDouble()).toFloat()
                val f = (baseFrac + advance).coerceIn(0f, 1f)
                val la = v.from.lat + (v.to.lat - v.from.lat) * f
                val lo = v.from.lon + (v.to.lon - v.from.lon) * f
                coord(la, lo)
            }
            v.hasPoint() && (v.point.latE7 != 0 || v.point.lonE7 != 0) -> v.point
            (v.from.latE7 != 0 || v.from.lonE7 != 0) && (v.to.latE7 != 0 || v.to.lonE7 != 0) -> {
                val f = v.frac.takeIf { it.isFinite() }?.coerceIn(0f, 1f) ?: 0f
                val la = v.from.lat + (v.to.lat - v.from.lat) * f
                val lo = v.from.lon + (v.to.lon - v.from.lon) * f
                coord(la, lo)
            }
            v.from.latE7 != 0 || v.from.lonE7 != 0 -> v.from
            else -> null
        }

    /** Projects cached vehicle world points into approximate roof-badge screen rectangles. */
    fun projectVehicleBadgeKeepouts(
        worldXY: DoubleArray,
        frame: WorldFrame,
        cam: TerrainCamera,
        proj: Projector,
        density: Float,
        heightMetres: (worldX: Double, worldY: Double) -> Double?,
    ): List<ScreenRect> {
        if (worldXY.isEmpty() || !TerrainFleetRules.visible(cam)) return emptyList()
        val dp = density.coerceAtLeast(0.5f)
        val out = ArrayList<ScreenRect>(worldXY.size / 2)
        var i = 0
        while (i + 1 < worldXY.size) {
            val wx = worldXY[i]
            val wy = worldXY[i + 1]
            i += 2
            val groundM = heightMetres(wx, wy)
            val wz = if (groundM != null) frame.z(groundM + 3.4, wy) else cam.targetZ
            val p = proj.project(wx, wy, wz) ?: continue
            val sx = p[0].toFloat()
            val sy = p[1].toFloat()
            if (sx < 0f || sy < 0f || sx > proj.widthPx || sy > proj.heightPx) continue
            out += ScreenRect(sx - 26f * dp, sy - 33f * dp, sx + 26f * dp, sy + 2f * dp)
        }
        return out
    }
}

/** Label placement side relative to the projected station symbol center. */
internal enum class StopLabelAnchor {
    BELOW,
    RIGHT,
    LEFT,
    ABOVE,
}

/** Preallocated output slot for one placed 3D station label in the current rendered frame. */
internal class PlacedTerrainStop {
    var item: TerrainStopWindowItem? = null
    var anchor: StopLabelAnchor = StopLabelAnchor.BELOW
    var anchorX: Float = 0f
    var anchorY: Float = 0f
    var ndcZ: Float = 0f
    var scale: Float = 1f
    var alpha: Float = 1f
    var symLeft: Float = 0f
    var symTop: Float = 0f
    var symRight: Float = 0f
    var symBottom: Float = 0f
    var txtLeft: Float = 0f
    var txtTop: Float = 0f
    var txtRight: Float = 0f
    var txtBottom: Float = 0f

    fun reset() {
        item = null
    }
}

/** Immutable hit-test snapshot published to [TerrainStops] after each placement pass. */
internal class TerrainStopHitSnapshot(
    private val entries: Array<HitEntry>,
    private val touchPadPx: Float,
    private val minSymbolRadiusPx: Float,
) {
    class HitEntry(
        val record: TerrainStopRecord,
        val anchorX: Float,
        val anchorY: Float,
        val symLeft: Float,
        val symTop: Float,
        val symRight: Float,
        val symBottom: Float,
        val txtLeft: Float,
        val txtTop: Float,
        val txtRight: Float,
        val txtBottom: Float,
        val rank: Int,
    )

    val size: Int
        get() = entries.size

    fun hit(xPx: Float, yPx: Float): Place? {
        if (!xPx.isFinite() || !yPx.isFinite() || entries.isEmpty()) return null
        val directSlack = 2f
        var best: HitEntry? = null
        var bestDirect = false
        var bestDistSq = Float.MAX_VALUE

        for (entry in entries) {
            val symHalf = max((entry.symRight - entry.symLeft) * 0.5f, (entry.symBottom - entry.symTop) * 0.5f)
            val dxSym = xPx - entry.anchorX
            val dySym = yPx - entry.anchorY
            val symCenterDistSq = dxSym * dxSym + dySym * dySym

            val directSymR = symHalf + directSlack
            val padSymR = max(symHalf + touchPadPx, minSymbolRadiusPx)
            val inSymDirect = symCenterDistSq <= directSymR * directSymR
            val inSymPadded = symCenterDistSq <= padSymR * padSymR

            val inTxtDirect =
                xPx >= entry.txtLeft - directSlack &&
                    xPx <= entry.txtRight + directSlack &&
                    yPx >= entry.txtTop - directSlack &&
                    yPx <= entry.txtBottom + directSlack
            val inTxtPadded =
                xPx >= entry.txtLeft - touchPadPx &&
                    xPx <= entry.txtRight + touchPadPx &&
                    yPx >= entry.txtTop - touchPadPx &&
                    yPx <= entry.txtBottom + touchPadPx

            if (!inSymPadded && !inTxtPadded) continue

            val isDirect = inSymDirect || inTxtDirect
            val symEdgeDist = max(0f, sqrt(symCenterDistSq) - symHalf)
            val clampedTx = xPx.coerceIn(entry.txtLeft, entry.txtRight)
            val clampedTy = yPx.coerceIn(entry.txtTop, entry.txtBottom)
            val dtx = xPx - clampedTx
            val dty = yPx - clampedTy
            val txtDistSq = dtx * dtx + dty * dty
            val distSq = min(symEdgeDist * symEdgeDist, txtDistSq)

            val take =
                when {
                    best == null -> true
                    isDirect && !bestDirect -> true
                    !isDirect && bestDirect -> false
                    distSq < bestDistSq - 0.5f -> true
                    abs(distSq - bestDistSq) <= 0.5f -> entry.rank < best.rank
                    else -> false
                }
            if (take) {
                best = entry
                bestDirect = isDirect
                bestDistSq = distSq
            }
        }
        return best?.record?.toPlace()
    }

    companion object {
        val EMPTY = TerrainStopHitSnapshot(emptyArray(), 0f, 0f)
    }
}

/**
 * Projects bounded 3D station candidates onto the latest rendered camera, culls ridge-occluded and far-horizon
 * stations, resolves multi-anchor collisions against each other, HUD chrome, route ends, and live vehicle badges, and
 * emits zero-allocation [PlacedTerrainStop] slots.
 */
internal class TerrainStopPlacer(
    maxCandidates: Int = TerrainStopRules.MAX_WINDOW_MAJOR + TerrainStopRules.MAX_WINDOW_LOCAL + 16,
) {
    private val capacity = max(32, maxCandidates)
    private val order = IntArray(capacity)
    private val scores = FloatArray(capacity)
    private val screenX = FloatArray(capacity)
    private val screenY = FloatArray(capacity)
    private val worldZs = DoubleArray(capacity)
    private val ndcZs = FloatArray(capacity)
    private val scales = FloatArray(capacity)
    private val alphas = FloatArray(capacity)

    private val trialAnchors = Array(4) { StopLabelAnchor.BELOW }

    val placed = Array(TerrainStopRules.MAX_PLACED_STOPS) { PlacedTerrainStop() }
    var count: Int = 0
        private set

    var hadBadgeConflict: Boolean = false
        private set

    fun clear() {
        for (i in 0 until count) placed[i].reset()
        count = 0
        hadBadgeConflict = false
    }

    fun plan(
        candidates: List<TerrainStopWindowItem>,
        cam: TerrainCamera,
        proj: Projector,
        frame: WorldFrame,
        density: Float,
        lowMemory: Boolean = false,
        elevationWorldZ: (worldX: Double, worldY: Double) -> Double?,
        checkRidgeOcclusion: Boolean = true,
        hardObstacles: List<ScreenRect> = emptyList(),
        softObstacles: List<ScreenRect> = emptyList(),
        previousIds: Set<String> = emptySet(),
        previousAnchors: Map<String, StopLabelAnchor> = emptyMap(),
    ): Int {
        clear()
        val widthPx = proj.widthPx
        val heightPx = proj.heightPx
        if (candidates.isEmpty() || cam.zoom < TerrainStopRules.MAJOR_MIN_ZOOM || widthPx <= 0 || heightPx <= 0) {
            return 0
        }
        val dp = density.coerceAtLeast(0.5f)
        val hDp = max(1.0, heightPx / dp.toDouble())
        val camDist = cam.distance(hDp)
        val eye = cam.eye(hDp)
        val eyeX = eye[0]
        val eyeY = eye[1]
        val eyeZ = eye[2]
        val maxReach = camDist * TerrainStopRules.majorReachFactor(cam.pitchDeg)
        val localRadiusWorld =
            if (cam.zoom >= TerrainStopRules.LOCAL_MIN_ZOOM) {
                frame.z(TerrainStopRules.localRadiusMetres(cam.zoom), cam.targetY)
            } else {
                0.0
            }

        val targetDist = max(1.0, hypot(hypot(cam.targetX - eyeX, cam.targetY - eyeY), cam.targetZ - eyeZ))
        val halfW = widthPx * 0.5f
        val halfH = heightPx * 0.5f
        val marginPx = TerrainStopRules.SCREEN_MARGIN_DP * dp

        val n = min(candidates.size, capacity)
        var eligibleCount = 0

        for (i in 0 until n) {
            val item = candidates[i]
            val record = item.record
            if (!TerrainStopRules.eligibleAtZoom(cam.zoom, record)) continue

            if (!record.eligibleMajorZoom) {
                val targetDx = item.worldX - cam.targetX
                val targetDy = item.worldY - cam.targetY
                if (targetDx * targetDx + targetDy * targetDy > localRadiusWorld * localRadiusWorld) continue
            }

            val wz = elevationWorldZ(item.worldX, item.worldY) ?: continue
            val dxEye = item.worldX - eyeX
            val dyEye = item.worldY - eyeY
            val dzEye = wz - eyeZ
            val eyeDist = sqrt(dxEye * dxEye + dyEye * dyEye + dzEye * dzEye)
            if (eyeDist > maxReach || eyeDist <= 1e-3) continue

            val p = proj.project(item.worldX, item.worldY, wz) ?: continue
            val sx = p[0].toFloat()
            val sy = p[1].toFloat()
            val ndcZ = p[2].toFloat()
            if (sx < marginPx || sx > widthPx - marginPx || sy < marginPx || sy > heightPx - marginPx) continue

            val perspRatio = targetDist / eyeDist
            if (!record.eligibleMajorZoom && perspRatio < 0.42) continue

            val alpha = TerrainStopRules.labelAlpha(cam.zoom, record.eligibleMajorZoom, eyeDist, maxReach)
            if (alpha < 0.12f) continue

            var score = record.importance
            score += (perspRatio.coerceIn(0.30, 1.55) * 72.0).toFloat()
            val normDx = (sx - halfW) / max(1f, halfW)
            val normDy = (sy - halfH) / max(1f, halfH)
            score -= hypot(normDx, normDy) * 34f
            if (record.id in previousIds) score += TerrainStopRules.HYSTERESIS_BONUS
            score += ((record.stableHash and 0xff) - 128) / 320f

            val slot = eligibleCount++
            order[slot] = i
            scores[i] = score
            screenX[i] = sx
            screenY[i] = sy
            worldZs[i] = wz
            ndcZs[i] = ndcZ
            scales[i] = TerrainStopRules.perspectiveScale(perspRatio, record.eligibleMajorZoom)
            alphas[i] = alpha
        }

        if (eligibleCount == 0) return 0

        // In-place insertion sort on primitive indices: zero allocations.
        for (a in 1 until eligibleCount) {
            val pick = order[a]
            val pickScore = scores[pick]
            val pickId = candidates[pick].record.id
            var b = a - 1
            while (b >= 0) {
                val prev = order[b]
                val prevScore = scores[prev]
                if (prevScore > pickScore) break
                if (prevScore == pickScore && candidates[prev].record.id <= pickId) break
                order[b + 1] = prev
                b--
            }
            order[b + 1] = pick
        }

        val limit = TerrainStopRules.maxLabels(cam.zoom, lowMemory)
        val padX = TerrainStopRules.COLLISION_PAD_X_DP * dp
        val padY = TerrainStopRules.COLLISION_PAD_Y_DP * dp
        val symPad = TerrainStopRules.SYMBOL_PAD_DP * dp
        val gapPx = TerrainStopRules.SYMBOL_TEXT_GAP_DP * dp
        val doOcclusion = checkRidgeOcclusion && cam.pitchDeg >= 24.0
        val anchors = StopLabelAnchor.entries

        for (rank in 0 until eligibleCount) {
            if (count >= limit) break
            val i = order[rank]
            val item = candidates[i]
            val record = item.record
            val sx = screenX[i]
            val sy = screenY[i]
            val scale = scales[i]

            val minSpacingPx = TerrainStopRules.minAnchorSpacingDp(cam.zoom, record.eligibleMajorZoom) * dp
            val minSpacingSq = minSpacingPx * minSpacingPx
            var tooClose = false
            for (p in 0 until count) {
                val other = placed[p]
                val adx = sx - other.anchorX
                val ady = sy - other.anchorY
                if (adx * adx + ady * ady < minSpacingSq) {
                    tooClose = true
                    break
                }
            }
            if (tooClose) continue

            val symHalf = item.symbolSizeDp * scale * dp * 0.5f
            val symL = sx - symHalf
            val symT = sy - symHalf
            val symR = sx + symHalf
            val symB = sy + symHalf

            if (symL < marginPx || symR > widthPx - marginPx || symT < marginPx || symB > heightPx - marginPx) {
                continue
            }
            if (hitsObstacles(symL, symT, symR, symB, hardObstacles)) continue
            if (hitsPlaced(symL - symPad, symT - symPad, symR + symPad, symB + symPad)) continue

            // Run 3D ridge ray-march only for candidates that cleared screen spacing and symbol collision.
            if (doOcclusion) {
                val stretch = Mercator.stretch(record.lat)
                if (
                    isOccludedByRidge(item.worldX, item.worldY, worldZs[i], eyeX, eyeY, eyeZ, stretch, elevationWorldZ)
                ) {
                    continue
                }
            }

            val txtW = item.textWidthDp * scale * dp
            val txtH = item.textHeightDp * scale * dp

            var chosenAnchor: StopLabelAnchor? = null
            var chosenL = 0f
            var chosenT = 0f
            var chosenR = 0f
            var chosenB = 0f

            var fallbackAnchor: StopLabelAnchor? = null
            var fallbackL = 0f
            var fallbackT = 0f
            var fallbackR = 0f
            var fallbackB = 0f
            var fallbackOverlap = Float.MAX_VALUE

            val symHitsSoft = softObstacles.isNotEmpty() && hitsObstacles(symL, symT, symR, symB, softObstacles)
            if (symHitsSoft) {
                hadBadgeConflict = true
                if (!record.eligibleMajorZoom) continue
            }

            // Preserve prior label side while still clear so moving vehicles never cause anchor flip-flop.
            val prevAnchor = previousAnchors[record.id]
            var trialCount = 0
            if (prevAnchor != null) trialAnchors[trialCount++] = prevAnchor
            for (aIdx in anchors.indices) {
                val a = anchors[aIdx]
                if (a != prevAnchor) trialAnchors[trialCount++] = a
            }

            for (aIdx in 0 until trialCount) {
                val anchor = trialAnchors[aIdx]
                val tl: Float
                val tt: Float
                when (anchor) {
                    StopLabelAnchor.BELOW -> {
                        tl = sx - txtW * 0.5f
                        tt = symB + gapPx
                    }
                    StopLabelAnchor.RIGHT -> {
                        tl = symR + gapPx + 1f * dp
                        tt = sy - txtH * 0.5f
                    }
                    StopLabelAnchor.LEFT -> {
                        tl = symL - gapPx - 1f * dp - txtW
                        tt = sy - txtH * 0.5f
                    }
                    StopLabelAnchor.ABOVE -> {
                        tl = sx - txtW * 0.5f
                        tt = symT - gapPx - txtH
                    }
                }
                val tr = tl + txtW
                val tb = tt + txtH

                if (tl < marginPx || tr > widthPx - marginPx || tt < marginPx || tb > heightPx - marginPx) {
                    continue
                }
                if (hitsObstacles(tl, tt, tr, tb, hardObstacles)) continue
                if (hitsPlaced(tl - padX, tt - padY, tr + padX, tb + padY)) continue

                val txtHitsSoft = softObstacles.isNotEmpty() && hitsObstacles(tl, tt, tr, tb, softObstacles)
                if (!txtHitsSoft) {
                    chosenAnchor = anchor
                    chosenL = tl
                    chosenT = tt
                    chosenR = tr
                    chosenB = tb
                    break
                } else {
                    hadBadgeConflict = true
                    if (record.eligibleMajorZoom) {
                        // Major rail & interchange hubs stay visible even when trains dwell at their platforms;
                        // pick the least-overlapping side if every side touches a badge.
                        val overlap = overlapArea(tl, tt, tr, tb, softObstacles)
                        if (overlap < fallbackOverlap) {
                            fallbackOverlap = overlap
                            fallbackAnchor = anchor
                            fallbackL = tl
                            fallbackT = tt
                            fallbackR = tr
                            fallbackB = tb
                        }
                    }
                }
            }

            val finalAnchor = chosenAnchor ?: fallbackAnchor ?: continue
            val slot = placed[count++]
            slot.item = item
            slot.anchor = finalAnchor
            slot.anchorX = sx
            slot.anchorY = sy
            slot.ndcZ = ndcZs[i]
            slot.scale = scale
            slot.alpha = alphas[i]
            slot.symLeft = symL
            slot.symTop = symT
            slot.symRight = symR
            slot.symBottom = symB
            if (chosenAnchor != null) {
                slot.txtLeft = chosenL
                slot.txtTop = chosenT
                slot.txtRight = chosenR
                slot.txtBottom = chosenB
            } else {
                slot.txtLeft = fallbackL
                slot.txtTop = fallbackT
                slot.txtRight = fallbackR
                slot.txtBottom = fallbackB
            }
        }
        return count
    }

    fun buildHitSnapshot(density: Float): TerrainStopHitSnapshot {
        if (count <= 0) return TerrainStopHitSnapshot.EMPTY
        val dp = density.coerceAtLeast(0.5f)
        val entries =
            Array(count) { idx ->
                val s = placed[idx]
                val item = checkNotNull(s.item)
                TerrainStopHitSnapshot.HitEntry(
                    record = item.record,
                    anchorX = s.anchorX,
                    anchorY = s.anchorY,
                    symLeft = s.symLeft,
                    symTop = s.symTop,
                    symRight = s.symRight,
                    symBottom = s.symBottom,
                    txtLeft = s.txtLeft,
                    txtTop = s.txtTop,
                    txtRight = s.txtRight,
                    txtBottom = s.txtBottom,
                    rank = idx,
                )
            }
        return TerrainStopHitSnapshot(
            entries = entries,
            touchPadPx = TerrainStopRules.TOUCH_PAD_DP * dp,
            minSymbolRadiusPx = TerrainStopRules.MIN_TOUCH_RADIUS_DP * dp,
        )
    }

    fun placedIds(): Set<String> {
        if (count <= 0) return emptySet()
        val ids = HashSet<String>(count * 2)
        for (i in 0 until count) {
            placed[i].item?.record?.id?.let(ids::add)
        }
        return ids
    }

    private fun hitsObstacles(l: Float, t: Float, r: Float, b: Float, obstacles: List<ScreenRect>): Boolean {
        for (i in obstacles.indices) {
            if (obstacles[i].intersects(l, t, r, b)) return true
        }
        return false
    }

    private fun overlapArea(l: Float, t: Float, r: Float, b: Float, obstacles: List<ScreenRect>): Float {
        var area = 0f
        for (i in obstacles.indices) {
            val o = obstacles[i]
            val ix = min(r, o.right) - max(l, o.left)
            val iy = min(b, o.bottom) - max(t, o.top)
            if (ix > 0f && iy > 0f) area += ix * iy
        }
        return area
    }

    private fun hitsPlaced(l: Float, t: Float, r: Float, b: Float): Boolean {
        for (i in 0 until count) {
            val other = placed[i]
            if (l < other.symRight && r > other.symLeft && t < other.symBottom && b > other.symTop) return true
            if (l < other.txtRight && r > other.txtLeft && t < other.txtBottom && b > other.txtTop) return true
        }
        return false
    }

    companion object {
        /**
         * 6-sample ray-march from station toward camera eye to hide stations occluded behind an intervening Alpine
         * mountain ridge while tolerating steep station slopes and DEM faceting.
         */
        fun isOccludedByRidge(
            stationX: Double,
            stationY: Double,
            stationZ: Double,
            eyeX: Double,
            eyeY: Double,
            eyeZ: Double,
            stretch: Double,
            groundWorldZ: (worldX: Double, worldY: Double) -> Double?,
        ): Boolean {
            val dx = eyeX - stationX
            val dy = eyeY - stationY
            val dz = eyeZ - stationZ
            val horizDist = hypot(dx, dy)
            val safeStretch = stretch.coerceAtLeast(1.0)
            if (horizDist < 240.0 * safeStretch) return false

            val startT = max(0.08, (120.0 * safeStretch) / horizDist)
            val endT = 0.82
            if (startT >= endT) return false

            val margin = max(24.0 * safeStretch, horizDist * 0.014)
            val steps = 6
            for (s in 0 until steps) {
                val t = startT + (endT - startT) * (s.toDouble() / (steps - 1))
                val rx = stationX + dx * t
                val ry = stationY + dy * t
                val rayZ = stationZ + dz * t
                val landZ = groundWorldZ(rx, ry) ?: continue
                if (landZ > rayZ + margin) return true
            }
            return false
        }
    }
}

/**
 * Lock-light, allocation-bounded per-[WorldFrame] coordination between `TerrainStopLabels` (Compose UI thread) and
 * `TerrainFleet` / `TerrainFleetBadgePlanner` (GL thread) without touching `TerrainRenderer` or `TerrainScreen`:
 * - Shares exact Compose `WindowInsets.safeDrawing` + rail/route-end HUD keepouts with the GL badge planner;
 * - Shares live placed 3D vehicle badge anchors & visual pill boxes with the stop placer;
 * - Shares major station symbol boxes with the GL badge planner so unfocused vehicle badges never pile under hub signs;
 * - Emits throttled invalidations when a moving badge collides with or clears a drawn stop, keeping steady motion
 *   zero-cost.
 */
internal object TerrainOverlaySync {
    const val BADGE_STOP_CLEARANCE_DP = 3.5f
    private const val COLLISION_NOTIFY_INTERVAL_MS = 160L
    private const val RECOVERY_NOTIFY_INTERVAL_MS = 400L
    private const val DEFAULT_TOP_INSET_DP = 48f
    private const val DEFAULT_BOTTOM_INSET_DP = 24f

    private class HudSnapshot(
        val widthPx: Int,
        val heightPx: Int,
        val hudKeepouts: List<ScreenRect>,
        val hardKeepouts: List<ScreenRect>,
    )

    private class StopSnapshot(
        val widthPx: Int,
        val heightPx: Int,
        val majorSymbolRects: List<ScreenRect>,
        val allStopRects: FloatArray,
        val stopCount: Int,
        val hadBadgeConflict: Boolean,
        val sawLiveBadges: Boolean,
        val plannedBadgeHash: Int,
    ) {
        companion object {
            val EMPTY =
                StopSnapshot(
                    0,
                    0,
                    emptyList(),
                    FloatArray(0),
                    0,
                    hadBadgeConflict = false,
                    sawLiveBadges = true,
                    plannedBadgeHash = 0,
                )
        }
    }

    private class Session {
        @Volatile var hud: HudSnapshot? = null
        @Volatile var stops: StopSnapshot = StopSnapshot.EMPTY

        private var fbWidthPx = 0
        private var fbHeightPx = 0
        private var fbDensity = 0f
        private var fbKeepouts: List<ScreenRect> = emptyList()

        private val badgeLock = Any()
        private var hasLiveBadges = false
        private var badgeCount = 0
        private var badgeCam: TerrainCamera? = null
        private var badgeWidthPx = 0
        private var badgeHeightPx = 0
        private var badgeDensity = 1f
        private var badgeGridHash = 0
        private var lastNotifyMs = Long.MIN_VALUE

        private val worldX = DoubleArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val worldY = DoubleArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val worldZ = DoubleArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val screenL = FloatArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val screenT = FloatArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val screenR = FloatArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val screenB = FloatArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val relLeftDp = FloatArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val relTopDp = FloatArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val relRightDp = FloatArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val relBottomDp = FloatArray(TerrainFleetBadgeRules.MAX_BADGES)
        private val focused = BooleanArray(TerrainFleetBadgeRules.MAX_BADGES)

        val conflictVersion = MutableStateFlow(0)

        fun fallbackHud(widthPx: Int, heightPx: Int, density: Float): List<ScreenRect> {
            if (widthPx <= 0 || heightPx <= 0) return emptyList()
            val dp = density.coerceAtLeast(0.5f)
            synchronized(badgeLock) {
                if (fbWidthPx == widthPx && fbHeightPx == heightPx && abs(fbDensity - dp) < 1e-3f) {
                    return fbKeepouts
                }
                val topInset = (DEFAULT_TOP_INSET_DP * dp).roundToInt()
                val bottomInset = (DEFAULT_BOTTOM_INSET_DP * dp).roundToInt()
                val availHeightDp = (heightPx - topInset - bottomInset) / dp
                val twoCol = availHeightDp < 343f
                val built =
                    TerrainStopObstacles.hudKeepouts(
                        widthPx = widthPx,
                        heightPx = heightPx,
                        density = dp,
                        sysTopPx = topInset,
                        sysBottomPx = bottomInset,
                        twoColumnRail = twoCol,
                    )
                fbWidthPx = widthPx
                fbHeightPx = heightPx
                fbDensity = dp
                fbKeepouts = built
                return built
            }
        }

        fun currentBadgeHash(): Int = synchronized(badgeLock) { badgeGridHash }

        fun publishBadges(
            planner: TerrainFleetBadgePlanner,
            cam: TerrainCamera,
            widthPx: Int,
            heightPx: Int,
            density: Float,
            nowMs: Long,
        ) {
            val dp = density.coerceAtLeast(0.5f)
            val padPx = BADGE_STOP_CLEARANCE_DP * dp
            val cellPx = max(12f, 18f * dp)
            val n = min(planner.count, TerrainFleetBadgeRules.MAX_BADGES)
            var hash = n
            synchronized(badgeLock) {
                hasLiveBadges = true
                badgeCount = n
                badgeCam = cam
                badgeWidthPx = widthPx
                badgeHeightPx = heightPx
                badgeDensity = dp
                for (i in 0 until n) {
                    val slot = planner.placed[i]
                    worldX[i] = slot.anchorWorldX
                    worldY[i] = slot.anchorWorldY
                    worldZ[i] = slot.anchorWorldZ
                    val l = slot.visualLeftPx - padPx
                    val t = slot.visualTopPx - padPx
                    val r = slot.visualRightPx + padPx
                    val b = slot.visualBottomPx + padPx
                    screenL[i] = l
                    screenT[i] = t
                    screenR[i] = r
                    screenB[i] = b
                    relLeftDp[i] = (slot.visualLeftPx - slot.anchorScreenX) / dp
                    relTopDp[i] = (slot.visualTopPx - slot.anchorScreenY) / dp
                    relRightDp[i] = (slot.visualRightPx - slot.anchorScreenX) / dp
                    relBottomDp[i] = (slot.visualBottomPx - slot.anchorScreenY) / dp
                    focused[i] = slot.focused

                    val hEntry = slot.entry?.stableHash ?: 0
                    val gx = (l / cellPx).toInt()
                    val gy = (t / cellPx).toInt()
                    hash = 31 * hash + (hEntry xor (gx * 73856093) xor (gy * 19349663))
                }
                badgeGridHash = hash
            }
            maybeNotifyStops(nowMs, n, hash)
        }

        fun clearBadges(nowMs: Long) {
            var changed = false
            synchronized(badgeLock) {
                if (badgeCount != 0 || badgeGridHash != 0) {
                    badgeCount = 0
                    badgeGridHash = 0
                    changed = true
                }
                hasLiveBadges = true
            }
            if (changed) {
                maybeNotifyStops(nowMs, 0, 0)
            }
        }

        private fun maybeNotifyStops(nowMs: Long, count: Int, hash: Int) {
            val s = stops
            if (!s.sawLiveBadges && count > 0) {
                lastNotifyMs = nowMs
                conflictVersion.value = conflictVersion.value + 1
                return
            }
            var overlapsDrawnStop = false
            if (count > 0 && s.stopCount > 0) {
                val rects = s.allStopRects
                synchronized(badgeLock) {
                    val n = badgeCount
                    outer@ for (i in 0 until n) {
                        val bl = screenL[i]
                        val bt = screenT[i]
                        val br = screenR[i]
                        val bb = screenB[i]
                        var o = 0
                        while (o + 7 < rects.size) {
                            if (bl < rects[o + 2] && br > rects[o] && bt < rects[o + 3] && bb > rects[o + 1]) {
                                overlapsDrawnStop = true
                                break@outer
                            }
                            if (bl < rects[o + 6] && br > rects[o + 4] && bt < rects[o + 7] && bb > rects[o + 5]) {
                                overlapsDrawnStop = true
                                break@outer
                            }
                            o += 8
                        }
                    }
                }
            }
            if (overlapsDrawnStop) {
                if (lastNotifyMs == Long.MIN_VALUE || nowMs - lastNotifyMs >= COLLISION_NOTIFY_INTERVAL_MS) {
                    lastNotifyMs = nowMs
                    conflictVersion.value = conflictVersion.value + 1
                }
            } else if (s.hadBadgeConflict && hash != s.plannedBadgeHash) {
                if (lastNotifyMs == Long.MIN_VALUE || nowMs - lastNotifyMs >= RECOVERY_NOTIFY_INTERVAL_MS) {
                    lastNotifyMs = nowMs
                    conflictVersion.value = conflictVersion.value + 1
                }
            }
        }

        fun projectBadges(
            cam: TerrainCamera,
            proj: Projector,
            density: Float,
            outUnfocused: MutableList<ScreenRect>,
            outFocused: MutableList<ScreenRect>,
        ): Boolean {
            if (!TerrainFleetRules.visible(cam)) return true
            val dp = density.coerceAtLeast(0.5f)
            val padPx = BADGE_STOP_CLEARANCE_DP * dp
            synchronized(badgeLock) {
                if (!hasLiveBadges) return false
                val n = badgeCount
                if (n <= 0) return true
                val exactMatch =
                    badgeCam == cam &&
                        badgeWidthPx == proj.widthPx &&
                        badgeHeightPx == proj.heightPx &&
                        abs(badgeDensity - dp) < 1e-3f
                for (i in 0 until n) {
                    val rect =
                        if (exactMatch) {
                            ScreenRect(screenL[i], screenT[i], screenR[i], screenB[i])
                        } else {
                            val p = proj.project(worldX[i], worldY[i], worldZ[i]) ?: continue
                            val sx = p[0].toFloat()
                            val sy = p[1].toFloat()
                            val l = sx + relLeftDp[i] * dp - padPx
                            val t = sy + relTopDp[i] * dp - padPx
                            val r = sx + relRightDp[i] * dp + padPx
                            val b = sy + relBottomDp[i] * dp + padPx
                            if (r <= 0f || l >= proj.widthPx || b <= 0f || t >= proj.heightPx) continue
                            ScreenRect(l, t, r, b)
                        }
                    if (focused[i]) outFocused += rect else outUnfocused += rect
                }
                return true
            }
        }
    }

    private val lock = Any()
    private val sessions = WeakHashMap<WorldFrame, Session>()

    private fun session(frame: WorldFrame): Session =
        synchronized(lock) {
            sessions.getOrPut(frame) { Session() }
        }

    fun conflictVersionFlow(frame: WorldFrame): StateFlow<Int> = session(frame).conflictVersion

    fun publishHudKeepouts(
        frame: WorldFrame,
        widthPx: Int,
        heightPx: Int,
        hudKeepouts: List<ScreenRect>,
        hardKeepouts: List<ScreenRect>,
    ) {
        session(frame).hud = HudSnapshot(widthPx, heightPx, hudKeepouts, hardKeepouts)
    }

    fun hardKeepoutsFor(frame: WorldFrame, widthPx: Int, heightPx: Int, density: Float): List<ScreenRect> {
        val s = session(frame)
        val h = s.hud
        if (h != null && h.widthPx == widthPx && h.heightPx == heightPx) return h.hardKeepouts
        return s.fallbackHud(widthPx, heightPx, density)
    }

    fun publishPlacedStops(
        frame: WorldFrame,
        placer: TerrainStopPlacer,
        widthPx: Int,
        heightPx: Int,
        density: Float,
        sawLiveBadges: Boolean,
    ) {
        val s = session(frame)
        val dp = density.coerceAtLeast(0.5f)
        val majorPad = 3f * dp
        val n = placer.count
        val majors = ArrayList<ScreenRect>(min(n, 8))
        val all = FloatArray(n * 8)
        for (i in 0 until n) {
            val slot = placer.placed[i]
            val rec = slot.item?.record
            if (rec?.eligibleMajorZoom == true) {
                majors +=
                    ScreenRect(
                        slot.symLeft - majorPad,
                        slot.symTop - majorPad,
                        slot.symRight + majorPad,
                        slot.symBottom + majorPad,
                    )
            }
            val o = i * 8
            all[o] = slot.symLeft
            all[o + 1] = slot.symTop
            all[o + 2] = slot.symRight
            all[o + 3] = slot.symBottom
            all[o + 4] = slot.txtLeft
            all[o + 5] = slot.txtTop
            all[o + 6] = slot.txtRight
            all[o + 7] = slot.txtBottom
        }
        s.stops =
            StopSnapshot(
                widthPx = widthPx,
                heightPx = heightPx,
                majorSymbolRects = majors,
                allStopRects = all,
                stopCount = n,
                hadBadgeConflict = placer.hadBadgeConflict,
                sawLiveBadges = sawLiveBadges,
                plannedBadgeHash = s.currentBadgeHash(),
            )
    }

    fun clearStops(frame: WorldFrame) {
        session(frame).stops = StopSnapshot.EMPTY
    }

    fun majorStopKeepoutsFor(frame: WorldFrame, widthPx: Int, heightPx: Int): List<ScreenRect> {
        val st = session(frame).stops
        return if (st.widthPx == widthPx && st.heightPx == heightPx) st.majorSymbolRects else emptyList()
    }

    fun publishPlacedBadges(
        frame: WorldFrame,
        planner: TerrainFleetBadgePlanner,
        cam: TerrainCamera,
        widthPx: Int,
        heightPx: Int,
        density: Float,
        nowMs: Long,
    ) {
        session(frame).publishBadges(planner, cam, widthPx, heightPx, density, nowMs)
    }

    fun clearBadges(frame: WorldFrame, nowMs: Long) {
        session(frame).clearBadges(nowMs)
    }

    fun projectBadgeKeepouts(
        frame: WorldFrame,
        cam: TerrainCamera,
        proj: Projector,
        density: Float,
        outUnfocused: MutableList<ScreenRect>,
        outFocused: MutableList<ScreenRect>,
    ): Boolean = session(frame).projectBadges(cam, proj, density, outUnfocused, outFocused)
}
