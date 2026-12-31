package app.omniroute.santiago.stations

import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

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
 * The state of one station view: the model, the walk and the step at hand, the floor in focus, the play-through and the
 * camera.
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
    var loaded by mutableStateOf<StationCatalog.Loaded?>(null)
    var loadError by mutableStateOf<String?>(null)
    var scene by mutableStateOf<StationScene?>(null)

    var from by mutableStateOf(initialFrom)
    var to by mutableStateOf(initialTo)
    var prefs by mutableStateOf(initialPrefs)
        private set

    var route by mutableStateOf<StationRouter.Route?>(null)
    var routing by mutableStateOf(false)
    var routeError by mutableStateOf<String?>(null)
    var sectorTimes by mutableStateOf<StationRouter.SectorTimes?>(null)

    /** The step at hand; null: the whole way. */
    var step by mutableStateOf<Int?>(null)
    /** The floor chosen; null: all floors (or the step's, during a step). */
    var focusLevel by mutableStateOf<Double?>(null)
    var stretched by mutableStateOf(true)
    var buildings by mutableStateOf(false)
    var playing by mutableStateOf(false)
    var playTime by mutableStateOf(0.0)
    var camera by mutableStateOf(StationCamera())
    /** Bumped to ask the view to frame what is at hand again. */
    var frameTick by mutableStateOf(0)
    var showAllSteps by mutableStateOf(false)

    /** At eye height, walking the way (see [StationFirstPerson]). */
    var pov by mutableStateOf(false)
        private set

    /** First person: metres along the way where you stand. */
    var povAlong by mutableStateOf(0.0)
        private set

    /** First person: the way you look (world terms). */
    var povLook by mutableStateOf(StationFirstPerson.Look(1.0, 0.0, 0.0))
    /** First person: the eye was turned by hand since the last step (a stride then looks along the way again). */
    var lookedRound by mutableStateOf(false)
    /** The play-through's clock (around the model or in first person). */
    internal var clock by mutableStateOf<StationPlayClock?>(null)
        private set

    /** The way of the active route as one walks it, both around the model and in first person. */
    internal var walk by mutableStateOf<StationWalk?>(null)
        private set

    /** The walker's heading in plan (radians from east, counter-clockwise), smoothed. */
    var heading by mutableStateOf(0.0)

    /** The platform refs of a platform tapped in the view, waiting for "Start here" / "Go here". */
    var tapped by mutableStateOf<List<String>?>(null)
    /** Where the view was tapped (any walkable surface), for "I am here"; cleared with [tapped]. */
    var tappedAt by mutableStateOf<StationPick.Hit?>(null)
    /** "I am here" placed by a tap: shown as the puck until a real position takes over (the screen decides). */
    var placedHere by mutableStateOf<StationPoint.Coordinate?>(null)

    /** Your train at its platform (from the caller's formation), or null when none is known or it cannot be placed. */
    var train by mutableStateOf<StationTrain.Layout?>(null)
    /** The vehicles of your journey, drawn where they usually stand when their place is not known. */
    var rides by mutableStateOf<List<StationTrain.Ride>>(emptyList())
    /** The next framing shows the train rather than the way (cleared by a step or a new walk). */
    var frameOnTrain by mutableStateOf(false)

    /** The coach chosen (a chip or a tap on it in the view): its index in the formation's coaches, or null. */
    var selectedCoach by mutableStateOf<Int?>(null)
    /** The next framing shows the whole station (the button of that name), whatever is at hand. */
    var frameWhole by mutableStateOf(false)
    /** Active camera framing transition (null when still or under direct touch/play control). */
    var fly by mutableStateOf<StationFly.Transition?>(null)
        private set

    /** True once the viewport has applied its initial target camera framing. */
    var hasInitialFrame by mutableStateOf(false)

    /** Placed cars of [train] that represent known coaches, in platform track order. */
    val placedCoaches: List<StationTrain.Car>
        get() = train?.cars?.filter { it.coach != null }.orEmpty()

    /** The placed car currently selected by [selectedCoach], or null. */
    val selectedCar: StationTrain.Car?
        get() {
            val idx = selectedCoach ?: return null
            return train?.cars?.firstOrNull { it.index == idx && it.coach != null }
        }

    private fun revealTrainFloor(t: StationTrain.Layout, forceOpen: Boolean = false) {
        val f = focusLevel
        // An explicit train/coach view also restores the floors underneath the
        // train. A manual lock on the same floor would hide those connections.
        if (forceOpen || (f != null && abs(f - t.level) > 0.01)) focusLevel = null
        if (forceOpen) allFloors = false
    }

    /** Snaps immediately to [to] without an animated transition (used for initial first-frame placement). */
    fun snapCamera(to: StationCamera) {
        fly = null
        camera = to.clamped()
    }

    /** Plans and starts a short smooth camera transition to [to] (or snaps immediately with [reduceMotion]). */
    fun beginFly(to: StationCamera, reduceMotion: Boolean): StationFly.Transition {
        val tr = StationFly.plan(camera, to, reduceMotion)
        if (tr.isInstant) {
            fly = null
            camera = tr.to
        } else {
            fly = tr
        }
        return tr
    }

    /** Cancels any active framing transition (e.g. when the traveller drags or pinches the view). */
    fun cancelFly() {
        fly = null
    }

    /** Frames your train at its platform: the sector walked to, else the recommended coaches, else the whole train. */
    fun showTrain() {
        val t = train?.takeIf { it.cars.isNotEmpty() } ?: return
        pause()
        clearTap()
        if (pov) setFirstPerson(false)
        revealTrainFloor(t, forceOpen = true)
        selectedCoach = null
        frameWhole = false
        frameOnTrain = true
        frameTick++
    }

    /**
     * Frames the coach with [index] (in the formation's coaches) where the model places it, and selects it; false when
     * it is not placed.
     */
    fun showCoach(index: Int): Boolean {
        val t = train ?: return false
        clearTap()
        if (t.cars.none { it.index == index && it.coach != null }) {
            selectedCoach = index
            return false
        }
        pause()
        if (pov) setFirstPerson(false)
        revealTrainFloor(t, forceOpen = true)
        selectedCoach = index
        frameWhole = false
        frameOnTrain = true
        frameTick++
        return true
    }

    /** Selects (or clears when [index] is null) a coach, optionally framing it in 3D when [frame] is true. */
    fun selectCoach(index: Int?, frame: Boolean = true): Boolean {
        if (index == null) {
            clearCoach()
            return false
        }
        if (frame) return showCoach(index)
        clearTap()
        val t = train
        val placed = t?.cars?.any { it.index == index && it.coach != null } == true
        if (t != null && placed) revealTrainFloor(t)
        selectedCoach = index
        return placed
    }

    /** Clears the current coach selection and re-frames the active walk or boarding platform. */
    fun clearCoach() {
        val hadCoach = selectedCoach != null
        selectedCoach = null
        if (hadCoach) {
            if (route != null) frameOnTrain = false
            frameTick++
        }
    }

    /**
     * Steps coach selection along the platform by [delta] (`-1` previous, `+1` next in track order); when none is
     * chosen yet, picks the first recommended coach (else the middle coach). Returns true when a placed coach is
     * chosen.
     */
    fun stepCoach(delta: Int, frame: Boolean = true): Boolean {
        val cars = placedCoaches
        if (cars.isEmpty()) return false
        val curPos = selectedCoach?.let { sel -> cars.indexOfFirst { it.index == sel } } ?: -1
        val targetCar =
            if (curPos < 0) {
                cars.firstOrNull { it.coach?.recommended == true } ?: cars[cars.size / 2]
            } else {
                cars[(curPos + delta).coerceIn(0, cars.size - 1)]
            }
        return selectCoach(targetCar.index, frame = frame)
    }

    /** Frames the whole station across all floors (not the walk or the train). */
    fun showWholeStation() {
        pause()
        clearTap()
        if (pov) setFirstPerson(false)
        focusLevel = null
        selectedCoach = null
        step = null
        frameOnTrain = false
        frameWhole = true
        frameTick++
    }

    /** Re-frames what is at hand (a double tap): the train when it was in view, else the step or the way. */
    fun reframe() {
        pause()
        frameWhole = false
        frameTick++
    }

    /** The sector the walk ends in at your train's platform, or null. */
    val trainSector: String?
        get() {
            val t = train ?: return null
            val p = to as? StationPoint.Platform ?: return null
            return p.sector?.takeIf { StationTrain.samePlatform(p.ref, t.ref) }
        }

    /** What the view could not do (a shader the device does not compile); an English key, shown translated. */
    var glError by mutableStateOf<String?>(null)
    /** The view has drawn its first frame. */
    var drawn by mutableStateOf(false)

    /** Where you are (the caller's fix), its accuracy in metres. */
    var here by mutableStateOf<StationPoint.Coordinate?>(null)
        private set

    var hereAccuracy by mutableStateOf<Double?>(null)
        private set

    private val hereTracker = StationHereTracker()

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
        if (refs.any { StationTrain.samePlatform(it, ref) }) computeRoute()
    }

    /** Where the way starts that is asked for from [a]. */
    private fun atArrival(m: Station3D.Model, a: StationPoint): StationPoint {
        val (ref, door) = arrival ?: return a
        if (a !is StationPoint.Platform || a.chosen || !StationTrain.samePlatform(a.ref, ref)) return a
        return a.at(m, door)
    }

    /** Whether the way goes to your train. */
    val goesToTrain: Boolean
        get() =
            train?.let { t -> (to as? StationPoint.Platform)?.let { StationTrain.samePlatform(it.ref, t.ref) } } == true

    private var routeJob: Job? = null
    private var generation = 0

    val name: String
        get() = loaded?.model?.name ?: stationId

    val stretch: Float
        get() = if (stretched && !pov) StationScene.STRETCH else 1f

    val currentStep: StationRouter.Step?
        get() = route?.steps?.getOrNull(step ?: -1)

    /** You asked for all floors (the chip of that name): your train's floor is no longer opened up by itself. */
    var allFloors by mutableStateOf(false)
        private set

    /** The real floors listed by the station model (never synthetic fractional ramp/connector levels). */
    val realFloors: List<Station3D.Level>
        get() = loaded?.model?.levels.orEmpty()

    /** Snaps [level] to a real floor of the loaded station model when available. */
    fun realFloor(level: Double): Double = loaded?.model?.let { StationTrain.realFloor(it, level) } ?: level

    /** Chooses the floor in focus ([level], snapped to a real floor), or all floors (null), as you picked it. */
    fun chooseFloor(level: Double?) {
        pause()
        val snapped = level?.let { realFloor(it) }
        if (snapped != null && pov) setFirstPerson(false)
        focusLevel = snapped
        allFloors = snapped == null
        if (snapped != null) {
            frameWhole = false
            frameOnTrain = false
        }
        frameTick++
    }

    /**
     * Your train's floor while the view is about your train (it is framed, a coach is chosen, or the walk's last step
     * is at its platform) and no floor is chosen: the floors above it are lifted away so that nothing covers the
     * coaches. Null otherwise, and once you asked for all floors or the whole station.
     */
    val trainFloor: Double? by derivedStateOf {
        val t = train?.takeIf { it.cars.isNotEmpty() }
        if (t == null || focusLevel != null || allFloors || frameWhole || pov) return@derivedStateOf null
        val r = route
        val atTrain = (to as? StationPoint.Platform)?.let { StationTrain.samePlatform(it.ref, t.ref) } == true
        val lastStep = r != null && step == r.steps.size - 1 && atTrain
        val opening = r == null && atTrain
        // the walk's overview, when no part of it is above the train's floor
        val unstepped =
            r != null && step == null && atTrain && trainSector != null && r.points.all { it.level <= t.level + 0.01 }
        // in a step on the way there, a coach left chosen does not lift the step's floors away
        val midway = r != null && step != null && !lastStep
        if (frameOnTrain || (selectedCoach != null && !midway) || lastStep || opening || unstepped) t.level else null
    }

    /**
     * Levels in focus (lo, hi): the chosen floor; your train's floor and those below; in a step, the floors it moves
     * between; else everything.
     */
    val focus: Pair<Float, Float> by derivedStateOf {
        val f = focusLevel
        val st = currentStep
        val tf = trainFloor
        when {
            frameWhole -> Pair(-10000f, 10000f)
            f != null -> Pair(f.toFloat(), f.toFloat())
            tf != null -> Pair(-10000f, tf.toFloat())
            st != null && (st.kind != StationRouter.StepKind.ARRIVE || playing) ->
                Pair(
                    floor(min(st.level, st.toLevel) + 0.01).toFloat(),
                    ceil(max(st.level, st.toLevel) - 0.01).toFloat(),
                )
            else -> Pair(-10000f, 10000f)
        }
    }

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

    fun computeRoute() {
        pause()
        frameOnTrain = false
        frameWhole = false
        val l = loaded
        val a = started?.takeIf { it.first == from }?.second ?: from
        val b = aimed?.takeIf { it.first == to }?.second ?: to
        val doors = StationTrain.boardingDoors(train).takeIf { goesToTrain }.orEmpty()
        val planned = journeyWalk?.takeIf { l?.model?.layoutNote != null }
        generation++
        val gen = generation
        routeJob?.cancel()
        if (l == null || planned == null && (a == null || b == null)) {
            route = null
            hereTracker.reset()
            walk = null
            clock = null
            step = null
            sectorTimes = null
            routeError = null
            if (pov) pov = false
            frameTick++
            return
        }
        routing = true
        routeError = null
        val p = prefs
        val m = l.model
        routeJob = scope.launch {
            var start = a
            var goal = b
            val (r, st, way) =
                try {
                    withContext(Dispatchers.Default) {
                        if (planned != null || a == null || b == null) {
                            val r = planned?.let { l.route(it, ((b ?: a) as? StationPoint.Platform)?.ref) }
                            return@withContext Triple(r, null, r?.let { StationWalk.through(m, it) })
                        }
                        val off = atArrival(m, a)
                        val door = atDoor(m, off, b, doors, p) ?: b
                        start = off
                        goal = door
                        val r = routeBetween(l, off, door, p)
                        val st =
                            if (a is StationPoint.Platform && a.sector == null && r != null) {
                                runCatching { m.rules.sectors(endpoint(m, a, true), endpoint(m, door, true), p) }
                                    .getOrNull()
                                    ?: runCatching {
                                        m.rules.sectors(endpoint(m, a, false), endpoint(m, door, false), p)
                                    }
                                        .getOrNull()
                            } else null
                        Triple(r, st, r?.let { StationWalk.through(m, it) })
                    }
                } catch (e: StationGeometryUnavailable) {
                    android.util.Log.w("StationViewState", "The way through ${m.key}", e)
                    if (gen == generation) {
                        routing = false
                        loadError = "The 3D view could not be loaded."
                    }
                    return@launch
                }
            if (gen != generation) return@launch
            routing = false
            aimed = goal?.let { end -> b?.let { Pair(end, it) } }
            to = goal
            started = start?.let { first -> a?.let { Pair(first, it) } }
            from = start
            route = r
            hereTracker.reset()
            walk = way
            sectorTimes = st?.takeIf { it.sectors.size > 1 }
            step = null
            playTime = 0.0
            rebuildClock()
            if (pov) {
                if (r == null || r.same) pov = false else povJump(0)
            }
            routeError = if (r == null && planned == null) "No way found inside the station for this walk." else null
            frameTick++
        }
    }

    fun goToStep(i: Int?, nowMs: Long = System.currentTimeMillis()) {
        pause()
        val r = route ?: return
        hereTracker.manual(nowMs)
        focusLevel = null
        allFloors = false
        frameOnTrain = false
        frameWhole = false
        if (pov) {
            povJump(i ?: 0)
            return
        }
        step = i?.coerceIn(0, r.steps.size - 1)
        playTime = clock?.timeOfStep(step ?: 0) ?: 0.0
        frameTick++
    }

    private fun rebuildClock() {
        val l = loaded
        val r = route
        // (tests set the station and the route directly)
        if (l == null || r == null) walk = null
        else if (walk?.route !== r || walk?.model !== l.model) walk = StationWalk.through(l.model, r)
        clock = walk?.let { StationPlayClock(it, pov) }
    }

    /** Into first person (from the step at hand) or back to the model. */
    fun setFirstPerson(on: Boolean) {
        val r = route
        if (on == pov || (on && (r == null || r.same || loaded == null))) return
        pause()
        cancelFly()
        pov = on
        rebuildClock()
        if (on) povJump(step ?: 0) else frameTick++
    }

    /** First person: stand where one sees step i begin, looking along it; at the end along the platform. */
    fun povJump(i: Int) {
        val r = route ?: return
        val tl = clock ?: return
        if (r.steps.isEmpty()) return
        val idx = i.coerceIn(0, r.steps.size - 1)
        val piece = tl.pieceOf(idx)
        step = idx
        playTime = piece?.jump ?: tl.timeOfStep(idx)
        val pose = tl.poseAt(playTime)
        povAlong = pose.along
        povLook =
            if (piece != null) StationFirstPerson.turn(povLook, pose.look)
            else StationFirstPerson.turn(povLook, axis = walk?.axis)
        lookedRound = false
    }

    /** First person: a stride of [metres] along the way (negative: back), looking where it goes. */
    fun stride(metres: Double, nowMs: Long = System.currentTimeMillis()) {
        val r = route ?: return
        val tl = clock ?: return
        pause()
        hereTracker.manual(nowMs)
        povAlong = (povAlong + metres).coerceIn(0.0, r.dists.lastOrNull() ?: 0.0)
        step = stepAtAlong(r, povAlong)
        playTime = tl.timeAtAlong(povAlong)
        povLook = StationFirstPerson.turn(povLook, tl.poseAt(playTime).look)
        lookedRound = false
    }

    /** First person: where you stand, or null outside first person. */
    internal fun povPose(): StationPlayClock.Pose? = if (pov) clock?.poseAt(playTime) else null

    /** First person in a lift: where one stands in its cabin and the way it faces ([StationFrame.lift]). */
    fun liftPosition(): DoubleArray? =
        povPose()
            ?.takeIf { it.ride }
            ?.let { doubleArrayOf(it.point.x, it.point.y, it.height, it.look?.let { l -> -l.yaw } ?: 0.0) }

    /** First person: the eye in world metres (true heights), or null outside first person. */
    fun povEye(): DoubleArray? =
        povPose()?.let { doubleArrayOf(it.point.x, it.height + StationFirstPerson.EYE, -it.point.y) }

    /**
     * A platform or coach was tapped in the view at (px, py) of a view w × h; true when something actionable was hit.
     */
    fun tap(px: Float, py: Float, w: Float, h: Float): Boolean {
        val m = loaded?.model ?: return false
        val ray = StationPick.ray(camera, px, py, w, h)
        val hit = StationPick.platform(m, ray, stretch.toDouble(), focus.second.toDouble())
        // A coach of your train on a floor currently visible in focus: select and frame it (or toggle off if re-tapped)
        val t = train
        val trainVisible = t != null && t.level >= focus.first - 0.01 && t.level <= focus.second + 0.01
        val car = if (trainVisible) StationTrain.carAt(m, t!!, ray, stretch.toDouble()) else null
        if (car != null && (hit == null || car.second <= hit.distance + 0.5)) {
            clearTap()
            val idx = car.first.index
            if (pov) {
                selectedCoach = if (selectedCoach == idx) null else idx
            } else if (selectedCoach == idx && frameOnTrain) {
                selectedCoach = null
                frameOnTrain = false
                frameTick++
            } else {
                revealTrainFloor(t!!, forceOpen = true)
                selectedCoach = idx
                frameWhole = false
                frameOnTrain = true
                frameTick++
            }
            return true
        }
        val refs = hit?.let { StationPick.choosable(m, it) }.orEmpty()
        val surface = if (pov) null else StationPick.surface(m, ray, stretch.toDouble(), focus.second.toDouble())
        // the nearer of the two wins the place for "I am here"; a platform behind a floor still offers its refs
        tappedAt = listOfNotNull(hit?.takeIf { refs.isNotEmpty() }, surface).minByOrNull { it.distance }
        if (refs.isEmpty() && tappedAt == null) {
            tapped = null
            if (selectedCoach != null) {
                clearCoach()
                return true
            }
            return false
        }
        tapped = refs
        return true
    }

    /** Clears what the last tap offered. */
    fun clearTap() {
        tapped = null
        tappedAt = null
    }

    /** "I am here" where the view was tapped: the puck goes there (on a real floor) and the walk can start from it. */
    fun placeHereAtTap(): StationPoint.Coordinate? {
        val m = loaded?.model ?: return null
        val h = tappedAt ?: return null
        val (lat, lng) = m.toLatLng(XY(h.x, h.y))
        val p = StationPoint.Coordinate(lat, lng, StationTrain.realFloor(m, h.level))
        placedHere = p
        clearTap()
        return p
    }

    /** Where you are now (null: not known); a fix on the way can set the step at hand, it never moves the camera. */
    fun updateHere(p: StationPoint.Coordinate?, accuracy: Double?, nowMs: Long = System.currentTimeMillis()) {
        here = p
        hereAccuracy = accuracy
        val r = route ?: return
        val m = loaded?.model ?: return
        if (p == null || playing || pov) return
        val xy = m.toLocal(p.latitude, p.longitude)
        hereTracker.fix(r, step, xy.x, xy.y, p.level, accuracy, nowMs)?.let { step = it }
    }

    /** Your position in model metres (x, y, height) when it is in the station's frame and on a known level. */
    fun herePosition(): DoubleArray? {
        val p = here ?: return null
        val m = loaded?.model ?: return null
        val lv = p.level ?: return null
        val xy = m.toLocal(p.latitude, p.longitude)
        return doubleArrayOf(xy.x, xy.y, m.z(lv))
    }

    fun next() = goToStep(min((step ?: -1) + 1, (route?.steps?.size ?: 1) - 1))

    fun previous() = goToStep(step?.let { max(0, it - 1) } ?: 0)

    fun wholeWay() = goToStep(null)

    fun togglePlay() {
        if (playing) pause() else play()
    }

    fun play() {
        val tl = clock ?: return
        if (tl.total <= 0) return
        if (pov && povAlong >= (route?.dists?.lastOrNull() ?: 0.0) - 0.5) povJump(0)
        if (playTime >= tl.total - 0.01) playTime = 0.0
        if (step == null) step = tl.stepAt(playTime)
        // from the step shown, unless the last run stopped inside it (or a stride left you inside it)
        val st = step ?: 0
        val p0 = tl.timeOfStep(st)
        val p1 = tl.pieceOf(st)?.t1 ?: p0
        if (!pov && (playTime < p0 || playTime >= p1)) playTime = p0
        tl.poseAt(playTime).dir?.let { heading = it }
        lookedRound = false
        fly = null
        playing = true
    }

    fun pause() {
        playing = false
    }

    /** Advances the play-through by [dt] seconds of real time; false when it has ended. */
    fun advance(dt: Double): Boolean {
        val tl = clock ?: return false
        val d = dt.coerceIn(0.0, 0.1)
        playTime = min(tl.total, playTime + d)
        val pose = tl.poseAt(playTime)
        if (pose.step != step) step = pose.step
        pose.dir?.let { heading += StationFirstPerson.wrap(it - heading) * min(1.0, d * 3.5) }
        if (pov) {
            povAlong = pose.along
            if (!pose.ride) povLook = StationFirstPerson.turn(povLook, pose.look, dt = d)
        }
        if (playTime >= tl.total) {
            playing = false
            route?.let {
                step = it.steps.size - 1
                if (pov) povAlong = it.dists.lastOrNull() ?: 0.0
            }
            playTime = if (pov) tl.total else 0.0
            return false
        }
        return true
    }

    /**
     * The walker's model position (x, y, height in metres), during the play-through or in a step; none in first person
     * (you are the walker).
     */
    fun walkerPosition(): DoubleArray? {
        val tl = clock ?: return null
        if (pov || (!playing && step == null)) return null
        val pose = tl.poseAt(playTime)
        return doubleArrayOf(pose.point.x, pose.point.y, pose.height)
    }

    /** The next sign on the way from where the walker (or you, in first person) is. */
    fun cue(): StationCue? {
        val r = route ?: return null
        val along =
            when {
                pov -> povAlong
                playing -> clock?.poseAt(playTime)?.along ?: return null
                else -> return null
            }
        return StationFirstPerson.cueAhead(r, along)
    }

    companion object {
        /** The step under way at [along] metres (see [StationFirstPerson.stepAt]). */
        fun stepAtAlong(r: StationRouter.Route, along: Double): Int = StationFirstPerson.stepAt(r, along)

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
