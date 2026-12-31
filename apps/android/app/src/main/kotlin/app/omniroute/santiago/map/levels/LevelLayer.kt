package app.omniroute.santiago.map.levels

import android.content.Context
import androidx.compose.runtime.Immutable
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.FLAT
import app.omniroute.santiago.map.MapMarkers
import app.omniroute.santiago.map.platformIndex
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Coord
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import org.json.JSONArray

/** Immutable UI snapshot for the map edge level picker. Emitted only on discrete state transitions. */
@Immutable
internal data class LevelPickerFloor(
    val id: Double,
    val tag: String,
    val name: LevelName,
)

@Immutable
internal data class LevelPickerState(
    val stationKey: String,
    val stationName: String,
    /** Uppermost floor first, matching the iPhone picker stack. */
    val floors: List<LevelPickerFloor>,
    /** Currently opened model floor id, or null for "From above". */
    val selectedId: Double?,
    /** Model floor id where the traveller currently is on a followed journey, or null. */
    val hereId: Double?,
    /** True when [selectedId] was chosen by hand rather than followed-walk auto-selection. */
    val byHand: Boolean,
    /** True when the picker fan/list is expanded. */
    val expanded: Boolean,
) {
    val selectedFloor: LevelPickerFloor?
        get() = selectedId?.let { sel -> floors.firstOrNull { it.id == sel } }
}

/** The open level, for [Fleet]: which vehicles are seen on it, and in the pit how high they stand. */
internal data class ActiveLevelFilter(
    val scene: LevelScene,
    val floor: LevelFloor,
    val tilted: Boolean,
) {
    private val index = scene.floors.indexOf(floor)

    /** Metres over the land on which the station stands. */
    val height: Double
        get() = if (tilted) floor.z else 0.0

    /** [cars]: the ends of each, as latitude and longitude. [under]: which of them are in a tunnel. */
    fun look(cars: List<Pair<Coord, Coord>>, under: List<Boolean>, marked: Boolean): LevelLook? {
        fun local(c: Coord) = scene.model.toLocal(c.lat, c.lon)
        val coaches = cars.mapIndexed { i, (a, b) -> LevelCoach(local(a), local(b), under.getOrElse(i) { false }) }
        return scene.sight.look(index, coaches, marked)
    }
}

/** The level the phone knows the traveller to be on, at the station [station]. */
internal data class IndoorLevel(
    val station: String,
    /** By the station's model, not by its signs. */
    val level: Double,
    /** It is that of their place on the station's own ways, which has waited long enough itself. */
    val matched: Boolean,
)

/**
 * The levels of the station the map is at, for the picker at its edge: which there are, which one a followed journey
 * opens ([LevelGuide]) and which one a hand has chosen. The map leaves out what stands over the open one, and
 * [MapMarkers] the vehicles of the others.
 */
internal class LevelLayer(
    private val context: Context,
    private val scope: CoroutineScope,
    lowMemory: Boolean,
    private val onState: (LevelPickerState?) -> Unit,
    private val onCutChanged: () -> Unit,
) {
    var markers: MapMarkers? = null

    private val isLowMemory = lowMemory
    private val places = LevelPlaces(lowMemory)
    private val guide = LevelGuide()

    private var loadJob: Job? = null
    private var activeScene: LevelScene? = null
    private var activeFloor: LevelFloor? = null
    private var hereId: Double? = null
    private var byHand: Boolean = false
    private var expanded: Boolean = false
    private var lastTilt: Double = 0.0
    /** Whether the plan and the vehicles were last set for the open pit. */
    private var pitShown: Boolean = false
    private var coveredFloor: LevelFloor? = null
    private var covered: List<Coord> = emptyList()
    private var lastZoom: Double = 0.0
    private var lastCenter: Coord? = null
    private var lastLanguage: String = "en"
    private var lastFollow: FollowState? = null
    private var guidedFollow: FollowState? = null
    private var lastIndoor: IndoorLevel? = null
    private var guidedIndoor: IndoorLevel? = null
    private var lastHiddenRefs: Set<String> = emptySet()
    private var lastPublishedState: LevelPickerState? = null
    private var released: Boolean = false

    val isExpanded: Boolean
        get() = expanded

    /** The outlines of what one looks into, longitude and latitude. */
    fun openGround(): List<JSONArray> {
        val model = activeScene?.model ?: return emptyList()
        val rings = activeFloor?.outline.orEmpty().filter { it.size >= 3 }
        return rings.map { ring ->
            JSONArray(ring.map { p -> model.toLatLng(p).let { (lat, lon) -> JSONArray().put(lon).put(lat) } })
        }
    }

    /** Squares of the ground, [COVER_M] metres long, where the open level has signs of its own instead of the map's. */
    fun covered(): List<Coord> {
        val scene = activeScene ?: return emptyList()
        val floor = activeFloor ?: return emptyList()
        if (coveredFloor !== floor) {
            covered =
                floor.cover.map { p ->
                    val (lat, lon) = scene.model.toLatLng(p)
                    coord(lat, lon)
                }
            coveredFloor = floor
        }
        return covered
    }

    /** Called on camera idle (never per pan frame) to evaluate station proximity & hysteresis. */
    fun onCameraIdle(
        center: Coord,
        zoom: Double,
        tilt: Double,
        language: String,
        follow: FollowState?,
        hiddenPlatformRefs: Set<String>,
    ) {
        if (released) return
        lastCenter = center
        lastZoom = zoom
        lastTilt = tilt
        val langChanged = lastLanguage != language
        val refsChanged = lastHiddenRefs != hiddenPlatformRefs
        lastLanguage = language
        lastFollow = follow
        lastHiddenRefs = hiddenPlatformRefs

        if (!places.near(activeScene, null, center, zoom).asks) {
            loadJob?.cancel()
            places.stop()
            if (activeScene != null) clearActiveScene()
            return
        }

        loadJob?.cancel()
        loadJob = scope.launch {
            val platforms = platformIndex(context.applicationContext) ?: return@launch
            places.ensureIndex(context, platforms)
            val candKey = places.nearestCandidate(center.lat, center.lon)
            val candScene = if (candKey != null) places.load(candKey, scope) { read(candKey, it) } else null
            if (released) return@launch
            val near = places.near(activeScene, candScene, center, zoom)
            val chosenScene = if (near.comes) candScene else activeScene.takeIf { near.stays }
            if (chosenScene !== activeScene) {
                if (activeScene != null) handPick = null
                activeScene = chosenScene
                expanded = false
                if (chosenScene == null) {
                    guide.reset()
                    activeFloor = null
                    hereId = null
                    byHand = false
                    syncAll()
                    return@launch
                }
                var decision = guide.update(chosenScene, lastFollow, lastIndoor)
                handPick?.takeIf { it.station == chosenScene.key }?.let { decision = guide.pickByHand(it.floorId) }
                guidedFollow = lastFollow
                guidedIndoor = lastIndoor
                hereId = decision.here
                byHand = decision.byHand
                activeFloor = decision.chosen?.let(chosenScene::floor)
                syncAll()
            } else if (chosenScene != null && (langChanged || refsChanged)) {
                syncAll()
            } else {
                updateTiltMode(tilt)
            }
        }
    }

    private suspend fun read(key: String, check: () -> Unit): LevelScene? {
        val loaded = StationCatalog.load(context.applicationContext, key)
        check()
        return LevelScene.build(loaded.model, loaded.solid, isLowMemory, check)
    }

    /** Seen from the side an open level lies as deep as it is, and so do its vehicles; from above it is a plan. */
    fun onCameraMove(tilt: Double) {
        if (released || activeFloor == null) return
        updateTiltMode(tilt)
    }

    /**
     * Called when followed-journey progress or leg changes. [indoor]: null while nobody knows it, which is also what an
     * older one becomes. One that is not matched is to be told again while it holds: the rules wait until it is sure.
     */
    fun onFollowUpdate(follow: FollowState?, hiddenPlatformRefs: Set<String>, indoor: IndoorLevel? = null) {
        if (released) return
        val refsChanged = lastHiddenRefs != hiddenPlatformRefs
        lastFollow = follow
        lastHiddenRefs = hiddenPlatformRefs
        lastIndoor = indoor
        val scene = activeScene ?: return
        // (the map is bound far more often than there is news of the journey)
        val isSettled = indoor == guidedIndoor && indoor?.matched != false
        if (follow === guidedFollow && isSettled && !refsChanged) return
        guidedFollow = follow
        guidedIndoor = indoor
        val decision = guide.update(scene, follow, indoor)
        if (!decision.byHand) handPick = null
        val nextFloor = decision.chosen?.let(scene::floor)
        val changed =
            nextFloor?.id != activeFloor?.id || decision.here != hereId || decision.byHand != byHand || refsChanged
        if (!changed) return
        hereId = decision.here
        byHand = decision.byHand
        activeFloor = nextFloor
        syncAll()
    }

    /** User chose a floor in the level picker (`null` = "From above"). */
    fun choose(floorId: Double?) {
        if (released) return
        val scene = activeScene ?: return
        val decision = guide.pickByHand(floorId)
        handPick = if (decision.byHand) HandPick(scene.key, floorId) else null
        val nextFloor = decision.chosen?.let(scene::floor)
        hereId = decision.here
        byHand = decision.byHand
        activeFloor = nextFloor
        expanded = false
        syncAll()
    }

    fun toggleExpanded() {
        if (released || activeScene == null) return
        expanded = !expanded
        emitUiState()
    }

    fun closeExpanded() {
        if (released || !expanded) return
        expanded = false
        emitUiState()
    }

    fun trim() {
        places.trim(keepKey = activeScene?.key)
    }

    fun release() {
        if (released) return
        released = true
        loadJob?.cancel()
        loadJob = null
        activeScene = null
        activeFloor = null
        expanded = false
        guide.reset()
        places.stop()
        places.trim(keepKey = null)
        markers?.levelFilter = null
    }

    private fun clearActiveScene() {
        loadJob?.cancel()
        loadJob = null
        handPick = null
        activeScene = null
        activeFloor = null
        hereId = null
        byHand = false
        expanded = false
        guide.reset()
        syncAll()
    }

    private fun updateTiltMode(tilt: Double) {
        lastTilt = tilt
        if (tilt > FLAT != pitShown) syncVehicleFilter()
    }

    private fun syncAll() {
        syncVehicleFilter()
        onCutChanged()
        emitUiState()
    }

    private fun syncVehicleFilter() {
        val scene = activeScene
        val floor = activeFloor
        pitShown = lastTilt > FLAT
        markers?.levelFilter =
            if (scene != null && floor != null) {
                ActiveLevelFilter(scene, floor, tilted = pitShown)
            } else {
                null
            }
    }

    val openStations: Set<String>
        get() = if (activeFloor == null) emptySet() else activeScene?.uics.orEmpty()

    private fun emitUiState() {
        val scene = activeScene
        val next =
            if (scene == null) {
                null
            } else {
                LevelPickerState(
                    stationKey = scene.key,
                    stationName = scene.name,
                    floors =
                        scene.floors.asReversed().map { f ->
                            LevelPickerFloor(
                                id = f.id,
                                tag = f.tag,
                                name = f.name,
                            )
                        },
                    selectedId = activeFloor?.id,
                    hereId = hereId,
                    byHand = byHand,
                    expanded = expanded,
                )
            }
        if (next != lastPublishedState) {
            lastPublishedState = next
            onState(next)
        }
    }

    /** What was chosen by hand at a station, null for "From above". */
    private data class HandPick(val station: String, val floorId: Double?)

    companion object {
        /** As long as the rules' squares are (`COVER`). */
        const val COVER_M = 24.0

        /** Outlives the layer: a change between day and night builds the whole screen anew. */
        private var handPick: HandPick? = null

    }
}
