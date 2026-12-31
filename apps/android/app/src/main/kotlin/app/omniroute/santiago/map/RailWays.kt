package app.omniroute.santiago.map

import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.io.IOException
import java.io.InputStream
import java.util.Base64
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

/**
 * The surveyed railway tracks. Which of them a vehicle runs on, over which points it comes to its platform and what is
 * remembered of that are for the shared rules to say (engine/rust/crates/rules, railway/placement.rs). This reads the
 * files that come with the app, and lets go of them after [idleMs] without a question: they take some 12 MB. Where they
 * are missing everything goes on the ways the engine sent.
 */
internal class RailWays(
    private val idleMs: Long = 90_000L,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
) {
    private class Survey(val id: Int, val platforms: Int?, val speeds: Int?)

    @Volatile private var open: ((String) -> InputStream)? = null
    private var survey: Survey? = null
    /** What was laid stays known, also while the survey is not here. */
    private var session: Int? = null
    private var users = 0
    private var idle: Job? = null

    /** [open]: the app's own files. */
    fun learn(open: (String) -> InputStream) {
        this.open = open
    }

    /** There may be tracks: worth asking on a thread that may wait. */
    val isThere: Boolean
        get() = open != null && Rules.isThere

    /**
     * For each of [rows] (`VehicleMotion.sent`) its ways as the shared fleet takes them, or null in its place; null for
     * all without a survey. For a worker: the first time it reads the survey.
     */
    fun place(rows: List<JSONObject>): JSONArray? {
        if (rows.isEmpty()) return null
        val got = ask("place") { it.put("rows", JSONArray(rows)) } as? JSONObject ?: return null
        Track.letGo(before = got.getInt("oldest"))
        return got.getJSONArray("rows")
    }

    /**
     * The same tracks for the rules of the vehicle somebody sits in. [linked]: the hops of one ride, one after another.
     * For a worker.
     */
    fun own(rides: List<Pair<String, OwnWire.Hop>>, linked: Boolean): List<OwnWire.Hop>? {
        val input = JSONArray(rides.map { (id, hop) -> JSONArray().put(id).put(hop.write()) })
        val got = ask("own") { it.put("rides", input).put("linked", linked) } as? JSONArray ?: return null
        return List(got.length()) { OwnWire.Hop.read(got.getJSONObject(it)) }
    }

    private fun ask(what: String, fill: (JSONObject) -> JSONObject): Any? {
        val question =
            synchronized(this) {
                val tracks = opened() ?: return null
                idle?.cancel()
                users++
                JSONObject()
                    .put("id", tracks.id)
                    .put("session", session)
                    .put("platforms", tracks.platforms)
                    .put("speeds", tracks.speeds)
            }
        try {
            return rule(what, fill(question))
        } finally {
            synchronized(this) {
                users--
                rest()
            }
        }
    }

    private fun opened(): Survey? {
        survey?.let {
            return it
        }
        if (!isThere) return null
        val rails = read("rails") ?: return null
        val graph = rule("open", JSONObject().put("files", JSONArray().put(rails)).put("ids", false)) as? JSONObject
        if (graph == null) {
            // (a file of this app that cannot be read now cannot be read later)
            open = null
            return null
        }
        session = session ?: (rule("session", JSONObject()) as? Number)?.toInt() ?: return null
        val platforms =
            read("platform-tracks")?.let {
                val table =
                    JSONObject()
                        .put("file", it)
                        .put("points", graph.getInt("points"))
                        .put("lines", graph.getInt("count"))
                (rule("platforms", table) as? Number)?.toInt()
            }
        // How fast trains may go on them: without it they run as on most lines.
        val speeds =
            read("rail-speeds")?.let {
                (rule("speeds", JSONObject().put("file", it).put("points", graph.getInt("points"))) as? Number)?.toInt()
            }
        return Survey(graph.getInt("id"), platforms, speeds).also { survey = it }
    }

    private fun read(name: String): String? =
        try {
            open?.invoke("rails/$name.bin")?.use { Base64.getEncoder().encodeToString(it.readBytes()) }
        } catch (_: IOException) {
            null
        }

    private fun rest() {
        idle?.cancel()
        idle = scope.launch {
            delay(idleMs)
            release()
        }
    }

    /** It is read again when it is needed. */
    @Synchronized
    fun release() {
        if (users > 0) return
        val gone = survey ?: return
        survey = null
        for (id in listOfNotNull(gone.id, gone.platforms, gone.speeds)) rule("release", id)
    }

    companion object {
        /** One for all maps: which platform track a train has is the same on each. */
        val app = RailWays()

        private fun rule(what: String, input: Any): Any? = Rules.ask(RuleName.RAILWAY, JSONObject().put(what, input))

        /** A piece of a ride as the shared fleet is told of it; null: it is laid on no tracks. */
        fun ridden(hop: OwnWire.Hop): JSONObject? {
            if (hop.way.survey == null) return null
            return (rule("ridden", hop.write()) as? JSONObject)?.also { Track.letGo(before = it.getInt("oldest")) }
        }
    }
}
