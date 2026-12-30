package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.JoinWire
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.NOT_READY
import app.omniroute.santiago.kante.PATHS_NOT_READY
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

private fun <T : Any> T?.requiredForJoin(): T = this ?: throw IOException("Join rules unavailable")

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

    private suspend fun wayTo(query: PlanRequest, call: StopCall, target: JoinWire.Stop): Journey? {
        val by = target.by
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
        if (target.walk) {
            val path = walk(query.from)
            if (path != null) {
                val access =
                    JoinWire.Access(
                        by = by,
                        walkS = path.durationS.toLong(),
                        maxWalkMin = query.options.maxWalkMin.toDouble(),
                    )
                JoinWire.access(access).requiredForJoin().dep?.let { dep ->
                    val start = dep.toInt()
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
            val ways = plan(q.setTime(deadline.toInt()).build())?.journeysList ?: return null
            val input = ways.map { way ->
                JoinWire.Feeder(
                    dep = way.dep.toLong(),
                    transfers = way.transfers.toLong(),
                    rides = way.legsList.filter { it.hasRide() }.map { JoinWire.Leg(cancelled = it.ride.cancelled) },
                )
            }
            val selection = JoinWire.best(JoinWire.Best(ways = input)).requiredForJoin()
            val best = ways[selection.index ?: return null]
            val last = best.legsList.indexOfLast { it.hasRide() }
            val end = best.getLegs(last).ride.to
            if (quay.id.isNotBlank() && end.quay.id == quay.id) return best.feeder(last, null)
            val arr = end.arrival ?: end.departure ?: return null
            val path = walk(PlaceRef.newBuilder().setPos(end.quay.pos).setQuay(end.quay.id).build()) ?: return null
            val change =
                JoinWire.change(JoinWire.Change(by = by, arr = arr.toLong(), walkS = path.durationS.toLong()))
                    .requiredForJoin()
            if (change.fits) return best.feeder(last, path.joinLeg(WalkKind.WALK_KIND_TRANSFER, arr))
            deadline = change.by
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
                    JoinWire.Call(
                        seq = c.seq.toLong(),
                        dep = c.dep.toLong().takeIf { c.hasDep() },
                        skipped = c.skipped,
                        metres = if (c.quay.hasPos()) metres(query.from.pos, c.quay.pos) else null,
                    )
                }
            JoinWire.Ride(
                from = ride.from.seq.toLong(),
                to = ride.to.seq.toLong(),
                stay = ride.stayOnBoard,
                calls = calls,
            )
        }
        val calls =
            JoinWire.calls(JoinWire.Calls(now = now(), marginS = query.options.transferMarginS, rides = input))
                .requiredForJoin()
        val theirs = rides.map { it.tripId }
        val until = friend.lastRideTime().toLong()
        return calls
            .inParallel { target ->
                val r = target.ride
                val trip = requireNotNull(trips[r])
                val index = target.call
                val call = trip.getCalls(index)
                val feeder = wayTo(query, call, target) ?: return@inParallel null
                val meet = if (target.own) call else rides[r].from
                val keep =
                    JoinWire.Keep(
                        now = now(),
                        dep = feeder.dep.toLong(),
                        at = (meet.departure ?: meet.arrival ?: return@inParallel null).toLong(),
                        until = until,
                        theirs = theirs,
                        mine = feeder.legsList.filter { it.hasRide() }.map { it.ride.tripId },
                    )
                if (!JoinWire.keep(keep).requiredForJoin()) return@inParallel null
                val journey = joinedJourney(friend, indices[r], trip, index, feeder) ?: return@inParallel null
                Found(journey, JoinCall(rides[r].key, meet.seq))
            }
            .filterNotNull()
    }

    private suspend fun refresh(found: List<Found>, options: PlanOptions): List<JoinOption> {
        val input = JoinWire.Batches(legs = found.map { it.journey.legsCount })
        val batches = JoinWire.batches(input).requiredForJoin()
        return batches
            .inParallel { batch ->
                val ways = batch.map { found[it] }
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
        val together = ways.map { row ->
            val meeting = requireNotNull(row.meeting)
            JoinWire.Way(
                dep = row.journey.dep.toLong(),
                at = meeting.at.toLong(),
                until = meeting.until.toLong(),
                transfers = row.journey.transfers.toLong(),
                walkM = row.journey.walkM.toLong(),
                checked = row.checked,
                runs = row.runs,
            )
        }
        val solo = alone.map { row ->
            JoinWire.Solo(
                dep = row.journey.dep.toLong(),
                ride = row.journey.legsList.any { it.hasRide() },
                checked = row.checked,
                runs = row.runs,
            )
        }
        val rows = JoinWire.rank(JoinWire.Rank(now = now(), ways = together, alone = solo)).requiredForJoin()
        return rows.map { row ->
            row.solo?.let {
                return@map alone[it]
            }
            val way = ways[requireNotNull(row.way)]
            val meeting =
                requireNotNull(way.meeting).copy(togetherS = row.togetherS.toInt(), extraS = row.extraS.toInt())
            way.copy(meeting = meeting, offered = row.offered)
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
            val fromNow =
                choosing(query.toBuilder().clearTime().setArriveBy(false).build(), lessOutside) ?: throw notThere()
            val later = plan(fromNow) ?: throw notThere()
            (later.journeysList + listOfNotNull(later.walkOnly.takeIf { later.hasWalkOnly() }))
                .map { JoinOption(it, checked = it.hasSaid()) }
                .filter { it.runs }
        }
}
