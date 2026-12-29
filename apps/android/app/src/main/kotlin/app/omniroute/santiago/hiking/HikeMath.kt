package app.omniroute.santiago.hiking

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.MapTrail
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.util.Locale
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.math.sqrt

private const val EARTH_RADIUS_KM = 6371.0
private const val DEG_TO_RAD = PI / 180.0

private val XML_ENCODING_RE = Regex("""^<\?xml[^>]*\bencoding\s*=\s*["']([\w.:-]+)["']""")
private val UTF16_LABEL_RE = Regex("""^utf-?16""", RegexOption.IGNORE_CASE)
private val NS_PREFIX_RE =
    Regex(
        """<(/?)[\w.-]+:(gpx|metadata|wpt|trk|trkseg|trkpt|rte|rtept|name|ele|author|link|extensions|copyright)(?=[\s/>])""",
    )
private val LAT_ATTR_RE = Regex("""(?:^|\s)lat\s*=\s*["']\s*([-+\d.eE]+)\s*["']""")
private val LON_ATTR_RE = Regex("""(?:^|\s)lon\s*=\s*["']\s*([-+\d.eE]+)\s*["']""")
private val ELE_NUM_RE = Regex("""^[-+\d.,eE]+$""")
private val ENTITY_RE = Regex("""&(#x[0-9a-fA-F]+|#\d+|\w+);""")
private val ROUTE_ID_RE = Regex("""^s:(\d+)\.""")
private val STRETCH_SEP_RE = Regex("""\s-\s""")
private val STRETCH_REPLACE_RE = Regex("""\s+-\s+""")
private val HTML_TAG_RE = Regex("""<[^>]*>""")
private val FILENAME_UNSAFE_RE = Regex("""[^A-Za-z0-9._-]+""")

private val NAMED_ENTITIES =
    mapOf(
        "amp" to "&",
        "lt" to "<",
        "gt" to ">",
        "quot" to "\"",
        "apos" to "'",
    )

private val IGNORED_META_TAGS = listOf("author", "link", "extensions", "copyright")

/**
 * Decode raw GPX file bytes to text: UTF-16 by BOM, else strict UTF-8 (regardless of any misleading XML encoding header
 * such as .NET's `utf-16` over UTF-8), else the declared XML encoding (e.g. ISO-8859-1 from older GPS devices), else
 * Windows-1252.
 */
fun decodeGpx(bytes: ByteArray): String {
    if (bytes.isEmpty()) return ""
    if (bytes.size >= 2) {
        val b0 = bytes[0].toInt() and 0xFF
        val b1 = bytes[1].toInt() and 0xFF
        if (b0 == 0xFF && b1 == 0xFE) {
            return String(bytes, 2, bytes.size - 2, Charsets.UTF_16LE)
        }
        if (b0 == 0xFE && b1 == 0xFF) {
            return String(bytes, 2, bytes.size - 2, Charsets.UTF_16BE)
        }
    }
    try {
        val decoder =
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
        val decoded = decoder.decode(ByteBuffer.wrap(bytes)).toString()
        return if (decoded.startsWith('\uFEFF')) decoded.substring(1) else decoded
    } catch (_: Exception) {
        // Not valid UTF-8; fall back to declared encoding or Windows-1252.
    }
    val headLen = min(bytes.size, 200)
    val head = String(bytes, 0, headLen, Charsets.ISO_8859_1)
    val declared = XML_ENCODING_RE.find(head)?.groupValues?.getOrNull(1)
    if (declared != null && !UTF16_LABEL_RE.containsMatchIn(declared)) {
        try {
            val cs = Charset.forName(declared)
            val decoded = String(bytes, cs)
            return if (decoded.startsWith('\uFEFF')) decoded.substring(1) else decoded
        } catch (_: Exception) {
            // Unknown charset label; fall through to Windows-1252.
        }
    }
    val fallback =
        try {
            Charset.forName("windows-1252")
        } catch (_: Exception) {
            Charsets.ISO_8859_1
        }
    val decoded = String(bytes, fallback)
    return if (decoded.startsWith('\uFEFF')) decoded.substring(1) else decoded
}

/**
 * Read at most [maxBytes] from [input]; returns `null` if the stream contains more than [maxBytes] so unbounded SAF
 * documents cannot exhaust heap memory.
 */
fun readBoundedBytes(input: InputStream, maxBytes: Long = MAX_IMPORT_FILE_BYTES): ByteArray? {
    val out = ByteArrayOutputStream()
    val buf = ByteArray(16_384)
    var total = 0L
    while (true) {
        val read = input.read(buf)
        if (read < 0) break
        total += read
        if (total > maxBytes) return null
        out.write(buf, 0, read)
    }
    return out.toByteArray()
}

/**
 * Remove XML comments (`<!-- ... -->`) in a single linear pass while keeping CDATA sections intact so HTML comments
 * inside `<desc><![CDATA[...]]></desc>` are not treated as XML comments.
 */
internal fun stripComments(s: String): String {
    val out = StringBuilder(s.length)
    var i = 0
    var a = -2
    var c = -2
    while (true) {
        if (a != -1 && a < i) a = s.indexOf("<!--", i)
        if (c != -1 && c < i) c = s.indexOf("<![CDATA[", i)
        if (c >= 0 && (a < 0 || c < a)) {
            val e = s.indexOf("]]>", c + 9)
            if (e < 0) {
                out.append(s, i, s.length)
                return out.toString()
            }
            out.append(s, i, e + 3)
            i = e + 3
            continue
        }
        if (a < 0) {
            out.append(s, i, s.length)
            return out.toString()
        }
        out.append(s, i, a)
        val b = s.indexOf("-->", a + 4)
        if (b < 0) return out.toString()
        i = b + 3
    }
}

/**
 * Replace every `<![CDATA[...]]>` (or unclosed CDATA running to EOF) with XML-escaped plain text in one linear,
 * stack-safe pass so tags embedded in descriptions cannot be mistaken for GPX nodes.
 */
internal fun escapeCdataSections(s: String): String {
    val first = s.indexOf("<![CDATA[")
    if (first < 0) return s
    val out = StringBuilder(s.length)
    var i = 0
    var c = first
    while (c >= 0) {
        out.append(s, i, c)
        val start = c + 9
        val end = s.indexOf("]]>", start)
        val contentEnd = if (end < 0) s.length else end
        for (k in start until contentEnd) {
            when (val ch = s[k]) {
                '&' -> out.append("&amp;")
                '<' -> out.append("&lt;")
                '>' -> out.append("&gt;")
                else -> out.append(ch)
            }
        }
        if (end < 0) return out.toString()
        i = end + 3
        c = s.indexOf("<![CDATA[", i)
    }
    out.append(s, i, s.length)
    return out.toString()
}

internal fun unescapeXml(s: String): String {
    if ('&' !in s) return s
    return ENTITY_RE.replace(s) { m ->
        val e = m.groupValues[1]
        if (!e.startsWith('#')) {
            NAMED_ENTITIES[e] ?: m.value
        } else {
            val cp =
                if (e.startsWith("#x") || e.startsWith("#X")) {
                    e.substring(2).toIntOrNull(16)
                } else {
                    e.substring(1).toIntOrNull(10)
                }
            if (cp != null && cp in 0..0x10FFFF) {
                String(Character.toChars(cp))
            } else {
                m.value
            }
        }
    }
}

internal fun escapeXml(s: String): String {
    val out = StringBuilder(s.length + 16)
    for (ch in s) {
        when (ch) {
            '&' -> out.append("&amp;")
            '<' -> out.append("&lt;")
            '>' -> out.append("&gt;")
            '"' -> out.append("&quot;")
            '\'' -> out.append("&apos;")
            else -> out.append(ch)
        }
    }
    return out.toString()
}

private fun isTagBoundary(ch: Char): Boolean = ch.isWhitespace() || ch == '/' || ch == '>'

private class GpxPoints(val points: List<HikePoint>, val gapKm: Double)

private val GPX_PART_RE = Regex("<(?:trk|trkseg|rte)(?=[\\s/>])")

private fun readGpxPoints(xml: String, kind: String, maxPoints: Int): GpxPoints {
    val out = ArrayList<HikePoint>()
    var gapKm = 0.0
    var end = 0
    var parted = false // a new track or segment since the last point
    val openTag = "<$kind"
    val closeTag = "</$kind"
    val n = xml.length
    var pos = 0

    while (pos < n && out.size < maxPoints) {
        val open = xml.indexOf(openTag, pos)
        if (open < 0) break
        val afterName = open + openTag.length
        if (afterName >= n) break
        if (!isTagBoundary(xml[afterName])) {
            pos = afterName
            continue
        }

        // Find end of opening tag without crossing another '<'
        var tagClose = -1
        var k = afterName
        while (k < n) {
            val ch = xml[k]
            if (ch == '>') {
                tagClose = k
                break
            }
            if (ch == '<') break
            k++
        }
        if (tagClose < 0) {
            pos = max(k, afterName)
            continue
        }

        val selfClosing = tagClose > afterName && xml[tagClose - 1] == '/'
        val attrsEnd = if (selfClosing) tagClose - 1 else tagClose
        val attrs = xml.substring(afterName, attrsEnd)

        val body: String?
        if (selfClosing) {
            body = null
            pos = tagClose + 1
        } else {
            val bodyStart = tagClose + 1
            var foundCloseBodyEnd = -1
            var nextPosAfterClose = -1
            var abortedAtNested = -1
            var scan = bodyStart
            while (scan < n) {
                val lt = xml.indexOf('<', scan)
                if (lt < 0) break
                // Check for closing tag `</kind\s*>`
                if (xml.regionMatches(lt, closeTag, 0, closeTag.length)) {
                    var c = lt + closeTag.length
                    while (c < n && xml[c].isWhitespace()) c++
                    if (c < n && xml[c] == '>') {
                        foundCloseBodyEnd = lt
                        nextPosAfterClose = c + 1
                        break
                    }
                }
                // Check for nested/unclosed sibling `<kind` boundary
                if (xml.regionMatches(lt, openTag, 0, openTag.length)) {
                    val bIdx = lt + openTag.length
                    if (bIdx < n && isTagBoundary(xml[bIdx])) {
                        abortedAtNested = lt
                        break
                    }
                }
                scan = lt + 1
            }
            if (foundCloseBodyEnd < 0) {
                pos = if (abortedAtNested >= 0) abortedAtNested else n
                continue
            }
            body = xml.substring(bodyStart, foundCloseBodyEnd)
            pos = nextPosAfterClose
        }
        parted = parted || GPX_PART_RE.containsMatchIn(xml.substring(end, open))
        end = pos

        val lat = LAT_ATTR_RE.find(attrs)?.groupValues?.getOrNull(1)?.toDoubleOrNull() ?: continue
        val lon = LON_ATTR_RE.find(attrs)?.groupValues?.getOrNull(1)?.toDoubleOrNull() ?: continue
        if (!lat.isFinite() || !lon.isFinite() || abs(lat) > 90.0 || abs(lon) > 180.0) continue
        if (lat == 0.0 && lon == 0.0) continue // GPS "no fix yet"

        val ele = if (body != null) extractEle(body) else null
        val point = HikePoint(lon = lon, lat = lat, ele = ele)
        if (parted && out.isNotEmpty()) gapKm += distKm(out.last(), point)
        parted = false
        out.add(point)
    }
    return GpxPoints(out, gapKm)
}

private fun extractEle(body: String): Double? {
    val n = body.length
    var pos = 0
    while (pos < n) {
        val open = body.indexOf("<ele", pos)
        if (open < 0) return null
        val after = open + 4
        if (after >= n) return null
        val nextCh = body[after]
        if (nextCh != '>' && !nextCh.isWhitespace()) {
            pos = after
            continue
        }
        var gt = -1
        var k = after
        while (k < n) {
            val ch = body[k]
            if (ch == '>') {
                gt = k
                break
            }
            if (ch == '<') break
            k++
        }
        if (gt < 0) {
            pos = max(k, after)
            continue
        }
        val contentStart = gt + 1
        var closeSearch = contentStart
        while (closeSearch < n) {
            val close = body.indexOf("</ele", closeSearch)
            if (close < 0) return null
            var c = close + 5
            while (c < n && body[c].isWhitespace()) c++
            if (c < n && body[c] == '>') {
                val raw = body.substring(contentStart, close).trim()
                val v = if (ELE_NUM_RE.matches(raw)) raw.replace(',', '.').toDoubleOrNull() else null
                if (v != null && v.isFinite()) return v
                pos = c + 1
                break
            }
            closeSearch = close + 5
        }
        if (closeSearch >= n) return null
    }
    return null
}

private fun stripIgnoredMetaTags(window: String): String {
    val n = window.length
    val out = StringBuilder(n)
    var pos = 0
    while (pos < n) {
        val lt = window.indexOf('<', pos)
        if (lt < 0) {
            out.append(window, pos, n)
            break
        }
        var matchedTag: String? = null
        for (tag in IGNORED_META_TAGS) {
            val endName = lt + 1 + tag.length
            if (endName < n && window.regionMatches(lt + 1, tag, 0, tag.length) && isTagBoundary(window[endName])) {
                matchedTag = tag
                break
            }
        }
        if (matchedTag == null) {
            out.append(window, pos, lt + 1)
            pos = lt + 1
            continue
        }
        // Check opening tag close without crossing '<'
        val afterName = lt + 1 + matchedTag.length
        var tagClose = -1
        var k = afterName
        while (k < n) {
            val ch = window[k]
            if (ch == '>') {
                tagClose = k
                break
            }
            if (ch == '<') break
            k++
        }
        if (tagClose < 0) {
            out.append(window, pos, lt + 1)
            pos = lt + 1
            continue
        }
        val selfClosing = tagClose > afterName && window[tagClose - 1] == '/'
        if (selfClosing) {
            out.append(window, pos, lt)
            pos = tagClose + 1
            continue
        }
        // Paired tag: look for `</matchedTag\s*>`
        val closeNeedle = "</$matchedTag"
        var closeEnd = -1
        var search = tagClose + 1
        while (search < n) {
            val cIdx = window.indexOf(closeNeedle, search)
            if (cIdx < 0) break
            var c = cIdx + closeNeedle.length
            while (c < n && window[c].isWhitespace()) c++
            if (c < n && window[c] == '>') {
                closeEnd = c + 1
                break
            }
            search = cIdx + closeNeedle.length
        }
        if (closeEnd >= 0) {
            out.append(window, pos, lt)
            pos = closeEnd
        } else {
            out.append(window, pos, lt + 1)
            pos = lt + 1
        }
    }
    return out.toString()
}

private fun extractFirstNameTag(window: String): String? {
    val n = window.length
    var pos = 0
    while (pos < n) {
        val open = window.indexOf("<name", pos)
        if (open < 0) return null
        val after = open + 5
        if (after >= n) return null
        if (!isTagBoundary(window[after])) {
            pos = after
            continue
        }
        var gt = -1
        var k = after
        while (k < n) {
            val ch = window[k]
            if (ch == '>') {
                gt = k
                break
            }
            if (ch == '<') break
            k++
        }
        if (gt < 0) {
            pos = max(k, after)
            continue
        }
        if (gt > after && window[gt - 1] == '/') {
            pos = gt + 1
            continue
        }
        val contentStart = gt + 1
        var closeSearch = contentStart
        while (closeSearch < n) {
            val close = window.indexOf("</name", closeSearch)
            if (close < 0) return null
            var c = close + 6
            while (c < n && window[c].isWhitespace()) c++
            if (c < n && window[c] == '>') {
                return window.substring(contentStart, close)
            }
            closeSearch = close + 6
        }
        return null
    }
    return null
}

private fun findTagStart(xml: String, tag: String): Int {
    val needle = "<$tag"
    val n = xml.length
    var pos = 0
    while (pos < n) {
        val idx = xml.indexOf(needle, pos)
        if (idx < 0) return -1
        val after = idx + needle.length
        if (after < n && isTagBoundary(xml[after])) return idx
        pos = after
    }
    return -1
}

private fun nameIn(xml: String, tag: String, stops: List<String>): String {
    val i = findTagStart(xml, tag)
    if (i < 0) return ""
    var end = min(xml.length, i + 20_000)
    for (stop in stops) {
        val j = xml.indexOf(stop, i + 1)
        if (j in 0 until end) end = j
    }
    val cleaned = stripIgnoredMetaTags(xml.substring(i, end))
    val raw = extractFirstNameTag(cleaned) ?: return ""
    return unescapeXml(raw).trim()
}

/**
 * Parse a GPX 1.0 or 1.1 document into its hike name and points (all track segments joined in order, else route
 * points). Returns `null` when fewer than 2 valid coordinates are found or when the input exceeds [MAX_GPX_TEXT_CHARS].
 */
fun parseGpx(text: String, maxPoints: Int = MAX_PARSED_GPX_POINTS): ParsedGpx? {
    if (text.isEmpty() || text.length > MAX_GPX_TEXT_CHARS) return null
    val noComments = stripComments(text)
    val escapedCdata = escapeCdataSections(noComments)
    val xml = NS_PREFIX_RE.replace(escapedCdata, "<$1$2")

    var kind = "trk"
    var track = readGpxPoints(xml, "trkpt", maxPoints)
    if (track.points.size < 2) {
        kind = "rte"
        track = readGpxPoints(xml, "rtept", maxPoints)
    }
    if (track.points.size < 2) return null

    val own =
        if (kind == "trk") {
            nameIn(xml, "trk", listOf("<trkseg", "<trkpt", "</trk"))
        } else {
            nameIn(xml, "rte", listOf("<rtept", "</rte"))
        }
    val name =
        own.ifEmpty { nameIn(xml, "metadata", listOf("</metadata", "<wpt", "<rte", "<trk")) }
            .ifEmpty { nameIn(xml, "gpx", listOf("<metadata", "<wpt", "<rte", "<trk")) }
    return ParsedGpx(name = name, points = track.points, gapKm = track.gapKm)
}

/**
 * Serialize a [Hike] into a GPX 1.1 XML document suitable for export via Android SAF. Encodes `stretch` in `"Name
 * (From - To)"` form when present so re-import preserves both fields.
 */
fun serializeGpx(hike: Hike): String {
    val fullTitle =
        if (hike.stretch.isNotBlank()) {
            "${hike.name} (${hike.stretch.replace(" – ", " - ")})"
        } else {
            hike.name
        }
    val escapedTitle = escapeXml(fullTitle.ifBlank { "Hike" })
    val sb = StringBuilder(256 + hike.points.size * 72)
    sb.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n")
    sb.append("<gpx version=\"1.1\" creator=\"Santiago\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n")
    sb.append("  <metadata><name>").append(escapedTitle).append("</name></metadata>\n")
    sb.append("  <trk>\n")
    sb.append("    <name>").append(escapedTitle).append("</name>\n")
    sb.append("    <trkseg>\n")
    for (p in hike.points) {
        if (!p.lat.isFinite() || !p.lon.isFinite()) continue
        val latStr = String.format(Locale.US, "%.6f", p.lat)
        val lonStr = String.format(Locale.US, "%.6f", p.lon)
        val ele = p.ele?.takeIf { it.isFinite() }
        if (ele != null) {
            val eleStr = String.format(Locale.US, "%.1f", ele)
            sb.append("      <trkpt lat=\"")
                .append(latStr)
                .append("\" lon=\"")
                .append(lonStr)
                .append("\"><ele>")
                .append(eleStr)
                .append("</ele></trkpt>\n")
        } else {
            sb.append("      <trkpt lat=\"").append(latStr).append("\" lon=\"").append(lonStr).append("\"/>\n")
        }
    }
    sb.append("    </trkseg>\n")
    sb.append("  </trk>\n")
    sb.append("</gpx>\n")
    return sb.toString()
}

/** Produce a filesystem-safe `.gpx` filename from [hike]. */
fun suggestedGpxFilename(hike: Hike): String {
    val base = hike.name.trim().replace(FILENAME_UNSAFE_RE, "-").trim('-', '.').take(64).ifEmpty { "hike" }
    return if (base.endsWith(".gpx", ignoreCase = true)) base else "$base.gpx"
}

/** Strip HTML markup returned in swisstopo SearchServer labels and split into name + stretch. */
fun routeRowOf(featureId: String, rawLabel: String): RouteRow {
    val cleaned = HTML_TAG_RE.replace(rawLabel, "")
    val title = splitTitle(cleaned)
    return RouteRow(id = "s:$featureId", name = title.name, stretch = title.stretch)
}

/**
 * Split SchweizMobil's `"Name (From - To)"` into `name` and `stretch` (`"From – To"`). Titles like `"Säntis (2502 m)"`
 * or `"Track (1)"` stay intact.
 */
fun splitTitle(label: String): SplitTitle {
    val t = label.trim()
    if (!t.endsWith(')')) return SplitTitle(name = t, stretch = "")
    var depth = 0
    for (i in t.length - 1 downTo 0) {
        val ch = t[i]
        if (ch == ')') {
            depth++
        } else if (ch == '(') {
            depth--
            if (depth == 0) {
                val name = t.substring(0, i).trim()
                val inside = t.substring(i + 1, t.length - 1)
                return if (name.isNotEmpty() && STRETCH_SEP_RE.containsMatchIn(inside)) {
                    SplitTitle(name = name, stretch = STRETCH_REPLACE_RE.replace(inside, " – "))
                } else {
                    SplitTitle(name = t, stretch = "")
                }
            }
        }
    }
    return SplitTitle(name = t, stretch = "")
}

/**
 * Parse a SchweizMobil route number and tier from its hike id (`"s:2.09"` -> National route 2). Returns `null` for GPX
 * hikes (`"g:..."`) or malformed ids.
 */
fun routeSign(id: String): RouteSign? {
    val n = ROUTE_ID_RE.find(id)?.groupValues?.getOrNull(1)?.toIntOrNull() ?: return null
    if (n <= 0) return null
    val kind =
        when {
            n < 10 -> RouteKind.NATIONAL
            n < 100 -> RouteKind.REGIONAL
            else -> RouteKind.LOCAL
        }
    return RouteSign(number = n, kind = kind)
}

/** Pick at most [max] items evenly, always keeping the first and last element. */
fun <T> thin(pts: List<T>, max: Int): List<T> {
    if (max <= 0) return emptyList()
    if (pts.size <= max) return pts.toList()
    if (max == 1) return listOf(pts.first())
    val out = ArrayList<T>(max)
    val lastIdx = pts.size - 1
    val denom = (max - 1).toDouble()
    for (i in 0 until max) {
        val idx = (i * lastIdx / denom).roundToInt().coerceIn(0, lastIdx)
        out.add(pts[idx])
    }
    return out
}

/**
 * Thin hike points to at most [max], inheriting the nearest elevation within half a step when a picked point has no
 * `<ele>` of its own so sparse GPX height gaps never erase height data.
 */
fun thinHike(pts: List<HikePoint>, max: Int): List<HikePoint> {
    if (pts.size <= max) return pts.toList()
    if (max <= 1) return pts.take(max.coerceAtLeast(0))
    val step = (pts.size - 1).toDouble() / (max - 1).toDouble()
    val reach = ceil(step / 2.0).toInt()
    val out = ArrayList<HikePoint>(max)
    for (i in 0 until max) {
        val j = (i * step).roundToInt().coerceIn(0, pts.lastIndex)
        var ele: Double? = null
        var d = 0
        while (d <= reach && ele == null) {
            ele = pts.getOrNull(j - d)?.ele ?: pts.getOrNull(j + d)?.ele
            d++
        }
        val base = pts[j]
        out.add(HikePoint(lon = base.lon, lat = base.lat, ele = ele))
    }
    return out
}

/** Extract a hike's own finite elevations thinned evenly to at most [max] samples. */
fun ownHeights(pts: List<HikePoint>, max: Int = PROFILE_MAX_POINTS): List<Double> {
    val present = pts.mapNotNull { it.ele?.takeIf { e -> e.isFinite() } }
    return thin(present, max)
}

/**
 * Join the segments of a GeoJSON MultiLineString into one continuous trail by greedily attaching whichever remaining
 * segment has an endpoint nearest either end of the accumulated path.
 */
fun joinParts(parts: List<List<HikePoint>>): List<HikePoint> {
    val left = parts.filter { it.isNotEmpty() }.toMutableList()
    if (left.isEmpty()) return emptyList()
    val out = ArrayDeque<HikePoint>(left.removeAt(0))
    fun d2(a: HikePoint, b: HikePoint): Double {
        val dx = a.lon - b.lon
        val dy = a.lat - b.lat
        return dx * dx + dy * dy
    }
    while (left.isNotEmpty()) {
        var best = Double.POSITIVE_INFINITY
        var pick = 0
        var how = 0
        val head = out.first()
        val tail = out.last()
        for (i in left.indices) {
            val p = left[i]
            val a = p.first()
            val b = p.last()
            val c0 = d2(tail, a)
            if (c0 < best) {
                best = c0
                pick = i
                how = 0
            }
            val c1 = d2(tail, b)
            if (c1 < best) {
                best = c1
                pick = i
                how = 1
            }
            val c2 = d2(head, b)
            if (c2 < best) {
                best = c2
                pick = i
                how = 2
            }
            val c3 = d2(head, a)
            if (c3 < best) {
                best = c3
                pick = i
                how = 3
            }
        }
        val p = left.removeAt(pick)
        when (how) {
            0 -> out.addAll(p)
            1 -> for (idx in p.lastIndex downTo 0) out.addLast(p[idx])
            2 -> for (idx in p.lastIndex downTo 0) out.addFirst(p[idx])
            else -> for (pt in p) out.addFirst(pt)
        }
    }
    return out.toList()
}

/** Total metres climbed and descended along [heights], ignoring jitter smaller than [noise] m. */
fun climb(heights: List<Double>, noise: Double = 3.0): ClimbStats {
    var up = 0.0
    var down = 0.0
    var ref = Double.NaN
    for (h in heights) {
        if (!h.isFinite()) continue
        if (!ref.isFinite()) {
            ref = h
            continue
        }
        val d = h - ref
        if (d >= noise) {
            up += d
            ref = h
        } else if (d <= -noise) {
            down -= d
            ref = h
        }
    }
    return ClimbStats(up = up.roundToInt(), down = down.roundToInt())
}

/**
 * DIN 33466 walking-time estimate in minutes: 4 km/h horizontal, 300 m/h ascent, 500 m/h descent; the longer of the
 * horizontal and vertical times plus half the shorter.
 */
fun hikeMinutes(km: Double, up: Int, down: Int): Int {
    val flat = km / 4.0 * 60.0
    val steep = (up / 300.0 + down / 500.0) * 60.0
    return (max(flat, steep) + min(flat, steep) / 2.0).roundToInt()
}

/** Format walking duration rounded to the nearest 5 minutes (minimum 5 min), e.g. `"2 h 30 min"`. */
fun formatDuration(min: Int): String {
    val rounded = max(5, (min / 5.0).roundToInt() * 5)
    val h = rounded / 60
    val r = rounded % 60
    return when {
        h > 0 && r > 0 -> "$h h $r min"
        h > 0 -> "$h h"
        else -> "$r min"
    }
}

/** Great-circle distance in km between two hike points on the 6,371 km sphere (matches `apps/web/src/geo.ts`). */
fun distKm(a: HikePoint, b: HikePoint): Double {
    val dLat = (b.lat - a.lat) * DEG_TO_RAD
    val dLon = (b.lon - a.lon) * DEG_TO_RAD
    val sinLat = sin(dLat / 2.0)
    val sinLon = sin(dLon / 2.0)
    val h = sinLat * sinLat + cos(a.lat * DEG_TO_RAD) * cos(b.lat * DEG_TO_RAD) * sinLon * sinLon
    return 2.0 * EARTH_RADIUS_KM * asin(min(1.0, sqrt(max(0.0, h))))
}

/** Total trail length in kilometres. */
fun hikeKm(pts: List<HikePoint>): Double {
    var km = 0.0
    for (i in 1 until pts.size) {
        km += distKm(pts[i - 1], pts[i])
    }
    return km
}

/** The length walked: without the gaps between the parts of a file. */
fun hikeKm(hike: Hike): Double = max(0.0, hikeKm(hike.points) - hike.gapKm)

/** The gaps to take off a thinned hike, so that it stays as long as the file's own parts (keptGapKm in hikes.ts). */
fun keptGapKm(parsed: ParsedGpx, kept: List<HikePoint>): Double =
    if (parsed.gapKm <= 0.0) 0.0
    else roundToDecimals(max(0.0, hikeKm(kept) - max(0.0, hikeKm(parsed.points) - parsed.gapKm)), 3)

/** Convert WGS84 `(lon, lat)` to swisstopo LV95 `(E, N)` metres (accurate to ~1 m in Switzerland). */
fun toLv95(lon: Double, lat: Double): Pair<Double, Double> {
    val p = (lat * 3600.0 - 169028.66) / 10000.0
    val l = (lon * 3600.0 - 26782.5) / 10000.0
    val e = 2600072.37 + 211455.93 * l - 10938.51 * l * p - 0.36 * l * p * p - 44.54 * l * l * l
    val n = 1200147.07 + 308807.95 * p + 3745.25 * l * l + 76.63 * p * p - 194.56 * l * l * p + 119.79 * p * p * p
    return roundToDecimals(e, 1) to roundToDecimals(n, 1)
}

/** Round [value] to [decimals] decimal places (matching JS `Math.round(v * 10**d) / 10**d`). */
fun roundToDecimals(value: Double, decimals: Int): Double {
    if (!value.isFinite()) return value
    val factor = 10.0.pow(decimals)
    return (value * factor).roundToLong() / factor
}

/** Thin and round an imported GPX track for compact on-device storage. */
fun prepareImportedPoints(points: List<HikePoint>, maxPoints: Int = KEEP_POINTS): List<HikePoint> =
    thinHike(points, maxPoints).map { p ->
        HikePoint(
            lon = roundToDecimals(p.lon, 6),
            lat = roundToDecimals(p.lat, 6),
            ele = p.ele?.takeIf { it.isFinite() }?.let { roundToDecimals(it, 1) },
        )
    }

/** Flip a hike's travel direction (points and `"From – To"` stretch). */
fun reverseHike(hike: Hike): Hike =
    hike.copy(
        points = hike.points.asReversed(),
        stretch =
            if (hike.stretch.contains(" – ")) {
                hike.stretch.split(" – ").asReversed().joinToString(" – ")
            } else {
                hike.stretch
            },
    )

/** Compute stats for [hike] given its current [heights] and [heightsStatus]. */
fun computeHikeStats(hike: Hike, heights: List<Double>, heightsStatus: HeightsStatus): HikeStats =
    computeHikeStats(hikeKm(hike), heights, heightsStatus)

/**
 * Compute stats from a precomputed [distanceKm] so height profile arrival never re-runs Haversine distance summation
 * across thousands of trail points.
 */
fun computeHikeStats(distanceKm: Double, heights: List<Double>, heightsStatus: HeightsStatus): HikeStats {
    var finiteCount = 0
    var minEle = Double.POSITIVE_INFINITY
    var maxEle = Double.NEGATIVE_INFINITY
    for (h in heights) {
        if (h.isFinite()) {
            finiteCount++
            if (h < minEle) minEle = h
            if (h > maxEle) maxEle = h
        }
    }
    val c = if (heightsStatus == HeightsStatus.READY && finiteCount >= 2) climb(heights) else null
    val minutes = hikeMinutes(distanceKm, c?.up ?: 0, c?.down ?: 0)
    return HikeStats(
        distanceKm = distanceKm,
        climb = c,
        walkingMinutes = minutes,
        minEle = if (finiteCount > 0) minEle else null,
        maxEle = if (finiteCount > 0) maxEle else null,
    )
}

/** Whether more than 80% of [points] already carry finite `<ele>` values. */
fun hasMostlyOwnHeights(points: List<HikePoint>): Boolean {
    if (points.isEmpty()) return false
    val count = points.count { it.ele != null && it.ele.isFinite() }
    return count > points.size * 0.8
}

/** Convert a selected [hike] into the [MapTrail] list consumed by `SantiagoMap`. */
fun toMapTrails(hike: Hike?): List<MapTrail> {
    if (hike == null) return emptyList()
    val coords =
        hike.points.mapNotNull { p ->
            if (p.lat in -85.0..85.0 && p.lon in -180.0..180.0 && (p.lat != 0.0 || p.lon != 0.0)) {
                coord(p.lat, p.lon)
            } else {
                null
            }
        }
    if (coords.size < 2) return emptyList()
    return listOf(MapTrail(points = coords, color = HIKE_TRAIL_COLOR, dashed = false))
}

/**
 * Build a Kante [Place] for routing to a trail endpoint. For privacy (matching `docs/hiking.md`), imported GPX hike
 * names are never included in the routing destination title.
 */
fun endpointPlace(hike: Hike, atEnd: Boolean = false, translate: (String) -> String = { it }): Place {
    val point = if (atEnd) hike.points.last() else hike.points.first()
    val label =
        if (hike.isImported) {
            translate(if (atEnd) "End of hike" else "Start of hike")
        } else {
            translate(if (atEnd) "End of {1}" else "Start of {1}").replace("{1}", hike.name)
        }
    return Place.newBuilder()
        .setKind(PlaceKind.PLACE_KIND_COORD)
        .setName(label.take(120))
        .setIcon("pin")
        .setPos(coord(point.lat, point.lon))
        .build()
}

/** Bounding box around a single center coordinate used when map [BBox] is unavailable. */
fun fallbackBoundsFor(center: Coord): BBox {
    val lat = center.lat.coerceIn(-85.0, 85.0)
    val lon = center.lon.coerceIn(-180.0, 180.0)
    val dLat = 0.07
    val dLon = 0.11
    return BBox.newBuilder()
        .setSouthWest(coord((lat - dLat).coerceAtLeast(-85.0), (lon - dLon).coerceAtLeast(-180.0)))
        .setNorthEast(coord((lat + dLat).coerceAtMost(85.0), (lon + dLon).coerceAtMost(180.0)))
        .build()
}

/** Whether [bounds] spans too large an area (roughly zoom < 9) to query individual trail segments. */
fun isTooZoomedOut(bounds: BBox): Boolean {
    if (!bounds.hasSouthWest() || !bounds.hasNorthEast()) return false
    val lonSpan = abs(bounds.northEast.lon - bounds.southWest.lon)
    val latSpan = abs(bounds.northEast.lat - bounds.southWest.lat)
    return lonSpan > 2.0 || latSpan > 1.6
}

/** Format a hike's list subtitle: optional stretch plus `"X.X km"`. */
fun hikeSubtitle(hike: Hike): String {
    val km = String.format(Locale.US, "%.1f km", hikeKm(hike))
    return if (hike.stretch.isNotBlank()) "${hike.stretch} · $km" else km
}

/**
 * Precomputed cumulative great-circle distance index along [points]. Resolves [pointAtFraction] in O(log N) via binary
 * search with zero per-frame array allocations or trigonometric calls during height-profile scrubbing, and exposes
 * [totalKm] in O(1).
 */
internal class TrailDistanceIndex(val points: List<HikePoint>) {
    private val cumKm: DoubleArray =
        if (points.size < 2) {
            DoubleArray(0)
        } else {
            DoubleArray(points.size).also { arr ->
                var acc = 0.0
                for (i in 1 until points.size) {
                    acc += distKm(points[i - 1], points[i])
                    arr[i] = acc
                }
            }
        }

    val totalKm: Double
        get() = if (cumKm.isEmpty()) 0.0 else cumKm[cumKm.lastIndex]

    fun kmAt(i: Int): Double = cumKm.getOrElse(i) { 0.0 }

    fun pointAtFraction(fraction: Double): HikePoint? {
        if (points.size < 2 || !fraction.isFinite()) return null
        val f = fraction.coerceIn(0.0, 1.0)
        if (f <= 0.0) return points.first()
        if (f >= 1.0) return points.last()
        val total = totalKm
        if (total <= 0.0) return points.first()
        val target = f * total

        // First segment index i in 0..(lastIndex - 1) whose cumulative end >= target
        var lo = 0
        var hi = points.lastIndex - 1
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (cumKm[mid + 1] >= target) {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        val segStart = cumKm[lo]
        val segLen = cumKm[lo + 1] - segStart
        val t = if (segLen <= 0.0) 0.0 else ((target - segStart) / segLen).coerceIn(0.0, 1.0)
        val a = points[lo]
        val b = points[lo + 1]
        val ele =
            if (a.ele != null && b.ele != null && a.ele.isFinite() && b.ele.isFinite()) {
                a.ele + (b.ele - a.ele) * t
            } else {
                null
            }
        return HikePoint(
            lon = a.lon + (b.lon - a.lon) * t,
            lat = a.lat + (b.lat - a.lat) * t,
            ele = ele,
        )
    }
}

/**
 * The point [fraction] (0 to 1) of the way along the trail's length, between its two nearest points, with the height
 * interpolated when both have one. This is where the profile's scrub marker goes on the map: the profile's x axis is
 * the distance walked, as its "km" readout says. Null for a trail of fewer than two points or a fraction that is not a
 * number.
 */
fun pointAtFraction(points: List<HikePoint>, fraction: Double): HikePoint? =
    TrailDistanceIndex(points).pointAtFraction(fraction)

/** Map horizontal touch position [touchX] inside [width] to a `[0, 1]` trail fraction, mirroring in RTL. */
internal fun profileFractionForTouch(touchX: Float, width: Float, rtl: Boolean): Float {
    if (!touchX.isFinite() || !width.isFinite()) return 0f
    val w = width.coerceAtLeast(1f)
    val raw = if (rtl) (w - touchX) / w else touchX / w
    return raw.coerceIn(0f, 1f)
}

/** Map a `[0, 1]` trail [fraction] to canvas X within [width], mirroring in RTL. */
internal fun profileXForFraction(fraction: Float, width: Float, rtl: Boolean): Float {
    if (!fraction.isFinite() || !width.isFinite()) return 0f
    val w = width.coerceAtLeast(0f)
    val f = fraction.coerceIn(0f, 1f)
    return if (rtl) w * (1f - f) else w * f
}

/** Nearest index in [heights] to [fraction] that carries a finite altitude; `-1` if none exist. */
internal fun nearestFiniteHeightIndex(heights: List<Double>, fraction: Float): Int {
    if (heights.isEmpty() || !fraction.isFinite()) return -1
    val target = (fraction.coerceIn(0f, 1f) * (heights.size - 1)).roundToInt().coerceIn(0, heights.lastIndex)
    if (heights[target].isFinite()) return target
    var offset = 1
    while (target - offset >= 0 || target + offset <= heights.lastIndex) {
        val left = target - offset
        if (left >= 0 && heights[left].isFinite()) return left
        val right = target + offset
        if (right <= heights.lastIndex && heights[right].isFinite()) return right
        offset++
    }
    return -1
}

/** Switch `.hk-stats` from 4 columns to a 2×2 grid when text scale or viewport width would clip values. */
internal fun useCompactStatsGrid(fontScale: Float, widthDp: Int): Boolean = fontScale >= 1.25f || widthDp < 340

/**
 * Profile plot height in dp: web's exact 64 dp at normal text, growing smoothly so 200% Y-axis labels never collide.
 */
internal fun profileChartHeightDp(fontScale: Float): Float = max(64f, 42f * fontScale.coerceAtLeast(1f))

/** [HikePoint] as the map's [Coord]. */
fun HikePoint.toCoord(): Coord = coord(lat, lon)
