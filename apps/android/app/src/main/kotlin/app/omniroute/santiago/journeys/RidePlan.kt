package app.omniroute.santiago.journeys

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import app.omniroute.santiago.board.BoardDataSource
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.board.FORMATION_RETRY_DELAYS_MS
import app.omniroute.santiago.board.FormationCache
import app.omniroute.santiago.board.FormationLoadState
import app.omniroute.santiago.board.SharedFormationCache
import app.omniroute.santiago.board.boardingCoachesOf
import app.omniroute.santiago.board.json
import app.omniroute.santiago.board.loadFormationWithRetries
import app.omniroute.santiago.board.stopFormationFor
import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationTrain
import app.omniroute.santiago.stations.array
import app.omniroute.santiago.stations.json
import app.omniroute.santiago.stations.ridePlans
import app.omniroute.santiago.transfers.evidence
import app.omniroute.santiago.transfers.stationUic
import kante.v1.Coord
import kante.v1.Formation
import kante.v1.Journey
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.Walk
import kante.v1.WalkKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.transformWhile
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/** One end of a train ride: its platform, the model of its station and the other end of the walk there. */
internal data class RideEnd(val quay: Quay, val key: String?, val walk: StationWire.Endpoint?)

internal data class TrainRide(val part: Part.Ride, val board: RideEnd, val alight: RideEnd)

/**
 * The trains one changes between with nothing else on the way, in order, the one of [leg] among them: their coaches are
 * chosen together (ways/ride.rs). Empty: there is no train to board. [key]: the model a platform's station is in.
 */
internal fun Journey.trainRow(leg: Int, key: (Quay) -> String?): List<TrainRide> {
    val parts = parts()
    val rides = parts.filterIsInstance<Part.Ride>()
    fun feet(n: Int): List<Walk> {
        val start = rides.getOrNull(n - 1)?.let { parts.indexOf(it) + 1 } ?: 0
        val end = rides.getOrNull(n)?.let(parts::indexOf) ?: parts.size
        return parts.subList(start, end).map { (it as Part.Foot).walk }
    }
    // (a stay on the way is no change: one can board anywhere after it)
    fun isChange(n: Int) = n in 1..rides.lastIndex && feet(n).none { it.toVia || it.fromVia }
    fun facts(quay: Quay) =
        quay.evidence(key(quay), if (quay.hasPos()) StationWire.Position(quay.pos.lat, quay.pos.lon) else null)
    fun outside(at: Coord) = StationWire.Evidence(outside = StationWire.Position(at.lat, at.lon))
    fun change(n: Int) =
        StationWire.transfer(
            StationWire.Transfer(change = true, from = facts(rides[n - 1].to.quay), to = facts(rides[n].from.quay)),
        )
    fun board(n: Int): RideEnd {
        val quay = rides[n].from.quay
        val way =
            if (isChange(n)) change(n)
            else {
                val walks = feet(n)
                val first =
                    walks.drop(walks.indexOfLast { it.toVia } + 1).let { l ->
                        l.lastOrNull { it.fromVia } ?: l.firstOrNull()
                    }
                first
                    ?.takeIf { it.from.hasPos() }
                    ?.let {
                        StationWire.transfer(
                            StationWire.Transfer(from = outside(it.from.pos), to = facts(quay), via = it.fromVia),
                        )
                    }
            }
        return RideEnd(quay, key(quay), way?.takeIf { it.key == key(quay) }?.from)
    }
    fun alight(n: Int): RideEnd {
        val quay = rides[n].to.quay
        val way =
            if (isChange(n + 1)) change(n + 1)
            else {
                val walks = feet(n + 1).takeWhile { !it.fromVia }
                val last = walks.firstOrNull { it.toVia } ?: walks.lastOrNull()
                last
                    ?.takeIf { it.to.hasPos() }
                    ?.let {
                        StationWire.transfer(
                            StationWire.Transfer(from = facts(quay), to = outside(it.to.pos), via = it.toVia),
                        )
                    }
            }
        return RideEnd(quay, key(quay), way?.takeIf { it.key == key(quay) }?.to)
    }
    val own = rides.indexOfFirst { it.index == leg }
    if (own < 0 || !rides[own].isTrain) return emptyList()
    var first = own
    while (isChange(first) && rides[first - 1].isTrain) first--
    var last = own
    while (isChange(last + 1) && rides[last + 1].isTrain) last++
    return (first..last).map { TrainRide(rides[it], board(it), alight(it)) }
}

private val Part.Ride.isTrain
    get() = first.line.mode == Mode.MODE_RAIL
private val Walk.toVia
    get() = kind == WalkKind.WALK_KIND_TO_VIA
private val Walk.fromVia
    get() = kind == WalkKind.WALK_KIND_FROM_VIA

/** What the coaches are chosen for. */
internal data class RidePrefs(val route: StationRouter.Prefs, val travelClass: Int = 2)

/** What to say of the train of [leg] where you get on ([StationTrain.Plan.board]) and where you get off. */
internal data class RidePlan(val board: StationTrain.Plan?, val alight: StationTrain.Plan?)

/** Asks for the coach and the doors of the train of [leg], chosen together with the trains before and after it. */
internal suspend fun ridePlan(
    row: List<TrainRide>,
    formations: List<Formation?>,
    leg: Int,
    prefs: RidePrefs,
    load: suspend (String) -> Station3D.Model?,
): RidePlan? =
    withContext(Dispatchers.Default) {
        suspend fun end(e: RideEnd, needed: Boolean): JSONObject {
            val model = if (needed) e.key?.let { load(it) } else null
            return JSONObject()
                .put("station", model?.rules?.id)
                .put("uic", quayUic(e.quay).orEmpty())
                .put("ref", e.quay.label)
                .put("sectors", e.quay.sectors)
                .put("walk", model?.let { e.walk?.inModel(it) })
        }
        val trains = JSONArray()
        row.forEachIndexed { i, r ->
            val known = formations[i] != null
            val through = r.part.legs.size == 1
            trains.put(
                JSONObject()
                    .put("formation", formations[i]?.json())
                    .put("section", r.part.split?.destination)
                    .put("through", through)
                    .put("board", end(r.board, known || r.part.index == leg))
                    .put("alight", end(r.alight, known && through)),
            )
        }
        val ride = JSONObject().put("cls", prefs.travelClass).put("prefs", prefs.route.json()).put("trains", trains)
        val all = ridePlans(ride)
        all?.optJSONObject(row.indexOfFirst { it.part.index == leg })?.let {
            RidePlan(StationTrain.plan(it, "board"), StationTrain.plan(it, "alight"))
        }
    }

/** The whole platform, wherever along it one stands: which coach is best is asked for that. */
private fun StationWire.Endpoint.inModel(model: Station3D.Model): JSONObject {
    val at = position?.let { model.toLocal(it.lat, it.lon).json() }
    val stop = reference?.let { JSONObject().put("uic", uic).put("ref", it + sector.orEmpty()) }
    return JSONObject()
        .put("stop", stop)
        .put("xy", at)
        .put("number", number)
        .put("uic", uic.takeIf { tolerance != null })
        .put("tolerance", tolerance)
}

/**
 * Plans the train of [leg] with the coaches that can be had, and again when those of a train of the [row] come late.
 * [onPlan] also gets what is known of its own coaches.
 */
internal suspend fun planRide(
    row: List<TrainRide>,
    leg: Int,
    source: BoardDataSource,
    prefs: RidePrefs,
    load: suspend (String) -> Station3D.Model?,
    cache: FormationCache = SharedFormationCache.instance,
    retryDelaysMs: LongArray = FORMATION_RETRY_DELAYS_MS,
    onPlan: (RidePlan?, FormationLoadState) -> Unit,
) = coroutineScope {
    val own = row.indexOfFirst { it.part.index == leg }.takeIf { it >= 0 } ?: return@coroutineScope
    val states = MutableStateFlow(List<FormationLoadState>(row.size) { FormationLoadState.Loading() })
    row.forEachIndexed { i, r ->
        val trip = r.part.first
        launch {
            loadFormationWithRetries(
                source,
                trip.line.operator,
                trip.serviceDate,
                trip.number,
                cache = cache,
                retryDelaysMs = retryDelaysMs,
            ) { state ->
                states.update { all -> all.mapIndexed { k, s -> if (k == i) state else s } }
            }
        }
    }
    states
        .transformWhile { all ->
            emit(all)
            all.any { it is FormationLoadState.Loading }
        }
        // (one that failed is looked for again meanwhile: the others need not wait for it)
        .filter { all -> all.none { it is FormationLoadState.Loading && !it.retrying } }
        .distinctUntilChanged { a, b -> a.formations() == b.formations() }
        .collect { all -> onPlan(ridePlan(row, all.formations(), leg, prefs, load), all[own]) }
}

private fun List<FormationLoadState>.formations() = map { (it as? FormationLoadState.Loaded)?.formation }

/** What the station's 3D view shows of the trains you get on and off there. */
internal data class StationPlans(
    val boarding: BoardingCoaches?,
    val board: StationTrain.Plan? = null,
    val alight: StationTrain.Plan? = null,
)

/**
 * [shown], the coaches of the train boarded in a station, with the coach and the doors chosen for the whole ride. The
 * trains are those of [rides] that stand in it, on [journey].
 */
@Composable
internal fun rememberStationPlans(
    shown: BoardingCoaches?,
    journey: Journey?,
    rides: List<StationTrain.Ride>,
    source: BoardingFormationSource,
    route: StationRouter.Prefs,
): StationPlans {
    var plans by remember(shown, journey, rides, source, route) { mutableStateOf(StationPlans(shown)) }
    val context = LocalContext.current.applicationContext
    LaunchedEffect(shown, journey, rides, source, route) {
        if (journey == null) return@LaunchedEffect
        val keys = StationCatalog.index(context).byUic
        val prefs =
            RidePrefs(
                route.copy(wheelchair = shown?.wheelchair ?: source.wheelchair),
                shown?.travelClass ?: source.travelClass,
            )
        for (at in rides.mapNotNull { it.service }) launch {
            val row =
                withContext(Dispatchers.Default) { journey.trainRow(at.leg) { q -> q.stationUic()?.let(keys::get) } }
            planRide(row, at.leg, source.data, prefs, { modelOf(context, it) }) { plan, state ->
                plans =
                    if (at.arriving) plans.copy(alight = plan?.alight)
                    else {
                        val ride = row.first { it.part.index == at.leg }
                        plans.copy(
                            boarding = (shown ?: ride.coaches(state, prefs)).planned(plan?.board),
                            board = plan?.board,
                        )
                    }
            }
        }
    }
    return plans
}

private suspend fun modelOf(context: Context, key: String): Station3D.Model? =
    try {
        StationCatalog.load(context, key).model
    } catch (e: kotlinx.coroutines.CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }

private fun TrainRide.coaches(state: FormationLoadState, prefs: RidePrefs): BoardingCoaches {
    val uic = quayUic(board.quay)
    val view = stopFormationFor(state, uic, board.quay.sectors, quayUic(alight.quay), section = part.split?.destination)
    return boardingCoachesOf(view, uic, board.quay.label, prefs.travelClass, prefs.route.wheelchair)
}

/** The one coach of the [plan] in place of all that suit, and the sector of its door. */
internal fun BoardingCoaches.planned(plan: StationTrain.Plan?): BoardingCoaches {
    val end = plan?.end ?: return this
    val mine = end.index.takeIf { plan.nearest == null }
    val sectors = end.door?.sector?.let(::listOf) ?: mine?.let { coaches.getOrNull(it)?.sectors } ?: return this
    return copy(coaches = coaches.mapIndexed { i, c -> c.copy(recommended = i == mine) }, pickSectors = sectors)
}
