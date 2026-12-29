package app.omniroute.santiago.map

import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import java.text.Normalizer
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
import kotlin.coroutines.coroutineContext
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

private val modeWords =
    mapOf(
        "tram" to Mode.MODE_TRAM,
        "tramway" to Mode.MODE_TRAM,
        "strassenbahn" to Mode.MODE_TRAM,
        "trambahn" to Mode.MODE_TRAM,
        "bus" to Mode.MODE_BUS,
        "autobus" to Mode.MODE_BUS,
        "postauto" to Mode.MODE_BUS,
        "car" to Mode.MODE_BUS,
        "postbus" to Mode.MODE_BUS,
        "train" to Mode.MODE_RAIL,
        "zug" to Mode.MODE_RAIL,
        "s-bahn" to Mode.MODE_RAIL,
        "sbahn" to Mode.MODE_RAIL,
        "bahn" to Mode.MODE_RAIL,
        "treno" to Mode.MODE_RAIL,
        "boat" to Mode.MODE_BOAT,
        "ship" to Mode.MODE_BOAT,
        "schiff" to Mode.MODE_BOAT,
        "bateau" to Mode.MODE_BOAT,
        "battello" to Mode.MODE_BOAT,
    )
private val lineWords = setOf("line", "linie", "ligne", "linea", "nr", "no", "number", "nummer")
private val numberOnlyCategories = setOf("", "b", "t", "bus", "tram", "nfb", "nft")
private val lineInput = Regex("""^(?:([a-z-]+)\.?\s+)?([a-z]{0,4})\s*-?\s*(\d{1,4}[a-z]?)$""")
private val gluedInput = Regex("""^([a-z-]{3,})(\d{1,4}[a-z]?)$""")
private val marks = Regex("""\p{Mn}+""")
private val leadingZeroes = Regex("""^0+(?=\d)""")

internal data class VehicleLineQuery(val mode: Mode?, val category: String, val number: String) {
    fun matches(line: Line): Boolean {
        val kind =
            when (line.mode) {
                Mode.MODE_METRO -> Mode.MODE_TRAM
                Mode.MODE_ON_DEMAND -> Mode.MODE_BUS
                else -> line.mode
            }
        if (mode != null && mode != kind) return false
        val cat = line.category.plainLine()
        val name = line.name.plainLine()
        val num = name.removePrefix(cat).ifBlank { name }.replace(leadingZeroes, "")
        if (category.isEmpty()) return num == number && (name == number || cat in numberOnlyCategories || mode != null)
        return (cat == category && num == number) || name == category + number
    }
}

/** Run this locally before any request. A bare postcode and a street with a house number are places. */
internal fun vehicleLineQuery(input: String): VehicleLineQuery? {
    if (input.isBlank() || input.length > 48) return null
    val value =
        Normalizer.normalize(input.trim().lowercase(), Normalizer.Form.NFD).replace(marks, "").replace("ß", "ss")
    val m = lineInput.matchEntire(value)
    val (word, category, digits) =
        if (m != null) {
            Triple(m.groupValues[1], m.groupValues[2], m.groupValues[3])
        } else {
            val joined = gluedInput.matchEntire(value) ?: return null
            val prefix = joined.groupValues[1]
            if (prefix !in modeWords && prefix !in lineWords) return null
            Triple(prefix, "", joined.groupValues[2])
        }
    var mode = modeWords[word]
    var cat = category
    if (word.isNotEmpty() && mode == null && word !in lineWords) {
        if (cat.isNotEmpty() || word.length > 4 || '-' in word) return null
        cat = word
    }
    if (word.isEmpty() && (cat in modeWords || cat in lineWords)) {
        mode = modeWords[cat]
        cat = ""
    }
    val letter =
        when (cat) {
            "t" -> Mode.MODE_TRAM
            "b" -> Mode.MODE_BUS
            else -> null
        }
    if (letter != null && (mode == null || mode == letter)) {
        mode = letter
        cat = ""
    }
    if (cat.isEmpty() && mode == null && digits.length > 3) return null
    return VehicleLineQuery(mode, cat, digits.replace(leadingZeroes, ""))
}

internal data class NearbyLine(
    val line: Line,
    val vehicles: List<Vehicle>,
    val headsigns: List<String>,
    val metres: Int,
)

internal fun nearbyLines(query: VehicleLineQuery, vehicles: List<Vehicle>, center: Coord): List<NearbyLine> {
    val groups = linkedMapOf<String, MutableList<VehicleDistance>>()
    for (v in vehicles) {
        val at = v.location ?: continue
        if (v.tripId.isBlank() || !v.hasLine() || !query.matches(v.line)) continue
        groups.getOrPut(v.line.explorerKey, ::mutableListOf).add(VehicleDistance(v, metres(center, at)))
    }
    return groups.values
        .sortedBy { group -> group.minOf { it.distance } }
        .take(4)
        .map { group ->
            val sorted = group.sortedBy { it.distance }.distinctBy { it.vehicle.key }
            val peers = sorted.map { it.vehicle }
            val signs =
                peers
                    .asSequence()
                    .map { it.headsign }
                    .filter { it.isNotBlank() }
                    .groupingBy { it }
                    .eachCount()
                    .entries
                    .sortedByDescending { it.value }
                    .take(2)
                    .map { it.key }
            NearbyLine(peers.first().line, peers, signs, sorted.first().distance.roundToInt())
        }
}

/** Use the same rounded 9 km and 45 km search windows as the web search. */
internal fun lineSearchBox(point: Coord, regional: Boolean = false): BBox {
    val dx = if (regional) 30 else 6
    val dy = if (regional) 20 else 4
    val x = (point.lon * 100).roundToInt()
    val y = (point.lat * 100).roundToInt()
    return BBox.newBuilder()
        .setSouthWest(coord((y - dy) / 100.0, (x - dx) / 100.0))
        .setNorthEast(coord((y + dy) / 100.0, (x + dx) / 100.0))
        .build()
}

internal data class VehicleLineResult(val rows: List<NearbyLine>, val box: BBox, val engineTime: Int)

/** Session-local cache, shared by successive queries while a search field stays open. */
internal class VehicleLineLookup(
    private val now: () -> Long = EngineClock::elapsedMs,
    private val request: suspend (BBox) -> VehiclesResponse,
) {
    private data class Entry(val received: Long, val response: VehiclesResponse)

    private val answers = LinkedHashMap<BBox, Entry>(4, 0.75f, true)

    suspend fun find(query: VehicleLineQuery, center: Coord): VehicleLineResult {
        val town = search(query, center, lineSearchBox(center))
        if (town.rows.isNotEmpty()) return town
        return search(query, center, lineSearchBox(center, regional = true))
    }

    private suspend fun search(query: VehicleLineQuery, center: Coord, box: BBox): VehicleLineResult {
        val received = now()
        val cached = answers[box]?.takeIf { received - it.received in 0L until 20_000L }
        val answer = cached?.response ?: request(box)
        coroutineContext.ensureActive()
        val (matches, cacheable) =
            withContext(Dispatchers.Default) {
                nearbyLines(query, answer.vehiclesList, center) to (answer.serializedSize <= 1_500_000)
            }
        if (cached == null && cacheable) {
            answers[box] = Entry(now(), answer)
            while (answers.size > 4) answers.remove(answers.keys.first())
        }
        return VehicleLineResult(matches, box, answer.t)
    }
}
