package app.omniroute.santiago.stations

import androidx.compose.ui.geometry.Size
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

private fun XY.json() = JSONArray().put(x).put(y)

private fun List<XY>.line() = array { it.json() }

private fun Station3D.Closure.json() = JSONObject().put("from", from).put("until", until).put("note", note)

private fun row(level: Double, vararg fields: Pair<String, Any?>) =
    JSONObject().put("level", level).apply { for ((k, v) in fields) put(k, v) }

private fun List<List<XY>>.rings() = array { it.line() }

private fun StationSolid.record() =
    JSONObject()
        .put("levels", levels.array { JSONObject().put("id", it.id).put("z", it.z).put("name", it.name) })
        .put("slabs", slabs.array { row(it.level, "z" to it.z, "rings" to it.rings.rings()) })
        .put("walls", walls.array { row(it.level, "z" to it.z, "kind" to it.kind, "line" to it.line.line()) })
        .put(
            "rooms",
            rooms.array {
                row(
                    it.level,
                    "z" to it.z,
                    "kind" to it.kind,
                    "name" to it.name,
                    "height" to it.height,
                    "ring" to it.ring.line(),
                )
            },
        )
        .put(
            "pins",
            pins.array { row(it.level, "z" to it.z, "kind" to it.kind, "name" to it.name, "x" to it.x, "y" to it.y) },
        )
        .put(
            "labels",
            labels.array {
                JSONObject().put("z", it.z).put("kind", it.kind).put("text", it.text).put("x", it.x).put("y", it.y)
            },
        )
        .put("tracks", tracks.array { row(it.level, "z" to it.z, "kind" to it.kind, "line" to it.line.line()) })
        .put(
            "connectors",
            connectors.array { c ->
                JSONObject()
                    .put("kind", c.kind)
                    .put("width", c.width)
                    .put("steps", c.steps)
                    .put("steep", c.steep)
                    .put("dir", c.dir)
                    .put("xy", c.xy?.json())
                    .put("zs", JSONArray(c.zs))
                    .put("pts", c.pts.array { JSONArray().put(it.x).put(it.y).put(it.z) })
            },
        )
        .put(
            "shell",
            shell.array {
                JSONObject()
                    .put("kind", it.kind)
                    .put("name", it.name)
                    .put("base", it.base)
                    .put("top", it.top)
                    .put("ring", it.ring.line())
                    .put("holes", it.holes.rings())
            },
        )
        .put(
            "av",
            av?.let { survey ->
                fun List<StationSolid.AvRing>.rows() = array {
                    row(it.level, "ring" to it.ring.line(), "top" to it.top)
                }
                JSONObject()
                    .put("walls", survey.walls.array { row(it.level, "line" to it.line.line()) })
                    .put("pillars", survey.pillars.rows())
                    .put("canopies", survey.canopies.rows())
                    .put("fills", survey.fills.rows())
            },
        )

private fun Station3D.Model.record(): JSONObject {
    val levels = levels.array {
        JSONObject().put("id", it.id).put("z", it.z).put("name", it.name).put("number", it.number).put("sh", it.sh)
    }
    val edges =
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
                .put("inferred", e.inferred)
                .put("closed", e.closed?.json())
        }
    return JSONObject()
        .put("key", key)
        .put("name", name)
        .put("levels", levels)
        .put("heights", heights.array { JSONArray().put(it.level).put(it.z) })
        .put(
            "props",
            props.array {
                row(
                    it.level,
                    "kind" to it.kind,
                    "xy" to it.xy.json(),
                    "ref" to it.ref,
                    "name" to it.name,
                    "mount" to it.mount,
                    "heading" to it.heading,
                )
            },
        )
        .put(
            "shellMesh",
            shellMesh.array {
                JSONObject()
                    .put("kind", it.kind)
                    .put("positions", JSONArray(it.positions))
                    .put("indices", JSONArray(it.indices))
            },
        )
        .put(
            "notices",
            notices.array { JSONObject().put("text", it.text).put("from", it.from).put("until", it.until) },
        )
        .put("graph", JSONObject().put("nodes", graph.nodes.array { it.json() }).put("edges", edges))
        .put(
            "areas",
            areas.array {
                row(
                    it.level,
                    "kind" to it.kind.name.lowercase(),
                    "name" to it.name,
                    "ring" to it.ring.line(),
                    "holes" to it.holes.array { r -> r.line() },
                    "refs" to JSONArray(it.refs),
                    "closed" to it.closed?.json(),
                )
            },
        )
        .put(
            "tracks",
            tracks.array { row(it.level, "line" to it.line.line(), "ref" to it.ref, "kind" to it.kind) },
        )
        .put(
            "connectors",
            connectors.array { c ->
                JSONObject()
                    .put("kind", c.kind)
                    .put("width", c.width)
                    .put("line", c.line.array { it.json() })
                    .put("xy", c.xy?.json())
                    .put("levels", JSONArray(c.levels))
                    .put("name", c.name)
                    .put("closed", c.closed?.json())
            },
        )
        .put(
            "stops",
            stops.array {
                row(
                    it.level,
                    "uic" to it.uic,
                    "ref" to it.ref,
                    "mode" to it.mode,
                    "name" to it.name,
                    "xy" to it.xy.json(),
                    "at" to it.at?.json(),
                    "node" to it.node,
                    "nodes" to JSONArray(it.nodes),
                    "closed" to it.closed?.json(),
                )
            },
        )
        .put(
            "entrances",
            entrances.array {
                row(it.level, "name" to it.name, "node" to it.node, "xy" to it.xy.json(), "closed" to it.closed?.json())
            },
        )
        .put(
            "sectors",
            sectors.array {
                JSONObject().put("name", it.name).put("ref", it.ref).put("node", it.node).put("xy", it.xy?.json())
            },
        )
        .put(
            "sectorSpans",
            sectorSpans.array {
                JSONObject().put("ref", it.ref).put("name", it.name).put("a", it.a.json()).put("b", it.b.json())
            },
        )
}

/** The heights of made-up floors. A copied model would keep those of the original. */
internal fun List<Station3D.Level>.heights() = map { Station3D.Height(it.id, it.z) }

/** A station that a test has made up or changed, open at the rules as a published one is. */
internal fun Station3D.Model.open(solid: StationSolid? = null): Station3D.Model {
    val load = JSONObject().put("model", record()).put("solid", solid?.record())
    val answer = Rules.ask(RuleName.WAYS, JSONObject().put("load", load)) as? JSONObject
    return opened(answer?.getLong("id"))
}

/** Whether a wall hides a name at [at] from somebody at [eye] on the floor [level], as the shared viewer tells. */
internal fun StationWalk.hides(eye: XY, at: XY, level: Double): Boolean {
    val height = model.z(level) + 1.6
    fun row(vararg values: Double) = JSONArray(values.toList())
    val view =
        JSONObject()
            // (from straight above, 400 m wide)
            .put("matrix", row(.005, .0, .0, .0, .0, .0, .0, .0, .0, -.005, .0, .0, .0, .0, .0, 1.0))
            .put("size", row(1000.0, 1000.0))
            .put(
                "eye",
                JSONObject()
                    .put("at", row(eye.x, height, -eye.y))
                    .put("floor", model.z(level))
                    .put("station", model.drawn())
                    .put("route", route.viewerData(model)),
            )
    val name = DisplayLabel("", "", "", at.x, height, -at.y, level, kind = "place", priority = 70)
    return StationLabels(listOf(name), model) { Size(10f, 10f) }.place(view).isEmpty()
}
