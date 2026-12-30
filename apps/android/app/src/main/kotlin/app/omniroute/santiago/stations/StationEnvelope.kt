package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

/** Rust produces CCW triangle vertices and oriented edges in station metres. */
internal class StationFace(json: JSONObject) {
    private fun JSONObject.packed(name: String) =
        getJSONArray(name).let { a -> FloatArray(a.length()) { a.getDouble(it).toFloat() } }

    val triangles = json.packed("triangles")
    private val sides = json.packed("sides")

    fun walls(build: (List<XY>) -> Unit) {
        fun point(i: Int) = XY(sides[i].toDouble(), sides[i + 1].toDouble())
        for (i in sides.indices step 4) build(listOf(point(i), point(i + 2)))
    }
}

internal class StationStorey(json: JSONObject) {
    val id = Station3D.normZero(json.getDouble("id"))
    val over = if (json.isNull("over")) null else json.getDouble("over")
    val height = json.getDouble("height")
    val thickness = json.getDouble("thickness")

    private fun JSONArray.line() = List(length()) { i -> getJSONArray(i).let { XY(it.getDouble(0), it.getDouble(1)) } }

    private fun JSONArray.lines() = List(length()) { i -> getJSONArray(i).line() }

    val walls = json.getJSONArray("walls").lines()

    private fun <T> JSONObject.items(name: String, read: (JSONObject) -> T) =
        getJSONArray(name).let { a -> List(a.length()) { read(a.getJSONObject(it)) } }

    val shops = json.items("shops") { it.getInt("i") to it.getJSONArray("lines").lines() }
    val fronts = json.items("fronts") { it.getInt("i") to it.getJSONArray("line").line() }
    val floors = json.items("floors", ::StationFace)
    val overview = json.items("overview", ::StationFace)
    val ceilings = json.items("ceilings", ::StationFace)
    val fills = json.items("fills", ::StationFace)
}

private fun List<XY>.line() = array { JSONArray().put(it.x).put(it.y) }

internal class StationGeometryUnavailable : IllegalStateException("The station geometry module is unavailable")

private fun geometry(question: JSONObject): Any =
    Rules.ask(RuleName.ARCHITECTURE, question) ?: throw StationGeometryUnavailable()

/** Rust also covers standalone polygons such as a building, courtyard or platform overlay. */
internal fun stationPolygon(outer: List<XY>, holes: List<List<XY>> = emptyList()): StationFace {
    val rings = (listOf(outer) + holes).array { it.line() }
    return StationFace(geometry(JSONObject().put("polygon", rings)) as JSONObject)
}

/** The OpenGL scene includes overview and first-person surfaces in the same upload. */
internal fun StationArch.envelope(wallsOnly: Boolean = false): Map<Double, StationStorey> {
    fun node(p: XYL) = JSONArray().put(p.x).put(p.y).put(p.level).put(model.z(p.level))
    val storeys = levels.array { lv ->
        fun here(level: Double) = snap(level) == lv.id
        JSONObject()
            .put("id", lv.id)
            .put("z", lv.z)
            .put("track", lv.id in trackLevels)
            .put(
                "slabs",
                slabs[lv.id].orEmpty().array { s ->
                    JSONObject().put("z", s.z).put("rings", s.rings.array { it.line() })
                },
            )
            .put(
                "walls",
                solid.walls
                    .filter { here(it.level) && (it.kind == "wall" || (lv.id >= 0 && it.kind == "edge")) }
                    .array { it.line.line() },
            )
            .put("measured", solid.av?.walls.orEmpty().filter { here(it.level) }.array { it.line.line() })
            .put("tracks", solid.tracks.filter { trackLevel(it) == lv.id }.array { it.line.line() })
            .put(
                "rooms",
                solid.rooms
                    .withIndex()
                    .filter { here(it.value.level) }
                    .array { (i, r) ->
                        JSONObject().put("i", i).put("ring", r.ring.line())
                    },
            )
            .put(
                "pins",
                solid.pins
                    .withIndex()
                    .filter { here(it.value.level) }
                    .array { (i, p) ->
                        JSONObject().put("i", i).put("at", JSONArray().put(p.x).put(p.y))
                    },
            )
            .put(
                "fills",
                solid.av?.fills.orEmpty().filter { here(it.level) && it.ring.size >= 3 }.array { it.ring.line() },
            )
    }
    val plan =
        JSONObject()
            .put("levels", storeys)
            .put("detail", true)
            .put("overview", !wallsOnly)
            .put("wallsOnly", wallsOnly)
            .put("nodes", model.graph.nodes.array(::node))
            .put("links", model.graph.edges.filterNot { it.inferred }.array { JSONArray().put(it.a).put(it.b) })
            .put("route", route?.points.orEmpty().array(::node))
            .put(
                "connectors",
                solid.connectors
                    .filterNot { it.kind == "elevator" }
                    .array { c ->
                        JSONObject()
                            .put("width", c.width)
                            .put("ramp", c.kind == "ramp")
                            .put("pts", c.pts.array { JSONArray().put(it.x).put(it.y).put(it.z) })
                    },
            )
            .put(
                "lifts",
                solid.connectors
                    .mapNotNull { c ->
                        if (c.kind != "elevator" || c.zs.isEmpty()) return@mapNotNull null
                        val p = c.xy ?: return@mapNotNull null
                        JSONArray().put(p.x).put(p.y).put(c.zs.min()).put(c.zs.max())
                    }
                    .array { it },
            )
    val answer = geometry(JSONObject().put("plan", plan)) as JSONArray
    return List(answer.length()) { StationStorey(answer.getJSONObject(it)) }.associateBy { it.id }
}
