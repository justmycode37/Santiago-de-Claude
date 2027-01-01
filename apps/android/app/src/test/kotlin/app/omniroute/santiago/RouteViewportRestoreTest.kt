package app.omniroute.santiago

import android.Manifest
import android.app.Application
import android.os.Bundle
import android.os.Looper
import android.os.SystemClock
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.chosen
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.swissZone
import app.omniroute.santiago.journeys.testLine
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.localClient
import app.omniroute.santiago.map.Bounds
import app.omniroute.santiago.map.CameraState
import app.omniroute.santiago.map.shouldReleaseRouteFit
import app.omniroute.santiago.map.usable
import app.omniroute.santiago.sharing.buildShare
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Preferences
import app.omniroute.santiago.storage.TaskStore
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.storage.savePage
import app.omniroute.santiago.system.Fix
import java.io.IOException
import java.time.LocalDate
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.Quay
import kante.v1.StopCall
import kante.v1.Trip
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import santiago.android.v1.SessionSnapshot

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class RouteViewportRestoreTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()
    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val bern = station("Bern", "7000", 46.9487, 7.4392)
    private val zurich = station("Zürich HB", "3000", 47.3782, 8.5402)
    private val basel = station("Basel SBB", "0000", 47.5474, 7.5896)
    private val olten = station("Olten", "0218", 47.3519, 7.9077)
    private val routeMidpoint = coord(47.1635, 7.9897)
    private val crossBorderMunich = coord(48.1402, 11.5583)

    private val baseTime = (System.currentTimeMillis() / 1000).toInt()
    private val returnEmptyPlan = AtomicBoolean(false)
    private val sent = java.util.concurrent.ConcurrentLinkedQueue<PlanRequest>()
    private lateinit var model: Planner

    private fun station(name: String, id: String, lat: Double, lon: Double): Place =
        Place.newBuilder()
            .setName(name)
            .setId("st:Parentch:1:sloid:$id")
            .setPos(coord(lat, lon))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .build()

    private fun quay(place: Place, label: String): Quay =
        Quay.newBuilder()
            .setStationName(place.name)
            .setStationId(place.id)
            .setId(place.id.removePrefix("st:Parent") + ":0:" + label)
            .setPos(place.pos)
            .setLabel(label)
            .build()

    private fun journeyOffer(
        originPlace: Place = bern,
        destPlace: Place = zurich,
        id: String = "trip-1",
    ): PlanResponse {
        val leg =
            ride("test-ic-$id", baseTime + 900 - T, baseTime + 4300 - T) {
                setLine(testLine(Mode.MODE_RAIL, "IC", "1", "SBB"))
                setHeadsign(destPlace.name)
                setServiceDate(LocalDate.now(swissZone).toString())
                setFrom(from.toBuilder().setQuay(quay(originPlace, "7")))
                setTo(to.toBuilder().setQuay(quay(destPlace, "12")))
            }
        return PlanResponse.newBuilder()
            .setFrom(originPlace)
            .setTo(destPlace)
            .addJourneys(trip(id, leg))
            .build()
            .chosen()
    }

    private val offlineClient by lazy {
        localClient { method, bytes ->
            when (val name = method) {
                "Plan" -> {
                    val parsed = PlanRequest.parseFrom(bytes)
                    sent.add(parsed)
                    if (returnEmptyPlan.get()) {
                        PlanResponse.newBuilder().setFrom(bern).setTo(zurich).build()
                    } else {
                        val dest =
                            when (parsed.to.id) {
                                basel.id -> basel
                                bern.id -> bern
                                else -> zurich
                            }
                        val start = if (parsed.from.pos == zurich.pos) zurich else bern
                        val answer = journeyOffer(start, dest, id = "${start.name}-${dest.name}")
                        if (parsed.choose.windowS > 0)
                            answer.toBuilder().setChoice(answer.choice.toBuilder().setRanked(true)).build()
                        else answer
                    }
                }
                else -> throw IOException("No fixture for $name")
            }
        }
    }

    private fun newPlanner(): Planner =
        Planner(app, offlineClient).apply {
            ready = true
            settings.completeIntro()
        }

    private fun seedStorage(values: Map<String, String>) {
        assertTrue(app.getSharedPreferences("santiago.shared", 0).edit().clear().commit())
        val storage = NativeStorage(app)
        values.forEach { (key, value) -> storage[key] = value }
    }

    private fun awaitPlanDone(planner: Planner = model, expectPlan: Boolean = true) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(12)
        while (
            (planner.loading || (expectPlan && planner.plan == null && planner.planError == null)) &&
                System.nanoTime() < deadline
        ) {
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(10)
        }
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse("Plan job should have completed", planner.loading)
        if (expectPlan) {
            assertNull(planner.planError)
            assertNotNull(planner.plan)
        }
    }

    private fun simulateCameraIdle(
        planner: Planner,
        point: Coord,
        zoom: Double,
        bearing: Double = 0.0,
        tilt: Double = 0.0,
    ) {
        planner.center = point
        planner.zoom = zoom
        planner.bearing = bearing
        planner.tilt = tilt
    }

    private fun routeBounds(): Bounds =
        Bounds().apply {
            add(bern.pos)
            add(zurich.pos)
        }

    @Before
    fun setup() {
        assertTrue(app.getSharedPreferences("santiago.shared", 0).edit().clear().commit())
        shadowOf(app)
            .denyPermissions(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION,
            )
        returnEmptyPlan.set(false)
        model = newPlanner()
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) {
            model.home()
            model.discardTask()
        }
    }

    @Test
    fun closingDetailsFromBernZurichRestoresPriorStationViewportWithTiltBearingAndZoom() {
        simulateCameraIdle(model, bern.pos, zoom = 15.5, bearing = 127.0, tilt = 42.0)

        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        val resultsFit = requireNotNull(model.camera)
        assertTrue(resultsFit.fit)
        assertEquals(RouteReturnViewport(bern.pos, 15.5, 127.0, 42.0), model.routeReturnViewport)

        // Simulate MapSurface settling onto the zoomed-out Bern -> Zurich route overview.
        simulateCameraIdle(model, routeMidpoint, zoom = 7.6, bearing = 0.0, tilt = 0.0)
        val cameraState = CameraState(Bundle())
        cameraState.record(resultsFit, 1080, 2400, 184f, routeBounds = routeBounds(), trackFit = true)

        model.details(requireNotNull(model.active))
        val detailsFit = requireNotNull(model.camera)
        assertTrue(detailsFit.fit)
        assertEquals(RouteReturnViewport(bern.pos, 15.5, 127.0, 42.0), model.routeReturnViewport)
        cameraState.record(detailsFit, 1080, 2400, 184f, routeBounds = routeBounds(), trackFit = true)

        model.closeResults()

        assertNull(model.panel)
        assertNull(model.origin)
        assertNull(model.destination)
        assertNull(model.active)
        assertNull(model.plan)
        assertNull(model.waitingFor)
        assertNull(model.routeReturnViewport)
        assertNull(runBlocking { withTimeoutOrNull(30) { model.effects.first() } })

        val restored = requireNotNull(model.camera)
        assertTrue(restored.id > detailsFit.id)
        assertFalse(restored.fit)
        assertTrue(restored.animate)
        assertFalse(restored.revealOnly)
        assertEquals(bern.pos, restored.target)
        assertEquals(15.5, requireNotNull(restored.zoom), 0.0)
        assertEquals(127.0, requireNotNull(restored.bearing), 0.0)
        assertEquals(42.0, requireNotNull(restored.tilt), 0.0)

        // Restore command takes precedence over route-fit release and clears stored route bounds.
        assertFalse(
            shouldReleaseRouteFit(
                command = restored,
                hasAutoFit = cameraState.hasAutoFit(),
                hasRouteBounds = cameraState.routeFitBounds() != null,
                emptyMainMap = true,
                vehicleActive = false,
                shapeJobsPending = false,
            ),
        )
        cameraState.record(restored, 1080, 2400, 88f)
        assertFalse(cameraState.hasAutoFit())
        assertNull(cameraState.routeFitBounds())

        // Subsequent reset does not emit a duplicate camera move.
        model.resetRoute()
        assertEquals(restored.id, model.camera?.id)
    }

    @Test
    fun closingResultsAndBackFromResultsRestorePriorViewportWithoutDuplicateMove() {
        simulateCameraIdle(model, bern.pos, zoom = 16.0, bearing = 45.0, tilt = 25.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        simulateCameraIdle(model, routeMidpoint, zoom = 7.7)

        model.closeResults()
        val afterClose = requireNotNull(model.camera)
        assertFalse(afterClose.fit)
        assertEquals(bern.pos, afterClose.target)
        assertEquals(16.0, requireNotNull(afterClose.zoom), 0.0)
        assertEquals(45.0, requireNotNull(afterClose.bearing), 0.0)
        assertEquals(25.0, requireNotNull(afterClose.tilt), 0.0)

        // Now exercise Details -> Back -> Results (stay fitted) -> Back -> plain map (restore once).
        simulateCameraIdle(model, olten.pos, zoom = 15.0, bearing = 90.0, tilt = 30.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        simulateCameraIdle(model, routeMidpoint, zoom = 7.7)
        model.details(requireNotNull(model.active))
        assertEquals(Panel.Details, model.panel)

        assertTrue(model.back())
        assertEquals(Panel.Results, model.panel)
        val backToResults = requireNotNull(model.camera)
        assertTrue(backToResults.fit)
        assertEquals(RouteReturnViewport(olten.pos, 15.0, 90.0, 30.0), model.routeReturnViewport)

        assertTrue(model.back())
        assertNull(model.panel)
        assertNull(model.active)
        assertNull(model.plan)
        val afterBack = requireNotNull(model.camera)
        assertTrue(afterBack.id > backToResults.id)
        assertFalse(afterBack.fit)
        assertEquals(olten.pos, afterBack.target)
        assertEquals(15.0, requireNotNull(afterBack.zoom), 0.0)
        assertEquals(90.0, requireNotNull(afterBack.bearing), 0.0)
        assertEquals(30.0, requireNotNull(afterBack.tilt), 0.0)

        // Tapping PlannerBar's Close chip afterwards clears endpoints without a second move.
        model.resetRoute()
        assertEquals(afterBack.id, model.camera?.id)
        assertNull(model.origin)
        assertNull(model.destination)
    }

    @Test
    fun clearingDestinationViaHomeRestoresPriorViewport() {
        simulateCameraIdle(model, bern.pos, zoom = 15.4, bearing = 12.0, tilt = 18.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        simulateCameraIdle(model, routeMidpoint, zoom = 7.6)

        // Matches PlannerBar's destination clear button (model.home(); model.destination = null).
        model.home()
        model.destination = null

        val restored = requireNotNull(model.camera)
        assertFalse(restored.fit)
        assertEquals(bern.pos, restored.target)
        assertEquals(15.4, requireNotNull(restored.zoom), 0.0)
        assertEquals(12.0, requireNotNull(restored.bearing), 0.0)
        assertEquals(18.0, requireNotNull(restored.tilt), 0.0)
    }

    @Test
    fun replanningSwapTimeBoardAndOverlaysKeepOriginalPreRouteViewport() {
        simulateCameraIdle(model, bern.pos, zoom = 15.2, bearing = 20.0, tilt = 15.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        simulateCameraIdle(model, routeMidpoint, zoom = 7.6)

        model.swap()
        awaitPlanDone()
        simulateCameraIdle(model, routeMidpoint, zoom = 7.8)

        model.updateTime(T + 3_600, arrive = false)
        awaitPlanDone()
        simulateCameraIdle(model, routeMidpoint, zoom = 7.5)

        model.details(requireNotNull(model.active))
        model.push(Panel.Time)
        assertTrue(model.back())
        assertEquals(Panel.Details, model.panel)

        // Visiting a station board from Details and backing out re-fits Details and keeps Bern return.
        model.show(zurich)
        assertTrue(model.panel is Panel.Board)
        assertTrue(model.back())
        assertEquals(Panel.Details, model.panel)
        assertTrue(requireNotNull(model.camera).fit)

        model.closeResults()
        val restored = requireNotNull(model.camera)
        assertFalse(restored.fit)
        assertEquals(bern.pos, restored.target)
        assertEquals(15.2, requireNotNull(restored.zoom), 0.0)
        assertEquals(20.0, requireNotNull(restored.bearing), 0.0)
        assertEquals(15.0, requireNotNull(restored.tilt), 0.0)
    }

    @Test
    fun initializedStartPointAndCrossBorderViewportsRestoreWithoutClamping() {
        seedStorage(mapOf("onboarding" to "done", "lastLocation" to "[7.4474,46.948]"))
        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        val started = Planner(app, offlineClient)
        runBlocking { started.initialize(app) }
        assertTrue(started.ready)
        assertEquals(15.0, started.zoom, 0.0)

        started.library.remember(zurich, bern)
        started.startFromHistory(started.library.recents.single())
        awaitPlanDone(started)
        assertEquals(zurich.id, sent.single().to.id)
        started.details(requireNotNull(started.active))
        started.closeResults()

        val restoredStart = requireNotNull(started.camera)
        assertFalse(restoredStart.fit)
        assertEquals(coord(46.948, 7.4474), restoredStart.target)
        assertEquals(15.0, requireNotNull(restoredStart.zoom), 0.0)
        started.home()

        // Cross-border viewport outside withinSwissMap (45.6..48.0, 5.7..10.7) yet still usable
        // and within MapSurface's camera target bounds (44.9..48.6, 4.5..12.2) is preserved verbatim.
        assertFalse(crossBorderMunich.inSwitzerland())
        assertTrue(crossBorderMunich.usable())
        simulateCameraIdle(model, crossBorderMunich, zoom = 14.2, bearing = 310.0, tilt = 22.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        simulateCameraIdle(model, routeMidpoint, zoom = 7.6)

        model.closeResults()
        val restoredCrossBorder = requireNotNull(model.camera)
        assertFalse(restoredCrossBorder.fit)
        assertEquals(crossBorderMunich, restoredCrossBorder.target)
        assertEquals(14.2, requireNotNull(restoredCrossBorder.zoom), 0.0)
        assertEquals(310.0, requireNotNull(restoredCrossBorder.bearing), 0.0)
        assertEquals(22.0, requireNotNull(restoredCrossBorder.tilt), 0.0)
    }

    @Test
    fun standaloneTripInfoRestoresPriorViewportWhileBoardTripReturnsToBoard() {
        val sampleTrip =
            Trip.newBuilder()
                .setTripId("ic-1")
                .setServiceDate("2027-01-15")
                .setLine(testLine(Mode.MODE_RAIL, "IC", "1", "SBB"))
                .setHeadsign("Zürich HB")
                .addCalls(StopCall.newBuilder().setSeq(1).setQuay(quay(bern, "7")))
                .addCalls(StopCall.newBuilder().setSeq(2).setQuay(quay(zurich, "12")))
                .build()

        // Standalone TripInfo over plain map.
        simulateCameraIdle(model, bern.pos, zoom = 15.8, bearing = 10.0, tilt = 35.0)
        model.ride(sampleTrip.tripId, sampleTrip.serviceDate)
        model.trip = sampleTrip
        model.move(fit = true)
        simulateCameraIdle(model, routeMidpoint, zoom = 7.6)

        assertTrue(model.back())
        assertNull(model.panel)
        assertNull(model.trip)
        val restored = requireNotNull(model.camera)
        assertFalse(restored.fit)
        assertEquals(bern.pos, restored.target)
        assertEquals(15.8, requireNotNull(restored.zoom), 0.0)
        assertEquals(10.0, requireNotNull(restored.bearing), 0.0)
        assertEquals(35.0, requireNotNull(restored.tilt), 0.0)

        // TripInfo opened from a station board returns to the board station, not plain-map restore.
        model.show(zurich)
        model.ride(sampleTrip.tripId, sampleTrip.serviceDate)
        model.trip = sampleTrip
        model.move(fit = true)
        assertTrue(model.back())
        assertTrue(model.panel is Panel.Board)
        assertEquals(zurich.pos, model.camera?.target)
        assertNull(model.routeReturnViewport)
    }

    @Test
    fun failedFirstRouteAvoidsUnneededMoveWhileFailedReplacementStillRestores() {
        simulateCameraIdle(model, bern.pos, zoom = 15.0)
        val before = model.camera
        returnEmptyPlan.set(true)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone(expectPlan = false)
        assertEquals("No connections found", model.planError)
        assertEquals(before, model.camera)

        model.closeResults()
        assertEquals(before, model.camera)

        // Once route 1 auto-fitted, a failing replacement route still restores the pre-route viewport.
        returnEmptyPlan.set(false)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        val fitId = requireNotNull(model.camera).id
        simulateCameraIdle(model, routeMidpoint, zoom = 7.6)

        returnEmptyPlan.set(true)
        model.choose(basel)
        awaitPlanDone(expectPlan = false)
        assertEquals(fitId, model.camera?.id)

        model.closeResults()
        val restored = requireNotNull(model.camera)
        assertTrue(restored.id > fitId)
        assertFalse(restored.fit)
        assertEquals(bern.pos, restored.target)
        assertEquals(15.0, requireNotNull(restored.zoom), 0.0)
    }

    @Test
    fun rapidSecondRouteBeforeIdleCapturesRestoredViewportNotStaleRouteMidpoint() {
        simulateCameraIdle(model, bern.pos, zoom = 15.6, bearing = 64.0, tilt = 28.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        simulateCameraIdle(model, routeMidpoint, zoom = 7.6)

        model.closeResults()
        // Intentionally do not simulate onCameraChanged before starting route 2.
        model.origin = bern
        model.choose(basel)
        awaitPlanDone()
        assertEquals(RouteReturnViewport(bern.pos, 15.6, 64.0, 28.0), model.routeReturnViewport)

        model.closeResults()
        val restored = requireNotNull(model.camera)
        assertEquals(bern.pos, restored.target)
        assertEquals(15.6, requireNotNull(restored.zoom), 0.0)
        assertEquals(64.0, requireNotNull(restored.bearing), 0.0)
        assertEquals(28.0, requireNotNull(restored.tilt), 0.0)
    }

    @Test
    fun manualGestureAfterRouteFitRetainsUserViewportOnCloseAndBack() {
        simulateCameraIdle(model, bern.pos, zoom = 15.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        val fitId = requireNotNull(model.camera).id

        model.mapGesture()
        simulateCameraIdle(model, olten.pos, zoom = 14.5)
        model.closeResults()
        assertEquals(fitId, model.camera?.id)

        // Same preservation when leaving Results with Back after panning manually.
        simulateCameraIdle(model, bern.pos, zoom = 15.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        val fitId2 = requireNotNull(model.camera).id

        model.mapGesture()
        simulateCameraIdle(model, olten.pos, zoom = 14.5)
        assertTrue(model.back())
        assertNull(model.panel)
        assertEquals(fitId2, model.camera?.id)
    }

    @Test
    fun deliberateFocusLocateAndVehicleExplorerPreserveTheirCameraOnClose() {
        // 1. Deliberate leg focus on Details (starts at Olten so Bern leg focus is distinct).
        simulateCameraIdle(model, olten.pos, zoom = 14.5)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        model.details(requireNotNull(model.active))
        model.focusLeg(0)
        val focused = requireNotNull(model.camera)
        assertFalse(focused.fit)
        assertEquals(bern.pos, focused.target)
        assertEquals(16.0, requireNotNull(focused.zoom), 0.0)

        model.closeResults()
        assertEquals(focused.id, model.camera?.id)
        assertEquals(bern.pos, model.camera?.target)

        // 2. Explicit Locate.Center while on Results keeps both camera and lockPosition.
        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        simulateCameraIdle(model, bern.pos, zoom = 15.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        model.position(Fix(olten.pos, 10f, SystemClock.elapsedRealtime(), null, null))
        model.locate(Locate.Center)
        val located = requireNotNull(model.camera)
        assertTrue(model.lockPosition)
        assertEquals(olten.pos, located.target)

        model.closeResults()
        assertEquals(located.id, model.camera?.id)
        assertTrue(model.lockPosition)
        model.gesture()

        // 3. VehicleExplorer follow/close on Details suppresses route-return override.
        simulateCameraIdle(model, bern.pos, zoom = 15.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        val journey = requireNotNull(model.active)
        model.details(journey)
        val detailsFitId = requireNotNull(model.camera).id
        val firstRide = journey.legsList.first { it.hasRide() }.ride
        model.explorer.followRide(firstRide, journey)
        assertTrue(model.explorer.active)
        assertTrue(model.back()) // exits explorer back to Details
        assertFalse(model.explorer.active)

        model.closeResults()
        assertEquals(detailsFitId, model.camera?.id)
    }

    @Test
    fun exploreUsesTheIdeasExactTimeThenReturnsToTheOriginalSearchRange() {
        model.origin = bern
        model.destination = zurich
        model.updateTime(baseTime + 600, arrive = false, span = 3600)
        awaitPlanDone()
        assertEquals(3600, sent.last().choose.windowS)

        model.position(Fix(olten.pos, 10f, SystemClock.elapsedRealtime(), null, null))
        val explore = Panel.Explore()
        model.push(explore)
        model.exploreDirections(basel, baseTime + 7200, arrive = true)
        awaitPlanDone()
        val request = sent.last()
        assertEquals(baseTime + 7200, request.time)
        assertTrue(request.arriveBy)
        assertEquals(0, request.choose.windowS)

        model.closeResults()
        assertSame(explore, model.panel)
        assertEquals(3600, model.windowS)
        assertEquals(baseTime + 600, model.time)
        assertFalse(model.arriveBy)
    }

    @Test
    fun sportReturnAndFollowRideNavigationAreNeverOverriddenByPlainMapRestore() {
        // 1. Sport directions return to the ski card and its own snapshot camera.
        val skiArea = coord(46.6242, 8.0414)
        simulateCameraIdle(model, skiArea, zoom = 14.0, bearing = 18.0, tilt = 30.0)
        model.settings.addon("ski", true)
        val sport = Panel.Addon("ski")
        model.push(sport)
        model.origin = bern
        model.sportDirections(zurich)
        awaitPlanDone()
        simulateCameraIdle(model, routeMidpoint, zoom = 7.6)

        model.closeResults()
        assertSame(sport, model.panel)
        val sportCamera = requireNotNull(model.camera)
        assertFalse(sportCamera.animate)
        assertEquals(skiArea, sportCamera.target)
        assertEquals(14.0, requireNotNull(sportCamera.zoom), 0.0)
        model.home()

        // 2. FollowRide underneath Results returns to FollowRide with lockPosition + faceForward.
        simulateCameraIdle(model, bern.pos, zoom = 15.0)
        model.origin = bern
        model.destination = zurich
        model.showResults(whileFollowing = true)
        model.move(fit = true)
        val followFitId = requireNotNull(model.camera).id
        model.closeResults()
        assertEquals(Panel.FollowRide, model.panel)
        assertTrue(model.lockPosition && model.faceForward)
        assertEquals(followFitId, model.camera?.id)
        model.home()
        model.gesture()

        // 3. Starting FollowRide from Details clears pre-route return even without a GPS move.
        simulateCameraIdle(model, bern.pos, zoom = 15.0)
        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        model.details(requireNotNull(model.active))
        val detailsFitId = requireNotNull(model.camera).id
        model.push(Panel.FollowRide)
        assertNull(model.routeReturnViewport)
        assertTrue(model.back()) // stops back to Details
        model.closeResults()
        assertEquals(detailsFitId, model.camera?.id)
    }

    @Test
    fun noKnownPriorCameraProcessRestoreUnhandledStackAndHikingKeepFallbacks() {
        // 1. Cold launch without saved startPoint or observed map idle (e.g. cold shared link).
        seedStorage(mapOf("onboarding" to "done"))
        val cold = Planner(app, offlineClient)
        runBlocking { cold.initialize(app) }
        cold.openShared(buildShare(bern, zurich, journeyOffer().journeysList.single()))
        awaitPlanDone(cold)
        val coldFit = requireNotNull(cold.camera)
        assertTrue(coldFit.fit)
        assertNull(cold.routeReturnViewport)

        cold.closeResults()
        assertEquals(coldFit.id, cold.camera?.id)
        assertTrue(shouldReleaseRouteFit(coldFit, true, true, true, false, false))
        cold.home()

        // 2. Process restored directly onto a route keeps tested shouldReleaseRouteFit fallback.
        seedStorage(mapOf("onboarding" to "done", "lastLocation" to "[7.4474,46.948]"))
        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        val store = TaskStore(app)
        val now = System.currentTimeMillis()
        val plan = journeyOffer()
        val savedRoute =
            SessionSnapshot.newBuilder()
                .setKey(store.key)
                .setSavedAtMs(now)
                .setFreshAtMs(now)
                .setCenter(routeMidpoint)
                .setZoom(7.6)
                .setBearing(0.0)
                .setTilt(0.0)
                .setOrigin(bern)
                .setDestination(zurich)
                .setPlannedFrom(bern)
                .setPlannedTo(zurich)
                .setRequest(PlanRequest.newBuilder().setOptions(Preferences().options()))
                .setRoutingPreferences(Preferences().options())
                .setPlan(plan)
                .setSelection(0)
                .setSheetFraction(.52f)
                .addPages(requireNotNull(Panel.Results.savePage()))
                .build()
        runBlocking { store.schedule(savedRoute).join() }

        val restored = Planner(app, offlineClient)
        runBlocking { restored.initialize(app, restoreKey = store.key) }
        assertEquals(Panel.Results, restored.panel)
        assertNull(restored.routeReturnViewport)
        restored.details(requireNotNull(restored.active))
        val restoredDetailsFit = requireNotNull(restored.camera)
        assertTrue(restoredDetailsFit.fit)
        assertNull(restored.routeReturnViewport)

        restored.closeResults()
        assertEquals(restoredDetailsFit.id, restored.camera?.id)
        assertTrue(shouldReleaseRouteFit(restoredDetailsFit, true, true, true, false, false))
        restored.home()
        restored.discardTask()

        // 3. Unhandled stack ([Panel.Details] alone) leaving active non-null on Back does not override camera.
        simulateCameraIdle(model, bern.pos, zoom = 15.0)
        model.details(journeyOffer().journeysList.single())
        val directDetailsFit = requireNotNull(model.camera)
        assertTrue(model.back())
        assertNull(model.panel)
        assertNotNull(model.active)
        assertEquals(directDetailsFit.id, model.camera?.id)
        model.home()

        // 4. Hiking trail fit is not treated as a journey route fit.
        simulateCameraIdle(model, bern.pos, zoom = 15.0)
        model.push(Panel.Addon("hiking"))
        model.move(fit = true)
        val hikeFit = requireNotNull(model.camera)
        assertNull(model.routeReturnViewport)
        assertTrue(model.back())
        assertNull(model.panel)
        assertEquals(hikeFit.id, model.camera?.id)
    }

    @Test
    fun launchShortcutIntoNewRouteAvoidsIntermediateJumpAndStillRestoresOriginalViewport() {
        simulateCameraIdle(model, bern.pos, zoom = 15.3, bearing = 77.0, tilt = 19.0)
        model.library.remember(basel, bern)
        val recentId = model.library.recents.single().id

        model.origin = bern
        model.choose(zurich)
        awaitPlanDone()
        val route1FitId = requireNotNull(model.camera).id
        simulateCameraIdle(model, routeMidpoint, zoom = 7.6)

        // Switching to another route via shortcut must not emit an intermediate restore jump before route 2 fits.
        model.launchShortcut("recent", recentId)
        // (the first route's plan is still there: only the new fit says that the second one has come)
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(12)
        while (model.camera?.id == route1FitId && System.nanoTime() < deadline) {
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(10)
        }
        awaitPlanDone()
        assertEquals(listOf(zurich.id, basel.id), sent.map { it.to.id })
        val route2Fit = requireNotNull(model.camera)
        assertTrue(route2Fit.fit)
        assertEquals("the fit is the very next move", route1FitId + 1, route2Fit.id)

        model.closeResults()
        val restored = requireNotNull(model.camera)
        assertFalse(restored.fit)
        assertEquals(bern.pos, restored.target)
        assertEquals(15.3, requireNotNull(restored.zoom), 0.0)
        assertEquals(77.0, requireNotNull(restored.bearing), 0.0)
        assertEquals(19.0, requireNotNull(restored.tilt), 0.0)
    }

    @Test
    fun withoutThePermissionNoStartGoesBackToTheLastPlace() {
        val home = coord(47.3779, 8.5403)
        fun start(key: String? = null): Planner {
            seedStorage(mapOf("onboarding" to "done", "lastLocation" to "[8.5403,47.3779]"))
            return Planner(app, offlineClient).also { runBlocking { it.initialize(app, key) } }
        }
        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        val before = start()
        assertEquals(home, before.center)
        val saved = before.snapshot()
        runBlocking { TaskStore(app).schedule(saved).join() }

        shadowOf(app).denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        val after = start(saved.key)
        assertTrue("neither the place nor the saved view", metres(home, after.center) > 50_000)
        assertNull(NativeStorage(app)["lastLocation"])

        // The permission can go while the app runs: what is saved then does not lead back either.
        NativeStorage(app)["lastLocation"] = "[8.5403,47.3779]"
        before.forgetLocation()
        assertFalse(before.snapshot().hasCenter())
        before.center = bern.pos
        assertTrue(before.snapshot().hasCenter())
    }
}
