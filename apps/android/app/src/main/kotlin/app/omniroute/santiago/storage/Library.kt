package app.omniroute.santiago.storage

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.json
import app.omniroute.santiago.sharing.readTrip
import java.text.Normalizer
import java.util.UUID
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.pow
import kotlin.math.round
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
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
    fun weight(now: Long) = score * 0.5.pow((now - time).coerceAtLeast(0L) / 2592000000.0)

    /** Same destination, origin and category: [Library.remember] would merge the two. */
    fun sameTarget(other: Recent) =
        category == other.category && samePlace(destination, other.destination) && samePlace(origin, other.origin)
}

/** The last single history removal. It is already deleted from storage; Undo puts back this exact record. */
internal class RemovedRecent(val entry: Recent, val index: Int, val removedAt: Long, internal val epoch: Int)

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
    if (a.id.isNotBlank() && b.id.isNotBlank()) return a.id == b.id
    return folded(a.name) == folded(b.name) &&
        metres(a.pos, b.pos) <
            if (a.kind == PlaceKind.PLACE_KIND_ADDRESS || b.kind == PlaceKind.PLACE_KIND_ADDRESS) 30 else 150
}

private fun JSONObject.historyPlace(): Place? {
    val title = optString("title").trim().takeIf { it.isNotEmpty() && it.length <= 160 } ?: return null
    val ll = optJSONArray("ll") ?: return null
    val x = ll.optDouble(0)
    val y = ll.optDouble(1)
    if (x !in -180.0..180.0 || y !in -90.0..90.0) return null
    val key = optString("kanteId")
    val icon = optString("kind", "pin")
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
        .setName(title)
        .setDetail(optString("sub"))
        .setPos(coord(y, x))
        .build()
}

private fun Place.historyJson(): JSONObject =
    JSONObject().apply {
        put("title", name.take(160))
        put("sub", stableDetail(detail).take(160))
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
        if (id.isNotEmpty()) put("kanteId", id.take(80))
        put("ll", JSONArray().put(round(pos.lon * 1e6) / 1e6).put(round(pos.lat * 1e6) / 1e6))
    }

private fun JSONObject.recent(): Recent? {
    val id =
        optString("id").ifBlank {
            return null
        }
    val time = optLong("t")
    val score = optDouble("s", 1.0).takeIf { it.isFinite() }?.coerceIn(0.01, 1000.0) ?: 1.0
    return when (optString("k")) {
        "p" -> Recent(id, optJSONObject("p")?.historyPlace() ?: return null, null, null, "", time, score)
        "j" ->
            Recent(
                id,
                optJSONObject("to")?.historyPlace() ?: return null,
                optJSONObject("from")?.historyPlace() ?: return null,
                null,
                "",
                time,
                score,
            )
        "c" -> Recent(id, null, null, optString("key"), optString("label"), time, score)
        else -> null
    }
}

// The Android launcher and web deep-link reader both accept 1–16 lowercase
// alphanumeric characters. Raw UUIDs can't be opened from those shortcuts.
private fun newId() = java.lang.Long.toUnsignedString(UUID.randomUUID().mostSignificantBits, 36)

private val transientPart = Regex("""(?:\d+(?:[.,]\d+)?\s?k?m|★.*|(?:open|closed)(?: now)?)""", RegexOption.IGNORE_CASE)

internal fun stableDetail(value: String) =
    value.split(" · ").map(String::trim).filter { it.isNotEmpty() && !transientPart.matches(it) }.joinToString(" · ")

/**
 * Read and write the same compact v1 records as saved-places.ts, saved-journeys.ts and search-history.ts. In
 * particular, a saved place's private alias must never become the name sent to the engine.
 */
internal class Library(private val storage: NativeStorage) {
    private val placesKey = "saved-places-v1"
    private val tripsKey = "saved-journeys-v1"
    private val recentsKey = "search-history-v1"

    var places by mutableStateOf<List<SavedPlace>>(emptyList())
        private set

    var trips by mutableStateOf<List<SavedTrip>>(emptyList())
        private set

    var recents by mutableStateOf<List<Recent>>(emptyList())
        private set

    private fun items(key: String): List<JSONObject> {
        val a = storage.json(key).optJSONArray("items") ?: return emptyList()
        return (0 until a.length()).mapNotNull(a::optJSONObject)
    }

    private fun write(key: String, records: List<JSONObject>) {
        storage[key] =
            if (records.isEmpty()) null else JSONObject().put("v", 1).put("items", JSONArray(records)).toString()
    }

    fun load() {
        places =
            items(placesKey)
                .mapNotNull { o ->
                    val p = o.optJSONObject("p")?.historyPlace() ?: return@mapNotNull null
                    val role = o.optString("role").takeIf { it in roles } ?: return@mapNotNull null
                    SavedPlace(
                        o.optString("id"),
                        p,
                        role,
                        o.optString("name"),
                        o.optLong("t"),
                        o.optLong("star").takeIf { it > 0 && role != "fav" },
                    )
                }
                .distinctBy { it.id }
                .sortedWith(compareBy({ roles.indexOf(it.role) }, { it.time }))
        val loaded = mutableListOf<Recent>()
        val cached = HashMap<String, CachedRecent>()
        for (o in items(recentsKey)) {
            val entry = o.recent() ?: continue
            if (entry.id !in cached) {
                loaded += entry
                cached[entry.id] = CachedRecent(entry, o)
            }
        }
        recents = loaded.apply { sortByDescending { it.time } }
        cachedRecents = cached
        historyEpoch++
        removedRecent = null
        refreshTrips()
    }

    private class CachedRecent(val entry: Recent, raw: JSONObject) {
        // Each input is private and immutable after parsing. A tap can race preparation
        // without waiting for it. Publication releases the JSON tree once encoded.
        val json by lazy(LazyThreadSafetyMode.PUBLICATION) { raw.toString() }
    }

    private var cachedRecents: Map<String, CachedRecent> = emptyMap()

    fun prepareRecents(scope: CoroutineScope) {
        val rows = cachedRecents.values
        if (rows.isEmpty()) return
        // No writes here. A subsequent edit, clear or reload replaces the
        // map, so a late worker cannot bring back a deleted record.
        scope.launch(Dispatchers.Default) { rows.forEach { it.json } }
    }

    fun refreshTrips(now: Long = EngineClock.nowMs()) {
        trips =
            items(tripsKey)
                .mapNotNull { o ->
                    val end = o.optInt("arr")
                    if (end.toLong() + 7200 <= now / 1000) return@mapNotNull null
                    val trip = o.optJSONObject("j")?.let(::readTrip) ?: return@mapNotNull null
                    SavedTrip(o.optString("id"), trip, o.optInt("dep"), end, o.optLong("t"))
                }
                .distinctBy { it.id }
                .sortedBy { it.dep }
                .take(MAX_TRIPS)
        storage.cards.keep(trips)
    }

    fun savePlace(place: Place, role: String, name: String = ""): Boolean {
        if (role !in roles || !place.hasPos() || place.name.isBlank()) return false
        val kept =
            places
                .filterNot { samePlace(it.place, place) }
                .flatMap { if (role != "fav" && it.role == role) starOnly(it) else listOf(it) }
        if (role == "fav" && kept.count { it.role == "fav" } >= 30) return false
        val now = System.currentTimeMillis()
        val previous = places.find { samePlace(it.place, place) }
        val star = previous?.let { if (it.role == "fav") it.time else it.star }?.takeIf { role != "fav" }
        savePlaces(
            kept + SavedPlace(previous?.id ?: newId(), place, role, name.trim().take(60), previous?.time ?: now, star),
        )
        return true
    }

    private fun starOnly(place: SavedPlace) =
        listOfNotNull(place.star?.let { place.copy(role = "fav", time = it, star = null) })

    fun removePlace(id: String) = savePlaces(places.flatMap { if (it.id == id) starOnly(it) else listOf(it) })

    fun rename(id: String, text: String) =
        savePlaces(places.map { if (it.id == id) it.copy(name = text.trim().take(60)) else it })

    private fun savePlaces(updated: List<SavedPlace>) {
        places = updated.sortedWith(compareBy({ roles.indexOf(it.role) }, { it.time }))
        write(
            placesKey,
            places.map {
                JSONObject()
                    .put("id", it.id)
                    .put("role", it.role)
                    .put("p", it.place.historyJson())
                    .put("name", it.name.ifBlank { null })
                    .put("t", it.time)
                    .put("star", it.star)
            },
        )
    }

    fun findTrip(trip: SharedTrip): SavedTrip? = trips.find {
        val old = it.trip
        fun same(a: Place, b: Place) = (a.id.startsWith("st:") && a.id == b.id) || close(a.pos, b.pos)
        old.rides == trip.rides && same(old.from, trip.from) && same(old.to, trip.to) && old.sameVias(trip)
    }

    fun saveTrip(trip: SharedTrip, dep: Int, arr: Int, journey: Journey? = null): Boolean {
        refreshTrips()
        if (
            trip.rides.isNullOrEmpty() ||
                trips.size >= MAX_TRIPS ||
                arr.toLong() + 7200 <= EngineClock.nowMs() / 1000 ||
                findTrip(trip) != null
        )
            return false
        val saved = SavedTrip(newId(), trip, dep, arr, System.currentTimeMillis())
        saveTrips(trips + saved)
        if (journey != null) storage.cards.write(saved, saved.snapshot(journey, EngineClock.nowS()))
        return true
    }

    /** [old] was opened, and its rides have other names by now: [now]. */
    fun renewTrip(old: SharedTrip, now: SharedTrip, dep: Int, arr: Int, journey: Journey? = null) {
        val saved = findTrip(old)?.copy(trip = now, dep = dep, arr = arr) ?: return
        saveTrips(trips.map { if (it.id == saved.id) saved else it })
        storage.cards.write(saved, journey?.let { saved.snapshot(it, EngineClock.nowS()) })
    }

    suspend fun card(saved: SavedTrip) = storage.cards.read(saved)

    /** A confirmed miss clears only the snapshot. A late result must never change a replacement bookmark. */
    fun updateCard(saved: SavedTrip, card: SavedCard?) {
        if (saved !in trips) return
        storage.cards.write(saved, card)
        if (card != null) extendTrip(saved.id, card.journey.said.arrive)
    }

    /** Keep the bookmark until two hours after the latest known arrival (saved-journeys.ts). */
    fun extendTrip(id: String, arrival: Int) {
        val old = trips.find { it.id == id } ?: return
        if (arrival <= old.arr) return
        saveTrips(trips.map { if (it.id == id) it.copy(arr = arrival) else it })
    }

    fun removeTrip(id: String) {
        saveTrips(trips.filterNot { it.id == id })
        storage.cards.keep(trips)
    }

    private fun saveTrips(updated: List<SavedTrip>) {
        trips = updated.sortedBy { it.dep }
        write(
            tripsKey,
            trips.map {
                JSONObject()
                    .put("id", it.id)
                    .put("j", it.trip.json())
                    .put("dep", it.dep)
                    .put("arr", it.arr)
                    .put("t", it.time)
            },
        )
    }

    fun remember(place: Place, origin: Place? = null) {
        if (
            place.kind == PlaceKind.PLACE_KIND_COORD ||
                origin?.kind == PlaceKind.PLACE_KIND_COORD ||
                !place.hasPos() ||
                samePlace(place, origin)
        )
            return
        record(Recent(newId(), place, origin, null, "", System.currentTimeMillis(), 1.0))
    }

    fun category(id: String, label: String) {
        record(Recent(newId(), null, null, id, label, System.currentTimeMillis(), 1.0))
    }

    private fun record(entry: Recent) {
        // Using the place again is newer than the removed record, so Undo must not bring the old one back.
        if (removedRecent?.entry?.sameTarget(entry) == true) removedRecent = null
        val matches = recents.firstOrNull { it.sameTarget(entry) }
        val added =
            if (matches == null) entry
            else
                entry.copy(
                    id = matches.id,
                    score = matches.weight(entry.time) + if (entry.time - matches.time >= 900_000L) 1.0 else 0.0,
                )
        val list = listOf(added) + recents.filterNot { it == matches }
        val kept = list.take(8) + list.drop(8).sortedByDescending { it.weight(entry.time) }.take(32)
        saveRecents(kept.sortedByDescending { it.time })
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
        val entry = recents[index]
        saveRecents(recents.filterIndexed { i, _ -> i != index })
        removedRecent = RemovedRecent(entry, index, now, historyEpoch)
    }

    /** Restores the exact removed record (id, time, score, payload and position) if nothing newer replaced it. */
    fun undoForget(removed: RemovedRecent? = removedRecent): Boolean {
        if (removed == null || removed !== removedRecent) return false
        removedRecent = null
        val entry = removed.entry
        if (
            removed.epoch != historyEpoch ||
                recents.size >= MAX_RECENTS ||
                recents.any { it.id == entry.id || it.sameTarget(entry) }
        )
            return false
        val restored = recents.toMutableList().apply { add(removed.index.coerceIn(0, size), entry) }
        // Stable sort: exact old position when nothing changed, newest-first order when something did.
        saveRecents(restored.sortedByDescending { it.time })
        return true
    }

    /** Ends the Undo offer; the record stays deleted. Ignores a stale token so a newer removal keeps its Undo. */
    fun dismissForget(removed: RemovedRecent? = removedRecent) {
        if (removed != null && removed === removedRecent) removedRecent = null
    }

    fun clear() {
        historyEpoch++
        removedRecent = null
        saveRecents(emptyList())
    }

    private fun saveRecents(updated: List<Recent>) {
        recents = updated
        if (updated.isEmpty()) {
            cachedRecents = emptyMap()
            storage[recentsKey] = null
            return
        }
        val previous = cachedRecents
        val next = HashMap<String, CachedRecent>(updated.size * 2)
        val payload = buildString {
            append("""{"v":1,"items":[""")
            updated.forEachIndexed { i, item ->
                if (i > 0) append(',')
                val cached =
                    previous[item.id]?.takeIf { it.entry == item }
                        ?: CachedRecent(
                            item,
                            JSONObject().apply {
                                put("id", item.id).put("t", item.time).put("s", item.score)
                                when {
                                    item.origin != null ->
                                        put("k", "j")
                                            .put("from", item.origin.historyJson())
                                            .put("to", item.destination?.historyJson())
                                    item.destination != null -> put("k", "p").put("p", item.destination.historyJson())
                                    else -> put("k", "c").put("key", item.category).put("label", item.label)
                                }
                            },
                        )
                next[item.id] = cached
                append(cached.json)
            }
            append("]}")
        }
        cachedRecents = next
        storage[recentsKey] = payload
    }

    companion object {
        val roles = listOf("home", "work", "fav")
        const val MAX_TRIPS = 20
        /** [record] keeps the 8 newest plus 32 by weight. */
        const val MAX_RECENTS = 40
    }
}
