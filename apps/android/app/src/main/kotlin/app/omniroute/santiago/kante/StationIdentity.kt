package app.omniroute.santiago.kante

import org.json.JSONArray
import org.json.JSONObject

/** The same sign and stop-register identities used by the station graph. */
internal object StationIdentity {
    private fun ask(name: String, value: Any) = Rules.ask(RuleName.IDENTITY, JSONObject().put(name, value))

    // Building and drawing a station asks for each of a small set of labels many times.
    private val platforms = mutableMapOf<String, JSONObject>()

    private fun platform(label: String?): JSONObject? {
        if (label.isNullOrEmpty()) return null
        synchronized(platforms) {
            platforms[label]?.let {
                return it
            }
        }
        val value = ask("platform", label) as? JSONObject ?: return null
        synchronized(platforms) {
            if (platforms.size >= 512) platforms.clear()
            platforms[label] = value
        }
        return value
    }

    fun key(label: String?) = platform(label)?.getString("key").orEmpty()

    fun sectorKey(label: String) = platform(label)?.getString("sectorKey").orEmpty()

    fun number(label: String) = platform(label)?.getString("num") ?: label

    fun sectors(label: String, explicit: String) =
        (ask("quay", JSONArray(listOf(label, explicit))) as? JSONObject)?.getString("sectors") ?: explicit

    private fun strings(values: JSONArray) = List(values.length()) { values.getString(it) }

    fun refs(refs: List<String>) = (ask("refs", JSONArray(refs)) as? JSONArray)?.let(::strings).orEmpty()

    fun signKeys(label: String) = platform(label)?.getJSONArray("keys")?.let(::strings).orEmpty()

    fun prefixed(label: String) = platform(label)?.getBoolean("prefixed") == true

    fun same(a: String?, b: String?) = ask("same", JSONArray(listOf(a.orEmpty(), b.orEmpty()))) == true

    fun changed(was: String?, now: String?): Boolean =
        ask("changed", JSONArray(listOf(was.orEmpty(), now.orEmpty()))) == true

    fun uic(vararg ids: String?) = ask("uic", JSONArray(ids.filterNotNull())) as? String

    fun stationId(uic: String) = (ask("stationIds", uic) as? JSONArray)?.opt(0) as? String

    fun fallback(id: String) = (ask("candidates", id) as? JSONArray)?.opt(1) as? String

    fun model(name: String) = ask("model", name) as? JSONObject
}
