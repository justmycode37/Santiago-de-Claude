package app.omniroute.santiago.map

import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.kante.RailWire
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
    @Volatile private var open: ((String) -> InputStream)? = null
    private var tracks: RailWire.Tracks? = null
    /** What was laid stays known, also while the survey is not here. */
    private var session: Long? = null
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
    fun place(rows: List<RailWire.Row>): JSONArray? {
        if (rows.isEmpty()) return null
        val got =
            using {
                RailWire.place(RailWire.Answer(id = it.id, platforms = it.platforms, rows = rows, session = it.session))
            } ?: return null
        Track.letGo(before = got.getInt("oldest"))
        return got.getJSONArray("rows")
    }

    /**
     * The same tracks for the rules of the vehicle somebody sits in. [linked]: the hops of one ride, one after another.
     * For a worker.
     */
    fun own(rides: List<OwnWire.Trip>, linked: Boolean): List<OwnWire.Hop>? = using {
        OwnWire.lay(
            OwnWire.Lay(
                id = it.id,
                linked = linked,
                platforms = it.platforms,
                rides = rides,
                session = it.session,
            ),
        )
    }

    private fun <T : Any> using(ask: (RailWire.Tracks) -> T?): T? {
        val tracks =
            synchronized(this) {
                val here = opened() ?: return null
                idle?.cancel()
                users++
                here
            }
        try {
            return ask(tracks)
        } finally {
            synchronized(this) {
                users--
                rest()
            }
        }
    }

    private fun opened(): RailWire.Tracks? {
        tracks?.let {
            return it
        }
        if (!isThere) return null
        val rails = read("rails") ?: return null
        val got =
            RailWire.load(
                RailWire.Files(
                    platforms = read("platform-tracks"),
                    rails = rails,
                    session = session,
                    speeds = read("rail-speeds"),
                ),
            )
        // (a file of this app that cannot be read now cannot be read later)
        if (got == null) open = null
        session = got?.session ?: session
        tracks = got
        return got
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
        val gone = tracks ?: return
        tracks = null
        for (id in listOfNotNull(gone.id, gone.platforms)) RailWire.release(id)
    }

    companion object {
        /** One for all maps: which platform track a train has is the same on each. */
        val app = RailWays()

        /** A piece of a ride as the shared fleet is told of it; null: it is laid on no tracks. */
        fun ridden(hop: OwnWire.Hop): JSONObject? {
            if (hop.way.survey == null) return null
            return OwnWire.ridden(hop)?.also { Track.letGo(before = it.getInt("oldest")) }
        }
    }
}
