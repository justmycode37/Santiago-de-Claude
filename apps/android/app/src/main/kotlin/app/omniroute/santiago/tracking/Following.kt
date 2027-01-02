package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.FollowWire.Did
import app.omniroute.santiago.kante.FollowWire.Live
import app.omniroute.santiago.live.isObserved
import app.omniroute.santiago.map.hasLiveForecast
import app.omniroute.santiago.transfers.directionsUnavailable
import java.util.concurrent.atomic.AtomicLong
import kante.v1.Journey
import kante.v1.Line
import kante.v1.Mode
import kante.v1.PlanOptions
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.WalkKind

/**
 * A GPS fix as the phone gave it: where, how accurate (m), when (ms), and its course (deg) and speed (m/s) if any.
 * [speedAccuracy]: how far off that speed may be (m/s), where the phone says so.
 */
data class Fix(
    val ll: LL,
    val acc: Double,
    val t: Long,
    val bearing: Float? = null,
    val speed: Float? = null,
    val speedAccuracy: Float? = null,
)

/**
 * The followed journey and the shared rules (docs/shared-logic.md#following-live). [kept]: what they knew of it last.
 */
internal class Following(kept: String? = null) {
    /** What of the app and its settings matters to them. */
    data class Host(
        val offset: Long = 0,
        val isSeen: Boolean = true,
        val isHidden: Boolean = false,
        val isOnline: Boolean = true,
        val lowPower: Boolean = false,
        /** When the engine last had news of each ride (s), by key. */
        val heard: Map<String, Long> = emptyMap(),
        val offers: Boolean = false,
        val startsElsewhere: Boolean = true,
        val alight: Boolean = false,
        val options: PlanOptions = PlanOptions.getDefaultInstance(),
        val own: Long? = null,
    )

    private val id = IDS.incrementAndGet()
    private var journey = 0L
    var kept = kept
        private set

    /** How it was when it was last told. */
    var show: FollowWire.Show? = null
        private set

    /** The newest fix that counts, steadied, by the clock of the journey. */
    var fix: Fix? = null
        private set

    /** The fixes the rules have not heard: they refused what came with them. */
    private var unheard = emptyList<Fix>()

    /** They go on by another plan. */
    fun replanned() {
        journey++
        show = null
    }

    fun stop() {
        FollowWire.stop(FollowWire.Stop(id))
    }

    /** Says how things stand, and what came of what was asked for. [now] is the clock of [m]. */
    fun tell(m: TripModel, now: Long, host: Host, fix: Fix? = null, did: Did = Did()): FollowWire.Reply? {
        val options = host.options
        unheard = (unheard + listOfNotNull(fix?.takeIf { it.validSensorReading() })).takeLast(60)
        val q =
            FollowWire.Now(
                id = id,
                now = now.toDouble(),
                offset = host.offset.toDouble(),
                seen = host.isSeen,
                hidden = host.isHidden,
                online = host.isOnline,
                lowPower = host.lowPower,
                offers = host.offers,
                direct = true,
                alight = host.alight,
                journey = journey,
                version = m.version.toLong(),
                steps = m.steps.map { it.live(m, now, host.heard) },
                end = m.end?.toDouble(),
                destination = m.destination?.place(),
                startsElsewhere = host.startsElsewhere,
                pace = options.walkSpeed.takeIf { it > 0 }?.toDouble() ?: 1.3,
                marginS = options.transferMarginS.toDouble(),
                options = FollowRouting(options).encode(),
                fixes = unheard.map { it.wire() },
                own = host.own,
                kept = kept,
                did = did,
            )
        val told = FollowWire.step(q)
        val reply =
            (if (told?.needsLayout == true) FollowWire.step(q.copy(layout = m.steps.map { it.line() })) else told)
                ?: return null
        val sent = unheard
        unheard = emptyList()
        reply.keep?.let { kept = it }
        if (reply.take != null) return reply
        show = reply.show
        this.fix =
            show?.fix?.let { r ->
                val t = r.t.toLong()
                val heard = sent.find { it.t + host.offset == t } ?: this.fix
                Fix(r.ll.ll(), r.acc, t, heard?.bearing, r.speed?.toFloat(), heard?.speedAccuracy)
            }
        return reply
    }

    private companion object {
        val IDS = AtomicLong()
    }
}

private fun Fix.wire() =
    FollowWire.Fix(acc, bearing?.toDouble(), ll.place(), speed?.takeIf { it.isFinite() }?.toDouble(), t.toDouble())

private fun Step.line(): FollowWire.Line {
    val foot = this as? FootStep
    val levels = foot?.walk?.levelsList?.map { it.level.toDouble() }.orEmpty()
    return FollowWire.Line(
        mode =
            when ((this as? RideStep)?.leg?.line?.mode) {
                null -> FollowWire.Mode.FOOT
                Mode.MODE_RAIL,
                Mode.MODE_RACK -> FollowWire.Mode.TRAIN
                Mode.MODE_BUS,
                Mode.MODE_TRAM,
                Mode.MODE_BOAT,
                Mode.MODE_CABLEWAY,
                Mode.MODE_FUNICULAR -> FollowWire.Mode.LOCAL
                else -> FollowWire.Mode.OTHER
            },
        points = line.map { it.place() },
        km = cum.toList(),
        walked = foot?.walkedPoints ?: 0,
        guesses = foot?.guessed.orEmpty().map { FollowWire.Span(it.start, it.endInclusive) },
        levels = foot?.behind.orEmpty().flatMap { p -> List(p.points.size) { p.levels.getOrNull(it) } } + levels,
        stops = (this as? RideStep)?.stopKm?.toList().orEmpty(),
    )
}

private fun Step.live(m: TripModel, now: Long, heard: Map<String, Long>): Live =
    when (this) {
        is RideStep ->
            Live(
                t0 = t0?.toDouble(),
                t1 = t1?.toDouble(),
                calls =
                    stops.map {
                        FollowWire.Call(
                            at = (it.arrMs() ?: it.depMs())?.toDouble(),
                            dep = it.depMs()?.toDouble(),
                            skipped = it.skipped,
                            station = it.quay.stationId,
                        )
                    },
                // (a leg is a ride of its own here)
                legs =
                    listOf(
                        FollowWire.Leg(
                            cancelled = live?.trip?.cancelled ?: leg.cancelled,
                            key = leg.key,
                            to = leg.to.seq,
                            stops = stops.mapIndexed { k, call -> FollowWire.LegStop(k, call.seq) },
                            heard = heard[leg.key]?.times(1000.0),
                            live = leg.isObserved() || leg.hasLiveForecast(),
                            plannedLive = leg.hasLiveForecast(),
                        ),
                    ),
                vehicleKm = vehicleKm(this, now),
                measured = rideGoneMeasured(this),
                forecast = hasForecast(stops.first()) && live != null,
                live = live != null || stops.any { it.live },
                line = lineKey(leg.line),
                onboard = leg.onboard,
                through = leg.stayOnBoard,
                cancelled = cancelled,
                skipFrom = leg.from.skipped,
                skipTo = leg.to.skipped,
                key = "$index|${leg.from.quay.id}",
                departureKey = leg.from.quay.id.ifEmpty { null },
                arrivalKey = leg.to.quay.id.ifEmpty { null },
                from = leg.from.place(),
                to = leg.to.place(),
            )
        is FootStep ->
            Live(
                t0 = t0?.toDouble(),
                t1 = t1?.toDouble(),
                walkMs = walkMs.toDouble(),
                routed = routed,
                change = walk.kind == WalkKind.WALK_KIND_TRANSFER,
                finalWalk = final,
                next = nextRide,
                to = line.lastOrNull()?.place(),
                walkRate = if (walk.distanceM > 0) walk.durationS.toDouble() / walk.distanceM else 1 / 1.3,
                unavailable = walk.directionsUnavailable,
                tight = index > 0 && nextRide != null && missed,
                pieces =
                    if (behind.isEmpty()) emptyList()
                    else
                        listOf(
                            FollowWire.Piece(
                                km = lengthKm - cum[walkedPoints],
                                metres = walk.distanceM.toDouble(),
                                seconds = walk.durationS.toDouble().takeIf { walk.distanceM > 0 },
                            ),
                        ),
            )
    }

private fun StopCall.place() = quay.takeIf { it.hasPos() }?.pos?.ll()?.place()

internal fun lineKey(line: Line) = "${line.modeValue}|${line.category}|${line.name}"

/** A trip of the engine as the rules take it, to say who is on it. */
internal fun Trip.wire(): FollowWire.Trip {
    fun time(has: Boolean, at: Int) = if (has) u32(at).toDouble() else null
    return FollowWire.Trip(
        key = tripKey(tripId, serviceDate),
        live = isLive(if (hasLiveInfo()) liveInfo else null, live),
        cancelled = cancelled,
        line = lineKey(line),
        path = path,
        pathAt = pathAtList.map { it.toLong() },
        calls =
            callsList.map { c ->
                FollowWire.TripCall(
                    seq = c.seq,
                    arr = time(c.hasArr(), c.arr),
                    dep = time(c.hasDep(), c.dep),
                    skipped = c.skipped,
                    station = c.quay.stationId,
                    at = c.place(),
                )
            },
    )
}

/** The way on from an offered vehicle. */
internal fun Journey.way(): FollowWire.Way {
    val rides = legsList.filter { it.hasRide() }.map { it.ride }
    val second = rides.getOrNull(1)
    return FollowWire.Way(
        arrival = secs(arr).toDouble(),
        exit = rides.firstOrNull()?.to?.seq,
        through = second?.stayOnBoard == true,
        from = rides.firstOrNull()?.from?.place(),
        onward = second?.let { listOf(it.from) + it.intermediateList + it.to }.orEmpty().mapNotNull { it.place() },
    )
}
