package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.NOT_READY
import app.omniroute.santiago.kante.PATHS_NOT_READY
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.asOriginRef
import app.omniroute.santiago.kante.asRef
import app.omniroute.santiago.kante.askWithin
import app.omniroute.santiago.kante.parseBuffer
import app.omniroute.santiago.live.retimeWalks
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.tracking.LiveTrip
import app.omniroute.santiago.tracking.applyTrips
import app.omniroute.santiago.tracking.key
import app.omniroute.santiago.tracking.tripKey
import com.google.protobuf.MessageLite
import com.google.protobuf.Parser
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.*
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import org.json.JSONArray
import org.json.JSONObject

private fun rule(name: String, value: Any) =
    Rules.ask(RuleName.JOIN, JSONObject().put(name, value)) ?: throw IOException("Join rules unavailable")

private fun fields(vararg values: Pair<String, Any?>) = JSONObject().apply { for ((k, v) in values) put(k, v) }

private fun JSONArray.indices() = 0 until length()

private suspend fun <T, R> Iterable<T>.inParallel(block: suspend (T) -> R): List<R> = coroutineScope {
    map { async { block(it) } }.awaitAll()
}

/** One search, scoped to the sheet. Only the on-device engine is reachable, even on a cache miss. */
internal class JoinPlanner(
    private val ask: suspend (String, ByteArray, Boolean) -> LocalEngine.Answer,
    private val now: () -> Double = EngineClock::engineNow,
) {
    private val gate = Semaphore(6)
    private val failed = AtomicInteger()
    /** What is still on its way: the timetable before the footpaths. 0: nothing. */
    private val notReady = AtomicInteger()

    private suspend fun <T : MessageLite> request(method: String, question: MessageLite, parser: Parser<T>): T? =
        gate.withPermit {
            if (failed.get() >= 6) return@withPermit null
            val answer = askWithin(9_000) { ask(method, question.toByteArray(), true) }
            when (answer) {
                is LocalEngine.Answer.Done,
                is LocalEngine.Answer.Refused -> failed.set(0)
                LocalEngine.Answer.Later -> {
                    notReady.set(NOT_READY)
                    failed.incrementAndGet()
                }
                LocalEngine.Answer.PathsLater -> {
                    notReady.compareAndSet(0, PATHS_NOT_READY)
                    failed.incrementAndGet()
                }
                else -> failed.incrementAndGet()
            }
            if (answer !is LocalEngine.Answer.Done) return@withPermit null
            answer.use { done ->
                if (method == "CachedRefresh" && !done.isLive) return@withPermit null
                parser.parseBuffer(done.buffer)
            }
        }

    private fun notThere(): IOException =
        notReady.get().let { if (it == 0) IOException("No cached plan") else KanteException(it, "Still loading.") }

    private suspend fun plan(query: PlanRequest): PlanResponse? = request("CachedPlan", query, PlanResponse.parser())

    private suspend fun trip(ride: RideLeg): Trip? {
        val query = TripRequest.newBuilder().setId(ride.tripId).setDate(ride.serviceDate).build()
        return request("GetTrip", query, Trip.parser())?.takeIf {
            it.tripId == ride.tripId && it.serviceDate == ride.serviceDate
        }
    }

    private suspend fun wayTo(query: PlanRequest, call: StopCall, target: JSONObject): Journey? {
        val by = target.getInt("by")
        val quay = call.quay
        suspend fun walk(from: PlaceRef): Walk? {
            val q =
                WalkRequest.newBuilder()
                    .setFrom(from)
                    .setTo(PlaceRef.newBuilder().setPos(quay.pos).setQuay(quay.id))
                    .setOptions(query.options)
                    .setTime(call.dep)
                    .build()
            return request("CachedWalk", q, Walk.parser())
        }
        if (target.getBoolean("walk")) {
            val path = walk(query.from)
            if (path != null) {
                val input = fields("by" to by, "walkS" to path.durationS, "maxWalkMin" to query.options.maxWalkMin)
                val access = rule("access", input) as JSONObject
                if (access.has("dep")) {
                    val start = access.getInt("dep")
                    return Journey.newBuilder()
                        .setDep(start)
                        .addLegs(path.joinLeg(WalkKind.WALK_KIND_ACCESS, start))
                        .build()
                }
            }
        }
        val q = query.toBuilder().setTo(PlaceRef.newBuilder().setId(quay.stationId).setPos(quay.pos))
        var deadline = by
        repeat(2) {
            val ways = plan(q.setTime(deadline).build())?.journeysList ?: return null
            val input = ways.map { way ->
                val rides = way.legsList.filter { it.hasRide() }.map { fields("cancelled" to it.ride.cancelled) }
                fields("dep" to way.dep, "transfers" to way.transfers, "rides" to JSONArray(rides))
            }
            val best = ways.getOrNull((rule("best", JSONArray(input)) as JSONObject).optInt("index", -1)) ?: return null
            val last = best.legsList.indexOfLast { it.hasRide() }
            val end = best.getLegs(last).ride.to
            if (quay.id.isNotBlank() && end.quay.id == quay.id) return best.feeder(last, null)
            val arr = end.arrival ?: end.departure ?: return null
            val path = walk(PlaceRef.newBuilder().setPos(end.quay.pos).setQuay(end.quay.id).build()) ?: return null
            val change = rule("change", fields("by" to by, "arr" to arr, "walkS" to path.durationS)) as JSONObject
            if (change.getBoolean("fits")) return best.feeder(last, path.joinLeg(WalkKind.WALK_KIND_TRANSFER, arr))
            deadline = change.getInt("by")
        }
        return null
    }

    private data class Found(val journey: Journey, val meet: JoinCall)

    private suspend fun ways(friend: Journey, query: PlanRequest): List<Found> {
        val indices = friend.legsList.indices.filter { friend.getLegs(it).hasRide() }
        val rides = indices.map { friend.getLegs(it).ride }
        val trips = rides.inParallel { trip(it) }
        val input = rides.mapIndexed { index, ride ->
            val calls =
                trips[index]?.callsList.orEmpty().map { c ->
                    fields(
                        "seq" to c.seq,
                        "dep" to c.dep.takeIf { c.hasDep() },
                        "skipped" to c.skipped,
                        "metres" to if (c.quay.hasPos()) metres(query.from.pos, c.quay.pos) else null,
                    )
                }
            fields(
                "from" to ride.from.seq,
                "to" to ride.to.seq,
                "stay" to ride.stayOnBoard,
                "calls" to JSONArray(calls),
            )
        }
        val calls =
            rule(
                "calls",
                fields("now" to now(), "marginS" to query.options.transferMarginS, "rides" to JSONArray(input)),
            )
                as JSONArray
        val theirs = JSONArray(rides.map { it.tripId })
        val until = friend.lastRideTime()
        return calls
            .indices()
            .inParallel { i ->
                val target = calls.getJSONObject(i)
                val r = target.getInt("ride")
                val trip = trips[r] ?: return@inParallel null
                val index = target.getInt("call")
                val call = trip.getCalls(index)
                val feeder = wayTo(query, call, target) ?: return@inParallel null
                val meet = if (target.getBoolean("own")) call else rides[r].from
                val keep =
                    fields(
                        "now" to now(),
                        "dep" to feeder.dep,
                        "at" to (meet.departure ?: meet.arrival ?: return@inParallel null),
                        "until" to until,
                        "theirs" to theirs,
                        "mine" to JSONArray(feeder.legsList.filter { it.hasRide() }.map { it.ride.tripId }),
                    )
                if (rule("keep", keep) != true) return@inParallel null
                val journey = joinedJourney(friend, indices[r], trip, index, feeder) ?: return@inParallel null
                Found(journey, JoinCall(rides[r].key, meet.seq))
            }
            .filterNotNull()
    }

    private suspend fun refresh(found: List<Found>, options: PlanOptions): List<JoinOption> {
        val batches = rule("batches", JSONArray(found.map { it.journey.legsCount })) as JSONArray
        return batches
            .indices()
            .inParallel { i ->
                val batch = batches.getJSONArray(i)
                val ways = batch.indices().map { found[batch.getInt(it)] }
                val q = RefreshRequest.newBuilder().addAllJourneys(ways.map { it.journey.asHeld(emptyMap()) }).build()
                val answer = request("CachedRefresh", q, RefreshResponse.parser())?.takeIf { it.realtime }
                val trips =
                    answer?.tripsList.orEmpty().associate {
                        tripKey(it.tripId, it.serviceDate) to LiveTrip(it, EngineClock.nowMs())
                    }
                ways.mapIndexedNotNull { j, way ->
                    val said = answer?.saidList?.getOrNull(j)?.takeIf { it.leave != 0 }
                    val journey =
                        if (said == null) way.journey
                        else applyTrips(way.journey, trips).saying(said).retimeWalks(options, trips.keys)
                    val meeting = way.meet.meeting(journey) ?: return@mapIndexedNotNull null
                    JoinOption(journey, meeting, checked = said != null)
                }
            }
            .flatten()
    }

    private fun rank(ways: List<JoinOption>, alone: List<JoinOption>): List<JoinOption> {
        fun facts(row: JoinOption) =
            fields(
                "dep" to row.journey.dep,
                "ride" to row.journey.legsList.any { it.hasRide() },
                "checked" to row.checked,
                "runs" to row.runs,
            )
        val together = ways.map { row ->
            val meeting = requireNotNull(row.meeting)
            facts(row)
                .put("at", meeting.at)
                .put("until", meeting.until)
                .put("transfers", row.journey.transfers)
                .put("walkM", row.journey.walkM)
        }
        val rows =
            rule(
                "rank",
                fields("now" to now(), "ways" to JSONArray(together), "alone" to JSONArray(alone.map(::facts))),
            )
                as JSONArray
        return rows.indices().map { index ->
            val row = rows.getJSONObject(index)
            if (row.has("solo")) alone[row.getInt("solo")]
            else {
                val way = ways[row.getInt("way")]
                way.copy(
                    meeting =
                        requireNotNull(way.meeting)
                            .copy(togetherS = row.getInt("togetherS"), extraS = row.getInt("extraS")),
                    offered = row.getBoolean("offered"),
                )
            }
        }
    }

    suspend fun routes(
        friend: Journey,
        start: Place,
        destination: Place,
        options: PlanOptions,
        lessOutside: Boolean,
    ): List<JoinOption> =
        withContext(Dispatchers.Default) {
            val query =
                PlanRequest.newBuilder()
                    .setFrom(start.asOriginRef())
                    .setTo(destination.asRef())
                    .setOptions(options)
                    .setTime(friend.arr)
                    .setArriveBy(true)
                    .build()
            val solo = async { plan(query) }
            val together = refresh(ways(friend, query), options)
            val alone = solo.await()
            if (together.isEmpty() && alone == null) {
                throw notThere()
            }
            val rows = rank(together, alone?.journeysList.orEmpty().map { JoinOption(it, checked = it.hasSaid()) })
            if (rows.isNotEmpty()) return@withContext rows
            val fromNow = choosing(query.toBuilder().clearTime().setArriveBy(false).build(), lessOutside)
            val later = plan(fromNow) ?: throw notThere()
            (later.journeysList + listOfNotNull(later.walkOnly.takeIf { later.hasWalkOnly() }))
                .map { JoinOption(it, checked = it.hasSaid()) }
                .filter { it.runs }
        }
}
