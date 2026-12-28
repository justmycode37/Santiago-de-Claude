package app.omniroute.santiago.now

import app.omniroute.santiago.journeys.swissZone
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.sharing.shareTo
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.SavedTrip
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.storage.samePlace
import java.time.Instant
import java.time.LocalDate
import kante.v1.Coord
import kante.v1.Place
import org.json.JSONArray
import org.json.JSONObject

internal data class Target(val key: String, val place: Place, val recent: Recent? = null)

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

internal fun askNow(kind: String, data: JSONObject) = Rules.ask("now", JSONObject().put(kind, data)) as? JSONObject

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
            val back = here != null && metres(here, to.pos) < 250
            val end = if (back) item.origin ?: continue else to
            add(Target((if (back) "return:" else "recent:") + item.id, end, item))
        }
    }
    val groups = mutableListOf<Place>()
    fun group(p: Place): Int {
        val found = groups.indexOfFirst { samePlace(it, p) || metres(it.pos, p.pos) < 150 }
        if (found >= 0) return found
        groups.add(p)
        return groups.lastIndex
    }
    fun pin(key: String) = pins.indexOf(key).takeIf { it >= 0 }
    val candidates = JSONArray()
    for (target in targets) {
        val item = target.recent
        candidates.put(
            JSONObject()
                .put("role", if (item == null) target.key else "recent")
                .put("group", group(target.place))
                .put("metres", here?.let { metres(it, target.place.pos) })
                .put("score", item?.weight(now * 1000L)?.takeIf { it.isFinite() })
                .put("hour", item?.let { Instant.ofEpochMilli(it.time).atZone(swissZone).hour })
                .put("pinned", pin(target.key)),
        )
    }
    val saved = JSONArray()
    for (trip in trips) {
        saved.put(
            JSONObject()
                .put("leave", trip.dep)
                .put("arrive", trip.arr)
                .put("group", group(shareTo(trip.share)))
                .put("pinned", pin("trip:" + trip.id)),
        )
    }
    val page =
        askNow(
            "page",
            JSONObject()
                .put("now", now)
                .put("hour", clock.hour)
                .put("riding", riding)
                .put("places", candidates)
                .put("trips", saved)
                .put("all", all),
        )
            // A debug build without the native library can still open its saved records.
            ?: return NowPage(
                emptyList(),
                targets.filter { it.recent == null },
                trips.map { Bookmark(it, null, false, false, 0) },
                0,
                null,
            )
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
    return NowPage(
        bookmarks("above"),
        List(shown.length()) { targets[shown.getInt(it)] },
        bookmarks("below"),
        page.getInt("more"),
        page.number("evening")?.let { clock.toLocalDate().plusDays(it.toLong()) },
    )
}
