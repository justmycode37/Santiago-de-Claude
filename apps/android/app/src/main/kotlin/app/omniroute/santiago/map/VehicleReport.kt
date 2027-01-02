package app.omniroute.santiago.map

import app.omniroute.santiago.asPlace
import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import kante.v1.Basis
import kante.v1.Coord
import kante.v1.LiveState
import kante.v1.Place
import kante.v1.PositionState
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Vehicle

internal enum class VehicleStatus {
    SEARCHING,
    UNAVAILABLE,
    MISSING,
    CANCELLED,
    BEFORE,
    ENDED,
    PAUSED,
    TIMETABLE,
    OBSERVED,
    PREDICTED,
    APPROXIMATE,
}

/** A call that can be opened on the departures board, or a name and ETA without a known station ID. */
internal data class VehicleStop(
    val name: String,
    val station: Place?,
    val time: Int?,
    val aimed: Int? = null,
    val platform: String = "",
    val departure: Boolean = false,
)

internal data class VehicleReport(
    val status: VehicleStatus,
    val position: Vehicle? = null,
    val stop: VehicleStop? = null,
    val board: VehicleStop? = null,
    val still: List<Coord> = emptyList(),
    val uncertain: Boolean = false,
    val congestion: Boolean = false,
)

private fun StopCall.asVehicleStop(departing: Boolean): VehicleStop {
    val place = quay.asPlace().takeIf { it.id.isNotBlank() && it.name.isNotBlank() }
    val planned =
        when {
            departing && hasAimedDep() -> aimedDep
            !departing && hasAimedArr() -> aimedArr
            else -> null
        }
    return VehicleStop(
        quay.stationName,
        place,
        if (departing) departure ?: arrival else arrival ?: departure,
        planned,
        quay.label,
        departing,
    )
}

internal fun Vehicle.status(): VehicleStatus {
    val info = if (hasLiveInfo() && liveInfo.state != LiveState.LIVE_STATE_UNSPECIFIED) liveInfo.state else live
    return when {
        info == LiveState.LIVE_STATE_STALE -> VehicleStatus.PAUSED
        basis == Basis.BASIS_TIMETABLE || info == LiveState.LIVE_STATE_TIMETABLE -> VehicleStatus.TIMETABLE
        basis == Basis.BASIS_FORECAST || info == LiveState.LIVE_STATE_PREDICTED -> VehicleStatus.PREDICTED
        basis == Basis.BASIS_OBSERVED_STOP || info == LiveState.LIVE_STATE_OBSERVED -> VehicleStatus.OBSERVED
        else -> VehicleStatus.APPROXIMATE
    }
}

/**
 * What the card says. [known]: what the map has of it, which it has of the engine's answers or of the trip. Without that
 * the vehicle that was tapped counts until something else is known.
 */
internal fun vehicleReport(
    target: VehicleSelection,
    known: KnownVehicle?,
    answer: Trip?,
    failed: Boolean,
    now: Long,
): VehicleReport {
    val trip = (answer ?: target.trip)?.takeIf { it.key == target.key }
    val calls = trip?.callsList.orEmpty()
    val board =
        calls.firstOrNull { it.seq == target.seq && !it.skipped }?.asVehicleStop(true)
            ?: target.station?.let { VehicleStop(it.name, it, target.departure, departure = true) }

    fun stationary(status: VehicleStatus, stop: VehicleStop? = board): VehicleReport {
        val points =
            listOfNotNull(
                    stop?.station?.pos,
                    if (status == VehicleStatus.BEFORE) board?.station?.pos else null,
                )
                .filter { it.usable() }
                .distinct()
        return VehicleReport(status, stop = stop, board = board, still = points)
    }

    if (trip?.cancelled ?: target.cancelled) return stationary(VehicleStatus.CANCELLED)
    if (known == null || known.isStale) {
        when (trip?.position?.state) {
            PositionState.POSITION_STATE_BEFORE_START ->
                return stationary(VehicleStatus.BEFORE, calls.firstOrNull { !it.skipped }?.asVehicleStop(true) ?: board)
            PositionState.POSITION_STATE_ENDED ->
                return stationary(VehicleStatus.ENDED, calls.lastOrNull { !it.skipped }?.asVehicleStop(false))
            else -> Unit
        }
    }
    val v =
        known?.vehicle
            ?: target.seed?.takeIf { trip == null || trip.hasPosition() && !failed }
            ?: return stationary(
                when {
                    // (the map has just been told of it, or has given it up as nothing more is heard)
                    trip != null && trip.hasPosition() -> if (failed) VehicleStatus.PAUSED else VehicleStatus.SEARCHING
                    trip != null -> VehicleStatus.MISSING
                    failed -> VehicleStatus.UNAVAILABLE
                    else -> VehicleStatus.SEARCHING
                },
            )
    val onward =
        v.hasOnward() && (v.from == v.to || (now >= v.onward.dep.toUInt().toLong() && now >= v.arr.toUInt().toLong()))
    val seq = if (onward) v.onward.nextSeq else v.nextSeq
    val eta = if (onward) v.onward.arr else v.arr
    val call = calls.firstOrNull { !it.skipped && it.seq == seq }
    val next =
        when {
            call != null ->
                // (an answer with the vehicles is newer than that about its trip)
                call.asVehicleStop(false).let { it.copy(time = eta.takeIf { t -> t != 0 } ?: it.time) }
            (!onward || v.from == v.to) && v.nextStop.isNotBlank() ->
                VehicleStop(v.nextStop, null, eta.takeIf { it != 0 })
            else -> null
        }
    val status = if (known?.isStale == true) VehicleStatus.PAUSED else v.status()
    return VehicleReport(
        status,
        v,
        next,
        board,
        uncertain = v.liveInfo.inaccurate,
        congestion = v.liveInfo.congestion,
    )
}
