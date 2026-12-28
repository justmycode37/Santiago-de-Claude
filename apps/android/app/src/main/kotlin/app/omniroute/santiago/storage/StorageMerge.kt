package app.omniroute.santiago.storage

import app.omniroute.santiago.fares.PROFILE_STORAGE_KEY
import app.omniroute.santiago.fares.TRIPS_STORAGE_KEY
import java.security.MessageDigest
import java.time.LocalDate
import kotlin.math.abs
import kotlin.math.floor
import org.json.JSONArray
import org.json.JSONObject

internal const val HIKES_KEY = "ext:hiking:hikes"
internal val libraryKeys = setOf("saved-places-v1", "saved-journeys-v1", "search-history-v1")
internal val standardKeys =
    libraryKeys +
        setOf(
            "app-settings",
            "app-language",
            "theme",
            "onboarding",
            "app-extensions",
            "lastLocation",
            "mapView",
            "timeMode",
            "eventsOn",
            "event-preferences",
        )
internal val extensionKeys =
    setOf(
        PROFILE_STORAGE_KEY,
        TRIPS_STORAGE_KEY,
        HIKES_KEY,
        "ext:ski:kmh",
        "ext:ski:track",
        "ext:ski:busy",
        "ext:ski:history",
        "ext:mtb:kmh",
        "ext:mtb:climb",
        "ext:mtb:track",
        "ext:mtb:history2",
    )
internal val sharedKeys = standardKeys + extensionKeys

/**
 * The first MTB release kept its rides here. Classic still reads it while `ext:mtb:history2` is absent, so it is read
 * (never written) at the boundary.
 */
internal const val LEGACY_MTB_HISTORY = "ext:mtb:history"
internal val legacyKeys = setOf(LEGACY_MTB_HISTORY)
// Only the leave entry is mirrored by DepartureBridge. The stop alerts stay with Classic.
internal val readKeys = sharedKeys + legacyKeys + app.omniroute.santiago.DepartureBridge.KEY

/**
 * What Classic shows for each shared key: a missing `history2` falls back to the first version's MTB history, migrated
 * exactly as `mtb/track.ts` does.
 */
internal fun classicView(web: Map<String, String?>): Map<String, String?> {
    val legacy = web[LEGACY_MTB_HISTORY]
    val current = if (web["ext:mtb:history2"] == null && legacy != null) migrateMtbHistory(legacy) else null
    return (web - legacyKeys).let { if (current != null) it + ("ext:mtb:history2" to current) else it }
}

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
 * A Classic visit normally changes only the web side. The exceptional case is recovery from interrupted import or a
 * failed export. In that case combine independent records and preserve settings that native never edited.
 */
internal fun MergeInput.resolve(key: String): String? {
    val nativeChanged = pending || if (lastLocal == null) local != null else local.fingerprint() != lastLocal
    val webChanged = if (lastWeb == null) web != null else web.fingerprint() != lastWeb
    if (!nativeChanged) return if (webChanged) web else local
    if (!webChanged || web == local || web == null) return local
    if (local == null) return if (lastLocal == null) web else null
    // A partially corrupt record on either side must not block every later
    // import. Keep whichever side is still readable, preferring native edits.
    return try {
        combine(key, local, web)
    } catch (_: Exception) {
        if (readable(key, local) || !readable(key, web)) local else web
    }
}

private fun readable(key: String, raw: String): Boolean = runCatching {
    when (key) {
        HIKES_KEY,
        TRIPS_STORAGE_KEY -> JSONArray(raw)
        in libraryKeys,
        "app-extensions",
        "app-settings",
        PROFILE_STORAGE_KEY,
        "ext:ski:history",
        "ext:mtb:history2" -> JSONObject(raw)
        else -> Unit
    }
}
    .isSuccess

private fun MergeInput.combine(key: String, local: String, web: String): String =
    when (key) {
        in libraryKeys -> {
            val original = JSONObject(web)
            val edits = JSONObject(local)
            // storedList only needs an items array. Unknown fields such as a
            // later "v" stay as Classic wrote them.
            val combined =
                mergeItems(
                    edits.getJSONArray("items"),
                    original.optJSONArray("items") ?: JSONArray(),
                    preserveRoles = key == "saved-places-v1",
                )
            original.put("items", combined).toString()
        }
        HIKES_KEY,
        TRIPS_STORAGE_KEY -> mergeItems(JSONArray(local), JSONArray(web)).toString()
        "app-extensions" -> {
            val previous = JSONObject(web)
            val switches = previous.optJSONObject("on") ?: JSONObject()
            val changed = JSONObject(local).optJSONObject("on") ?: JSONObject()
            changed.keys().forEach { switches.put(it, changed.get(it)) }
            previous.put("on", switches).put("v", 1).toString()
        }
        "app-settings",
        PROFILE_STORAGE_KEY,
        "ext:ski:history",
        "ext:mtb:history2" -> {
            val previous = JSONObject(web)
            val edits = JSONObject(local)
            val defaults = if (key == "app-settings" && lastLocal == null) Preferences().encode() else null
            edits.keys().forEach { field ->
                // During a failed first launch native initially read defaults.
                if (
                    defaults == null ||
                        !defaults.has(field) ||
                        defaults.opt(field)?.toString() != edits.opt(field)?.toString()
                )
                    previous.put(field, edits.get(field))
            }
            previous.toString()
        }
        else -> local
    }

private fun mergeItems(local: JSONArray, older: JSONArray, preserveRoles: Boolean = false): JSONArray {
    val result = JSONArray()
    val ids = mutableSetOf<String>()
    val roles = mutableSetOf<String>()
    for (records in listOf(local, older)) {
        for (i in 0 until records.length()) {
            // Classic skips entries that are not objects. So does the merge.
            val item = records.optJSONObject(i) ?: continue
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

private val legacyKind = Regex("""^((down|flat)[0-5]|up[0-3])(:-?\d+)?$""")
private val dayPattern = Regex("""^\d{4}-\d{2}-\d{2}$""")
private const val MTB_MAX_DAYS = 100

// JavaScript's Math.round rounds halves towards +infinity.
private fun jsRound(value: Double) = floor(value + 0.5)

private fun round1(value: Double) = jsRound(value * 10) / 10

private fun round2(value: Double) = jsRound(value * 100) / 100

private fun gradeBin(g: Double) = (if (g > 0) "+" else "-") + (jsRound(abs(g) * 50) * 2).toLong()

/**
 * Port of `migrateHistory` in src/extensions/mtb/track.ts. Returns null when nothing well formed remains, as Classic
 * then shows no history.
 */
internal fun migrateMtbHistory(raw: String): String? {
    val source = runCatching { JSONObject(raw) }.getOrNull() ?: return null
    val days = sortedMapOf<String, JSONObject>()
    fun JSONObject.number(name: String) = (opt(name) as? Number)?.toDouble()?.takeIf { it.isFinite() }
    for (day in source.keys()) {
        if (!dayPattern.matches(day) || runCatching { LocalDate.parse(day) }.isFailure) continue
        val kinds = source.optJSONObject(day) ?: continue
        for (kind in kinds.keys()) {
            if (!legacyKind.matches(kind)) continue
            val t = kinds.optJSONObject(kind) ?: continue
            val s = t.number("s")?.takeIf { it > 0 } ?: continue
            val m = t.number("m")?.takeIf { it > 0 } ?: continue
            val dz = t.number("dz") ?: continue
            val top = t.number("top")?.takeIf { it >= 0 } ?: continue
            val sums = days.getOrPut(day) { JSONObject() }
            val target = kind.substringBefore(':') + ":" + gradeBin(dz / m)
            val sum =
                sums.optJSONObject(target) ?: JSONObject().put("s", 0.0).put("m", 0.0).put("dz", 0.0).put("top", 0.0)
            sum.put("s", round1(sum.getDouble("s") + s))
                .put("m", round1(sum.getDouble("m") + m))
                .put("dz", round2(sum.getDouble("dz") + dz))
                .put("top", round1(maxOf(sum.getDouble("top"), top)))
            sums.put(target, sum)
        }
    }
    if (days.isEmpty()) return null
    val out = JSONObject()
    days.entries.toList().takeLast(MTB_MAX_DAYS).forEach { (day, sums) -> out.put(day, sums) }
    return out.toString()
}
