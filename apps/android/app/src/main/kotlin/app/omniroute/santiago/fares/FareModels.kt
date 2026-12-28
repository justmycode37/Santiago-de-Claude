package app.omniroute.santiago.fares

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
import kotlin.math.round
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
private val SWISS_SLOID_STATION = Regex("^st:(?:Parent)?ch:1:sloid:(\\d{1,5})$")
private val SWISS_SLOID_QUAY = Regex("^(?:st:)?(?:Parent)?ch:1:sloid:(\\d{1,5})(?::.*)?$")
private val SEVEN_DIGIT_UIC = Regex("^0*(\\d{7})$")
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

data class PricingProfile(
    val age: Int? = null,
    val months: Int? = null,
    val groupSize: Int? = null,
    val hasHalfFare: Boolean? = null,
    val covered: Boolean? = null,
    val allUnder25: Boolean? = null,
    val seniorEligibility: Boolean? = null,
    val saver: SaverQuotes? = null,
) {
    val isEmpty: Boolean
        get() =
            age == null &&
                months == null &&
                groupSize == null &&
                hasHalfFare == null &&
                covered == null &&
                allUnder25 == null &&
                seniorEligibility == null &&
                saver == null
}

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
    val dummy: Boolean = false,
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

internal fun isValidFare(value: Double?): Boolean = value != null && value.isFinite() && value >= 0.0

internal fun cleanFare(value: Double?): Double? = value?.takeIf { it.isFinite() && it >= 0.0 }

internal fun roundMoney(value: Double): Double = round(value * 100.0) / 100.0

internal fun formatChf(amount: Double): String = String.format(Locale.US, "CHF %,.2f", roundMoney(amount))

internal fun formatCompactChf(amount: Double): String {
    val rounded = roundMoney(amount)
    val whole = rounded.toLong()
    return if (rounded == whole.toDouble()) "CHF $whole" else String.format(Locale.US, "CHF %.2f", rounded)
}

internal fun formatEditableFare(amount: Double?): String =
    if (isValidFare(amount)) String.format(Locale.US, "%.2f", amount) else ""

internal fun parseEditableFare(text: String): Double? {
    val normalized = text.trim().replace(',', '.')
    if (normalized.isEmpty()) return null
    return normalized.toDoubleOrNull()?.takeIf { it.isFinite() && it >= 0.0 }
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

internal fun stopUic(stationId: String?, sloid: String? = null): String? {
    val id = stationId?.trim().orEmpty()
    SWISS_SLOID_STATION.matchEntire(id)?.let {
        return (8_500_000 + it.groupValues[1].toInt()).toString()
    }
    SEVEN_DIGIT_UIC.matchEntire(id)?.let {
        return it.groupValues[1]
    }
    val fallbackSloid = sloid?.trim().orEmpty()
    SWISS_SLOID_QUAY.matchEntire(fallbackSloid)?.let {
        return (8_500_000 + it.groupValues[1].toInt()).toString()
    }
    SWISS_SLOID_QUAY.matchEntire(id)?.let {
        return (8_500_000 + it.groupValues[1].toInt()).toString()
    }
    return null
}

internal fun stopUic(call: StopCall?): String? {
    if (call == null || !call.hasQuay()) return null
    return stopUic(call.quay.stationId, call.quay.sloid.ifEmpty { call.quay.id })
}

internal fun cleanProfile(profile: PricingProfile): PricingProfile {
    val validAge = profile.age?.takeIf { it in 16..130 }
    val validMonths = profile.months?.takeIf { it in 1..12 }
    val validGroup = profile.groupSize?.takeIf { it in 1..4 }
    val full = cleanFare(profile.saver?.full)?.takeIf { it > 0.0 }
    val half = cleanFare(profile.saver?.half)?.takeIf { it > 0.0 }
    val saver = if (full != null || half != null) SaverQuotes(full = full, half = half) else null
    return PricingProfile(
        age = validAge,
        months = validMonths,
        groupSize = validGroup,
        hasHalfFare = profile.hasHalfFare,
        covered = profile.covered,
        allUnder25 = profile.allUnder25,
        seniorEligibility = profile.seniorEligibility,
        saver = saver,
    )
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

internal fun buildCanonicalTripId(
    from: String,
    to: String,
    departureIso: String,
    rides: List<FareRideSummary>,
): String? {
    val cleanFrom = sanitizeStationLabel(from) ?: return null
    val cleanTo = sanitizeStationLabel(to) ?: return null
    val depMillis = parseIsoInstantMillis(departureIso) ?: return null
    if (rides.isEmpty()) return null
    val ridesArray = JSONArray()
    for (ride in rides) {
        val rideDep = ride.departureIso?.let { parseIsoInstantMillis(it)?.let(::toCanonicalIsoUtc) ?: it }
        ridesArray.put(
            JSONArray().put(ride.line).put(ride.from).put(ride.to).put(rideDep ?: JSONObject.NULL),
        )
    }
    return JSONArray().put(cleanFrom).put(cleanTo).put(toCanonicalIsoUtc(depMillis)).put(ridesArray).toString()
}

internal fun canonicalizeSavedTripId(savedId: String): String {
    return runCatching {
            val parsed = JSONArray(savedId)
            if (parsed.length() < 4) return savedId
            val from = parsed.optString(0)
            val to = parsed.optString(1)
            val depMillis = parseIsoInstantMillis(parsed.optString(2)) ?: return savedId
            val rawRides = parsed.optJSONArray(3) ?: return savedId
            if (rawRides.length() == 0) return savedId
            val normalizedRides = JSONArray()
            for (i in 0 until rawRides.length()) {
                val item = rawRides.optJSONArray(i)
                if (item == null) {
                    normalizedRides.put(rawRides.get(i))
                } else {
                    val copy = JSONArray()
                    for (k in 0 until item.length()) {
                        if (k == 3 && !item.isNull(3)) {
                            val rawTime = item.optString(3)
                            val instant = parseIsoInstantMillis(rawTime)?.let(::toCanonicalIsoUtc) ?: rawTime
                            copy.put(instant)
                        } else {
                            copy.put(item.get(k))
                        }
                    }
                    normalizedRides.put(copy)
                }
            }
            if (from.isBlank() || to.isBlank()) return savedId
            JSONArray().put(from).put(to).put(toCanonicalIsoUtc(depMillis)).put(normalizedRides).toString()
        }
        .getOrDefault(savedId)
}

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
    val date = swissDateKey(depSec * 1000L)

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

    val tripId = buildCanonicalTripId(originStation, destinationStation, depIso, rides) ?: return null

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
        id = tripId,
        from = originStation,
        to = destinationStation,
        date = date,
        departureEpochSec = depSec,
        departureIso = depIso,
        rides = rides,
        sections = if (allSectionsComplete) sections else emptyList(),
        sbbUrl = buildSbbTicketUrl(firstCall, lastCall, depSec),
        headline = headline,
    )
}
