package app.omniroute.santiago.fares

import app.omniroute.santiago.kante.Rules
import org.json.JSONObject
import org.junit.rules.ExternalResource

/**
 * Stands in for the shared rules, whose library is not there in tests on the computer: [asked] is what the app sent,
 * [answers] the `is` of each question, by its name.
 */
class FakeRules : ExternalResource() {
    val asked = mutableListOf<Pair<String, JSONObject>>()
    val answers = mutableMapOf<String, Any?>()
    private lateinit var before: (String) -> String?

    override fun before() {
        before = Rules.door
        Rules.door = { text ->
            val question = JSONObject(text).getJSONObject("fares")
            val what = question.keys().next()
            asked += what to question.getJSONObject(what)
            JSONObject().put("is", answers[what] ?: JSONObject.NULL).toString()
        }
    }

    override fun after() {
        Rules.door = before
    }
}
