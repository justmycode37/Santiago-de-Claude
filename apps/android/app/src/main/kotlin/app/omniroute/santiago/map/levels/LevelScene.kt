package app.omniroute.santiago.map.levels

import android.content.Context
import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.Platforms
import app.omniroute.santiago.map.StationFrame
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationArch
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.stations.envelope
import kante.v1.Coord
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

/** One selectable floor inside a multi-level station. */
internal class LevelFloor(
    /** Model floor id (e.g. -5.0 for Zürich HB Löwenstrasse). */
    val id: Double,
    /** Displayed OSM/SBB floor number (e.g. -4.0 for Zürich HB Löwenstrasse). */
    val displayId: Double,
    /** Compact tag for buttons/badges ("0", "−1", "−4"). */
    val tag: String,
    /** Measured elevation in metres above station level 0. */
    val z: Double,
    /** True when the floor lies below street level (rendered as an open pit). */
    val underground: Boolean,
    /** Model's raw English level name (fallback when no train platforms sit on this floor). */
    val modelName: String,
    /** Sorted train platform refs on this floor. */
    val platformRefs: List<String>,
    /** Cut outline & AO distance field. */
    val field: LevelField,
    /**
     * Prebuilt 3D mesh in `StationFrame` coordinates (solid, glass, pit rim); null where only the flat plan is shown.
     */
    val mesh: LevelFloorMesh?,
) {
    /** Localized label for the picker row and TalkBack state description. */
    fun displayName(language: String, translate: (String, String) -> String): String =
        LevelWords.floorName(displayId, platformRefs, modelName, language, translate)
}

/**
 * Complete offline level scene for one multi-level station, built from bundled `stations3d/<key>.js` + `.solid.js`
 * (zero server calls).
 */
internal class LevelScene(
    val key: String,
    val name: String,
    val primaryUic: String,
    val uics: Set<String>,
    val frame: StationFrame,
    val model: Station3D.Model,
    val solid: StationSolid,
    /** Offered floors sorted ascending by model floor id (lowest first; UI reverses to uppermost first). */
    val floors: List<LevelFloor>,
    val rails: LevelRails,
    val numberedFloors: NumberedFloors,
    /** Union local-metre bounds of all offered floors `[minX, minY, maxX, maxY]`. */
    val bounds: DoubleArray,
) {
    private val floorById: Map<Double, LevelFloor> = floors.associateBy { LevelNumbers.normZero(it.id) }
    private val signsByKey = HashMap<Pair<Double, String>, List<LevelSign>>()
    private val planByFloor = HashMap<Double, String>()

    fun floor(id: Double): LevelFloor? = floorById[LevelNumbers.normZero(id)]

    /** Shortest distance in metres from geographic ([lat], [lon]) to the union floor box (0 when inside). */
    fun distanceM(lat: Double, lon: Double): Double {
        val local = model.toLocal(lat, lon)
        val dx = max(0.0, max(bounds[0] - local.x, local.x - bounds[2]))
        val dy = max(0.0, max(bounds[1] - local.y, local.y - bounds[3]))
        return hypot(dx, dy)
    }

    /** True if geographic ([lat], [lon]) lies inside the station's floor box padded by [padM] metres. */
    fun containsApprox(lat: Double, lon: Double, padM: Double = 12.0): Boolean = distanceM(lat, lon) <= padM

    /** Signs for [floorId] in [language], cached per (floor, language). */
    @Synchronized
    fun signs(floorId: Double, language: String): List<LevelSign> {
        val norm = LevelNumbers.normZero(floorId)
        val cacheKey = norm to language
        return signsByKey.getOrPut(cacheKey) { LevelSignBuilder.build(norm, model, solid, language) }
    }

    /** 2D GeoJSON floor plan for [floorId], cached per floor. */
    @Synchronized
    fun planGeoJson(floorId: Double): String {
        val norm = LevelNumbers.normZero(floorId)
        val floor = floorById[norm] ?: return LevelPlanBuilder.EMPTY_COLLECTION
        return planByFloor.getOrPut(norm) { LevelPlanBuilder.planGeoJson(floor, model, solid) }
    }

    /** Finds the offered floor hosting train/tram/bus [platformRef], or null if ambiguous/absent. */
    fun floorForPlatform(platformRef: String, isTrain: Boolean = true): Double? {
        val ref = StationIdentity.key(platformRef)
        if (ref.isEmpty()) return null
        val stopMatches =
            model.stops
                .asSequence()
                .filter { StationIdentity.key(it.ref) == ref && (!isTrain || it.isTrain) }
                .map { LevelNumbers.normZero(it.level) }
                .filter { it in floorById }
                .distinct()
                .toList()
        if (stopMatches.size == 1) return stopMatches[0]
        if (isTrain) {
            val floorMatches = floors.filter { f -> f.platformRefs.any { StationIdentity.key(it) == ref } }
            if (floorMatches.size == 1) return floorMatches[0].id
        }
        return null
    }

    /** Total approximate mesh RAM footprint in bytes. */
    val meshBytes: Long
        get() = floors.sumOf { (it.mesh?.byteSize ?: 0L) + it.field.mask.size + it.field.beside.size }

    companion object {
        /** Minimum total outer-ring slab area (m²) for a floor to be offered in the picker (matches iOS `60 m²`). */
        const val MIN_FLOOR_AREA_M2 = 60.0

        /**
         * Builds a [LevelScene] from [model] and [solid], or returns `null` if the station has fewer than 2 offered
         * floors (single-level stations show no level picker). Without [meshes] for phones that show the flat plan
         * only. [check] is asked between the floors: it throws when nobody waits for the scene any more.
         */
        fun build(
            model: Station3D.Model,
            solid: StationSolid,
            lowMemory: Boolean = false,
            meshes: Boolean = true,
            check: () -> Unit = {},
        ): LevelScene? {
            if (!model.origin.x.isFinite() || !model.origin.y.isFinite()) return null
            if (model.origin.x !in 4.0..13.0 || model.origin.y !in 44.0..49.0) return null

            val areaByLevel = LinkedHashMap<Double, Double>()
            val zByLevel = LinkedHashMap<Double, Double>()
            for (lv in solid.levels) {
                val id = LevelNumbers.normZero(lv.id)
                if (lv.z.isFinite()) zByLevel[id] = lv.z
            }
            for (lv in model.levels) {
                val id = LevelNumbers.normZero(lv.id)
                if (lv.z.isFinite()) zByLevel.putIfAbsent(id, lv.z)
            }
            for (slab in solid.slabs) {
                val outer = slab.rings.firstOrNull() ?: continue
                if (outer.size < 3) continue
                val id = LevelNumbers.normZero(slab.level)
                areaByLevel[id] = (areaByLevel[id] ?: 0.0) + abs(LevelField.signedArea(outer))
                if (slab.z.isFinite()) zByLevel.putIfAbsent(id, slab.z)
            }

            val offeredIds =
                areaByLevel.entries
                    .asSequence()
                    .filter { it.value >= MIN_FLOOR_AREA_M2 }
                    .map { it.key }
                    .sorted()
                    .toList()
            if (offeredIds.size < 2) return null

            val frame = StationFrame(model.origin.x, model.origin.y)
            val modelNameById = model.levels.associate { LevelNumbers.normZero(it.id) to it.name }

            val floors = ArrayList<LevelFloor>(offeredIds.size)
            var minX = Double.POSITIVE_INFINITY
            var minY = Double.POSITIVE_INFINITY
            var maxX = Double.NEGATIVE_INFINITY
            var maxY = Double.NEGATIVE_INFINITY

            val architecture = StationArch(solid, model)
            val storeys by lazy { architecture.envelope(wallsOnly = true) }
            for (id in offeredIds) {
                check()
                val z = zByLevel[id] ?: model.z(id)
                val displayId = LevelNumbers.display(model.key, id)
                val tag = LevelNumbers.tag(displayId)
                val levelSlabs = solid.slabs.filter { abs(it.level - id) < 0.05 }
                val levelRooms = solid.rooms.filter { abs(it.level - id) < 0.05 }
                val levelWalls = solid.walls.filter { abs(it.level - id) < 0.05 }
                val levelAvWalls = solid.av?.walls?.filter { abs(it.level - id) < 0.05 }.orEmpty()
                val levelPlatforms =
                    model.areas.filter { abs(it.level - id) < 0.05 && it.kind == Station3D.AreaKind.PLATFORM }
                val levelTracks = LevelFloorMesh.collectTracks(id, z, model, solid)

                val field =
                    LevelField.build(
                        levelId = id,
                        z = z,
                        slabs = levelSlabs,
                        rooms = levelRooms,
                        walls = levelWalls,
                        avWalls = levelAvWalls,
                        tracks = levelTracks,
                        platforms = levelPlatforms,
                        lowMemory = lowMemory,
                    )
                if (field.minX < minX) minX = field.minX
                if (field.minY < minY) minY = field.minY
                if (field.maxX > maxX) maxX = field.maxX
                if (field.maxY > maxY) maxY = field.maxY

                check()
                val mesh =
                    if (!meshes) null
                    else
                        LevelFloorMesh.build(
                            levelId = id,
                            z = z,
                            frame = frame,
                            model = model,
                            solidData = solid,
                            openWalls = storeys.getValue(architecture.snap(id)).walls,
                            field = field,
                            offeredFloorIds = offeredIds,
                        )

                // Train platform refs belonging to this floor (from stops + platform areas).
                val refs = LinkedHashSet<String>()
                for (stop in model.stops) {
                    if (stop.isTrain && stop.ref.isNotEmpty() && abs(stop.level - id) < 0.05) {
                        refs.add(stop.ref.trim())
                    }
                }
                for (area in levelPlatforms) {
                    for (r in area.refs) if (r.isNotBlank()) refs.add(r.trim())
                }

                floors.add(
                    LevelFloor(
                        id = id,
                        displayId = displayId,
                        tag = tag,
                        z = z,
                        underground = z < -0.5 || id < -0.05,
                        modelName = modelNameById[id].orEmpty(),
                        platformRefs = refs.toList(),
                        field = field,
                        mesh = mesh,
                    ),
                )
            }

            if (!minX.isFinite()) return null
            val bounds = doubleArrayOf(minX, minY, maxX, maxY)
            val rails = LevelRails.build(model, solid, offeredIds, zByLevel, bounds)
            val numbered = NumberedFloors(model.key, offeredIds, graphNodes = model.graph.nodes)
            val uics = model.uics.filter { it.isNotBlank() }.toSet()

            return LevelScene(
                key = model.key,
                name = model.name.ifBlank { solid.name },
                primaryUic = model.uics.firstOrNull().orEmpty(),
                uics = uics,
                frame = frame,
                model = model,
                solid = solid,
                floors = floors,
                rails = rails,
                numberedFloors = numbered,
                bounds = bounds,
            )
        }
    }
}

/**
 * Offline directory & bounded LRU cache of multi-level station scenes, matching iOS `LevelPlaces.swift` +
 * `LevelsMapLayer.swift` hysteresis:
 * - Prefetch from zoom >= [PREFETCH_ZOOM] (15.5)
 * - Show picker when zoom >= [ENTER_ZOOM] (16.0) and camera center is within [ENTER_DIST_M] (30 m) of the station's
 *   floor bounds
 * - Leave when zoom < [LEAVE_ZOOM] (15.7) or camera center is > [LEAVE_DIST_M] (120 m) from the station's floor bounds
 * - Keeps at most 2 loaded [LevelScene]s (1 on low-RAM phones) and clears immediately on memory pressure.
 */
internal class LevelPlaces(private val lowMemory: Boolean = false) {
    internal data class Site(
        val key: String,
        val lat: Double,
        val lon: Double,
    )

    private var sites: List<Site>? = null
    private val scenes = LinkedHashMap<String, LevelScene?>(4, 0.75f, true)
    private var running: Running? = null
    private val failed = HashMap<String, Long>()

    private class Running(val key: String, val scene: Deferred<LevelScene?>)

    private val maxLoaded: Int
        get() = if (lowMemory) 1 else 2

    /** Loads the lightweight offline coordinate list of all bundled solid stations once. */
    suspend fun ensureIndex(context: Context, platforms: Platforms): List<Site> {
        sites?.let {
            return it
        }
        val app = context.applicationContext
        val index = StationCatalog.index(app)
        return withContext(Dispatchers.Default) {
            val acc = HashMap<String, DoubleArray>()
            for ((uic, key) in index.byUic) {
                if (key !in index.keys) continue
                val at = platforms.railCenter(uic) ?: continue
                val entry = acc.getOrPut(key) { doubleArrayOf(0.0, 0.0, 0.0) }
                entry[0] += at.lat
                entry[1] += at.lon
                entry[2] += 1.0
            }
            acc.entries.map { (key, sum) -> Site(key, sum[0] / sum[2], sum[1] / sum[2]) }.also { sites = it }
        }
    }

    /** Nearest candidate station key within [CANDIDATE_RADIUS_M] of ([lat], [lon]), or null. */
    fun nearestCandidate(lat: Double, lon: Double): String? {
        val list = sites ?: return null
        val kx = 111_320.0 * cos(Math.toRadians(lat))
        var bestKey: String? = null
        var bestD2 = CANDIDATE_RADIUS_M * CANDIDATE_RADIUS_M
        for (site in list) {
            val dx = (site.lon - lon) * kx
            val dy = (site.lat - lat) * 110_540.0
            val d2 = dx * dx + dy * dy
            if (d2 < bestD2) {
                bestD2 = d2
                bestKey = site.key
            }
        }
        return bestKey
    }

    /**
     * The scene of [key]: kept, or built by [read] off the main thread. Asked on the main thread, one is built at a
     * time: who asks for the same station again waits for the same one, another station ends the one before. Null for a
     * station with one level, and when it could not be read (which is tried again after [RETRY_MS]).
     */
    suspend fun load(
        key: String,
        scope: CoroutineScope,
        read: suspend (check: () -> Unit) -> LevelScene?,
    ): LevelScene? {
        while (true) {
            synchronized(scenes) {
                if (key in scenes) return scenes[key]
            }
            val before = running ?: break
            if (before.key == key && !before.scene.isCancelled) return before.scene.await()
            before.scene.cancelAndJoin()
            if (running === before) running = null
        }
        val now = System.nanoTime() / 1_000_000
        failed[key]?.let { if (now - it < RETRY_MS) return null }
        val scene =
            scope.async(start = CoroutineStart.LAZY) {
                try {
                    val built = withContext(Dispatchers.Default) { read { ensureActive() } }
                    keep(key, built)
                    built
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    failed[key] = now
                    null
                } catch (_: OutOfMemoryError) {
                    failed[key] = now
                    null
                } finally {
                    running = null
                }
            }
        running = Running(key, scene)
        scene.start()
        return scene.await()
    }

    /** Nobody looks at a station any more: what is being built ends. */
    fun stop() {
        running?.scene?.cancel()
    }

    private fun keep(key: String, built: LevelScene?) {
        failed.remove(key)
        synchronized(scenes) {
            scenes[key] = built
            while (scenes.size > maxLoaded) {
                scenes.remove(scenes.keys.first())
            }
        }
    }

    /**
     * Hysteresis decision matching iOS `LevelsMapLayer`: returns whether [current] stays active or should switch to
     * [candidate] at camera ([center], [zoom]).
     */
    fun pickActive(
        current: LevelScene?,
        candidate: LevelScene?,
        center: Coord,
        zoom: Double,
    ): LevelScene? {
        if (current != null) {
            val stayZoom = zoom >= LEAVE_ZOOM
            val dist = current.distanceM(center.lat, center.lon)
            if (stayZoom && dist <= LEAVE_DIST_M) {
                // Switch if another multi-level station is closer and clearly entered.
                if (
                    candidate != null &&
                        candidate.key != current.key &&
                        zoom >= ENTER_ZOOM &&
                        candidate.distanceM(center.lat, center.lon) <= ENTER_DIST_M &&
                        candidate.distanceM(center.lat, center.lon) + 15.0 < dist
                ) {
                    return candidate
                }
                return current
            }
        }
        if (candidate != null && zoom >= ENTER_ZOOM && candidate.distanceM(center.lat, center.lon) <= ENTER_DIST_M) {
            return candidate
        }
        return null
    }

    fun trim(keepKey: String? = null) {
        synchronized(scenes) {
            if (keepKey == null) {
                scenes.clear()
            } else {
                val kept = scenes[keepKey]
                scenes.clear()
                if (kept != null) scenes[keepKey] = kept
            }
        }
    }

    companion object {
        const val PREFETCH_ZOOM = 15.5
        const val ENTER_ZOOM = 16.0
        const val LEAVE_ZOOM = 15.7
        const val ENTER_DIST_M = 30.0
        const val LEAVE_DIST_M = 120.0
        private const val RETRY_MS = 30_000L
        private const val CANDIDATE_RADIUS_M = 450.0
    }
}
