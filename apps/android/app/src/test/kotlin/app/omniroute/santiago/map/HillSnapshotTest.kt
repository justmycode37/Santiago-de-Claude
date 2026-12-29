package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.terrain.DemTile
import app.omniroute.santiago.terrain.Mercator
import app.omniroute.santiago.terrain.TerrainLayer
import app.omniroute.santiago.terrain.TileKey
import app.omniroute.santiago.terrain.TileXY
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.tracking.HillMap
import app.omniroute.santiago.tracking.LL
import app.omniroute.santiago.tracking.TestTrips
import app.omniroute.santiago.tracking.WalkGuidance
import app.omniroute.santiago.tracking.hillStart
import kante.v1.WalkStepKind
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.maplibre.android.tile.TileOperation
import org.maplibre.geojson.Feature
import org.maplibre.geojson.LineString
import org.maplibre.geojson.MultiLineString
import org.maplibre.geojson.Point

class HillSnapshotTest {
    @get:Rule val rules = SharedRules.use()

    private val p = LL(46.945, 7.44)
    private val q = LL(p.lat, 7.4426)
    private val tile = hillStreetTile(p)!!
    private val key = TileKey(TerrainLayer.ELEVATION, tile.parent(13))
    private val line = listOf(Point.fromLngLat(p.lon, p.lat), Point.fromLngLat(q.lon, q.lat))
    private val road = Feature.fromGeometry(LineString.fromLngLats(line)).apply { addStringProperty("class", "path") }

    @After fun reset() = HillLand.clear()

    @Test
    fun onlyRealPixelsAndCompleteStreetTiles() {
        assertNull(hillStreetTile(TestTrips.walkStart)) // 29 m from the north edge
        val dem = DemTile(key.tile, 512, FloatArray(512 * 512) { (it % 512).toFloat() })
        val centre = LL(Mercator.lat((key.tile.y + 0.5) / 8192), Mercator.lon((key.tile.x + 0.5) / 8192))
        assertEquals(255.5, dem.hillHeight(centre)!!, 0.00001)
        assertNull(dem.hillHeight(LL(centre.lat, Mercator.lon(key.tile.x / 8192.0))))
        assertNull(DemTile(key.tile, 128, FloatArray(128 * 128)).hillHeight(centre))
    }

    @Test
    fun onlyLoadedStreetLinesWithKnownClass() {
        assertNull(hillStreets(emptyList()))
        val multi = Feature.fromGeometry(MultiLineString.fromLngLats(listOf(line, line.reversed())))
        assertNull(hillStreets(listOf(road, multi)))
        multi.addStringProperty("class", "rail")
        assertEquals(1, hillStreets(listOf(road, multi))!!.size)
        multi.addStringProperty("class", "service")
        multi.addNumberProperty("layer", -1)
        val result = hillStreets(listOf(road, multi))!!
        assertEquals(listOf(false, true, true), result.map { it.separated })
        assertEquals(q, result.last().a)
        road.addStringProperty("subclass", "steps")
        assertTrue(hillStreets(listOf(road))!!.single().separated)
    }

    @Test
    fun aRisingGridNeedsAnUnbrokenStreetBehindAndAhead() {
        val dem = DemTile(key.tile, 512, FloatArray(512 * 512) { (it % 512).toFloat() })
        val walk = TestTrips.access().toBuilder().setGeometry(TestTrips.encode(listOf(p, q))).build()
        val behind =
            Feature.fromGeometry(LineString.fromLngLats(listOf(Point.fromLngLat(p.lon - 0.001, p.lat), line.first())))
                .apply { addStringProperty("class", "path") }
        fun cue(vararg roads: Feature) = hillStart(walk, HillMap(dem::hillHeight, { hillStreets(roads.toList()) }))
        assertNull(cue(road))
        assertEquals("Walk uphill", cue(behind, road))
        behind.addStringProperty("brunnel", "bridge")
        assertNull(cue(behind, road))
    }

    @Test
    fun requiresGpsParsedStreetsAndLocalLand() {
        val trip = TestTrips.journey().toBuilder()
        val leg = trip.getLegs(0)
        trip.setLegs(0, leg.toBuilder().setWalk(leg.walk.toBuilder().setGeometry(TestTrips.encode(listOf(p, q)))))
        val walk = WalkGuidance("Walk", 200, WalkStepKind.WALK_STEP_KIND_WALK, null, 200, 0, true)
        val state = FollowState(trip.build(), 0, null, null, gps = true, walk = walk)
        val snapshot = HillSnapshot()
        fun parsed(op: TileOperation) = snapshot.tile(op, tile.x, tile.y, 14, 0, 17, HillSnapshot.BASE)
        fun read() = snapshot.ready(17.0, { true }) { listOf(road) }
        snapshot.follow(state)
        parsed(TileOperation.EndParse)
        snapshot.ready(17.0, { true }) { error("No terrain") }
        HillLand.remember(key, byteArrayOf(1))
        snapshot.follow(state.copy(gps = false))
        read()
        assertNull(snapshot.map)
        snapshot.follow(state)
        parsed(TileOperation.Error)
        read()
        assertNull(snapshot.map)
        parsed(TileOperation.EndParse)
        snapshot.ready(17.0, { false }) { error("Off screen") }
        read()
        assertEquals(p, snapshot.map!!.streets(p)!!.single().a)
        assertNull(snapshot.map!!.streets(q))
        snapshot.follow(state.copy(walk = walk.copy(atHillStart = false)))
        assertNull(snapshot.map)
        snapshot.clear()
        snapshot.follow(state)
        assertFalse(snapshot.waiting)
    }

    @Test
    fun memoryIsBoundedAndCoarseTilesAreIgnored() {
        val coarse = TileKey(TerrainLayer.ELEVATION, key.tile.parent(12))
        HillLand.remember(coarse, byteArrayOf(1))
        assertNull(HillLand.get(coarse.tile))
        repeat(5) { HillLand.remember(TileKey(TerrainLayer.ELEVATION, TileXY(13, it, 2)), ByteArray(1024 * 1024)) }
        assertNull(HillLand.get(TileXY(13, 0, 2)))
        assertNotNull(HillLand.get(TileXY(13, 1, 2)))
    }
}
