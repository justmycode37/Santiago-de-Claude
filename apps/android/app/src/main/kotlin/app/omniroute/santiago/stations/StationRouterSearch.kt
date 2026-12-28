package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.stations.StationRouter.ClosureInfo
import app.omniroute.santiago.stations.StationRouter.End
import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.StationRouter.Prefs
import app.omniroute.santiago.stations.StationRouter.Relaxed
import app.omniroute.santiago.stations.StationRouter.SectorTime
import app.omniroute.santiago.stations.StationRouter.SectorTimes
import org.json.JSONArray
import org.json.JSONObject

private fun XY.json() = JSONArray().put(x).put(y)

private fun XYL.json() = JSONArray().put(x).put(y).put(level)

private fun Station3D.Closure.json() = JSONObject().put("from", from).put("until", until).put("note", note)

private fun <T> Iterable<T>.array(item: (T) -> Any) = JSONArray().also { a -> for (v in this) a.put(item(v)) }

/** The public parts of the model that kante-ways needs, once per station. */
private fun Station3D.Model.routing() =
    JSONObject()
        .put(
            "graph",
            JSONObject()
                .put("nodes", graph.nodes.array { it.json() })
                .put(
                    "edges",
                    graph.edges.array { e ->
                        JSONObject()
                            .put("a", e.a)
                            .put("b", e.b)
                            .put("kind", e.kind)
                            .put("len", e.len)
                            .put("oneway", e.oneway)
                            .put("outdoor", e.outdoor)
                            .put("incline", e.incline)
                            .put("wheelchair", e.wheelchair)
                            .put("name", e.name)
                            .put("closed", e.closed?.json())
                    },
                ),
        )
        .put("levels", levels.array { JSONObject().put("id", it.id).put("z", it.z) })
        .put(
            "areas",
            areas
                .filter { it.kind == Station3D.AreaKind.PLATFORM || it.closed != null }
                .array { a ->
                    JSONObject()
                        .put("level", a.level)
                        .put("kind", a.kind.name.lowercase())
                        .put("name", a.name)
                        .put("ring", a.ring.array { it.json() })
                        .put("holes", a.holes.array { ring -> ring.array { it.json() } })
                        .put("refs", JSONArray(a.refs))
                        .put("closed", a.closed?.json())
                },
        )
        .put(
            "connectors",
            connectors
                .filter { it.closed != null }
                .array { c ->
                    JSONObject()
                        .put("kind", c.kind)
                        .put("line", c.line.array { it.json() })
                        .put("xy", c.xy?.json())
                        .put("levels", JSONArray(c.levels))
                        .put("name", c.name)
                        .put("closed", c.closed?.json())
                },
        )
        .put(
            "stops",
            stops.array { s ->
                JSONObject()
                    .put("uic", s.uic)
                    .put("ref", s.ref)
                    .put("mode", s.mode)
                    .put("name", s.name)
                    .put("xy", s.xy.json())
                    .put("at", s.at?.json())
                    .put("level", s.level)
                    .put("node", s.node)
                    .put("nodes", JSONArray(s.nodes))
                    .put("closed", s.closed?.json())
            },
        )
        .put(
            "entrances",
            entrances.array { e ->
                JSONObject()
                    .put("name", e.name)
                    .put("node", e.node)
                    .put("xy", e.xy.json())
                    .put("level", e.level)
                    .put("closed", e.closed?.json())
            },
        )
        .put(
            "sectors",
            sectors.array { s ->
                JSONObject().put("name", s.name).put("ref", s.ref).put("node", s.node).put("xy", s.xy?.json())
            },
        )

private fun Endpoint.json(): JSONObject =
    when (this) {
        is Endpoint.Node -> JSONObject().put("node", index)
        is Endpoint.Entrance -> JSONObject().put("entrance", name)
        is Endpoint.Position -> JSONObject().put("xy", xy.json()).put("level", level)
        is Endpoint.Stop ->
            JSONObject()
                .put(
                    "stop",
                    JSONObject()
                        .put("uic", ref.uic)
                        .put("ref", ref.ref)
                        .put("sector", ref.sector)
                        .put("at", ref.at?.json()),
                )
                .put("xy", fallback?.json())
                .put("level", level)
    }

private fun JSONArray.point() = XYL(getDouble(0), getDouble(1), getDouble(2))

private fun <T> JSONArray.items(read: JSONArray.(Int) -> T) = List(length()) { read(it) }

private fun JSONObject.text(field: String) = if (isNull(field)) null else getString(field)

private fun JSONObject.index(field: String) = if (isNull(field)) null else getInt(field)

private fun JSONObject.end() =
    End(
        node = index("node"),
        edge = optInt("edge", -1),
        s = getDouble("s"),
        point = getJSONArray("point").point(),
        dist = getDouble("dist"),
        stop = index("stop"),
        entrance = index("entrance"),
        onPlatform = getBoolean("onPlatform"),
        at = getBoolean("at"),
        sectors = optJSONArray("sectors")?.items { getString(it) },
    )

internal data class Seg(
    val kind: String,
    val edge: Int,
    val len: Double,
    val hlen: Double,
    val time: Double,
    val dz: Double,
    val l0: Double,
    val l1: Double,
    val outdoor: Boolean,
    val warn: Boolean,
)

internal class Walked(r: JSONObject) {
    val pts = r.getJSONArray("pts").items { getJSONArray(it).point() }
    val segs =
        r.getJSONArray("segs").items {
            with(getJSONObject(it)) {
                Seg(
                    getString("kind"),
                    getInt("edge"),
                    getDouble("len"),
                    getDouble("hlen"),
                    getDouble("time"),
                    getDouble("dz"),
                    getDouble("l0"),
                    getDouble("l1"),
                    getBoolean("outdoor"),
                    getBoolean("warn"),
                )
            }
        }
    val nodes = r.getJSONArray("nodes").items { getInt(it) }
    val seconds = r.getInt("seconds")
    val length = r.getInt("length")
    val used = r.getInt("used")
    val srcCand: End? = r.getJSONObject("srcCand").end()
    val dstCand: End? = r.getJSONObject("dstCand").end()
    val incomplete = r.getBoolean("incomplete")
    val through = r.getBoolean("through")
    val blocked = r.getBoolean("blocked")
    val closures =
        r.getJSONArray("closures").items {
            with(getJSONObject(it)) {
                ClosureInfo(
                    getString("what"),
                    text("kind"),
                    text("name"),
                    text("ref"),
                    text("mode"),
                    text("note"),
                    text("from"),
                    text("until"),
                )
            }
        }
    val relaxed =
        r.getJSONArray("relaxed").items {
            when (getString(it)) {
                "wheelchair" -> Relaxed.WHEELCHAIR
                "stepFree" -> Relaxed.STEP_FREE
                else -> Relaxed.NO_ESCALATORS
            }
        }
}

internal class StationRules(private val model: Station3D.Model) {
    private var id: Long? = null

    @Synchronized
    fun load(): List<List<Int>> {
        val loaded =
            Rules.ask("ways", JSONObject().put("load", model.routing())) as? JSONObject
                ?: return model.stops.map { emptyList() }
        id = loaded.getLong("id")
        return loaded.getJSONArray("stopNodes").items { getJSONArray(it).items { getInt(it) } }
    }

    @Synchronized
    private fun ask(what: String, from: Endpoint, to: Endpoint?, p: Prefs): JSONObject? {
        if (id == null) load()
        val prefs =
            JSONObject()
                .put("day", Station3D.Closure.validDay(p.day) ?: StationRouter.today())
                .put("stepFree", p.stepFree)
                .put("wheelchair", p.wheelchair)
                .put("fewerStairs", p.fewerStairs)
                .put("noEscalators", p.noEscalators)
                .put("walkKmh", p.walkKmh.takeIf { it.isFinite() })
        val q = JSONObject().put("what", what).put("from", from.json()).put("to", to?.json()).put("prefs", prefs)
        fun run(): JSONObject? {
            val key = id ?: return null
            return Rules.ask("ways", JSONObject().put("ask", q.put("id", key))) as? JSONObject
        }
        val first = run() ?: return null
        if (!first.optBoolean("expired")) return first
        load()
        return run()
    }

    fun route(from: Endpoint, to: Endpoint, p: Prefs) = ask("route", from, to, p)?.optJSONObject("route")?.let(::Walked)

    fun snap(xy: XY, level: Double?, day: String) =
        ask("resolve", Endpoint.Position(xy, level), null, Prefs(day = day))
            ?.getJSONArray("ends")
            ?.optJSONObject(0)
            ?.end()
            ?.takeIf { it.edge >= 0 }

    fun sectors(from: Endpoint, to: Endpoint, p: Prefs): SectorTimes? {
        val times = ask("sectors", from, to, p)?.optJSONObject("times") ?: return null
        val list =
            times.getJSONArray("sectors").items {
                with(getJSONObject(it)) {
                    SectorTime(getString("name"), getInt("seconds"), getInt("length"), text("via"), optBoolean("warn"))
                }
            }
        return SectorTimes(times.getString("best"), list, times.getInt("spreadSeconds"))
    }
}
