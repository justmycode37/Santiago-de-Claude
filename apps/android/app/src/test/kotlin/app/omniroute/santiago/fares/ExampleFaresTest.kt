package app.omniroute.santiago.fares

import app.omniroute.santiago.community.repoRoot
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * What Android makes of the example fares, which the shared calculation (engine/rust/crates/fares) and the two other
 * apps answer the same way. What to do when it fails: shared/example-fares/README.md.
 */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class ExampleFaresTest {
    private val examples = JSONObject(File(checkNotNull(repoRoot()), "shared/example-fares/examples.json").readText())

    @Test
    fun whatToBuy() =
        each("advice") { x, must ->
            val trips =
                x.getJSONArray("trips").objects().map { t ->
                    SavedPricingTrip(
                        id = t.getString("id"),
                        from = t.getString("from"),
                        to = t.getString("to"),
                        date = t.getString("date"),
                        departure = t.text("departure"),
                        fare = t.number("fare"),
                        halfFare = t.number("halfFare"),
                    )
                }
            val profile = FareHistoryStore.decodeProfile(x.getJSONObject("profile"))
            val route = must!!.optJSONObject("repeatedRoute")
            assertEquals(
                FareRecommendation(
                    ranked = must.getJSONArray("ranked").objects().map(::inWords),
                    dayCount = must.getInt("dayCount"),
                    tripCount = must.getInt("tripCount"),
                    repeatedRoute =
                        route?.let {
                            RepeatedFareRoute(it.getString("from"), it.getString("to"), it.getInt("dayCount"))
                        },
                    missingCount = must.getInt("missingCount"),
                    monthlySpend = must.getDouble("monthlySpend"),
                ),
                recommendFromHistory(trips, profile, now(x)),
            )
        }

    @Test
    fun whatTheLastTripCost() =
        each("lastPaid") { x, must ->
            val kept = InMemoryFareStore().apply { putString(TRIPS_STORAGE_KEY, x.getJSONArray("trips").toString()) }
            assertEquals(paid(must), FareHistoryStore(kept).routeFare(x.getString("from"), x.getString("to"), now(x)))
        }

    @Test
    fun whichPriceAJourneyShows() =
        each("shown") { x, must ->
            val quote = x.getJSONObject("quote").let { TicketFare(it.number("fare"), it.number("halfFare")) }
            val shown =
                tripFareSummary(
                    quote,
                    paid(x.optJSONObject("last")),
                    x.text("travelcard") == "half-fare",
                    hasTicket = true,
                )
            assertEquals(must?.getDouble("amount"), shown.amount)
            if (must != null) {
                assertEquals(must.getString("as") == "live", shown.live)
                assertEquals(must.getString("rate") == "half-fare", shown.rate == "Half Fare")
                assertEquals(must.text("date"), shown.savedDate)
            }
        }

    /** Every example, with what Android has to answer: what everybody must, but for its known differences. */
    private fun each(of: String, check: (JSONObject, JSONObject?) -> Unit) {
        val wrong =
            examples.getJSONArray(of).objects().mapNotNull { x ->
                var must = x.optJSONObject("is")
                for (d in x.optJSONArray("differs")?.objects().orEmpty()) {
                    if ("android" !in d.getJSONArray("apps").toString()) continue
                    val its = d.optJSONObject("is")
                    // (of an advice only what is different is written down)
                    val whole = if (of == "advice") JSONObject(must.toString()) else JSONObject()
                    for (key in its?.keys() ?: emptyList<String>().iterator()) whole.put(key, its!!.get(key))
                    must = whole.takeIf { its != null }
                }
                runCatching { check(x, must) }.exceptionOrNull()?.let { "${x.getString("name")}: ${it.message}" }
            }
        assertTrue(wrong.joinToString("\n"), wrong.isEmpty())
    }

    private fun now(x: JSONObject): Long = parseIsoInstantMillis(x.getString("now"))!!

    private fun paid(o: JSONObject?) = o?.let {
        RouteSavedFare(it.number("fare"), it.number("halfFare"), it.getString("date"))
    }

    /** A way to pay in the app's words. */
    private fun inWords(w: JSONObject): FareOffer {
        val counts = w.optJSONArray("counts")?.objects().orEmpty().map { it.getString("offer") to it.getInt("count") }
        val card = w.optInt("card")
        val price = w.optInt("price")
        val months = w.optInt("months")
        val ga = if (w.optBoolean("senior")) "GA Travelcard for Seniors" else "GA Travelcard"
        val tickets =
            counts.joinToString(", ", postfix = ".") { (offer, n) -> "$n × ${TICKETS[offer]}" } +
                (if (card > 0) " Includes CHF $card for the annual Half Fare Travelcard." else "") +
                (if (counts.any { it.first == "saver-day-pass" }) {
                    " Saver Day Pass prices assume the quoted fare is available each time."
                } else "") +
                (if (w.optBoolean("estimated")) {
                    " Missing discounted fares are estimated at 50% of the full fare."
                } else "")
        val kind = FareOfferId.entries.single { it.wireId == w.getString("kind") }
        val (label, detail) =
            when (kind) {
                FareOfferId.TICKETS ->
                    when (val only = counts.singleOrNull()?.first) {
                        null -> "A mix of tickets and day passes"
                        "tickets" -> "Point-to-point tickets"
                        else -> TICKETS.getValue(only).substringBefore(" (")
                    } to tickets
                FareOfferId.BUY_HALF_FARE -> "Half Fare Travelcard + tickets" to tickets
                FareOfferId.ONE_MONTH_GA ->
                    "1-month GA Travelcard" to "CHF $price per month of travel, purchased separately for each month."
                FareOfferId.ANNUAL_GA ->
                    "$ga, annual payment" to
                        "Full year paid upfront, including the ${if (months == 1) "one month" else "$months months"} of travel compared here."
                FareOfferId.MONTHLY_GA ->
                    "$ga, monthly payment" to
                        "CHF $price per month for $months months. Six-month minimum term. Check SBB’s cancellation deadline."
            }
        return FareOffer(kind, label, w.getDouble("cost"), detail, w.getString("url"))
    }

    private fun JSONArray.objects(): List<JSONObject> = List(length()) { getJSONObject(it) }

    private fun JSONObject.number(key: String): Double? = if (isNull(key)) null else getDouble(key)

    private fun JSONObject.text(key: String): String? = if (isNull(key)) null else getString(key)

    private companion object {
        val TICKETS =
            mapOf(
                "tickets" to "route tickets",
                "day-pass" to "Half Fare Day Pass",
                "saver-day-pass" to "Saver Day Pass",
                "friends-day-pass" to "Friends Day Pass for Youth (CHF 80 per group, shared equally)",
            )
    }
}
