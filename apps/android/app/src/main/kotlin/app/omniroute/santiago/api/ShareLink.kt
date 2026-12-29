package app.omniroute.santiago.api

import android.net.Uri
import java.nio.charset.StandardCharsets
import java.util.Base64
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Place
import kante.v1.PlaceRef
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/** Compact place representation embedded inside a shared trip URL. */
@Serializable
data class SharedPlace(
    @SerialName("i") val id: String? = null,
    @SerialName("n") val name: String,
    @SerialName("y") val lat: Double? = null,
    @SerialName("x") val lon: Double? = null,
) {
    fun toPlaceRef(): PlaceRef = KanteRequests.placeRef(id = id, name = name, lat = lat, lon = lon)

    companion object {
        fun fromPlace(place: Place): SharedPlace =
            SharedPlace(
                id = place.id.takeIf { it.isNotBlank() },
                name = place.name,
                lat = if (place.hasPos()) place.pos.latE7 / 1e7 else null,
                lon = if (place.hasPos()) place.pos.lonE7 / 1e7 else null,
            )
    }
}

/**
 * Versioned compact share payload serialized as unpadded URL-safe Base64 in `#trip=` / `?trip=`.
 *
 * Wire format:
 * `{"v":1,"f":{"i","n","y","x"},"t":{...},"via":[...],"at":1767000000,"ab":false,"w":["IC8|8507000|1767000000|8503000"]}`
 */
@Serializable
data class SharedTrip(
    @SerialName("v") val version: Int = CURRENT_VERSION,
    @SerialName("f") val from: SharedPlace? = null,
    @SerialName("t") val to: SharedPlace,
    @SerialName("via") val via: List<SharedPlace> = emptyList(),
    @SerialName("at") val atEpochSec: Long? = null,
    @SerialName("ab") val arriveBy: Boolean = false,
    @SerialName("w") val wantedRides: List<String> = emptyList(),
) {
    /** Converts `w` entries (`Line|fromStation|dep|toStation`) to Kante's `Wanted.rides` string. */
    fun toKanteWantedRides(): String? {
        if (wantedRides.isEmpty()) return null
        val formatted = wantedRides.mapNotNull { entry ->
            val parts = entry.split('|')
            if (parts.size != 4) return@mapNotNull null
            val line = parts[0].trim().replace(" ", "")
            val fromStation = parts[1].trim()
            val dep = parts[2].trim()
            val toStation = parts[3].trim()
            if (line.isEmpty() || fromStation.isEmpty() || dep.isEmpty() || toStation.isEmpty()) {
                return@mapNotNull null
            }
            val fromId = if (fromStation.startsWith("st:")) fromStation else "st:$fromStation"
            val toId = if (toStation.startsWith("st:")) toStation else "st:$toStation"
            "$fromId|$dep|$toId|$line"
        }
        return formatted.takeIf { it.isNotEmpty() }?.joinToString(" ")
    }

    companion object {
        const val CURRENT_VERSION = 1
    }
}

/** Result of parsing an incoming URI, app shortcut, or shared text into a navigation action. */
sealed interface IncomingLink {
    data class Trip(val sharedTrip: SharedTrip) : IncomingLink

    data class Destination(val place: SharedPlace) : IncomingLink

    data class Board(val stationId: String?) : IncomingLink

    data class Shortcut(val target: String) : IncomingLink

    data class SearchQuery(val query: String) : IncomingLink

    data class Invalid(val reason: String) : IncomingLink
}

/** Encodes and decodes compact Santiago share links and deep links. */
object ShareLink {
    const val DEFAULT_BASE_URL = "https://justmycode37.github.io/Santiago-de-Claude/"
    private const val MAX_ENCODED_CHARS = 8_192
    private const val MAX_DECODED_BYTES = 16_384
    private const val MAX_VIA_COUNT = 8
    private const val MAX_WANTED_COUNT = 16
    private const val MAX_NAME_LENGTH = 200

    private val json = Json {
        encodeDefaults = true
        explicitNulls = false
        ignoreUnknownKeys = true
    }

    fun encodeToken(trip: SharedTrip): String {
        require(validate(trip)) { "Invalid shared trip payload." }
        val payload = json.encodeToString(trip).toByteArray(StandardCharsets.UTF_8)
        return Base64.getUrlEncoder().withoutPadding().encodeToString(payload)
    }

    fun encodeUrl(
        trip: SharedTrip,
        baseUrl: String = DEFAULT_BASE_URL,
    ): String {
        val base = baseUrl.substringBefore('#').substringBefore('?')
        return "$base#trip=${encodeToken(trip)}"
    }

    fun decodeToken(token: String): SharedTrip? {
        val trimmed = token.trim()
        if (trimmed.isEmpty() || trimmed.length > MAX_ENCODED_CHARS) return null
        if (trimmed.contains('=')) return null
        val bytes =
            try {
                Base64.getUrlDecoder().decode(trimmed)
            } catch (_: IllegalArgumentException) {
                return null
            }
        if (bytes.isEmpty() || bytes.size > MAX_DECODED_BYTES) return null
        val decoded =
            try {
                json.decodeFromString<SharedTrip>(String(bytes, StandardCharsets.UTF_8))
            } catch (_: Exception) {
                return null
            }
        return decoded.takeIf(::validate)
    }

    /** Creates a compact [SharedTrip] snapshot from a planned [Journey]. */
    fun fromJourney(
        journey: Journey,
        from: Place?,
        to: Place,
        via: List<Place> = emptyList(),
        arriveBy: Boolean = false,
    ): SharedTrip {
        val rides =
            journey.legsList.mapNotNull { leg ->
                if (leg.kindCase != Leg.KindCase.RIDE) return@mapNotNull null
                val ride = leg.ride
                val line = SwissFormat.displayLineName(ride.line).replace(" ", "")
                val fromId = ride.from.quay.stationId.ifBlank { ride.from.quay.id }
                val toId = ride.to.quay.stationId.ifBlank { ride.to.quay.id }
                val dep =
                    when {
                        ride.from.hasAimedDep() -> ride.from.aimedDep.toLong() and 0xFFFFFFFFL
                        ride.from.hasDep() -> ride.from.dep.toLong() and 0xFFFFFFFFL
                        else -> 0L
                    }
                if (line.isEmpty() || fromId.isEmpty() || toId.isEmpty() || dep <= 0L) {
                    return@mapNotNull null
                }
                "$line|$fromId|$dep|$toId"
            }
        val atEpoch =
            if (arriveBy) {
                journey.arr.toLong() and 0xFFFFFFFFL
            } else {
                journey.dep.toLong() and 0xFFFFFFFFL
            }
        return SharedTrip(
            version = SharedTrip.CURRENT_VERSION,
            from = from?.let(SharedPlace::fromPlace),
            to = SharedPlace.fromPlace(to),
            via = via.take(MAX_VIA_COUNT).map(SharedPlace::fromPlace),
            atEpochSec = atEpoch.takeIf { it > 0L },
            arriveBy = arriveBy,
            wantedRides = rides.take(MAX_WANTED_COUNT),
        )
    }

    /** Parses an `https://`, `santiago://`, or `geo:` URI string into an [IncomingLink]. */
    fun parseUri(uriString: String?): IncomingLink? {
        val raw = uriString?.trim().orEmpty()
        if (raw.isEmpty()) return null
        val uri =
            try {
                Uri.parse(raw)
            } catch (_: Exception) {
                return IncomingLink.Invalid("Malformed link.")
            }
        return parseUri(uri)
    }

    fun parseUri(uri: Uri): IncomingLink? {
        val scheme = uri.scheme?.lowercase() ?: return null
        return when (scheme) {
            "geo" -> parseGeoUri(uri)
            "https",
            "santiago" -> parseAppUri(uri)
            else -> null
        }
    }

    /** Parses plain text sent via `ACTION_SEND`, extracting embedded URLs or search queries. */
    fun parseSharedText(text: String?): IncomingLink? {
        val trimmed = text?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        val urlRegex = Regex("""(https://\S+|santiago://\S+|geo:\S+)""", RegexOption.IGNORE_CASE)
        val match = urlRegex.find(trimmed)
        if (match != null) {
            val cleaned = match.value.trimEnd('.', ',', ')', ']')
            val parsed = parseUri(cleaned)
            if (parsed != null) return parsed
        }
        return IncomingLink.SearchQuery(trimmed.take(MAX_NAME_LENGTH))
    }

    private fun parseAppUri(uri: Uri): IncomingLink? {
        if (!uri.isHierarchical) {
            return IncomingLink.Invalid("Malformed link.")
        }
        val queryTrip = uri.getQueryParameter("trip")
        if (!queryTrip.isNullOrBlank()) {
            val decoded = decodeToken(queryTrip)
            return decoded?.let(IncomingLink::Trip) ?: IncomingLink.Invalid("This shared journey could not be read.")
        }

        val fragment = uri.encodedFragment.orEmpty()
        if (fragment.isNotEmpty()) {
            val params = parseParamString(fragment)
            val tripParam = params["trip"]
            if (tripParam != null) {
                val decoded = decodeToken(tripParam)
                return decoded?.let(IncomingLink::Trip)
                    ?: IncomingLink.Invalid("This shared journey could not be read.")
            }
            val go = params["go"]?.lowercase()
            when (go) {
                "home",
                "work" -> return IncomingLink.Shortcut(go)
                "departures" -> return IncomingLink.Board(stationId = null)
                "board" -> return IncomingLink.Board(stationId = params["id"]?.takeIf { it.isNotBlank() })
            }
        }

        if (uri.scheme.equals("santiago", ignoreCase = true)) {
            when (uri.host?.lowercase()) {
                "board",
                "departures" ->
                    return IncomingLink.Board(stationId = uri.getQueryParameter("id")?.takeIf { it.isNotBlank() })
                "home",
                "work" -> return IncomingLink.Shortcut(uri.host!!.lowercase())
                "trip" -> {
                    val token = uri.getQueryParameter("trip").orEmpty()
                    val decoded = decodeToken(token)
                    return decoded?.let(IncomingLink::Trip)
                        ?: IncomingLink.Invalid("This shared journey could not be read.")
                }
            }
        }

        return null
    }

    private fun parseGeoUri(uri: Uri): IncomingLink {
        val ssp = uri.schemeSpecificPart.orEmpty()
        val coordsPart = ssp.substringBefore('?')
        val queryPart = ssp.substringAfter('?', "")
        val params = parseParamString(queryPart)
        val qParam = params["q"]

        val directCoords = parseLatLonPair(coordsPart)
        if (directCoords != null && (directCoords.lat != 0.0 || directCoords.lon != 0.0)) {
            val label = extractGeoLabel(qParam) ?: String.format("%.5f, %.5f", directCoords.lat, directCoords.lon)
            return IncomingLink.Destination(
                SharedPlace(name = label, lat = directCoords.lat, lon = directCoords.lon),
            )
        }

        if (!qParam.isNullOrBlank()) {
            val qCoords = parseLatLonPair(qParam.substringBefore('('))
            if (qCoords != null) {
                val label = extractGeoLabel(qParam) ?: String.format("%.5f, %.5f", qCoords.lat, qCoords.lon)
                return IncomingLink.Destination(
                    SharedPlace(name = label, lat = qCoords.lat, lon = qCoords.lon),
                )
            }
            return IncomingLink.SearchQuery(qParam.take(MAX_NAME_LENGTH))
        }

        return IncomingLink.Invalid("Location link could not be read.")
    }

    private fun parseLatLonPair(raw: String): LatLon? {
        val parts = raw.split(',')
        if (parts.size < 2) return null
        val lat = parts[0].trim().toDoubleOrNull() ?: return null
        val lon = parts[1].trim().toDoubleOrNull() ?: return null
        if (!isValidLatLon(lat, lon)) return null
        return LatLon(lat, lon)
    }

    private fun extractGeoLabel(qParam: String?): String? {
        if (qParam.isNullOrBlank()) return null
        val open = qParam.indexOf('(')
        val close = qParam.lastIndexOf(')')
        if (open >= 0 && close > open + 1) {
            return qParam.substring(open + 1, close).trim().take(MAX_NAME_LENGTH).takeIf { it.isNotEmpty() }
        }
        return if (parseLatLonPair(qParam) == null) qParam.trim().take(MAX_NAME_LENGTH) else null
    }

    private fun parseParamString(raw: String): Map<String, String> {
        if (raw.isEmpty()) return emptyMap()
        val result = LinkedHashMap<String, String>()
        for (pair in raw.split('&')) {
            if (pair.isEmpty()) continue
            val eq = pair.indexOf('=')
            if (eq < 0) {
                result[Uri.decode(pair)] = ""
            } else {
                val key = Uri.decode(pair.substring(0, eq))
                val value = Uri.decode(pair.substring(eq + 1))
                result[key] = value
            }
        }
        return result
    }

    private fun validate(trip: SharedTrip): Boolean {
        if (trip.version != SharedTrip.CURRENT_VERSION) return false
        if (!validatePlace(trip.to)) return false
        if (trip.from != null && !validatePlace(trip.from)) return false
        if (trip.via.size > MAX_VIA_COUNT) return false
        if (trip.via.any { !validatePlace(it) }) return false
        if (trip.wantedRides.size > MAX_WANTED_COUNT) return false
        if (trip.wantedRides.any { it.length > 160 || it.isBlank() }) return false
        if (trip.atEpochSec != null && trip.atEpochSec <= 0L) return false
        return true
    }

    private fun validatePlace(place: SharedPlace): Boolean {
        if (place.name.isBlank() || place.name.length > MAX_NAME_LENGTH) return false
        val hasLat = place.lat != null
        val hasLon = place.lon != null
        if (hasLat != hasLon) return false
        if (place.lat != null && place.lon != null && !isValidLatLon(place.lat, place.lon)) {
            return false
        }
        return true
    }
}
