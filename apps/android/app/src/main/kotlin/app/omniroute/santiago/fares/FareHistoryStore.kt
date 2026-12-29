package app.omniroute.santiago.fares

import android.content.Context
import android.content.SharedPreferences
import kante.v1.Journey
import kante.v1.Place
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import org.json.JSONObject

internal const val FARES_PREFERENCES_NAME = "santiago.fares"
internal const val PROFILE_STORAGE_KEY = "pricing-profile-v1"
internal const val TRIPS_STORAGE_KEY = "pricing-trip-history-v1"

internal interface FareKeyValueStore {
    fun getString(key: String): String?

    fun putString(key: String, value: String?): Boolean
}

internal class SharedPreferencesFareStore(
    private val prefs: SharedPreferences,
) : FareKeyValueStore {
    override fun getString(key: String): String? = runCatching { prefs.getString(key, null) }.getOrNull()

    override fun putString(key: String, value: String?): Boolean = runCatching {
        val editor = prefs.edit()
        if (value == null) editor.remove(key) else editor.putString(key, value)
        editor.commit()
    }
        .getOrDefault(false)
}

internal class InMemoryFareStore : FareKeyValueStore {
    private val map = LinkedHashMap<String, String>()

    override fun getString(key: String): String? = synchronized(map) { map[key] }

    override fun putString(key: String, value: String?): Boolean =
        synchronized(map) {
            if (value == null) map.remove(key) else map[key] = value
            true
        }

    fun snapshot(): Map<String, String> = synchronized(map) { LinkedHashMap(map) }
}

internal object FareHistoryRevision {
    private val counter = MutableStateFlow(0L)
    val updates: StateFlow<Long> = counter.asStateFlow()

    fun bump() {
        counter.value = counter.value + 1L
    }
}

/**
 * Private local storage for confirmed/started transit trips and the traveller's fare profile.
 *
 * Privacy guarantees:
 * - Never writes or retains precise user coordinates (`Coord`, `lat`, `lon`, `ll`, walk paths) or raw coordinate
 *   strings.
 * - Never sends trip history or profile data over the network.
 * - Supports per-trip deletion, full history clearing, and manual fare entry/editing.
 */
internal class FareHistoryStore(
    private val store: FareKeyValueStore,
) {
    fun profile(): PricingProfile {
        val raw = store.getString(PROFILE_STORAGE_KEY) ?: return PricingProfile()
        return runCatching { decodeProfile(JSONObject(raw)) }.getOrDefault(PricingProfile())
    }

    fun saveProfile(next: PricingProfile): Boolean {
        val said = encodeProfile(next).takeIf { it.length() > 0 }
        val ok = store.putString(PROFILE_STORAGE_KEY, said?.toString())
        if (ok) FareHistoryRevision.bump()
        return ok
    }

    fun setHalfFare(hasHalfFare: Boolean): Boolean = saveProfile(profile().copy(hasHalfFare = hasHalfFare))

    fun list(): List<SavedPricingTrip> {
        val raw = store.getString(TRIPS_STORAGE_KEY) ?: return emptyList()
        return runCatching { decodeTrips(JSONArray(raw)) }.getOrDefault(emptyList())
    }

    fun findConfirmed(tripId: String): SavedPricingTrip? {
        val canonical = canonicalizeSavedTripId(tripId)
        return list().firstOrNull { it.id == canonical }
    }

    /**
     * Confirms or updates a transit trip in local storage. Unknown fares remain `null` and are never guessed. When
     * [preserveExistingFaresWhenBlank] is `true` (used by `recordTrip` on Start), an already-saved trip keeps any fares
     * the user previously entered or looked up.
     */
    fun confirmTrip(
        extracted: ExtractedJourneyTrip,
        fare: Double? = null,
        halfFare: Double? = null,
        preserveExistingFaresWhenBlank: Boolean = false,
    ): ConfirmOutcome {
        val cleanFrom = sanitizeStationLabel(extracted.from) ?: return ConfirmOutcome.UNAVAILABLE
        val cleanTo = sanitizeStationLabel(extracted.to) ?: return ConfirmOutcome.UNAVAILABLE
        val canonicalId = canonicalizeSavedTripId(extracted.id)
        if (canonicalId.isBlank()) return ConfirmOutcome.UNAVAILABLE

        val cleanedFare = cleanFare(fare)
        val cleanedHalf = cleanFare(halfFare)
        val current = list()
        val existingIndex = current.indexOfFirst { it.id == canonicalId }

        if (existingIndex >= 0) {
            val existing = current[existingIndex]
            val targetFare = if (preserveExistingFaresWhenBlank && cleanedFare == null) existing.fare else cleanedFare
            val targetHalf =
                if (preserveExistingFaresWhenBlank && cleanedHalf == null) existing.halfFare else cleanedHalf
            val targetSections = existing.sections.ifEmpty { extracted.sections }
            if (existing.fare == targetFare && existing.halfFare == targetHalf) {
                // The same fares: "Trip already saved", as on the web. A record saved before without its public
                // timetable sections gets them, so later lookups from Trip history can price it.
                if (existing.sections != targetSections) {
                    val backfilled = current.toMutableList()
                    backfilled[existingIndex] = existing.copy(sections = targetSections)
                    if (!writeTrips(backfilled)) return ConfirmOutcome.UNAVAILABLE
                }
                return ConfirmOutcome.DUPLICATE
            }
            val updated = current.toMutableList()
            updated[existingIndex] =
                existing.copy(
                    fare = targetFare,
                    halfFare = targetHalf,
                    sections = targetSections,
                )
            return if (writeTrips(updated)) ConfirmOutcome.UPDATED else ConfirmOutcome.UNAVAILABLE
        }

        val entry =
            SavedPricingTrip(
                id = canonicalId,
                from = cleanFrom,
                to = cleanTo,
                date = extracted.date,
                departure = extracted.departureIso,
                fare = cleanedFare,
                halfFare = cleanedHalf,
                sections = extracted.sections,
            )
        return if (writeTrips(listOf(entry) + current)) ConfirmOutcome.SAVED else ConfirmOutcome.UNAVAILABLE
    }

    /**
     * Adds a manual station-pair trip for a given Swiss date (`YYYY-MM-DD`). Rejects blank station names, identical
     * endpoints, invalid dates, or coordinate-like strings.
     */
    fun addManualTrip(
        from: String,
        to: String,
        date: String,
        fare: Double?,
        halfFare: Double?,
        nowEpochMillis: Long = System.currentTimeMillis(),
    ): ConfirmOutcome {
        val cleanFrom = sanitizeStationLabel(from) ?: return ConfirmOutcome.UNAVAILABLE
        val cleanTo = sanitizeStationLabel(to) ?: return ConfirmOutcome.UNAVAILABLE
        if (normalizeRouteKey(cleanFrom) == normalizeRouteKey(cleanTo)) return ConfirmOutcome.UNAVAILABLE
        val parsedDate =
            runCatching { java.time.LocalDate.parse(date.trim()) }.getOrNull() ?: return ConfirmOutcome.UNAVAILABLE
        val dateStr = parsedDate.toString()
        val today = swissLocalDate(nowEpochMillis)
        val depInstant =
            if (parsedDate == today) {
                java.time.Instant.ofEpochMilli(nowEpochMillis)
            } else {
                parsedDate.atTime(12, 0).atZone(SWISS_ZONE).toInstant()
            }
        val depIso = toCanonicalIsoUtc(depInstant.toEpochMilli())
        val manualRide =
            FareRideSummary(
                line = "manual",
                from = cleanFrom,
                to = cleanTo,
                departureIso = depIso,
            )
        val id =
            buildCanonicalTripId(cleanFrom, cleanTo, depIso, listOf(manualRide)) ?: return ConfirmOutcome.UNAVAILABLE
        val entry =
            SavedPricingTrip(
                id = id,
                from = cleanFrom,
                to = cleanTo,
                date = dateStr,
                departure = depIso,
                fare = cleanFare(fare),
                halfFare = cleanFare(halfFare),
            )
        val current = list()
        if (current.any { it.id == id }) return ConfirmOutcome.DUPLICATE
        return if (writeTrips(listOf(entry) + current)) ConfirmOutcome.SAVED else ConfirmOutcome.UNAVAILABLE
    }

    fun updateFares(id: String, fare: Double?, halfFare: Double?): Boolean {
        val canonical = canonicalizeSavedTripId(id)
        val current = list()
        if (current.none { it.id == canonical }) return false
        val cleanedFare = cleanFare(fare)
        val cleanedHalf = cleanFare(halfFare)
        val updated = current.map { trip ->
            if (trip.id == canonical) trip.copy(fare = cleanedFare, halfFare = cleanedHalf) else trip
        }
        return writeTrips(updated)
    }

    fun remove(id: String): Boolean {
        val canonical = canonicalizeSavedTripId(id)
        val current = list()
        val filtered = current.filterNot { it.id == canonical || it.id == id }
        return writeTrips(filtered)
    }

    fun clear(): Boolean = writeTrips(emptyList())

    /** What the last trip from here to there cost: a hint, never taken as the fare of a new trip. */
    fun routeFare(
        from: String,
        to: String,
        nowEpochMillis: Long = System.currentTimeMillis(),
    ): RouteSavedFare? = lastPaid(list(), from, to, nowEpochMillis)

    private fun writeTrips(trips: List<SavedPricingTrip>): Boolean {
        val ok =
            if (trips.isEmpty()) {
                store.putString(TRIPS_STORAGE_KEY, null)
            } else {
                val array = JSONArray()
                for (trip in trips) {
                    encodeTrip(trip)?.let(array::put)
                }
                store.putString(TRIPS_STORAGE_KEY, if (array.length() == 0) null else array.toString())
            }
        if (ok) FareHistoryRevision.bump()
        return ok
    }

    companion object {
        fun from(context: Context): FareHistoryStore {
            val appContext = context.applicationContext ?: context
            val prefs = appContext.getSharedPreferences(FARES_PREFERENCES_NAME, Context.MODE_PRIVATE)
            return FareHistoryStore(SharedPreferencesFareStore(prefs))
        }

        internal fun encodeProfile(profile: PricingProfile): JSONObject =
            JSONObject()
                .put("age", profile.age)
                .put("months", profile.months)
                .put("groupSize", profile.groupSize)
                .put("hasHalfFare", profile.hasHalfFare)
                .put("hasGA", profile.hasGA)
                .put("covered", profile.covered)
                .put("allUnder25", profile.allUnder25)
                .put("seniorEligibility", profile.seniorEligibility)
                .put("saver", profile.saver?.let { JSONObject().put("full", it.full).put("half", it.half) })

        /** (the ranges are the rules': they take what is out of them as not said) */
        internal fun decodeProfile(json: JSONObject): PricingProfile {
            fun whole(key: String) =
                (json.opt(key) as? Number)?.toDouble()?.let { d -> d.toInt().takeIf { it.toDouble() == d } }
            fun yes(key: String) = json.opt(key) as? Boolean
            fun price(key: String) =
                (json.optJSONObject("saver")?.opt(key) as? Number)?.toDouble()?.takeIf { it.isFinite() }
            return PricingProfile(
                age = whole("age"),
                months = whole("months"),
                groupSize = whole("groupSize"),
                hasHalfFare = yes("hasHalfFare"),
                hasGA = yes("hasGA"),
                covered = yes("covered"),
                allUnder25 = yes("allUnder25"),
                seniorEligibility = yes("seniorEligibility"),
                saver = SaverQuotes(price("full"), price("half")).takeIf { it != SaverQuotes() },
            )
        }

        private fun encodeTrip(trip: SavedPricingTrip): JSONObject? {
            val cleanFrom = sanitizeStationLabel(trip.from) ?: return null
            val cleanTo = sanitizeStationLabel(trip.to) ?: return null
            return JSONObject().apply {
                put("id", canonicalizeSavedTripId(trip.id))
                put("from", cleanFrom)
                put("to", cleanTo)
                put("date", trip.date)
                if (!trip.departure.isNullOrBlank()) put("departure", trip.departure)
                put("fare", cleanFare(trip.fare) ?: JSONObject.NULL)
                put("halfFare", cleanFare(trip.halfFare) ?: JSONObject.NULL)
                if (trip.dummy) put("dummy", true)
                if (trip.sections.isNotEmpty()) {
                    val sectionsArr = JSONArray()
                    for (sec in trip.sections) {
                        sectionsArr.put(
                            JSONObject()
                                .put("from", sec.fromStationId)
                                .put("to", sec.toStationId)
                                .put("dep", sec.departureEpochSec)
                                .put("arr", sec.arrivalEpochSec)
                                .put("cat", sec.category),
                        )
                    }
                    put("sections", sectionsArr)
                }
            }
        }

        internal fun decodeTrips(array: JSONArray): List<SavedPricingTrip> = buildList {
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                if (obj.has("confirmed") && obj.opt("confirmed") == false) continue
                val rawId = obj.optString("id").takeIf { it.isNotBlank() } ?: continue
                val from = sanitizeStationLabel(obj.optString("from")) ?: continue
                val to = sanitizeStationLabel(obj.optString("to")) ?: continue
                val date = obj.optString("date").takeIf { it.isNotBlank() } ?: continue

                val id = canonicalizeSavedTripId(rawId)
                val explicitDep = obj.optString("departure").takeIf { it.isNotBlank() }
                val departure =
                    explicitDep
                        ?: runCatching {
                            val fromId = JSONArray(id).optString(2)
                            if (parseIsoInstantMillis(fromId) != null) fromId else null
                        }
                            .getOrNull()

                val fare =
                    if (obj.has("fare") && !obj.isNull("fare")) {
                        cleanFare(obj.optDouble("fare", Double.NaN))
                    } else null
                val halfFare =
                    if (obj.has("halfFare") && !obj.isNull("halfFare")) {
                        cleanFare(obj.optDouble("halfFare", Double.NaN))
                    } else null

                val sectionsArr = obj.optJSONArray("sections")
                val sections =
                    if (sectionsArr != null) {
                        buildList {
                            for (k in 0 until sectionsArr.length()) {
                                val s = sectionsArr.optJSONObject(k) ?: continue
                                val uFrom = stopUic(s.optString("from")) ?: continue
                                val uTo = stopUic(s.optString("to")) ?: continue
                                val dep = s.optLong("dep", -1L).takeIf { it > 0L } ?: continue
                                val arr = s.optLong("arr", -1L).takeIf { it > 0L } ?: continue
                                add(
                                    FareSectionSpec(
                                        fromStationId = uFrom,
                                        toStationId = uTo,
                                        departureEpochSec = dep,
                                        arrivalEpochSec = arr,
                                        category = s.optString("cat"),
                                    ),
                                )
                            }
                        }
                    } else emptyList()

                add(
                    SavedPricingTrip(
                        id = id,
                        from = from,
                        to = to,
                        date = date,
                        departure = departure,
                        fare = fare,
                        halfFare = halfFare,
                        sections = sections,
                        dummy = obj.optBoolean("dummy", false),
                    ),
                )
            }
        }
    }
}

/**
 * Records a started transit journey into private local trip history.
 *
 * Designed to be called when the user starts following a journey (`Start`) only while trip history is enabled. Never
 * stores precise user coordinates (`Place.pos`, `Coord`, pins, street addresses, or walking paths), never assumes
 * unknown fares, and never makes network requests to third parties.
 */
fun recordTrip(
    context: Context,
    journey: Journey,
    from: Place,
    to: Place,
) {
    recordTrip(FareHistoryStore.from(context), journey, from, to)
}

internal fun recordTrip(
    store: FareHistoryStore,
    journey: Journey,
    from: Place,
    to: Place,
): ConfirmOutcome {
    val extracted = extractJourneyTrip(journey, from, to) ?: return ConfirmOutcome.UNAVAILABLE
    return store.confirmTrip(
        extracted = extracted,
        fare = null,
        halfFare = null,
        preserveExistingFaresWhenBlank = true,
    )
}
