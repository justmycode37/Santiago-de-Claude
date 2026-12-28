package app.omniroute.santiago.fares

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import app.omniroute.santiago.community.repoRoot
import app.omniroute.santiago.kante.Rules
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The example fares (shared/example-fares/README.md): that the app asks the shared rules exactly what each says, and
 * shows their answer in its words. That the answer is right is tested where it is worked out
 * (engine/rust/crates/fares).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ExampleFaresTest {
    @get:Rule val rules = FakeRules()
    @get:Rule val ui = createEmptyComposeRule()

    private val examples = JSONObject(File(checkNotNull(repoRoot()), "shared/example-fares/examples.json").readText())

    @Test
    fun whatToBuy() =
        each("advice", "advise") { x, must ->
            val got = recommendFromHistory(trips(x), profile(x), now(x))!!
            assertAsked(
                "advise",
                JSONObject().put("trips", x["trips"]).put("profile", x["profile"]).put("now", now(x)),
            )
            val ranked = must!!.getJSONArray("ranked").objects()
            assertEquals(
                ranked.map { listOf(it["kind"], it.getDouble("cost"), it["url"]) },
                got.ranked.map { listOf(it.id.wireId, it.cost, it.url) },
            )
            assertEquals(must.getInt("dayCount"), got.dayCount)
            assertEquals(must.getInt("tripCount"), got.tripCount)
            assertEquals(must.getInt("missingCount"), got.missingCount)
            assertEquals(must.getDouble("monthlySpend"), got.monthlySpend, 0.0)
            assertEquals(must.getDouble("savings"), got.savings, 0.0)
            assertEquals(
                must.optJSONObject("repeatedRoute")?.let {
                    RepeatedFareRoute(
                        it.getString("from"),
                        it.getString("to"),
                        it.getInt("dayCount"),
                        it.getString("url"),
                    )
                },
                got.repeatedRoute,
            )
        }

    @Test
    fun theWaysToPayInWords() {
        fun words(name: String): List<String> {
            val x = examples.getJSONArray("advice").objects().single { it.getString("name") == name }
            rules.answers["advise"] = x["is"]
            return recommendFromHistory(trips(x), profile(x), now(x))!!.ranked.map { "${it.label}: ${it.detail}" }
        }
        assertEquals(
            listOf(
                "Half Fare Travelcard + tickets: 14 × Half Fare Day Pass. Includes CHF 195 for the annual Half Fare Travelcard.",
                "GA Travelcard, monthly payment: CHF 365 per month for 7 months. Six-month minimum term. Check SBB’s cancellation deadline.",
                "Point-to-point tickets: 14 × route tickets.",
                "1-month GA Travelcard: CHF 465 per month of travel, purchased separately for each month.",
                "GA Travelcard, annual payment: Full year paid upfront, including the 7 months of travel compared here.",
            ),
            words("seven-months"),
        )
        assertEquals(
            "GA Travelcard for Seniors, annual payment: Full year paid upfront, including the one month of travel compared here.",
            words("age-64-senior").last(),
        )
        assertEquals(
            "Friends Day Pass for Youth: 2 × Friends Day Pass for Youth (CHF 80 per group, shared equally).",
            words("friends-of-three").first(),
        )
        assertEquals(
            listOf(
                "Saver Day Pass: 2 × Saver Day Pass. Saver Day Pass prices assume the quoted fare is available each time.",
                "Half Fare Travelcard + tickets: 1 × Saver Day Pass, 1 × route tickets. Includes CHF 195 for the annual Half Fare Travelcard. Saver Day Pass prices assume the quoted fare is available each time.",
            ),
            words("saver-day-pass").take(2),
        )
        assertEquals(
            "A mix of tickets and day passes: 1 × route tickets, 1 × Half Fare Day Pass.",
            words("has-half-fare").first(),
        )
        assertEquals("Half Fare Day Pass: 5 × Half Fare Day Pass.", words("home-after-midnight").first())
        assertEquals(
            "Point-to-point tickets: 1 × route tickets. Missing discounted fares are estimated at 50% of the full fare.",
            words("reduced-fare-guessed").single(),
        )
    }

    @Test
    fun whatTheLastTripCost() =
        each("lastPaid", "last-paid") { x, must ->
            assertEquals(paid(must), lastPaid(trips(x), x.getString("from"), x.getString("to"), now(x)))
            assertAsked(
                "last-paid",
                JSONObject().put("trips", x["trips"]).put("from", x["from"]).put("to", x["to"]).put("now", now(x)),
            )
        }

    @Test
    fun whichPriceAJourneyShows() {
        val shown = mutableMapOf<String, ShownFare?>()
        each("shown", "shown") { x, _ ->
            val quote = x.getJSONObject("quote").let { TicketFare(it.number("fare"), it.number("halfFare")) }
            val card = Travelcard.entries.find { it.wireId == x.text("travelcard") }
            shown[x.getString("name")] = shownFare(quote, paid(x.optJSONObject("last")), card)
            assertAsked(
                "shown",
                JSONObject().put("quote", x["quote"]).put("last", x["last"]).put("card", x["travelcard"]),
            )
        }
        val words = mutableMapOf<String, String?>()
        val screen = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        screen.get().setContent {
            for ((name, fare) in shown) words[name] = fare?.let { "${fareText(it)}|${fareRateText(it)}" }
        }
        ui.waitForIdle()
        screen.pause().stop().destroy()
        assertEquals(
            mapOf(
                "full-fare" to "CHF 74|Full fare · 2nd class",
                "half-fare" to "CHF 37|Half Fare · 2nd class",
                "not-said" to "CHF 74|2nd class · CHF 37 with Half Fare",
                "ga" to "GA|",
                "ga-nothing-known" to null,
                "saved" to "CHF 35|Half Fare · Saved price",
                "saved-not-said" to "CHF 70|Full fare · Saved price",
                "own-fare-missing-saved" to "CHF 35|Half Fare · Saved price",
                "own-fare-missing" to "CHF 74|Full fare · 2nd class",
                "nothing" to null,
                "ga-saved" to "GA|",
                "free" to "CHF 0|Full fare · 2nd class",
            ),
            words,
        )
    }

    @Test
    fun withoutTheLibraryThereIsNoPriceAndNoSuggestion() {
        Rules.forTests = null
        assertNull(recommendFromHistory(emptyList(), PricingProfile()))
        assertNull(lastPaid(emptyList(), "Bern", "Thun", 0))
        assertNull(shownFare(TicketFare(74.0, 37.0), null, null))
        assertNull(fareConnection("{}", emptyList()))
        assertNull(fareQuote("{}"))
    }

    /** Every example [of] a list, with its right answer behind the door as that of the question [what]. */
    private fun each(of: String, what: String, check: (JSONObject, JSONObject?) -> Unit) {
        val wrong =
            examples.getJSONArray(of).objects().mapNotNull { x ->
                rules.answers[what] = x["is"]
                val failed = runCatching { check(x, x.optJSONObject("is")) }.exceptionOrNull()
                failed?.let { "${x.getString("name")}: $it" }
            }
        assertTrue(wrong.joinToString("\n"), wrong.isEmpty())
    }

    private fun assertAsked(what: String, question: JSONObject) {
        val (name, sent) = rules.asked.last()
        assertEquals(what, name)
        assertEquals(plain(question), plain(sent))
    }

    /** As the rules read it: 56 is 56.0, and null the same as not there. */
    private fun plain(value: Any?): Any? =
        when (value) {
            is JSONObject -> value.keys().asSequence().filterNot(value::isNull).associateWith { plain(value.get(it)) }
            is JSONArray -> List(value.length()) { plain(value.get(it)) }
            is Number -> value.toDouble()
            else -> value
        }

    private fun trips(x: JSONObject) =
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

    private fun profile(x: JSONObject) = FareHistoryStore.decodeProfile(x.getJSONObject("profile"))

    private fun now(x: JSONObject): Long = parseIsoInstantMillis(x.getString("now"))!!

    private fun paid(o: JSONObject?) = o?.let {
        RouteSavedFare(it.number("fare"), it.number("halfFare"), it.getString("date"))
    }

    private fun JSONArray.objects(): List<JSONObject> = List(length()) { getJSONObject(it) }

    private fun JSONObject.number(key: String): Double? = if (isNull(key)) null else getDouble(key)

    private fun JSONObject.text(key: String): String? = if (isNull(key)) null else getString(key)
}
