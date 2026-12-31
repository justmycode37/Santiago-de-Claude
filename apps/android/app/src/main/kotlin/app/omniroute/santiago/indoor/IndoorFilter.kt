package app.omniroute.santiago.indoor

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.io.Closeable
import kotlin.random.Random
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * A Rust filter for one station. It takes only sensor events in metres and monotonic seconds. The caller owns the
 * session until [close]. Missing or closed sessions have no position.
 */
class IndoorFilter(
    private val model: IndoorModel,
    opts: Options = Options(),
    seed: Int = Random.nextInt(),
) : Closeable {
    /** Tests can reduce the population. Production uses the shared defaults. */
    data class Options(val particles: Int? = null)

    /** A place something seen can be. li null: any floor. */
    data class Candidate(
        val x: Double,
        val y: Double,
        val li: Int?,
        val sigma: Double = 10.0,
        val w: Double = 1.0,
        val label: String = "",
    )

    /** What the last evidence did, for a read-out. */
    data class Evidence(
        val baro: String? = null,
        val signCandidates: Int? = null,
        val signStrength: Double? = null,
        val recovered: Int? = null,
        val relocalised: String? = null,
        val reset: String? = null,
    )

    sealed interface Estimate {
        val confident: Boolean
    }

    data object Unknown : Estimate {
        override val confident = false
    }

    data class Tracking(
        /** On the most likely floor, snapped to the walking network (model metres). */
        val x: Double,
        val y: Double,
        val lat: Double,
        val lng: Double,
        /** Index of the floor, its level in the model, and how likely. */
        val li: Int,
        val level: Double,
        val levelProb: Double,
        /** Level id → probability (floors under 0.5 % left out). */
        val levelProbs: Map<Double, Double>,
        /** Spread of the particles on that floor (m). */
        val sigma: Double,
        /** One floor clearly wins (> 0.8) and the spread is small (< 15 m). */
        override val confident: Boolean,
        val z: Double,
        val t: Double?,
        val evidence: Evidence,
    ) : Estimate

    private var id: Long? = open(opts, seed)

    private fun open(opts: Options, seed: Int): Long? {
        val options = JSONObject().put("seed", seed).put("particles", opts.particles)
        val open = JSONObject().put("station", model.station ?: return null).put("day", model.day)
        val query = JSONObject().put("open", open.put("options", options))
        return (Rules.ask(RuleName.INDOOR, query) as? Number)?.toLong()
    }

    private var last: Estimate = Unknown
    val initialised: Boolean
        get() = last is Tracking

    val available: Boolean
        get() = id != null

    @Synchronized
    override fun close() {
        val current = id ?: return
        id = null
        last = Unknown
        Rules.ask(RuleName.INDOOR, JSONObject().put("close", current))
    }

    private fun decode(a: JSONObject): Estimate {
        if (a.getString("state") != "tracking") return Unknown
        val x = a.getDouble("x")
        val y = a.getDouble("y")
        val (lat, lng) = model.toLatLng(x, y)
        val levels = a.getJSONObject("levelProbs")
        val evidence = a.getJSONObject("evidence")
        val sign = evidence.optJSONObject("sign")
        return Tracking(
            x,
            y,
            lat,
            lng,
            a.getInt("li"),
            a.getDouble("level"),
            a.getDouble("levelProb"),
            levels.keys().asSequence().associate { it.toDouble() to levels.getDouble(it) },
            a.getDouble("sigma"),
            a.getBoolean("confident"),
            a.getDouble("z"),
            (a.opt("t") as? Number)?.toDouble(),
            Evidence(
                baro = evidence.opt("baro") as? String,
                signCandidates = sign?.getInt("candidates"),
                signStrength = sign?.getDouble("strength"),
                recovered = (evidence.opt("recovered") as? Number)?.toInt(),
                relocalised = evidence.opt("relocalised") as? String,
                reset = evidence.opt("reset") as? String,
            ),
        )
    }

    /** Each event already returns the new estimate. Redrawing needs no second trip through the bridge. */
    fun estimate(): Estimate = last

    @Synchronized
    private fun event(kind: String, at: Double?, fields: JSONObject.() -> Unit = {}): Estimate {
        val current = id ?: return Unknown
        val input =
            try {
                JSONObject().put("id", current).put("kind", kind).put("t", at).apply(fields)
            } catch (_: JSONException) {
                // The sensor can provide a non-finite sample.
                last = Unknown
                return Unknown
            }
        val result = Rules.ask(RuleName.INDOOR, JSONObject().put("event", input)) as JSONObject?
        last = result?.let(::decode) ?: Unknown
        return last
    }

    fun step(
        at: Double,
        length: Double? = null,
        heading: Double? = null,
        headingSigma: Double? = null,
        stairs: Boolean? = null,
    ): Estimate =
        event("step", at) {
            put("length", length)
            put("heading", heading?.takeIf { it.isFinite() })
            put("headingSigma", headingSigma)
            put("stairs", stairs)
        }

    fun tick(at: Double): Estimate = event("tick", at)

    fun pressure(at: Double, hPa: Double? = null, zMetres: Double? = null): Estimate =
        event("pressure", at) {
            put("hPa", hPa)
            put("z", zMetres)
        }

    fun gps(at: Double, lat: Double, lng: Double, accuracy: Double? = null): Estimate =
        event("gps", at) {
            val xy = model.fromLatLng(lat, lng)
            put("x", xy.x)
            put("y", xy.y)
            put("acc", accuracy)
        }

    fun landmark(at: Double, candidates: List<Candidate>, strength: Double? = null): Estimate =
        event("landmark", at) {
            val places = JSONArray()
            for (c in candidates) {
                places.put(JSONObject().put("x", c.x).put("y", c.y).put("li", c.li).put("sigma", c.sigma).put("w", c.w))
            }
            put("candidates", places)
            put("strength", strength)
        }

    /** [along]: anywhere on the platform that place is on. */
    fun prior(level: Double?, x: Double?, y: Double?, r: Double = 40.0, along: Boolean = false): Estimate =
        event("prior", null) {
            put("level", level)
            put("x", x)
            put("y", y)
            put("r", r)
            put("along", along)
        }

    fun gap(at: Double, dt: Double): Estimate = event("gap", at) { put("dt", dt) }
}
