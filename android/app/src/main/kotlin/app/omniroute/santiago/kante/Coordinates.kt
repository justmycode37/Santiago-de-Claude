package app.omniroute.santiago.kante

import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceRef
import kotlin.math.roundToInt

private const val E7 = 10_000_000.0
const val HOP_PRECISION = 5

val Coord.lat: Double get() = latE7 / E7
val Coord.lon: Double get() = lonE7 / E7

/** Same coverage rectangle as CH_BOUNDS in map-start.ts. Includes the cross-border approaches. */
internal fun withinSwissMap(lat: Double, lon: Double): Boolean =
    lon in 5.7..10.7 && lat in 45.6..48.0

fun coord(lat: Double, lon: Double): Coord = Coord.newBuilder()
    .setLatE7((lat * E7).roundToInt())
    .setLonE7((lon * E7).roundToInt())
    .build()

/**
 * Destination stations route to the station itself, not the nearest building entrance. Other search IDs
 * change when the index is rebuilt, so route to the saved coordinates when possible. A place
 * can be locally renamed (Home, Work, etc.) and we never need to send that name to Kante.
 */
fun Place.asRef(): PlaceRef {
    val ref = PlaceRef.newBuilder()
    if (id.startsWith("st:") || (!hasPos() && id.isNotEmpty())) ref.setId(id)
    if (hasPos()) ref.setPos(pos)
    return ref.build()
}

/**
 * A journey starting at a station includes the walk to the boarding platform. Kante interprets
 * a station id at the origin as already on the platform. Match engine-journey.ts request()
 * by sending the selected point alone when available. Keep the id in the UI and saved journey.
 */
internal fun Place.asOriginRef(): PlaceRef =
    if (hasPos()) PlaceRef.newBuilder().setPos(pos).build() else asRef()

private val swissStation = Regex("st:Parentch:1:sloid:([0-9]{1,5})")

fun uicOf(stationId: String): String? =
    swissStation.matchEntire(stationId)?.let { (8_500_000 + it.groupValues[1].toInt()).toString() }

fun stationIdOf(uic: String): String? =
    uic.toIntOrNull()?.takeIf { it in 8_500_001..8_599_999 }?.let { "st:Parentch:1:sloid:${it - 8_500_000}" }

/**
 * Kante's polylines are latitude first, precision 7 except for HopWay.path (5). Decode using
 * Long so a large longitude delta survives zig-zag decoding. A malformed line is omitted as
 * a whole instead of drawing a misleading route from its surviving prefix.
 */
fun decodePath(encoded: String, precision: Int = 7): List<Coord> {
    require(precision in 0..7)
    if (encoded.isEmpty()) return emptyList()
    var scale = 1L
    repeat(7 - precision) { scale *= 10 }
    var index = 0
    fun delta(): Long? {
        var value = 0L
        var shift = 0
        while (index < encoded.length && shift <= 30) {
            val part = encoded[index++].code - 63
            if (part !in 0..63) return null
            value = value or ((part.toLong() and 31) shl shift)
            if (part < 32) return ((value ushr 1) xor -(value and 1)) * scale
            shift += 5
        }
        return null
    }
    var lat = 0L
    var lon = 0L
    val points = ArrayList<Coord>()
    while (index < encoded.length) {
        lat += delta() ?: return emptyList()
        lon += delta() ?: return emptyList()
        if (lat !in -900_000_000L..900_000_000L || lon !in -1_800_000_000L..1_800_000_000L) return emptyList()
        points += Coord.newBuilder().setLatE7(lat.toInt()).setLonE7(lon.toInt()).build()
    }
    return points
}
