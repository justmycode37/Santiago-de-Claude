package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.paceMps
import app.omniroute.santiago.journeys.told
import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.FollowWire.Did
import java.util.concurrent.atomic.AtomicLong
import kante.v1.Journey
import kante.v1.PlanOptions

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
        /** The phone may still say where they are, where no fix does now. */
        val isLocated: Boolean = false,
        val lowPower: Boolean = false,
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

    /** The journey as the rules lay it out, by the last answer. Null: they have not been told of it. */
    var model: TripModel? = null
        private set

    /** The journey that they were told last, with which settings, and the count of the times that it was another. */
    private var told: Pair<Journey, PlanOptions>? = null
    private var version = 0L

    /** They go on by another plan. */
    fun replanned() {
        journey++
        show = null
        model = null
    }

    fun stop() {
        FollowWire.stop(FollowWire.Stop(id))
    }

    /**
     * Says how things stand, and what came of what was asked for. [now] is the clock of [trip], which they are told of
     * where it is neither the one that they were told last nor what they made of it since ([model]).
     */
    fun tell(trip: Journey, now: Long, host: Host, fix: Fix? = null, did: Did = Did()): FollowWire.Reply? {
        val options = host.options
        unheard = (unheard + listOfNotNull(fix?.takeIf { it.validSensorReading() })).takeLast(60)
        if (told?.second != options || told?.first !== trip && model?.journey !== trip) {
            told = trip to options
            version++
        }
        val before = model ?: TripModel.of(trip, options) ?: return null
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
                located = host.isLocated,
                alight = host.alight,
                journey = journey,
                version = version,
                destination = before.destination?.place(),
                startsElsewhere = host.startsElsewhere,
                pace = options.paceMps,
                marginS = options.transferMarginS.toDouble(),
                options = FollowRouting(options).encode(),
                fixes = unheard.map { it.wire() },
                own = host.own,
                kept = kept,
                did = did,
            )
        val first = FollowWire.step(q)
        val reply =
            (if (first?.needsTrip == true) FollowWire.step(q.copy(trip = trip.told(options))) else first) ?: return null
        val sent = unheard
        unheard = emptyList()
        reply.keep?.let { kept = it }
        if (reply.take != null) return reply
        show = reply.show
        show?.trip?.let { model = before.with(it, options) }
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
