package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.kante.StationWire.Format
import org.json.JSONArray
import org.json.JSONObject

/** Rust reads the survey and validates all geometry. Only project the canonical record into drawing types here. */
internal object StationScript {
    class Failure(message: String) : Exception(message)

    fun payload(script: String, kind: Format = Format.PAYLOAD, key: String? = null): String =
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

    private fun JSONObject.level() = getDouble("level")

    private fun JSONObject.levels() =
        rows("levels") {
            Station3D.Level(getDouble("id"), getDouble("z"), getString("name"), number("sh"))
        }

    private fun JSONObject.closed() =
        optJSONObject("closed")?.run {
            Station3D.Closure(text("from"), text("until"), text("note"))
        }

    fun model(script: String, key: String? = null) =
        with(JSONObject(payload(script, Format.MODEL, key))) {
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
                layoutNote = text("layoutNote"),
            )
        }

    fun solid(script: String, key: String? = null) =
        with(JSONObject(payload(script, Format.SOLID, key))) {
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
                tracks = rows("tracks") { StationSolid.Track(getDouble("z"), line(), text("kind")) },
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
}
