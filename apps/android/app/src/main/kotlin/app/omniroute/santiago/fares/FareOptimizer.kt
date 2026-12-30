package app.omniroute.santiago.fares

import androidx.compose.runtime.Composable
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.ui.tr
import org.json.JSONArray
import org.json.JSONObject

// What travelling costs is worked out once for all apps, on this phone (docs/fares.md). Here are the questions, and the
// app's words for the answers. Without the engine's library there is no answer: no price and no suggestions.

enum class FareOfferId(val wireId: String) {
    TICKETS("tickets"),
    BUY_HALF_FARE("buy-half-fare"),
    ONE_MONTH_GA("one-month-ga"),
    ANNUAL_GA("annual-ga"),
    MONTHLY_GA("monthly-ga"),
}

data class FareOffer(
    val id: FareOfferId,
    val label: String,
    val cost: Double,
    val detail: String,
    val url: String,
    val senior: Boolean = false,
)

data class RepeatedFareRoute(
    val from: String,
    val to: String,
    val dayCount: Int,
    val url: String,
)

data class FareRecommendation(
    val ranked: List<FareOffer>,
    val dayCount: Int,
    val tripCount: Int,
    val repeatedRoute: RepeatedFareRoute?,
    val missingCount: Int,
    val monthlySpend: Double,
    /** What the first of [ranked] saves, over all the months compared. */
    val savings: Double,
)

/** The price beside a journey's ticket. */
internal sealed interface ShownFare {
    /** The fare of today. */
    data class Live(val field: FareField, val amount: Double) : ShownFare

    /** For somebody who has not said which travelcard they have. */
    data class Both(val full: Double, val half: Double) : ShownFare

    /** What the last trip on this way cost. */
    data class Saved(val field: FareField, val amount: Double, val date: String) : ShownFare

    data object Ga : ShownFare
}

/** What to buy, from the trips of the last 30 days. */
internal fun recommendFromHistory(
    trips: List<SavedPricingTrip>,
    profile: PricingProfile,
    nowEpochMillis: Long = System.currentTimeMillis(),
): FareRecommendation? {
    val advice =
        askFares(
            "advise",
            JSONObject()
                .put("trips", tripsJson(trips))
                .put("profile", FareHistoryStore.encodeProfile(profile))
                .put("now", nowEpochMillis),
        ) ?: return null
    return FareRecommendation(
        ranked = advice.getJSONArray("ranked").let { all -> List(all.length()) { offer(all.getJSONObject(it)) } },
        dayCount = advice.getInt("dayCount"),
        tripCount = advice.getInt("tripCount"),
        repeatedRoute =
            advice.optJSONObject("repeatedRoute")?.let {
                RepeatedFareRoute(it.getString("from"), it.getString("to"), it.getInt("dayCount"), it.getString("url"))
            },
        missingCount = advice.getInt("missingCount"),
        monthlySpend = advice.getDouble("monthlySpend"),
        savings = advice.getDouble("savings"),
    )
}

internal fun lastPaid(trips: List<SavedPricingTrip>, from: String, to: String, nowEpochMillis: Long): RouteSavedFare? =
    askFares(
            "last-paid",
            JSONObject().put("trips", tripsJson(trips)).put("from", from).put("to", to).put("now", nowEpochMillis),
        )
        ?.let { RouteSavedFare(it.amount("fare"), it.amount("halfFare"), it.getString("date")) }

/** [quote]: today's fare. [last]: the last trip's. [card] null: they have not said which they have. */
internal fun shownFare(quote: TicketFare?, last: RouteSavedFare?, card: Travelcard?): ShownFare? {
    val shown =
        askFares(
            "shown",
            JSONObject()
                .put("quote", fareJson(quote?.fare, quote?.halfFare))
                .put("last", last?.let { fareJson(it.fare, it.halfFare).put("date", it.date) })
                .put("card", card?.wireId),
        ) ?: return null
    fun field() = if (shown.getString("rate") == "half-fare") FareField.HALF else FareField.FULL
    return when (shown.getString("as")) {
        "live" -> ShownFare.Live(field(), shown.getDouble("amount"))
        "both" -> ShownFare.Both(shown.getDouble("full"), shown.getDouble("half"))
        "saved" -> ShownFare.Saved(field(), shown.getDouble("amount"), shown.getString("date"))
        else -> ShownFare.Ga
    }
}

/** The connection in transport.opendata.ch's [answer] that is exactly these rides, as it is to be sent on. */
internal fun fareConnection(answer: String, rides: List<FareSectionSpec>): String? {
    val question = JSONObject().put("answer", answer).put("rides", sectionsJson(rides))
    return Rules.ask(RuleName.FARES, JSONObject().put("connection", question)) as? String
}

internal fun sectionsJson(rides: List<FareSectionSpec>): JSONArray {
    val asked = JSONArray()
    for (ride in rides) {
        asked.put(
            JSONObject()
                .put("from", ride.fromStationId)
                .put("to", ride.toStationId)
                .put("dep", ride.departureEpochSec)
                .put("arr", ride.arrivalEpochSec)
                .put("category", ride.category),
        )
    }
    return asked
}

/** The fare in transport.opendata.ch's [answer]. */
internal fun fareQuote(answer: String): TicketFare? =
    askFares("quote", JSONObject().put("answer", answer))?.let { TicketFare(it.amount("fare"), it.amount("halfFare")) }

internal fun askFares(what: String, question: JSONObject): JSONObject? =
    Rules.ask(RuleName.FARES, JSONObject().put(what, question)) as? JSONObject

private fun tripsJson(trips: List<SavedPricingTrip>) =
    JSONArray().apply {
        for (trip in trips) {
            put(
                fareJson(trip.fare, trip.halfFare)
                    .put("id", trip.id)
                    .put("from", trip.from)
                    .put("to", trip.to)
                    .put("date", trip.date)
                    .put("departure", trip.departure),
            )
        }
    }

internal fun fareJson(fare: Double?, halfFare: Double?) =
    JSONObject().put("fare", fare?.takeIf { it.isFinite() }).put("halfFare", halfFare?.takeIf { it.isFinite() })

internal fun JSONObject.amount(key: String): Double? = if (isNull(key)) null else getDouble(key)

// ---- the words ----

private fun offer(way: JSONObject): FareOffer {
    val id = FareOfferId.entries.first { it.wireId == way.getString("kind") }
    val senior = (id == FareOfferId.ANNUAL_GA || id == FareOfferId.MONTHLY_GA) && way.getBoolean("senior")
    val ga = if (senior) "GA Travelcard for Seniors" else "GA Travelcard"
    val (label, detail) =
        when (id) {
            FareOfferId.TICKETS -> ticketsLabel(way) to ticketsDetail(way)
            FareOfferId.BUY_HALF_FARE -> "Half Fare Travelcard + tickets" to ticketsDetail(way)
            FareOfferId.ONE_MONTH_GA -> {
                val price = way.getInt("price")
                "1-month GA Travelcard" to "CHF $price per month of travel, purchased separately for each month."
            }
            FareOfferId.ANNUAL_GA -> {
                val months = way.getInt("months")
                val travelSpan = if (months == 1) "one month" else "$months months"
                "$ga, annual payment" to "Full year paid upfront, including the $travelSpan of travel compared here."
            }
            FareOfferId.MONTHLY_GA -> {
                val price = way.getInt("price")
                val months = way.getInt("months")
                "$ga, monthly payment" to
                    "CHF $price per month for $months months. Six-month minimum term. Check SBB’s cancellation deadline."
            }
        }
    return FareOffer(id, label, way.getDouble("cost"), detail, way.getString("url"), senior)
}

private fun counts(way: JSONObject): List<Pair<String, Int>> =
    way.getJSONArray("counts").let { all ->
        List(all.length()) { all.getJSONObject(it).run { getString("offer") to getInt("count") } }
    }

private fun ticketsLabel(way: JSONObject): String =
    when (counts(way).singleOrNull()?.first) {
        "tickets" -> "Point-to-point tickets"
        "day-pass" -> "Half Fare Day Pass"
        "saver-day-pass" -> "Saver Day Pass"
        "friends-day-pass" -> "Friends Day Pass for Youth"
        else -> "A mix of tickets and day passes"
    }

private fun ticketsDetail(way: JSONObject): String {
    val counts = counts(way)
    val summary =
        counts.joinToString(", ") { (offer, count) ->
            val name =
                when (offer) {
                    "day-pass" -> "Half Fare Day Pass"
                    "saver-day-pass" -> "Saver Day Pass"
                    "friends-day-pass" -> "Friends Day Pass for Youth (CHF 80 per group, shared equally)"
                    else -> "route tickets"
                }
            "$count × $name"
        }
    val cardNote =
        if (way.has("card")) " Includes CHF ${way.getInt("card")} for the annual Half Fare Travelcard." else ""
    val saverNote =
        if (counts.any { it.first == "saver-day-pass" }) {
            " Saver Day Pass prices assume the quoted fare is available each time."
        } else ""
    val estimationNote =
        if (way.getBoolean("estimated")) {
            " Missing discounted fares are estimated at 50% of the full fare."
        } else ""
    return "$summary.$cardNote$saverNote$estimationNote"
}

/** "CHF 28"; "GA" for who has one. */
@Composable
internal fun fareText(shown: ShownFare): String =
    when (shown) {
        is ShownFare.Live -> formatCompactChf(shown.amount)
        is ShownFare.Both -> formatCompactChf(shown.full)
        is ShownFare.Saved -> formatCompactChf(shown.amount)
        ShownFare.Ga -> tr("GA")
    }

/** What stands beside [fareText]: "Half Fare · 2nd class". */
@Composable
internal fun fareRateText(shown: ShownFare): String =
    when (shown) {
        is ShownFare.Live -> "${tr(shown.field.rate)} · ${tr("2nd class")}"
        is ShownFare.Both -> tr("2nd class · {1} with Half Fare").replace("{1}", formatCompactChf(shown.half))
        is ShownFare.Saved -> "${tr(shown.field.rate)} · ${tr("Saved price")}"
        ShownFare.Ga -> ""
    }

/** Above the form's field, where that does not hold the price on show. "{1}": the day of [ShownFare.Saved]. */
internal fun fareNote(shown: ShownFare?, own: FareField): String? =
    when {
        shown is ShownFare.Saved -> "Saved on {1}. Enter the price for this trip."
        shown == null || (shown is ShownFare.Live && shown.field != own) -> "Enter the price you paid, if known."
        else -> null
    }
