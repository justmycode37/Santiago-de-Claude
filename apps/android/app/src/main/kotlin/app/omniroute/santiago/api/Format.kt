package app.omniroute.santiago.api

import android.content.Context
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kante.v1.Coord
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.QuayNoun
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** Geographic coordinate in WGS84 degrees. */
data class LatLon(
    val lat: Double,
    val lon: Double,
)

/** Formatted platform badge data for a stop call or departure. */
data class PlatformLabel(
    val text: String,
    val changed: Boolean,
    val plannedText: String? = null,
)

/** Background and foreground RGB colours (0xRRGGBB) for a transit line badge. */
data class LineStyle(
    val backgroundRgb: Int,
    val foregroundRgb: Int,
) {
    val backgroundArgb: Int
        get() = 0xFF000000.toInt() or (backgroundRgb and 0xFFFFFF)

    val foregroundArgb: Int
        get() = 0xFF000000.toInt() or (foregroundRgb and 0xFFFFFF)
}

/** Swiss transit formatting, polyline decoding, and coordinate helpers. */
object SwissFormat {
    val SWISS_ZONE: ZoneId = ZoneId.of("Europe/Zurich")

    private val timeFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).withZone(SWISS_ZONE)
    private val dateFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("dd.MM.yyyy", Locale.ROOT).withZone(SWISS_ZONE)
    private val dateTimeFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("dd.MM. HH:mm", Locale.ROOT).withZone(SWISS_ZONE)

    fun formatTime(epochSec: Long): String {
        if (epochSec <= 0L) return "--:--"
        return timeFormatter.format(Instant.ofEpochSecond(epochSec))
    }

    fun formatTime(epochSec: Int): String = formatTime(epochSec.toLong() and 0xFFFFFFFFL)

    fun formatDate(epochSec: Long): String {
        if (epochSec <= 0L) return ""
        return dateFormatter.format(Instant.ofEpochSecond(epochSec))
    }

    fun formatDateTime(epochSec: Long): String {
        if (epochSec <= 0L) return "--:--"
        return dateTimeFormatter.format(Instant.ofEpochSecond(epochSec))
    }

    fun formatDuration(seconds: Int): String {
        val safe = seconds.coerceAtLeast(0)
        if (safe < 60) {
            return if (safe == 0) "0 min" else "$safe s"
        }
        val totalMinutes = (safe + 30) / 60
        val hours = totalMinutes / 60
        val mins = totalMinutes % 60
        return when {
            hours == 0 -> "$mins min"
            mins == 0 -> "$hours h"
            else -> "$hours h $mins min"
        }
    }

    fun formatDistance(meters: Int): String {
        val safe = meters.coerceAtLeast(0)
        return if (safe < 1000) {
            "$safe m"
        } else {
            val km = safe / 1000.0
            String.format(Locale.ROOT, "%.1f km", km)
        }
    }

    fun delayMinutes(actualEpochSec: Long, aimedEpochSec: Long): Int {
        if (actualEpochSec <= 0L || aimedEpochSec <= 0L) return 0
        val diffSec = actualEpochSec - aimedEpochSec
        return if (diffSec >= 0L) {
            ((diffSec + 30L) / 60L).toInt()
        } else {
            -(((-diffSec) + 30L) / 60L).toInt()
        }
    }

    fun formatDelay(delayMin: Int): String =
        when {
            delayMin > 0 -> "+$delayMin′"
            delayMin < 0 -> "$delayMin′"
            else -> "0′"
        }

    fun formatCountdown(depEpochSec: Long, nowEpochSec: Long): String {
        val diffMin = ((depEpochSec - nowEpochSec) / 60L).toInt()
        return when {
            diffMin <= 0 -> "Now"
            diffMin < 60 -> "$diffMin′"
            else -> formatTime(depEpochSec)
        }
    }

    fun formatPlatform(
        quay: Quay?,
        plannedLabel: String? = null,
    ): PlatformLabel? {
        if (quay == null) return null
        val label = quay.label.trim()
        val sectors = if (quay.hasSectors()) quay.sectors.trim() else ""
        if (label.isEmpty() && sectors.isEmpty()) return null

        val prefix =
            when (quay.noun) {
                QuayNoun.QUAY_NOUN_TRACK -> "Pl."
                QuayNoun.QUAY_NOUN_PIER -> "Pier"
                QuayNoun.QUAY_NOUN_BAY -> "Bay"
                QuayNoun.QUAY_NOUN_EDGE,
                QuayNoun.QUAY_NOUN_STOP,
                QuayNoun.QUAY_NOUN_UNSPECIFIED,
                QuayNoun.UNRECOGNIZED -> "Pl."
            }
        val base =
            when {
                label.isNotEmpty() && sectors.isNotEmpty() -> "$prefix $label $sectors"
                label.isNotEmpty() -> "$prefix $label"
                else -> sectors
            }
        val cleanPlanned = plannedLabel?.trim()?.takeIf { it.isNotEmpty() }
        val changed = cleanPlanned != null && !cleanPlanned.equals(label, ignoreCase = true)
        return PlatformLabel(text = base, changed = changed, plannedText = cleanPlanned)
    }

    fun modeLabel(mode: Mode): String =
        when (mode) {
            Mode.MODE_RAIL -> "Train"
            Mode.MODE_TRAM -> "Tram"
            Mode.MODE_BUS -> "Bus"
            Mode.MODE_METRO -> "Metro"
            Mode.MODE_BOAT -> "Boat"
            Mode.MODE_FUNICULAR -> "Funicular"
            Mode.MODE_CABLEWAY -> "Cable car"
            Mode.MODE_RACK -> "Train"
            Mode.MODE_LIFT -> "Cable car"
            Mode.MODE_ON_DEMAND -> "Bus"
            Mode.MODE_OTHER,
            Mode.MODE_UNSPECIFIED,
            Mode.UNRECOGNIZED -> "Transit"
        }

    fun displayLineName(line: Line): String {
        val name = line.name.trim()
        if (name.isNotEmpty()) return name
        val cat = line.category.trim()
        return cat.ifEmpty { modeLabel(line.mode) }
    }

    fun Coord.toLatLon(): LatLon = LatLon(latE7 / 1e7, lonE7 / 1e7)

    fun distanceMeters(a: LatLon, b: LatLon): Double {
        val r = 6_371_000.0
        val dLat = Math.toRadians(b.lat - a.lat)
        val dLon = Math.toRadians(b.lon - a.lon)
        val lat1 = Math.toRadians(a.lat)
        val lat2 = Math.toRadians(b.lat)
        val sinDLat = sin(dLat / 2.0)
        val sinDLon = sin(dLon / 2.0)
        val h = sinDLat * sinDLat + cos(lat1) * cos(lat2) * sinDLon * sinDLon
        return 2.0 * r * atan2(sqrt(h), sqrt(1.0 - h))
    }

    /**
     * Decodes a Google-style encoded polyline at the given decimal [precision] (7 for Kante geometries, 5 for standard
     * polylines).
     */
    fun decodePolyline(encoded: String, precision: Int = 7): List<LatLon> {
        if (encoded.isEmpty()) return emptyList()
        val factor = 10.0.pow(precision)
        val result = ArrayList<LatLon>(encoded.length / 4)
        var index = 0
        var lat = 0
        var lon = 0
        val length = encoded.length

        while (index < length) {
            val dLat = decodeSignedVarint(encoded, index) ?: break
            lat += dLat.value
            index = dLat.nextIndex
            if (index >= length) break

            val dLon = decodeSignedVarint(encoded, index) ?: break
            lon += dLon.value
            index = dLon.nextIndex

            result.add(LatLon(lat / factor, lon / factor))
        }
        return result
    }

    /** Encodes [points] as a Google-style polyline with the given decimal [precision]. */
    fun encodePolyline(points: List<LatLon>, precision: Int = 7): String {
        if (points.isEmpty()) return ""
        val factor = 10.0.pow(precision)
        val out = StringBuilder(points.size * 6)
        var prevLat = 0
        var prevLon = 0
        for (point in points) {
            val lat = (point.lat * factor).roundToInt()
            val lon = (point.lon * factor).roundToInt()
            encodeSignedVarint(lat - prevLat, out)
            encodeSignedVarint(lon - prevLon, out)
            prevLat = lat
            prevLon = lon
        }
        return out.toString()
    }

    private data class VarintStep(val value: Int, val nextIndex: Int)

    private fun decodeSignedVarint(encoded: String, startIndex: Int): VarintStep? {
        var index = startIndex
        var shift = 0
        var accum = 0
        while (index < encoded.length) {
            val b = encoded[index++].code - 63
            if (b < 0) return null
            accum = accum or ((b and 0x1F) shl shift)
            shift += 5
            if (b < 0x20) {
                val signed = if ((accum and 1) != 0) (accum shr 1).inv() else (accum shr 1)
                return VarintStep(signed, index)
            }
            if (shift > 35) return null
        }
        return null
    }

    private fun encodeSignedVarint(value: Int, out: StringBuilder) {
        var v = if (value < 0) (value shl 1).inv() else (value shl 1)
        while (v >= 0x20) {
            out.append(((0x20 or (v and 0x1F)) + 63).toChar())
            v = v ushr 5
        }
        out.append((v + 63).toChar())
    }
}

/**
 * Resolves official Swiss operator line colours from bundled `assets/line-colors.json`.
 *
 * Supports `"RRGGBB"`, `"RRGGBB TTTTTT"`, wildcard `"*"` operator defaults, and `"COLOUR@PLACE;PLACE|..."` headsign
 * disambiguation.
 */
class LineColorCatalog(
    private val entries: Map<String, Map<String, String>>,
) {
    fun styleFor(line: Line, headsign: String = ""): LineStyle =
        styleFor(
            operator = line.operator,
            lineName = SwissFormat.displayLineName(line),
            mode = line.mode,
            headsign = headsign,
        )

    fun styleFor(
        operator: String,
        lineName: String,
        mode: Mode = Mode.MODE_UNSPECIFIED,
        headsign: String = "",
    ): LineStyle {
        val opKey = operator.trim().lowercase(Locale.ROOT)
        val opMap = entries[opKey]
        if (opMap != null) {
            val trimmed = lineName.trim()
            val compact = trimmed.replace(" ", "")
            val raw =
                opMap[trimmed]
                    ?: opMap[compact]
                    ?: opMap[trimmed.uppercase(Locale.ROOT)]
                    ?: opMap[compact.uppercase(Locale.ROOT)]
                    ?: opMap["*"]
            if (raw != null) {
                parseEntry(raw, headsign)?.let {
                    return it
                }
            }
        }
        return defaultStyleForMode(mode)
    }

    private fun parseEntry(raw: String, headsign: String): LineStyle? {
        if (!raw.contains('@')) {
            return parseColorPair(raw)
        }
        val branches = raw.split('|')
        val normalizedHeadsign = normalizePlace(headsign)
        var fallback: LineStyle? = null

        for (branch in branches) {
            val atIndex = branch.indexOf('@')
            if (atIndex <= 0) continue
            val colorSpec = branch.substring(0, atIndex)
            val places = branch.substring(atIndex + 1).split(';')
            val style = parseColorPair(colorSpec) ?: continue
            if (fallback == null) fallback = style
            if (normalizedHeadsign.isNotEmpty() && matchesAnyPlace(normalizedHeadsign, places)) {
                return style
            }
        }
        return fallback
    }

    private fun matchesAnyPlace(normalizedHeadsign: String, places: List<String>): Boolean {
        for (place in places) {
            val candidate = normalizePlace(place)
            if (candidate.isEmpty()) continue
            if (
                normalizedHeadsign == candidate ||
                    normalizedHeadsign.contains(candidate) ||
                    candidate.contains(normalizedHeadsign)
            ) {
                return true
            }
        }
        return false
    }

    private fun normalizePlace(text: String): String = text.trim().lowercase(Locale.ROOT).replace(Regex("\\s+"), " ")

    private fun parseColorPair(spec: String): LineStyle? {
        val parts = spec.trim().split(Regex("\\s+"))
        val bg = parseHexRgb(parts.getOrNull(0) ?: return null) ?: return null
        val fg = parts.getOrNull(1)?.let(::parseHexRgb) ?: contrastForeground(bg)
        return LineStyle(bg, fg)
    }

    private fun parseHexRgb(hex: String): Int? {
        val clean = hex.removePrefix("#")
        if (clean.length != 6) return null
        return clean.toIntOrNull(16)
    }

    companion object {
        val EMPTY = LineColorCatalog(emptyMap())

        fun fromJson(jsonText: String): LineColorCatalog {
            val root = Json.parseToJsonElement(jsonText).jsonObject
            val map = HashMap<String, Map<String, String>>(root.size)
            for ((operator, value) in root) {
                val obj = value as? JsonObject ?: continue
                val lines = HashMap<String, String>(obj.size)
                for ((line, spec) in obj) {
                    lines[line] = spec.jsonPrimitive.content
                }
                map[operator.lowercase(Locale.ROOT)] = lines
            }
            return LineColorCatalog(map)
        }

        fun loadFromAssets(context: Context): LineColorCatalog =
            try {
                context.assets.open("line-colors.json").bufferedReader().use { reader ->
                    fromJson(reader.readText())
                }
            } catch (_: Exception) {
                EMPTY
            }

        fun defaultStyleForMode(mode: Mode): LineStyle {
            val bg =
                when (mode) {
                    Mode.MODE_RAIL,
                    Mode.MODE_RACK -> 0xEB0000
                    Mode.MODE_TRAM -> 0x0068B3
                    Mode.MODE_BUS,
                    Mode.MODE_ON_DEMAND -> 0xE59A00
                    Mode.MODE_METRO -> 0x7A3E9D
                    Mode.MODE_BOAT -> 0x007A8C
                    Mode.MODE_FUNICULAR,
                    Mode.MODE_CABLEWAY,
                    Mode.MODE_LIFT -> 0x5B6C3E
                    Mode.MODE_OTHER,
                    Mode.MODE_UNSPECIFIED,
                    Mode.UNRECOGNIZED -> 0x455A64
                }
            return LineStyle(bg, contrastForeground(bg))
        }

        /** Picks crisp dark or white text based on WCAG relative luminance. */
        fun contrastForeground(rgb: Int): Int {
            val r = linearize(((rgb shr 16) and 0xFF) / 255.0)
            val g = linearize(((rgb shr 8) and 0xFF) / 255.0)
            val b = linearize((rgb and 0xFF) / 255.0)
            val luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
            return if (luminance > 0.38) 0x14161A else 0xFFFFFF
        }

        private fun linearize(channel: Double): Double =
            if (channel <= 0.03928) {
                channel / 12.92
            } else {
                ((channel + 0.055) / 1.055).pow(2.4)
            }
    }
}

/** True when [lat] and [lon] are finite WGS84 coordinates. */
fun isValidLatLon(lat: Double, lon: Double): Boolean =
    lat.isFinite() && lon.isFinite() && abs(lat) <= 90.0 && abs(lon) <= 180.0
