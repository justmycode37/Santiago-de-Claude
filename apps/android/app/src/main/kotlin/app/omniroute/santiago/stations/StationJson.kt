package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.kante.StationWire.Format
import org.json.JSONArray
import org.json.JSONObject

/** Rust reads the survey and validates all geometry. Only project the canonical record into drawing types here. */
internal object StationScript {
    class Failure(message: String) : Exception(message)

    fun payload(script: String, kind: Format = Format.PAYLOAD, key: String? = null): JSONObject =
        StationWire.file(StationWire.Asset(key, kind, script)) ?: throw Failure("Invalid station file")

    private fun <T> JSONArray.values(read: JSONArray.(Int) -> T) = List(length()) { read(it) }

    private fun <T> JSONObject.rows(key: String, read: JSONObject.() -> T) =
        getJSONArray(key).values { getJSONObject(it).read() }

    private fun JSONObject.strings(key: String) = getJSONArray(key).values { getString(it) }

    private fun JSONObject.numbers(key: String) = getJSONArray(key).values { getDouble(it) }

    private fun JSONObject.number(key: String) = if (isNull(key)) null else getDouble(key)

    private fun JSONObject.integer(key: String) = if (isNull(key)) null else getInt(key)

    private fun JSONArray.xy() = XY(getDouble(0), getDouble(1))

    private fun JSONArray.point() = XYL(getDouble(0), getDouble(1), getDouble(2))

    private fun JSONArray.line() = values { getJSONArray(it).xy() }

    private fun JSONObject.line() = getJSONArray("line").line()

    private fun JSONObject.rings(key: String) = getJSONArray(key).values { getJSONArray(it).line() }

    private fun JSONObject.xy() = getJSONArray("xy").xy()

    private fun JSONObject.level() = Station3D.normZero(getDouble("level"))

    private fun JSONObject.levels() =
        rows("levels") {
            Station3D.Level(
                Station3D.normZero(getDouble("id")),
                getDouble("z"),
                getString("name"),
                number("sh"),
                getDouble("number"),
            )
        }

    private fun JSONObject.closed() =
        optJSONObject("closed")?.run {
            Station3D.Closure(text("from"), text("until"), text("note"))
        }

    /** The station for drawing, and open at the rules, which find the ways over the floors of [solid]. */
    fun model(script: String, key: String? = null, solid: String? = null): Station3D.Model {
        val model = payload(script, Format.MODEL, key).model()
        return model.opened(StationWire.open(StationWire.Published(model = script, solid = solid)))
    }

    /** The layout of the railway station [uic], which has no ways to walk. */
    fun layout(text: String, uic: String): StationCatalog.Loaded {
        val plan = payload(text, Format.LAYOUT, uic)
        val model = plan.getJSONObject("model").model()
        return StationCatalog.Loaded(
            model.opened(StationWire.open(StationWire.Published(key = uic, layout = text))),
            plan.getJSONObject("solid").solid(),
        )
    }

    /** How a layout is drawn (as in station-layout-decode.ts). */
    private fun layoutNote(tag: String) =
        when (tag) {
            "outline" -> "Mapped platform outlines"
            "kerb" -> "Platform edges shown at schematic width"
            "axis" -> "Mapped platform lines shown at schematic width"
            "length" -> "ATLAS platform length · Position and width schematic"
            "paving" -> "Trackside paving traced from aerial imagery · Platform boundary unknown"
            "none" -> "Platform outlines unavailable · Boarding locations shown"
            "swissTLM3D" -> "Includes swissTLM3D"
            "heights" -> "Heights are schematic"
            "construction" -> "Includes track mapped under construction"
            else -> null
        }

    private fun JSONObject.model() =
        Station3D.Model(
            key = getString("key"),
            name = getString("name"),
            built = getString("built"),
            attribution = strings("attribution"),
            notices = rows("notices") { Station3D.Notice(getString("text"), text("from"), text("until")) },
            origin = getJSONArray("origin").xy(),
            uics = strings("uics"),
            levels = levels(),
            areas =
                rows("areas") {
                    Station3D.Area(
                        level(),
                        Station3D.AreaKind.valueOf(getString("kind").uppercase()),
                        getJSONArray("ring").line(),
                        rings("holes"),
                        strings("refs"),
                        getString("name"),
                        closed(),
                    )
                },
            tracks = rows("tracks") { Station3D.Track(level(), line(), text("ref"), text("kind")) },
            connectors =
                rows("connectors") {
                    Station3D.Connector(
                        getString("kind"),
                        getJSONArray("line").values { getJSONArray(it).point() },
                        getDouble("width"),
                        text("oneway"),
                        optJSONArray("xy")?.xy(),
                        numbers("levels"),
                        getString("name"),
                        closed(),
                    )
                },
            stops =
                rows("stops") {
                    Station3D.Stop(
                        getString("uic"),
                        getString("ref"),
                        getString("mode"),
                        getString("name"),
                        level(),
                        xy(),
                        getInt("node"),
                        getJSONArray("nodes").values { getInt(it) },
                        closed(),
                        text("note"),
                        optJSONArray("at")?.xy(),
                    )
                },
            sectors =
                rows("sectors") {
                    Station3D.Sector(getString("ref"), getString("name"), optJSONArray("xy")?.xy(), integer("node"))
                },
            sectorSpans =
                rows("sectorSpans") {
                    Station3D.SectorSpan(
                        getString("ref"),
                        getString("name"),
                        getJSONArray("a").xy(),
                        getJSONArray("b").xy(),
                        optJSONArray("line")?.line(),
                    )
                },
            entrances =
                rows("entrances") {
                    Station3D.Entrance(getString("name"), level(), xy(), getInt("node"), closed())
                },
            pois = rows("pois") { Station3D.Poi(getString("kind"), getString("name"), level(), xy()) },
            graph =
                getJSONObject("graph").run {
                    Station3D.Graph(
                        getJSONArray("nodes").values { getJSONArray(it).point() },
                        rows("edges") {
                            Station3D.Edge(
                                getInt("a"),
                                getInt("b"),
                                getString("kind"),
                                number("len"),
                                getBoolean("oneway"),
                                getString("name"),
                                getBoolean("outdoor"),
                                if (isNull("wheelchair")) null else getBoolean("wheelchair"),
                                number("incline"),
                                closed(),
                                getBoolean("inferred"),
                            )
                        },
                    )
                },
            props =
                rows("props") {
                    Station3D.Prop(
                        getString("kind"),
                        xy(),
                        level(),
                        text("ref"),
                        text("name"),
                        text("mount"),
                        number("heading"),
                    )
                },
            shellMesh =
                rows("shellMesh") {
                    Station3D.ShellMesh(
                        getString("kind"),
                        numbers("positions").toDoubleArray(),
                        getJSONArray("indices").values { getInt(it) }.toIntArray(),
                        getString("name"),
                    )
                },
            layoutNote =
                text("layoutNote")
                    ?: optJSONArray("layout")?.values { getString(it) }?.mapNotNull(::layoutNote)?.joinToString("\n"),
            heights =
                getJSONArray("heights").values {
                    getJSONArray(it).run { Station3D.Height(getDouble(0), getDouble(1)) }
                },
            bbox = optJSONArray("bbox")?.values { getDouble(it) }.orEmpty(),
        )

    fun solid(script: String, key: String? = null) = payload(script, Format.SOLID, key).solid()

    private fun JSONObject.solid() =
        StationSolid(
            key = getString("key"),
            name = getString("name"),
            levels = levels(),
            slabs = rows("slabs") { StationSolid.Slab(level(), getDouble("z"), rings("rings")) },
            walls = rows("walls") { StationSolid.Wall(level(), getDouble("z"), line(), getString("kind")) },
            rooms =
                rows("rooms") {
                    StationSolid.Room(
                        level(),
                        getDouble("z"),
                        getJSONArray("ring").line(),
                        getString("name"),
                        getString("kind"),
                        getDouble("height"),
                    )
                },
            pins =
                rows("pins") {
                    StationSolid.Pin(
                        level(),
                        getDouble("z"),
                        getDouble("x"),
                        getDouble("y"),
                        getString("name"),
                        getString("kind"),
                    )
                },
            connectors =
                rows("connectors") {
                    StationSolid.Connector(
                        getString("kind"),
                        getJSONArray("pts").values {
                            getJSONArray(it).run { StationSolid.P3(getDouble(0), getDouble(1), getDouble(2)) }
                        },
                        getDouble("width"),
                        text("dir"),
                        numbers("levels"),
                        getBoolean("steep"),
                        integer("steps"),
                        optJSONArray("xy")?.xy(),
                        numbers("zs"),
                    )
                },
            tracks = rows("tracks") { StationSolid.Track(getDouble("z"), line(), text("kind"), level()) },
            labels =
                rows("labels") {
                    StationSolid.Label(
                        getString("kind"),
                        getString("text"),
                        getDouble("x"),
                        getDouble("y"),
                        getDouble("z"),
                        text("ref"),
                    )
                },
            shell =
                rows("shell") {
                    StationSolid.Shell(
                        getString("kind"),
                        getJSONArray("ring").line(),
                        getDouble("base"),
                        getDouble("top"),
                        getString("name"),
                        rings("holes"),
                    )
                },
            attribution = strings("attribution"),
            offered = numbers("offered"),
            trackBedDepths =
                getJSONObject("trackBedDepths").run {
                    keys().asSequence().associate { it.toDouble() to getDouble(it) }
                },
            av =
                optJSONObject("av")?.run {
                    fun blocks(name: String) =
                        rows(name) { StationSolid.AvRing(level(), getJSONArray("ring").line(), number("top")) }
                    StationSolid.Av(
                        rows("walls") { StationSolid.AvLine(level(), line()) },
                        blocks("fills"),
                        blocks("pillars"),
                        blocks("canopies"),
                    )
                },
        )
}
