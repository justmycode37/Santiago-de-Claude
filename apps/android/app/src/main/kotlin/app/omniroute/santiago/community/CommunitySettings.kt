package app.omniroute.santiago.community

import android.content.Context
import app.omniroute.santiago.kante.StartupPolicy
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/** A place to keep a few strings: the app's own SharedPreferences, or a map in the tests. */
internal interface KeyValues {
    fun get(key: String): String?

    fun put(key: String, value: String)
}

internal class PrefsValues(context: Context) : KeyValues {
    private val app = context.applicationContext
    private val prefs by
        lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
            app.getSharedPreferences(FILE, Context.MODE_PRIVATE)
        }

    override fun get(key: String): String? = prefs.getString(key, null)

    override fun put(key: String, value: String) {
        prefs.edit().putString(key, value).apply()
    }

    companion object {
        /** Its own file: nothing of the app's other preferences is read or changed. */
        const val FILE = "community_layers"
    }
}

private val KNOWN_GROUPS: Set<String> = PlaceCatalog.groups.mapTo(LinkedHashSet()) { it.key }

/**
 * Which groups of the map are switched on (Settings › Events and places: "events", "toilets", "water"… the keys of
 * map-layers.ts GROUPS). Only events, toilets and drinking water are on at first, as on the web.
 */
data class CommunityLayers(val on: Set<String>) {
    /** Community events show on the map. */
    val events: Boolean
        get() = EVENTS_GROUP in on

    /** Any group of places shows on the map. */
    val places: Boolean
        get() = on.any { it != EVENTS_GROUP }

    /** The groups of places that show. */
    val placeGroups: Set<String>
        get() = on - EVENTS_GROUP

    fun with(key: String, enabled: Boolean) = CommunityLayers(if (enabled) on + key else on - key)

    companion object {
        val FIRST = CommunityLayers(StartupPolicy.visibleLayers.toSet())
    }
}

/**
 * What is saved on the device: the map groups and the event filters. Never sent anywhere.
 *
 * Acts as the single in-memory observable source for community layers and event filters across Compose screens while
 * serializing disk reads and writes in strict order off the UI thread, surviving screen disposal on fast Back
 * navigation.
 */
internal class CommunitySettings(
    private val store: KeyValues,
    private val asyncStore: Boolean = store is PrefsValues,
    persistenceDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    private enum class FiltersInit {
        NONE,
        BROAD_ONLY,
        FULL,
    }

    private val lock = Any()
    private val scope = CoroutineScope(SupervisorJob() + persistenceDispatcher)
    private val writeQueue = ArrayDeque<() -> Unit>()
    private var writerActive = false

    @Volatile private var diskLoaded = !asyncStore
    private var warmUpQueued = false
    private var layersAuthoritative = !asyncStore
    private var filtersMode = if (asyncStore) FiltersInit.NONE else FiltersInit.FULL
    private val pendingLayerTransforms = ArrayList<(CommunityLayers) -> CommunityLayers>()

    private var lastRawLayers: String? = if (asyncStore) null else store.get(LAYERS)
    private var lastRawFilters: String? = if (asyncStore) null else store.get(FILTERS)
    private var lastRawKinds: String? = if (asyncStore) null else store.get(KINDS)

    private var layersValue: CommunityLayers = if (asyncStore) CommunityLayers.FIRST else parseLayers(lastRawLayers)
    private var filtersValue: EventFilters =
        if (asyncStore) EventFilters() else parseFilters(lastRawFilters, lastRawKinds)

    private val _layersFlow = MutableStateFlow(layersValue)
    val layersFlow: StateFlow<CommunityLayers> = _layersFlow.asStateFlow()

    private val _filtersFlow = MutableStateFlow(filtersValue)
    val filtersFlow: StateFlow<EventFilters> = _filtersFlow.asStateFlow()

    private val _layersReadyFlow = MutableStateFlow(!asyncStore)
    val layersReadyFlow: StateFlow<Boolean> = _layersReadyFlow.asStateFlow()

    private val _filtersReadyFlow = MutableStateFlow(!asyncStore)
    val filtersReadyFlow: StateFlow<Boolean> = _filtersReadyFlow.asStateFlow()

    val hasLoadedOrSetLayers: Boolean
        get() = synchronized(lock) { diskLoaded || layersAuthoritative || pendingLayerTransforms.isNotEmpty() }

    val hasLoadedOrSetFilters: Boolean
        get() = synchronized(lock) { diskLoaded || filtersMode != FiltersInit.NONE }

    fun prewarm() {
        if (!asyncStore || diskLoaded) return
        synchronized(lock) { ensureWarmUpQueuedLocked() }
    }

    suspend fun awaitPersisted() {
        if (!asyncStore) return
        val done = CompletableDeferred<Unit>()
        synchronized(lock) {
            ensureWarmUpQueuedLocked()
            enqueueWriteLocked { done.complete(Unit) }
        }
        done.await()
    }

    fun layers(): CommunityLayers {
        if (!asyncStore) return synchronized(lock) { layersFromDirectStoreLocked() }
        val cached =
            synchronized(lock) {
                if (diskLoaded || layersAuthoritative) layersValue else null
            }
        if (cached != null) return cached
        loadFromStoreOnce()
        return synchronized(lock) { layersValue }
    }

    fun setLayers(layers: CommunityLayers) {
        val clean = sanitizeLayers(layers)
        val encoded = encodeLayers(clean)
        synchronized(lock) {
            pendingLayerTransforms.clear()
            layersValue = clean
            layersAuthoritative = true
            publishLayersLocked(clean, ready = true)
            if (asyncStore) {
                ensureWarmUpQueuedLocked()
                enqueueWriteLocked { store.put(LAYERS, encoded) }
            } else {
                lastRawLayers = encoded
                diskLoaded = true
                store.put(LAYERS, encoded)
            }
        }
    }

    fun updateLayers(transform: (CommunityLayers) -> CommunityLayers): CommunityLayers =
        synchronized(lock) {
            if (!asyncStore) {
                val clean = sanitizeLayers(transform(layersFromDirectStoreLocked()))
                val encoded = encodeLayers(clean)
                lastRawLayers = encoded
                layersValue = clean
                layersAuthoritative = true
                diskLoaded = true
                publishLayersLocked(clean, ready = true)
                store.put(LAYERS, encoded)
                return@synchronized clean
            }
            val clean = sanitizeLayers(transform(layersValue))
            layersValue = clean
            publishLayersLocked(clean, ready = true)
            if (diskLoaded || layersAuthoritative) {
                layersAuthoritative = true
                val encoded = encodeLayers(clean)
                ensureWarmUpQueuedLocked()
                enqueueWriteLocked { store.put(LAYERS, encoded) }
            } else {
                pendingLayerTransforms += transform
                ensureWarmUpQueuedLocked()
            }
            clean
        }

    fun filters(): EventFilters {
        if (!asyncStore) return synchronized(lock) { filtersFromDirectStoreLocked() }
        val cached =
            synchronized(lock) {
                if (diskLoaded || filtersMode == FiltersInit.FULL) filtersValue else null
            }
        if (cached != null) return cached
        loadFromStoreOnce()
        return synchronized(lock) { filtersValue }
    }

    fun setFilters(filters: EventFilters) {
        val clean = sanitizeFilters(filters)
        val flags = encodeFilterFlags(clean)
        val kinds = encodeFilterKinds(clean)
        synchronized(lock) {
            filtersValue = clean
            filtersMode = FiltersInit.FULL
            publishFiltersLocked(clean, ready = true)
            if (asyncStore) {
                ensureWarmUpQueuedLocked()
                enqueueWriteLocked {
                    store.put(FILTERS, flags)
                    store.put(KINDS, kinds)
                }
            } else {
                lastRawFilters = flags
                lastRawKinds = kinds
                diskLoaded = true
                store.put(FILTERS, flags)
                store.put(KINDS, kinds)
            }
        }
    }

    fun updateFilters(transform: (EventFilters) -> EventFilters) =
        synchronized(lock) {
            val current = if (asyncStore) filtersValue else filtersFromDirectStoreLocked()
            setFilters(transform(current))
        }

    /**
     * Updates the five broad event filters while preserving [EventFilters.kinds] and [EventFilters.languageCourses],
     * without blocking the UI thread if disk warm-up is still in flight.
     */
    fun setBroadFilters(
        newcomer: Boolean,
        lowVision: Boolean,
        freeFood: Boolean,
        women: Boolean,
        adaptiveSport: Boolean,
    ) {
        if (!asyncStore) {
            val current = filters()
            val next =
                current.copy(
                    newcomer = newcomer,
                    lowVision = lowVision,
                    freeFood = freeFood,
                    women = women,
                    adaptiveSport = adaptiveSport,
                )
            if (next != current) setFilters(next)
            return
        }
        synchronized(lock) {
            val next =
                filtersValue.copy(
                    newcomer = newcomer,
                    lowVision = lowVision,
                    freeFood = freeFood,
                    women = women,
                    adaptiveSport = adaptiveSport,
                )
            val alreadyInit = diskLoaded || filtersMode != FiltersInit.NONE
            if (alreadyInit && next == filtersValue) return
            filtersValue = next
            if (filtersMode == FiltersInit.NONE) filtersMode = FiltersInit.BROAD_ONLY
            if (diskLoaded || filtersMode == FiltersInit.FULL) {
                filtersMode = FiltersInit.FULL
                publishFiltersLocked(next, ready = true)
                val flags = encodeFilterFlags(next)
                val kinds = encodeFilterKinds(next)
                ensureWarmUpQueuedLocked()
                enqueueWriteLocked {
                    store.put(FILTERS, flags)
                    store.put(KINDS, kinds)
                }
            } else {
                publishFiltersLocked(next, ready = false)
                ensureWarmUpQueuedLocked()
            }
        }
    }

    private fun layersFromDirectStoreLocked(): CommunityLayers {
        val raw = store.get(LAYERS)
        if (raw != lastRawLayers) {
            lastRawLayers = raw
            val parsed = parseLayers(raw)
            layersValue = parsed
            publishLayersLocked(parsed, ready = true)
        }
        return layersValue
    }

    private fun filtersFromDirectStoreLocked(): EventFilters {
        val rawF = store.get(FILTERS)
        val rawK = store.get(KINDS)
        if (rawF != lastRawFilters || rawK != lastRawKinds) {
            lastRawFilters = rawF
            lastRawKinds = rawK
            val parsed = parseFilters(rawF, rawK)
            filtersValue = parsed
            publishFiltersLocked(parsed, ready = true)
        }
        return filtersValue
    }

    private fun publishLayersLocked(next: CommunityLayers, ready: Boolean) {
        _layersFlow.value = next
        if (ready) _layersReadyFlow.value = true
    }

    private fun publishFiltersLocked(next: EventFilters, ready: Boolean) {
        _filtersFlow.value = next
        if (ready) _filtersReadyFlow.value = true
    }

    private fun ensureWarmUpQueuedLocked() {
        if (diskLoaded || warmUpQueued) return
        warmUpQueued = true
        enqueueWriteLocked(::loadFromStoreOnce)
    }

    private fun enqueueWriteLocked(task: () -> Unit) {
        writeQueue.addLast(task)
        if (!writerActive) {
            writerActive = true
            scope.launch { drainWrites() }
        }
    }

    private fun drainWrites() {
        while (true) {
            val next =
                synchronized(lock) {
                    if (writeQueue.isEmpty()) {
                        writerActive = false
                        null
                    } else {
                        writeQueue.removeFirst()
                    }
                } ?: return
            runCatching { next() }
        }
    }

    private fun loadFromStoreOnce() {
        if (diskLoaded) return
        val rawLayers = store.get(LAYERS)
        val rawFilters = store.get(FILTERS)
        val rawKinds = store.get(KINDS)
        val parsedLayers = parseLayers(rawLayers)
        val parsedFilters = parseFilters(rawFilters, rawKinds)
        var mergedLayersToPersist: String? = null
        var mergedFiltersToPersist: Pair<String, String>? = null
        synchronized(lock) {
            if (!diskLoaded) {
                if (!layersAuthoritative) {
                    if (pendingLayerTransforms.isEmpty()) {
                        layersValue = parsedLayers
                        publishLayersLocked(parsedLayers, ready = true)
                    } else {
                        val merged =
                            sanitizeLayers(
                                pendingLayerTransforms.fold(parsedLayers) { acc, fn -> fn(acc) },
                            )
                        pendingLayerTransforms.clear()
                        layersValue = merged
                        layersAuthoritative = true
                        publishLayersLocked(merged, ready = true)
                        if (merged != parsedLayers) {
                            mergedLayersToPersist = encodeLayers(merged)
                        }
                    }
                } else {
                    _layersReadyFlow.value = true
                }
                when (filtersMode) {
                    FiltersInit.NONE -> {
                        filtersValue = parsedFilters
                        filtersMode = FiltersInit.FULL
                        publishFiltersLocked(parsedFilters, ready = true)
                    }
                    FiltersInit.BROAD_ONLY -> {
                        val merged =
                            filtersValue.copy(
                                kinds = parsedFilters.kinds,
                                languageCourses = parsedFilters.languageCourses,
                            )
                        filtersValue = merged
                        filtersMode = FiltersInit.FULL
                        publishFiltersLocked(merged, ready = true)
                        if (merged != parsedFilters) {
                            mergedFiltersToPersist = encodeFilterFlags(merged) to encodeFilterKinds(merged)
                        }
                    }
                    FiltersInit.FULL -> {
                        _filtersReadyFlow.value = true
                    }
                }
                // A background reader can win the race with the queued warm-up.
                // Keep the merged values on the same writer, ahead of later edits
                // and any awaitPersisted barrier. Both pending paths queue warm-up.
                mergedLayersToPersist?.let { layers ->
                    writeQueue.addFirst { store.put(LAYERS, layers) }
                }
                mergedFiltersToPersist?.let { (flags, kinds) ->
                    writeQueue.addFirst {
                        store.put(FILTERS, flags)
                        store.put(KINDS, kinds)
                    }
                }
                diskLoaded = true
            }
        }
    }

    private companion object {
        const val LAYERS = "layers"
        const val FILTERS = "event_filters"
        const val KINDS = "event_kinds"

        fun parseLayers(saved: String?): CommunityLayers {
            if (saved == null) return CommunityLayers.FIRST
            if (saved.isEmpty()) return CommunityLayers(emptySet())
            return CommunityLayers(saved.split(',').filterTo(LinkedHashSet()) { it in KNOWN_GROUPS })
        }

        fun sanitizeLayers(layers: CommunityLayers): CommunityLayers {
            if (KNOWN_GROUPS.containsAll(layers.on)) return layers
            return CommunityLayers(layers.on.filterTo(LinkedHashSet()) { it in KNOWN_GROUPS })
        }

        fun encodeLayers(layers: CommunityLayers): String =
            layers.on.filter { it in KNOWN_GROUPS }.sorted().joinToString(",")

        fun parseFilters(savedFilters: String?, savedKinds: String?): EventFilters {
            val saved = savedFilters?.takeIf { it.isNotEmpty() }?.split(',')?.toSet().orEmpty()
            val kinds =
                savedKinds
                    ?.takeIf { it.isNotEmpty() }
                    ?.split(',')
                    ?.filterTo(LinkedHashSet()) { EventKind.of(it) != null }
                    .orEmpty()
            return EventFilters(
                newcomer = "newcomer" in saved,
                lowVision = "lowVision" in saved,
                freeFood = "freeFood" in saved,
                women = "women" in saved,
                adaptiveSport = "adaptiveSport" in saved,
                kinds = kinds,
                languageCourses = "languageCourses" in saved,
            )
        }

        fun sanitizeFilters(filters: EventFilters): EventFilters {
            if (filters.kinds.all { EventKind.of(it) != null }) return filters
            return filters.copy(kinds = filters.kinds.filterTo(LinkedHashSet()) { EventKind.of(it) != null })
        }

        fun encodeFilterFlags(filters: EventFilters): String = buildList {
            if (filters.newcomer) add("newcomer")
            if (filters.lowVision) add("lowVision")
            if (filters.freeFood) add("freeFood")
            if (filters.women) add("women")
            if (filters.adaptiveSport) add("adaptiveSport")
            if (filters.languageCourses) add("languageCourses")
        }
            .joinToString(",")

        fun encodeFilterKinds(filters: EventFilters): String =
            filters.kinds.filter { EventKind.of(it) != null }.sorted().joinToString(",")
    }
}
