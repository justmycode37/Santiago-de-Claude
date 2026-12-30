package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kante.v1.LiveState
import kante.v1.ObservedKind
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kotlin.math.max
import kotlin.math.min
import org.json.JSONArray
import org.json.JSONObject

// The followed journey and the vehicle the traveller sits in (OwnVehicle.kt): which ride it is to be, and the word
// "Get off now". Pure: Follow keeps the state, the booking and the clock.

/** So many stops before the one where they get on and after the one where they get off are known too. */
private const val STOPS_BEFORE = 3
private const val STOPS_AFTER = 1

private val StopCall.expectedArr: Long?
    get() = arrMs()?.div(1000)

/** Seen at one of its stops within the last minutes: it is not a quarter of an hour elsewhere. */
private fun wasSeen(trip: Trip): Boolean {
    if (!trip.hasLiveInfo()) return false
    val i = trip.liveInfo
    return !i.inaccurate &&
        !i.congestion &&
        i.hasAgeS() &&
        i.ageS <= 300 &&
        (i.state == LiveState.LIVE_STATE_OBSERVED ||
            (i.state == LiveState.LIVE_STATE_PREDICTED &&
                i.hasObservedSeq() &&
                i.observedKind != ObservedKind.OBSERVED_KIND_UNSPECIFIED))
}

private fun hopsOf(calls: List<StopCall>, path: List<LL>, at: List<Int>): List<OwnHop> {
    val hasWay =
        path.size > 1 &&
            at.size == calls.size &&
            at.all { it in path.indices } &&
            at.zipWithNext().all { it.first <= it.second }
    val stops = calls.indices.filter { !calls[it].skipped && calls[it].quay.hasPos() }
    var last = Long.MIN_VALUE
    return stops.zipWithNext().mapNotNull { (a, b) ->
        val dep = calls[a].depMs()?.div(1000) ?: return@mapNotNull null
        val arr = calls[b].expectedArr ?: return@mapNotNull null
        val leaves = max(dep, last)
        last = max(arr, leaves)
        OwnHop(
            from = calls[a].quay.pos.ll(),
            to = calls[b].quay.pos.ll(),
            dep = leaves,
            arr = last,
            seq = calls[b].seq,
            path = if (hasWay && at[b] > at[a]) path.subList(at[a], at[b] + 1) else emptyList(),
            onRequest = calls[b].onRequest,
        )
    }
}

/** The first of the rides that are one with [r]: a train that goes on under another number. */
internal fun TripModel.chainOf(r: RideStep): List<RideStep> {
    var a = r.index
    while ((steps[a] as RideStep).leg.stayOnBoard && steps.getOrNull(a - 1) is RideStep) a--
    return (a..journey.exitIndex(r.index)).map { steps[it] as RideStep }
}

/**
 * The ride that they are in, or get into next: [key] is the vehicle they sit in, [from] the step they are on, [off] the
 * step they have got off from (-1: none).
 */
internal fun TripModel.ownRide(key: String?, from: Int, off: Int, now: Long): RideStep? {
    val ahead = rides.filter { it.index > off }
    val ride = ahead.firstOrNull { key != null && it.leg.key == key } ?: ahead.firstOrNull { it.index >= from }
    val chain = chainOf(ride ?: return null)
    return chain.firstOrNull { (it.t1 ?: Long.MAX_VALUE) > now } ?: chain.last()
}

/**
 * The plan told of a ride: by its trip as the engine answered it last, else as it was planned ([leg]). Never by the
 * times that its vehicle's place made.
 */
internal fun TripModel.ownPlan(r: RideStep, leg: RideLeg, trip: Trip?, decode: (String) -> List<LL>): OwnPlan? {
    val had = trip?.takeIf { tripKey(it.tripId, it.serviceDate) == leg.key && it.pathAtCount == it.callsCount }
    val a = had?.callsList?.indexOfFirst { it.seq == leg.from.seq } ?: -1
    val b = had?.callsList?.indexOfLast { it.seq == leg.to.seq } ?: -1
    var hops = emptyList<OwnHop>()
    if (had != null && a >= 0 && b > a) {
        val span = max(0, a - STOPS_BEFORE)..min(had.callsCount - 1, b + STOPS_AFTER)
        hops = hopsOf(had.callsList.slice(span), decode(had.path), had.pathAtList.slice(span))
    }
    val isTrip = hops.isNotEmpty()
    val calls = listOf(leg.from) + leg.intermediateList + leg.to
    if (!isTrip) hops = hopsOf(calls, decode(leg.path), leg.pathAtList)
    if (hops.isEmpty()) return null
    val before = (steps.getOrNull(r.index - 1) as? RideStep)?.takeIf { leg.stayOnBoard }
    return OwnPlan(
        id = leg.key,
        hops = hops,
        mode = leg.line.mode,
        length = lengthOf(leg.line),
        isLive =
            if (isTrip) isLive(if (had!!.hasLiveInfo()) had.liveInfo else null, had.live) else calls.any { it.live },
        follows = before?.leg?.key,
        isSure = isTrip && wasSeen(had!!),
        from = leg.from.seq,
        to = leg.to.seq,
    )
}

/** What is known of one ride that they are to get off. Times are seconds on the engine's clock. */
internal data class GetOffLook(
    val key: String,
    val leg: Int,
    val arrivesS: Double,
    val isAhead: Boolean,
    val wasOn: Boolean,
    val isThere: Boolean,
    val isFar: Boolean,
    /** From the stop before theirs to theirs, all in all (m/s). */
    val usual: Double? = null,
)

internal data class GetOffOrder(val key: String, val cancel: Boolean, val atS: Double?)

/** The second notice of each ride (engine/rust/crates/rules/src/get_off.rs). [state] is kept as it is given. */
internal class GetOffNow(var state: String? = null) {
    /** What is booked now, by the key of its look (s, the engine's clock). */
    var booked: Map<String, Double> = emptyMap()
        private set

    /**
     * Those whose time has come, asked before each [sync]. If the phone slept past it, only what still holds; the rest
     * is as if it had never been booked.
     */
    fun come(looks: List<GetOffLook>, nowS: Double): List<GetOffLook> {
        if (state == null) return emptyList()
        val reply = ask("due", looks, nowS) ?: return emptyList()
        state = reply.getJSONObject("state").toString()
        val due = reply.getJSONArray("due")
        return List(due.length()) { k -> looks.first { it.key == due.getString(k) } }
    }

    private fun ask(name: String, looks: List<GetOffLook>, nowS: Double): JSONObject? {
        val all = JSONArray()
        for (l in looks) {
            val look =
                JSONObject()
                    .put("key", l.key)
                    .put("arrives", l.arrivesS)
                    .put("isAhead", l.isAhead)
                    .put("wasOn", l.wasOn)
                    .put("isThere", l.isThere)
                    .put("isFar", l.isFar)
            all.put(look)
        }
        val q = JSONObject().put("looks", all).put("now", nowS)
        state?.let { s -> runCatching { JSONObject(s) }.getOrNull()?.let { q.put("state", it) } }
        return Rules.ask(RuleName.GET_OFF, JSONObject().put(name, q)) as? JSONObject
    }

    fun sync(looks: List<GetOffLook>, nowS: Double): List<GetOffOrder> {
        val said = ask("sync", looks, nowS) ?: return emptyList()
        val next = said.getJSONObject("state")
        state = next.toString()
        booked = buildMap {
            for (key in next.keys()) {
                val r = next.getJSONObject(key)
                if (!r.optBoolean("isOff")) put(key, r.getDouble("fire"))
            }
        }
        val orders = said.getJSONArray("orders")
        return List(orders.length()) { k ->
            val o = orders.getJSONObject(k)
            val book = o.optJSONObject("book")
            if (book == null) GetOffOrder(o.getJSONObject("cancel").getString("key"), cancel = true, atS = null)
            else
                GetOffOrder(
                    book.getString("key"),
                    cancel = false,
                    atS = if (book.isNull("at")) null else book.getDouble("at"),
                )
        }
    }
}

/** Native labels and the alarm key are attached to the follower's exit decisions. */
internal fun TripModel.getOffLooks(view: JSONObject): List<GetOffLook> {
    val exits = view.getJSONArray("exits")
    return List(exits.length()) { index ->
        val x = exits.getJSONObject(index)
        val r = steps[x.getInt("i")] as RideStep
        GetOffLook(
            key = "${r.leg.key}|${r.leg.to.seq}",
            leg = r.index,
            arrivesS = x.getDouble("arrives") / 1000.0,
            isAhead = x.getBoolean("isAhead"),
            wasOn = x.getBoolean("wasOn"),
            isThere = x.getBoolean("isThere"),
            isFar = x.getBoolean("isFar"),
            usual = if (x.isNull("usual")) null else x.getDouble("usual"),
        )
    }
}
