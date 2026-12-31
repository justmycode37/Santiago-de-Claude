package app.omniroute.santiago.kante

import android.util.Log
import org.json.JSONException
import org.json.JSONObject

/**
 * The small rules that are written once in Rust for all apps (engine/rust/crates/rules/README.md), answered on this
 * phone, at once and on any thread, by the engine's library: without its files, and also while the engine is closed.
 */
internal object Rules {
    /** JSON in, JSON out: what tests on the computer put in the library's place (null: as without it). */
    @Volatile var forTests: ((String) -> String?)? = null

    /** Every Android ABI links the library. JVM tests provide the same Rust code through a pipe. */
    val isThere: Boolean
        get() = forTests != null || EngineLibrary.isThere

    private fun door(question: String): String? {
        forTests?.let {
            return it(question)
        }
        return if (EngineLibrary.isThere) String(KanteNative.rules(question.toByteArray())) else null
    }

    /** Why there is no answer: in the log, or in what fails in a test on the computer, which has no log. */
    fun report(tag: String, reason: String) {
        try {
            Log.e(tag, reason)
        } catch (e: RuntimeException) {
            throw IllegalStateException("$tag: $reason", e)
        }
    }

    /**
     * What the rules of [crate] answer: a JSONObject, a JSONArray, a text or a number; null for "nothing", and where
     * there is no library.
     */
    fun ask(crate: RuleName, question: JSONObject): Any? {
        val said = door(JSONObject().put(crate.wire, question).toString())?.takeIf { it.isNotEmpty() } ?: return null
        val answer =
            try {
                JSONObject(said)
            } catch (_: JSONException) {
                return null
            }
        if (answer.has("wrong")) {
            report("Rules", answer.optString("wrong"))
            return null
        }
        return answer.opt("is")?.takeUnless { it === JSONObject.NULL }
    }
}
