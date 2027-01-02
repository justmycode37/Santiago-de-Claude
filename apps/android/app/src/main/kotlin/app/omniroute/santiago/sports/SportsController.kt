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

internal enum class Load {
    LOADING,
    READY,
    FAILED,
}

internal enum class AreaTab {
    RUNS,
    LIFTS,
    PLACES,
}

internal enum class Side {
    START,
    END,
}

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
    /** Your measured speed ("Mine"); null: not offered. */
    val speed: SportsSpeed? = null,
) {
    var areas by mutableStateOf<List<AreaInfo>>(emptyList())
        private set

    var indexState by mutableStateOf(Load.LOADING)
        private set

    var query by mutableStateOf("")
    var skiDay by mutableStateOf<SkiDayDraft?>(null)

    var open by mutableStateOf<AreaInfo?>(null)
        private set

    var area by mutableStateOf<Area?>(null)
        private set

    var areaState by mutableStateOf(Load.READY)
        private set

    var tab by mutableStateOf(AreaTab.RUNS)
    var grades by mutableStateOf<Set<Int>>(emptySet())
    var inQuery by mutableStateOf("")
    var roads by mutableStateOf(false)
    var picked by mutableStateOf<Pick?>(null)
        private set

    var planning by mutableStateOf(false)
        private set

    var start by mutableStateOf<Endpoint?>(null)
        private set

    var end by mutableStateOf<Endpoint?>(null)
        private set

    var picking by mutableStateOf<Side?>(null)
    var options by mutableStateOf<List<Route>>(emptyList())
        private set

    var chosen by mutableStateOf(0)
    var stepsOpen by mutableStateOf(false)
    var computing by mutableStateOf(false)
        private set

    var note by mutableStateOf<String?>(null)
        private set

    var skiKmh by mutableStateOf(store.skiKmh())
        private set

    var bikePreset by mutableStateOf(store.bikePreset())
        private set

    var liftStatusOn by mutableStateOf(sport == Sport.SKI && store.liftStatus())
        private set

    var status by mutableStateOf<LiftStatus?>(null)
        private set

    var statusLoading by mutableStateOf(false)
        private set

    var pisteMap by mutableStateOf<List<String>>(emptyList())
        private set

    /** The operators' piste maps of the area open and of those holding you (boxes overlap), in full. */
    private var pisteMapsAll by mutableStateOf<Map<String, List<PisteMap>>>(emptyMap())

    /** "Mine" picked as the speed: the measured one is used while there is one. */
    var useMine by mutableStateOf(speed != null && store.useMine(sport))
        private set

    /**
     * Down on skis or by bike only, no lift ridden down: a journey's Ski down / Ride down (the journeys ride down
     * already).
     */
    var downOnly by mutableStateOf(false)
        private set

    /** The area the route was found in (boxes overlap: not always the one open). */
    var routedIn by mutableStateOf<AreaInfo?>(null)
        private set

    var fit by mutableStateOf<Fit?>(null)
        private set

    private var fitCounter = 0L
    private var user: LngLat? = null

    /** Which missing endpoint can use the first fresh in-area fix, including a swapped route. */
    private var positionSide: Side? = null
    private var routeJob: Job? = null
    private var areaJob: Job? = null
    private var statusJob: Job? = null
    private var fitPending = false

    /** The last box asked of the map, to show again when the sheet comes back (SportsSheetMemory). */
    private var lastFit: GeoBox? = null

    /**
     * The alternative chosen before the sheet left: kept when the routes are worked out again, until you change the
     * route.
     */
    private var keptChoice: Int? = null

    /**
     * The hardest grade of the active route before a speed/status change: re-selects the matching grade after
     * recomputing.
     */
    private var preferredHardest: Int? = null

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
        val side = positionSide ?: return
        if (!planning || picking != side || (if (side == Side.START) start else end) != null) return
        putEndpoint(side, yourPosition() ?: return)
        if (start == null) picking = Side.START else if (end == null) picking = Side.END
    }

    val ends
        get() = Ends(start, end)

    // ---- the areas ----

    fun openArea(info: AreaInfo) {
        skiDay = null
        areaJob?.cancel()
        cancelStatus()
        routeJob?.cancel()
        positionSide = null
        keptChoice = null
        preferredHardest = null
        open = info
        area = repo.cached(sport, info.id)
        areaState = if (area == null) Load.LOADING else Load.READY
        tab = AreaTab.RUNS
        grades = emptySet()
        inQuery = ""
        roads = false
        picked = null
        planning = false
        start = null
        end = null
        options = emptyList()
        note = null
        picking = null
        status = null
        stepsOpen = false
        pisteMap = emptyList()
        routedIn = null
        downOnly = false
        fit(GeoBox(info.west, info.south, info.east, info.north))
        areaJob = scope.launch {
            val loaded = repo.area(sport, info.id)
            if (open?.id != info.id) return@launch
            val pendingRoute = planning && area == null
            if (loaded != null) fit(GeoBox(loaded.west, loaded.south, loaded.east, loaded.north))
            area = loaded
            areaState = if (loaded == null) Load.FAILED else Load.READY
            if (loaded != null) {
                // A route started while the map links load already uses this area.
                if (pendingRoute) compute()
                if (sport == Sport.SKI) {
                    pisteMap = repo.pisteMaps()[info.id].orEmpty()
                    pisteMapsAll = repo.pisteMapEntries()
                }
                if (liftStatusOn) readStatus(info, loaded)
            }
        }
    }

    fun closeArea() {
        skiDay = null
        areaJob?.cancel()
        cancelStatus()
        routeJob?.cancel()
        positionSide = null
        keptChoice = null
        preferredHardest = null
        open = null
        area = null
        planning = false
        start = null
        end = null
        options = emptyList()
        picked = null
        picking = null
        note = null
        computing = false
        status = null
        pisteMap = emptyList()
        stepsOpen = false
    }

    /**
     * Back: one step out: the picking of a point, the route, the picked place, the area. Returns false when there is
     * none.
     */
    fun back(): Boolean =
        when {
            skiDay != null -> {
                skiDay = null
                true
            }
            picking != null -> {
                picking = null
                true
            }
            planning -> {
                endRoute()
                true
            }
            picked != null -> {
                pick(null)
                true
            }
            open != null -> {
                closeArea()
                true
            }
            else -> false
        }

    private fun fit(box: GeoBox) {
        lastFit = box
        fit = Fit(++fitCounter, box)
    }

    // ---- kept while the sheet is away (SportsSheetMemory) ----

    /** The position can be at either end after swapping. A route and its camera box can also contain that fix. */
    fun snapshot(): SportsSnapshot {
        val side =
            when {
                start?.you == true -> Side.START
                end?.you == true -> Side.END
                else -> positionSide
            }
        return SportsSnapshot(
            sport = sport,
            query = query,
            open = open,
            tab = tab,
            grades = grades,
            inQuery = inQuery,
            roads = roads,
            picked = picked,
            planning = planning,
            start = start?.takeUnless { it.you },
            end = end?.takeUnless { it.you },
            picking = picking,
            options = if (side == null) options else emptyList(),
            chosen = chosen,
            note = note.takeIf { side == null },
            downOnly = downOnly,
            routedIn = routedIn,
            positionSide = side.takeIf { planning },
            lastFit = lastFit.takeIf { side == null },
            stepsOpen = stepsOpen,
            skiDay = skiDay,
        )
    }

    /**
     * Shows a [snapshot] again: the area (from memory, else read again), its tab and filters, the pick, the route and
     * the alternative chosen, and the map's last box. Lift status is read again when it is on; the routes are worked
     * out again only when none were kept (or one of the endpoints was you).
     */
    fun restore(s: SportsSnapshot) {
        if (s.sport != sport) return
        query = s.query
        val info = s.open ?: return
        areaJob?.cancel()
        cancelStatus()
        routeJob?.cancel()
        open = info
        area = repo.cached(sport, info.id)
        areaState = if (area == null) Load.LOADING else Load.READY
        tab = s.tab
        grades = s.grades
        inQuery = s.inQuery
        roads = s.roads
        picked = s.picked
        planning = s.planning
        start = s.start
        end = s.end
        downOnly = s.downOnly
        routedIn = s.routedIn
        options = s.options
        note = s.note
        computing = false
        status = null
        pisteMap = emptyList()
        stepsOpen = s.stepsOpen
        skiDay = s.skiDay
        positionSide = s.positionSide
        picking = positionSide ?: s.picking
        keptChoice = s.chosen
        preferredHardest = null
        chosen = s.chosen.takeIf { it in options.indices } ?: 0
        fit(s.lastFit ?: GeoBox(info.west, info.south, info.east, info.north))
        areaJob = scope.launch {
            val loaded = area ?: repo.area(sport, info.id)
            if (open?.id != info.id) return@launch
            area = loaded
            areaState = if (loaded == null) Load.FAILED else Load.READY
            if (loaded == null) return@launch
            if (sport == Sport.SKI) {
                pisteMap = repo.pisteMaps()[info.id].orEmpty()
                pisteMapsAll = repo.pisteMapEntries()
            }
            if (liftStatusOn) readStatus(info, loaded, refreshWaits = true)
            else if (planning && options.isEmpty()) compute()
        }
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

    fun endpoint(p: Pick, asStart: Boolean): Endpoint? = endpointIn(p, asStart)?.copy(areaId = open?.id)

    private fun endpointIn(p: Pick, asStart: Boolean): Endpoint? {
        val a = area ?: return null
        return when (p.type) {
            PickType.SPOT ->
                a.spots.getOrNull(p.index)?.let {
                    Endpoint(it.name.ifEmpty { SportsText.spotKind(it.kind) }, LngLat(it.lon, it.lat), p)
                }
            PickType.LIFT ->
                a.lifts.getOrNull(p.index)?.let {
                    // a lift is ridden from its valley station (the first point); the route to it ends there
                    Endpoint(
                        it.name.ifEmpty { SportsText.liftKind(it.kind) },
                        LngLat(it.line.firstLon, it.line.firstLat),
                        p,
                    )
                }
            PickType.TRACK ->
                a.tracks.getOrNull(p.index)?.let {
                    val first = asStart
                    Endpoint(
                        it.label.ifEmpty { SportsText.gradeName(sport, it.grade) },
                        if (first) LngLat(it.line.firstLon, it.line.firstLat)
                        else LngLat(it.line.lastLon, it.line.lastLat),
                        p,
                    )
                }
        }
    }

    // ---- a route ----

    /** Opens the route panel with this end (null: none yet) and, if you are in the area, you as the start. */
    fun beginRoute(to: Endpoint? = null, from: Endpoint? = null) {
        skiDay = null
        keptChoice = null
        preferredHardest = null
        planning = true
        if (to != null) end = to
        if (from != null) start = from
        if (start == null) start = yourPosition()
        picking = if (start == null) Side.START else if (end == null) Side.END else null
        compute()
    }

    /**
     * A journey's way on skis or by bike (Ski down / Ride down, Ski there / Ride there), or the way to or from a place
     * (a place card's "Ski route", a long press's "Ski here" / "Ride from here"): opens its area and the route, down
     * only when asked. A place's route starts from you when you are in the area (else the start is picked next); from a
     * place, the end is picked next. False when the area is not in the list (yet).
     */
    fun openTrip(r: SportsTripRequest): Boolean {
        val info =
            areas.firstOrNull { it.id == r.areaId }
                ?: (if (r.role == TripRole.JOURNEY) null else areaOfPlace(r.to))
                ?: return false
        if (open?.id != info.id) openArea(info)
        skiDay = null
        routeJob?.cancel()
        positionSide = null
        keptChoice = null
        preferredHardest = null
        stepsOpen = false
        planning = true
        picking = null
        picked = null
        when (r.role) {
            TripRole.JOURNEY -> {
                start = Endpoint(r.fromTitle, r.from, areaId = info.id)
                end = Endpoint(r.toTitle, r.to, areaId = info.id)
                downOnly = r.downOnly
                compute()
            }
            TripRole.TO_PLACE -> {
                start = null
                downOnly = false
                options = emptyList()
                note = null
                beginRoute(to = Endpoint(r.toTitle, r.to, areaId = info.id))
                positionSide = Side.START.takeIf { start == null }
            }
            TripRole.FROM_PLACE -> {
                end = null
                downOnly = false
                options = emptyList()
                note = null
                beginRoute(from = Endpoint(r.fromTitle, r.from, areaId = info.id))
            }
        }
        return true
    }

    /**
     * The area a place's route is planned in: of those holding it (boxes overlap), the one whose runs and lifts are
     * nearest, of those loaded.
     */
    private fun areaOfPlace(at: LngLat): AreaInfo? =
        areasAt(areasHolding(areas, at), repo.loaded(sport), at.lon, at.lat, REACH_M).firstOrNull()

    fun endRoute() {
        routeJob?.cancel()
        positionSide = null
        keptChoice = null
        preferredHardest = null
        downOnly = false
        stepsOpen = false
        planning = false
        options = emptyList()
        note = null
        picking = null
        computing = false
    }

    fun yourPosition(): Endpoint? {
        val u = user ?: return null
        val info = open ?: return null
        return if (info.contains(u.lon, u.lat, REACH_M))
            Endpoint("Your position", u, null, you = true, areaId = info.id)
        else null
    }

    fun setEndpoint(side: Side, e: Endpoint?) {
        keptChoice = null
        preferredHardest = null
        putEndpoint(side, e)
    }

    private fun putEndpoint(side: Side, e: Endpoint?) {
        positionSide = null
        if (side == Side.START) start = e else end = e
        picking = null
        compute()
    }

    fun swap() {
        keptChoice = null
        preferredHardest = null
        val s = start
        start = end
        end = s
        positionSide = positionSide?.let { if (it == Side.START) Side.END else Side.START }
        picking = picking?.let { if (it == Side.START) Side.END else Side.START }
        compute()
    }

    fun beginPicking(side: Side) {
        picking = side
    }

    fun setSkiSpeed(kmh: Double) {
        keptChoice = null
        preferredHardest = options.getOrNull(chosen)?.hardest
        skiKmh = kmh
        useMine = false
        store.setUseMine(sport, false)
        store.setSkiKmh(kmh)
        compute(fitCamera = false)
    }

    fun setBikeSpeed(preset: Int) {
        keptChoice = null
        preferredHardest = options.getOrNull(chosen)?.hardest
        bikePreset = preset
        useMine = false
        store.setUseMine(sport, false)
        store.setBikePreset(preset)
        compute(fitCamera = false)
    }

    /** The measured speed, km/h, while enough is measured; null otherwise (no "Mine" then). */
    val mineKmh: Double?
        get() = speed?.kmh

    /** Picks "Mine" (the measured speed) or one of the presets again. */
    fun setMine(on: Boolean) {
        keptChoice = null
        preferredHardest = options.getOrNull(chosen)?.hardest
        useMine = on && speed != null
        store.setUseMine(sport, useMine)
        compute(fitCamera = false)
    }

    /** The ski speed in use: "Mine" while measured, else the one picked. */
    val skiSpeedInUse: Double
        get() = (if (useMine) mineKmh else null) ?: skiKmh

    /**
     * The bike speed and climbing rate in use: "Mine" while measured (its climb, else the presets' ratio), else the
     * preset.
     */
    val bikeSpeedInUse: Pair<Double, Double>
        get() {
            val mine = if (useMine) speed?.kmh else null
            if (mine != null) return mine to (speed?.climb ?: (mine * MtbRouter.CLIMB_PER_KMH))
            val p = MtbRouter.PRESETS[bikePreset]
            return p.kmh to p.climb
        }

    /**
     * The piste map to show: of the areas holding you (boxes overlap) one that puts you on its picture, else the open
     * area's first; and where you are on it (null: not on it). Only your position on the device is used: nothing is
     * sent.
     */
    fun pisteMapToShow(): Pair<PisteMap, DoubleArray?>? {
        val info = open ?: return null
        val u = user
        val ids = listOf(info.id) + (u?.let { areasHolding(areas, it).map { a -> a.id } }.orEmpty() - info.id)
        val (_, m) =
            PisteMapMath.pick(
                pisteMapsAll,
                if (u != null && !info.contains(u.lon, u.lat, REACH_M)) listOf(info.id) else ids,
                u,
            ) ?: return null
        return m to u?.let { PisteMapMath.onMap(m, it) }
    }

    fun setLiftStatus(on: Boolean) {
        val changed = liftStatusOn != on
        liftStatusOn = on
        store.setLiftStatus(on)
        val info = open
        val a = area
        if (!on) {
            cancelStatus()
            status = null
            refreshRouteForLifts()
        } else if (info != null && a != null) readStatus(info, a, changed)
    }

    /** A one-off Ski day inquiry never turns on lift busyness or changes routing. */
    suspend fun checkDayLifts(info: AreaInfo, area: Area): LiftStatus? =
        withContext(Dispatchers.IO) { radar?.status(info, area) }

    private fun cancelStatus() {
        statusJob?.cancel()
        statusJob = null
        statusLoading = false
    }

    private fun refreshRouteForLifts() {
        // A swap or endpoint edit already in progress owns the next selection and camera.
        if (!computing && options.isNotEmpty()) {
            keptChoice = null
            preferredHardest = options.getOrNull(chosen)?.hardest
        }
        compute(fitCamera = computing && fitPending)
    }

    private fun readStatus(info: AreaInfo, a: Area, refreshWaits: Boolean = false) {
        val r = radar ?: return
        statusJob?.cancel()
        statusLoading = true
        statusJob = scope.launch {
            val s = withContext(Dispatchers.IO) { runCatching { r.status(info, a) }.getOrNull() }
            if (open?.id == info.id && liftStatusOn) {
                val refresh = refreshWaits || status?.open != s?.open || (planning && options.isEmpty() && !computing)
                status = s
                if (refresh) refreshRouteForLifts()
            }
            statusLoading = false
        }
    }

    fun choose(i: Int, fitCamera: Boolean = true) {
        if (i in options.indices) {
            keptChoice = null
            preferredHardest = if (computing && !fitPending) options[i].hardest else null
            chosen = i
            if (fitCamera) boxOfLines(routeLines(sport, options, i, false))?.let(::fit)
        }
    }

    /**
     * Works the routes out again for the points, speed and lift status now. Area boxes overlap: the route is looked for
     * in every area holding the end (the one it was picked in first, then the nearest), those holding the start before
     * the others, and the first with a way there is taken (pickArea).
     */
    fun compute(fitCamera: Boolean = true) {
        routeJob?.cancel()
        val a = area
        val s = start
        val e = end
        val info = open
        if (!planning || a == null || s == null || e == null) {
            options = emptyList()
            note = null
            computing = false
            return
        }
        fitPending = fitCamera
        computing = true
        val kmh = skiSpeedInUse
        val (bikeKmh, climb) = bikeSpeedInUse
        val st = status
        val statusOn = liftStatusOn
        val list = areas
        val down = downOnly
        routeJob = scope.launch {
            var lostAll = false
            val result =
                try {
                    val named = (areasHolding(list, e.at) + listOfNotNull(info)).distinctBy { it.id }
                    val tappedId = e.areaId ?: info?.id
                    val tapped = named.firstOrNull { it.id == tappedId }
                    val loaded = HashMap<String, Area>()
                    if (info != null) loaded[info.id] = a
                    for (x in named) if (x.id !in loaded) repo.area(sport, x.id)?.let { loaded[x.id] = it }
                    val (near, lost) =
                        loadedThere(
                            named,
                            { it.id in loaded },
                            areasAt(named, loaded, e.at.lon, e.at.lat, REACH_M),
                            tapped,
                        )
                    val picked =
                        withContext(Dispatchers.Default) {
                            pickArea(near, lost, s.takeIf { !it.you }, if (s.you) s.at else null) { x, from ->
                                val ar = loaded[x.id]!!
                                if (sport == Sport.SKI)
                                    SkiRouter.options(
                                        ar,
                                        from,
                                        e.at,
                                        kmh,
                                        if (statusOn && x.id == info?.id) liftWaits(ar, st) else null,
                                        down,
                                    )
                                else MtbRouter.options(ar, from, e.at, bikeKmh, climb, down)
                            }
                        }
                    if (picked == null) lostAll = true
                    routedIn = picked?.area
                    picked?.options.orEmpty()
                } catch (c: CancellationException) {
                    throw c
                } catch (_: Exception) {
                    emptyList()
                }
            val previous = options.getOrNull(chosen)
            options = result
            val wantedHardest = preferredHardest
            preferredHardest = null
            val pick =
                keptChoice?.takeIf { it in result.indices }
                    ?: wantedHardest?.let { grade ->
                        val matches = result.indices.filter { result[it].hardest == grade }
                        if (matches.size < 2 || previous == null) matches.firstOrNull()
                        else matches.firstOrNull { result[it].samePathAs(previous) } ?: matches.first()
                    }
                    ?: 0
            chosen = pick
            note = if (lostAll) "This area could not be read." else if (result.isEmpty()) noWayNote(a, s, e) else null
            if (fitCamera) boxOfLines(routeLines(sport, result, pick, false))?.let(::fit)
            // (last: who sees that it is done sees all of it)
            computing = false
        }
    }

    // Two alternatives can share a grade. The same run can have a different wait time.
    private fun Route.samePathAs(other: Route): Boolean =
        legs.size == other.legs.size &&
            legs.indices.all { i ->
                val a = legs[i]
                val b = other.legs[i]
                a.kind == b.kind && a.name == b.name && a.points == b.points
            }

    private fun noWayNote(a: Area, s: Endpoint, e: Endpoint): String {
        if (distM(s.at, e.at) < 25) return "The start and the end are the same place."
        return if (sport == Sport.SKI)
            "No way on skis between these two points on the runs and lifts that are open. Pick points on or near a run or a lift."
        else
            "No way by bike between these two points on the trails and lifts. Pick points on or near a trail or a lift."
    }

    // ---- the map ----

    /** A tap on the map: sets the point being picked, else picks what is there, else opens the area that is there. */
    fun mapTap(at: LngLat) {
        if (skiDay != null) return
        val a = area
        val side = picking
        if (a == null) {
            areasAt(areas, repo.loaded(sport), at.lon, at.lat, REACH_M).firstOrNull()?.let(::openArea)
            return
        }
        // a route open and no point being picked: tapping an alternative route line selects it (web ski/mtb tap())
        if (planning && side == null) {
            if (options.size > 1) {
                val spanM =
                    boxOfLines(routeLines(sport, options, chosen, false))?.let {
                        distM(it.west, it.south, it.east, it.north)
                    } ?: 0.0
                val tapRadiusM = (spanM * 0.045).coerceIn(75.0, 220.0)
                routeOptionAtTap(options, chosen, at.lon, at.lat, maxM = tapRadiusM)?.let {
                    choose(it, fitCamera = false)
                }
            }
            return
        }
        if (side != null) {
            val p = nearestFeature(a, at.lon, at.lat)
            val e = p?.let { endpoint(it, side == Side.START) } ?: Endpoint("Point on the map", at, areaId = open?.id)
            setEndpoint(side, e)
            return
        }
        pick(nearestFeature(a, at.lon, at.lat))
    }

    /** What the route is called in a sentence: "Aebi → Geils-Hahnenmoos". */
    fun routeTitle(): String = listOfNotNull(start?.title, end?.title).joinToString(" → ")
}
