package app.omniroute.santiago.map

import android.content.Context
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.kante.stationIdOf
import app.omniroute.santiago.kante.uicOf
import app.omniroute.santiago.openPublic
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.Normalizer
import java.util.PriorityQueue
import java.util.zip.GZIPInputStream
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sqrt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** The board is station-wide; the nearest of the station's platforms determines its distance. */
suspend fun nearestStops(context: Context, center: Coord, limit: Int = 8): List<Place> =
    withContext(Dispatchers.Default) { platformIndex(context)?.stops("", center, limit).orEmpty() }

/** Offline fallback when Kante cannot answer Search. Station names and UIC numbers come from ATLAS. */
suspend fun findStops(
    context: Context,
    query: String,
    center: Coord? = null,
    limit: Int = 10,
): List<Place> =
    withContext(Dispatchers.Default) {
        platformIndex(context)?.stops(query, center, limit).orEmpty()
    }

/** Accept a widget's UIC number or a Kante station id. */
suspend fun lookupStop(context: Context, stationId: String): Place? =
    withContext(Dispatchers.Default) { platformIndex(context)?.stop(stationId) }

@Volatile private var cached: Platforms? = null
private val indexLock = Any()

/** Releases the 52k-edge offline stop index under background memory pressure; reloads on next Search/Nearby. */
internal fun clearPlatformIndex() {
    synchronized(indexLock) { cached = null }
}

internal suspend fun platformIndex(context: Context): Platforms? {
    cached?.let {
        return it
    }
    return withContext(Dispatchers.IO) {
        synchronized(indexLock) {
            cached?.let {
                return@synchronized it
            }
            val assets = context.applicationContext.assets
            try {
                val pack =
                    openPublic({ assets.open(it) }, { assets.list(it) }, ::platformPack) ?: return@synchronized null
                GZIPInputStream(pack).use {
                    Platforms.decode(it.readBytes()).also { parsed -> cached = parsed }
                }
            } catch (_: IOException) {
                null
            } catch (_: IllegalArgumentException) {
                null
            } catch (_: org.json.JSONException) {
                null
            }
        }
    }
}

internal fun platformPack(names: List<String>): String? = names.singleOrNull {
    it.startsWith("platforms-") && it.endsWith(".bin")
}

private val marks = Regex("\\p{M}+")
private val separators = Regex("[^\\p{L}\\p{N}]+")

private fun normalize(value: String): String =
    Normalizer.normalize(value.lowercase(), Normalizer.Form.NFD).replace(marks, "").replace(separators, " ").trim()

/**
 * Reader for the web build's PLF2 file (apps/web/src/platform-pack.ts). Keep dense columns for the 52,000 edges.
 * Materialise protobuf objects for the few results that leave this class only.
 */
internal class Platforms
private constructor(
    private val names: List<String>,
    private val ids: IntArray,
    private val modes: ByteArray,
    private val first: IntArray,
    private val lng: IntArray,
    private val lat: IntArray,
    private val refs: ByteArray,
    private val refNames: List<String>,
    private val bearings: ShortArray,
    private val levels: Map<Int, Float>,
    val details: PlatformDetails,
) {
    private val searchable by lazy { names.map(::normalize) }
    val size
        get() = ids.size

    val edgeCount
        get() = lng.size

    private data class Match(val stop: Int, val edge: Int, val rank: Int, val distance2: Double)

    fun stops(query: String, center: Coord?, limit: Int): List<Place> {
        if (limit <= 0) return emptyList()
        val q = normalize(query)
        if (q.isEmpty() && (center == null || query.isNotBlank())) return emptyList()
        val uic = q.toIntOrNull()
        val keyNames = if (q.isEmpty() || uic != null) null else searchable
        val kx = if (center == null) 1.0 else cos(Math.toRadians(center.lat))
        val x = (center?.lon ?: 0.0) * 100000
        val y = (center?.lat ?: 0.0) * 100000
        val ordering = compareBy<Match>({ it.rank }, { it.distance2 }, { it.stop })
        val best = PriorityQueue(ordering.reversed())
        for (i in ids.indices) {
            val rank =
                when {
                    q.isEmpty() || ids[i] == uic || keyNames?.get(i) == q -> 0
                    keyNames == null -> continue
                    keyNames[i].startsWith(q) -> 1
                    keyNames[i].contains(q) -> 2
                    else -> continue
                }
            var distance = Double.POSITIVE_INFINITY
            var nearest = first[i]
            if (center != null) {
                for (edge in first[i] until first[i + 1]) {
                    val dx = (lng[edge] - x) * kx
                    val dy = lat[edge] - y
                    val d = dx * dx + dy * dy
                    if (d < distance) {
                        nearest = edge
                        distance = d
                    }
                }
            }
            if (best.size == limit) {
                val worst = best.peek()!!
                if (rank > worst.rank || (rank == worst.rank && distance >= worst.distance2)) continue
                best.remove()
            }
            best.add(Match(i, nearest, rank, distance))
        }
        return best.sortedWith(ordering).map { match ->
            val distance = if (center == null) null else (sqrt(match.distance2) * 1.11195).roundToInt()
            place(match.stop, match.edge, distance)
        }
    }

    fun edges(id: String): IntRange {
        val key = id.trim().replaceFirst("st:ch:1:sloid:", "st:Parentch:1:sloid:")
        val uic = (uicOf(key) ?: key).toIntOrNull() ?: return IntRange.EMPTY
        val index = ids.binarySearch(uic)
        return if (index >= 0) first[index] until first[index + 1] else IntRange.EMPTY
    }

    /**
     * Each stop's name, and longitude and latitude of its first edge. [stopAt] knows them by their place in this order.
     */
    fun eachStop(add: (String, Double, Double) -> Unit) {
        for (i in ids.indices) add(names[i], lng[first[i]] / 100000.0, lat[first[i]] / 100000.0)
    }

    fun stopAt(index: Int, distance: Int? = null): Place = place(index, first[index], distance)

    fun stop(id: String): Place? = edges(id).firstOrNull()?.let { at(it) }

    /** Centre used only to choose model files near the viewport. Models carry their own origin. */
    fun railCenter(uic: String): Coord? {
        val edges = edges(uic)
        if (edges.isEmpty() || modes[first.binarySearch(edges.first)].toInt() != 0) return null
        val x = edges.sumOf { lng[it].toDouble() }
        val y = edges.sumOf { lat[it].toDouble() }
        val scale = 100000.0 * edges.count()
        return coord(y / scale, x / scale)
    }

    private fun place(stop: Int, edge: Int, distance: Int? = null): Place =
        Place.newBuilder()
            .setName(names[stop])
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .setIcon("station")
            .addModes(modeTable[modes[stop].toInt()])
            .setId(requireNotNull(stationIdOf((timetableIds[ids[stop]] ?: ids[stop]).toString())))
            .setPos(coord(lat[edge] / 100000.0, lng[edge] / 100000.0))
            .apply { if (distance != null) setDistM(distance) }
            .build()

    fun ref(edge: Int) = refNames[refs[edge].toInt() and 255]

    fun bearing(edge: Int): Int? = bearings.getOrNull(edge)?.toInt()?.takeIf { it in 0..359 }

    fun level(edge: Int): Float? = levels[edge]

    fun at(edge: Int): Place? {
        if (edge !in lng.indices) return null
        val hit = first.binarySearch(edge)
        val stop = if (hit < 0) -hit - 2 else hit
        return place(stop, edge)
    }

    /** A viewport scan touches only the two primitive arrays. Invoked off the UI thread on camera idle. */
    fun visible(box: BBox, add: (Int, Double, Double, String) -> Unit) {
        val west = box.southWest.lon * 100000
        val east = box.northEast.lon * 100000
        val south = box.southWest.lat * 100000
        val north = box.northEast.lat * 100000
        for (edge in lng.indices) {
            if (lng[edge] < west || lng[edge] > east || lat[edge] < south || lat[edge] > north) continue
            add(edge, lng[edge] / 100000.0, lat[edge] / 100000.0, ref(edge))
        }
    }

    companion object {
        /** The timetable has the SZU platforms under Zürich HB and knows no station of their own number. */
        private val timetableIds = mapOf(8503088 to 8503000)
        private val modeTable =
            listOf(Mode.MODE_RAIL, Mode.MODE_TRAM, Mode.MODE_BUS, Mode.MODE_BOAT, Mode.MODE_CABLEWAY)

        fun decode(data: ByteArray): Platforms {
            require(data.size >= 8 && String(data, 0, 4, Charsets.US_ASCII) == "PLF2")
            val size = ByteBuffer.wrap(data, 4, 4).order(ByteOrder.LITTLE_ENDIAN).int
            require(size in 1..(data.size - 8))
            val header = JSONObject(String(data, 8, size, Charsets.UTF_8))
            var offset = 8 + size
            val sizes = header.getJSONArray("sizes")
            require(sizes.length() == 8)
            val columns =
                List(8) { index ->
                    val length = sizes.getInt(index)
                    require(length in 0..(data.size - offset))
                    ByteBuffer.wrap(data, offset, length).slice().also { offset += length }
                }
            require(offset == data.size)
            val names = Charsets.UTF_8.decode(columns[0]).toString().split('\n')
            val n = names.size
            val refNames =
                header.getJSONArray("refs").let { array ->
                    List(array.length()) { array.getString(it) }
                }
            require(columns[2].remaining() == n)
            val modes = ByteArray(n).also { columns[2].get(it) }
            require(modes.all { it.toInt() in modeTable.indices })
            var id = 0
            val ids =
                IntArray(n) {
                    id += columns[1].varint().also { require(it > 0) }
                    require(id in 8500001..8599999)
                    id
                }
            val edges = columns[5].remaining()
            val first = IntArray(n + 1)
            for (i in 0 until n) {
                val count = columns[3].varint()
                require(count in 1..(edges - first[i]))
                first[i + 1] = first[i] + count
            }
            require(first[n] == edges)
            val refs = ByteArray(edges).also { columns[5].get(it) }
            require(refs.all { (it.toInt() and 255) in refNames.indices })
            // Which bearings are surveyed: only the website asks.
            require(columns[7].remaining() == edges)
            repeat(edges) { require(columns[7].get() in 0..1) }
            val lng = IntArray(edges)
            val lat = IntArray(edges)
            val bearings = ShortArray(edges)
            val levels = mutableMapOf<Int, Float>()
            header.optJSONArray("levels")?.let { floor ->
                for (i in 0 until floor.length()) {
                    val entry = floor.getJSONArray(i)
                    val edge = entry.getInt(0)
                    require(edge in lng.indices)
                    levels[edge] = entry.getDouble(1).toFloat()
                }
            }
            var x = 0
            var y = 0
            for (stop in 0 until n) {
                for (edge in first[stop] until first[stop + 1]) {
                    x += columns[4].delta()
                    y += columns[4].delta()
                    require(x in -18000000..18000000 && y in -9000000..9000000)
                    lng[edge] = x
                    lat[edge] = y
                    bearings[edge] = (columns[6].varint() - 1).toShort()
                }
                x = lng[first[stop]]
                y = lat[first[stop]]
            }
            require(columns.none { it.hasRemaining() })
            return Platforms(
                names,
                ids,
                modes,
                first,
                lng,
                lat,
                refs,
                refNames,
                bearings,
                levels,
                PlatformDetails.read(header),
            )
        }

        private fun ByteBuffer.delta(): Int = varint().let { (it ushr 1) xor -(it and 1) }

        private fun ByteBuffer.varint(): Int {
            var value = 0
            for (shift in 0..28 step 7) {
                require(hasRemaining())
                val b = get().toInt() and 255
                require(shift < 28 || b <= 7)
                value = value or ((b and 127) shl shift)
                if (b < 128) return value
            }
            throw IllegalArgumentException("Invalid platform number")
        }
    }
}
