package app.omniroute.santiago.map.levels

import android.animation.ValueAnimator
import android.content.Context
import android.os.SystemClock
import androidx.compose.runtime.Immutable
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.CityLayer
import app.omniroute.santiago.map.LEVEL_PLAN
import app.omniroute.santiago.map.LEVEL_SIGNS
import app.omniroute.santiago.map.MapMarkers
import app.omniroute.santiago.map.platformIndex
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Coord
import kante.v1.Mode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.maplibre.android.maps.Style
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.android.style.layers.SymbolLayer
import org.maplibre.android.style.sources.GeoJsonSource
import org.maplibre.geojson.MultiPolygon
import org.maplibre.geojson.Point
import org.maplibre.geojson.Polygon

/** Immutable UI snapshot for the map edge level picker. Emitted only on discrete state transitions. */
@Immutable
internal data class LevelPickerFloor(
    val id: Double,
    val displayId: Double,
    val tag: String,
    val modelName: String,
    val platformRefs: List<String>,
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
        get() = selectedId?.let { sel -> floors.firstOrNull { kotlin.math.abs(it.id - sel) < 0.05 } }
}

/**
 * Snapshot passed to [MapMarkers] / `VehicleDrawing` to filter live vehicles to the opened floor and elevate coaches to
 * the floor's height when tilted.
 */
internal data class ActiveLevelFilter(
    val scene: LevelScene,
    val floor: LevelFloor,
    val tilted: Boolean,
) {
    fun classify(
        mode: Mode,
        coordsLatLon: DoubleArray,
        coordCount: Int,
        onTunnel: Boolean,
        platformRef: String? = null,
    ): VehicleLevelSight =
        scene.rails.classify(
            activeFloorId = floor.id,
            activeZ = floor.z,
            activeField = floor.field,
            tilted = tilted,
            mode = mode,
            coordsLatLon = coordsLatLon,
            coordCount = coordCount,
            onTunnel = onTunnel,
            platformRef = platformRef,
        )
}

/**
 * Map-side coordinator for station levels:
 * - Discovers nearby multi-level stations offline via [LevelPlaces] (zero server requests).
 * - Runs [LevelGuide] on a followed journey to automatically choose the walk/platform floor.
 * - Drives 3D open-pit rendering in [CityLayer] when tilted (and 2D GeoJSON floor plan in [LEVEL_PLAN] when flat or on
 *   low-RAM/API<29 devices), level signs in [LEVEL_SIGNS], generic platform-dot suppression inside the open station,
 *   MapLibre building extrusion cutout, and per-level vehicle filtering in [MapMarkers].
 */
internal class LevelLayer(
    private val context: Context,
    private val scope: CoroutineScope,
    private val allowMeshes: Boolean,
    lowMemory: Boolean,
    private val onState: (LevelPickerState?) -> Unit,
    private val onCutChanged: () -> Unit,
) {
    var city: CityLayer? = null
    var markers: MapMarkers? = null

    private val isLowMemory = lowMemory
    private val places = LevelPlaces(lowMemory)
    private val guide = LevelGuide()

    private var style: Style? = null
    private var loadJob: Job? = null
    private var activeScene: LevelScene? = null
    private var activeFloor: LevelFloor? = null
    private var hereId: Double? = null
    private var byHand: Boolean = false
    private var expanded: Boolean = false
    private var lastTilt: Double = 0.0
    /** Whether the plan and the vehicles were last set for the open pit. */
    private var pitShown: Boolean = false
    private var cutFloor: LevelFloor? = null
    private var cutMask: MultiPolygon? = null
    private var lastZoom: Double = 0.0
    private var lastCenter: Coord? = null
    private var lastLanguage: String = "en"
    private var lastFollow: FollowState? = null
    private var guidedFollow: FollowState? = null
    private var shapesJob: Job? = null
    private var lastHiddenRefs: Set<String> = emptySet()
    private var planVisible: Boolean = false
    private var planSourceJson: String = LevelPlanBuilder.EMPTY_COLLECTION
    private var signsSourceJson: String = LevelPlanBuilder.EMPTY_COLLECTION
    private var lastPublishedState: LevelPickerState? = null
    private var platformFiltered: Boolean = false
    private var released: Boolean = false

    val isExpanded: Boolean
        get() = expanded

    val hasOpenLevel: Boolean
        get() = activeScene != null && activeFloor != null

    /** Polygon cutout for MapLibre's block extrusions (`santiago-buildings`) when a level pit is open. */
    fun buildingCutMask(): MultiPolygon? {
        val scene = activeScene ?: return null
        val floor = activeFloor ?: return null
        if (cutFloor !== floor) {
            cutMask = cutMaskOf(scene, floor)
            cutFloor = floor
        }
        return cutMask
    }

    private fun cutMaskOf(scene: LevelScene, floor: LevelFloor): MultiPolygon? {
        val rings = floor.field.outlineRings
        if (rings.isEmpty()) return null
        val polys = ArrayList<Polygon>(rings.size)
        for (ring in rings) {
            if (ring.size < 3) continue
            val pts = ArrayList<Point>(ring.size + 1)
            for (p in ring) {
                val (lat, lon) = scene.model.toLatLng(p)
                pts.add(Point.fromLngLat(lon, lat))
            }
            pts.add(pts.first())
            polys.add(Polygon.fromLngLats(listOf(pts)))
        }
        return if (polys.isEmpty()) null else MultiPolygon.fromPolygons(polys)
    }

    /** Re-binds the active style after a day/night/aerial swap. */
    fun styleLoaded(loaded: Style?) {
        style = loaded
        planVisible = false
        platformFiltered = false
        if (loaded == null) return
        applyStyleSources(loaded)
        applyPlanVisibility(loaded)
        applyPlatformSuppression(loaded)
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

        if (zoom < LevelPlaces.PREFETCH_ZOOM) {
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
            val chosenScene = places.pickActive(activeScene, candScene, center, zoom)
            if (chosenScene !== activeScene) {
                if (activeScene != null) handPick = null
                activeScene = chosenScene
                expanded = false
                if (chosenScene == null) {
                    guide.reset()
                    activeFloor = null
                    hereId = null
                    byHand = false
                    syncAll(forceGeoJson = true)
                    return@launch
                }
                var decision = guide.update(chosenScene, lastFollow)
                handPick
                    ?.takeIf { it.station == chosenScene.key }
                    ?.let {
                        guide.pickByHand(it.floorId)
                        decision = guide.update(chosenScene, lastFollow)
                    }
                guidedFollow = lastFollow
                hereId = decision.here
                byHand = decision.byHand
                activeFloor = decision.chosen?.let(chosenScene::floor)
                syncAll(forceGeoJson = true)
            } else if (chosenScene != null && (langChanged || refsChanged)) {
                syncAll(forceGeoJson = true)
            } else {
                updateTiltMode(tilt)
            }
        }
    }

    private suspend fun read(key: String, check: () -> Unit): LevelScene? {
        val loaded = StationCatalog.load(context.applicationContext, key)
        check()
        return LevelScene.build(loaded.model, loaded.solid, isLowMemory, allowMeshes, check)
    }

    /** The city layer can draw levels now, or no longer: the pit and the flat plan change places at once. */
    fun drawingChanged() {
        if (!released) updateTiltMode(lastTilt)
    }

    /** Fast tilt-only check during gestures/animations so 3D pit <-> 2D plan handoff stays seamless across 5°. */
    fun onCameraMove(tilt: Double) {
        if (released || activeFloor == null) return
        updateTiltMode(tilt)
    }

    /** Called when followed-journey progress or leg changes. */
    fun onFollowUpdate(follow: FollowState?, hiddenPlatformRefs: Set<String>) {
        if (released) return
        val refsChanged = lastHiddenRefs != hiddenPlatformRefs
        lastFollow = follow
        lastHiddenRefs = hiddenPlatformRefs
        val scene = activeScene ?: return
        // (the map is bound far more often than there is news of the journey)
        if (follow === guidedFollow && !refsChanged) return
        guidedFollow = follow
        val decision = guide.update(scene, follow)
        if (!decision.byHand) handPick = null
        val nextFloor = decision.chosen?.let(scene::floor)
        val changed =
            nextFloor?.id != activeFloor?.id || decision.here != hereId || decision.byHand != byHand || refsChanged
        if (!changed) return
        hereId = decision.here
        byHand = decision.byHand
        activeFloor = nextFloor
        syncAll(forceGeoJson = true)
    }

    /** User chose a floor in the level picker (`null` = "From above"). */
    fun choose(floorId: Double?) {
        if (released) return
        val scene = activeScene ?: return
        guide.pickByHand(floorId)
        val decision = guide.update(scene, lastFollow)
        handPick = if (decision.byHand) HandPick(scene.key, floorId) else null
        val nextFloor = decision.chosen?.let(scene::floor)
        val floorChanged = nextFloor?.id != activeFloor?.id
        hereId = decision.here
        byHand = decision.byHand
        activeFloor = nextFloor
        expanded = false
        syncAll(forceGeoJson = floorChanged)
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
        shapesJob?.cancel()
        activeScene = null
        activeFloor = null
        expanded = false
        guide.reset()
        places.stop()
        places.trim(keepKey = null)
        city?.setActiveLevel(null)
        markers?.levelFilter = null
        style = null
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
        syncAll(forceGeoJson = true)
    }

    private fun use3dPit(tilt: Double): Boolean =
        allowMeshes && city?.drawsLevels == true && tilt > LevelGlScene.FLAT_TILT

    private fun updateTiltMode(tilt: Double) {
        lastTilt = tilt
        val isPit = use3dPit(tilt)
        if (isPit == pitShown) return
        pitShown = isPit
        style?.let(::applyPlanVisibility)
        syncVehicleFilter()
    }

    private fun syncAll(forceGeoJson: Boolean) {
        val scene = activeScene
        val floor = activeFloor
        pitShown = use3dPit(lastTilt)
        val now = if (ValueAnimator.areAnimatorsEnabled()) SystemClock.uptimeMillis().coerceAtLeast(1L) else 0L
        city?.setActiveLevel(if (scene != null && floor != null) ActiveLevel(scene, floor, now) else null)
        syncVehicleFilter()
        if (forceGeoJson) {
            shapesJob?.cancel()
            planSourceJson = LevelPlanBuilder.EMPTY_COLLECTION
            signsSourceJson = LevelPlanBuilder.EMPTY_COLLECTION
            style?.let { loaded ->
                applyStyleSources(loaded)
                applyPlanVisibility(loaded)
                applyPlatformSuppression(loaded)
            }
            if (scene != null && floor != null) loadShapes(scene, floor)
        }
        onCutChanged()
        emitUiState()
    }

    /** The plan and the signs of a large station are long: they are written off the main thread. */
    private fun loadShapes(scene: LevelScene, floor: LevelFloor) {
        val language = lastLanguage
        val hidden = lastHiddenRefs
        shapesJob = scope.launch {
            val (plan, signs) =
                withContext(Dispatchers.Default) {
                    scene.planGeoJson(floor.id) to
                        LevelPlanBuilder.signsGeoJson(
                            stationName = scene.name,
                            primaryUic = scene.primaryUic,
                            signs = scene.signs(floor.id, language),
                            hiddenPlatformRefs = hidden,
                        )
                }
            if (released || activeFloor !== floor) return@launch
            planSourceJson = plan
            signsSourceJson = signs
            style?.let(::applyStyleSources)
        }
    }

    private fun syncVehicleFilter() {
        val scene = activeScene
        val floor = activeFloor
        markers?.levelFilter =
            if (scene != null && floor != null) {
                ActiveLevelFilter(scene, floor, tilted = use3dPit(lastTilt))
            } else {
                null
            }
    }

    private fun applyStyleSources(loaded: Style) {
        loaded.getSourceAs<GeoJsonSource>(LEVEL_PLAN)?.setGeoJson(planSourceJson)
        loaded.getSourceAs<GeoJsonSource>(LEVEL_SIGNS)?.setGeoJson(signsSourceJson)
    }

    private fun applyPlanVisibility(loaded: Style) {
        val show2d = activeScene != null && activeFloor != null && !use3dPit(lastTilt)
        if (show2d == planVisible && loaded.getLayer(PLAN_LAYERS[0]) != null) return
        planVisible = show2d
        val vis = PropertyFactory.visibility(if (show2d) Property.VISIBLE else Property.NONE)
        for (id in PLAN_LAYERS) {
            loaded.getLayer(id)?.setProperties(vis)
        }
    }

    /** Hides MapLibre's generic all-levels platform dots inside the open station so only this level's badges show. */
    private fun applyPlatformSuppression(loaded: Style) {
        val cut = buildingCutMask()
        if (cut == null && !platformFiltered) return
        platformFiltered = cut != null
        val dotLayer = loaded.getLayerAs<CircleLayer>("platform-dot")
        val refLayer = loaded.getLayerAs<SymbolLayer>("platform-ref")
        val refBase = Expression.neq(Expression.get("ref"), Expression.literal(""))
        if (cut == null) {
            dotLayer?.setFilter(Expression.literal(true))
            refLayer?.setFilter(refBase)
        } else {
            val outside = Expression.gt(Expression.distance(cut), 0.1)
            dotLayer?.setFilter(outside)
            refLayer?.setFilter(Expression.all(refBase, outside))
        }
    }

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
                                displayId = f.displayId,
                                tag = f.tag,
                                modelName = f.modelName,
                                platformRefs = f.platformRefs,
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
        /** Outlives the layer: a change between day and night builds the whole screen anew. */
        private var handPick: HandPick? = null

        val SIGN_TAP_LAYERS = arrayOf("level-sign-platform-bg", "level-sign-platform-solo-bg", "level-sign-island-bg")
        private val PLAN_LAYERS =
            arrayOf(
                "level-plan-pit",
                "level-plan-ground",
                "level-plan-floor",
                "level-plan-platform",
                "level-plan-room",
                "level-plan-lift",
                "level-plan-track",
                "level-plan-stairs",
                "level-plan-escalator",
                "level-plan-wall",
            )
    }
}
