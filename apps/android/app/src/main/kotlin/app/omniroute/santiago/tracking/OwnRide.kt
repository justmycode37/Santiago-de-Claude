package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.map.VehicleBodies
import kante.v1.LiveState
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Vehicle

// The followed journey and the vehicle the traveller sits in (OwnVehicle.kt): which ride it is to be.

internal fun ownCall(c: StopCall) =
    OwnWire.Call(
        aimedArr = if (c.hasAimedArr()) u32(c.aimedArr) else null,
        aimedDep = if (c.hasAimedDep()) u32(c.aimedDep) else null,
        arr = if (c.hasArr()) u32(c.arr).toDouble() else null,
        dep = if (c.hasDep()) u32(c.dep).toDouble() else null,
        live = c.live,
        onRequest = c.onRequest,
        skipped = c.skipped,
        seq = c.seq.toLong(),
        pos = if (c.quay.hasPos()) c.quay.pos.ll().place() else null,
    )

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
    if (!OwnSwitch.works) return null
    val legs = rides.map {
        OwnWire.Leg(
            cancelled = it.live?.trip?.cancelled ?: it.leg.cancelled,
            end = it.t1?.div(1000.0),
            group = journey.exitIndex(it.index),
            id = it.leg.key,
            step = it.index,
        )
    }
    val k = OwnWire.select(OwnWire.Select(from, key, legs, now / 1000.0, off)) ?: return null
    return rides[k]
}

/**
 * How long the vehicle of this ride is, as the map draws it: the operator's own where that is known. The rules take it
 * from the plan alone.
 */
internal val RideLeg.length: Double
    get() {
        val run = Vehicle.newBuilder().setTripId(tripId).setServiceDate(serviceDate).setLine(line)
        if (from.quay.hasPos()) run.from = from.quay.pos
        return VehicleBodies.of(run.build()).length
    }

internal fun TripModel.ownPlan(r: RideStep, leg: RideLeg, trip: Trip?, decode: (String) -> List<LL>): OwnPlan? {
    if (!OwnSwitch.works) return null
    fun service(id: String, calls: List<StopCall>, path: String, at: List<Int>, live: Trip? = null): OwnWire.Service {
        val i = live?.liveInfo
        return OwnWire.Service(
            id = id,
            calls = calls.map(::ownCall),
            path = decode(path).map { it.place() },
            pathAt = at,
            state = (i?.state?.takeIf { it != LiveState.LIVE_STATE_UNSPECIFIED } ?: live?.live)?.number ?: 0,
            age = i?.takeIf { it.hasAgeS() }?.ageS,
            observed = i?.takeIf { it.hasObservedSeq() }?.observedSeq?.toLong(),
            congestion = i?.congestion == true,
            inaccurate = i?.inaccurate == true,
        )
    }
    val before = (steps.getOrNull(r.index - 1) as? RideStep)?.takeIf { leg.stayOnBoard }
    val q =
        OwnWire.Prepare(
            follows = before?.leg?.key,
            from = leg.from.seq.toLong(),
            to = leg.to.seq.toLong(),
            mode = ownMode(leg.line.mode),
            length = leg.length,
            leg = service(leg.key, listOf(leg.from) + leg.intermediateList + leg.to, leg.path, leg.pathAtList),
            trip = trip?.let { service(tripKey(it.tripId, it.serviceDate), it.callsList, it.path, it.pathAtList, it) },
        )
    val plan = OwnWire.prepare(q)?.plan ?: return null
    return plan.copy(hops = plan.hops.map { it.copy(name = leg.line.name) })
}
