package app.omniroute.santiago.sports

import android.content.Context
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/** Where the area files are read from: a path such as `ski/areas.json`, relative to the web app's folder. */
internal fun interface SportsSource {
    suspend fun read(path: String): String?
}

/**
 * The area files packed into the app, exactly as the release web build writes them: `assets/public/ski/…` and
 * `assets/public/mtb/…` (the other folders are tried as the station models do).
 */
internal class AssetSource(context: Context, private val dirs: List<String> = listOf("public", "www", "")) :
    SportsSource {
    private val assets = context.applicationContext.assets

    override suspend fun read(path: String): String? =
        withContext(Dispatchers.IO) {
            for (dir in dirs) {
                try {
                    return@withContext assets.open(if (dir.isEmpty()) path else "$dir/$path").use {
                        it.readBytes().toString(Charsets.UTF_8)
                    }
                } catch (_: IOException) {}
            }
            null
        }
}

/**
 * The areas of both data sets, read and parsed off the main thread, the last few kept. A file that is missing or is not
 * as the build writes it is null, never a guess.
 */
internal class SportsRepository(private val source: SportsSource, private val keep: Int = 6) {
    private val lists = HashMap<Sport, List<AreaInfo>>()
    private val areas = LinkedHashMap<String, Area>(8, .75f, true)
    private var links: Map<String, List<String>>? = null
    private var maps: Map<String, List<PisteMap>>? = null
    private val lock = Mutex()

    suspend fun index(sport: Sport): List<AreaInfo>? = lock.withLock {
        lists[sport]?.let {
            return@withLock it
        }
        val text = source.read("${sport.folder}/areas.json") ?: return@withLock null
        val list = withContext(Dispatchers.Default) { parseAreaList(text) }
        if (list.isEmpty()) null else list.also { lists[sport] = it }
    }

    fun cached(sport: Sport, id: String): Area? = synchronized(areas) { areas["${sport.folder}/$id"] }

    /** Everything loaded so far for a sport, by id (for choosing between areas whose boxes overlap). */
    fun loaded(sport: Sport): Map<String, Area> =
        synchronized(areas) {
            areas.filter { it.key.startsWith(sport.folder + "/") }.mapKeys { it.key.substringAfter('/') }
        }

    suspend fun area(sport: Sport, id: String): Area? {
        cached(sport, id)?.let {
            return it
        }
        return lock.withLock {
            cached(sport, id)?.let {
                return@withLock it
            }
            val text = source.read("${sport.folder}/$id.json") ?: return@withLock null
            val area = withContext(Dispatchers.Default) { parseArea(sport, text) } ?: return@withLock null
            synchronized(areas) {
                areas["${sport.folder}/$id"] = area
                while (areas.size > keep) areas.remove(areas.keys.first())
            }
            area
        }
    }

    /** Drops parsed ski/MTB area graphs when backgrounded (indices remain tiny). */
    fun clearAreas() {
        synchronized(areas) { areas.clear() }
    }

    /** The addresses of the lift companies' own piste maps, by area id (ski only). */
    suspend fun pisteMaps(): Map<String, List<String>> = lock.withLock {
        links
            ?: run {
                val text = source.read("ski/maps.json")
                (text?.let { withContext(Dispatchers.Default) { parsePisteMapLinks(it) } } ?: emptyMap()).also {
                    links = it
                }
            }
    }

    /** The operators' piste maps in full (pictures, sizes, control points), by area id (ski only). */
    suspend fun pisteMapEntries(): Map<String, List<PisteMap>> = lock.withLock {
        maps
            ?: run {
                val text = source.read("ski/maps.json")
                (text?.let { withContext(Dispatchers.Default) { parsePisteMaps(it) } } ?: emptyMap()).also { maps = it }
            }
    }

    companion object {
        @Volatile private var shared: SportsRepository? = null

        fun of(context: Context): SportsRepository =
            shared
                ?: synchronized(this) {
                    shared ?: SportsRepository(AssetSource(context)).also { shared = it }
                }

        fun trimMemory() {
            shared?.clearAreas()
        }
    }
}
