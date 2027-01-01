package app.omniroute.santiago.journeys

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import app.omniroute.santiago.board.BoardDataSource
import app.omniroute.santiago.board.FORMATION_RETRY_DELAYS_MS
import app.omniroute.santiago.board.FormationCache
import app.omniroute.santiago.board.FormationLoadState
import app.omniroute.santiago.board.KanteBoardDataSource
import app.omniroute.santiago.board.SharedFormationCache
import app.omniroute.santiago.board.atPlatform
import app.omniroute.santiago.board.hasOccupancyData
import app.omniroute.santiago.board.isRailLine
import app.omniroute.santiago.board.loadFormationWithRetries
import app.omniroute.santiago.board.sectorList
import app.omniroute.santiago.board.stopFormationFor
import app.omniroute.santiago.board.uicOf
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.stations.StationTrain
import app.omniroute.santiago.stations.toTrainCoach
import kante.v1.Mode
import kante.v1.Occupancy
import kante.v1.Quay
import kante.v1.RideLeg
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/**
 * Where the journey sheet's coach orders come from, with the traveller's class and wheelchair need for the coach it
 * recommends. Supplied by the app ([rememberBoardingFormationSource]); without one no strip is shown.
 */
class BoardingFormationSource
internal constructor(
    internal val data: BoardDataSource,
    internal val travelClass: Int = 2,
    internal val wheelchair: Boolean = false,
)

fun boardingFormationSource(
    client: KanteClient,
    travelClass: Int = 2,
    wheelchair: Boolean = false,
): BoardingFormationSource =
    BoardingFormationSource(
        data = KanteBoardDataSource(client),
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
    /** The boarding station's UIC, null outside Switzerland. */
    val uic: String?,
    /** Where you get off this trip (a train that splits is boarded in the part that stops there). */
    val toUic: String?,
    val platformLabel: String,
    /** The timetable's sectors at the platform ("A-D"), shown when there is no coach order. */
    val sectors: String,
    /** Crowding at the boarding stop, when the journey includes a forecast. */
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
    val end = leg.to.takeIf { it.hasQuay() }?.quay
    return BoardingTrain(
        key = listOf(leg.tripId, leg.serviceDate, aimed?.toString().orEmpty(), q.label, q.sectors).joinToString("|"),
        operator = leg.line.operator.ifBlank { null },
        serviceDate = leg.serviceDate,
        number = if (leg.hasNumber()) leg.number.ifBlank { null } else null,
        uic = uic,
        toUic = end?.let(::quayUic)?.takeIf { it != uic },
        platformLabel = q.label,
        sectors = q.sectors,
        occupancy = call.takeIf { it.hasOccupancy() }?.occupancy?.takeIf(::hasOccupancyData),
        quay = q,
    )
}

/** The vehicle of this ride in the 3D view of the station where you get on or, [arriving], off. */
internal fun Part.Ride.inStation(arriving: Boolean): StationTrain.Ride? {
    val leg = if (arriving) legs.last() else first
    val quay = (if (arriving) leg.to else leg.from).quay
    val kind =
        when (leg.line.mode) {
            Mode.MODE_RAIL -> "train"
            Mode.MODE_TRAM -> "tram"
            Mode.MODE_BUS -> "bus"
            else -> return null
        }
    val hop = if (arriving) leg.intermediateCount else 0
    val way =
        StationWire.Ride(
            arriving = arriving,
            bearing = if (!arriving && leg.hasBearing()) leg.bearing.toDouble() else null,
            geometry = leg.geometry,
            path = leg.path,
            rail = kind == "train",
            straight = hop in leg.straightHopsList,
        )
    val service =
        when {
            !arriving -> boardingTrain()?.let { leg.service(index, arriving = false, it.toUic, split?.destination) }
            kind == "train" && isRailLine(leg.line) && !leg.cancelled && !leg.to.skipped ->
                leg.service(index, arriving = true)
            else -> null
        }
    return StationTrain.Ride(
        kind,
        quayUic(quay).orEmpty(),
        quay.label,
        sectorList(quay.sectors),
        at = if (quay.hasPos()) StationPoint.Coordinate(quay.pos.lat, quay.pos.lon) else null,
        heading = StationWire.heading(way),
        service = service,
        arriving = arriving,
        title =
            listOf(if (kind == "train") "" else kind.replaceFirstChar(Char::uppercase), leg.line.name)
                .joinToString(" ")
                .trim(),
    )
}

private fun RideLeg.service(leg: Int, arriving: Boolean, toUic: String? = null, section: String? = null) =
    StationTrain.Service(
        leg,
        line.operator.ifBlank { null },
        serviceDate,
        if (hasNumber()) number.ifBlank { null } else null,
        arriving,
        toUic,
        section,
    )

/** This train with its published coaches, if it is known where they stand. Else as it was, with typical ones. */
private fun StationTrain.Ride.formed(state: FormationLoadState): StationTrain.Ride {
    val asked = service ?: return this
    val at = stopFormationFor(state, uic, null, asked.toUic, asked.arriving, asked.section)
    val coaches = at.coaches ?: return this
    return copy(coaches = coaches.map { it.atPlatform(recommended = false).toTrainCoach() }, sectors = at.sectors)
}

/** Looks up the coaches of the trains among [rides] and tells [onRides] of each that is found, late ones too. */
internal suspend fun formRides(
    rides: List<StationTrain.Ride>,
    source: BoardDataSource,
    cache: FormationCache = SharedFormationCache.instance,
    retryDelaysMs: LongArray = FORMATION_RETRY_DELAYS_MS,
    onRides: (List<StationTrain.Ride>) -> Unit,
) = coroutineScope {
    val known = rides.toMutableList()
    rides.forEachIndexed { i, ride ->
        val asked = ride.service ?: return@forEachIndexed
        launch {
            val state =
                loadFormationWithRetries(
                    source,
                    asked.operator,
                    asked.serviceDate,
                    asked.number,
                    cache = cache,
                    retryDelaysMs = retryDelaysMs,
                ) {}
            val formed = ride.formed(state)
            if (formed != ride) {
                known[i] = formed
                onRides(known.toList())
            }
        }
    }
}

/** [rides] for the station's 3D view. */
@Composable
internal fun rememberFormedRides(
    rides: List<StationTrain.Ride>,
    client: KanteClient,
): List<StationTrain.Ride> {
    var formed by remember(rides, client) { mutableStateOf(rides) }
    LaunchedEffect(rides, client) {
        formRides(rides, KanteBoardDataSource(client)) { formed = it }
    }
    return formed
}
