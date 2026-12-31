package app.omniroute.santiago.stations

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/** One end of a walk through a station, as the journey screens know it. */
sealed interface StationPoint {
    /**
     * A platform or stop edge ("7", "7A-D", "Kante H"); [uic] the stop's number or the engine's station id. [spot]:
     * where the train or bus stands at it, when that is known: the way starts or ends right there. [chosen]: you chose
     * its sector yourself, and the way does not go to a door of your train instead.
     */
    data class Platform(
        val ref: String,
        val uic: String? = null,
        val sector: String? = null,
        val spot: Coord? = null,
        val chosen: Boolean = false,
    ) : StationPoint {
        /** Another sector than where the train stands. */
        fun inSector(name: String) = copy(sector = name, spot = null)
    }

    /** A way in or out, by name ("Bahnhofplatz"). */
    data class Entrance(val name: String) : StationPoint

    /** A position (WGS 84), on a level when it is known. */
    data class Coordinate(
        val latitude: Double,
        val longitude: Double,
        /** Of the model; [number]: of the floor's signs. One of them is enough. */
        val level: Double? = null,
        val label: String? = null,
        val number: Double? = null,
        /** Of a bay without a number: its stop, and how far (m) from here it may lie. */
        val uic: String? = null,
        val tolerance: Double? = null,
    ) : StationPoint
}

/**
 * The state of one station view: the model, the ends of the walk and the way between them. The engine shows it and says
 * what is looked at ([shown]); what the traveller wants goes to it as messages.
 */
@Stable
internal class StationViewState(
    val stationId: String,
    private val scope: CoroutineScope,
    initialFrom: StationPoint?,
    initialTo: StationPoint?,
    initialPrefs: StationRouter.Prefs,
    /** First person is offered (the caller's setting). */
    val firstPersonOffered: Boolean = false,
    /** The journey's own walk, for a station without ways of its own. */
    var journeyWalk: StationJourneyWalk? = null,
) {
    var key by mutableStateOf<String?>(null)
        private set

    var loaded by mutableStateOf<StationCatalog.Loaded?>(null)
        private set

    /** Why there is nothing to see; an English key, shown translated. */
    var loadError by mutableStateOf<String?>(null)

    var from by mutableStateOf(initialFrom)
        private set

    var to by mutableStateOf(initialTo)
        private set

    var prefs by mutableStateOf(initialPrefs)
        private set

    var route by mutableStateOf<StationRouter.Route?>(null)
        private set

    var routing by mutableStateOf(false)
        private set

    var routeError by mutableStateOf<String?>(null)
        private set

    var sectorTimes by mutableStateOf<StationRouter.SectorTimes?>(null)
        private set

    var showAllSteps by mutableStateOf(false)

    // ---- The engine ----

    /** What the engine showed last. */
    var shown by mutableStateOf(StationShown())
        private set

    private var engine: ((String, String) -> Unit)? = null
    /** The last message of each channel, for an engine that comes later. */
    private val messages = sortedMapOf<String, String>()
    private var count = 0
    private var wayNow = 0

    /** What the engine is told goes to [update] from now on, and all that it has to know at once. */
    fun attach(update: (String, String) -> Unit) {
        engine = update
        // (the station itself comes first, by its name too)
        messages.forEach(update)
    }

    fun detach() {
        engine = null
    }

    fun post(channel: String, what: JSONObject) {
        val message = what.toString()
        if (messages.put(channel, message) != message) engine?.invoke(channel, message)
    }

    private fun act(what: Any) = post("station.do", JSONObject().put("do", deed().put("what", what)))

    private fun deed() = JSONObject().put("n", ++count)

    /** The engine says what it shows now (`station.state`). */
    fun told(state: String) {
        shown = StationShown.of(state)
        if (shown.failed) loadError = "The 3D view could not be loaded."
    }

    /** What is said of the way, once the engine shows this one. */
    private val onWay: StationShown?
        get() = shown.takeIf { it.way == wayNow && route != null }

    /** The step at hand; null: the whole way. */
    val step: Int?
        get() = onWay?.step?.takeIf { it < route!!.steps.size }

    /** The floor chosen; null: none in particular. */
    val focusLevel: Double?
        get() = shown.floor

    val playing: Boolean
        get() = shown.playing

    /** At eye height, walking the way. */
    val pov: Boolean
        get() = shown.eye

    /** The train is looked at, or some of its coaches. */
    val frameOnTrain: Boolean
        get() = shown.train != null && !pov

    /** The whole station is looked at. */
    val frameWhole: Boolean
        get() = shown.all && !pov

    /** Floors are drawn further apart than they are. */
    var stretched by mutableStateOf(true)
        private set

    var buildings by mutableStateOf(false)
        private set

    private var textSize = 1f

    fun stretch(on: Boolean) {
        stretched = on
        tellHow()
    }

    fun showBuildings(on: Boolean) {
        buildings = on
        tellHow()
    }

    /** How much larger the reader has letters. */
    fun textSize(scale: Float) {
        textSize = scale
        tellHow()
    }

    private fun tellHow() {
        val how = JSONObject().put("all", true).put("buildings", buildings).put("flat", !stretched)
        post("station.how", JSONObject().put("how", how.put("text", textSize.toDouble())))
    }

    /** The station is there, and the engine opens it too. */
    fun open(key: String, station: StationCatalog.Loaded) {
        this.key = key
        loaded = station
        post("station", JSONObject().put("open", JSONObject().put("key", key)))
        tellHow()
        computeRoute()
    }

    // ---- What was tapped ----

    /** The platform refs of a platform tapped in the view, waiting for "Start here" / "Go here". */
    var tapped by mutableStateOf<List<String>?>(null)
        private set

    /** Where the view was tapped (any walkable surface), for "I am here"; cleared with [tapped]. */
    var tappedAt by mutableStateOf<StationSpot?>(null)
        private set

    /** "I am here" placed by a tap: shown as the puck until a real position takes over (the screen decides). */
    var placedHere by mutableStateOf<StationPoint.Coordinate?>(null)
        private set

    /** What the engine says is under a finger: a coach of your train, or a place on a floor and its platforms. */
    fun tap(hit: String?) {
        val m = loaded?.model ?: return
        if (playing) return
        val at = hit?.let(::JSONObject)
        if (at == null) {
            clearTap()
            clearCoach()
        } else if (at.has("coach")) {
            tapCoach(at.getInt("coach"))
        } else {
            val refs = at.getJSONArray("platforms").run { List(length()) { getString(it) } }
            tapped = choosable(m, refs)
            tappedAt =
                at.getJSONArray("at")
                    .run { StationSpot(XY(getDouble(0), getDouble(1)), at.getDouble("level")) }
                    .takeUnless { pov }
            if (tapped.isNullOrEmpty() && tappedAt == null) clearTap()
        }
    }

    private fun tapCoach(index: Int) {
        clearTap()
        if (selectedCoach == index && (pov || frameOnTrain)) clearCoach()
        else if (pov) selectedCoach = index
        else showCoach(index)
    }

    /** The train platforms of the model among those tapped, by the names it has for them. */
    private fun choosable(m: Station3D.Model, refs: List<String>): List<String> {
        val byKey = m.platformRefs.associateBy(StationRouter::platformKey)
        return refs.mapNotNull { if (it in m.platformRefs) it else byKey[StationRouter.platformKey(it)] }.distinct()
    }

    /** Clears what the last tap offered. */
    fun clearTap() {
        tapped = null
        tappedAt = null
    }

    /** "I am here" where the view was tapped: the puck goes there (on a real floor) and the walk can start from it. */
    fun placeHereAtTap(): StationPoint.Coordinate? {
        val m = loaded?.model ?: return null
        val at = tappedAt ?: return null
        val (lat, lng) = m.toLatLng(at.xy)
        val p = StationPoint.Coordinate(lat, lng, StationTrain.realFloor(m, at.level))
        placedHere = p
        clearTap()
        return p
    }

    // ---- The trains ----

    /** Your train at its platform (from the caller's formation), or null when none is known or it cannot be placed. */
    var train by mutableStateOf<StationTrain.Layout?>(null)
        private set

    /** The vehicles of your journey, drawn where they usually stand when their place is not known. */
    var rides by mutableStateOf<List<StationTrain.Ride>>(emptyList())

    /** The coach chosen (a chip or a tap on it in the view): its index in the formation's coaches, or null. */
    var selectedCoach by mutableStateOf<Int?>(null)
        private set

    /** Placed cars of [train] that represent known coaches, in platform track order. */
    val placedCoaches: List<StationTrain.Car>
        get() = train?.cars?.filter { it.coach != null }.orEmpty()

    /** The placed car currently selected by [selectedCoach], or null. */
    val selectedCar: StationTrain.Car?
        get() = selectedCoach?.let { chosen -> placedCoaches.firstOrNull { it.index == chosen } }

    /** Another train, or its coaches have come. */
    fun board(next: StationTrain.Layout?) {
        if (next == train) return
        train = next
        selectedCoach = null
        openAtTrain()
    }

    /** Opened for boarding, without a walk: the train is what one came to see. */
    private fun openAtTrain() {
        if (loaded != null && !routing && route == null && goesToTrain) showTrain()
    }

    /** Shows your train at its platform, without the floors over it. */
    fun showTrain() {
        if (train?.cars.isNullOrEmpty()) return
        clearTap()
        selectedCoach = null
        act(JSONObject().put("train", JSONArray()))
    }

    /** Selects the coach with [index] (in the formation's coaches) and shows it; false when it is not placed. */
    fun showCoach(index: Int): Boolean {
        clearTap()
        selectedCoach = index
        if (selectedCar == null) return false
        act(JSONObject().put("train", JSONArray().put(index)))
        return true
    }

    /** Clears the coach chosen and goes back to the step at hand or the way. */
    fun clearCoach() {
        if (selectedCoach == null) return
        selectedCoach = null
        if (frameOnTrain) goToStep(step)
    }

    /**
     * Steps coach selection along the platform by [delta] (`-1` previous, `+1` next in track order); when none is
     * chosen yet, picks the first recommended coach (else the middle coach). Returns true when a placed coach is
     * chosen.
     */
    fun stepCoach(delta: Int): Boolean {
        val cars = placedCoaches
        if (cars.isEmpty()) return false
        val now = cars.indexOfFirst { it.index == selectedCoach }
        val next =
            if (now < 0) cars.firstOrNull { it.coach?.recommended == true } ?: cars[cars.size / 2]
            else cars[(now + delta).coerceIn(0, cars.size - 1)]
        return showCoach(next.index)
    }

    /** The sector the walk ends in at your train's platform, or null. */
    val trainSector: String?
        get() = (to as? StationPoint.Platform)?.sector?.takeIf { goesToTrain }

    /** Whether the way goes to your train. */
    val goesToTrain: Boolean
        get() =
            train?.let { t -> (to as? StationPoint.Platform)?.let { StationTrain.samePlatform(it.ref, t.ref) } } == true

    /** What stands at the platforms, for the engine. [plan]: the coach and door chosen for the whole ride. */
    suspend fun tellTrains(plan: StationTrain.Plan?) {
        val m = loaded?.model ?: return
        val (own, way, all) = Triple(train, route, rides)
        val (coach, sector) = selectedCoach to trainSector
        val trains =
            withContext(Dispatchers.Default) {
                val door = way?.let { StationTrain.doorway(own, it, coach) }
                val mine =
                    own?.takeIf { it.cars.isNotEmpty() }
                        ?.let { StationTrain.Standing(it).told(door, plan?.nearest != null, sector) }
                listOfNotNull(mine) + StationTrain.others(m, way, own, all).map { it.told() }
            }
        post("station.trains", JSONObject().put("trains", JSONArray(trains)))
    }

    // ---- Where you are ----

    /** Where you are (the caller's fix), its accuracy in metres. A fix on the way can set the step at hand. */
    fun updateHere(p: StationPoint.Coordinate?, accuracy: Double?) {
        val you =
            p?.let {
                deed()
                    .put("at", JSONArray().put(it.longitude).put(it.latitude))
                    .put("level", it.level)
                    .put("sure", it.level != null)
                    .put("accuracy", accuracy?.takeIf(Double::isFinite))
            }
        post("station.you", JSONObject().put("you", you ?: JSONObject.NULL))
    }

    // ---- The way ----

    /**
     * The door the way goes to, and what was asked for in its place: another start or setting can have a better door.
     */
    private var aimed: Pair<StationPoint, StationPoint>? = null
    /** The same for the door the way starts at. */
    private var started: Pair<StationPoint, StationPoint>? = null
    /** The platform of the train you come with, and the door you get off by, chosen for the whole ride. */
    var arrival: Pair<String, StationTrain.Door>? = null
        private set

    /** The way starts at that door, unless you chose another start. */
    fun arrive(at: Pair<String, StationTrain.Door>?) {
        if (at == arrival) return
        val refs = listOfNotNull(at, arrival).map { it.first }
        arrival = at
        val ref = (from as? StationPoint.Platform)?.ref
        if (refs.any { StationTrain.samePlatform(it, ref) }) computeRoute(stays = true)
    }

    /** Where the way starts that is asked for from [a]. */
    private fun atArrival(m: Station3D.Model, a: StationPoint): StationPoint {
        val (ref, door) = arrival ?: return a
        if (a !is StationPoint.Platform || a.chosen || !StationTrain.samePlatform(a.ref, ref)) return a
        return a.at(m, door)
    }

    private var routeJob: Job? = null
    private var generation = 0
    /** The engine has not been told of the way that was asked for, which is to be seen whole. */
    private var isNew = true

    val name: String
        get() = loaded?.model?.name ?: stationId

    val currentStep: StationRouter.Step?
        get() = route?.steps?.getOrNull(step ?: -1)

    /** The real floors listed by the station model (never synthetic fractional ramp/connector levels). */
    val realFloors: List<Station3D.Level>
        get() = loaded?.model?.levels.orEmpty()

    /** Snaps [level] to a real floor of the loaded station model when available. */
    fun realFloor(level: Double): Double = loaded?.model?.let { StationTrain.realFloor(it, level) } ?: level

    /** Shows the floor [level] (snapped to a real one), or what is at hand on all of them (null). */
    fun chooseFloor(level: Double?) {
        if (level == null) wholeWay() else act(JSONObject().put("floor", realFloor(level)))
    }

    /** Your train's floor while that is looked at: the floors above are lifted away. */
    val trainFloor: Double?
        get() = train?.level?.takeIf { frameOnTrain }

    /** The platforms and ways in of the station, for picking the walk's ends. */
    val choices: List<Pair<String, StationPoint>>
        get() {
            val m = loaded?.model ?: return emptyList()
            val out = ArrayList<Pair<String, StationPoint>>()
            for (r in m.platformRefs) out.add("Platform $r" to StationPoint.Platform(r))
            val seen = HashSet<String>()
            for (e in m.entrances) if (e.name.isNotEmpty() && seen.add(e.name))
                out.add(e.name to StationPoint.Entrance(e.name))
            return out
        }

    fun label(p: StationPoint?): String =
        when (p) {
            null -> "Choose"
            is StationPoint.Platform -> "Platform ${p.ref}" + (p.sector?.let { " · sector $it" } ?: "")
            is StationPoint.Entrance -> p.name
            is StationPoint.Coordinate -> p.label?.takeIf(String::isNotBlank) ?: "Where you are"
        }

    fun setEnds(from: StationPoint?, to: StationPoint?) {
        this.from = from
        this.to = to
        computeRoute()
    }

    fun swap() = setEnds(to, from)

    fun updatePrefs(p: StationRouter.Prefs) {
        if (p == prefs) return
        prefs = p
        computeRoute()
    }

    /** [stays]: only the door has changed, and one goes on looking at the same place. */
    fun computeRoute(stays: Boolean = false) {
        if (!stays) isNew = true
        val l = loaded
        val a = started?.takeIf { it.first == from }?.second ?: from
        val b = aimed?.takeIf { it.first == to }?.second ?: to
        val doors = StationTrain.boardingDoors(train).takeIf { goesToTrain }.orEmpty()
        val planned = journeyWalk?.takeIf { l?.model?.layoutNote != null }
        generation++
        val gen = generation
        routeJob?.cancel()
        if (l == null || planned == null && (a == null || b == null)) {
            sectorTimes = null
            routeError = null
            routing = false
            show(null)
            openAtTrain()
            return
        }
        routing = true
        routeError = null
        val p = prefs
        val m = l.model
        routeJob = scope.launch {
            var start = a
            var goal = b
            val (r, st) =
                withContext(Dispatchers.Default) {
                    if (planned != null || a == null || b == null) {
                        return@withContext planned?.let { l.route(it, ((b ?: a) as? StationPoint.Platform)?.ref) } to null
                    }
                    val off = atArrival(m, a)
                    val door = atDoor(m, off, b, doors, p) ?: b
                    start = off
                    goal = door
                    val r = routeBetween(l, off, door, p)
                    val st =
                        if (a is StationPoint.Platform && a.sector == null && r != null) {
                            runCatching { m.rules.sectors(endpoint(m, a, true), endpoint(m, door, true), p) }.getOrNull()
                                ?: runCatching {
                                    m.rules.sectors(endpoint(m, a, false), endpoint(m, door, false), p)
                                }
                                    .getOrNull()
                        } else null
                    r to st
                }
            if (gen != generation) return@launch
            routing = false
            aimed = goal?.let { end -> b?.let { Pair(end, it) } }
            to = goal
            started = start?.let { first -> a?.let { Pair(first, it) } }
            from = start
            sectorTimes = st?.takeIf { it.sectors.size > 1 }
            routeError = if (r == null && planned == null) "No way found inside the station for this walk." else null
            show(r)
        }
    }

    /** The engine shows this way from now on. */
    private fun show(way: StationRouter.Route?) {
        route = way
        wayNow = ++count
        val own = (to as? StationPoint.Platform ?: from as? StationPoint.Platform)?.ref
        val what =
            JSONObject()
                .put("n", wayNow)
                .put("stays", !isNew)
                .put("platform", loaded?.model?.platformRefs?.firstOrNull { StationTrain.samePlatform(it, own) })
                .put("route", way?.told())
        isNew = false
        post("station.way", JSONObject().put("way", what))
    }

    fun goToStep(i: Int?) {
        val last = (route?.steps?.size ?: 0) - 1
        act(if (i == null || last < 0) "whole" else JSONObject().put("step", i.coerceIn(0, last)))
    }

    fun next() = act("next")

    fun previous() = act("previous")

    fun wholeWay() = goToStep(null)

    /** The whole station across all floors (not the walk or the train). */
    fun showWholeStation() {
        clearTap()
        selectedCoach = null
        act("station")
    }

    /** Into the station, at the height of your eyes (from the step at hand), or back over it. */
    fun setFirstPerson(on: Boolean) {
        val r = route
        if (on == pov || on && (r == null || r.same)) return
        act(JSONObject().put("eye", on))
    }

    /** First person: so many metres on along the way (negative: back), looking where it goes. */
    fun stride(metres: Double) = act(JSONObject().put("stride", metres))

    fun togglePlay() = if (playing) pause() else act("play")

    fun pause() {
        if (playing) act("pause")
    }

    /** The next sign on the way from where the walker (or you, in first person) is. */
    fun cue(): StationCue? {
        val (i, metres) = onWay?.cue ?: return null
        val r = route ?: return null
        val s = r.steps.getOrNull(i) ?: return null
        return StationCue(i, metres, s.kind, s.turn, s.dir, r.markers[i].toNumber)
    }

    companion object {
        /** How far one tap on the step buttons moves you along the way, metres. */
        const val STRIDE = 4.0

        fun endpoint(m: Station3D.Model, p: StationPoint, withUic: Boolean): StationRouter.Endpoint =
            when (p) {
                is StationPoint.Platform ->
                    StationRouter.Endpoint.Stop(
                        StationRouter.StopRef(
                            if (withUic) p.uic?.let { StationCatalog.uicOf(it) ?: it } else null,
                            p.ref,
                            p.sector,
                            p.spot?.let { m.toLocal(it.lat, it.lon) },
                        ),
                    )
                is StationPoint.Entrance -> StationRouter.Endpoint.Entrance(p.name)
                is StationPoint.Coordinate ->
                    StationRouter.Endpoint.Position(
                        m.toLocal(p.latitude, p.longitude),
                        p.level,
                        p.number,
                        p.uic,
                        p.tolerance,
                    )
            }

        /**
         * The best of your train's [doors] for the way to [b]. Null: it stays with the sector or platform asked for.
         */
        fun atDoor(
            m: Station3D.Model,
            a: StationPoint,
            b: StationPoint,
            doors: List<StationTrain.Door>,
            p: StationRouter.Prefs,
        ): StationPoint.Platform? {
            if (b !is StationPoint.Platform || b.chosen || doors.isEmpty()) return null
            fun find(withUic: Boolean) =
                m.rules.door(endpoint(m, a, withUic), endpoint(m, b, withUic) as StationRouter.Endpoint.Stop, doors, p)
            val door = find(true) ?: find(false) ?: return null
            return b.at(m, door)
        }

        /** Right at a [door] there. */
        private fun StationPoint.Platform.at(m: Station3D.Model, door: StationTrain.Door): StationPoint.Platform {
            val (lat, lon) = m.toLatLng(door.spot)
            return copy(sector = door.sector ?: sector, spot = coord(lat, lon))
        }

        /**
         * The route, first with the stop ids given, then by platform name alone (a platform of another stop id of the
         * complex).
         */
        fun routeBetween(
            station: StationCatalog.Loaded,
            a: StationPoint,
            b: StationPoint,
            p: StationRouter.Prefs,
        ): StationRouter.Route? {
            val m = station.model
            fun find(withUic: Boolean) = m.rules.route(endpoint(m, a, withUic), endpoint(m, b, withUic), p, laid = true)
            return find(true) ?: find(false)
        }
    }
}
