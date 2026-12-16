package app.omniroute.santiago.storage

import app.omniroute.santiago.fares.PROFILE_STORAGE_KEY
import app.omniroute.santiago.fares.TRIPS_STORAGE_KEY
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject

internal const val HIKES_KEY = "ext:hiking:hikes"
internal val libraryKeys = setOf("saved-places-v1", "saved-journeys-v1", "search-history-v1")
internal val standardKeys = libraryKeys + setOf(
    "app-settings", "app-language", "theme", "onboarding", "app-extensions",
    "lastLocation", "mapView", "timeMode", "eventsOn", "event-preferences",
)
internal val extensionKeys = setOf(
    PROFILE_STORAGE_KEY, TRIPS_STORAGE_KEY, HIKES_KEY,
    "ext:ski:kmh", "ext:ski:track", "ext:ski:busy", "ext:ski:history",
    "ext:mtb:kmh", "ext:mtb:climb", "ext:mtb:track", "ext:mtb:history2",
)
internal val sharedKeys = standardKeys + extensionKeys

// A fingerprint for each side rather than a second copy of sensitive history.
// Representation changes (1 vs 1.0, absent vs default) must not prompt writes.
internal fun String?.fingerprint(): String {
    if (this == null) return "-"
    val hash = MessageDigest.getInstance("SHA-256").digest(toByteArray())
    return java.util.Base64.getEncoder().withoutPadding().encodeToString(hash)
}

internal data class MergeInput(
    val local: String?,
    val web: String?,
    val lastLocal: String? = null,
    val lastWeb: String? = null,
    val pending: Boolean = false,
)

/**
 * A Classic visit normally changes only the web side. The exceptional case is
 * recovery from interrupted import or a failed export. In that case combine
 * independent records and preserve settings that native never edited.
 */
internal fun MergeInput.resolve(key: String): String? {
    val nativeChanged = pending || if (lastLocal == null) local != null else local.fingerprint() != lastLocal
    val webChanged = if (lastWeb == null) web != null else web.fingerprint() != lastWeb
    if (!nativeChanged) return if (webChanged) web else local
    if (!webChanged || web == local || web == null) return local
    if (local == null) return if (lastLocal == null) web else null
    return when (key) {
        in libraryKeys -> {
            val original = JSONObject(web)
            val edits = JSONObject(local)
            require(original.optInt("v") == 1 && edits.optInt("v") == 1)
            val combined = mergeItems(edits.getJSONArray("items"), original.getJSONArray("items"),
                preserveRoles = key == "saved-places-v1")
            original.put("items", combined).toString()
        }
        HIKES_KEY, TRIPS_STORAGE_KEY -> mergeItems(JSONArray(local), JSONArray(web)).toString()
        "app-extensions" -> {
            val previous = JSONObject(web)
            val switches = previous.optJSONObject("on") ?: JSONObject()
            val changed = JSONObject(local).getJSONObject("on")
            changed.keys().forEach { switches.put(it, changed.get(it)) }
            previous.put("on", switches).put("v", 1).toString()
        }
        "app-settings", PROFILE_STORAGE_KEY, "ext:ski:history", "ext:mtb:history2" -> {
            val previous = JSONObject(web)
            val edits = JSONObject(local)
            val defaults = if (key == "app-settings" && lastLocal == null) Preferences().encode() else null
            edits.keys().forEach { field ->
                // During a failed first launch native initially read defaults.
                if (defaults == null || !defaults.has(field) || defaults.opt(field).toString() != edits.opt(field).toString())
                    previous.put(field, edits.get(field))
            }
            previous.toString()
        }
        else -> local
    }
}

private fun mergeItems(local: JSONArray, older: JSONArray, preserveRoles: Boolean = false): JSONArray {
    val result = JSONArray()
    val ids = mutableSetOf<String>()
    val roles = mutableSetOf<String>()
    for (records in listOf(local, older)) {
        for (i in 0 until records.length()) {
            val item = records.getJSONObject(i)
            val id = item.optString("id")
            if (id.isNotBlank() && !ids.add(id)) continue
            if (preserveRoles) {
                val role = item.optString("role")
                if (role in setOf("home", "work") && !roles.add(role)) {
                    // A new Home or Work must never erase the previous address.
                    item.put("role", "fav")
                }
            }
            result.put(item)
        }
    }
    return result
}
