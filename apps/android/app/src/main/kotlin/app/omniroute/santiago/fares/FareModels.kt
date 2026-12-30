package app.omniroute.santiago.fares

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.StationIdentity
import java.text.Normalizer
import java.time.Instant
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import kante.v1.Journey
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.RideLeg
import kante.v1.StopCall
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.json.JSONArray
import org.json.JSONObject

internal val SWISS_ZONE: ZoneId = ZoneId.of("Europe/Zurich")

private val ISO_MILLIS_UTC: DateTimeFormatter =
    DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT).withZone(ZoneOffset.UTC)
private val SWISS_HM: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).withZone(SWISS_ZONE)
private val SWISS_TIME_UNDERSCORE: DateTimeFormatter =
    DateTimeFormatter.ofPattern("HH_mm", Locale.ROOT).withZone(SWISS_ZONE)

private val COMPACT_TZ_OFFSET = Regex("([+-]\\d{2})(\\d{2})$")
private val DATE_ONLY = Regex("^\\d{4}-\\d{2}-\\d{2}$")
private val COORD_PAIR_PATTERN = Regex("[-+]?\\d{1,2}\\.\\d{3,}\\s*[,;/\\s]\\s*[-+]?\\d{1,3}\\.\\d{3,}")
private val DMS_COORD_PATTERN = Regex("\\d{1,3}\\s*°\\s*\\d{1,2}")

data class TicketFare(
    val fare: Double? = null,
    val halfFare: Double? = null,
)

data class SaverQuotes(
    val full: Double? = null,
    val half: Double? = null,
)

/** [wireId]: its name in the shared rules. */
enum class Travelcard(val wireId: String) {
    NONE("none"),
    HALF_FARE("half-fare"),
    GA("ga"),
}

data class PricingProfile(
    val age: Int? = null,
    val months: Int? = null,
    val groupSize: Int? = null,
    val hasHalfFare: Boolean? = null,
    /** Nothing in this app sets it; what is stored is kept. */
    val hasGA: Boolean? = null,
    val covered: Boolean? = null,
    val allUnder25: Boolean? = null,
    val seniorEligibility: Boolean? = null,
    val saver: SaverQuotes? = null,
    val card: Travelcard? = null,
)

data class FareRideSummary(
    val line: String,
    val from: String,
    val to: String,
    val departureIso: String?,
)

/**
 * Public timetable section metadata for exact station-pair fare matching against transport.opendata.ch. Contains only
 * public station UIC IDs, scheduled times, and vehicle category — never user coordinates, walks, or private addresses.
 */
data class FareSectionSpec(
    val fromStationId: String,
    val toStationId: String,
    val departureEpochSec: Long,
    val arrivalEpochSec: Long,
    val category: String,
)

data class ExtractedJourneyTrip(
    val id: String,
    val from: String,
    val to: String,
    val date: String,
    val departureEpochSec: Long,
    val departureIso: String,
    val rides: List<FareRideSummary>,
    val sections: List<FareSectionSpec>,
    val sbbUrl: String?,
    val headline: String,
)

data class SavedPricingTrip(
    val id: String,
    val from: String,
    val to: String,
    val date: String,
    val departure: String? = null,
    val fare: Double? = null,
    val halfFare: Double? = null,
    val sections: List<FareSectionSpec> = emptyList(),
    val price: Double? = null,
    val estimated: Boolean = false,
)

data class RouteSavedFare(
    val fare: Double?,
    val halfFare: Double?,
    val date: String,
)

enum class ConfirmOutcome {
    SAVED,
    DUPLICATE,
    UPDATED,
    UNAVAILABLE,
}

internal fun cleanFare(value: Double?): Double? = value?.takeIf { it.isFinite() && it >= 0.0 }

internal fun formatChf(amount: Double): String = String.format(Locale.US, "CHF %,.2f", amount)

internal fun formatCompactChf(amount: Double): String = String.format(Locale.US, "CHF %.2f", amount).removeSuffix(".00")

internal fun formatEditableFare(amount: Double?): String =
    if (amount != null) String.format(Locale.US, "%.2f", amount) else ""

internal fun parseEditableFare(text: String): Double? {
    val normalized = text.trim().replace(',', '.')
    if (normalized.isEmpty()) return null
    return cleanFare(normalized.toDoubleOrNull())
}

internal fun swissLocalDate(epochMillis: Long): LocalDate =
    Instant.ofEpochMilli(epochMillis).atZone(SWISS_ZONE).toLocalDate()

internal fun swissDateKey(epochMillis: Long): String = swissLocalDate(epochMillis).toString()

internal fun swissHm(epochSec: Long): String = SWISS_HM.format(Instant.ofEpochSecond(epochSec))

internal fun toCanonicalIsoUtc(epochMillis: Long): String = ISO_MILLIS_UTC.format(Instant.ofEpochMilli(epochMillis))

internal fun parseIsoInstantMillis(raw: String?): Long? {
    val text = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    runCatching {
        return Instant.parse(text).toEpochMilli()
    }
    val normalized = COMPACT_TZ_OFFSET.replace(text, "$1:$2")
    runCatching {
        return OffsetDateTime.parse(normalized).toInstant().toEpochMilli()
    }
    if (DATE_ONLY.matches(text)) {
        runCatching {
            return LocalDate.parse(text).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
        }
    }
    return null
}

internal fun normalizeRouteKey(name: String): String =
    Normalizer.normalize(name.trim(), Normalizer.Form.NFC).lowercase(Locale("de", "CH"))

internal fun looksLikeCoordinates(value: String): Boolean {
    val trimmed = value.trim()
    if (trimmed.isEmpty()) return false
    return COORD_PAIR_PATTERN.containsMatchIn(trimmed) || DMS_COORD_PATTERN.containsMatchIn(trimmed)
}

internal fun sanitizeStationLabel(value: String?): String? {
    val trimmed = value?.trim()?.takeIf { it.isNotEmpty() && it.length <= 160 } ?: return null
    if (looksLikeCoordinates(trimmed)) return null
    return trimmed
}

internal fun safeStationNameFromPlace(place: Place?): String? {
    if (place == null) return null
    val isStation = place.kind == PlaceKind.PLACE_KIND_STATION || place.id.startsWith("st:")
    if (!isStation) return null
    return sanitizeStationLabel(place.name)
}

internal fun stopStationName(call: StopCall?): String? {
    if (call == null || !call.hasQuay()) return null
    return sanitizeStationLabel(call.quay.stationName)
}

internal fun stopUic(stationId: String?, sloid: String? = null): String? = StationIdentity.uic(stationId, sloid)

internal fun stopUic(call: StopCall?): String? {
    if (call == null || !call.hasQuay()) return null
    return StationIdentity.uic(call.quay.stationId, call.quay.sloid, call.quay.id)
}

private val longDistanceCategories =
    setOf(
        "IC",
        "ICE",
        "ICN",
        "EC",
        "IR",
        "RJ",
        "RJX",
        "TGV",
        "NJ",
        "EN",
        "PE",
        "GEX",
        "BEX",
        "VAE",
        "EXT",
    )
private val fastRegionalCategories = setOf("RE", "IRE", "RB", "TER")
private val railCategories = longDistanceCategories + fastRegionalCategories + setOf("S", "SN", "R")
private val tramCategories = setOf("T", "TRAM", "M")
private val boatCategories = setOf("BAT", "FAE", "BAV")
private val cableCategories = setOf("FUN", "PB", "GB", "SL", "LB", "ASC")
private val unprefixedCategories = setOf("T", "TRAM", "B", "BUS")
private val leadingZeros = Regex("^0+(?=\\d)")
private val hasAlphanumeric = Regex("[A-Za-z0-9]")

internal fun fareLineLabel(line: Line): String {
    val rawCat = line.category.uppercase(Locale.ROOT)
    val rawName = line.name.trim()
    val fallback =
        when (line.mode) {
            Mode.MODE_RAIL,
            Mode.MODE_RACK -> if (rawCat !in railCategories) "R" else null
            Mode.MODE_TRAM,
            Mode.MODE_METRO -> if (rawCat !in tramCategories) "T" else null
            Mode.MODE_BOAT -> if (rawCat !in boatCategories) "BAT" else null
            Mode.MODE_CABLEWAY,
            Mode.MODE_FUNICULAR,
            Mode.MODE_LIFT -> if (rawCat !in cableCategories) "FUN" else null
            else ->
                if (
                    rawCat in railCategories ||
                        rawCat in tramCategories ||
                        rawCat in boatCategories ||
                        rawCat in cableCategories
                )
                    "B"
                else null
        }
    val numberPart =
        if (fallback == null && rawName.startsWith(rawCat, ignoreCase = true)) {
            rawName.drop(rawCat.length).trim()
        } else {
            rawName
        }
    val category = fallback ?: rawCat
    val number = numberPart.replace(leadingZeros, "")
    return when {
        !hasAlphanumeric.containsMatchIn(number) -> category.ifEmpty { "B" }
        category in unprefixedCategories || category.isEmpty() -> number
        category == "S" || category == "SN" -> category + number
        else -> "$category $number"
    }
}

internal fun StopCall.timetabledDepSec(): Long? =
    when {
        hasAimedDep() -> aimedDep.toLong()
        hasDep() -> dep.toLong()
        else -> null
    }

internal fun StopCall.timetabledArrSec(): Long? =
    when {
        hasAimedArr() -> aimedArr.toLong()
        hasArr() -> arr.toLong()
        else -> null
    }

private fun fareSubject(from: String, to: String, departure: String, rides: List<FareRideSummary>): JSONObject =
    JSONObject()
        .put("from", from)
        .put("to", to)
        .put("departure", departure)
        .put(
            "rides",
            JSONArray().apply {
                for (ride in rides) {
                    put(
                        JSONArray()
                            .put(ride.line)
                            .put(ride.from)
                            .put(ride.to)
                            .put(ride.departureIso ?: JSONObject.NULL),
                    )
                }
            },
        )

internal fun ExtractedJourneyTrip.subject(): JSONObject =
    fareSubject(from, to, departureIso, rides).put("sections", sectionsJson(sections))

internal fun buildSbbTicketUrl(firstCall: StopCall, lastCall: StopCall, depSec: Long): String? {
    val uicA = stopUic(firstCall) ?: return null
    val uicB = stopUic(lastCall) ?: return null
    val nameA = stopStationName(firstCall)?.replace('_', ' ')?.replace('~', ' ') ?: return null
    val nameB = stopStationName(lastCall)?.replace('_', ' ')?.replace('~', ' ') ?: return null
    val depInstant = Instant.ofEpochSecond(depSec)
    val day = depInstant.atZone(SWISS_ZONE).toLocalDate().toString()
    val time = SWISS_TIME_UNDERSCORE.format(depInstant)
    return "https://www.sbb.ch/en/offer"
        .toHttpUrl()
        .newBuilder()
        .addQueryParameter("stops", "${nameA}_I${uicA}~${nameB}_I${uicB}")
        .addQueryParameter("day", day)
        .addQueryParameter("time", time)
        .addQueryParameter("moment", "dep")
        .addQueryParameter("trip", "0_0")
        .build()
        .toString()
}

/**
 * Extracts transit-only trip metadata from a [Journey]. Walk-only journeys return `null`. User coordinates, walk
 * geometries, and non-station origins/destinations (pins, home addresses, POIs) are never included.
 */
internal fun extractJourneyTrip(
    journey: Journey,
    from: Place? = null,
    to: Place? = null,
): ExtractedJourneyTrip? {
    val groupedRides = mutableListOf<MutableList<RideLeg>>()
    var i = 0
    while (i < journey.legsCount) {
        val leg = journey.getLegs(i++)
        if (leg.hasRide()) {
            val group = mutableListOf(leg.ride)
            while (i < journey.legsCount && journey.getLegs(i).hasRide() && journey.getLegs(i).ride.stayOnBoard) {
                group.add(journey.getLegs(i++).ride)
            }
            groupedRides.add(group)
        }
    }
    if (groupedRides.isEmpty()) return null

    val firstCall = groupedRides.first().first().from
    val lastCall = groupedRides.last().last().to

    val originStation = stopStationName(firstCall) ?: safeStationNameFromPlace(from) ?: return null
    val destinationStation = stopStationName(lastCall) ?: safeStationNameFromPlace(to) ?: return null

    val depSec = firstCall.timetabledDepSec() ?: journey.dep.toLong().takeIf { it > 0L } ?: return null
    val arrSec = lastCall.timetabledArrSec() ?: journey.arr.toLong().takeIf { it >= depSec } ?: depSec

    val depIso = toCanonicalIsoUtc(depSec * 1000L)

    val rides = groupedRides.map { group ->
        val first = group.first()
        val last = group.last()
        val rideFrom = stopStationName(first.from) ?: originStation
        val rideTo = stopStationName(last.to) ?: destinationStation
        val rideDep = first.from.timetabledDepSec()?.let { toCanonicalIsoUtc(it * 1000L) }
        FareRideSummary(
            line = fareLineLabel(first.line),
            from = rideFrom,
            to = rideTo,
            departureIso = rideDep,
        )
    }

    val subject = fareSubject(originStation, destinationStation, depIso, rides)
    val identity = Rules.ask(RuleName.FARES, JSONObject().put("identify", subject)) as? JSONObject ?: return null

    val flatLegs = groupedRides.flatten()
    val sections = mutableListOf<FareSectionSpec>()
    var allSectionsComplete = true
    for (leg in flatLegs) {
        val uFrom = stopUic(leg.from)
        val uTo = stopUic(leg.to)
        val sDep = leg.from.timetabledDepSec()
        val sArr = leg.to.timetabledArrSec()
        if (uFrom != null && uTo != null && sDep != null && sArr != null) {
            sections.add(
                FareSectionSpec(
                    fromStationId = uFrom,
                    toStationId = uTo,
                    departureEpochSec = sDep,
                    arrivalEpochSec = sArr,
                    category = if (leg.hasLine()) leg.line.category else "",
                ),
            )
        } else {
            allSectionsComplete = false
            break
        }
    }

    val lineChain = rides.joinToString(" → ") { it.line }
    val headline = "${swissHm(depSec)} – ${swissHm(arrSec)} · $lineChain"

    return ExtractedJourneyTrip(
        id = identity.getString("id"),
        from = originStation,
        to = destinationStation,
        date = identity.getString("date"),
        departureEpochSec = depSec,
        departureIso = depIso,
        rides = rides,
        sections = if (allSectionsComplete) sections else emptyList(),
        sbbUrl = buildSbbTicketUrl(firstCall, lastCall, depSec),
        headline = headline,
    )
}
