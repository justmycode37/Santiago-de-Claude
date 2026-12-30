package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.SharedRules
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

private const val PA_SKI_LIST =
    """[{"id":"testhorn","n":"Testhorn/Nebenhorn","b":[6.99,45.99,7.02,46.02]},{"id":"other","n":"Other","b":[8.0,46.0,8.1,46.1]}]"""
private const val PA_BIKE_LIST = """[{"id":"bikehorn","n":"Bikehorn","b":[6.99,45.99,7.02,46.02]}]"""
private const val PA_SKI_AREA =
    """{"n":"Testhorn","b":[6.99,45.99,7.02,46.02],
 "lifts":[{"n":"Testhorn-Express","k":"gondola","c":[[7.0,46.0],[7.0,46.01]]}],
 "pistes":[{"n":"Blue 1","r":"1","d":"easy","c":[[7.0,46.01],[7.01,46.005],[7.0,46.0002]]}],
 "places":[{"n":"Hütte","k":"restaurant","c":[7.0,46.0052]}]}"""
private const val PA_BIKE_AREA =
    """{"n":"Bikehorn","b":[6.99,45.99,7.02,46.02],
 "lifts":[{"n":"Bikelift","k":"gondola","c":[[7.0,46.0],[7.0,46.01]]}],
 "trails":[{"n":"Flow","r":"","d":1,"c":[[7.005,46.003,1500.0],[7.005,46.008,1400.0]]},
           {"n":"","r":"","c":[[7.0125,46.015,1500.0],[7.0145,46.015,1500.0]]}]}"""

private fun at(lon: Double, lat: Double) = LngLat(lon, lat)

/**
 * Ski and bike buttons of a place card and a long press, and the handoff to the sheet (docs:
 * apps/web/src/extensions/ski, mtb index.ts).
 */
class PlaceActionsTest {
    @get:Rule val rules = SharedRules.use()

    private val skiAreas = parseAreaList(PA_SKI_LIST)
    private val skiLoaded = mapOf("testhorn" to parseArea(Sport.SKI, PA_SKI_AREA)!!)
    private val bikeAreas = parseAreaList(PA_BIKE_LIST)
    private val bikeLoaded = mapOf("bikehorn" to parseArea(Sport.BIKE, PA_BIKE_AREA)!!)

    // a pin at the lift's top, one far from every run in the box, and a start picked in the valley, outside the box
    private val onSlopes = at(7.0, 46.0098)
    private val offSlopes = at(7.019, 46.019)
    private val valley = at(7.2, 46.0)

    private fun ski(
        pos: LngLat,
        pin: Boolean,
        tripStart: LngLat? = null,
        you: LngLat? = null,
        loaded: Map<String, Area> = skiLoaded,
    ) = SportsPlaceActions.offered(Sport.SKI, skiAreas, loaded, pos, pin, tripStart, you)

    private fun bike(pos: LngLat, pin: Boolean, tripStart: LngLat? = null, you: LngLat? = null) =
        SportsPlaceActions.offered(Sport.BIKE, bikeAreas, bikeLoaded, pos, pin, tripStart, you)

    // ---- a place card (place.actions) ----

    @Test
    fun aPlaceInAnAreaGetsTheWayThereOnSkisOrByBike() {
        val s = ski(offSlopes, pin = false)
        assertEquals(listOf("Ski route"), s.map { it.label })
        assertEquals(listOf(TripRole.TO_PLACE), s.map { it.role })
        assertEquals("testhorn", s.single().areaId)
        assertFalse(s.single().bike)
        assertEquals("ski", s.single().addon)
        val b = bike(offSlopes, pin = false)
        assertEquals(listOf("Bike route"), b.map { it.label })
        assertTrue(b.single().bike)
        assertEquals("mtb", b.single().addon)
    }

    @Test
    fun aPlaceBeyondTheBoxAndItsMarginGetsNothing() {
        assertTrue(ski(at(8.5, 46.0), pin = false).isEmpty())
        assertTrue(ski(valley, pin = false).isEmpty())
        // a little outside the box is inside the margin (REACH_M, as MARGIN on the web)
        assertEquals(1, ski(at(7.0225, 46.0), pin = false).size)
        assertTrue(ski(at(7.03, 46.0), pin = false).isEmpty())
    }

    @Test
    fun aPlaceCardDoesNotAskWhereTheTripStartsOrWhereYouAre() {
        // (the web's place.actions has no such check: the sheet asks for a start)
        assertEquals(1, ski(offSlopes, pin = false, tripStart = valley, you = valley).size)
    }

    // ---- a long press (map.press) ----

    @Test
    fun aPinOnTheSlopesGetsSkiHereAndAStartOnSkis() {
        val s = ski(onSlopes, pin = true)
        assertEquals(listOf("Ski here", "Ski from here"), s.map { it.label })
        assertEquals(listOf(TripRole.TO_PLACE, TripRole.FROM_PLACE), s.map { it.role })
        assertTrue(s.all { it.areaId == "testhorn" && !it.bike })
    }

    @Test
    fun aPinNotWithinReachOfARunOrALiftGetsNothing() {
        assertTrue(ski(offSlopes, pin = true).isEmpty())
        // (areas not read: the router has nothing to walk to)
        assertTrue(ski(onSlopes, pin = true, loaded = emptyMap()).isEmpty())
        // a pin in no area
        assertTrue(ski(at(8.5, 46.0), pin = true).isEmpty())
    }

    @Test
    fun aPinGetsNothingWhenTheTripWouldStartOutsideTheArea() {
        // a start picked in the valley: core's To here plans the journey there
        assertTrue(ski(onSlopes, pin = true, tripStart = valley).isEmpty())
        // you at home, no trip start picked
        assertTrue(ski(onSlopes, pin = true, you = valley).isEmpty())
        // the trip's start counts before where you are
        assertEquals(2, ski(onSlopes, pin = true, tripStart = at(7.0, 46.001), you = valley).size)
        assertEquals(2, ski(onSlopes, pin = true, you = at(7.0, 46.001)).size)
        // nothing known of the start: asked next
        assertEquals(2, ski(onSlopes, pin = true).size)
    }

    @Test
    fun aBikePinIsAlongAGradedTrailNotAnUnratedTrack() {
        val b = bike(at(7.0052, 46.005), pin = true)
        assertEquals(listOf("Ride here", "Ride from here"), b.map { it.label })
        assertTrue(b.all { it.bike && it.areaId == "bikehorn" })
        // an unrated track in the box (not a trail the router walks to) and far from the lift's ends
        assertTrue(bike(at(7.0135, 46.015), pin = true).isEmpty())
        // a lift's end counts, as the web's nearTrails does
        assertEquals(2, bike(at(7.0, 46.0099), pin = true).size)
        assertTrue(bike(valley, pin = true).isEmpty())
        assertTrue(bike(at(7.0052, 46.005), pin = true, tripStart = valley).isEmpty())
    }

    // ---- the request ----

    @Test
    fun theRequestCarriesThePlaceAndANewIdEachTime() {
        val a = ski(offSlopes, pin = false).single()
        val r1 = a.request(offSlopes, "Hütte")
        val r2 = a.request(offSlopes, "Hütte")
        assertNotEquals(r1.id, r2.id)
        assertEquals(TripRole.TO_PLACE, r1.role)
        assertEquals(offSlopes, r1.to)
        assertEquals(offSlopes, r1.from)
        assertEquals("Hütte", r1.toTitle)
        assertFalse(r1.bike)
        assertFalse(r1.downOnly)
        assertEquals("testhorn", r1.areaId)
        val from = ski(onSlopes, pin = true)[1].request(onSlopes, "Dropped pin")
        assertEquals(TripRole.FROM_PLACE, from.role)
        assertEquals("Dropped pin", from.fromTitle)
        // a journey's request is as before
        assertEquals(
            TripRole.JOURNEY,
            SportsTripRequest(7, false, "testhorn", onSlopes, "a", offSlopes, "b", true).role,
        )
        assertTrue(SportsTripRequest.toPlace(true, onSlopes, "x").bike)
    }

    // ---- from the app's own files ----

    private val files =
        mapOf(
            "ski/areas.json" to PA_SKI_LIST,
            "ski/testhorn.json" to PA_SKI_AREA,
            "ski/other.json" to "{}",
            "mtb/areas.json" to PA_BIKE_LIST,
            "mtb/bikehorn.json" to PA_BIKE_AREA,
        )
    private val reads = ArrayList<String>()
    private val repo =
        SportsRepository(
            SportsSource { path ->
                reads.add(path)
                files[path]
            },
        )

    private fun labels(
        ski: Boolean,
        bike: Boolean,
        pos: LngLat,
        pin: Boolean,
        tripStart: LngLat? = null,
        you: LngLat? = null,
    ) = runBlocking { SportsPlaceActions.forPlace(repo, ski, bike, pos, pin, tripStart, you) }.map { it.label }

    @Test
    fun onlyTheAddOnsSwitchedOnAreAskedAndNothingMoreIsRead() {
        assertEquals(listOf("Ski route", "Bike route"), labels(ski = true, bike = true, pos = offSlopes, pin = false))
        assertEquals(listOf("Ski route"), labels(ski = true, bike = false, pos = offSlopes, pin = false))
        assertEquals(listOf("Bike route"), labels(ski = false, bike = true, pos = offSlopes, pin = false))
        assertTrue(labels(ski = false, bike = false, pos = offSlopes, pin = false).isEmpty())
        // a place card reads no area file, only the lists
        assertTrue(reads.none { it == "ski/testhorn.json" || it == "mtb/bikehorn.json" })
        assertTrue(labels(ski = true, bike = true, pos = at(8.5, 46.0), pin = false).isEmpty())
    }

    @Test
    fun aPinReadsTheAreasThatHoldItAndOffersBothSportsOnTheirOwnRules() {
        assertEquals(
            listOf("Ski here", "Ski from here", "Ride here", "Ride from here"),
            labels(ski = true, bike = true, pos = at(7.0, 46.0099), pin = true),
        )
        assertEquals(
            listOf("Ski here", "Ski from here"),
            labels(ski = true, bike = false, pos = at(7.0, 46.0099), pin = true),
        )
        assertTrue(labels(ski = true, bike = true, pos = valley, pin = true).isEmpty())
        // (an area of another box is not read for a pin elsewhere)
        assertTrue(reads.none { it == "ski/other.json" })
    }

    @Test
    fun aListThatCannotBeReadGivesNoButtons() {
        val empty = SportsRepository(SportsSource { null })
        assertTrue(runBlocking { SportsPlaceActions.forPlace(empty, true, true, onSlopes, true, null, null) }.isEmpty())
    }

    // ---- the sheet's side of the handoff ----

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private fun controller() = SportsController(Sport.SKI, repo, SportsStore(null), scope, null)

    private fun until(cond: () -> Boolean) = runBlocking { withTimeout(5000) { while (!cond()) delay(5) } }

    private fun ready(): SportsController = controller().also { c -> until { c.indexState == Load.READY } }

    @Test
    fun theWayToAPlaceOpensItsAreaWithTheEndSetAndAsksForTheStart() {
        val c = ready()
        val hut = at(7.0, 46.0099)
        assertTrue(c.openTrip(SportsTripRequest.toPlace(false, hut, "Hütte")))
        assertEquals("testhorn", c.open?.id)
        assertTrue(c.planning)
        assertEquals("Hütte", c.end!!.title)
        assertEquals(hut, c.end!!.at)
        assertNull(c.start)
        assertEquals(Side.START, c.picking)
        assertFalse(c.downOnly)
        // the start picked on the map: the route is worked out
        until { c.area != null }
        c.mapTap(at(7.0, 46.0001))
        until { !c.computing && c.start != null && (c.options.isNotEmpty() || c.note != null) }
        assertNull(c.picking)
        assertNotNull(c.start)
    }

    @Test
    fun theWayToAPlaceStartsFromYouWhenYouAreInTheArea() {
        val c = ready()
        c.updateUser(at(7.0, 46.0001))
        assertTrue(c.openTrip(SportsTripRequest.toPlace(false, at(7.0, 46.0099), "Hütte", areaId = "testhorn")))
        assertTrue(c.start!!.you)
        assertNull(c.picking)
        until { c.area != null && !c.computing && c.options.isNotEmpty() }
        assertEquals("Your position → Hütte", c.routeTitle())
    }

    @Test
    fun aFirstFixInTheAreaAfterwardsBecomesTheStart() {
        val c = ready()
        c.updateUser(valley)
        assertTrue(c.openTrip(SportsTripRequest.toPlace(false, at(7.0, 46.0099), "Hütte")))
        assertNull(c.start)
        assertEquals(Side.START, c.picking)
        c.updateUser(at(7.0, 46.0001))
        assertTrue(c.start!!.you)
        assertNull(c.picking)
        // a start picked by hand is never replaced by a later fix
        val d = ready()
        d.openTrip(SportsTripRequest.toPlace(false, at(7.0, 46.0099), "Hütte"))
        d.setEndpoint(Side.START, Endpoint("Elsewhere", at(7.01, 46.005)))
        d.updateUser(at(7.0, 46.0001))
        assertEquals("Elsewhere", d.start!!.title)
    }

    @Test
    fun theWayFromAPlaceSetsTheStartAndAsksForTheEnd() {
        val c = ready()
        c.updateUser(at(7.0, 46.0001)) // (you are there too: the place is the start all the same)
        assertTrue(c.openTrip(SportsTripRequest.fromPlace(false, at(7.0, 46.0099), "Dropped pin")))
        assertEquals("Dropped pin", c.start!!.title)
        assertFalse(c.start!!.you)
        assertNull(c.end)
        assertEquals(Side.END, c.picking)
        assertTrue(c.planning)
        assertTrue(c.options.isEmpty())
    }

    @Test
    fun aPlaceRouteAfterAJourneysWayStartsFresh() {
        val c = ready()
        c.openTrip(
            SportsTripRequest(1, false, "testhorn", at(7.0, 46.0), "Base", at(7.0, 46.0099), "Top", downOnly = true),
        )
        assertTrue(c.downOnly)
        c.openTrip(SportsTripRequest.toPlace(false, at(7.0, 46.0099), "Hütte"))
        assertFalse(c.downOnly)
        assertNull(c.start)
        assertEquals("Hütte", c.end!!.title)
        assertEquals(Side.START, c.picking)
    }

    @Test
    fun aJourneysWayOpensAsBeforeAndAPlaceOutsideEveryAreaIsRefused() {
        val c = ready()
        assertTrue(
            c.openTrip(
                SportsTripRequest(
                    1,
                    false,
                    "testhorn",
                    at(7.0, 46.0),
                    "Base",
                    at(7.0, 46.0099),
                    "Top",
                    downOnly = false,
                ),
            ),
        )
        assertEquals("Base → Top", c.routeTitle())
        assertNull(c.picking)
        assertFalse(
            c.openTrip(
                SportsTripRequest(
                    2,
                    false,
                    "nowhere",
                    at(7.0, 46.0),
                    "Base",
                    at(7.0, 46.0099),
                    "Top",
                    downOnly = false,
                ),
            ),
        )
        assertFalse(c.openTrip(SportsTripRequest.toPlace(false, at(8.5, 46.0), "Far")))
    }
}
