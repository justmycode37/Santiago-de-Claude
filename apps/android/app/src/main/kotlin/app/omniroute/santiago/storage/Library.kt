package app.omniroute.santiago.storage

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.json
import java.text.Normalizer
import java.util.UUID
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import org.json.JSONArray
import org.json.JSONObject

/** [star]: when a Home or Work was starred (saved-places.ts): the star comes back once the role moves or goes. */
internal data class SavedPlace(
    val id: String,
    val place: Place,
    val role: String,
    val name: String,
    val time: Long,
    val star: Long? = null,
) {
    val label
        get() = name.ifBlank { place.name }
}

internal data class SavedTrip(val id: String, val trip: SharedTrip, val dep: Int, val arr: Int, val time: Long)

private fun close(a: Coord, b: Coord) = abs(a.lat - b.lat) < 0.0001 && abs(a.lon - b.lon) < 0.0001

/** The order and duration of every stay matter. A station and a pin at its entrance are distinct stops. */
internal fun SharedTrip.sameVias(other: SharedTrip): Boolean =
    vias.size == other.vias.size &&
        vias.indices.all { i ->
            val a = vias[i]
            val b = other.vias[i]
            when {
                a.stayS != b.stayS -> false
                a.place.id.startsWith("st:") || b.place.id.startsWith("st:") -> a.place.id == b.place.id
                else -> close(a.place.pos, b.place.pos)
            }
        }

internal data class Recent(
    val id: String,
    val destination: Place?,
    val origin: Place?,
    val category: String?,
    val label: String,
    val time: Long,
    val score: Double,
) {
    fun weight(now: Long): Double {
        val row = JSONObject().put("s", score).put("t", time).put("now", now)
        return (placeRule("score", row) as Number).toDouble()
    }
}

private fun placeRule(action: String, input: JSONObject): Any? =
    Rules.ask(RuleName.PLACE_STORE, JSONObject().put(action, input))

/** The last single history removal. It is already deleted from storage; Undo puts back this exact record. */
internal class RemovedRecent(
    val entry: Recent,
    val index: Int,
    val removedAt: Long,
    internal val epoch: Int,
    internal val raw: JSONObject? = null,
)

private val combiningMarks = Regex("\\p{Mn}+")
private val whitespace = Regex("\\s+")
private val iconKind = Regex("[a-z]{1,20}")

internal fun folded(value: String): String =
    Normalizer.normalize(value.lowercase(), Normalizer.Form.NFD)
        .replace(combiningMarks, "")
        .replace("ß", "ss")
        .replace(whitespace, " ")
        .trim()

internal fun metres(a: Coord, b: Coord) =
    hypot((a.lon - b.lon) * cos(Math.toRadians((a.lat + b.lat) / 2)), a.lat - b.lat) * 111_195.0

internal fun samePlace(a: Place?, b: Place?): Boolean {
    if (a == null || b == null) return a == b
    val pair = JSONObject().put("a", a.historyJson()).put("b", b.historyJson())
    return placeRule("same", pair) as Boolean
}

private fun JSONObject.historyPlace(): Place {
    val ll = getJSONArray("ll")
    val key = optString("kanteId")
    val icon = getString("kind")
    val kind =
        when {
            key.startsWith("st:") || icon == "station" -> PlaceKind.PLACE_KIND_STATION
            optString("origin") == "pin" -> PlaceKind.PLACE_KIND_COORD
            optString("origin") == "address" || icon == "address" -> PlaceKind.PLACE_KIND_ADDRESS
            else -> PlaceKind.PLACE_KIND_POI
        }
    return Place.newBuilder()
        .setId(key)
        .setKind(kind)
        .setIcon(icon)
        .setName(getString("title"))
        .setDetail(getString("sub"))
        .setPos(coord(ll.getDouble(1), ll.getDouble(0)))
        .build()
}

private fun Place.historyJson(): JSONObject =
    JSONObject().apply {
        put("title", name)
        put("sub", detail)
        put(
            "kind",
            icon.takeIf(iconKind::matches) ?: if (kind == PlaceKind.PLACE_KIND_STATION) "station" else "pin",
        )
        put(
            "origin",
            when (kind) {
                PlaceKind.PLACE_KIND_ADDRESS -> "address"
                PlaceKind.PLACE_KIND_COORD -> "pin"
                else -> "kante"
            },
        )
        if (id.isNotEmpty()) put("kanteId", id)
        if (hasPos()) put("ll", JSONArray().put(pos.lon).put(pos.lat))
    }

private fun JSONObject.recent(): Recent {
    val id = getString("id")
    val time = getLong("t")
    val score = getDouble("s")
    return when (getString("k")) {
        "p" -> Recent(id, getJSONObject("p").historyPlace(), null, null, "", time, score)
        "j" ->
            Recent(
                id,
                getJSONObject("to").historyPlace(),
                getJSONObject("from").historyPlace(),
                null,
                "",
                time,
                score,
            )
        "c" -> Recent(id, null, null, getString("key"), getString("label"), time, score)
        else -> error("Unknown history item")
    }
}

// The Android launcher and web deep-link reader both accept 1–16 lowercase
// alphanumeric characters. Raw UUIDs can't be opened from those shortcuts.
private fun newId() = java.lang.Long.toUnsignedString(UUID.randomUUID().mostSignificantBits, 36)

/**
 * Read and write the same compact v1 records as saved-places.ts, saved-journeys.ts and search-history.ts. In
 * particular, a saved place's private alias must never become the name sent to the engine.
 */
internal class Library(
    private val storage: NativeStorage,
    private val rememberSearches: () -> Boolean = { storage.keepsSearches() },
) {
    private val placesKey = "saved-places-v1"
    private var shownAt = EngineClock.nowMs()
    private val recentsKey = "search-history-v1"

    var places by mutableStateOf<List<SavedPlace>>(emptyList())
        private set

    var trips by mutableStateOf<List<SavedTrip>>(emptyList())
        private set

    var recents by mutableStateOf<List<Recent>>(emptyList())
        private set

    fun load() {
        saved("list")
        history("list")
        historyEpoch++
        removedRecent = null
        refreshTrips()
    }

    private fun book(op: String, now: Long = shownAt, edit: JSONObject.() -> Unit = {}): TripBook? {
        val result = storage.book(op, now, edit) ?: return null
        trips = result.items
        shownAt = now
        return result
    }

    fun refreshTrips(now: Long = EngineClock.nowMs()) {
        book("cleanup", now)
    }

    // Only a missing SharedPreferences key starts an empty list. Rust supplies the complete edit.
    private fun <T> placeList(
        key: String,
        domain: String,
        op: String,
        input: JSONObject,
        display: (JSONObject) -> T,
    ): Pair<List<T>, JSONObject>? = runCatching {
        input.put("raw", storage.readString(key) ?: JSONObject.NULL).put("op", op)
        val result = placeRule(domain, input) as? JSONObject ?: return null
        val data = result.getJSONArray("items")
        val rows = (0 until data.length()).map { display(data.getJSONObject(it)) }
        if (op != "list") {
            storage[key] = result.get("raw").takeUnless { it === JSONObject.NULL } as String?
        }
        rows to result
    }
        .getOrNull()

    private fun saved(op: String, selected: Place? = null, edit: JSONObject.() -> Unit = {}): Boolean {
        val input = JSONObject().apply(edit)
        // Keep the selected result's presentation metadata (such as rail modes) in memory only.
        val displayed = if (op == "list") emptyMap() else places.associate { it.id to it.place }
        val result =
            placeList(placesKey, "saved", op, input) { row ->
                val id = row.getString("id")
                val p = row.getJSONObject("p").historyPlace()
                val source = if (id == input.optString("id") && selected != null) selected else displayed[id]
                val place =
                    source
                        ?.toBuilder()
                        ?.setId(p.id)
                        ?.setName(p.name)
                        ?.setPos(p.pos)
                        ?.apply { if (p.detail.isNotEmpty() || hasDetail()) setDetail(p.detail) }
                        ?.build()
                SavedPlace(
                    id,
                    place ?: p,
                    row.getString("role"),
                    row.optString("name"),
                    row.getLong("t"),
                    (row.opt("star") as? Number)?.toLong(),
                )
            } ?: return false
        places = result.first
        return true
    }

    fun savePlace(place: Place, role: String, name: String = ""): Boolean =
        saved("save", place) {
            put("p", place.historyJson()).put("role", role).put("now", System.currentTimeMillis()).put("id", newId())
            if (name.isNotEmpty()) put("name", name)
        }

    fun removePlace(id: String) {
        saved("remove") { put("id", id) }
    }

    fun rename(id: String, text: String) {
        saved("rename") { put("id", id).put("name", text) }
    }

    fun findTrip(trip: SharedTrip): SavedTrip? = storage.book("find", shownAt) { put("trip", trip.json()) }?.selected

    fun saveTrip(trip: SharedTrip, dep: Int, arr: Int, journey: Journey? = null): Boolean {
        val saved = SavedTrip(newId(), trip, dep, arr, System.currentTimeMillis())
        val result = book("insert", EngineClock.nowMs()) { put("item", saved.record()) } ?: return false
        if (!result.changed) return false
        journey?.let { saved.snapshot(it, EngineClock.nowS()) }?.let { storage.cards.write(saved, it) }
        return true
    }

    fun renewTrip(old: SharedTrip, now: SharedTrip, dep: Int, arr: Int, journey: Journey? = null) {
        val saved =
            book("renew") {
                    put("trip", old.json())
                    put("replacement", now.json())
                    put("dep", dep)
                    put("arr", arr)
                }
                ?.selected ?: return
        storage.cards.write(saved, journey?.let { saved.snapshot(it, EngineClock.nowS()) })
    }

    suspend fun card(saved: SavedTrip) = storage.cards.read(saved)

    fun updateCard(saved: SavedTrip, card: SavedCard?) {
        val current =
            book("update") {
                    put("before", saved.record())
                    put("item", saved.record().put("arr", card?.journey?.said?.arrive ?: saved.arr))
                }
                ?.selected ?: return
        storage.cards.write(current, card)
    }

    fun extendTrip(id: String, arrival: Int) {
        book("extend") { put("id", id).put("arr", arrival) }
    }

    fun removeTrip(id: String) {
        book("remove") { put("id", id) }
    }

    fun remember(place: Place, origin: Place? = null) {
        if (!rememberSearches()) return
        val item = JSONObject()
        if (origin == null) item.put("k", "p").put("p", place.historyJson())
        else item.put("k", "j").put("from", origin.historyJson()).put("to", place.historyJson())
        record(item)
    }

    fun category(id: String, label: String) {
        if (rememberSearches()) record(JSONObject().put("k", "c").put("key", id).put("label", label))
    }

    private fun record(item: JSONObject) {
        val result =
            history("record") {
                put("id", newId()).put("now", System.currentTimeMillis()).put("item", item)
                put("pending", removedRecent?.raw)
            }
        if (result?.getBoolean("replaced") == true) removedRecent = null
    }

    private fun history(op: String, edit: JSONObject.() -> Unit = {}): JSONObject? {
        val input = JSONObject().apply(edit)
        if (op == "record" || op == "restore") input.put("enabled", rememberSearches())
        val (rows, result) = placeList(recentsKey, "history", op, input, JSONObject::recent) ?: return null
        recents = rows
        return result
    }

    fun frequent(entries: List<Recent>, limit: Int, now: Long): List<Recent> {
        if (!rememberSearches() || entries.isEmpty() || limit <= 0) return emptyList()
        val rows = entries.map { JSONObject().put("s", it.score).put("t", it.time) }
        val question = JSONObject().put("rows", JSONArray(rows)).put("limit", limit).put("now", now)
        val indices = placeRule("select", question) as JSONArray
        return (0 until indices.length()).map { entries[indices.getInt(it)] }
    }

    /** Bumped by [clear] and [load], so an Undo from before can never revive cleared or reloaded history. */
    private var historyEpoch = 0

    /** Single source of truth for the Undo pill on every screen; lives as long as the ViewModel. */
    var removedRecent by mutableStateOf<RemovedRecent?>(null)
        private set

    /** Deletes the record from storage at once and remembers it for [undoForget]. */
    fun forget(id: String, now: Long = System.currentTimeMillis()) {
        val index = recents.indexOfFirst { it.id == id }
        if (index < 0) return
        val result = history("remove") { put("id", id) } ?: return
        val row = result.getJSONArray("gone").optJSONObject(0) ?: return
        removedRecent = RemovedRecent(row.recent(), index, now, historyEpoch, row)
    }

    fun undoForget(removed: RemovedRecent? = removedRecent): Boolean {
        if (removed == null || removed !== removedRecent) return false
        removedRecent = null
        if (removed.epoch != historyEpoch || !rememberSearches()) return false
        return history("restore") {
            put("gone", JSONArray().put(removed.raw)).put("at", removed.index)
        } != null
    }

    /** Ends the Undo offer; the record stays deleted. Ignores a stale token so a newer removal keeps its Undo. */
    fun dismissForget(removed: RemovedRecent? = removedRecent) {
        if (removed != null && removed === removedRecent) removedRecent = null
    }

    fun clear() {
        historyEpoch++
        removedRecent = null
        recents = emptyList()
        storage[recentsKey] = null
    }
}
