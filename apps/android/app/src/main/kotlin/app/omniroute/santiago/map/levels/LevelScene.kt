package app.omniroute.santiago.map.levels

import android.content.Context
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.Platforms
import app.omniroute.santiago.map.usable
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.stations.coordinates
import app.omniroute.santiago.stations.drawn
import app.omniroute.santiago.stations.pair
import kante.v1.Coord
import kante.v1.Mode
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/** One floor of a station that can be chosen, as the shared rules make it. Heights are metres over level 0. */
internal class LevelFloor(
    val id: Double,
    val z: Double,
    /** "−1", the number on its signs. */
    val tag: String,
    val name: LevelName,
    /** What one looks into. */
    val field: LevelField,
    val signs: List<LevelSign>,
    /** The middles of squares, [LevelLayer.COVER_M] long, that lie in the outline. */
    val cover: List<XY>,
    /** The outer lines of what one looks into. */
    val outline: List<List<XY>>,
) {
    val underground: Boolean
        get() = id < 0.0
}

/** A station whose levels can be looked at. Made once, on the phone, from its files. */
internal class LevelScene(
    val key: String,
    val name: String,
    val model: Station3D.Model,
    /** The lowest first. */
    val floors: List<LevelFloor>,
    val sight: LevelSight,
    /** Where which platform is, and what else stops there, as the rules want it back. */
    private val standing: String,
) {
    val uics: Set<String> = model.uics.filter { it.isNotBlank() }.toSet()

    fun floor(id: Double): LevelFloor? = floors.firstOrNull { it.id == id }

    /** Metres from the box round its floors (0: over it). */
    fun distanceM(lat: Double, lon: Double): Double {
        val p = model.toLocal(lat, lon)
        val f = floors.first().field
        val dx = max(0.0, max(f.x0 - p.x, p.x - f.x0 - f.widthM))
        val dy = max(0.0, max(f.y0 - p.y, p.y - f.y0 - f.heightM))
        return hypot(dx, dy)
    }

    /** Whether a place is in the station: on or beside one of its levels. */
    fun holds(p: XY): Boolean = floors.any { it.field.contains(p.x, p.y) }

    fun holds(at: Coord): Boolean = at.usable() && holds(model.toLocal(at.lat, at.lon))

    /** The level a ride is boarded at; null: a train's that nobody knows. [walk]: the level the walk to it ends on. */
    fun boarding(mode: Mode, platform: String, at: Coord, walk: Double?): Double? {
        val question =
            JSONObject()
                .put("standing", standing)
                .put("mode", wordOf(mode))
                .put("platform", platform)
                .put("at", model.toLocal(at.lat, at.lon).pair())
                .put("walk", walk)
        return (LevelRules.ask("board", question) as? Number)?.toDouble()
    }

    /**
     * A walk's part in the station, for the rules; null: it has none there. [levels]: at each place of [line], by the
     * numbers on the signs.
     */
    fun walk(line: List<XY>, levels: List<Double?>): JSONObject? {
        val part =
            JSONObject().put("line", line.coordinates()).put("levels", JSONArray(levels.map { it ?: JSONObject.NULL }))
        val question =
            JSONObject()
                .put("key", key)
                .put("station", model.rules.id)
                .put("scale", METRES)
                .put("parts", JSONArray().put(part))
                .put("inside", JSONArray(line.map(::holds)))
        return LevelRules.ask("walk", question) as? JSONObject
    }

    companion object {
        /** All is in the model's own metres: what draws it knows how long they are on the map. */
        private val METRES = JSONArray(listOf(1, 1))

        /** The modes as the stations' models have them. */
        private fun wordOf(mode: Mode): String? =
            when (mode) {
                Mode.MODE_RAIL,
                Mode.MODE_METRO,
                Mode.MODE_RACK,
                Mode.MODE_FUNICULAR -> "train"
                Mode.MODE_TRAM -> "tram"
                Mode.MODE_BUS -> "bus"
                Mode.MODE_BOAT -> "boat"
                Mode.MODE_CABLEWAY -> "cable"
                else -> null
            }

        /**
         * Null: a station without levels to choose from. [check]
         * is asked between the floors: it throws when nobody waits for the scene any more.
         */
        fun build(
            model: Station3D.Model,
            solid: StationSolid,
            lowMemory: Boolean = false,
            check: () -> Unit = {},
        ): LevelScene? {
            val question =
                JSONObject()
                    .put("station", model.drawn())
                    .put("scale", METRES)
                    .put("cell", if (lowMemory) 2 else 1)
                    .put("flat", true)
            val answer = LevelRules.request("scene", question)
            val head = answer.result as? JSONObject ?: return null
            // (one after the other, as they are packed)
            val data = answer.bytes
            fun skip(bytes: Int) = data.position(data.position() + bytes)
            val vertices = head.getInt("vertices")
            val indices = head.getInt("indices")
            skip(vertices + 4 * indices + 16 * head.getInt("ringed"))
            skip(4 * (2 * LAND_PLACES * head.getInt("ringed") + 3 * (head.getInt("tracks") + head.getInt("doors"))))
            val masks = ByteArray(head.getInt("masks")).also(data::get)

            val grid = head.getJSONObject("grid")
            val cell = grid.getDouble("cell")
            val nx = grid.getInt("width")
            val ny = grid.getInt("height")
            val low = grid.getJSONArray("low").xy()
            fun mask(n: Int) = masks.copyOfRange(n * nx * ny, (n + 1) * nx * ny)

            val signs = head.getJSONArray("signs").objects().groupBy({ it.getInt("floor") }, ::signOf)
            val floors =
                head.getJSONArray("floors").objects().mapIndexed { n, f ->
                    check()
                    val id = f.getDouble("id")
                    val field = LevelField(low.x - cell / 2, low.y - cell / 2, cell, nx, ny, mask(f.getInt("field")))
                    val plan = f.getJSONObject("plan")
                    val name = f.getJSONObject("name")
                    LevelFloor(
                        id = id,
                        z = f.getDouble("z"),
                        tag = f.getString("tag"),
                        name = LevelName(name.getString("kind"), name.getString("text")),
                        field = field,
                        signs = signs[n].orEmpty(),
                        cover = f.getJSONArray("cover").lists().map { it.xy() },
                        outline =
                            plan.getJSONArray("ground").lists().map { all ->
                                all.getJSONArray(0).lists().map { it.xy() }
                            },
                    )
                }
            check()
            return LevelScene(
                key = model.key,
                name = model.name.ifBlank { solid.name },
                model = model,
                floors = floors,
                sight = LevelSight(head.getString("sight"), floors.map { it.field.bytes }),
                standing = head.getString("standing"),
            )
        }

        private fun signOf(s: JSONObject) =
            LevelSign(
                kind = s.getString("kind"),
                text = s.getString("text"),
                xy = s.getJSONArray("xy").xy(),
                stop = s.optString("stop").ifEmpty { null },
                fromZoom = s.getDouble("from"),
                toZoom = if (s.has("to")) s.getDouble("to") else null,
            )

    }
}

/**
 * Which stations have levels to look at, and the scenes of the last ones: at most 2 (1 on phones with little memory),
 * none when memory is short.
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

    /** What the shared rules say of the station the map is at. */
    class Near(
        /** The one the map is over is to be made ready. */
        val asks: Boolean,
        /** The one whose levels can be chosen goes on to be there. */
        val stays: Boolean,
        /** The other one takes its place. */
        val comes: Boolean,
    )

    fun near(standing: LevelScene?, other: LevelScene?, center: Coord, zoom: Double): Near {
        val question =
            JSONObject()
                .put("zoom", zoom)
                .put("standing", standing?.distanceM(center.lat, center.lon))
                .put("other", other?.takeIf { it.key != standing?.key }?.distanceM(center.lat, center.lon))
        val answer = LevelRules.ask("near", question) as? JSONObject ?: return Near(false, false, false)
        return Near(answer.getBoolean("asks"), answer.getBoolean("stays"), answer.getBoolean("comes"))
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
        private const val RETRY_MS = 30_000L
        private const val CANDIDATE_RADIUS_M = 450.0
    }
}

/** At each point of a ring its cut asks for the land at so many places. */
private const val LAND_PLACES = 3

internal fun JSONArray.xy() = XY(getDouble(0), getDouble(1))

internal fun JSONArray.objects() = List(length()) { getJSONObject(it) }

internal fun JSONArray.lists() = List(length()) { getJSONArray(it) }
