package app.omniroute.santiago.community

import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs
import kotlin.math.hypot
import org.json.JSONArray
import org.json.JSONObject

/** Where the bundled files are read from: the app's assets, or a folder in the tests. */
internal fun interface AssetSource {
    fun open(path: String): InputStream
}

internal fun AssetSource.text(path: String): String = open(path).bufferedReader(Charsets.UTF_8).use { it.readText() }

/** How one kind of place is shown: its group, its glyph, its rank (1 hospitals … 5 benches) and its label. */
internal data class PlaceCategory(val group: String, val glyph: String, val rank: Int, val label: String)

/** A tile of public/map-places/: its key, its box and how many places it has. */
internal data class PlaceTile(val key: String, val box: GeoBox, val count: Int)

internal class PlaceIndex(
    val version: String,
    val about: String,
    val sources: List<String>,
    val cats: List<PlaceCategory>,
    val tiles: List<PlaceTile>,
)

/**
 * One place of a tile: where, its category (an index into the index's cats), its name and its details (see
 * MapPlaceDetails).
 */
internal class PlaceRow(
    val lon: Double,
    val lat: Double,
    val category: Int,
    val name: String?,
    val details: Map<String, Any>?,
) {
    fun text(key: String): String? = (details?.get(key) as? String)?.takeIf { it.isNotEmpty() }

    fun flag(key: String): Boolean = (details?.get(key) as? Number)?.toInt() == 1
}

private fun packCoord(xMicro: Int, yMicro: Int): Long = (xMicro.toLong() shl 32) or (yMicro.toLong() and 0xFFFF_FFFFL)

private fun hashCoordSlot(key: Long, mask: Int): Int {
    var h = key
    h = (h xor (h ushr 30)) * -4658895280553007687L
    h = (h xor (h ushr 27)) * -7723592293110705685L
    h = h xor (h ushr 31)
    return h.toInt() and mask
}

/**
 * Compact, immutable open-addressing hash index from packed `(lon µ°, lat µ°)` coordinates to row indices within a
 * tile. Co-located rows form a singly-linked chain in ascending tile order via [next] (allocated only when the tile has
 * co-located rows). Built off-thread alongside the tile and evicted together with it.
 */
internal class CoordIndex
private constructor(
    private val keys: LongArray,
    private val heads: IntArray,
    private val next: IntArray?,
    private val mask: Int,
) {
    fun firstRow(key: Long): Int {
        val m = mask
        if (m < 0) return -1
        var slot = hashCoordSlot(key, m)
        while (true) {
            val head = heads[slot]
            if (head < 0) return -1
            if (keys[slot] == key) return head
            slot = (slot + 1) and m
        }
    }

    fun nextRow(rowIndex: Int): Int {
        val links = next ?: return -1
        return links[rowIndex]
    }

    companion object {
        val EMPTY = CoordIndex(LongArray(0), IntArray(0), null, -1)

        fun build(xMicro: IntArray, yMicro: IntArray, count: Int): CoordIndex {
            if (count <= 0) return EMPTY
            val minCap = maxOf(4, count + (count ushr 1) + 1)
            var cap = 4
            while (cap < minCap) {
                val doubled = cap shl 1
                if (doubled <= 0) break
                cap = doubled
            }
            val mask = cap - 1
            val keys = LongArray(cap)
            val heads = IntArray(cap) { -1 }
            var next: IntArray? = null
            // Insert in reverse order so co-located chains traverse in ascending tile row order.
            var i = count - 1
            while (i >= 0) {
                val key = packCoord(xMicro[i], yMicro[i])
                var slot = hashCoordSlot(key, mask)
                while (true) {
                    val existing = heads[slot]
                    if (existing < 0) {
                        keys[slot] = key
                        heads[slot] = i
                        break
                    }
                    if (keys[slot] == key) {
                        val links = next ?: IntArray(count) { -1 }.also { next = it }
                        links[i] = existing
                        heads[slot] = i
                        break
                    }
                    slot = (slot + 1) and mask
                }
                i--
            }
            return CoordIndex(keys, heads, next, mask)
        }
    }
}

/** A cached tile's rows paired with its immutable coordinate index for lock-free O(1) lookup. */
internal class CachedTile(
    val rows: List<PlaceRow>,
    val index: CoordIndex?,
)

private class DetailColumn(
    val key: String,
    val steps: IntArray,
    val values: Array<Any?>,
)

private val PARSE_ERROR = Any()

/**
 * Single-pass streaming JSON parser for `<key>.c.json` tile files. Reads delta-encoded coordinates, category runs, and
 * detail step columns directly into primitive arrays without constructing intermediate `JSONObject` / `JSONArray` trees
 * or boxing integer elements.
 */
private class TileJsonParser(private val src: String) {
    private val len = src.length
    private var pos = 0
    private var lastLong = 0L
    private var lastInt = 0
    private val sb = StringBuilder(64)

    fun parse(version: String, buildIndex: Boolean): CachedTile? {
        skipWs()
        if (!consume('{')) return null
        skipWs()

        var hasV = false
        var x: LongArray? = null
        var y: LongArray? = null
        var c: IntArray? = null
        var n: Array<String?>? = null
        var d: ArrayList<DetailColumn>? = null

        if (peek() != '}') {
            while (true) {
                val key = readString() ?: return null
                skipWs()
                if (!consume(':')) return null
                skipWs()
                when (key) {
                    "v" -> {
                        val vText =
                            if (peek() == '"') {
                                readString() ?: return null
                            } else {
                                val raw = readJsonValue(0)
                                if (raw === PARSE_ERROR) return null
                                raw?.toString().orEmpty()
                            }
                        if (vText != version) return null
                        hasV = true
                    }
                    "x" -> x = readLongArray(64) ?: return null
                    "y" -> y = readLongArray(x?.size ?: 64) ?: return null
                    "c" -> c = readIntArray(32) ?: return null
                    "n" -> n = readNameArray(x?.size ?: 64) ?: return null
                    "d" -> d = readDetailObject() ?: return null
                    else -> if (!skipValue(0)) return null
                }
                skipWs()
                when (peek()) {
                    ',' -> {
                        pos++
                        skipWs()
                    }
                    '}' -> break
                    else -> return null
                }
            }
        }
        if (!consume('}')) return null
        skipWs()
        if (pos != len) return null
        if (!hasV && version.isNotEmpty()) return null

        val xArr = x ?: return null
        val yArr = y ?: return null
        val cArr = c ?: return null
        val nArr = n ?: return null
        val dCols = d ?: return null
        val count = xArr.size
        if (yArr.size != count || nArr.size != count || (cArr.size and 1) != 0) return null

        if (count == 0) {
            for (colIdx in 0 until dCols.size) {
                if (dCols[colIdx].steps.isNotEmpty()) return null
            }
            return CachedTile(emptyList(), if (buildIndex) CoordIndex.EMPTY else null)
        }

        // Validate category runs before allocating per-row structures.
        var totalRun = 0
        var rCheck = 0
        while (rCheck < cArr.size) {
            val runLen = cArr[rCheck + 1]
            if (runLen <= 0 || runLen > count - totalRun) return null
            totalRun += runLen
            rCheck += 2
        }
        if (totalRun != count) return null

        val details = arrayOfNulls<HashMap<String, Any>>(count)
        for (colIdx in 0 until dCols.size) {
            val col = dCols[colIdx]
            val fieldKey = col.key
            val steps = col.steps
            val values = col.values
            var rowIndex = 0
            for (j in 0 until steps.size) {
                val step = steps[j]
                rowIndex += step
                if (rowIndex < 0 || rowIndex >= count || (j > 0 && step == 0)) return null
                val value = values[j]
                if (value != null) {
                    val map = details[rowIndex] ?: HashMap<String, Any>(4).also { details[rowIndex] = it }
                    map[fieldKey] = value
                }
            }
        }

        val xMicro = if (buildIndex) IntArray(count) else null
        val yMicro = if (buildIndex) IntArray(count) else null
        var microFitsInt = buildIndex
        val rows = ArrayList<PlaceRow>(count)
        var at = 0
        var px = 0L
        var py = 0L
        var r = 0
        while (r < cArr.size) {
            val cat = cArr[r]
            val end = at + cArr[r + 1]
            while (at < end) {
                px += xArr[at]
                py += yArr[at]
                if (microFitsInt) {
                    if (px < Int.MIN_VALUE || px > Int.MAX_VALUE || py < Int.MIN_VALUE || py > Int.MAX_VALUE) {
                        microFitsInt = false
                    } else {
                        xMicro!![at] = px.toInt()
                        yMicro!![at] = py.toInt()
                    }
                }
                rows.add(PlaceRow(px / 1e6, py / 1e6, cat, nArr[at], details[at]))
                at++
            }
            r += 2
        }

        val coordIndex = if (microFitsInt) CoordIndex.build(xMicro!!, yMicro!!, count) else null
        return CachedTile(rows, coordIndex)
    }

    private fun peek(): Char = if (pos < len) src[pos] else '\u0000'

    private fun consume(expected: Char): Boolean {
        if (pos < len && src[pos] == expected) {
            pos++
            return true
        }
        return false
    }

    private fun isWs(c: Char): Boolean = c == ' ' || c == '\t' || c == '\r' || c == '\n'

    private fun skipWs() {
        while (pos < len && isWs(src[pos])) pos++
    }

    private fun readLongArray(initialCap: Int): LongArray? {
        if (!consume('[')) return null
        skipWs()
        if (peek() == ']') {
            pos++
            return LongArray(0)
        }
        var buf = LongArray(maxOf(8, initialCap))
        var size = 0
        while (true) {
            if (!readLong()) return null
            if (size == buf.size) buf = buf.copyOf(buf.size shl 1)
            buf[size++] = lastLong
            skipWs()
            when (peek()) {
                ',' -> {
                    pos++
                    skipWs()
                }
                ']' -> {
                    pos++
                    return if (size == buf.size) buf else buf.copyOf(size)
                }
                else -> return null
            }
        }
    }

    private fun readIntArray(initialCap: Int): IntArray? {
        if (!consume('[')) return null
        skipWs()
        if (peek() == ']') {
            pos++
            return IntArray(0)
        }
        var buf = IntArray(maxOf(8, initialCap))
        var size = 0
        while (true) {
            if (!readInt()) return null
            if (size == buf.size) buf = buf.copyOf(buf.size shl 1)
            buf[size++] = lastInt
            skipWs()
            when (peek()) {
                ',' -> {
                    pos++
                    skipWs()
                }
                ']' -> {
                    pos++
                    return if (size == buf.size) buf else buf.copyOf(size)
                }
                else -> return null
            }
        }
    }

    private fun readNameArray(initialCap: Int): Array<String?>? {
        if (!consume('[')) return null
        skipWs()
        if (peek() == ']') {
            pos++
            return emptyArray()
        }
        var buf = arrayOfNulls<String>(maxOf(8, initialCap))
        var size = 0
        while (true) {
            val ch = peek()
            val nextCh = if (pos + 1 < len) src[pos + 1] else '\u0000'
            val name: String? =
                when {
                    ch == '"' -> {
                        val s = readString() ?: return null
                        if (s.isEmpty()) null else s
                    }
                    ch == '0' && (nextCh == ',' || nextCh == ']' || isWs(nextCh)) -> {
                        pos++
                        null
                    }
                    else -> {
                        if (!skipValue(0)) return null
                        null
                    }
                }
            if (size == buf.size) buf = buf.copyOf(buf.size shl 1)
            buf[size++] = name
            skipWs()
            when (peek()) {
                ',' -> {
                    pos++
                    skipWs()
                }
                ']' -> {
                    pos++
                    return if (size == buf.size) buf else buf.copyOf(size)
                }
                else -> return null
            }
        }
    }

    private fun readDetailObject(): ArrayList<DetailColumn>? {
        if (!consume('{')) return null
        skipWs()
        val cols = ArrayList<DetailColumn>(16)
        if (peek() == '}') {
            pos++
            return cols
        }
        while (true) {
            val key = readString() ?: return null
            skipWs()
            if (!consume(':')) return null
            skipWs()
            if (!consume('[')) return null
            skipWs()
            val steps = readIntArray(16) ?: return null
            skipWs()
            if (!consume(',')) return null
            skipWs()
            val values = readDetailValues(steps.size) ?: return null
            skipWs()
            while (peek() == ',') {
                pos++
                skipWs()
                if (!skipValue(0)) return null
                skipWs()
            }
            if (!consume(']')) return null
            cols.add(DetailColumn(key, steps, values))
            skipWs()
            when (peek()) {
                ',' -> {
                    pos++
                    skipWs()
                }
                '}' -> {
                    pos++
                    return cols
                }
                else -> return null
            }
        }
    }

    private fun readDetailValues(expectedLen: Int): Array<Any?>? {
        if (!consume('[')) return null
        skipWs()
        if (peek() == ']') {
            pos++
            return if (expectedLen == 0) emptyArray() else null
        }
        if (expectedLen == 0) return null
        val out = arrayOfNulls<Any>(expectedLen)
        var idx = 0
        while (true) {
            if (idx >= expectedLen) return null
            val value = readJsonValue(0)
            if (value === PARSE_ERROR) return null
            out[idx++] = value
            skipWs()
            when (peek()) {
                ',' -> {
                    pos++
                    skipWs()
                }
                ']' -> {
                    pos++
                    return if (idx == expectedLen) out else null
                }
                else -> return null
            }
        }
    }

    private fun readString(): String? {
        if (pos >= len || src[pos] != '"') return null
        pos++
        val start = pos
        while (pos < len) {
            val c = src[pos]
            if (c == '"') {
                val result = src.substring(start, pos)
                pos++
                return result
            }
            if (c == '\\') return readEscapedString(start)
            pos++
        }
        return null
    }

    private fun readEscapedString(start: Int): String? {
        sb.setLength(0)
        sb.append(src, start, pos)
        while (pos < len) {
            val c = src[pos++]
            when (c) {
                '"' -> return sb.toString()
                '\\' -> {
                    if (pos >= len) return null
                    when (src[pos++]) {
                        '"' -> sb.append('"')
                        '\\' -> sb.append('\\')
                        '/' -> sb.append('/')
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> {
                            if (pos + 4 > len) return null
                            val code = hex4(pos)
                            if (code < 0) return null
                            sb.append(code.toChar())
                            pos += 4
                        }
                        else -> return null
                    }
                }
                else -> sb.append(c)
            }
        }
        return null
    }

    private fun hex4(offset: Int): Int {
        var acc = 0
        for (k in 0 until 4) {
            val c = src[offset + k]
            val d =
                when {
                    c in '0'..'9' -> c - '0'
                    c in 'a'..'f' -> c - 'a' + 10
                    c in 'A'..'F' -> c - 'A' + 10
                    else -> return -1
                }
            acc = (acc shl 4) or d
        }
        return acc
    }

    private fun readLong(): Boolean {
        val start = pos
        if (start >= len) return false
        var p = start
        var negative = false
        var ch = src[p]
        if (ch == '-') {
            negative = true
            p++
            if (p >= len) return false
            ch = src[p]
        }
        if (ch < '0' || ch > '9') return false
        if (ch == '0' && p + 1 < len && src[p + 1] in '0'..'9') return false
        var acc = 0L
        var digits = 0
        while (p < len) {
            val c = src[p]
            if (c < '0' || c > '9') break
            digits++
            if (digits > 18) return readLongFallback(start)
            acc = acc * 10L + (c - '0')
            p++
        }
        if (p < len && (src[p] == '.' || src[p] == 'e' || src[p] == 'E')) {
            return readLongFallback(start)
        }
        pos = p
        lastLong = if (negative) -acc else acc
        return true
    }

    private fun readLongFallback(start: Int): Boolean {
        val end = scanNumberEnd(start)
        if (end < 0) return false
        val token = src.substring(start, end)
        val parsed =
            token.toLongOrNull()
                ?: run {
                    val d = token.toDoubleOrNull() ?: return false
                    if (!d.isFinite()) return false
                    d.toLong()
                }
        pos = end
        lastLong = parsed
        return true
    }

    private fun readInt(): Boolean {
        if (!readLong()) return false
        val v = lastLong
        if (v < Int.MIN_VALUE || v > Int.MAX_VALUE) return false
        lastInt = v.toInt()
        return true
    }

    private fun readNumberValue(): Any {
        val start = pos
        var p = start
        var negative = false
        var ch = src[p]
        if (ch == '-') {
            negative = true
            p++
            if (p >= len) return PARSE_ERROR
            ch = src[p]
        }
        if (ch < '0' || ch > '9') return PARSE_ERROR
        if (ch == '0' && p + 1 < len && src[p + 1] in '0'..'9') return PARSE_ERROR
        var acc = 0L
        var digits = 0
        while (p < len) {
            val c = src[p]
            if (c < '0' || c > '9') break
            digits++
            if (digits > 18) return readNumberFallback(start)
            acc = acc * 10L + (c - '0')
            p++
        }
        if (p < len && (src[p] == '.' || src[p] == 'e' || src[p] == 'E')) {
            return readNumberFallback(start)
        }
        pos = p
        val signed = if (negative) -acc else acc
        return if (signed >= Int.MIN_VALUE && signed <= Int.MAX_VALUE) signed.toInt() else signed
    }

    private fun readNumberFallback(start: Int): Any {
        val end = scanNumberEnd(start)
        if (end < 0) return PARSE_ERROR
        val token = src.substring(start, end)
        val isFloat = token.indexOf('.') >= 0 || token.indexOf('e') >= 0 || token.indexOf('E') >= 0
        if (!isFloat) {
            token.toLongOrNull()?.let { v ->
                pos = end
                return if (v >= Int.MIN_VALUE && v <= Int.MAX_VALUE) v.toInt() else v
            }
        }
        val d = token.toDoubleOrNull() ?: return PARSE_ERROR
        if (!d.isFinite()) return PARSE_ERROR
        pos = end
        return d
    }

    /** Returns the exclusive end index of a valid JSON number starting at [start], or -1. */
    private fun scanNumberEnd(start: Int): Int {
        var p = start
        if (p >= len) return -1
        if (src[p] == '-') p++
        if (p >= len) return -1
        val first = src[p]
        if (first == '0') {
            p++
            if (p < len && src[p] in '0'..'9') return -1
        } else if (first in '1'..'9') {
            p++
            while (p < len && src[p] in '0'..'9') p++
        } else {
            return -1
        }
        if (p < len && src[p] == '.') {
            p++
            if (p >= len || src[p] !in '0'..'9') return -1
            while (p < len && src[p] in '0'..'9') p++
        }
        if (p < len && (src[p] == 'e' || src[p] == 'E')) {
            p++
            if (p < len && (src[p] == '+' || src[p] == '-')) p++
            if (p >= len || src[p] !in '0'..'9') return -1
            while (p < len && src[p] in '0'..'9') p++
        }
        return p
    }

    private fun matchLiteral(lit: String): Boolean {
        if (pos + lit.length > len) return false
        for (k in 0 until lit.length) {
            if (src[pos + k] != lit[k]) return false
        }
        pos += lit.length
        return true
    }

    private fun readJsonValue(depth: Int): Any? {
        if (depth > 64 || pos >= len) return PARSE_ERROR
        return when (src[pos]) {
            '"' -> readString() ?: PARSE_ERROR
            '-',
            in '0'..'9' -> readNumberValue()
            't' -> if (matchLiteral("true")) true else PARSE_ERROR
            'f' -> if (matchLiteral("false")) false else PARSE_ERROR
            'n' -> if (matchLiteral("null")) null else PARSE_ERROR
            '[' -> readGenericArray(depth + 1)
            '{' -> readGenericObject(depth + 1)
            else -> PARSE_ERROR
        }
    }

    private fun readGenericArray(depth: Int): Any {
        pos++ // '['
        skipWs()
        val arr = JSONArray()
        if (peek() == ']') {
            pos++
            return arr
        }
        while (true) {
            val v = readJsonValue(depth)
            if (v === PARSE_ERROR) return PARSE_ERROR
            arr.put(v ?: JSONObject.NULL)
            skipWs()
            when (peek()) {
                ',' -> {
                    pos++
                    skipWs()
                }
                ']' -> {
                    pos++
                    return arr
                }
                else -> return PARSE_ERROR
            }
        }
    }

    private fun readGenericObject(depth: Int): Any {
        pos++ // '{'
        skipWs()
        val obj = JSONObject()
        if (peek() == '}') {
            pos++
            return obj
        }
        while (true) {
            val key = readString() ?: return PARSE_ERROR
            skipWs()
            if (!consume(':')) return PARSE_ERROR
            skipWs()
            val v = readJsonValue(depth)
            if (v === PARSE_ERROR) return PARSE_ERROR
            obj.put(key, v ?: JSONObject.NULL)
            skipWs()
            when (peek()) {
                ',' -> {
                    pos++
                    skipWs()
                }
                '}' -> {
                    pos++
                    return obj
                }
                else -> return PARSE_ERROR
            }
        }
    }

    private fun skipString(): Boolean {
        if (pos >= len || src[pos] != '"') return false
        pos++
        while (pos < len) {
            when (src[pos++]) {
                '"' -> return true
                '\\' -> {
                    if (pos >= len) return false
                    when (src[pos++]) {
                        '"',
                        '\\',
                        '/',
                        'b',
                        'f',
                        'n',
                        'r',
                        't' -> Unit
                        'u' -> {
                            if (pos + 4 > len || hex4(pos) < 0) return false
                            pos += 4
                        }
                        else -> return false
                    }
                }
            }
        }
        return false
    }

    private fun skipValue(depth: Int): Boolean {
        if (depth > 64 || pos >= len) return false
        when (src[pos]) {
            '"' -> return skipString()
            '-',
            in '0'..'9' -> {
                val end = scanNumberEnd(pos)
                if (end < 0) return false
                pos = end
                return true
            }
            't' -> return matchLiteral("true")
            'f' -> return matchLiteral("false")
            'n' -> return matchLiteral("null")
            '[' -> {
                pos++
                skipWs()
                if (peek() == ']') {
                    pos++
                    return true
                }
                while (true) {
                    if (!skipValue(depth + 1)) return false
                    skipWs()
                    when (peek()) {
                        ',' -> {
                            pos++
                            skipWs()
                        }
                        ']' -> {
                            pos++
                            return true
                        }
                        else -> return false
                    }
                }
            }
            '{' -> {
                pos++
                skipWs()
                if (peek() == '}') {
                    pos++
                    return true
                }
                while (true) {
                    if (!skipString()) return false
                    skipWs()
                    if (!consume(':')) return false
                    skipWs()
                    if (!skipValue(depth + 1)) return false
                    skipWs()
                    when (peek()) {
                        ',' -> {
                            pos++
                            skipWs()
                        }
                        '}' -> {
                            pos++
                            return true
                        }
                        else -> return false
                    }
                }
            }
            else -> return false
        }
    }
}

internal object PlaceFiles {
    fun parseIndex(json: String): PlaceIndex {
        val o = JSONObject(json)
        val cats =
            o.getJSONArray("cats").let { a ->
                (0 until a.length()).map { i ->
                    val c = a.getJSONArray(i)
                    PlaceCategory(c.getString(0), c.getString(1), c.getInt(2), c.getString(3))
                }
            }
        val tiles =
            o.getJSONArray("tiles").let { a ->
                (0 until a.length()).map { i ->
                    val t = a.getJSONArray(i)
                    PlaceTile(
                        t.getString(0),
                        GeoBox(t.getDouble(1), t.getDouble(2), t.getDouble(3), t.getDouble(4)),
                        t.getInt(5),
                    )
                }
            }
        val sources = o.getJSONArray("sources").let { a -> (0 until a.length()).map { a.getString(it) } }
        return PlaceIndex(o.getString("version"), o.optString("about"), sources, cats, tiles)
    }

    /**
     * The rows of a tile file (src/map-places-file.ts rowsOfTile): positions as steps in millionths of a degree, the
     * categories as runs, the names, and per detail field the rows that have it. Null when the file is of another build
     * than the index (its categories would point into other tables) or does not add up.
     */
    fun rowsOfTile(json: String, version: String): List<PlaceRow>? =
        TileJsonParser(json).parse(version, buildIndex = false)?.rows

    /** Parses a tile file and builds its compact per-tile [CoordIndex] in a single pass. */
    internal fun parseTile(json: String, version: String): CachedTile? =
        TileJsonParser(json).parse(version, buildIndex = true)
}

/** A place of a tile, with the category it has in the index. */
internal class LocatedPlace(val row: PlaceRow, val category: PlaceCategory)

/** Flat, allocation-free tile bounding-box lookup built once off-thread when the index loads. */
private class TileLookup(tiles: List<PlaceTile>) {
    val sorted: Boolean = tiles.size > 32
    val keys: Array<String>
    val west: DoubleArray
    val east: DoubleArray
    val south: DoubleArray
    val north: DoubleArray
    val prefixMaxEast: DoubleArray

    init {
        val ordered = if (sorted) tiles.sortedBy { it.box.west } else tiles
        val n = ordered.size
        keys = Array(n) { ordered[it].key }
        west = DoubleArray(n) { ordered[it].box.west }
        east = DoubleArray(n) { ordered[it].box.east }
        south = DoubleArray(n) { ordered[it].box.south }
        north = DoubleArray(n) { ordered[it].box.north }
        prefixMaxEast = DoubleArray(n)
        var maxE = Double.NEGATIVE_INFINITY
        for (i in 0 until n) {
            val e = east[i]
            if (e > maxE) maxE = e
            prefixMaxEast[i] = maxE
        }
    }

    /** Largest index i with `west[i] <= maxLon`, or -1 if none (valid when [sorted] is true). */
    fun upperBound(maxLon: Double): Int {
        var lo = 0
        var hi = west.size - 1
        var ans = -1
        while (lo <= hi) {
            val mid = (lo + hi) ushr 1
            if (west[mid] <= maxLon) {
                ans = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return ans
    }
}

private class LoadedIndex(
    val index: PlaceIndex,
    val tileLookup: TileLookup,
)

private const val SCORE_GROUP_ONLY = 0
private const val SCORE_LABEL_MATCH = 1
private const val SCORE_NAME_IGNORE_CASE = 2
private const val SCORE_EXACT_NAME = 3

private fun nameMatchScore(row: PlaceRow, cat: PlaceCategory, expectedName: String): Int {
    val rowName = row.name
    if (rowName != null) {
        if (rowName == expectedName) return SCORE_EXACT_NAME
        if (rowName.equals(expectedName, ignoreCase = true)) return SCORE_NAME_IGNORE_CASE
        return SCORE_GROUP_ONLY
    }
    return if (cat.label.equals(expectedName, ignoreCase = true)) SCORE_LABEL_MATCH else SCORE_GROUP_ONLY
}

/**
 * The offline places: the index of public/map-places/ and the tiles read as they are asked for, the last few kept.
 *
 * Safe from any thread, and a read never waits for another read: the index and each tile are loaded under their own
 * lock (a tile being parsed for the map's pins holds up only a caller that wants that very tile), and what is already
 * loaded is answered without any lock ([cachedIndex], [cachedPlaceAt]) so a card can be drawn in the frame of the tap.
 * Its file reads belong on a background dispatcher.
 */
internal class PlaceStore(private val assets: AssetSource, private val keep: Int = 24) {
    @Volatile private var loaded: LoadedIndex? = null
    @Volatile private var failed = false
    private val indexLock = Any()

    private val cache = ConcurrentHashMap<String, CachedTile>()
    private val tileLocks = ConcurrentHashMap<String, Any>()
    private val recent = ArrayDeque<String>() // oldest first; guarded by itself, never held while a file is read

    fun index(): PlaceIndex? {
        loaded?.let {
            return it.index
        }
        if (failed) return null
        return synchronized(indexLock) {
            loaded?.index
                ?: if (failed) null
                else {
                    runCatching { PlaceFiles.parseIndex(assets.text("public/map-places/index.json")) }
                        .onFailure { failed = true }
                        .getOrNull()
                        ?.also { parsed -> loaded = LoadedIndex(parsed, TileLookup(parsed.tiles)) }
                }
        }
    }

    /** The index if it is loaded already; never reads a file and never waits. */
    fun cachedIndex(): PlaceIndex? = loaded?.index

    /** Marks a tile as used last, and keeps only the [keep] last used. */
    private fun touch(key: String) {
        synchronized(recent) {
            recent.remove(key)
            recent.addLast(key)
            while (recent.size > keep) cache.remove(recent.removeFirst())
        }
    }

    /** Evicts oldest cached place tiles down to [maxKeep] (0 clears all tiles while keeping the tiny index). */
    fun trimCache(maxKeep: Int = 0) {
        val target = maxKeep.coerceAtLeast(0)
        synchronized(recent) {
            while (recent.size > target) cache.remove(recent.removeFirst())
            if (target == 0) cache.clear()
        }
    }

    private fun tileEntry(key: String): CachedTile? {
        cache[key]?.let {
            touch(key)
            return it
        }
        val idx = index() ?: return null
        val entry =
            synchronized(tileLocks.computeIfAbsent(key) { Any() }) {
                // (another caller may have read it while this one waited)
                cache[key]
                    ?: runCatching { PlaceFiles.parseTile(assets.text("public/map-places/$key.c.json"), idx.version) }
                        .getOrNull()
                        ?.also { cache[key] = it }
            } ?: return null
        touch(key)
        return entry
    }

    fun tile(key: String): List<PlaceRow>? = tileEntry(key)?.rows

    /** A tile if it is in memory; never reads a file and never waits. */
    fun cachedTile(key: String): List<PlaceRow>? = cache[key]?.rows

    /** The tiles that touch the box, the ones nearest its middle first. */
    fun tilesIn(box: GeoBox): List<PlaceTile> {
        val idx = index() ?: return emptyList()
        val cx = box.centerLon
        val cy = box.centerLat
        fun away(t: PlaceTile) =
            hypot(maxOf(t.box.west - cx, 0.0, cx - t.box.east), maxOf(t.box.south - cy, 0.0, cy - t.box.north))
        return idx.tiles.filter { it.box.intersects(box) }.sortedBy(::away)
    }

    /** Every place inside the box of the tiles that touch it. */
    fun placesIn(box: GeoBox, maxTiles: Int = 12): List<LocatedPlace> {
        val idx = index() ?: return emptyList()
        val out = ArrayList<LocatedPlace>()
        for (tile in tilesIn(box).take(maxTiles)) {
            val rows = tile(tile.key) ?: continue
            for (row in rows) {
                if (box.contains(row.lon, row.lat))
                    out += LocatedPlace(row, idx.cats.getOrNull(row.category) ?: continue)
            }
        }
        return out
    }

    /**
     * The place at a point (the one a pin was made from), or null.
     *
     * When [group] is non-null, only rows belonging to that category group can match (wrong group fails and returns
     * null). When [expectedName] is non-blank, co-located rows in the matching group are disambiguated by name (or
     * category label for unnamed places), falling back to a group-matching row at the same coordinate if no name
     * matches.
     */
    fun placeAt(
        lon: Double,
        lat: Double,
        group: String? = null,
        expectedName: String? = null,
    ): LocatedPlace? = find(lon, lat, group, expectedName, load = true)

    /**
     * The same as [placeAt] for what is in memory only: a pin comes from a tile the map has read, so this is nearly
     * always the answer, and it costs an O(1) lock-free lookup, not a file. Null when the tile is not loaded (then
     * [placeAt] on a background thread).
     */
    fun cachedPlaceAt(
        lon: Double,
        lat: Double,
        group: String? = null,
        expectedName: String? = null,
    ): LocatedPlace? = find(lon, lat, group, expectedName, load = false)

    private fun find(
        lon: Double,
        lat: Double,
        group: String?,
        expectedName: String?,
        load: Boolean,
    ): LocatedPlace? {
        if (!lon.isFinite() || !lat.isFinite()) return null
        if (load && loaded == null) index()
        val state = loaded ?: return null

        val qLonLong = Math.round(lon * 1e6)
        val qLatLong = Math.round(lat * 1e6)
        val canIndex =
            qLonLong >= Int.MIN_VALUE + 1L &&
                qLonLong <= Int.MAX_VALUE - 1L &&
                qLatLong >= Int.MIN_VALUE + 1L &&
                qLatLong <= Int.MAX_VALUE - 1L
        val qLon = qLonLong.toInt()
        val qLat = qLatLong.toInt()
        val dx = lon - qLon * 1e-6
        val dy = lat - qLat * 1e-6
        val lonLo = if (dx < -3.9e-7) qLon - 1 else qLon
        val lonHi = if (dx > 3.9e-7) qLon + 1 else qLon
        val latLo = if (dy < -3.9e-7) qLat - 1 else qLat
        val latHi = if (dy > 3.9e-7) qLat + 1 else qLat

        val minLon = lon - 1e-6
        val maxLon = lon + 1e-6
        val minLat = lat - 1e-6
        val maxLat = lat + 1e-6
        val targetName = expectedName?.trim()?.takeIf { it.isNotEmpty() }
        val cats = state.index.cats
        val lookup = state.tileLookup

        var bestRow: PlaceRow? = null
        var bestCat: PlaceCategory? = null
        var bestScore = -1

        val tileCount = lookup.keys.size
        var tileIdx = if (lookup.sorted) lookup.upperBound(maxLon) else 0
        val step = if (lookup.sorted) -1 else 1
        while (tileIdx >= 0 && tileIdx < tileCount) {
            if (lookup.sorted && lookup.prefixMaxEast[tileIdx] < minLon) break
            if (
                lookup.west[tileIdx] <= maxLon &&
                    lookup.east[tileIdx] >= minLon &&
                    lookup.south[tileIdx] <= maxLat &&
                    lookup.north[tileIdx] >= minLat
            ) {
                val key = lookup.keys[tileIdx]
                val entry = if (load) tileEntry(key) else cache[key]
                if (entry != null) {
                    val rows = entry.rows
                    val coordIndex = entry.index
                    if (coordIndex != null && canIndex) {
                        var x = lonLo
                        while (x <= lonHi) {
                            var y = latLo
                            while (y <= latHi) {
                                var rowIdx = coordIndex.firstRow(packCoord(x, y))
                                while (rowIdx >= 0) {
                                    val row = rows[rowIdx]
                                    if (abs(row.lon - lon) < 6e-7 && abs(row.lat - lat) < 6e-7) {
                                        val cat = cats.getOrNull(row.category)
                                        if (cat != null && (group == null || cat.group == group)) {
                                            if (targetName == null) return LocatedPlace(row, cat)
                                            val score = nameMatchScore(row, cat, targetName)
                                            if (score > bestScore) {
                                                bestScore = score
                                                bestRow = row
                                                bestCat = cat
                                                if (score == SCORE_EXACT_NAME) return LocatedPlace(row, cat)
                                            }
                                        }
                                    }
                                    rowIdx = coordIndex.nextRow(rowIdx)
                                }
                                y++
                            }
                            x++
                        }
                    } else {
                        for (i in 0 until rows.size) {
                            val row = rows[i]
                            if (abs(row.lon - lon) < 6e-7 && abs(row.lat - lat) < 6e-7) {
                                val cat = cats.getOrNull(row.category)
                                if (cat != null && (group == null || cat.group == group)) {
                                    if (targetName == null) return LocatedPlace(row, cat)
                                    val score = nameMatchScore(row, cat, targetName)
                                    if (score > bestScore) {
                                        bestScore = score
                                        bestRow = row
                                        bestCat = cat
                                        if (score == SCORE_EXACT_NAME) return LocatedPlace(row, cat)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            tileIdx += step
        }
        return if (bestRow != null && bestCat != null) LocatedPlace(bestRow, bestCat) else null
    }

    fun sourceOf(row: PlaceRow): String {
        val idx = loaded?.index ?: index() ?: return ""
        val s = (row.details?.get("s") as? Number)?.toInt() ?: 0
        return idx.sources.getOrNull(s) ?: idx.sources.firstOrNull().orEmpty()
    }
}

/** An optional JSONArray as strings. */
internal fun JSONArray.stringList(): List<String> = (0 until length()).map { getString(it) }
