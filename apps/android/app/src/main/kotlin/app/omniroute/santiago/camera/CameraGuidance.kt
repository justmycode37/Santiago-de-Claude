package app.omniroute.santiago.camera

import app.omniroute.santiago.tracking.Fix
import app.omniroute.santiago.tracking.FootStep
import app.omniroute.santiago.tracking.RideStep
import app.omniroute.santiago.tracking.Tracker
import app.omniroute.santiago.tracking.buildModel
import app.omniroute.santiago.tracking.canAlight
import app.omniroute.santiago.tracking.coord
import app.omniroute.santiago.tracking.exitIndex
import app.omniroute.santiago.tracking.ll
import app.omniroute.santiago.tracking.stopsAhead
import app.omniroute.santiago.tracking.timeProgress
import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.Coord
import kante.v1.Due
import kante.v1.DueRequest
import kante.v1.IdentifyRequest
import kante.v1.IdentifyResponse
import kante.v1.IdentifyResult
import kante.v1.Journey
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.TripRequest

internal enum class CameraPhase {
    SCAN,
    BOARD,
    RIDE,
    WALK,
    ARRIVED,
}

internal data class Guidance(
    val phase: CameraPhase,
    val ride: RideLeg? = null,
    val destination: String = "",
    val target: Coord? = null,
    val next: StopCall? = null,
    val remaining: Int = 0,
    val missed: Boolean = false,
    val followingGps: Boolean = false,
    val exit: StopCall? = null,
    val through: Boolean = false,
    val unavailable: Boolean = false,
    val walkUnavailable: Boolean = false,
) {
    val boarding
        get() = ride?.takeIf { phase == CameraPhase.BOARD }

    val scanning
        get() = phase == CameraPhase.BOARD || phase == CameraPhase.SCAN

    val cannotBoard
        get() = unavailable || missed || ride?.cancelled == true || boarding?.from?.skipped == true
}

internal fun RideLeg.request() = TripRequest.newBuilder().setId(tripId).setDate(serviceDate).build()

internal fun Quay.place(): Place =
    Place.newBuilder()
        .setId(stationId)
        .setName(stationName)
        .setKind(PlaceKind.PLACE_KIND_STATION)
        .addAllModes(modesList)
        .apply { if (this@place.hasPos()) setPos(this@place.pos) }
        .build()

internal fun dueRequest(ride: RideLeg?, position: Coord?, station: String?, through: Boolean = false): DueRequest? {
    val request = DueRequest.newBuilder().setBefore(300).setAfter(900).setLimit(80)
    val stop = ride?.from?.quay?.stationId?.takeIf { it.isNotBlank() } ?: station
    when {
        !stop.isNullOrBlank() -> request.setStation(stop)
        position != null && ride == null -> request.setNear(position).setRadius(150f)
        else -> return null
    }
    // Kante checks drop-off permission for "to" within this trip id. A through-service boundary
    // can be closed to alighting. Check only the exact boarding call in that case.
    if (!through) ride?.to?.quay?.stationId?.takeIf { it.isNotBlank() }?.let(request::setTo)
    return request.build()
}

/** Identify only ever sees a published route and headsign. It never receives OCR text or a picture. */
internal fun identifyRequest(name: Display, board: DepartureBoard, now: Long, fix: CameraFix?): IdentifyRequest? {
    if (!board.fresh(now) || fix?.accuracy == null || fix.accuracy > 80f) return null
    val canonical = board.candidates.firstOrNull { it == name && board.listed(it) } ?: return null
    return IdentifyRequest.newBuilder()
        .setPos(fix.position)
        .setLine(canonical.line)
        .setHeadsign(canonical.destination)
        .build()
}

internal fun IdentifyResponse.tripFor(name: Display): TripRequest? {
    if (result != IdentifyResult.IDENTIFY_RESULT_MATCH) return null
    val first = candidatesList.firstOrNull() ?: return null
    if (first.tripId.isBlank() || first.serviceDate.isBlank() || !name.same(Display(first.line.name, first.headsign)))
        return null
    return TripRequest.newBuilder().setId(first.tripId).setDate(first.serviceDate).build()
}

internal fun Due.changedFrom(quay: Quay): Boolean =
    (quayId.isNotBlank() && quay.id.isNotBlank() && quayId != quay.id) ||
        (quayLabel.isNotBlank() && quayLabel != quay.label) ||
        (hasPlannedLabel() && plannedLabel != quayLabel)

/** Never point back to a superseded boarding point when its replacement cannot be located. */
internal fun Guidance.aimAt(run: Due?, edges: List<StopEdge>): Coord? {
    if (cannotBoard || walkUnavailable) return null
    val quay = boarding?.from?.quay ?: return target
    if (run == null) return target
    if (run.cancelled || !run.pickup || !run.hasDep() || (run.hasServesTo() && !run.servesTo)) return null
    val edge = edges.departure(run)
    return if (run.changedFrom(quay)) edge?.position else target ?: edge?.position
}

/** The board describes one stop. Ignore its colours when GPS clearly puts the camera elsewhere. */
internal fun Guidance.atBoardingStop(fix: CameraFix?, point: Coord?): Boolean {
    if (boarding == null || fix == null || point == null || fix.accuracy == null) return true
    return fix.position.offset(point).metres <= 300.0 + fix.accuracy
}

/** Share journey snapping, stop distances and timetable interpolation with native Follow. */
internal class CameraGuidance(journey: Journey) {
    private val model = buildModel(journey, emptyMap(), emptyMap(), version = 1)
    private val tracker = Tracker()
    private val last = model.steps.lastOrNull()
    private val destination =
        when (last) {
            is FootStep -> last.walk.to.name
            is RideStep -> last.leg.to.quay.stationName
            null -> ""
        }

    /** Run on a single worker. Use wall time only for travel times, never for frame ages. */
    @Synchronized
    fun current(start: Int, fix: CameraFix?, fixTime: Long?, now: Long): Guidance {
        val arrived = Guidance(CameraPhase.ARRIVED, destination = destination)
        if (model.steps.isEmpty()) return arrived
        val gps =
            if (fix != null && fixTime != null && fix.accuracy != null) {
                Fix(fix.position.ll(), fix.accuracy.toDouble(), fixTime)
            } else null
        val followed = tracker.update(model, gps, now)?.takeIf { !it.off }
        if (tracker.arrivedForGood || followed?.arrived == true) return arrived
        val timed = timeProgress(model, now)
        val minIndex = start.coerceIn(model.steps.indices)
        val missed = followed?.missed
        val index = maxOf(minIndex, missed ?: followed?.snap?.i ?: timed?.i ?: 0)
        val current = model.steps[index]
        val unknown = (last as? FootStep)?.walk?.directionsUnavailable == true
        val finalWalk =
            Guidance(
                CameraPhase.WALK,
                destination = destination,
                target = (model.destination ?: model.endPoint)?.coord()?.takeUnless { unknown },
                followingGps = followed != null,
                walkUnavailable = unknown,
            )
        if (timed?.ended == true && followed == null) return if (last is FootStep) finalWalk else arrived
        if (current is FootStep && current.final) return finalWalk
        val step =
            when (current) {
                is RideStep -> current
                is FootStep -> current.nextRide?.let { model.steps[it] } as? RideStep
            } ?: return finalWalk
        val ride = step.leg
        val exitIndex = model.journey.exitIndex(step.index)
        val through = exitIndex != step.index
        val dep = step.t0
        val onBoard =
            missed == null &&
                current == step &&
                when {
                    ride.onboard || ride.stayOnBoard -> true
                    followed != null -> followed.snap.i == index && followed.snap.kmIn > .1
                    dep == null -> false
                    else -> now > dep + 120_000
                }
        if (!onBoard) {
            val quay = ride.from.quay
            return Guidance(
                CameraPhase.BOARD,
                ride,
                quay.stationName,
                quay.pos.takeIf { quay.hasPos() },
                missed = missed != null,
                followingGps = followed != null,
                through = through,
                unavailable = !model.canAlight(model.steps[exitIndex] as RideStep),
                walkUnavailable = (current as? FootStep)?.walk?.directionsUnavailable == true,
            )
        }
        val snap = followed?.snap?.takeIf { it.i == step.index }
        val along = snap?.kmIn ?: timed?.takeIf { it.i == step.index }?.kmIn ?: 0.0
        val ahead = model.stopsAhead(step, along, snap != null, now)
        return Guidance(
            CameraPhase.RIDE,
            ride,
            ahead.exit.quay.stationName,
            next = ahead.next,
            remaining = ahead.remaining,
            followingGps = snap != null,
            exit = ahead.exit,
            through = through,
            unavailable = !ahead.available,
        )
    }
}
