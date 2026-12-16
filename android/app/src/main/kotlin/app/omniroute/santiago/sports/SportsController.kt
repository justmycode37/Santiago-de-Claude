package app.omniroute.santiago.sports

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal enum class Load { LOADING, READY, FAILED }
internal enum class AreaTab { RUNS, LIFTS, PLACES }
internal enum class Side { START, END }

/** Ask the map to show a box: a new id per request, so asking for the same box again moves the camera again. */
internal data class Fit(val id: Long, val box: GeoBox)

/** A point to draw on the map as the start or the end of the route. */
internal data class Ends(val start: Endpoint?, val end: Endpoint?)

/**
 * What the sports sheet is showing and doing. One per sport; all slow work (reading and parsing an area file, routing,
 * LiftRadar) runs off the main thread and only the result is written to the state.
 */
@Stable
internal class SportsController(
    val sport: Sport,
    private val repo: SportsRepository,
    private val store: SportsStore,
    private val scope: CoroutineScope,
    private val radar: LiftRadar?,
) {
    var areas by mutableStateOf<List<AreaInfo>>(emptyList()); private set
    var indexState by mutableStateOf(Load.LOADING); private set
    var query by mutableStateOf("")

    var open by mutableStateOf<AreaInfo?>(null); private set
    var area by mutableStateOf<Area?>(null); private set
    var areaState by mutableStateOf(Load.READY); private set
    var tab by mutableStateOf(AreaTab.RUNS)
    var grades by mutableStateOf<Set<Int>>(emptySet())
    var inQuery by mutableStateOf("")
    var roads by mutableStateOf(false)
    var picked by mutableStateOf<Pick?>(null); private set

    var planning by mutableStateOf(false); private set
    var start by mutableStateOf<Endpoint?>(null); private set
    var end by mutableStateOf<Endpoint?>(null); private set
    var picking by mutableStateOf<Side?>(null)
    var options by mutableStateOf<List<Route>>(emptyList()); private set
    var chosen by mutableStateOf(0)
    var computing by mutableStateOf(false); private set
    var note by mutableStateOf<String?>(null); private set

    var skiKmh by mutableStateOf(store.skiKmh()); private set
    var bikePreset by mutableStateOf(store.bikePreset()); private set
    var liftStatusOn by mutableStateOf(sport == Sport.SKI && store.liftStatus()); private set
    var status by mutableStateOf<LiftStatus?>(null); private set
    var statusLoading by mutableStateOf(false); private set
    var pisteMap by mutableStateOf<List<String>>(emptyList()); private set

    var fit by mutableStateOf<Fit?>(null); private set
    private var fitCounter = 0L
    private var user: LngLat? = null
    private var routeJob: Job? = null
    private var areaJob: Job? = null

    init {
        scope.launch {
            val list = repo.index(sport)
            areas = list.orEmpty()
            indexState = if (list == null) Load.FAILED else Load.READY
        }
    }

    fun retryIndex() {
        indexState = Load.LOADING
        scope.launch {
            val list = repo.index(sport)
            areas = list.orEmpty()
            indexState = if (list == null) Load.FAILED else Load.READY
        }
    }

    fun updateUser(at: LngLat?) {
        user = at
    }

    val ends get() = Ends(start, end)

    // ---- the areas ----

    fun openArea(info: AreaInfo) {
        areaJob?.cancel(); routeJob?.cancel()
        open = info
        area = repo.cached(sport, info.id)
        areaState = if (area == null) Load.LOADING else Load.READY
        tab = AreaTab.RUNS; grades = emptySet(); inQuery = ""; roads = false; picked = null
        planning = false; start = null; end = null; options = emptyList(); note = null; picking = null; status = null
        pisteMap = emptyList()
        fit(GeoBox(info.west, info.south, info.east, info.north))
        areaJob = scope.launch {
            val loaded = repo.area(sport, info.id)
            if (open?.id != info.id) return@launch
            area = loaded
            areaState = if (loaded == null) Load.FAILED else Load.READY
            if (loaded != null) {
                fit(GeoBox(loaded.west, loaded.south, loaded.east, loaded.north))
                if (sport == Sport.SKI) pisteMap = repo.pisteMaps()[info.id].orEmpty()
                if (liftStatusOn) readStatus(info, loaded)
            }
        }
    }

    fun closeArea() {
        areaJob?.cancel(); routeJob?.cancel()
        open = null; area = null; planning = false; start = null; end = null; options = emptyList(); picked = null
        picking = null; note = null; computing = false; status = null; pisteMap = emptyList()
    }

    /** Back: one step out: the picking of a point, the route, the picked place, the area. Returns false when there is none. */
    fun back(): Boolean = when {
        picking != null -> { picking = null; true }
        planning -> { endRoute(); true }
        picked != null -> { pick(null); true }
        open != null -> { closeArea(); true }
        else -> false
    }

    private fun fit(box: GeoBox) {
        fit = Fit(++fitCounter, box)
    }

    // ---- what is picked ----

    fun pick(p: Pick?) {
        picked = p
        val a = area ?: return
        if (p == null) return
        when (p.type) {
            PickType.TRACK -> a.tracks.getOrNull(p.index)?.let { t -> boxOf(t.line.points())?.let(::fit) }
            PickType.LIFT -> a.lifts.getOrNull(p.index)?.let { l -> boxOf(l.line.points())?.let(::fit) }
            PickType.SPOT -> a.spots.getOrNull(p.index)?.let { s -> boxOf(listOf(LngLat(s.lon, s.lat)))?.let(::fit) }
        }
    }

    fun endpoint(p: Pick, asStart: Boolean): Endpoint? {
        val a = area ?: return null
        return when (p.type) {
            PickType.SPOT -> a.spots.getOrNull(p.index)?.let { Endpoint(it.name.ifEmpty { SportsText.spotKind(it.kind) }, LngLat(it.lon, it.lat), p) }
            PickType.LIFT -> a.lifts.getOrNull(p.index)?.let {
                // a lift is ridden from its valley station (the first point); the route to it ends there
                Endpoint(it.name.ifEmpty { SportsText.liftKind(it.kind) }, LngLat(it.line.firstLon, it.line.firstLat), p)
            }
            PickType.TRACK -> a.tracks.getOrNull(p.index)?.let {
                val first = asStart
                Endpoint(
                    it.label.ifEmpty { SportsText.gradeName(sport, it.grade) },
                    if (first) LngLat(it.line.firstLon, it.line.firstLat) else LngLat(it.line.lastLon, it.line.lastLat), p,
                )
            }
        }
    }

    // ---- a route ----

    /** Opens the route panel with this end (null: none yet) and, if you are in the area, you as the start. */
    fun beginRoute(to: Endpoint? = null, from: Endpoint? = null) {
        planning = true
        if (to != null) end = to
        if (from != null) start = from
        if (start == null) start = yourPosition()
        picking = if (start == null) Side.START else if (end == null) Side.END else null
        compute()
    }

    fun endRoute() {
        routeJob?.cancel()
        planning = false; options = emptyList(); note = null; picking = null; computing = false
    }

    fun yourPosition(): Endpoint? {
        val u = user ?: return null
        val info = open ?: return null
        return if (info.contains(u.lon, u.lat, REACH_M)) Endpoint("Your position", u, null, you = true) else null
    }

    fun setEndpoint(side: Side, e: Endpoint?) {
        if (side == Side.START) start = e else end = e
        picking = null
        compute()
    }

    fun swap() {
        val s = start
        start = end; end = s
        compute()
    }

    fun beginPicking(side: Side) {
        picking = side
    }

    fun setSkiSpeed(kmh: Double) {
        skiKmh = kmh
        store.setSkiKmh(kmh)
        compute()
    }

    fun setBikeSpeed(preset: Int) {
        bikePreset = preset
        store.setBikePreset(preset)
        compute()
    }

    fun setLiftStatus(on: Boolean) {
        liftStatusOn = on
        store.setLiftStatus(on)
        val info = open
        val a = area
        if (!on) {
            status = null
            compute()
        } else if (info != null && a != null) readStatus(info, a)
    }

    private fun readStatus(info: AreaInfo, a: Area) {
        val r = radar ?: return
        statusLoading = true
        scope.launch {
            val s = withContext(Dispatchers.IO) { runCatching { r.status(info, a) }.getOrNull() }
            if (open?.id == info.id && liftStatusOn) {
                status = s
                compute()
            }
            statusLoading = false
        }
    }

    fun choose(i: Int) {
        if (i in options.indices) {
            chosen = i
            boxOfLines(routeLines(sport, options, i, false))?.let(::fit)
        }
    }

    /** Works the routes out again for the points, speed and lift status now. */
    fun compute() {
        routeJob?.cancel()
        val a = area
        val s = start
        val e = end
        if (!planning || a == null || s == null || e == null) {
            options = emptyList(); note = null; computing = false
            return
        }
        computing = true
        val kmh = skiKmh
        val bike = MtbRouter.PRESETS[bikePreset]
        val st = status
        routeJob = scope.launch {
            val result = try {
                withContext(Dispatchers.Default) {
                    if (sport == Sport.SKI) SkiRouter.options(a, s.at, e.at, kmh, if (liftStatusOn) liftWaits(a, st) else null)
                    else MtbRouter.options(a, s.at, e.at, bike.kmh, bike.climb)
                }
            } catch (c: CancellationException) {
                throw c
            } catch (_: Exception) {
                emptyList()
            }
            options = result
            chosen = 0
            computing = false
            note = if (result.isEmpty()) noWayNote(a, s, e) else null
            boxOfLines(routeLines(sport, result, 0, false))?.let(::fit)
        }
    }

    private fun noWayNote(a: Area, s: Endpoint, e: Endpoint): String {
        if (distM(s.at, e.at) < 25) return "The start and the end are the same place."
        return if (sport == Sport.SKI) "No way on skis between these two points on the runs and lifts that are open. Pick points on or near a run or a lift."
        else "No way by bike between these two points on the trails and lifts. Pick points on or near a trail or a lift."
    }

    // ---- the map ----

    /** A tap on the map: sets the point being picked, else picks what is there, else opens the area that is there. */
    fun mapTap(at: LngLat) {
        val a = area
        val side = picking
        if (a == null) {
            areasAt(areas, repo.loaded(sport), at.lon, at.lat, REACH_M).firstOrNull()?.let(::openArea)
            return
        }
        // (a route open and no point being picked: a tap on the map is not for it)
        if (planning && side == null) return
        if (side != null) {
            val p = nearestFeature(a, at.lon, at.lat)
            val e = p?.let { endpoint(it, side == Side.START) } ?: Endpoint("Point on the map", at)
            setEndpoint(side, e)
            return
        }
        pick(nearestFeature(a, at.lon, at.lat))
    }

    /** What the route is called in a sentence: "Aebi → Geils-Hahnenmoos". */
    fun routeTitle(): String = listOfNotNull(start?.title, end?.title).joinToString(" → ")
}
