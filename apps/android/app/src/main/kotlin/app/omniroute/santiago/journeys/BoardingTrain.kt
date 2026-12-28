package app.omniroute.santiago.journeys

import app.omniroute.santiago.board.BoardDataSource
import app.omniroute.santiago.board.FORMATION_RETRY_DELAYS_MS
import app.omniroute.santiago.board.FormationLoadState
import app.omniroute.santiago.board.FormationMissing
import app.omniroute.santiago.board.KanteBoardDataSource
import app.omniroute.santiago.board.OpendataTrainSource
import app.omniroute.santiago.board.PublicTrainSource
import app.omniroute.santiago.board.formatLineLabel
import app.omniroute.santiago.board.hasOccupancyData
import app.omniroute.santiago.board.isRailLine
import app.omniroute.santiago.board.uicOf
import app.omniroute.santiago.kante.KanteClient
import kante.v1.Occupancy
import kante.v1.Quay

// What the inline boarding strip (BoardingStrip.kt) asks for, without UI: the train boarded at the start of a ride
// (web: trainAtRide(st, 'board') in apps/web/src/app/station-walk.ts) and when it asks again by itself.

/**
 * Where the journey sheet's coach orders come from, with the traveller's class and wheelchair need for the coach it
 * recommends. Supplied by the app ([rememberBoardingFormationSource]); without one no strip is shown.
 */
class BoardingFormationSource
internal constructor(
    internal val data: BoardDataSource,
    internal val public: PublicTrainSource?,
    internal val travelClass: Int = 2,
    internal val wheelchair: Boolean = false,
)

/** [publicData]: ask transport.opendata.ch (public, keyless) where the engine has no coach order or forecast. */
fun boardingFormationSource(
    client: KanteClient,
    publicData: Boolean = true,
    travelClass: Int = 2,
    wheelchair: Boolean = false,
): BoardingFormationSource =
    BoardingFormationSource(
        data = KanteBoardDataSource(client),
        public = if (publicData) OpendataTrainSource() else null,
        travelClass = if (travelClass == 1) 1 else 2,
        wheelchair = wheelchair,
    )

/** The train boarded at the start of a ride, as the strip asks for it (web: `trainAtRide(st, 'board')`). */
internal data class BoardingTrain(
    /** The web strip's key: trip, day, timetabled departure, platform and its sectors. A delay keeps it. */
    val key: String,
    val operator: String?,
    val serviceDate: String,
    val number: String?,
    val tripId: String?,
    /** The boarding station's UIC, null outside Switzerland. */
    val uic: String?,
    /** Where you get off this trip (a train that splits is boarded in the part that stops there). */
    val toUic: String?,
    val toName: String?,
    val platformLabel: String,
    /** The timetable's sectors at the platform ("A-D"), shown when there is no coach order. */
    val sectors: String,
    /** Timetabled departure (else expected), Unix seconds: the public board and "published from" go by it. */
    val depSec: Long?,
    /** Live delay at the boarding stop in seconds, null without a live forecast. */
    val delayS: Int?,
    val lineLabel: String?,
    /** The engine's forecast with the plan (the boarding call's); null: none, asked of the public board. */
    val occupancy: Occupancy?,
    val quay: Quay,
)

/** A quay's UIC from its station id or sloid (the id is a sloid in the engine's journeys). */
internal fun quayUic(q: Quay): String? = uicOf(q.stationId, q.sloid.ifBlank { q.id })

/**
 * The boarding train of this ride, or null: not a train, a ride you are already on, or one that does not run
 * (cancelled, its boarding stop skipped). Through trains are boarded on their first trip and you get off its end.
 */
internal fun Part.Ride.boardingTrain(): BoardingTrain? {
    val leg = first
    if (!leg.hasLine() || !isRailLine(leg.line)) return null
    if (leg.onboard || leg.cancelled || leg.from.skipped || !leg.from.hasQuay()) return null
    val call = leg.from
    val q = call.quay
    val uic = quayUic(q)
    val aimed =
        when {
            call.hasAimedDep() -> call.aimedDep
            call.hasDep() -> call.dep
            else -> null
        }
    val delay = if (call.live && call.hasDep() && call.hasAimedDep()) call.dep - call.aimedDep else null
    val end = leg.to.takeIf { it.hasQuay() }?.quay
    return BoardingTrain(
        key = listOf(leg.tripId, leg.serviceDate, aimed?.toString().orEmpty(), q.label, q.sectors).joinToString("|"),
        operator = leg.line.operator.ifBlank { null },
        serviceDate = leg.serviceDate,
        number = if (leg.hasNumber()) leg.number.ifBlank { null } else null,
        tripId = leg.tripId.ifBlank { null },
        uic = uic,
        toUic = end?.let(::quayUic)?.takeIf { it != uic },
        toName = end?.stationName?.ifBlank { null },
        platformLabel = q.label,
        sectors = q.sectors,
        depSec = aimed?.toLong(),
        delayS = delay,
        lineLabel = formatLineLabel(leg.line).replace(" ", "").ifBlank { null },
        occupancy = call.takeIf { it.hasOccupancy() }?.occupancy?.takeIf(::hasOccupancyData),
        quay = q,
    )
}

/** When to ask again by itself; [backoff]: a step of the retry schedule (else a wait until it is published). */
internal data class BoardingRetry(val delayMs: Long, val backoff: Boolean)

/**
 * The web strip's automatic re-asks beyond the loader's own (it retries failures 2, 6, 15, 40 s): a coach order not
 * published yet is asked again just after it is due when that is within three hours, or on the retry schedule when it
 * is due (or its time is not known). null: nothing more by itself ("Try again" is left).
 */
internal fun boardingRetry(state: FormationLoadState, attempt: Int, nowMs: Long): BoardingRetry? {
    val u = state as? FormationLoadState.Unavailable ?: return null
    if (u.reason != FormationMissing.PENDING) return null
    val from = u.availableFromMs
    if (from == null || from <= nowMs + 60_000L) {
        return FORMATION_RETRY_DELAYS_MS.getOrNull(attempt)?.let { BoardingRetry(it, backoff = true) }
    }
    val wait = from + 20_000L - nowMs
    return if (wait < 3 * 3_600_000L) BoardingRetry(wait, backoff = false) else null
}
