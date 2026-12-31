package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.StationRouter.Prefs
import app.omniroute.santiago.stations.StationRouter.Step
import app.omniroute.santiago.stations.StationRouter.StepKind
import app.omniroute.santiago.stations.StationRouter.StopRef
import java.io.File
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.sqrt
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * Unit tests for [Station3D] and [StationSolid], for the scenes and ways that the shared viewer makes of them, and for
 * the [StationRenderer]'s shader and frame contracts. What the viewer decides is tested in Rust.
 */
class StationArchitectureTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    // MARK: Model & Solid parsing

    @Test
    fun modelParsesShellMeshPropsInferredAndRejectsBadIndices() {
        val script =
            """
            window.STATION3D = {"test": {
              "key": "test",
              "name": "Test HB",
              "origin": [7.5, 47],
              "layoutNote": "schematic",
              "levels": [{"id": -0.0, "z": 0.0, "name": "Ground"}, {"id": -1, "z": -4.8, "name": "Passage"}],
              "graph": {
                "nodes": [[0, 0, -0.0], [10, 0, 0], [10, 5, -1]],
                "edges": [
                  {"a": 0, "b": 1, "kind": "walk", "len": 10},
                  {"a": 1, "b": 2, "kind": "walk", "len": 5, "inferred": true}
                ]
              },
              "props": [
                {"kind": "sector-sign", "xy": [4, 2], "level": -0.0, "ref": "1", "name": "A|B", "mount": "hang", "heading": 90},
                {"kind": "clock", "xy": [0, 0], "level": -1}
              ],
              "shellMesh": [
                {"kind": "roof", "name": "Welle", "positions": [0, 0, 6, 10, 0, 6, 5, 10, 7.5], "indices": [0, 1, 2]},
                {"kind": "roof", "name": "OutOfBounds", "positions": [0, 0, 6, 10, 0, 6, 5, 10, 7], "indices": [0, 1, 3]},
                {"kind": "roof", "name": "FractionalIdx", "positions": [0, 0, 6, 10, 0, 6, 5, 10, 7], "indices": [0, 1.5, 2]},
                {"kind": "roof", "name": "TruncatedPos", "positions": [0, 0, 6, 10, 0, 6, 5, 10], "indices": [0, 1, 2]},
                {"kind": "roof", "name": "NullInPos", "positions": [0, 0, 6, 10, null, 6, 5, 10, 7], "indices": [0, 1, 2]}
              ]
            }};
            """
                .trimIndent()
        val model = StationScript.model(StationScript.payload(script).getJSONObject("test").toString())
        assertEquals("schematic", model.layoutNote)
        // -0.0 must canonicalize to +0.0 so boxed Double Map/Set lookups match 0.0
        val lv0 = model.levels.first { it.id == 0.0 }.id
        assertEquals(0.0.toRawBits(), lv0.toRawBits())
        assertEquals(0.0.toRawBits(), model.graph.nodes[0].level.toRawBits())
        assertFalse(model.graph.edges[0].inferred)
        assertTrue(model.graph.edges[1].inferred)
        assertEquals(2, model.props.size)
        assertEquals("A|B", model.props[0].name)
        assertEquals("hang", model.props[0].mount)
        assertEquals(90.0, model.props[0].heading!!, 1e-9)

        // Only the valid shellMesh survives validation
        assertEquals(1, model.shellMesh.size)
        val sm = model.shellMesh[0]
        assertEquals("Welle", sm.name)
        assertEquals("roof", sm.kind)
        assertEquals(9, sm.positions.size)
        assertArrayEquals(intArrayOf(0, 1, 2), sm.indices)
        val copy = Station3D.ShellMesh("roof", sm.positions.copyOf(), sm.indices.copyOf(), "Welle")
        assertEquals(sm, copy)
        assertEquals(sm.hashCode(), copy.hashCode())
    }

    @Test
    fun solidParsesAvTrackBedDepthsShellHolesAndLayoutBounds() {
        val script =
            """
            window.STATION3D_SOLID = {"lay": {
              "key": "lay",
              "name": "Layout",
              "levels": [{"id": -4, "z": -14.2, "name": "SZU"}, {"id": -0.0, "z": 0, "name": "Ground"}],
              "slabs": [],
              "walls": [],
              "rooms": [],
              "pins": [],
              "connectors": [],
              "tracks": [{"z": -14.9, "line": [[-25, -4], [35, -4]]}],
              "labels": [{"kind": "platform", "text": "21", "x": 5, "y": 12, "z": -14.2, "ref": "21"}],
              "shell": [{
                "kind": "building", "name": "Courtyard", "base": 0, "top": 14,
                "ring": [[-20, -20], [20, -20], [20, 20], [-20, 20]],
                "holes": [[[-6, -6], [6, -6], [6, 6], [-6, 6]], [[0, 0], [1, 0]]]
              }],
              "trackBedDepths": {"-4": 0.7, "-0": 0.9},
              "av": {
                "walls": [{"level": -4, "line": [[-10, 0], [10, 0]]}],
                "fills": [{"level": -4, "ring": [[-10, 0], [10, 0], [10, 4], [-10, 4]]}],
                "pillars": [{"level": -0.0, "ring": [[0, 0], [1, 0], [1, 1], [0, 1]], "top": 5.4}],
                "canopies": [{"level": 0, "ring": [[-5, -5], [5, -5], [5, 5], [-5, 5]], "top": 5.4}]
              }
            }};
            """
                .trimIndent()
        val solid = StationScript.solid(StationScript.payload(script).getJSONObject("lay").toString())
        assertEquals(0.7, solid.trackBedDepths[-4.0]!!, 1e-9)
        assertEquals(0.9, solid.trackBedDepths[0.0]!!, 1e-9)
        assertEquals(1, solid.shell[0].holes.size) // 2-point degenerate hole dropped
        assertEquals(4, solid.shell[0].holes[0].size)
        assertEquals(-4.0, solid.tracks[0].level, 0.0) // 0.7 m under its platform
        assertNotNull(solid.av)
        assertEquals(5.4, solid.av!!.pillars[0].top!!, 1e-9)
        assertEquals(0.0.toRawBits(), solid.av!!.pillars[0].level.toRawBits())
        // Empty slabs fall back to tracks + labels extent
        val b = solid.bounds
        assertEquals(-25.0, b[0], 1e-9)
        assertEquals(-4.0, b[1], 1e-9)
        assertEquals(35.0, b[2], 1e-9)
        assertEquals(12.0, b[3], 1e-9)
        assertEquals(-14.9, b[4], 1e-9)
        assertEquals(-14.2, b[5], 1e-9)
    }

    // MARK: Architecture rules (levels, roomHeight, doors, pillars, capsule openings)

    private fun rect(x0: Double, y0: Double, x1: Double, y1: Double) =
        listOf(XY(x0, y0), XY(x1, y0), XY(x1, y1), XY(x0, y1))

    private fun emptyModel(
        levels: List<Station3D.Level>,
        nodes: List<XYL> = emptyList(),
        edges: List<Station3D.Edge> = emptyList(),
        props: List<Station3D.Prop> = emptyList(),
        sectors: List<Station3D.Sector> = emptyList(),
        sectorSpans: List<Station3D.SectorSpan> = emptyList(),
        shellMesh: List<Station3D.ShellMesh> = emptyList(),
        layoutNote: String? = null,
    ) =
        Station3D.Model(
            key = "t",
            name = "T",
            levels = levels,
            sectors = sectors,
            sectorSpans = sectorSpans,
            graph = Station3D.Graph(nodes, edges),
            props = props,
            shellMesh = shellMesh,
            layoutNote = layoutNote,
        )

    private fun emptySolid(
        levels: List<Station3D.Level>,
        slabs: List<StationSolid.Slab> = emptyList(),
        walls: List<StationSolid.Wall> = emptyList(),
        rooms: List<StationSolid.Room> = emptyList(),
        pins: List<StationSolid.Pin> = emptyList(),
        connectors: List<StationSolid.Connector> = emptyList(),
        tracks: List<StationSolid.Track> = emptyList(),
        shell: List<StationSolid.Shell> = emptyList(),
        trackBedDepths: Map<Double, Double> = emptyMap(),
        av: StationSolid.Av? = null,
    ) =
        StationSolid(
            key = "t",
            name = "T",
            levels = levels,
            slabs = slabs,
            walls = walls,
            rooms = rooms,
            pins = pins,
            connectors = connectors,
            tracks = tracks,
            labels = emptyList(),
            shell = shell,
            attribution = emptyList(),
            trackBedDepths = trackBedDepths,
            av = av,
        )

    @Test
    fun crossingsNeverCutDoorsForInferredLinksUnlessRouteWalksThere() {
        val levels = listOf(Station3D.Level(0.0, 0.0, "Ground"))
        val wall = listOf(XY(0.0, 0.0), XY(20.0, 0.0))
        val room = StationSolid.Room(0.0, 0.0, rect(12.0, -2.0, 16.0, 2.0), "Kiosk", "shop", 3.0)
        val nodes =
            listOf(
                XYL(5.0, -3.0, 0.0),
                XYL(5.0, 3.0, 0.0), // inferred link at x = 5
                XYL(10.0, -3.0, 0.0),
                XYL(10.0, 3.0, 0.0), // measured walk at x = 10
                XYL(14.0, -3.0, 0.0),
                XYL(14.0, 3.0, 0.0), // route path through room at x = 14
            )
        val edges =
            listOf(
                Station3D.Edge(a = 0, b = 1, kind = "walk", inferred = true),
                Station3D.Edge(a = 2, b = 3, kind = "walk", inferred = false),
            )
        val model = emptyModel(levels, nodes = nodes, edges = edges)
        val solid = emptySolid(levels, walls = listOf(StationSolid.Wall(0.0, 0.0, wall, "wall")), rooms = listOf(room))

        val pieces = stationWalls(model.open(solid)).getValue(0.0)
        // Only 1 doorway at x = 10 (9.1 .. 10.9); x = 5 stays unbroken inside piece [0.0 .. 9.1]
        assertEquals(2, pieces.size)
        assertEquals(0.0, pieces[0][0].x, 1e-6)
        assertEquals(10.0 - 1.8 / 2, pieces[0][1].x, 1e-6)
        assertEquals(10.0 + 1.8 / 2, pieces[1][0].x, 1e-6)
        assertEquals(20.0, pieces[1][1].x, 1e-6)

        // Active route crossing at x = 5 and through room at x = 14 opens the route's path and suppresses the blocking
        // room
        val routePts = listOf(XYL(5.0, -3.0, 0.0), XYL(5.0, 3.0, 0.0), XYL(14.0, 3.0, 0.0), XYL(14.0, -3.0, 0.0))
        val activeRoute =
            StationRouter.Route(
                points = routePts,
                nodes = listOf(0, 1, 5, 4),
                length = 21,
                seconds = 16,
                steps =
                    listOf(
                        Step(StepKind.WALK, 0, 3, 0.0, 0.0, null, 21, 16, "Walk"),
                        Step(StepKind.ARRIVE, 3, 3, 0.0, 0.0, null, 0, 0, "Arrive"),
                    ),
                dists = listOf(0.0, 6.0, 15.0, 21.0),
                edges = listOf(-1, -1, -1),
                fromDist = 0.0,
                toDist = 0.0,
            )
        // The way opens the wall where it goes through, and what the wall still hides is told with it.
        val walk = StationWalk.through(model.open(solid), activeRoute)
        val behind = listOf(1.0, 5.0, 10.0, 14.0, 18.0).map { XY(it, 4.0) }
        assertEquals(listOf(true, false, false, false, true), behind.map { walk.hides(XY(it.x, -4.0), it, 0.0) })
    }

    @Test
    fun pillarTopUsesOnlyMeasuredOverheadSurfacesAndRefusesGuesses() {
        val levels =
            listOf(
                Station3D.Level(-1.0, -4.5, "Underpass"),
                Station3D.Level(0.0, 0.0, "Platforms"),
                Station3D.Level(1.0, 6.0, "Bridge"),
            )
        val shellMesh =
            listOf(
                Station3D.ShellMesh(
                    kind = "roof",
                    name = "SlopedCanopy",
                    positions = doubleArrayOf(0.0, 0.0, 7.0, 10.0, 0.0, 9.0, 0.0, 10.0, 7.0),
                    indices = intArrayOf(0, 1, 2),
                ),
            )
        val slabs =
            listOf(
                StationSolid.Slab(0.0, 0.0, listOf(rect(-10.0, -10.0, 80.0, 80.0))),
                StationSolid.Slab(1.0, 6.0, listOf(rect(20.0, 0.0, 30.0, 10.0))),
            )
        val shell =
            listOf(
                StationSolid.Shell(
                    kind = "roof",
                    ring = rect(40.0, 0.0, 60.0, 20.0),
                    base = 5.2,
                    top = 5.7,
                    name = "Deck",
                    holes = listOf(rect(46.0, 6.0, 54.0, 14.0)),
                ),
            )
        val pillars =
            listOf(
                StationSolid.AvRing(-1.0, rect(1.0, 1.0, 2.0, 2.0), top = null), // underground -> ceiling
                StationSolid.AvRing(0.0, rect(12.0, 1.0, 13.0, 2.0), top = 6.4), // explicit AV top
                StationSolid.AvRing(
                    0.0,
                    rect(2.0, 2.0, 3.0, 3.0),
                    top = null,
                ), // under SlopedCanopy at cx=2.5 -> z = 7.0 + 0.25*2 = 7.5
                StationSolid.AvRing(
                    0.0,
                    rect(24.0, 4.0, 25.0, 5.0),
                    top = null,
                ), // under level-1 slab -> 6.0 - 0.4 = 5.6
                StationSolid.AvRing(0.0, rect(42.0, 2.0, 43.0, 3.0), top = null), // under solid.shell Deck -> 5.2
                StationSolid.AvRing(
                    0.0,
                    rect(49.0, 9.0, 50.0, 10.0),
                    top = null,
                ), // inside Deck's courtyard hole -> null!
                StationSolid.AvRing(
                    0.0,
                    rect(70.0, 70.0, 71.0, 71.0),
                    top = null,
                ), // open sky -> null (never guessed 4.6 m)!
            )
        val solid =
            emptySolid(
                levels,
                slabs = slabs,
                shell = shell,
                av = StationSolid.Av(emptyList(), emptyList(), pillars, emptyList()),
            )
        val model = emptyModel(levels, shellMesh = shellMesh)

        // Verify the first-person scene builds zero geometry around the unmeasured open-sky pillar at (70..71, 70..71)
        val scene = stationScene(model.open(solid), StationPalette.LIGHT, buildings = false)
        assertFalse(hasVertexNear(scene.pov, 70.5, -70.5, 2.0))
        assertFalse(hasVertexNear(scene.pov, 49.5, -9.5, 0.8)) // under the courtyard's open sky
        assertEquals(6.4, maxYNear(scene.pov, 12.5, -1.5, 0.8), 1e-4)
        assertEquals(7.5, maxYNear(scene.pov, 2.5, -2.5, 0.8), 1e-4)
        assertEquals(5.2, maxYNear(scene.pov, 42.5, -2.5, 0.8), 1e-4)
    }

    @Test
    fun firstPersonPointShopsDoNotCollideAcrossLevelsOrMountOnPillars() {
        val levels =
            listOf(
                Station3D.Level(-2.0, -9.0, "L-2"),
                Station3D.Level(-1.0, -4.5, "L-1"),
                Station3D.Level(0.0, 0.0, "L0"),
            )
        // Identical wall geometry on -2 and -1 (both become segment #0 in their respective level SegGrid)
        val walls =
            listOf(
                StationSolid.Wall(-2.0, -9.0, listOf(XY(0.0, 0.0), XY(12.0, 0.0)), "wall"),
                StationSolid.Wall(-1.0, -4.5, listOf(XY(0.0, 0.0), XY(12.0, 0.0)), "wall"),
            )
        // A pillar at x = 30..32 on level 0 (under a roof so pillar renders, but point-shop must NOT mount on pillar!)
        val pillar = StationSolid.AvRing(0.0, rect(30.0, 0.0, 32.5, 2.5), top = 5.0)
        val pins =
            listOf(
                StationSolid.Pin(-2.0, -9.0, 6.0, 1.2, "Bakery -2", "food"),
                StationSolid.Pin(-1.0, -4.5, 6.0, 1.2, "Bakery -1", "food"),
                StationSolid.Pin(0.0, 0.0, 31.2, 3.2, "Pillar Kiosk", "shop"),
            )
        val room = StationSolid.Room(-1.0, -4.5, rect(20.0, 2.0, 25.0, 6.0), "Pharmacy", "service", 3.0)
        val solid =
            emptySolid(
                levels,
                walls = walls,
                rooms = listOf(room),
                pins = pins,
                av = StationSolid.Av(emptyList(), emptyList(), listOf(pillar), emptyList()),
            )
        val mesh = stationScene(emptyModel(levels).open(solid), StationPalette.LIGHT, buildings = false).pov

        // Count vertices with StationMat.SHOP (id == 4): each 4 m point-shop wall emits 1 quad = 6 vertices;
        // room is "service" (also StationMat.SHOP), located around x = 20..25.
        var shopLv2 = 0
        var shopLv1At6 = 0
        var shopOnPillar = 0
        var maxRoomCapY = Double.NEGATIVE_INFINITY
        for (i in 0 until mesh.vertexCount) {
            val o = i * MeshData.STRIDE
            val x = mesh.data[o].toDouble()
            val y = mesh.data[o + 1].toDouble()
            val lvLo = mesh.data[o + 10].toDouble()
            val matId = floor(mesh.data[o + 12].toDouble() + 0.01).toInt()
            if (matId == StationMat.SHOP) {
                if (abs(lvLo - (-2.0)) < 1e-3 && x in 3.5..8.5) shopLv2++
                if (abs(lvLo - (-1.0)) < 1e-3 && x in 3.5..8.5) shopLv1At6++
                if (abs(lvLo - 0.0) < 1e-3 && x > 28.0) shopOnPillar++
            }
            // The two ceiling triangles have vertices at the four corners only.
            if (
                x in 20.0..25.0 &&
                    -mesh.data[o + 2].toDouble() in 2.0..6.0 &&
                    mesh.data[o + 4] < -0.99f &&
                    abs(lvLo + 1.0) < 1e-3
            ) {
                maxRoomCapY = maxOf(maxRoomCapY, y)
            }
        }
        assertEquals(6, shopLv2)
        assertEquals(6, shopLv1At6)
        assertEquals(0, shopOnPillar)
        // Room ceiling cap sits 2 cm below level ceiling (-4.5 + 3.4 = -1.1) so it never Z-fights with StationMat.CEIL
        assertEquals(-4.5 + 3.4 - 0.02, maxRoomCapY, 1e-3)

        // When a station has floor slabs, point-pins on an unfloored upper deck do not dangle in mid-air in first
        // person,
        // while pins standing on an actual floor slab still render
        val slabs = listOf(StationSolid.Slab(0.0, 0.0, listOf(rect(0.0, 0.0, 20.0, 20.0))))
        val levelsWithRoofDeck = levels + Station3D.Level(2.0, 8.2, "Roof deck")
        val deckPins =
            listOf(
                StationSolid.Pin(0.0, 0.0, 10.0, 10.0, "Platform Kiosk", "shop"),
                StationSolid.Pin(2.0, 8.2, 10.0, 10.0, "Floating Take Away", "food"),
            )
        val sceneWithDeckPin =
            stationScene(
                emptyModel(levelsWithRoofDeck).open(emptySolid(levelsWithRoofDeck, slabs = slabs, pins = deckPins)),
                StationPalette.LIGHT,
                buildings = false,
            )
        assertTrue("Floored level-0 pin should render in POV", maxYOnLevel(sceneWithDeckPin.pov, 0.0) > 1.5)
        assertEquals(
            "Unfloored level-2 pin must not float in POV",
            Double.NEGATIVE_INFINITY,
            maxYOnLevel(sceneWithDeckPin.pov, 2.0),
            1e-6,
        )
        assertTrue("Overhead view still retains all point pins", maxYOnLevel(sceneWithDeckPin.over, 2.0) > 8.2)
    }

    // MARK: Props (LOD squash, underground ceiling clearance, A|B sector disambiguation, thread safety)

    @Test
    fun propsSquashOverheadFitUndergroundCeilingsAndSplitMeasuredSectorFaces() {
        val levels = listOf(Station3D.Level(-1.0, -5.0, "Under"), Station3D.Level(0.0, 0.0, "Platforms"))
        // Low ceiling above -1: level 0 slab over it gives roomHeight = 0.0 - (-5.0) - 0.4 - 0.05 = 4.55 -> capped to
        // 3.4;
        // add a mezzanine at -2.0 so roomHeight(-1) = -2.0 - (-5.0) - 0.4 - 0.05 = 2.55 m!
        val tightLevels =
            listOf(
                Station3D.Level(-1.0, -5.0, "Under"),
                Station3D.Level(-0.5, -2.0, "Mezz"),
                Station3D.Level(0.0, 0.0, "Platforms"),
            )
        val slabs =
            listOf(
                StationSolid.Slab(-1.0, -5.0, listOf(rect(-20.0, -20.0, 20.0, 20.0))),
                StationSolid.Slab(-0.5, -2.0, listOf(rect(-20.0, -20.0, 20.0, 20.0))),
            )
        val spans =
            listOf(
                Station3D.SectorSpan("1", "A", XY(0.0, 10.0), XY(0.0, 50.0)),
                Station3D.SectorSpan("1", "B", XY(0.0, -50.0), XY(0.0, -10.0)),
            )
        val props =
            listOf(
                Station3D.Prop(
                    "sector-sign",
                    XY(0.0, 0.0),
                    0.0,
                    ref = "1",
                    name = "A|B",
                    mount = "hang",
                    heading = 0.0,
                ),
                Station3D.Prop(
                    "sector-sign",
                    XY(10.0, 0.0),
                    0.0,
                    ref = "99",
                    name = "A|B",
                    mount = "hang",
                    heading = 0.0,
                ),
                Station3D.Prop("clock", XY(0.0, 5.0), -1.0, heading = 0.0),
                Station3D.Prop("sector-sign", XY(4.0, 5.0), -1.0, ref = "1", name = "A", mount = "hang", heading = 0.0),
                Station3D.Prop("ticket-machine", XY(-4.0, 0.0), 0.0, heading = 90.0),
                Station3D.Prop("meeting-point", XY(-8.0, 0.0), 0.0),
            )
        val model = emptyModel(tightLevels, props = props, sectorSpans = spans)
        val solid = emptySolid(tightLevels, slabs = slabs)

        /** What [shown] add to the station without anything in it. */
        fun of(shown: List<Station3D.Prop>, pov: Boolean): MeshData {
            fun build(props: List<Station3D.Prop>) =
                stationScene(model.copy(props = props).open(solid), StationPalette.LIGHT, buildings = false).let {
                    if (pov) it.pov else it.over
                }
            val bare = build(emptyList()).data.toList().chunked(MeshData.STRIDE).toSet()
            val more = build(shown).data.toList().chunked(MeshData.STRIDE).filter { it !in bare }
            return MeshData(more.flatten().toFloatArray(), more.size)
        }
        val overMesh = of(props, pov = false)
        val povMesh = of(props, pov = true)

        // Overhead omits sub-pixel UNLIT letter dots and clock hands, and squashes heights above floor 0 by 2.2
        assertEquals(0, countMat(overMesh, StationMat.UNLIT))
        assertTrue(countMat(povMesh, StationMat.UNLIT) > 30)
        assertEquals(maxYOnLevel(povMesh, 0.0) / 2.2, maxYOnLevel(overMesh, 0.0), 1e-3)

        // Under the mezzanine a passage is 2.55 m high: a hanging sign and a clock never poke through its ceiling
        val maxUnderY = maxYOnLevel(povMesh, -1.0)
        assertTrue("Expected underground props <= -2.45, got $maxUnderY", maxUnderY <= -2.45 + 1e-3)

        // "A|B" on platform 1, whose sectors are known, has one letter a face: A towards the north, B to the south
        val known = of(listOf(props[0]), pov = true)
        assertTrue(
            countMat(known, StationMat.UNLIT) in 12 until countMat(of(listOf(props[1]), pov = true), StationMat.UNLIT),
        )
        val onlyA = of(listOf(props[0].copy(name = "A")), pov = true)
        assertEquals(
            countUnlitWithWorldZSign(onlyA, negativeZ = true),
            countUnlitWithWorldZSign(known, negativeZ = true),
        )
        assertNotEquals(
            countUnlitWithWorldZSign(known, negativeZ = true),
            countUnlitWithWorldZSign(known, negativeZ = false),
        )
    }

    // MARK: Geometry (triangulation, hole bridging, connectors, routes)

    @Test
    fun triangulateHandlesDuplicatesCollinearEdgesAndCourtyardHoles() {
        // Concave U-shape with consecutive duplicate vertices and a collinear midpoint
        val uRing =
            listOf(
                XY(0.0, 0.0),
                XY(5.0, 0.0),
                XY(10.0, 0.0),
                XY(10.0, 0.0),
                XY(10.0, 10.0),
                XY(7.0, 10.0),
                XY(7.0, 3.0),
                XY(3.0, 3.0),
                XY(3.0, 10.0),
                XY(3.0, 10.0),
                XY(0.0, 10.0),
                XY(0.0, 0.0),
            )
        val tris = stationPolygon(uRing).triangles
        fun point(i: Int) = XY(tris[i].toDouble(), tris[i + 1].toDouble())
        assertTrue(tris.isNotEmpty() && tris.size % 6 == 0)
        var uArea = 0.0
        for (i in tris.indices step 6) {
            val a = point(i + 0)
            val b = point(i + 2)
            val c = point(i + 4)
            uArea += abs((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)) * 0.5
        }
        // 10×10 minus 4×7 notch = 100 - 28 = 72
        assertEquals(72.0, uArea, 1e-6)

        // Outer 20×20 square (area 400) minus two inner courtyard holes (6×6 = 36 and 4×4 = 16) -> net top area 348
        val outer = rect(0.0, 0.0, 20.0, 20.0)
        val holes = listOf(rect(2.0, 2.0, 8.0, 8.0), rect(12.0, 12.0, 16.0, 16.0))
        val top = stationPolygon(outer, holes).triangles
        val topArea =
            top.toList().chunked(6).sumOf { t ->
                abs((t[2] - t[0]) * (t[5] - t[1]) - (t[4] - t[0]) * (t[3] - t[1])) * 0.5
            }
        assertEquals(348.0, topArea, 1e-4)
    }

    @Test
    fun escalatorChevronsSegmentedLiftsAndRouteMeshes() {
        val levels =
            listOf(
                Station3D.Level(-2.0, -9.0, "L-2"),
                Station3D.Level(-1.0, -4.5, "L-1"),
                Station3D.Level(0.0, 0.0, "L0"),
            )
        val connectors =
            listOf(
                StationSolid.Connector(
                    kind = "escalator",
                    pts = listOf(StationSolid.P3(0.0, 0.0, -4.5), StationSolid.P3(8.0, 0.0, 0.0)),
                    width = 1.0,
                    dir = "up",
                    levels = listOf(-1.0, 0.0),
                    steep = false,
                    steps = null,
                    xy = null,
                    zs = emptyList(),
                ),
                StationSolid.Connector(
                    kind = "elevator",
                    pts = emptyList(),
                    width = 2.0,
                    dir = null,
                    levels = listOf(-2.0, -1.0, 0.0),
                    steep = false,
                    steps = null,
                    xy = XY(20.0, 10.0),
                    zs = listOf(-9.0, -4.5, 0.0),
                ),
            )
        val solid =
            emptySolid(
                levels,
                slabs = listOf(StationSolid.Slab(0.0, 0.0, listOf(rect(-5.0, -5.0, 30.0, 20.0)))),
                connectors = connectors,
            )
        val model = emptyModel(levels)
        val scene = stationScene(model.open(solid), StationPalette.LIGHT, buildings = false)
        assertMeshInvariants(scene.main, "main")
        assertMeshInvariants(scene.over, "over")
        assertMeshInvariants(scene.pov, "pov")

        // Multi-floor lift shaft has lower storey tagged (-2..-1) and upper storey tagged (-1..0), so focusing -1 lifts
        // the upper storey
        var hasLowerSeg = false
        var hasUpperSeg = false
        for (v in 0 until scene.over.vertexCount) {
            val o = v * MeshData.STRIDE
            val x = scene.over.data[o]
            if (x in 18.9f..21.1f) {
                val lo = scene.over.data[o + 10]
                val hi = scene.over.data[o + 11]
                if (abs(lo - (-2f)) < 1e-3f && abs(hi - (-1f)) < 1e-3f) hasLowerSeg = true
                if (abs(lo - (-1f)) < 1e-3f && abs(hi - 0f) < 1e-3f) hasUpperSeg = true
            }
        }
        assertTrue(hasLowerSeg && hasUpperSeg)

        // Route mesh (tube + floorLine)
        val fModel = StationRouterTest.F
        val r =
            fModel.rules.route(
                Endpoint.Entrance("Station square"),
                Endpoint.Stop(StopRef("0000001", "1")),
                Prefs(day = StationRouterTest.DAY),
            )!!
        val tube = StationWalk(fModel, r).mesh(StationPalette.LIGHT, step = 0, done = 4.0, firstPerson = false)
        // The default route and its destination share a colour. Use a unique one to isolate
        // the destination's vertices from the nearby stair and its arrowheads.
        val palette = StationPalette.LIGHT.copy(end = 0xFF31C8F9.toInt())
        val tape = StationWalk(fModel, r).mesh(palette, step = 0, done = 0.0, firstPerson = true)
        assertMeshInvariants(tube, "routeTube")
        assertMeshInvariants(tape, "floorLine")
        assertTrue(countMat(tube, StationMat.CASE) > 0)
        assertTrue(countMat(tube, StationMat.GLOW) > 0)

        // First-person arrival stays a flat floor disc (never a tall post blocking the eye), while overhead keeps its
        // tall arrival pin
        val endPt = r.points.last()
        val endZ = fModel.z(endPt.level)
        val endColor = palette.end
        var maxPovEndY = Double.NEGATIVE_INFINITY
        for (v in 0 until tape.vertexCount) {
            val o = v * MeshData.STRIDE
            // A stair terminates at this stop. Its raised ribbon is not part of the arrival disc.
            val isArrival =
                (0..2).all { c ->
                    abs(tape.data[o + 6 + c] * 255 - ((endColor ushr (16 - 8 * c)) and 255)) < 0.5f
                }
            if (isArrival && hypot(tape.data[o].toDouble() - endPt.x, tape.data[o + 2].toDouble() + endPt.y) < 0.7) {
                assertTrue(tape.data[o + 1].toDouble() in (endZ + 0.01)..(endZ + 0.15))
                maxPovEndY = maxOf(maxPovEndY, tape.data[o + 1].toDouble())
            }
        }
        var maxOverEndY = Double.NEGATIVE_INFINITY
        for (v in 0 until tube.vertexCount) {
            val o = v * MeshData.STRIDE
            if (hypot(tube.data[o].toDouble() - endPt.x, tube.data[o + 2].toDouble() + endPt.y) < 1.2) {
                maxOverEndY = maxOf(maxOverEndY, tube.data[o + 1].toDouble())
            }
        }
        assertTrue(
            "POV arrival disc must remain flat near floor ($endZ), got $maxPovEndY",
            maxPovEndY in (endZ + 0.01)..(endZ + 0.15),
        )
        assertTrue("Overhead route must keep tall arrival pin (>4 m), got $maxOverEndY", maxOverEndY > endZ + 4.0)
    }

    @Test
    fun bentUndergroundRampBuildsGroundedChuteSoffitsHandrailsAndTightFloorHole() {
        val levels =
            listOf(
                Station3D.Level(-1.0, -5.0, "Passage"),
                Station3D.Level(0.0, 0.0, "Platforms"),
            )
        val slabs =
            listOf(
                StationSolid.Slab(-1.0, -5.0, listOf(rect(-10.0, -10.0, 10.0, 10.0))),
                StationSolid.Slab(0.0, 0.0, listOf(rect(-10.0, -10.0, 50.0, 20.0))),
            )
        // Multi-segment bent underground-to-surface ramp matching Bern's dogleg geometry
        val ramp =
            StationSolid.Connector(
                kind = "ramp",
                pts =
                    listOf(
                        StationSolid.P3(0.0, 0.0, -5.0),
                        StationSolid.P3(10.0, 0.0, -3.6),
                        StationSolid.P3(18.0, 3.0, -2.5),
                        StationSolid.P3(36.0, 9.0, 0.0),
                    ),
                width = 3.0,
                dir = null,
                levels = listOf(-1.0, 0.0),
                steep = false,
                steps = null,
                xy = null,
                zs = emptyList(),
            )
        val solid = emptySolid(levels, slabs = slabs, connectors = listOf(ramp))
        val model = emptyModel(levels)

        val scene = stationScene(model.open(solid), StationPalette.LIGHT, buildings = false)
        assertMeshInvariants(scene.main, "ramp.main")
        assertMeshInvariants(scene.pov, "ramp.pov")
        assertMeshInvariants(scene.lines, "ramp.lines", triangles = false)

        // Ramp main body has underside normals (< -0.8) and structural side fascias (not just a 0-thickness ribbon)
        var hasUnderside = false
        var hasSideFascia = false
        for (v in 0 until scene.main.vertexCount) {
            val o = v * MeshData.STRIDE
            val ny = scene.main.data[o + 4]
            if (ny < -0.8f) hasUnderside = true
            if (abs(ny) < 0.2f) hasSideFascia = true
        }
        assertTrue("Ramp must emit a solid underside soffit in main mesh", hasUnderside)
        assertTrue("Ramp must emit structural side fascias/kerbs in main mesh", hasSideFascia)

        // POV chute retaining walls are cast concrete staying flush below the upper landing (<= -0.01 m) with handrails
        // above
        var concreteVerts = 0
        var maxConcreteY = Double.NEGATIVE_INFINITY
        var maxHandrailY = Double.NEGATIVE_INFINITY
        for (v in 0 until scene.pov.vertexCount) {
            val o = v * MeshData.STRIDE
            val x = scene.pov.data[o].toDouble()
            val y = scene.pov.data[o + 1].toDouble()
            val matId = floor(scene.pov.data[o + 12].toDouble() + 0.01).toInt()
            if (x in 1.0..37.0) {
                if (matId == StationMat.CONCRETE) {
                    concreteVerts++
                    maxConcreteY = maxOf(maxConcreteY, y)
                }
                if (matId == StationMat.PLAIN && y > 0.5) {
                    maxHandrailY = maxOf(maxHandrailY, y)
                }
            }
        }
        assertTrue("Expected cast-concrete retaining cheek walls on underground ramp chute", concreteVerts >= 24)
        assertTrue(
            "Chute retaining walls must finish flush under upper slab (<= -0.01), got $maxConcreteY",
            maxConcreteY <= -0.01,
        )
        assertTrue(
            "Ramp handrail should rise cleanly to ~0.96 m at upper landing, got $maxHandrailY",
            maxHandrailY in 0.85..1.05,
        )

        // Upper slab (level 0) emits an underside concrete soffit at s.z - t; lowest basement slab (-1) omits
        // unreachable soffit
        val soffits = scene.fills.filter { it.underside }
        assertEquals(1, soffits.size)
        assertEquals(StationMat.CONCRETE, soffits[0].mat)
        assertEquals(Fill.FIRST_PERSON, soffits[0].mode)
        assertEquals(-0.4f, soffits[0].y, 1e-4f)
    }

    // MARK: Shader & StationFrame contracts

    @Test
    fun shadersAndFrameMeetGles20Contract() {
        val vs = StationRenderer.VERTEX
        val fs = StationRenderer.FRAGMENT

        for (attr in listOf("aPos", "aNor", "aCol", "aLv", "aMat", "aAux")) {
            assertTrue("Missing attribute $attr", Regex("""attribute\s+\w+\s+$attr\s*;""").containsMatchIn(vs))
        }
        for (uni in listOf("uMVP", "uStretch", "uOffset", "uFocus", "uRot")) {
            assertTrue("Missing VS uniform $uni", Regex("""uniform\s+\w+\s+$uni\s*;""").containsMatchIn(vs))
        }
        for (uni in listOf("uPass", "uAlpha", "uEye", "uFog", "uFogColor", "uXray", "uXrayR", "uHemi", "uSun")) {
            assertTrue("Missing FS uniform $uni", Regex("""uniform\s+\w+\s+$uni\s*;""").containsMatchIn(fs))
        }
        for (vary in listOf("vCol", "vNor", "vWorld", "vMat", "vAux")) {
            assertTrue("Missing VS varying $vary", Regex("""varying\s+\w+\s+$vary\s*;""").containsMatchIn(vs))
            assertTrue("Missing FS varying $vary", Regex("""varying\s+\w+\s+$vary\s*;""").containsMatchIn(fs))
        }
        assertTrue(fs.contains("#ifdef GL_FRAGMENT_PRECISION_HIGH"))
        assertTrue(fs.contains("precision mediump float;"))
        assertBalancedDelimiters(vs, "VERTEX")
        assertBalancedDelimiters(fs, "FRAGMENT")

        // Strict GLSL ES 1.00 check: neither shader uses int variables or loops, so every standalone numeric literal
        // must be a float
        val codeOnly =
            (vs + "\n" + fs)
                .lines()
                .map { it.substringBefore("//") }
                .filter { !it.trimStart().startsWith("#") }
                .joinToString("\n")
        val numbers =
            Regex("""(?<![A-Za-z_.\d])\d+(?:\.\d*)?(?:[eE][+-]?\d+)?(?![A-Za-z_.\d])""")
                .findAll(codeOnly)
                .map { it.value }
                .toList()
        assertTrue(numbers.isNotEmpty())
        for (lit in numbers) {
            assertTrue("Bare integer literal '$lit' in GLSL ES 1.00 shader", '.' in lit || 'e' in lit || 'E' in lit)
        }

        // StationFrame equality & hashCode across all fields
        val cam = StationCamera(1.0, 2.0, 3.0, 40.0, 0.5, 0.7, 45.0)
        val f1 =
            StationFrame(
                camera = cam,
                stretch = 2.2f,
                focusLo = -1f,
                focusHi = 0f,
                buildings = true,
                walker = doubleArrayOf(1.0, 2.0, 0.0),
                background = 0xFF112233.toInt(),
                fogNear = 16f,
                fogFar = 90f,
                xray = floatArrayOf(1f, 2f, 3f),
                xrayRadius = 9f,
                here = doubleArrayOf(4.0, 5.0, 0.0),
                walkerHeading = 1.2f,
            )
        val f2 =
            f1.copy(
                walker = doubleArrayOf(1.0, 2.0, 0.0),
                xray = floatArrayOf(1f, 2f, 3f),
                here = doubleArrayOf(4.0, 5.0, 0.0),
            )
        assertEquals(f1, f2)
        assertEquals(f1.hashCode(), f2.hashCode())
        assertNotEquals(f1, f1.copy(xrayRadius = 0f))
        assertNotEquals(f1.hashCode(), f1.copy(focusHi = 1f).hashCode())
    }

    // MARK: Real station integration invariants (Bern & Zürich HB)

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
    fun realBernAndZurichBuildCleanlyWithShellMeshAndInvariants() {
        val dir = stationsDir()
        assumeTrue("stations3d not found", dir != null)
        for (key in listOf("bern", "zurich")) {
            val jsFile = File(dir, "$key.js")
            val solidFile = File(dir, "$key.solid.js")
            if (!jsFile.isFile || !solidFile.isFile) continue
            val model = StationScript.model(jsFile.readText(), solid = solidFile.readText())
            if (key == "bern") {
                assertTrue("Bern must parse swissBUILDINGS3D shellMesh entries", model.shellMesh.isNotEmpty())
            }
            val withoutBld = stationScene(model, StationPalette.LIGHT, buildings = false)
            val withBld = stationScene(model, StationPalette.DARK, buildings = true)
            assertEquals(0, withoutBld.shell.vertexCount)
            assertTrue("$key buildings shell must not be empty", withBld.shell.vertexCount > 0)
            if (key == "bern") {
                assertTrue("Bern shellMesh should add >5000 vertices", withBld.shell.vertexCount > 5000)
            }
            assertTrue(withBld.main.vertexCount > 1000)
            assertTrue(withBld.over.vertexCount > 1000)
            assertTrue(withBld.pov.vertexCount > 1000)
            assertTrue(withBld.lines.vertexCount > 500 && withBld.lines.vertexCount % 2 == 0)

            assertMeshInvariants(withBld.main, "$key.main")
            assertMeshInvariants(withBld.over, "$key.over")
            assertMeshInvariants(withBld.pov, "$key.pov")
            assertMeshInvariants(withBld.lines, "$key.lines", triangles = false)
            assertMeshInvariants(withBld.shell, "$key.shell")
            val fillVerts = withBld.fillData.size / MeshData.STRIDE
            assertEquals(fillVerts * MeshData.STRIDE, withBld.fillData.size)
            assertMeshInvariants(MeshData(withBld.fillData, fillVerts), "$key.fills")
            assertEquals(fillVerts, withBld.fills.sumOf { it.count })
            for (fl in withBld.fills) {
                assertTrue(fl.first >= 0 && fl.count > 0 && fl.count % 3 == 0 && fl.first + fl.count <= fillVerts)
            }

            if (key == "bern") {
                // Exact probe12 step-free route (platform 1/2 -> ramp down -> right turn into main underpass -> ramp up
                // to platform 8)
                val probeRoute =
                    requireNotNull(
                        model.rules.route(
                            Endpoint.Position(XY(-5.0, 18.0), 0.0),
                            Endpoint.Stop(StopRef("8507000", "8")),
                            Prefs(stepFree = true, day = "2026-12-17"),
                        ),
                    )
                val underStepIdx =
                    probeRoute.steps.indexOfFirst {
                        it.kind == StepKind.WALK && abs(it.level - (-1.0)) < 0.2 && it.turn == StationRouter.Turn.RIGHT
                    }
                assertTrue("Expected Bern level -1 right-turn walk step", underStepIdx > 0)
                val walk = StationWalk.through(model, probeRoute)
                val clock = StationPlayClock(walk, firstPerson = true)
                val d0 = probeRoute.dists[probeRoute.steps[underStepIdx].from]
                val stand = clock.poseAt(requireNotNull(clock.pieceOf(underStepIdx)).jump)
                assertTrue(
                    "Bern underpass jump (${stand.along}) should step out of ramp pocket ($d0)",
                    stand.along > d0 + 1.0 && stand.along <= d0 + 3.6,
                )
                val ahead = clock.poseAt(clock.timeAtAlong(stand.along + 12.0))
                assertFalse(
                    "Bern right turn into main underpass must be unobstructed after jump",
                    walk.hides(stand.point.xy, ahead.point.xy, -1.0),
                )
                val povTape = walk.mesh(StationPalette.LIGHT, underStepIdx, stand.along, firstPerson = true)
                assertMeshInvariants(povTape, "bern.probe12.floorLine")
            }
        }
    }

    @Test
    fun floorsAreCalledWhatTheSignsCallThem() {
        val dir = stationsDir()
        assumeTrue("stations3d not found", dir != null)
        val model = StationScript.model(File(dir, "zurich.js").readText(), "zurich")
        // Platform 31 is on −4 of the signs, which the survey calls −5.
        val lowest = model.levels.single { it.name == "Löwenstrasse" }
        assertEquals("−4 · Löwenstrasse", formatFloorSlabLabel(lowest, "en"))
        assertEquals("−4 · Löwenstrasse", formatFloorChipLabel(lowest, "en"))
        assertEquals("−4", model.levels.tag(lowest.id))
        assertEquals("−1", model.levels.tag(-1.0))
        // (on the stairs between two floors the shared rules tell)
        val floors =
            listOf(Station3D.Level(-5.0, -16.0, "", number = -4.0), Station3D.Level(-4.0, -12.0, "", number = -3.5))
        assertEquals("−3.8", floors.tag(-4.6))
        fun stop(ref: String) = StationRouter.Endpoint.Stop(StationRouter.StopRef("8503000", ref))
        val day = StationRouter.Prefs(day = StationRouterTest.DAY)
        val route = requireNotNull(model.rules.route(stop("7"), stop("31"), day))
        assertEquals("−4", routeFloorChanges(route).last().toLevelTag)
        val rail = selectRailFloors(model.levels, route, focusLevel = null, indoorShown = null)
        assertEquals("−4", rail.last().tag)
        assertEquals("Level −4, Löwenstrasse", rail.last().displayName)
        val last = route.steps.indexOfLast { it.toLevel == lowest.id && it.level != lowest.id }
        val cue = requireNotNull(StationFirstPerson.cueAhead(route, route.dists[route.steps[last].from]))
        assertEquals(-4.0, cue.toNumber, 0.0)
    }

    /** Names, trains, coach doors and lift cabins come from the shared viewer; none of them may get lost on the way. */
    @Test
    fun allTheSharedViewerKnowsOfBernIsShown() {
        val dir = stationsDir()
        assumeTrue("stations3d not found", dir != null)
        val model = StationScript.model(File(dir, "bern.js").readText(), solid = File(dir, "bern.solid.js").readText())
        val way =
            requireNotNull(
                model.rules.route(
                    // (past lockers, tickets and toilets: only those within 35 m of the way have a name)
                    Endpoint.Position(XY(83.0, 63.0), 0.0),
                    Endpoint.Stop(StopRef("8507000", "8")),
                    Prefs(day = "2026-12-17"),
                    laid = true,
                ),
            )
        val scene = stationScene(model, StationPalette.LIGHT, buildings = false, route = way)
        val kinds = scene.labels.map { it.kind }.toSet()
        assertTrue("$kinds", kinds.containsAll(listOf("facility", "platform-sector", "platform", "level")))
        assertTrue("landmark" in stationScene(model, StationPalette.LIGHT, buildings = false).labels.map { it.kind })
        fun shown(train: List<SceneLabel>) =
            prepareDisplayLabels(
                sceneLabels = scene.labels,
                trainLabels = train,
                model = model,
                route = way,
                from = null,
                to = null,
                frameWhole = false,
                pov = false,
                language = "de",
            )
        val names = shown(emptyList())
        assertTrue(names.any { it.displayText in listOf("Billette", "Toiletten", "Schliessfächer", "Information") })
        assertTrue(names.any { it.visualKind == "sector" })

        val coaches =
            List(8) {
                StationTrain.Coach(
                    number = it + 1,
                    recommended = true,
                    sectors = listOf("ABCD".substring(it / 2, it / 2 + 1)),
                )
            }
        val own = requireNotNull(StationTrain.layout(model, "8", coaches, listOf("A", "B", "C", "D")))
        assertEquals(
            "a train names its own sectors",
            own.sectors.count { it.name.isNotEmpty() },
            shown(StationTrain.labels(model, own)).count { it.visualKind == "sector" && it.chosen },
        )

        val cabin = liftCar()
        assertMeshInvariants(cabin, "lift")
        assertTrue(
            "clear walls and solid ones",
            (0 until cabin.vertexCount).map { cabin.data[it * MeshData.STRIDE + 9] }.toSet().size > 1,
        )
        val two = MeshData.joined(listOf(cabin, cabin))
        assertEquals(2 * cabin.vertexCount, two.vertexCount)
        assertEquals(cabin.data[5], two.data[cabin.data.size + 5], 0f)
    }

    @Test
    fun onlyTrainsOnMetreGaugeAreNarrow() {
        val dir = stationsDir()
        assumeTrue("stations3d not found", dir != null)
        for ((key, narrow, wide) in listOf(Triple("chur", "10", "8"), Triple("bern", "21", "7"))) {
            val model = StationScript.model(File(dir, "$key.js").readText(), key)
            for ((ref, expected) in listOf(narrow to true, wide to false)) {
                val train = StationTrain.layout(model, ref, null, emptyList(), approx = true)
                assertEquals("$key $ref", expected, requireNotNull(train).narrow)
            }
        }
    }

    @Test
    fun aTrainOfBernStandsWhereTheWayEnds() {
        val dir = stationsDir()
        assumeTrue("stations3d not found", dir != null)
        val model = StationScript.model(File(dir, "bern.js").readText(), solid = File(dir, "bern.solid.js").readText())
        val way =
            requireNotNull(
                model.rules.route(
                    Endpoint.Position(XY(-5.0, 18.0), 0.0),
                    Endpoint.Stop(StopRef("8507000", "8")),
                    Prefs(day = "2026-12-17"),
                    laid = true,
                ),
            )

        // The usual train stands where the way ends, until the real one is known.
        val usual = StationTrain.others(model, way, own = null, rides = emptyList()).first()
        assertTrue(StationTrain.samePlatform("8", usual.ref))
        assertTrue(usual.cars.sumOf { it.s1 - it.s0 } <= 4 * StationTrain.COACH_M + 1.0)
        val coaches =
            List(8) {
                StationTrain.Coach(
                    number = it + 1,
                    recommended = true,
                    sectors = listOf("ABCD".substring(it / 2, it / 2 + 1)),
                )
            }
        val own = requireNotNull(StationTrain.layout(model, "8", coaches, listOf("A", "B", "C", "D")))
        assertTrue(StationTrain.others(model, way, own, emptyList()).none { StationTrain.samePlatform("8", it.ref) })

        // The way goes into the nearest door of a coach to board, and to none of a train on another platform.
        val door = requireNotNull(StationTrain.doorway(own, way, selected = null))
        assertTrue((door.spot - way.points.last().xy).length < 12.0)
        assertNull(
            StationTrain.doorway(requireNotNull(StationTrain.layout(model, "7", coaches, listOf("A"))), way, null),
        )
        val walk = StationWalk.through(model, way)
        for (pov in listOf(false, true)) {
            val bare = walk.mesh(StationPalette.LIGHT, null, 0.0, pov)
            val led = walk.mesh(StationPalette.LIGHT, null, 0.0, pov, door, own.level)
            assertMeshInvariants(led, "bern.door")
            assertTrue(led.vertexCount > bare.vertexCount)
        }
    }

    // MARK: Helpers

    private fun assertMeshInvariants(mesh: MeshData, label: String, triangles: Boolean = true) {
        assertEquals("$label data length", mesh.vertexCount * MeshData.STRIDE, mesh.data.size)
        if (triangles) assertEquals("$label triangle vertex multiple", 0, mesh.vertexCount % 3)
        val d = mesh.data
        for (i in 0 until mesh.vertexCount) {
            val o = i * MeshData.STRIDE
            for (k in 0 until MeshData.STRIDE) {
                assertTrue("$label vertex $i float $k not finite", d[o + k].isFinite())
            }
            val nx = d[o + 3].toDouble()
            val ny = d[o + 4].toDouble()
            val nz = d[o + 5].toDouble()
            val nl = sqrt(nx * nx + ny * ny + nz * nz)
            assertEquals("$label vertex $i normal unit length", 1.0, nl, 1e-2)
            for (c in 6..9) assertTrue("$label vertex $i rgba[$c] out of [0,1]", d[o + c] in -1e-4f..1.0001f)
            assertTrue("$label vertex $i lvLo <= lvHi", d[o + 10] <= d[o + 11] + 1e-4f)
            val matId = floor(d[o + 12].toDouble() + 0.01).toInt()
            assertTrue("$label vertex $i invalid mat $matId", matId in 0..9)
        }
    }

    private fun assertBalancedDelimiters(src: String, name: String) {
        var braces = 0
        var parens = 0
        for (ch in src) {
            when (ch) {
                '{' -> braces++
                '}' -> {
                    braces--
                    assertTrue("$name extra '}'", braces >= 0)
                }
                '(' -> parens++
                ')' -> {
                    parens--
                    assertTrue("$name extra ')'", parens >= 0)
                }
            }
        }
        assertEquals("$name unbalanced '{}'", 0, braces)
        assertEquals("$name unbalanced '()'", 0, parens)
    }

    private fun countMat(mesh: MeshData, id: Int): Int {
        var n = 0
        for (i in 0 until mesh.vertexCount) {
            if (floor(mesh.data[i * MeshData.STRIDE + 12].toDouble() + 0.01).toInt() == id) n++
        }
        return n
    }

    private fun countUnlitWithWorldZSign(mesh: MeshData, negativeZ: Boolean): Int {
        var n = 0
        for (i in 0 until mesh.vertexCount) {
            val o = i * MeshData.STRIDE
            if (floor(mesh.data[o + 12].toDouble() + 0.01).toInt() != StationMat.UNLIT) continue
            val wz = mesh.data[o + 2]
            if (if (negativeZ) wz < -0.01f else wz > 0.01f) n++
        }
        return n
    }

    private fun maxYOnLevel(mesh: MeshData, lv: Double): Double {
        var best = Double.NEGATIVE_INFINITY
        for (i in 0 until mesh.vertexCount) {
            val o = i * MeshData.STRIDE
            if (abs(mesh.data[o + 10].toDouble() - lv) < 1e-3) best = maxOf(best, mesh.data[o + 1].toDouble())
        }
        return best
    }

    private fun maxYNear(mesh: MeshData, wx: Double, wz: Double, r: Double): Double =
        (0 until mesh.vertexCount)
            .map { it * MeshData.STRIDE }
            .filter { hypot(mesh.data[it] - wx, mesh.data[it + 2] - wz) <= r }
            .maxOf { mesh.data[it + 1].toDouble() }

    private fun hasVertexNear(mesh: MeshData, wx: Double, wz: Double, r: Double): Boolean {
        for (i in 0 until mesh.vertexCount) {
            val o = i * MeshData.STRIDE
            if (hypot(mesh.data[o].toDouble() - wx, mesh.data[o + 2].toDouble() - wz) <= r) return true
        }
        return false
    }
}
