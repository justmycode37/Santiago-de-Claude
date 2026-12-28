package app.omniroute.santiago.kante

import android.util.Log
import org.json.JSONObject

/**
 * The small rules that are written once in Rust for all apps (engine/rust/crates/rules/README.md), answered on this
 * phone, at once and on any thread, by the engine's library: without its files, and also while the engine is closed.
 */
internal object Rules {
    /**
     * JSON in, JSON out; null where the app was built without the library. Tests on the computer put their own here.
     */
    @Volatile
    var door: (String) -> String? = { question ->
        if (EngineLibrary.isThere) String(KanteNative.rules(question.toByteArray())) else null
    }

    /**
     * What the rules of [crate] answer: a JSONObject, a JSONArray, a text or a number; null for "nothing", and where
     * there is no library.
     */
    fun ask(crate: String, question: JSONObject): Any? {
        val said = door(JSONObject().put(crate, question).toString())?.takeIf { it.isNotEmpty() } ?: return null
        val answer = JSONObject(said)
        if (answer.has("wrong")) Log.e("Rules", answer.getString("wrong"))
        return if (answer.isNull("is")) null else answer.get("is")
    }
}
