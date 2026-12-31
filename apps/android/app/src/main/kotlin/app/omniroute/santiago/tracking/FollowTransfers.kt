package app.omniroute.santiago.tracking

import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import app.omniroute.santiago.transfers.StationPath
import app.omniroute.santiago.transfers.TimedWalk
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.movedBy
import app.omniroute.santiago.transfers.retimed
import app.omniroute.santiago.transfers.samePlatform
import app.omniroute.santiago.transfers.stillFits
import app.omniroute.santiago.transfers.timed
import kante.v1.Journey
import kante.v1.PlanOptions
import kante.v1.Walk
import kante.v1.WalkKind

/** Keep a tracked trip's leg numbers stable. A get-off alarm and a GPS snap both refer to a leg by index. */
internal object FollowTransfers {
    /**
     * Publish the new boarding points without displaying directions to an obsolete platform, even for the few seconds a
     * replacement takes. Keep the original input for the route finder so it can tell which endpoints moved. A GPS
     * reroute already starts partway through a walk.
     */
    fun hideMoved(journey: Journey, first: Int, options: PlanOptions): Journey {
        val legs = journey.legsList.toMutableList()
        val changes = mutableMapOf<Int, TimedWalk>()
        for (i in first.coerceAtLeast(0) until legs.size) {
            val w = legs[i].takeIf { it.hasWalk() }?.walk ?: continue
            val before = legs.getOrNull(i - 1)?.takeIf { it.hasRide() }?.ride?.to
            val next = legs.getOrNull(i + 1)?.takeIf { it.hasRide() }?.ride
            if (next?.stayOnBoard == true) continue
            val after = next?.from
            when (w.kind) {
                WalkKind.WALK_KIND_TRANSFER -> if (before == null || after == null) continue
                WalkKind.WALK_KIND_ACCESS -> if (before != null || after == null) continue
                WalkKind.WALK_KIND_EGRESS -> if (before == null || after != null) continue
                else -> continue
            }
            val again = w.movedBy(before, after) ?: continue
            val start = before.takeUnless { w.from.hasPos() && !w.from.hasQuay() }
            val unknown = Walk.newBuilder().setApproximate(true).setDurationS(w.durationS.coerceAtLeast(0)).build()
            val safe =
                (if (again.none) samePlatform.timed(w, start, after, options) else null)
                    ?: StationPath(unknown, PLATFORM_CHANGED).timed(w, start, after, options)
                    ?: continue
            changes[i] = safe
            legs[i] = legs[i].toBuilder().setWalk(safe.walk).build()
        }
        return journey.retimed(legs, IntArray(legs.size) { it }, changes, options)
    }

    /** Reject a result that overwrites any completed leg, a walked path, or a newer ride. */
    fun canApply(current: Journey, result: Journey, first: Int, walked: Set<Int>): Boolean {
        if (current.legsCount != result.legsCount || current.id != result.id) return false
        return current.legsList.indices.all { i ->
            val a = current.getLegs(i)
            val b = result.getLegs(i)
            a == b ||
                (i >= first &&
                    i !in walked &&
                    a.hasWalk() &&
                    b.hasWalk() &&
                    a.walk.kind == b.walk.kind &&
                    b.walk.stillFits(
                        result.legsList.getOrNull(i - 1)?.takeIf { it.hasRide() }?.ride?.to,
                        result.legsList.getOrNull(i + 1)?.takeIf { it.hasRide() }?.ride?.from,
                    ))
        }
    }

    fun firstPathChange(a: Journey, b: Journey): Int? =
        a.legsList.indices.firstOrNull { i ->
            val old = a.getLegs(i)
            val new = b.getLegs(i)
            if (!old.hasWalk() || old == new) return@firstOrNull false
            val w = old.walk
            val v = new.walk
            w.geometry != v.geometry ||
                w.approximate != v.approximate ||
                w.from.pos != v.from.pos ||
                w.to.pos != v.to.pos ||
                w.directionsUnavailable != v.directionsUnavailable
        }
}
