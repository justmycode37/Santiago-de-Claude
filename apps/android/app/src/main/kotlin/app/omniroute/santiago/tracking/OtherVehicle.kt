package app.omniroute.santiago.tracking

import kante.v1.BBox
import kante.v1.Journey
import kante.v1.PlanResponse
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.max
import kotlin.math.min
import org.json.JSONArray
import org.json.JSONObject

/** Execute the local trip lookups selected by the shared ride rules. */
internal object NearbyTrips {
    /** A vehicle picked: its trip, metres from you to its way, and the way it goes (deg). */
    data class Pick(val tripId: String, val serviceDate: String, val d: Double, val heading: Double?)

    /**
     * What picks() found: the trips to ask for (best first), and whether too many go your way right beside you to look
     * at all of them (a station's throat).
     */
    data class Picked(val picks: List<Pick>, val crowded: Boolean)

    /** Half the side of the box to ask about (m): two minutes of travel at your speed, 900 m to 3 km. */
    fun halfFor(speedMs: Double): Double = min(3000.0, max(900.0, speedMs * 120))

    fun boxAround(here: LL, halfM: Double): BBox {
        val sw = GpsFilter.offset(here, -halfM, -halfM)
        val ne = GpsFilter.offset(here, halfM, halfM)
        return BBox.newBuilder().setSouthWest(sw.coord()).setNorthEast(ne.coord()).build()
    }

    fun picks(here: LL, heading: Double?, vehicles: List<Vehicle>, max: Int): Picked {
        val point = RideDetect::point
        val rows = vehicles.filter { it.hasFrom() && it.hasTo() }
        val facts = rows.map { v ->
            JSONObject()
                .put("key", tripKey(v.tripId, v.serviceDate))
                .put("extra", v.extra)
                .put("from", point(v.from.ll()))
                .put("to", point(v.to.ll()))
                .put("point", if (v.hasPoint()) point(v.point.ll()) else null)
                .put("next", if (v.onward.hasTo()) point(v.onward.to.ll()) else null)
                .put("heading", if (v.hasHeading()) v.heading else null)
                .put("path", v.way.path)
                .put("onward", v.onward.way.path)
                .put("behind", v.behind.path)
        }
        val out =
            RideDetect.pick(
                JSONObject()
                    .put("here", point(here))
                    .put("heading", heading)
                    .put("vehicles", JSONArray(facts))
                    .put("limit", max),
            ) ?: return Picked(emptyList(), false)
        val picks = out.getJSONArray("picks")
        return Picked(
            List(picks.length()) {
                val row = picks.getJSONObject(it)
                val v = rows[row.getInt("index")]
                Pick(
                    v.tripId,
                    v.serviceDate,
                    row.getDouble("d"),
                    if (row.isNull("heading")) null else row.getDouble("heading"),
                )
            },
            out.getBoolean("crowded"),
        )
    }

    /**
     * A trip of the engine (GetTrip) as the ride rules take it. Where its way and its stops are, and whether anybody
     * can be placed on it at all, is worked out there.
     */
    fun candidateOf(trip: Trip): JSONObject {
        fun time(has: Boolean, at: Int) = if (has) Integer.toUnsignedLong(at) else null
        val calls =
            trip.callsList.map { c ->
                JSONObject()
                    .put("seq", c.seq)
                    .put("arr", time(c.hasArr(), c.arr))
                    .put("dep", time(c.hasDep(), c.dep))
                    .put("skipped", c.skipped)
                    .put("station", c.quay.stationId)
                    .put("ll", if (c.quay.hasPos()) RideDetect.point(c.quay.pos.ll()) else null)
            }
        return JSONObject()
            .put("key", tripKey(trip.tripId, trip.serviceDate))
            .put("live", isLive(if (trip.hasLiveInfo()) trip.liveInfo else null, trip.live))
            .put(
                "trip",
                JSONObject()
                    .put("line", RideDetect.lineKey(trip.line))
                    .put("cancelled", trip.cancelled)
                    .put("path", trip.path)
                    .put("pathAt", JSONArray(trip.pathAtList))
                    .put("calls", JSONArray(calls)),
            )
    }
}

/**
 * "Looks like you are on the 10: update route?" The shared session decides. This holds its state and turns the trips
 * into its questions.
 */
internal class OtherVehicleDetector {
    data class Look(val id: Long, val center: LL, val heading: Double?, val half: Double)

    data class Proposal(val id: Long, val match: RideDetect.Match)

    data class Check(
        val decision: RideDetect.Decision? = null,
        val proposal: Proposal? = null,
        val hit: Boolean = false,
        val look: Look? = null,
        /**
         * They are on the vehicle found in place of the one planned for this ride of the journey (its place in them).
         */
        val replace: Int? = null,
    ) {
        val moving = decision != null
        val settled = decision is RideDetect.Decision.Planned && decision.strong
    }

    private var state: String? = null
    private var ticket: Long? = null
    var other = false
        private set

    var held: Long? = null
        private set

    private fun event(kind: String) = JSONObject().put("kind", kind).put("state", state)

    private fun send(
        e: JSONObject,
        now: Long = held ?: 0,
        fixes: List<Fix> = emptyList(),
        cands: List<JSONObject> = emptyList(),
        crowded: Boolean = false,
    ) =
        RideDetect.watch(e, now, fixes, cands, crowded)?.also {
            state = it.getString("state")
            ticket = if (it.isNull("offer")) null else it.getLong("offer")
            held = if (it.isNull("heldAt")) null else it.getLong("heldAt")
            other = it.getBoolean("other")
        }

    fun reset() {
        state = null
        send(event("tick"))
    }

    fun clockChanged() {
        send(event("clock"))
    }

    fun routingChanged() {
        send(event("routing"))
    }

    /** Another way is planned: one still being planned from a vehicle must not come on top of it. */
    fun superseded() {
        send(event("cancel"))
    }

    /** The same trip goes on by another journey. What was declined stays so. */
    fun replanned() {
        send(event("replan"))
    }

    /** No lookup or plan is under way any more. */
    fun pause() {
        send(event("suspend"))
    }

    fun dismiss(key: String) {
        send(event("dismiss").put("key", key))
    }

    fun tick(now: Long) {
        send(event("tick"), now)
    }

    /**
     * Takes the offer [id], if it is still the one on offer. [way]: the journey planned for it since, taken only if it
     * is a sensible one beside the trip's [end]; the offer stays otherwise.
     */
    fun take(id: Long, now: Long, way: Journey? = null, end: Long? = null): RideTaken {
        val e = event("take").put("id", id).put("end", end).put("way", way?.let { way(it) })
        val out = send(e, now) ?: return RideTaken.GONE
        return when {
            out.getBoolean("switch") -> RideTaken.TAKEN
            out.getBoolean("rejected") -> RideTaken.TOO_LATE
            else -> RideTaken.GONE
        }
    }

    fun looked(id: Long, ok: Boolean, now: Long) =
        send(event("looked").put("id", id).put("ok", ok), now)?.getBoolean("accepted") == true

    fun planned(id: Long, j: Journey?, end: Long?, now: Long, active: Boolean, down: Boolean): Boolean {
        val e =
            event("planned")
                .put("id", id)
                .put("active", active)
                .put("end", end)
                .put("way", j?.let { way(it) })
                .put("down", down)
        return send(e, now) != null && ticket == id
    }

    fun check(
        fixes: List<Fix>,
        planned: List<RideDetect.Candidate>,
        near: List<JSONObject>,
        nearOk: Boolean,
        crowded: Boolean,
        now: Long,
        active: Boolean = true,
        available: Boolean = false,
    ): Check {
        val mine = planned.map { it.json() }
        val cands = if (nearOk) mine + near else mine
        val rides = planned.map {
            JSONObject()
                .put("keys", JSONArray().put(it.key))
                .put("continues", it.continues)
                .put("exit", it.stops.lastOrNull()?.seq ?: Int.MAX_VALUE)
                .put("got", it.got)
                .put("line", it.line)
                .put("stations", JSONArray(it.stations))
        }
        val e =
            event("observe")
                .put("direct", true)
                .put("rides", JSONArray(rides))
                .put("active", active)
                .put("available", available)
        val out = send(e, now, fixes, cands, nearOk && crowded) ?: return Check()
        val d = out.optJSONObject("decision")?.let { RideDetect.decision(it) }
        val proposal =
            if (d is RideDetect.Decision.Ride && !out.isNull("plan")) Proposal(out.getLong("plan"), d.match) else null
        val look =
            out.optJSONObject("look")?.let {
                val p = it.getJSONArray("center")
                Look(
                    it.getLong("id"),
                    LL(p.getDouble(1), p.getDouble(0)),
                    if (it.isNull("heading")) null else it.getDouble("heading"),
                    it.getDouble("half"),
                )
            }
        return Check(d, proposal, out.getBoolean("hit"), look, out.optJSONArray("replace")?.getInt(0))
    }

    companion object {
        private fun way(j: Journey): JSONObject {
            val rides = j.legsList.filter { it.hasRide() }.map { it.ride }
            val first = rides.firstOrNull()
            val second = rides.getOrNull(1)
            fun point(c: kante.v1.StopCall) =
                c.quay.takeIf { it.hasPos() }?.pos?.ll()?.let { JSONArray().put(it.lon).put(it.lat) }
            val onward = second?.let { listOf(it.from) + it.intermediateList + it.to }.orEmpty()
            return JSONObject()
                .put("arrival", secs(j.arr))
                .put("exit", first?.to?.seq)
                .put("through", second?.stayOnBoard == true)
                .put("from", first?.let { point(it.from) })
                .put("onward", JSONArray(onward.mapNotNull(::point)))
        }

        /** The journey of a plan from on board to take: the earliest arrival of those that have a ride. */
        fun best(r: PlanResponse): Journey? =
            r.journeysList.filter { j -> j.legsList.any { it.hasRide() } }.minByOrNull { secs(it.arr) }
    }
}
