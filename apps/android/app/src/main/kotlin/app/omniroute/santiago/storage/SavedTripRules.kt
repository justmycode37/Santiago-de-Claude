package app.omniroute.santiago.storage

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.sharing.decodeSavedTrip
import app.omniroute.santiago.sharing.json
import org.json.JSONObject

internal fun SavedTrip.record() =
    JSONObject().put("id", id).put("j", trip.json()).put("dep", dep).put("arr", arr).put("t", time)

private fun JSONObject.bookmark() =
    SavedTrip(getString("id"), decodeSavedTrip(getJSONObject("j")), getInt("dep"), getInt("arr"), getLong("t"))

internal class TripBook(val items: List<SavedTrip>, val selected: SavedTrip?, val changed: Boolean)

/** Rust owns the full file. Only an absent key starts a new book, never a failed read. */
internal fun NativeStorage.book(op: String, now: Long, edit: JSONObject.() -> Unit): TripBook? =
    runCatching {
        val key = "saved-journeys-v1"
        val input = readString(key)
        val request =
            JSONObject()
                .put("format", "android")
                .put("raw", input ?: JSONObject.NULL)
                .put("now", now / 1000.0)
                .put("wall", System.currentTimeMillis() / 1000.0)
                .put("op", op)
                .apply(edit)
        val reply = Rules.ask(RuleName.SAVED_TRIPS, JSONObject().put("book", request)) as? JSONObject ?: return null
        val items = reply.getJSONArray("items")
        val book = TripBook(
            List(items.length()) { items.getJSONObject(it).bookmark() },
            reply.optJSONObject("selected")?.bookmark(),
            reply.getBoolean("changed"),
        )
        if (readString(key) != input) return null
        if (book.changed) this[key] = if (reply.getBoolean("empty")) null else reply.getString("raw")
        if (op == "cleanup" || op == "remove") {
            val ids = reply.getJSONArray("ids")
            cards.keep(List(ids.length()) { ids.getString(it) })
        }
        book
    }.getOrNull()
