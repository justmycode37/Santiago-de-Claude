package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.StationRouter.Prefs
import app.omniroute.santiago.stations.StationRouter.StepKind
import app.omniroute.santiago.stations.StationRouter.StopRef
import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class StationRouterTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    companion object {
        const val DAY = "2026-12-08"
        val F: Station3D.Model by lazy { StationScript.model(StationFixture.SCRIPT) }
    }

    private val prefs = Prefs(day = DAY)
    private val p1 = Endpoint.Stop(StopRef("0000001", "1"))
    private val p3 = Endpoint.Stop(StopRef("0000001", "3"))
    private val entrance = Endpoint.Entrance("Station square")

    private fun route(a: Endpoint, b: Endpoint, p: Prefs = prefs, m: Station3D.Model = F) =
        assertNotNull(m.rules.route(a, b, p)).let { m.rules.route(a, b, p)!! }

    // MARK: Scripts and the model

    @Test
    fun payloadOfAnAssignmentScript() {
        val js =
            "// comment = {not this}\n// another\n(window.X = window.X || {})[\"k\"] = {\"a\":\"} = {\",\"b\":[1,{\"c\":\"\\\"}\"}]};\n"
        val obj = StationScript.payload(js)
        assertEquals("} = {", obj["a"])
        assertEquals(2, obj.getJSONArray("b").length())
        assertEquals("\"}", obj.getJSONArray("b").getJSONObject(1).getString("c"))
    }

    @Test
    fun payloadOfAnIndexScript() {
        val obj = StationScript.payload("// Generated\nwindow.STATION3D_INDEX = {\"8507000\":\"bern\"};")
        assertEquals("bern", obj.getString("8507000"))
        assertTrue(runCatching { StationScript.payload("var x = 3;") }.isFailure)
        assertTrue(runCatching { StationScript.payload("x = {\"a\": 1") }.isFailure)
    }

    @Test
    fun modelParses() {
        assertEquals("_fixture", F.key)
        assertEquals(listOf(-1.0, 0.0, 1.0), F.levels.map { it.id })
        assertEquals(21, F.graph.nodes.size)
        assertEquals(5, F.stops.size)
        assertEquals(listOf("1", "2", "3", "4"), F.platformRefs)
        assertEquals(-2.5, F.z(-0.5), 1e-9)
        assertEquals(3.0, F.z(0.5), 1e-9)
        val (lat, lng) = F.toLatLng(XY(100.0, -50.0))
        val back = F.toLocal(lat, lng)
        assertEquals(100.0, back.x, 1e-6)
        assertEquals(-50.0, back.y, 1e-6)
    }

    @Test
    fun snapToUnderpassIgnoresAnUnnumberedBayAboveIt() {
        val bay = Station3D.Stop("0000002", "", "bus", xy = XY.ZERO, node = 0, at = XY.ZERO)
        val graph =
            Station3D.Graph(
                listOf(XYL(0.0, 0.0, 0.0), XYL(0.0, 0.0, -1.0), XYL(10.0, 0.0, -1.0)),
                listOf(Station3D.Edge(0, 1, "elevator"), Station3D.Edge(1, 2)),
            )
        val rules = F.copy(graph = graph, stops = listOf(bay)).open().rules
        assertEquals(-1.0, rules.path(Endpoint.Position(XY(2.0, 0.0), number = -1.0), DAY))
        assertNull(rules.path(Endpoint.Position(XY(2.0, 0.0), number = 0.0), DAY))
        assertNull("nobody has opened a copy", F.copy().rules.path(Endpoint.Position(XY(2.0, 0.0), 0.0), DAY))
    }

    @Test
    fun floorsAreFoundByTheNumbersOnTheSigns() {
        val dir = requireNotNull(stationsDir())
        fun station(key: String) = StationScript.model(File(dir, "$key.js").readText(), key)
        val zurich = station("zurich")
        assertEquals(-4.0, zurich.levels.single { it.id == -5.0 }.number, 0.0)
        val here = XY(0.0, 0.0)
        // Platforms 31 to 34 are on −4 of the signs, which is the model's −5. Its −4 has platforms 41 to 44.
        assertEquals(listOf(-5.0, -4.0), zurich.rules.floors(listOf(here to -4.0, here to -3.0)))
        // Three floors of Langenthal have one number. The way that is there tells which.
        val langenthal = station("langenthal")
        for (level in listOf(-3.0, -2.0, -1.0)) {
            val node = langenthal.graph.nodes.first { it.level == level }
            assertEquals(listOf(level), langenthal.rules.floors(listOf(node.xy to -1.0)))
        }
        assertEquals(-17.0, zurich.z(-5.0), 3.0)
    }

    // MARK: The catalogue

    @Test
    fun catalogMapsStationIds() {
        val idx =
            StationCatalog.indexOf(
                "window.STATION3D_INDEX = {\"8507000\":\"bern\",\"8503000\":\"zurich\",\"8587349\":\"zurich\",\"8500010\":\"basel\",\"8501008\":\"geneve\",\"8509000\":\"chur\"};",
                "window.STATION3D_SOLID_INDEX = {\"bern\": {}, \"zurich\": {}, \"basel\": {}, \"geneve\": {}};",
                "layouts-native" to setOf("8500016"),
            )
        assertEquals("8507000", StationCatalog.uicOf("st:Parentch:1:sloid:7000"))
        assertEquals("8507000", StationCatalog.uicOf("ch:1:sloid:7000:3:7"))
        assertEquals("bern", idx.key("st:Parentch:1:sloid:7000"))
        assertEquals("zurich", idx.key("8503000"))
        assertEquals("zurich", idx.key("8587349"))
        assertEquals("zurich", idx.key("Zürich HB"))
        assertEquals("geneve", idx.key("Genève"))
        assertEquals("basel", idx.key("Basel SBB"))
        assertEquals("bern", idx.key("bern"))
        assertNull(idx.key("8509000")) // no 3D companion
        assertNull(idx.key("Olten"))
        // a station without a model can have a layout
        assertNull(idx.key("8500016"))
        assertEquals("rail-8500016", idx.layout("st:Parentch:1:sloid:16"))
        assertEquals("rail-8500016", idx.layout("rail-8500016"))
        assertEquals("8500016", StationCatalog.uicOf("rail-8500016"))
        assertNull(idx.layout("8509000"))
    }

    @Test
    fun aLayoutIsReadWithItsDrawing() {
        val pack = java.io.File("../../../data/stations3d/layouts/85000.json").readText()
        val (model, solid) = StationScript.layout(pack, "8500016").let { it.model to it.solid }
        assertEquals("rail-8500016", model.key)
        assertTrue(model.rules.id != null && model.levels.isNotEmpty())
        assertTrue(solid.slabs.isNotEmpty() || solid.tracks.isNotEmpty())
        assertTrue(model.graph.nodes.isEmpty())
        assertTrue(model.layoutNote!!.lines().contains("Heights are schematic"))
    }

    // MARK: Platform names

    @Test
    fun platformKey() {
        assertEquals("7", StationRouter.platformKey("7A-D"))
        assertEquals("7", StationRouter.platformKey("Gleis 7"))
        assertEquals("12", StationRouter.platformKey("12 Sektor B"))
        assertEquals("H", StationRouter.platformKey("Kante H"))
        assertEquals("K1", StationRouter.platformKey("K 1"))
        assertEquals("STEG", StationRouter.platformKey("Steg"))
        assertEquals("", StationRouter.platformKey("–"))
    }

    // MARK: Routes

    @Test
    fun shortWalkDirectionsUseTheSameMetresAsStepDetails() {
        assertEquals("1 m", RouterWords.fmtDist(0.4))
        assertEquals("2 m", RouterWords.fmtDist(1.92))
        assertEquals("16 m", RouterWords.fmtDist(16.24))
        assertEquals("17 m", RouterWords.fmtDist(16.6))
        val routes = listOf(route(entrance, p1), route(p1, p3), route(p3, p1))
        val walks = routes.flatMap { it.steps }.filter { it.kind == StepKind.WALK }
        assertTrue(walks.isNotEmpty())
        walks.forEach { assertTrue(it.text, it.text.contains("${it.len} m")) }
    }

    @Test
    fun entranceToPlatform() {
        val r = route(entrance, p1)
        assertEquals(listOf(0, 2, 3, 4, 5, 6, 10), r.nodes)
        assertEquals(
            listOf(
                "Take the stairs down to the underpass",
                "Walk 38 m through the underpass",
                "Turn right and take the stairs up to platform 1",
                "Platform 1",
            ),
            r.steps.map { it.text },
        )
        assertEquals(listOf(StepKind.STAIRS, StepKind.WALK, StepKind.STAIRS, StepKind.ARRIVE), r.steps.map { it.kind })
        assertEquals(59, r.seconds)
        assertEquals(61, r.length)
        assertTrue(r.relaxed.isEmpty())
        assertEquals(r.points.size, r.dists.size)
        assertEquals(r.points.size - 1, r.edges.size)
    }

    @Test
    fun visibleWalkGoesAroundTheOpeningWithoutChangingInstructionsOrDistances() {
        // Same hall and stairwell as kante-ways' floor test. The graph only just clears the opening.
        val levels = listOf(Station3D.Level(0.0, 0.0, "Hall"), Station3D.Level(1.0, 4.0, "Bridge"))
        val nodes =
            listOf(
                XYL(2.0, 10.0, 0.0),
                XYL(14.5, 13.5, 0.0),
                XYL(25.5, 13.5, 0.0),
                XYL(36.0, 10.0, 0.0),
                XYL(44.0, 10.0, 1.0),
            )
        val edges = List(4) { i -> Station3D.Edge(i, i + 1, if (i == 3) "stairs" else "walk") }
        val model =
            Station3D.Model(
                    key = "hall",
                    name = "Hall",
                    levels = levels,
                    graph = Station3D.Graph(nodes, edges),
                    entrances =
                        listOf(
                            Station3D.Entrance("Start", 0.0, nodes.first().xy, 0),
                            Station3D.Entrance("Finish", 1.0, nodes.last().xy, 4),
                        ),
                )
                .open()
        fun ring(x: Double, y: Double, r: Double, t: Double) = listOf(XY(x, y), XY(r, y), XY(r, t), XY(x, t), XY(x, y))
        val rings = listOf(ring(0.0, 0.0, 40.0, 20.0), ring(15.0, 7.0, 25.0, 13.0))
        val solid =
            StationSolid(
                key = model.key,
                name = model.name,
                levels = levels,
                slabs = listOf(StationSolid.Slab(0.0, 0.0, rings)),
                walls = emptyList(),
                rooms = emptyList(),
                pins = emptyList(),
                connectors = emptyList(),
                tracks = emptyList(),
                labels = emptyList(),
                shell = emptyList(),
                attribution = emptyList(),
            )
        val start = StationPoint.Entrance("Start")
        val finish = StationPoint.Entrance("Finish")
        fun visible(s: StationSolid) =
            StationViewState.routeBetween(StationCatalog.Loaded(model.copy().open(s), s), start, finish, prefs)!!
        fun plain() = model.rules.route(Endpoint.Entrance("Start"), Endpoint.Entrance("Finish"), prefs)!!
        val graph = plain()
        val drawn = visible(solid)
        assertFalse(graph.isLaid)
        assertTrue(drawn.isLaid)
        assertTrue(drawn.points.size > graph.points.size)
        val beside = drawn.points.filter { it.x in 15.0..25.0 }
        assertTrue(beside.isNotEmpty() && beside.all { it.y > 14.0 })
        assertEquals(graph.nodes, drawn.nodes)
        assertEquals(graph.length, drawn.length)
        assertEquals(graph.seconds, drawn.seconds)
        assertEquals(drawn.points.size, drawn.dists.size)
        assertEquals(drawn.points.lastIndex, drawn.edges.size)
        assertEquals(graph.edges, drawn.edges.distinct())
        val starts = graph.edges.map { drawn.edges.indexOf(it) } + drawn.points.lastIndex
        assertEquals(graph.dists, starts.map { drawn.dists[it] })
        assertEquals(graph.steps.map { it.copy(from = starts[it.from], to = starts[it.to]) }, drawn.steps)
        val way = StationFirstPersonWay.build(StationArch(solid, model, drawn), drawn)!!
        for ((i, point) in drawn.points.withIndex()) {
            val at = way.pointAt(drawn.dists[i])
            assertEquals(point.x, at.x, 1e-6)
            assertEquals(point.y, at.y, 1e-6)
        }
        // No shape from Rust, missing slabs, and separate graph-only callers all retain their original walk.
        assertEquals(graph, visible(solid.copy(slabs = listOf(StationSolid.Slab(0.0, 0.0, emptyList())))))
        assertEquals(graph, visible(solid.copy(slabs = emptyList())))
        assertEquals(graph, plain())

        // A wire decoding failure is distinct from a graph walk without a drawing.
        val original = checkNotNull(Rules.forTests)
        try {
            Rules.forTests = { query ->
                val answer = JSONObject(checkNotNull(original(query)))
                answer.optJSONObject("is")?.optJSONObject("directions")?.remove("points")
                answer.toString()
            }
            assertNull(StationViewState.routeBetween(StationCatalog.Loaded(model, solid), start, finish, prefs))
        } finally {
            Rules.forTests = original
        }
    }

    @Test
    fun platformToPlatformBothWays() {
        val a = route(p3, p1)
        val b = route(p1, p3)
        assertEquals(listOf(7, 4, 5, 6, 10), a.nodes)
        assertEquals(listOf(10, 6, 5, 4, 7), b.nodes)
        assertEquals(StationRouter.Turn.RIGHT, a.steps[1].turn)
        assertEquals(StationRouter.Turn.LEFT, b.steps[1].turn)
        assertEquals(a.length, b.length)
        assertEquals(50, a.seconds)
        assertEquals("from the stairs", a.fromAssumed?.text)
    }

    @Test
    fun forgivingRefsAndUnknownEnds() {
        for (ref in listOf("Gleis 1", "1A-C", "1 ")) {
            assertEquals(
                ref,
                10,
                F.rules.route(entrance, Endpoint.Stop(StopRef("0000001", ref)), prefs)?.nodes?.last(),
            )
        }
        for (ref in listOf("Kante A", "a", "A")) {
            val r = route(p3, Endpoint.Stop(StopRef("0000002", ref)))
            assertEquals(1, r.nodes.last())
            assertEquals("Bay A", r.steps.last().text)
        }
        assertNull(F.rules.route(entrance, Endpoint.Stop(StopRef("0000001", "99")), prefs))
        assertNull(F.rules.route(Endpoint.Entrance("Nowhere"), p1, prefs))
        assertNull(F.rules.route(Endpoint.Node(999), p1, prefs))
        val same = route(Endpoint.Node(5), Endpoint.Node(5))
        assertTrue(same.same)
        assertEquals(listOf(StepKind.ARRIVE), same.steps.map { it.kind })
        assertEquals(0, same.length)
    }

    @Test
    fun oneWayEscalator() {
        val up = route(Endpoint.Node(14), Endpoint.Node(18))
        assertEquals(listOf(StepKind.ESCALATOR, StepKind.WALK, StepKind.ARRIVE), up.steps.map { it.kind })
        assertEquals("Take the escalator up to the overpass", up.steps[0].text)
        assertEquals(49, up.seconds)
        val down = route(Endpoint.Node(18), Endpoint.Node(14))
        assertEquals(listOf(18, 17, 20, 19, 14), down.nodes)
        assertEquals("Take the lift down to platform 1/2", down.steps[1].text)
        assertFalse(down.steps.any { it.kind == StepKind.ESCALATOR })
    }

    @Test
    fun stepFreeAndWheelchair() {
        val r = route(p3, p1, prefs.copy(stepFree = true))
        assertEquals(listOf(9, 8, 4, 5, 6, 11, 12), r.nodes)
        assertEquals(
            listOf(
                "Take the lift down to the underpass",
                "Walk 31 m through the underpass",
                "Turn left and take the ramp up to platform 1",
                "Platform 1",
            ),
            r.steps.map { it.text },
        )
        assertEquals(102, r.seconds)
        assertTrue(r.relaxed.isEmpty())
        assertEquals("from the lift", r.fromAssumed?.text)
        val rw = route(p3, p1, prefs.copy(wheelchair = true))
        assertEquals(listOf(StationRouter.Relaxed.WHEELCHAIR), rw.relaxed)
        assertEquals("No wheelchair-accessible way here: this route has a steep slope.", rw.notice)
    }

    @Test
    fun sectorAim() {
        val b = route(p3, Endpoint.Stop(StopRef("0000001", "1B")))
        assertEquals(listOf("B"), b.toSectors)
        assertEquals("Platform 1, sector B", b.steps.last().text)
        assertEquals(57, b.seconds)
        val c = route(p3, Endpoint.Stop(StopRef("0000001", "1", sector = "C")))
        assertEquals("Walk 30 m along platform 1 to sector C", c.steps[3].text)
        assertEquals(73, c.seconds)
    }

    @Test
    fun sectorTimes() {
        val st =
            assertNotNull(F.rules.sectors(p1, entrance, prefs)).let {
                F.rules.sectors(p1, entrance, prefs)!!
            }
        assertEquals("B", st.best)
        assertEquals(listOf("A", "B", "C"), st.sectors.map { it.name })
        assertEquals(listOf(84, 67, 82), st.sectors.map { it.seconds })
        assertEquals(listOf("ramp", "stairs", "stairs"), st.sectors.map { it.via })
        assertEquals(17, st.spreadSeconds)
    }

    @Test
    fun closedStairsAreAvoided() {
        val i = F.graph.edges.indexOfFirst { it.a == 6 && it.b == 10 }
        val edges = F.graph.edges.toMutableList()
        edges[i] = edges[i].copy(closed = Station3D.Closure(until = "2027-01-10"))
        val m = F.copy(key = "_fixture_closed", graph = F.graph.copy(edges = edges)).open()
        val r = route(p3, p1, m = m)
        val i6 = r.nodes.indexOf(6)
        assertFalse(i6 >= 0 && r.nodes.getOrNull(i6 + 1) == 10)
        assertEquals("stairs", r.closed.firstOrNull()?.kind)
        assertTrue(r.notice ?: "", r.notice?.contains("reopens on 10 Jan") == true)
        val later = route(p3, p1, Prefs(day = "2027-02-01"), m)
        assertEquals(listOf(7, 4, 5, 6, 10), later.nodes)
    }

    @Test
    fun pointAlongTheRoute() {
        val r = route(entrance, p1)
        assertEquals(r.points.first(), r.pointAt(0.0))
        assertEquals(r.points.last(), r.pointAt(1e6))
        assertEquals(-1.0, r.pointAt(r.length / 2.0).level, 0.01)
    }

    // MARK: The play-through

    @Test
    fun timeline() {
        val r = route(p3, p1, Prefs(stepFree = true, day = DAY))
        val tl = StationTimeline(r)
        assertEquals(0, tl.stepAt(0.0))
        assertEquals(r.points[0].level, tl.positionAt(0.0).level, 1e-9)
        val lift = r.steps.indexOfFirst { it.kind == StepKind.ELEVATOR }
        val p = tl.positionAt((tl.timeOfStep(lift) + tl.timeOfStep(lift + 1)) / 2)
        assertTrue(p.level > -1 && p.level < 0)
        assertEquals(r.points.last(), tl.positionAt(tl.total + 10))
        assertEquals(2, tl.stepAt(tl.timeOfStep(2) + 0.1))
    }

    // MARK: The camera

    @Test
    fun cameraProjectsTheTargetToTheMiddle() {
        val cam = StationCamera(targetX = 10.0, targetY = 2.0, targetZ = -5.0, distance = 80.0, yaw = 0.7, pitch = 0.9)
        val m = cam.viewProjection(1080f, 1920f)
        val p = StationCamera.project(m, 10f, 2f, -5f, 1080f, 1920f)!!
        assertEquals(540f, p[0], 0.5f)
        assertEquals(960f, p[1], 0.5f)
    }

    @Test
    fun rustTrianglesCoverConcaveRings() {
        val ring = listOf(XY(0.0, 0.0), XY(10.0, 0.0), XY(10.0, 10.0), XY(5.0, 4.0), XY(0.0, 10.0))
        val tris = stationPolygon(ring).triangles
        fun point(i: Int) = XY(tris[i].toDouble(), tris[i + 1].toDouble())
        assertEquals(3 * 6, tris.size)
        var area = 0.0
        for (t in tris.indices step 6) {
            val a = point(t + 0)
            val b = point(t + 2)
            val c = point(t + 4)
            area += kotlin.math.abs((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)) / 2
        }
        assertEquals(70.0, area, 1e-9)
    }

    // MARK: Real stations (when the web app's data is next to the Android project)

    private fun stationsDir(): File? {
        var d: File? = File("").absoluteFile
        while (d != null) {
            for (sub in listOf("data/stations3d", "public/stations3d", "app/src/main/assets/public/stations3d")) {
                val f = File(d, sub)
                if (File(f, "bern.js").isFile && File(f, "bern.solid.js").isFile) return f
            }
            d = d.parentFile
        }
        return null
    }

    @Test
    fun bernParsesAndRoutes() {
        val dir = stationsDir()
        assumeTrue("stations3d/bern.js not found", dir != null)
        val model = StationScript.model(File(dir, "bern.js").readText())
        val solid = StationScript.solid(File(dir, "bern.solid.js").readText())
        assertEquals("bern", model.key)
        assertEquals("bern", solid.key)
        assertTrue(solid.slabs.isNotEmpty())
        val r =
            model.rules.route(
                Endpoint.Stop(StopRef("8507000", "7")),
                Endpoint.Stop(StopRef("8507000", "12")),
                Prefs(day = DAY),
            )!!
        assertTrue(r.length in 40..600)
        assertEquals(StepKind.ARRIVE, r.steps.last().kind)
        val sf =
            model.rules.route(
                Endpoint.Stop(StopRef("8507000", "7")),
                Endpoint.Stop(StopRef("8507000", "12")),
                Prefs(stepFree = true, day = DAY),
            )!!
        assertTrue(
            sf.relaxed.isNotEmpty() || sf.steps.none { it.kind == StepKind.STAIRS || it.kind == StepKind.ESCALATOR },
        )
        val scene = StationGeometry.build(solid, model, StationPalette.LIGHT, buildings = true)
        assertTrue(scene.main.vertexCount > 1000)
        assertTrue(scene.fills.isNotEmpty())
    }
}
