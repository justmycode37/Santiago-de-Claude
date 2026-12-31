package app.omniroute.santiago.stations

import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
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
     * where the train or bus stands at it, when that is known: the way starts or ends right there.
     */
    data class Platform(
        val ref: String,
        val uic: String? = null,
        val sector: String? = null,
        val spot: Coord? = null,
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
    var timeline by mutableStateOf<StationTimeline?>(null)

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
    /** First person: the way you look (world terms). */
    var povLook by mutableStateOf(StationFirstPerson.Look(1.0, 0.0, 0.0))
    /** First person: the eye was turned by hand since the last step (a stride then looks along the way again). */
    var lookedRound by mutableStateOf(false)
    /** The play-through's clock (around the model or in first person). */
    var clock by mutableStateOf<StationPlayClock?>(null)
        private set

    /** First-person smoothed, corridor-centered, wall-cleared walk path for the active route. */
    var povWay by mutableStateOf<StationFirstPersonWay?>(null)
        private set

    private var povWayKey: Pair<StationCatalog.Loaded, StationRouter.Route>? = null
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

    private var routeJob: Job? = null
    private var generation = 0

    val name: String
        get() = loaded?.model?.name ?: stationId

    val stretch: Float
        get() = if (stretched && !pov) 2.2f else 1f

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
        val a = from
        val b = to
        generation++
        val gen = generation
        routeJob?.cancel()
        if (l == null || a == null || b == null) {
            route = null
            hereTracker.reset()
            povWay = null
            povWayKey = null
            timeline = null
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
            val (r, st, pw) =
                withContext(Dispatchers.Default) {
                    val r = routeBetween(l, a, b, p)
                    val st =
                        if (a is StationPoint.Platform && a.sector == null && r != null) {
                            runCatching { m.rules.sectors(endpoint(m, a, true), endpoint(m, b, true), p) }.getOrNull()
                                ?: runCatching {
                                    m.rules.sectors(endpoint(m, a, false), endpoint(m, b, false), p)
                                }
                                    .getOrNull()
                        } else null
                    val pw =
                        if (r != null && !r.same) {
                            StationFirstPersonWay.build(StationArch(l.solid, m, r), r)
                        } else null
                    Triple(r, st, pw)
                }
            if (gen != generation) return@launch
            routing = false
            route = r
            hereTracker.reset()
            povWay = pw
            povWayKey = r?.let { l to it }
            sectorTimes = st?.takeIf { it.sectors.size > 1 }
            timeline = r?.let { StationTimeline(it) }
            step = null
            playTime = 0.0
            rebuildClock()
            if (pov) {
                if (r == null || r.same) pov = false else povJump(0)
            }
            routeError = if (r == null) "No way found inside the station for this walk." else null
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
        val r = route
        val m = loaded?.model
        clock = if (r != null && m != null) StationPlayClock(r, m::z, pov) else null
    }

    /** Ensures [povWay] matches the current [loaded] station and [route] (including when tests set them directly). */
    internal fun ensurePovWay(): StationFirstPersonWay? {
        val l =
            loaded
                ?: run {
                    povWay = null
                    povWayKey = null
                    return null
                }
        val r =
            route
                ?: run {
                    povWay = null
                    povWayKey = null
                    return null
                }
        if (r.same) {
            povWay = null
            povWayKey = l to r
            return null
        }
        val key = l to r
        if (povWayKey == key) return povWay
        val built = StationFirstPersonWay.build(StationArch(l.solid, l.model, r), r)
        povWay = built
        povWayKey = key
        return built
    }

    /** Into first person (from the step at hand) or back to the model. */
    fun setFirstPerson(on: Boolean) {
        val r = route
        if (on == pov || (on && (r == null || r.same || loaded == null))) return
        pause()
        cancelFly()
        pov = on
        rebuildClock()
        if (on) {
            ensurePovWay()
            povJump(step ?: 0)
        } else frameTick++
    }

    /**
     * First person: stand where step i starts (clearing any recessed doorway jamb that obscures a turn), looking along
     * it.
     */
    fun povJump(i: Int) {
        val r = route ?: return
        val idx = i.coerceIn(0, r.steps.size - 1)
        val st = r.steps.getOrNull(idx) ?: return
        val way = ensurePovWay()
        val m = loaded?.model
        step = idx
        povAlong = StationFirstPerson.jumpAlong(r, idx, way)
        playTime = clock?.timeAtAlong(povAlong) ?: (clock?.timeOfStep(idx) ?: 0.0)
        val eye = m?.let { StationFirstPerson.eye(way?.pointAt(povAlong) ?: r.pointAt(povAlong), it::z) }
        val look =
            if (eye != null && m != null) {
                StationFirstPerson.want(r, m::z, eye, povAlong, st.kind, way)
            } else null
        (look ?: StationFirstPerson.aimAlong(r, st.from, way))?.let { povLook = it }
        lookedRound = false
    }

    /** First person: a stride of [metres] along the way (negative: back), looking where it goes. */
    fun stride(metres: Double, nowMs: Long = System.currentTimeMillis()) {
        val r = route ?: return
        val m = loaded?.model ?: return
        pause()
        hereTracker.manual(nowMs)
        val way = ensurePovWay()
        val total = r.dists.lastOrNull() ?: 0.0
        povAlong = (povAlong + metres).coerceIn(0.0, total)
        step = stepAtAlong(r, povAlong)
        playTime = clock?.timeAtAlong(povAlong) ?: playTime
        val eye = StationFirstPerson.eye(way?.pointAt(povAlong) ?: r.pointAt(povAlong), m::z)
        val want = StationFirstPerson.want(r, m::z, eye, povAlong, r.steps.getOrNull(step ?: -1)?.kind, way)
        if (want != null) povLook = want
        lookedRound = false
    }

    /** First person: the eye in world metres (true heights), or null outside first person. */
    fun povEye(): DoubleArray? {
        val r = route ?: return null
        val m = loaded?.model ?: return null
        if (!pov) return null
        val pt = ensurePovWay()?.pointAt(povAlong) ?: r.pointAt(povAlong)
        return StationFirstPerson.eye(pt, m::z)
    }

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
        val p1 = tl.pieces.firstOrNull { it.step == st }?.t1 ?: p0
        if (pov) playTime = tl.timeAtAlong(povAlong) else if (playTime < p0 || playTime >= p1) playTime = p0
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
            val r = route
            val m = loaded?.model
            val way = ensurePovWay()
            povAlong = pose.along
            if (r != null && m != null) {
                val eye = StationFirstPerson.eye(way?.pointAt(pose.along) ?: pose.point, m::z)
                StationFirstPerson.want(r, m::z, eye, pose.along, r.steps.getOrNull(pose.step)?.kind, way)?.let {
                    povLook = StationFirstPerson.turnTowards(povLook, it, d)
                }
            }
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
        val m = loaded?.model ?: return null
        if (pov || (!playing && step == null)) return null
        val p = tl.poseAt(playTime).point
        return doubleArrayOf(p.x, p.y, m.z(p.level))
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
        /** About six times walking pace. */
        const val PLAY_SPEED = 6.0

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
