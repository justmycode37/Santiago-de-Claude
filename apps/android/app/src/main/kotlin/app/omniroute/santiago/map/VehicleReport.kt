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
    val position: TimedVehicle? = null,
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

internal fun Vehicle.hasNewerLiveUpdateThan(trip: Trip?): Boolean {
    if (trip == null || !hasLiveInfo()) return false
    val fleet = liveInfo
    if (!trip.hasLiveInfo()) return fleet.hasUpdatedAt() || fleet.state != LiveState.LIVE_STATE_UNSPECIFIED
    val known = trip.liveInfo
    return (fleet.hasUpdatedAt() && (!known.hasUpdatedAt() || fleet.updatedAt.toUInt() > known.updatedAt.toUInt())) ||
        (fleet.state != LiveState.LIVE_STATE_UNSPECIFIED && fleet.state != known.state)
}

/** Prefer a fresh live marker, then the current trip, then a still reference point. */
internal fun vehicleReport(
    target: VehicleSelection,
    live: TimedFleet?,
    fetched: TimedTrip?,
    failed: Boolean,
    elapsedMs: Long,
    now: Long,
): VehicleReport {
    val answer = (fetched ?: target.trip)?.takeIf { it.trip.key == target.key }
    val trip = answer?.trip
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
    val current =
        live
            ?.vehicles
            ?.firstOrNull {
                it.tripId == target.key.tripId && it.serviceDate == target.key.serviceDate && it.location != null
            }
            ?.let { TimedVehicle(it, live.time, live.received) }
    val report = listOfNotNull(current, target.seed).maxByOrNull { it.received }
    val freshTrip = answer != null && elapsedMs - answer.received < VEHICLE_EXPIRE_MS
    val freshMarker = report != null && elapsedMs - report.received < VEHICLE_DIM_MS
    val newerTrip = answer != null && answer.received >= (report?.received ?: 0L)
    if (freshTrip && trip != null && (!freshMarker || newerTrip)) {
        when (trip.position.state) {
            PositionState.POSITION_STATE_BEFORE_START ->
                return stationary(VehicleStatus.BEFORE, calls.firstOrNull { !it.skipped }?.asVehicleStop(true) ?: board)
            PositionState.POSITION_STATE_ENDED ->
                return stationary(VehicleStatus.ENDED, calls.lastOrNull { !it.skipped }?.asVehicleStop(false))
            else -> Unit
        }
    }

    val located =
        when {
            freshMarker -> report
            freshTrip -> trip?.mapVehicle()?.let { TimedVehicle(it, trip.position.t, answer.received, trip) } ?: report
            else -> report
        }
    if (located == null || elapsedMs - located.received >= VEHICLE_EXPIRE_MS) {
        return stationary(
            when {
                located != null || (answer != null && !freshTrip) -> VehicleStatus.PAUSED
                trip != null -> VehicleStatus.MISSING
                failed -> VehicleStatus.UNAVAILABLE
                else -> VehicleStatus.SEARCHING
            },
        )
    }

    val v = located.vehicle
    val onward =
        v.hasOnward() && (v.from == v.to || (now >= v.onward.dep.toUInt().toLong() && now >= v.arr.toUInt().toLong()))
    val seq = if (onward) v.onward.nextSeq else v.nextSeq
    val call = calls.firstOrNull { !it.skipped && it.seq == seq }
    val next =
        when {
            // Vehicle.arr and Onward.arr are fitted for map motion; stop times and countdowns come from the trip
            // forecast.
            call != null -> call.asVehicleStop(false)
            (!onward || v.from == v.to) && v.nextStop.isNotBlank() -> VehicleStop(v.nextStop, null, null)
            else -> null
        }
    val status = if (elapsedMs - located.received >= VEHICLE_DIM_MS) VehicleStatus.PAUSED else v.status()
    return VehicleReport(
        status,
        located,
        next,
        board,
        uncertain = v.liveInfo.inaccurate,
        congestion = v.liveInfo.congestion,
    )
}

/** Keep the original search results while the map's first answer for this area is pending. */
internal fun lineReport(line: LineSelection, feed: TimedFleet?, elapsedMs: Long): TimedFleet {
    val seed = line.seed
    val selected =
        if (feed == null || (seed.time != null && feed.time != null && feed.time.toUInt() < seed.time.toUInt())) seed
        else {
            val key = line.line.explorerKey
            val matches =
                feed.vehicles.filter { it.location != null && it.line.explorerKey == key }.distinctBy { it.key }
            if (matches.isEmpty() && elapsedMs - seed.received < 1_500L) seed else feed.copy(vehicles = matches)
        }
    return if (elapsedMs - selected.received >= VEHICLE_EXPIRE_MS) selected.copy(vehicles = emptyList()) else selected
}
