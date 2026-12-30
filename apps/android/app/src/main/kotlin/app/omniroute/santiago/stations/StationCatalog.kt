package app.omniroute.santiago.stations

import android.content.Context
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

/**
 * The station models packed into the app: `assets/public/stations3d/` (index.js, solid-index.js, <key>.js,
 * <key>.solid.js).
 */
object StationCatalog {
    /** Asset folders tried in order. */
    var assetDirs: List<String> = listOf("public/stations3d", "stations3d", "www/stations3d")

    /** stop id → model key, and the keys that have a 3D companion. */
    class Index(val byUic: Map<String, String>, val solidKeys: Set<String>) {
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
            val candidates = StationIdentity.model(s)?.getJSONArray("keys") ?: return null
            return (0 until candidates.length()).map { candidates.getString(it) }.firstOrNull { it in keys }
        }
    }

    fun uicOf(stationId: String): String? = StationIdentity.uic(stationId)

    fun fold(s: String): String = StationIdentity.model(s)?.getString("folded") ?: s

    @Volatile private var index: Index? = null
    private val indexLock = Mutex()

    suspend fun index(context: Context): Index {
        index?.let {
            return it
        }
        return indexLock.withLock {
            index
                ?: withContext(Dispatchers.IO) {
                        val byUic =
                            (readScript(context, "index.js")?.let { StationScript.parse(it) }.obj() ?: emptyMap())
                                .mapNotNull { (k, v) -> (v as? String)?.let { k to it } }
                                .toMap()
                        val solid =
                            (readScript(context, "solid-index.js")?.let { StationScript.parse(it) }.obj() ?: emptyMap())
                                .keys
                        Index(byUic, solid)
                    }
                    .also { index = it }
        }
    }

    /** Parses index scripts that are already in memory (tests, other loaders). */
    fun indexOf(indexJs: String, solidIndexJs: String): Index {
        val byUic =
            StationScript.parse(indexJs)
                .obj()
                .orEmpty()
                .mapNotNull { (k, v) -> (v as? String)?.let { k to it } }
                .toMap()
        return Index(byUic, StationScript.parse(solidIndexJs).obj().orEmpty().keys)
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

    class Loaded(val model: Station3D.Model, val solid: StationSolid) {
        /** Prepare the floors only on the first visible walk, on the routing worker. */
        internal val walking by lazy {
            if (solid.key == model.key && solid.slabs.isNotEmpty()) StationRouter.build(model, solid)
            else StationRouter.prepare(model)
        }
    }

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
                val m = readScript(context, "$key.js") ?: throw StationScript.Failure("There is no 3D model of $key.")
                val s =
                    readScript(context, "$key.solid.js") ?: throw StationScript.Failure("There is no 3D model of $key.")
                val model = Station3D.parseModel(StationScript.parse(m))
                val solid = StationSolid.parse(StationScript.parse(s))
                if (model.key != key || solid.key != key) throw StationScript.Failure("not a station file")
                Loaded(model, solid)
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
