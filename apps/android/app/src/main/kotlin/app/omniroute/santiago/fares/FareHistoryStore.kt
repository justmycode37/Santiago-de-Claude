package app.omniroute.santiago.fares

import android.content.Context
import android.content.SharedPreferences
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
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
private val storageKeys = mapOf("trips" to TRIPS_STORAGE_KEY, "profile" to PROFILE_STORAGE_KEY)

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
    private fun ledger(action: JSONObject, keeping: Boolean = true): JSONObject? =
        synchronized(FareHistoryRevision) {
            val trips = store.getString(TRIPS_STORAGE_KEY)
            val profile = store.getString(PROFILE_STORAGE_KEY)
            val input =
                JSONObject().put("trips", trips).put("profile", profile).put("keeping", keeping).put("action", action)
            val result = Rules.ask(RuleName.FARES, JSONObject().put("ledger", input)) as? JSONObject ?: return null
            val writes = result.getJSONArray("writes")
            if (writes.length() == 0) return result
            if (!result.getBoolean("clearDamage")) {
                if (result.getBoolean("damagedTrips") && !store.putString("$TRIPS_STORAGE_KEY.damaged", trips))
                    return null
                if (result.getBoolean("damagedProfile") && !store.putString("$PROFILE_STORAGE_KEY.damaged", profile))
                    return null
            }
            for (i in 0 until writes.length()) {
                val write = writes.getJSONObject(i)
                val key = storageKeys.getValue(write.getString("target"))
                if (!store.putString(key, write.opt("data") as? String)) return null
            }
            if (result.getBoolean("clearDamage")) {
                if (!store.putString("$TRIPS_STORAGE_KEY.damaged", null)) return null
                if (!store.putString("$PROFILE_STORAGE_KEY.damaged", null)) return null
            }
            FareHistoryRevision.bump()
            result
        }

    private fun action(op: String) = JSONObject().put("op", op)

    fun profile(): PricingProfile {
        val result = ledger(action("read")) ?: return PricingProfile()
        val card = (result.opt("card") as? String)?.let { id -> Travelcard.entries.first { it.wireId == id } }
        return decodeProfile(result.getJSONObject("profile")).copy(card = card)
    }

    fun saveProfile(next: PricingProfile, keeping: Boolean = true): Boolean =
        ledger(action("profile").put("value", encodeProfile(next)), keeping) != null

    fun setHalfFare(hasHalfFare: Boolean): Boolean =
        ledger(action("card").put("card", if (hasHalfFare) "half-fare" else "none")) != null

    fun list(): List<SavedPricingTrip> {
        val rows = ledger(action("read"))?.getJSONArray("trips") ?: return emptyList()
        return List(rows.length()) { decodeTrip(rows.getJSONObject(it)) }
    }

    fun findConfirmed(tripId: String, keeping: Boolean = true): SavedPricingTrip? =
        ledger(action("find").put("id", tripId), keeping)?.optJSONObject("found")?.let(::decodeTrip)

    private fun outcome(result: JSONObject?) =
        when (result?.getString("outcome")) {
            "saved" -> ConfirmOutcome.SAVED
            "updated" -> ConfirmOutcome.UPDATED
            "duplicate" -> ConfirmOutcome.DUPLICATE
            else -> ConfirmOutcome.UNAVAILABLE
        }

    fun confirmTrip(
        extracted: ExtractedJourneyTrip,
        fare: Double? = null,
        halfFare: Double? = null,
        preserveExistingFaresWhenBlank: Boolean = false,
        keeping: Boolean = true,
    ): ConfirmOutcome =
        outcome(
            ledger(
                action("confirm")
                    .put("trip", extracted.subject())
                    .put("prices", fareJson(fare, halfFare))
                    .put("preserve", preserveExistingFaresWhenBlank),
                keeping,
            ),
        )

    fun addManualTrip(
        from: String,
        to: String,
        date: String,
        fare: Double?,
        halfFare: Double?,
        nowEpochMillis: Long = System.currentTimeMillis(),
        keeping: Boolean = true,
    ): ConfirmOutcome =
        outcome(
            ledger(
                action("manual")
                    .put("from", from)
                    .put("to", to)
                    .put("date", date)
                    .put("prices", fareJson(fare, halfFare))
                    .put("now", nowEpochMillis),
                keeping,
            ),
        )

    fun updateFares(id: String, fare: Double?, halfFare: Double?, keeping: Boolean = true): Boolean =
        ledger(action("update").put("id", id).put("prices", fareJson(fare, halfFare)), keeping) != null

    fun remove(id: String): Boolean = ledger(action("remove").put("id", id)) != null

    fun clear(): Boolean = ledger(action("clear")) != null

    fun routeFare(from: String, to: String, nowEpochMillis: Long = System.currentTimeMillis()): RouteSavedFare? =
        lastPaid(list(), from, to, nowEpochMillis)

    private fun decodeTrip(row: JSONObject): SavedPricingTrip {
        val sections = row.optJSONArray("sections")
        return SavedPricingTrip(
            id = row.getString("id"),
            from = row.getString("from"),
            to = row.getString("to"),
            date = row.getString("date"),
            departure = row.opt("departure") as? String,
            fare = row.amount("fare"),
            halfFare = row.amount("halfFare"),
            price = row.amount("price"),
            estimated = row.getBoolean("estimated"),
            sections =
                if (sections == null) emptyList()
                else
                    List(sections.length()) {
                        val s = sections.getJSONObject(it)
                        FareSectionSpec(
                            s.getString("from"),
                            s.getString("to"),
                            s.getLong("dep"),
                            s.getLong("arr"),
                            s.getString("cat"),
                        )
                    },
        )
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

        internal fun decodeProfile(json: JSONObject): PricingProfile =
            PricingProfile(
                age = (json.opt("age") as? Number)?.toInt(),
                months = (json.opt("months") as? Number)?.toInt(),
                groupSize = (json.opt("groupSize") as? Number)?.toInt(),
                hasHalfFare = json.opt("hasHalfFare") as? Boolean,
                hasGA = json.opt("hasGA") as? Boolean,
                covered = json.opt("covered") as? Boolean,
                allUnder25 = json.opt("allUnder25") as? Boolean,
                seniorEligibility = json.opt("seniorEligibility") as? Boolean,
                saver = json.optJSONObject("saver")?.let { SaverQuotes(it.amount("full"), it.amount("half")) },
            )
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
