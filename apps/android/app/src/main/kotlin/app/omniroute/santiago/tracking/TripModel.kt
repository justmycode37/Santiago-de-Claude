package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.Arranged
import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.Written
import app.omniroute.santiago.journeys.asPlanned
import app.omniroute.santiago.journeys.by
import app.omniroute.santiago.journeys.laid
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.plan
import app.omniroute.santiago.journeys.written
import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.PlanOptions
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk

internal fun Coord.ll() = LL(lat, lon)

internal fun LL.coord(): Coord = app.omniroute.santiago.kante.coord(lat, lon)

internal fun decodeLL(encoded: String, precision: Int = 7): List<LL> = decodePath(encoded, precision).map { it.ll() }

/** uint32 Unix seconds → ms (Java sees uint32 as a signed int). */
internal fun secs(v: Int): Long = Integer.toUnsignedLong(v) * 1000

/** Expected (live, else timetabled) times of a stop call, ms. */
internal fun StopCall.depMs(): Long? =
    when {
        hasDep() -> secs(dep)
        hasAimedDep() -> secs(aimedDep)
        else -> null
    }

internal fun StopCall.arrMs(): Long? =
    when {
        hasArr() -> secs(arr)
        hasAimedArr() -> secs(aimedArr)
        else -> null
    }

internal fun tripKey(tripId: String, date: String) = "$tripId|$date"

internal val RideLeg.key
    get() = tripKey(tripId, serviceDate)

/** A through train can acquire a new trip id while you stay in your seat. Only its last leg is an exit. */
internal fun Journey.exitIndex(start: Int): Int {
    val ride = parts().filterIsInstance<Part.Ride>().find { start in it.index until it.index + it.legs.size }
    return ride?.let { it.index + it.legs.lastIndex } ?: start
}

/** Can this sequence still be boarded and exited? An intermediate through stop is not an exit. */
internal fun Journey.availableRide(start: Int): Boolean {
    val first = legsList.getOrNull(start)?.takeIf { it.hasRide() }?.ride ?: return false
    if (!first.onboard && !first.stayOnBoard && first.from.skipped) return false
    val end = exitIndex(start)
    return !getLegs(end).ride.to.skipped && (start..end).none { getLegs(it).ride.cancelled }
}

/** Where a step lies, in travel order, with its cumulative km. */
internal class Drawn(private val shape: FollowWire.Shape) {
    val line: List<LL> = decodeLL(shape.path)
    val cum: DoubleArray = Geo.cumKm(line)
    /** How far along it (km) each stop of a ride is. */
    val stopKm: List<Double> = shape.stopAt.map { cum.getOrElse(it) { 0.0 } }
    /** How many of its points are behind them on a walk from where they were. */
    val walkedPoints = shape.walked
    /** At which of its points each way of a walk begins. */
    val starts: List<Int> = shape.breaks

    fun isOf(other: FollowWire.Shape) = shape == other
}

/** One step of the journey as the shared rules lay it out: its line and its live times (ms). */
internal sealed class Step(val index: Int, val stage: FollowWire.Stage, private val drawn: Drawn) {
    /** Where its legs begin in [TripModel.journey]. */
    abstract val leg: Int
    val line
        get() = drawn.line

    val cum
        get() = drawn.cum

    val t0: Long?
        get() = stage.t0?.ms()

    val t1: Long?
        get() = stage.t1?.ms()

    val lengthKm: Double
        get() = if (cum.isEmpty()) 0.0 else cum.last()

    /** The leg they are on so far along it. */
    abstract fun legAt(km: Double): Int
}

/** A ride, with all the trips one sits through. */
internal class RideStep(index: Int, stage: FollowWire.Stage, drawn: Drawn, private val part: Part.Ride) :
    Step(index, stage, drawn) {
    override val leg
        get() = part.index

    val legs
        get() = part.legs

    val legIndices
        get() = part.index..part.index + part.legs.lastIndex

    val first
        get() = part.first

    val stops: List<StopCall>
        get() = part.stops

    val from
        get() = stops.first()

    val to
        get() = stops.last()

    val cancelled
        get() = part.cancelled

    val stopKm = drawn.stopKm

    /** Where its vehicle is, km along its line. Null: it is not on this part of its trip. */
    val vehicleKm
        get() = stage.vehicle?.km

    override fun legAt(km: Double): Int {
        // (each ends at the stop where the next begins)
        val ends = legs.runningFold(0) { at, leg -> at + leg.intermediateCount + 1 }.drop(1)
        return leg + ends.dropLast(1).count { km >= stopKm.getOrElse(it) { Double.MAX_VALUE } }
    }
}

/** A walk or a change. [walks]: none where one gets off and on at the same platform. */
internal class FootStep(
    index: Int,
    stage: FollowWire.Stage,
    drawn: Drawn,
    override val leg: Int,
    val walks: List<Walk>,
    /** The ride it leads to (step index), if any. */
    val nextRide: Int?,
) : Step(index, stage, drawn) {
    val walk: Walk
        get() = walks.lastOrNull() ?: Walk.getDefaultInstance()

    val walkedPoints = drawn.walkedPoints
    /** At which point of its line each of [walks] begins. */
    val starts = List(walks.size) { drawn.starts.getOrElse(it) { _ -> drawn.walkedPoints } }
    val routed
        get() = stage.routed

    val final
        get() = stage.finalWalk

    val etaMs: Long?
        get() = stage.eta?.ms()

    override fun legAt(km: Double): Int =
        leg + starts.drop(1).count { km >= cum.getOrElse(it) { _ -> Double.MAX_VALUE } }
}

private fun Double.ms() = (this * 1000).toLong()

private fun List<FollowWire.Stage>.still() = map { it.copy(vehicle = null) }

/**
 * The journey as it is now ([journey]), which the rules have [written], and its [steps]: those of the rules without the
 * arrival.
 */
internal class TripModel(private val written: Written, private val arranged: Arranged, private val lines: List<Drawn>) {
    val journey: Journey
        get() = arranged.journey

    val laid
        get() = arranged.laid

    val steps: List<Step>

    init {
        val parts = journey.parts()
        val rides = parts.filterIsInstance<Part.Ride>()
        steps =
            laid.steps
                .filter { it.kind != FollowWire.Kind.ARRIVE }
                .mapIndexed { i, st ->
                    if (st.ride != null) return@mapIndexed RideStep(i, st, lines[i], rides[st.ride])
                    val at = arranged.legs[i]
                    val until = arranged.legs.getOrElse(i + 1) { journey.legsCount }
                    val walks = journey.legsList.subList(at, until).filter { it.hasWalk() }.map { it.walk }
                    FootStep(
                        i,
                        st,
                        lines[i],
                        at,
                        walks,
                        st.nextRide?.let { n -> laid.steps.indexOfFirst { it.ride == n } },
                    )
                }
    }

    val first: Long
        get() = laid.start.ms()

    /** Earlier of the live start and the planned departure: a long delay never turns GPS or ticks off mid-wait. */
    val activeFrom: Long
        get() = journey.plan.dep.takeIf { it > 0 }?.let { minOf(first, secs(it)) } ?: first

    val end: Long
        get() = laid.end.ms()

    val rides: List<RideStep>
        get() = steps.filterIsInstance<RideStep>()

    /** Where the trip's line ends. */
    val endPoint: LL?
        get() = steps.lastOrNull { it.line.isNotEmpty() }?.line?.last()

    /** The destination as a place: the last walk's end, else the last ride's boarding point. */
    val destination: LL?
        get() =
            when (val z = steps.lastOrNull()) {
                is FootStep -> z.stage.goal?.ll()
                is RideStep -> z.to.quay.takeIf { it.hasPos() }?.pos?.ll()
                null -> null
            }

    /** It by what the rules say of it now. They say again how it runs and where it lies only once either is another. */
    fun with(laid: FollowWire.Laid, options: PlanOptions): TripModel {
        val next = laid.lines?.mapIndexed { i, s -> lines.getOrNull(i)?.takeIf { it.isOf(s) } ?: Drawn(s) } ?: lines
        val now = journey.written(laid)
        // (most often only the vehicles have moved)
        val isSame = now == null && laid.steps.still() == this.laid.steps.still()
        val by = now ?: written
        val arranged =
            if (isSame) Arranged(journey, laid, arranged.legs, arranged.parts) else by.by(laid, options, journey)
        return TripModel(by, arranged, if (next == lines) lines else next)
    }

    /** Its ways lie elsewhere than those of [other]. */
    fun isAnew(other: TripModel?) = lines !== other?.lines

    companion object {
        /** [journey] before the rules are told of it. Null: it has none, or there are no rules here. */
        fun of(journey: Journey, options: PlanOptions = asPlanned): TripModel? {
            val laid = journey.laid(options, lines = true)?.takeIf { it.steps.size > 1 } ?: return null
            val written = journey.written(laid) ?: return null
            return TripModel(written, written.by(laid, options, journey), laid.lines.orEmpty().map(::Drawn))
        }
    }
}
