package app.omniroute.santiago.now

import app.omniroute.santiago.journeys.swissZone
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.SavedTrip
import java.time.Instant
import java.time.LocalDate
import kante.v1.Coord
import kante.v1.Place
import org.json.JSONArray
import org.json.JSONObject

internal data class Target(val key: String, val place: Place, val recent: Recent? = null)

/** While Now is visible, keep surviving cards in place and append new destinations after them. */
internal fun List<Target>.keepingOrder(old: List<String>, pins: List<String>): List<Target> {
    if (old.isEmpty()) return this
    val cards = JSONArray()
    for (target in this) cards.put(JSONObject().put("id", target.key).put("pinned", target.key in pins))
    val order = JSONObject().put("old", JSONArray(old)).put("cards", cards)
    val indices = Rules.ask(RuleName.NOW, JSONObject().put("order", order)) as? JSONArray ?: return this
    return List(indices.length()) { this[indices.getInt(it)] }
}

internal data class Bookmark(
    val trip: SavedTrip,
    val minutes: Int?,
    val left: Boolean,
    val arrived: Boolean,
    val refresh: Int,
) {
    val key
        get() = "trip:" + trip.id
}

internal data class NowPage(
    val above: List<Bookmark>,
    val targets: List<Target>,
    val below: List<Bookmark>,
    val more: Int,
    val evening: LocalDate?,
)

internal fun JSONObject.number(key: String): Int? = if (isNull(key)) null else getInt(key)

internal fun askNow(kind: String, data: JSONObject) =
    Rules.ask(RuleName.NOW, JSONObject().put(kind, data)) as? JSONObject

/** Keep names and stored records in the app. The rule returns indices into these exact snapshots. */
internal fun nowPage(
    now: Int,
    here: Coord?,
    riding: Boolean,
    places: List<SavedPlace>,
    recents: List<Recent>,
    trips: List<SavedTrip>,
    pins: List<String>,
    all: Boolean,
): NowPage {
    val clock = Instant.ofEpochSecond(now.toLong()).atZone(swissZone)
    val targets = buildList {
        for (saved in places) {
            if (saved.role == "home" || saved.role == "work") add(Target(saved.role, saved.place))
        }
        for (item in recents) {
            val to = item.destination ?: continue
            add(Target("recent:" + item.id, to, item))
        }
    }
    fun Coord.point() = JSONArray().put(lat).put(lon)
    fun Place.end() = JSONObject().put("at", pos.point()).put("id", id.takeIf { it.isNotBlank() })
    fun pin(key: String) = pins.indexOf(key).takeIf { it >= 0 }
    val candidates = JSONArray()
    for (target in targets) {
        val item = target.recent
        candidates.put(
            target.place
                .end()
                .put("role", if (item == null) target.key else "recent")
                .put("from", item?.origin?.end())
                .put("backPin", item?.let { pin("return:" + it.id) })
                .put("t", item?.time)
                .put("score", item?.weight(now * 1000L)?.takeIf { it.isFinite() })
                .put("hour", item?.let { Instant.ofEpochMilli(it.time).atZone(swissZone).hour })
                .put("pinned", pin(target.key)),
        )
    }
    val saved = JSONArray()
    for (item in trips) {
        saved.put(
            item.trip.to.end().put("leave", item.dep).put("arrive", item.arr).put("pinned", pin("trip:" + item.id)),
        )
    }
    val page =
        askNow(
            "page",
            JSONObject()
                .put("now", now)
                .put("hour", clock.hour)
                .put("here", here?.point())
                .put("riding", riding)
                .put("places", candidates)
                .put("trips", saved)
                .put("all", all),
        ) ?: return NowPage(emptyList(), emptyList(), emptyList(), 0, null)
    fun bookmarks(group: String): List<Bookmark> {
        val list = page.getJSONArray(group)
        return List(list.length()) {
            val b = list.getJSONObject(it)
            Bookmark(
                trips[b.getInt("index")],
                b.number("minutes"),
                b.getBoolean("left"),
                b.getBoolean("arrived"),
                b.getInt("refresh"),
            )
        }
    }
    val shown = page.getJSONArray("targets")
    val back = page.getJSONArray("back").let { list -> List(list.length()) { list.getInt(it) }.toSet() }
    return NowPage(
        bookmarks("above"),
        List(shown.length()) {
            val index = shown.getInt(it)
            val target = targets[index]
            if (index in back) {
                val item = requireNotNull(target.recent)
                Target("return:" + item.id, requireNotNull(item.origin), item)
            } else target
        },
        bookmarks("below"),
        page.getInt("more"),
        page.number("evening")?.let { clock.toLocalDate().plusDays(it.toLong()) },
    )
}
