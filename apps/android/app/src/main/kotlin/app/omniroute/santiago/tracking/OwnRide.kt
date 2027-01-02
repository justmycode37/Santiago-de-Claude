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

/** One trip of a ride that they are in, or get into next. [before]: the one it goes on from, with them seated. */
internal class OwnLeg(val step: RideStep, val leg: RideLeg, val before: RideLeg?)

/**
 * The ride that they are in, or get into next: [key] is the vehicle they sit in, [from] the step they are on, [off] the
 * step they have got off from (-1: none).
 */
internal fun TripModel.ownRide(key: String?, from: Int, off: Int, now: Long): OwnLeg? {
    if (!OwnSwitch.works) return null
    val all = rides.flatMap { r -> r.legs.mapIndexed { k, leg -> OwnLeg(r, leg, r.legs.getOrNull(k - 1)) } }
    val legs = all.map {
        OwnWire.Leg(
            cancelled = it.leg.cancelled,
            end = it.leg.to.arrMs()?.div(1000.0),
            group = it.step.index,
            id = it.leg.key,
            step = it.step.index,
        )
    }
    return OwnWire.select(OwnWire.Select(from, key, legs, now / 1000.0, off))?.let(all::get)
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

/** [leg]: as the engine has it, without what the place of its vehicle says. */
internal fun ownPlan(leg: RideLeg, before: RideLeg?, trip: Trip?): OwnPlan? {
    if (!OwnSwitch.works) return null
    fun service(id: String, calls: List<StopCall>, path: String, at: List<Int>, live: Trip? = null): OwnWire.Service {
        val i = live?.liveInfo
        return OwnWire.Service(
            id = id,
            calls = calls.map(::ownCall),
            path = decodeLL(path).map { it.place() },
            pathAt = at,
            state = (i?.state?.takeIf { it != LiveState.LIVE_STATE_UNSPECIFIED } ?: live?.live)?.number ?: 0,
            age = i?.takeIf { it.hasAgeS() }?.ageS,
            observed = i?.takeIf { it.hasObservedSeq() }?.observedSeq?.toLong(),
            congestion = i?.congestion == true,
            inaccurate = i?.inaccurate == true,
        )
    }
    val q =
        OwnWire.Prepare(
            follows = before?.key,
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
