package app.omniroute.santiago.fares

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import org.json.JSONObject
import org.junit.rules.ExternalResource

/**
 * Stands in for the shared rules, whose library is not there in tests on the computer: [asked] is what the app sent,
 * [answers] the `is` of each question, by its name.
 */
class FakeRules : ExternalResource() {
    val asked = mutableListOf<Pair<String, JSONObject>>()
    val answers = mutableMapOf<String, Any?>()

    override fun before() {
        SharedRules.use()
        val rust = checkNotNull(Rules.forTests)
        Rules.forTests = door@{ text ->
            val question = JSONObject(text).optJSONObject("fares") ?: return@door rust(text)
            val what = question.keys().next()
            if (what in setOf("ledger", "identify", "lookup", "entry", "automatic")) return@door rust(text)
            asked += what to question.getJSONObject(what)
            JSONObject().put("is", answers[what] ?: JSONObject.NULL).toString()
        }
    }

    override fun after() {
        Rules.forTests = null
    }
}
