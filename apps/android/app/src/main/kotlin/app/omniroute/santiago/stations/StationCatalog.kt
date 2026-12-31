package app.omniroute.santiago.stations

import android.content.Context
import app.omniroute.santiago.kante.IdentityWire
import app.omniroute.santiago.kante.StationIdentity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * The station model key for a station id: a model key ("bern"), a UIC number ("8507000"), the engine's station id
 * ("st:Parentch:1:sloid:7000", "ch:1:sloid:7000:3:7") or a station's name ("Zürich HB"). Null when the station has no
 * model with both a walking graph and a 3D companion in the app's assets.
 */
suspend fun stationKey(context: Context, stationId: String): String? = StationCatalog.index(context).key(stationId)

/** The key of a railway station's layout ("rail-8500016"), for the 3D view of a station without a model. */
suspend fun layoutKey(context: Context, stationId: String): String? = StationCatalog.index(context).layout(stationId)

/**
 * The station models packed into the app: `assets/public/stations3d/` (index.js, solid-index.js, <key>.js,
 * <key>.solid.js), and the layouts of the other railway stations (`layouts-…/<uic>.json`): platforms, tracks and stairs
 * as mapped, with no ways to walk.
 */
object StationCatalog {
    /** Asset folders tried in order. */
    var assetDirs: List<String> = listOf("public/stations3d", "stations3d", "www/stations3d")

    private const val RAIL = "rail-"

    /**
     * stop id → model key, the keys that have a 3D companion, and the stations with a layout and the folder of these.
     */
    class Index(
        val byUic: Map<String, String>,
        val solidKeys: Set<String>,
        private val layouts: Set<String> = emptySet(),
        internal val folder: String = "",
    ) {
        /** Keys with both files. */
        val keys: Set<String> = byUic.values.toSet().intersect(solidKeys)

        fun key(stationId: String): String? {
            val s = stationId.trim()
            if (s in keys) return s
            uicOf(s)?.let { u ->
                byUic[u]
                    ?.takeIf { it in keys }
                    ?.let {
                        return it
                    }
            }
            return IdentityWire.model(s)?.keys?.firstOrNull { it in keys }
        }

        fun layout(stationId: String): String? = uicOf(stationId.trim())?.takeIf { it in layouts }?.let { RAIL + it }
    }

    fun uicOf(stationId: String): String? = StationIdentity.uic(stationId.removePrefix(RAIL))

    fun fold(s: String): String = IdentityWire.model(s)?.folded ?: s

    @Volatile private var index: Index? = null
    private val indexLock = Mutex()

    suspend fun index(context: Context): Index {
        index?.let {
            return it
        }
        return indexLock.withLock {
            index
                ?: withContext(Dispatchers.IO) {
                        val models = readScript(context, "index.js")
                        val solids = readScript(context, "solid-index.js")
                        if (models == null || solids == null) Index(emptyMap(), emptySet())
                        else indexOf(models, solids, layouts(context))
                    }
                    .also { index = it }
        }
    }

    /** Parses index scripts that are already in memory (tests, other loaders). */
    fun indexOf(indexJs: String, solidIndexJs: String, layouts: Pair<String, Set<String>> = "" to emptySet()): Index {
        val models = StationScript.payload(indexJs)
        val solids = StationScript.payload(solidIndexJs)
        return Index(
            models.keys().asSequence().associateWith { models.getString(it) },
            solids.keys().asSequence().toSet(),
            layouts.second,
            layouts.first,
        )
    }

    /** The folder with the layouts, and whose they are. */
    private fun layouts(context: Context): Pair<String, Set<String>> {
        for (dir in assetDirs) {
            val folder = context.assets.list(dir)?.firstOrNull { it.startsWith("layouts-") } ?: continue
            val files = context.assets.list("$dir/$folder").orEmpty()
            return folder to files.mapTo(HashSet()) { it.removeSuffix(".json") }
        }
        return "" to emptySet()
    }

    private fun readScript(context: Context, name: String): String? {
        for (dir in assetDirs) {
            try {
                return context.assets.open("$dir/$name").use { it.readBytes().toString(Charsets.UTF_8) }
            } catch (_: java.io.IOException) {}
        }
        return null
    }

    // MARK: Models

    class Loaded(val model: Station3D.Model, val solid: StationSolid)

    private val cache = LinkedHashMap<String, Loaded>()
    private val loadLock = Mutex()

    /** The walking model and 3D companion of a station key, parsed off the main thread; the last three are kept. */
    suspend fun load(context: Context, key: String): Loaded = loadLock.withLock {
        synchronized(cache) { cache[key] }
            ?.let {
                return@withLock it
            }
        val loaded =
            withContext(Dispatchers.Default) {
                fun read(name: String) =
                    readScript(context, name) ?: throw StationScript.Failure("There is no 3D model of $key.")
                if (key.startsWith(RAIL)) {
                    val uic = key.removePrefix(RAIL)
                    return@withContext StationScript.layout(read("${index(context).folder}/$uic.json"), uic)
                }
                val s = read("$key.solid.js")
                Loaded(StationScript.model(read("$key.js"), key, s), StationScript.solid(s, key))
            }
        synchronized(cache) {
            cache[key] = loaded
            while (cache.size > 3) cache.remove(cache.keys.first())
        }
        loaded
    }

    /** Releases parsed 3D station geometry caches when backgrounded. */
    fun clearModels() {
        synchronized(cache) { cache.clear() }
    }
}
