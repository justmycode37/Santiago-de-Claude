package app.omniroute.santiago.sports

import java.text.Normalizer
import java.time.DayOfWeek
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Lift busyness (src/extensions/ski/busy.ts, docs/ski.md): which lifts are open, from LiftRadar (https://liftradar.eu,
 * CC BY 4.0, from infosnow; it says only open or closed, about three times a day), and how long the wait at each one
 * probably is. No Swiss resort publishes its queues, so the waits are our own estimate and are shown as such.
 */
internal class RadarResort(
    val id: String,
    val country: String,
    val name: String,
    val lat: Double,
    val lon: Double,
    val linkedArea: String?,
)

internal class RadarLift(val name: String, val type: String, val status: String)

/** How far outside an area's box a resort's point may be: LiftRadar puts it at the village or the main base. */
private const val NEAR_M = 2000.0

/**
 * The LiftRadar resorts of one of our ski areas: linked to it, or (Swiss) located inside its box widened by about 2 km.
 */
internal fun resortsFor(info: AreaInfo, resorts: List<RadarResort>): List<RadarResort> {
    val dLat = NEAR_M / M_PER_DEG
    val dLon = dLat / cos(((info.south + info.north) / 2) * Math.PI / 180)
    return resorts.filter {
        it.linkedArea == info.id ||
            it.country == "ch" &&
                it.lon >= info.west - dLon &&
                it.lon <= info.east + dLon &&
                it.lat >= info.south - dLat &&
                it.lat <= info.north + dLat
    }
}

/** Words that say what a lift is, not which one: names in OpenStreetMap and LiftRadar differ most in these. */
private val GENERIC =
    ("bahn lift skilift sessellift sesselbahn gondelbahn gondel seilbahn luftseilbahn pendelbahn" +
            " standseilbahn kabinenbahn funicular funi chairlift chair gondola cable car telesiege telecabine teleski" +
            " telepherique tbar t bar de du la le les des d l und the")
        .split(' ')
        .toSet()
private val KINDS =
    mapOf(
        "chairlift" to listOf("chair_lift"),
        "drag_lift" to listOf("drag_lift", "t-bar", "j-bar", "platter", "rope_tow"),
        "gondola" to listOf("gondola", "mixed_lift"),
        "cable_car" to listOf("cable_car"),
        "funicular" to listOf("funicular"),
    )

/**
 * Dragged, a carpet, aerial or on rails: the same name in two of these is two lifts (a platter and the magic carpet
 * beside it).
 */
private val CLASS =
    mapOf(
        "drag_lift" to "drag",
        "t-bar" to "drag",
        "j-bar" to "drag",
        "platter" to "drag",
        "rope_tow" to "drag",
        "magic_carpet" to "carpet",
        "carpet" to "carpet",
        "chair_lift" to "air",
        "chairlift" to "air",
        "gondola" to "air",
        "mixed_lift" to "air",
        "cable_car" to "air",
        "funicular" to "rail",
    )
private const val MIN_DICE = .6
private val ROMAN = mapOf("i" to "1", "ii" to "2", "iii" to "3", "iv" to "4")
private val COMBINING = Regex("[\\u0300-\\u036f]")
private val REF_PREFIX = Regex("^[^•]{1,5}•")
private val NON_WORD = Regex("[^a-z0-9]+")

private fun words(name: String): Set<String> {
    val folded = COMBINING.replace(Normalizer.normalize(name.lowercase(), Normalizer.Form.NFKD), "")
    return REF_PREFIX.replace(folded, "")
        .split(NON_WORD)
        .filter { it.isNotEmpty() && it !in GENERIC }
        .map { w -> if (w.all { it in '0'..'9' }) w.toBigInteger().toString() else ROMAN[w] ?: w }
        .toSet()
}

/** A name's numbers ("Plateau Rosa 3": "3"): two names that both have them and differ are two lifts. */
private fun numbers(ws: Set<String>) = ws.filter { w -> w.all { it in '0'..'9' } }.sorted().joinToString(",")

/**
 * For each of our lifts, the index in `theirs` of the same lift, or -1 (docs/ski.md: the words two names share, Dice ≥
 * 0.6).
 */
internal fun matchLifts(ours: List<Lift>, theirs: List<RadarLift>): IntArray {
    val tw = theirs.map { words(it.name) }
    class Pair(val i: Int, val j: Int, val both: Double, val kind: Int, val dice: Double)
    val pairs = ArrayList<Pair>()
    for ((i, o) in ours.withIndex()) {
        if (o.name.isEmpty() || o.joined) continue
        val ow = words(o.name)
        val on = numbers(ow)
        for ((j, w) in tw.withIndex()) {
            val tn = numbers(w)
            if (on.isNotEmpty() && tn.isNotEmpty() && on != tn) continue
            val both = ow.count { it in w }
            val dice = 2.0 * both / (ow.size + w.size)
            val kind = if (KINDS[theirs[j].type]?.contains(o.kind) == true) 1 else 0
            val a = CLASS[o.kind]
            val b = CLASS[theirs[j].type]
            if (dice >= MIN_DICE && !(a != null && b != null && a != b)) {
                pairs.add(Pair(i, j, both.toDouble() / min(ow.size, w.size), kind, dice))
            }
        }
    }
    val sorted =
        pairs.sortedWith(
            compareByDescending<Pair> { it.both }.thenByDescending { it.kind }.thenByDescending { it.dice },
        )
    val out = IntArray(ours.size) { -1 }
    val used = HashSet<Int>()
    for (p in sorted) if (out[p.i] < 0 && used.add(p.j)) out[p.i] = p.j
    // a piece that goes on from another of the same lift (joined) is that lift
    var again = true
    while (again) {
        again = false
        for ((i, o) in ours.withIndex()) {
            if (!o.joined || out[i] >= 0) continue
            val from = ours.indexOfFirst { q ->
                q.name == o.name &&
                    q.kind == o.kind &&
                    q.line.lastLon == o.line.firstLon &&
                    q.line.lastLat == o.line.firstLat
            }
            if (from >= 0 && out[from] >= 0) {
                out[i] = out[from]
                again = true
            }
        }
    }
    return out
}

/**
 * How old a resort's open-or-closed may be: LiftRadar reads infosnow about three times a day, and has gone a day
 * without.
 */
internal const val STALE_MS = 12 * 3_600_000L

/** Whether LiftRadar's `updated_at` is recent enough to show and to route by (no time, or a bad one: not). */
internal fun isFresh(updated: String?, now: Long = System.currentTimeMillis()): Boolean {
    val t = parseInstant(updated) ?: return false
    return now - t < STALE_MS
}

internal fun parseInstant(text: String?): Long? =
    if (text == null) null
    else
        runCatching { Instant.parse(text).toEpochMilli() }.getOrNull()
            ?: runCatching { java.time.OffsetDateTime.parse(text).toInstant().toEpochMilli() }.getOrNull()

internal const val RADAR_TTL_MS = 3_600_000L
internal const val RETRY_MS = 5 * 60_000L

/**
 * Until when a read of an area's lifts is kept: an hour, and no longer than its oldest resort's status is fresh; a read
 * that failed: 5 minutes.
 */
internal fun keepUntil(now: Long, updated: List<String>?): Long =
    if (updated == null) now + RETRY_MS
    else updated.fold(now + RADAR_TTL_MS) { acc, u -> min(acc, (parseInstant(u) ?: 0L) + STALE_MS) }

/** The wait at a lift's busiest (a weekday morning out of the holidays), minutes. */
private val PEAK_MIN =
    mapOf(
        "cable_car" to 12.0,
        "gondola" to 10.0,
        "mixed_lift" to 10.0,
        "funicular" to 10.0,
        "chair_lift" to 7.0,
        "drag_lift" to 4.0,
        "t-bar" to 4.0,
        "j-bar" to 4.0,
        "platter" to 4.0,
        "rope_tow" to 1.0,
        "magic_carpet" to 1.0,
    )

/**
 * The day, (hour, share of the peak): open 08:15–16:30, everyone up at 9–10:30, empty at lunch, a smaller rise after.
 */
private val DAY =
    listOf(
        8.25 to .3,
        9.0 to .9,
        10.0 to 1.0,
        10.5 to .8,
        11.5 to .4,
        12.5 to .2,
        13.5 to .5,
        14.0 to .55,
        15.0 to .3,
        16.5 to .1,
    )
internal val ZURICH: ZoneId = ZoneId.of("Europe/Zurich")

/** Estimated wait at a lift, minutes (0 when the lifts are shut for the day), by the Swiss date and time. */
internal fun estimateWait(kind: String, at: ZonedDateTime): Int {
    val z = at.withZoneSameInstant(ZURICH)
    val h = z.hour + z.minute / 60.0
    if (h < DAY.first().first || h > DAY.last().first) return 0
    val k = DAY.indexOfFirst { it.first >= h }
    val (t1, f1) = DAY[k]
    val (t0, f0) = DAY[max(0, k - 1)]
    val share = if (t1 == t0) f1 else f0 + (f1 - f0) * (h - t0) / (t1 - t0)
    // Swiss sports holidays fill February; Christmas to Epiphany everyone is on the slopes
    val peak =
        z.monthValue == 2 || (z.monthValue == 12 && z.dayOfMonth >= 24) || (z.monthValue == 1 && z.dayOfMonth <= 6)
    val weekend = z.dayOfWeek == DayOfWeek.SATURDAY || z.dayOfWeek == DayOfWeek.SUNDAY
    val m = (PEAK_MIN[kind] ?: 5.0) * share * (if (weekend) 1.6 else 1.0) * (if (peak) 1.4 else 1.0)
    return min(25, max(1, m.roundToInt()))
}

/** Whether each of an area's lifts is open, by its index (null: LiftRadar does not have it), and as of when. */
class LiftStatus(
    val open: List<Boolean?>,
    val updated: String,
    val reports: List<String?> = List(open.size) { updated },
)

/** Each lift's wait for the router, seconds: closed ones left out (infinity), the others the estimate. */
internal fun liftWaits(area: Area, status: LiftStatus?, at: ZonedDateTime = ZonedDateTime.now(ZURICH)): DoubleArray =
    DoubleArray(area.lifts.size) { i ->
        if (status?.open?.getOrNull(i) == false) Double.POSITIVE_INFINITY
        else estimateWait(area.lifts[i].kind, at) * 60.0
    }

/** A lift's line: open or closed, the wait, and where that comes from. */
internal fun liftBusyLine(
    area: Area,
    i: Int,
    status: LiftStatus?,
    at: ZonedDateTime = ZonedDateTime.now(ZURICH),
): String {
    val l = area.lifts[i]
    val open = status?.open?.getOrNull(i)
    val wait = estimateWait(l.kind, at)
    val text =
        when {
            open == false -> "Closed"
            // a piece that goes on from the one below (joined): its wait was at the bottom, as the router counts it
            l.joined ->
                listOf(if (open == true) "Open" else "", "no second wait: it goes on from the piece below")
                    .filter { it.isNotEmpty() }
                    .joinToString(" · ")
            else ->
                listOf(
                        if (open == true) "Open" else "",
                        if (wait > 0) "about $wait min wait (estimate)"
                        else if (open == true) "" else "outside the usual opening hours",
                    )
                    .filter { it.isNotEmpty() }
                    .joinToString(" · ")
        }
    return text.replaceFirstChar { it.uppercase() }
}

/** A way to read LiftRadar's JSON: the parsed value, or null when it cannot be read (status, network, bad JSON). */
internal fun interface JsonFetcher {
    suspend fun get(url: String): Any?
}

/**
 * Reads LiftRadar for ski areas: its index of resorts about every hour, each area's resorts' lifts matched to ours by
 * name. A read that fails is tried again 5 minutes later, not at every call; a status more than 12 hours old is not
 * used.
 */
internal class LiftRadar(private val fetcher: JsonFetcher, private val clock: () -> Long = System::currentTimeMillis) {
    private var index: List<RadarResort>? = null
    private var indexUntil = 0L

    private class Kept(val until: Long, val status: LiftStatus?)

    private val kept = HashMap<String, Kept>()

    /** The status of the area's lifts, or null: LiftRadar has none of its resorts, none fresh, or cannot be read. */
    suspend fun status(info: AreaInfo, area: Area): LiftStatus? {
        val now = clock()
        kept[info.id]
            ?.takeIf { now < it.until }
            ?.let {
                return it.status
            }
        val resorts = resorts(now)
        if (resorts == null) {
            kept[info.id] = Kept(now + RETRY_MS, null)
            return null
        }
        var failed = false
        val details = ArrayList<Pair<String, List<RadarLift>>>()
        for (r in resortsFor(info, resorts)) {
            val head = fetcher.get("$RADAR/json/${r.country}/${r.id}.json") as? Map<*, *>
            val path = head?.get("details") as? String
            val body =
                if (path != null && !path.contains("://")) fetcher.get(RADAR + "/" + path.trimStart('/')) as? Map<*, *>
                else null
            if (body == null) {
                failed = true
                continue
            }
            val updated = body["updated_at"] as? String
            val lifts =
                (body["lifts"] as? List<*>)?.mapNotNull { e ->
                    val m = e as? Map<*, *> ?: return@mapNotNull null
                    RadarLift(
                        m["name"] as? String ?: return@mapNotNull null,
                        m["type"] as? String ?: "",
                        m["status"] as? String ?: "",
                    )
                }
            // (older than 12 hours: only the waits, estimated)
            if (updated != null && lifts != null && isFresh(updated, now)) details.add(updated to lifts)
        }
        val until = min(keepUntil(now, details.map { it.first }), if (failed) keepUntil(now, null) else Long.MAX_VALUE)
        if (details.isEmpty()) {
            kept[info.id] = Kept(until, null)
            return null
        }
        val theirs = details.flatMap { it.second }
        val matched = matchLifts(area.lifts, theirs)
        // 'unknown', 'preparation' …: not known to be either
        val open = matched.map { k ->
            if (k < 0) null
            else
                when (theirs[k].status) {
                    "open" -> true
                    "closed" -> false
                    else -> null
                }
        }
        val oldest = details.map { it.first }.minByOrNull { parseInstant(it) ?: 0L }!!
        val times = details.flatMap { (updated, lifts) -> List(lifts.size) { updated } }
        return LiftStatus(open, oldest, matched.map { times.getOrNull(it) }).also { kept[info.id] = Kept(until, it) }
    }

    private suspend fun resorts(now: Long): List<RadarResort>? {
        index
            ?.takeIf { now < indexUntil }
            ?.let {
                return it
            }
        val j = fetcher.get("$RADAR/json/index.json") as? Map<*, *>
        val list =
            (j?.get("resorts") as? List<*>)?.mapNotNull { e ->
                val m = e as? Map<*, *> ?: return@mapNotNull null
                val loc = m["location"] as? Map<*, *> ?: return@mapNotNull null
                RadarResort(
                    m["id"] as? String ?: return@mapNotNull null,
                    m["country"] as? String ?: return@mapNotNull null,
                    m["name"] as? String ?: "",
                    loc["lat"] as? Double ?: return@mapNotNull null,
                    loc["lon"] as? Double ?: return@mapNotNull null,
                    m["linked_area"] as? String,
                )
            }
        if (list == null) {
            indexUntil = now + RETRY_MS
            return index
        }
        index = list
        indexUntil = now + RADAR_TTL_MS
        return list
    }

    companion object {
        const val RADAR = "https://liftradar.eu"
    }
}
