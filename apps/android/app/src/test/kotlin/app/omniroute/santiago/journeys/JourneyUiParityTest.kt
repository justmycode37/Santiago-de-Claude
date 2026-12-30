package app.omniroute.santiago.journeys

import android.Manifest
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.system.Fix
import app.omniroute.santiago.ui.ResultsScreen
import app.omniroute.santiago.ui.SantiagoTheme
import java.time.Instant
import kante.v1.ChangeStop
import kante.v1.Compass
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Mode
import kante.v1.OtherRide
import kante.v1.OtherWay
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Quay
import kante.v1.QuaySide
import kante.v1.RideLeg
import kante.v1.SideOf
import kante.v1.StopCall
import kante.v1.WalkKind
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class JourneyUiParityTest {
    @get:Rule val ui = createEmptyComposeRule()
    @get:Rule val journeyRules = app.omniroute.santiago.kante.SharedRules.use()
    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun badgeEdgeColorAndChainModeIconMatchWebRules() {
        val white = colorsOf(0xFFFFFF)
        val black = colorsOf(0x000000)
        val yellow = colorsOf(0xFDC210)
        val sbbRed = colorsOf(0xEB0000)

        assertNotNull(badgeEdgeColor(white, dark = false))
        assertNull(badgeEdgeColor(white, dark = true))
        assertNull(badgeEdgeColor(black, dark = false))
        assertNotNull(badgeEdgeColor(black, dark = true))
        assertNull(badgeEdgeColor(yellow, dark = false))
        assertNull(badgeEdgeColor(yellow, dark = true))
        assertNull(badgeEdgeColor(sbbRed, dark = false))
        assertNull(badgeEdgeColor(sbbRed, dark = true))

        val ic = testLine(Mode.MODE_RAIL, "IC", "1", "SBB")
        val sBahn = testLine(Mode.MODE_RAIL, "S", "3", "SBB")
        val tram = testLine(Mode.MODE_TRAM, "T", "9", "BERNMOBIL")
        val bus = testLine(Mode.MODE_BUS, "B", "12", "BERNMOBIL")
        assertFalse(showChainModeIcon(ic, lineLabel(ic)))
        assertFalse(showChainModeIcon(sBahn, lineLabel(sBahn)))
        assertTrue(showChainModeIcon(tram, lineLabel(tram)))
        assertTrue(showChainModeIcon(bus, lineLabel(bus)))
    }

    @Test
    fun aCancelledFallbackKeepsItsWarningWithoutARecommendation() {
        val cancelled = trip("cancelled", ride("ic", 300, 1200) { setCancelled(true) })
        val plan = offer(cancelled).toBuilder().setChoice(kante.v1.Choice.newBuilder().setBest(cancelled.id)).build()
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = false) {
                    JourneyResults(
                        plan = plan,
                        onSelect = {},
                        selected = cancelled,
                        preferences = kante.v1.Choose.newBuilder().setWindowS(600).setLessWalking(true).build(),
                    )
                }
            }
        }
        ui.onAllNodesWithText("Cancelled", substring = true).onFirst().assertIsDisplayed()
        ui.onAllNodesWithText("Recommended", substring = true).assertCountEquals(0)
        ui.onAllNodesWithText("min walking", substring = true).onFirst().assertIsDisplayed()
    }

    @Test
    fun resultsTabsSelectionAndOnboardCardMatchMobileWeb() {
        val icLeg =
            ride("ic1", 300, 1200) {
                setLine(testLine(Mode.MODE_RAIL, "IC", "1", "SBB"))
                setHeadsign("Zürich HB")
                setFrom(
                    testCall("Bern", 1, dep = 300).toBuilder().apply {
                        setQuay(quay.toBuilder().setLabel("7"))
                    },
                )
                setTo(testCall("Zürich HB", 4, arr = 1200))
            }
        val first = trip("trip-pt", icLeg)
        val walkOnly =
            trip(
                "trip-walk",
                walk(300, 900, WalkKind.WALK_KIND_DIRECT) { setDistanceM(1100) },
            )
        val plan = offer(first, direct = walkOnly)
        var selectedJourney: Journey? = null
        var onboardClicked = false

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = false) {
                    JourneyResults(
                        plan = plan,
                        onSelect = { selectedJourney = it },
                        selected = first,
                        onOnboard = { onboardClicked = true },
                        onOptions = {},
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }
        ui.waitForIdle()

        // Selected PT tab, selected journey card and Already on board card are shown
        ui.onNodeWithContentDescription("Public transport, 15 min").assertIsSelected()
        ui.onAllNodes(isSelected()).assertCountEquals(2)
        ui.onNodeWithText("Already on board?").assertIsDisplayed().performClick()
        assertTrue(onboardClicked)

        // Switching to the On foot tab shows the walk-only card and selects it on tap
        ui.onNodeWithContentDescription("On foot, 15 min").assertIsDisplayed().performClick()
        ui.waitForIdle()
        ui.onNodeWithContentDescription("On foot, 15 min").assertIsSelected()
        ui.onNodeWithText("Walking directions").assertIsDisplayed().performClick()
        assertEquals("trip-walk", selectedJourney?.id)
    }

    @Test
    fun detailsHeaderPinnedFooterAndExpandableRowsWork() {
        val altRide =
            OtherWay.newBuilder()
                .setDep(T + 360)
                .setArr(T + 1260)
                .setRide(
                    OtherRide.newBuilder()
                        .setLine(testLine(Mode.MODE_TRAM, "T", "10", "BERNMOBIL"))
                        .setHeadsign("Ostermundigen")
                        .setBoard(testCall("Bern", 1, dep = 360))
                        .setAlight(testCall("Zytglogge", 3, arr = 1260)),
                )
                .build()
        val accessWalk =
            walk(0, 240, WalkKind.WALK_KIND_ACCESS) {
                setDistanceM(280)
                addSteps(
                    WalkStep.newBuilder()
                        .setText("Head east on Bahnhofplatz")
                        .setKind(WalkStepKind.WALK_STEP_KIND_WALK),
                )
                addSteps(WalkStep.newBuilder().setText("Arrive at Bern").setKind(WalkStepKind.WALK_STEP_KIND_ARRIVE))
            }
        val mainRide =
            ride("ic1", 300, 1500) {
                setLine(testLine(Mode.MODE_RAIL, "IC", "8", "SBB"))
                setHeadsign("Romanshorn")
                setFrom(
                    testCall("Bern", 1, dep = 300).toBuilder().apply {
                        setQuay(quay.toBuilder().setLabel("7").setSectors("A-D"))
                    },
                )
                addIntermediate(testCall("Olten", 2, dep = 900, arr = 840))
                setTo(testCall("Zürich HB", 4, arr = 1500))
                addOtherWays(altRide)
            }
        val journey = trip("detail-1", accessWalk, mainRide)
        var startClicked = false
        var savedClicked = false

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = false) {
                    JourneyDetails(
                        journey = journey,
                        onBack = {},
                        actions =
                            JourneyActions(
                                onFollow = { startClicked = true },
                                onShare = {},
                                onSave = { savedClicked = true },
                                onTickets = {},
                            ),
                        from = "Waisenhausplatz",
                        to = "Zürich HB",
                        fare = { Text("CHF 25.50") },
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }
        ui.waitForIdle()

        // Pinned footer controls + fare slot
        ui.onNodeWithText("Start").assertIsDisplayed().performClick()
        assertTrue(startClicked)
        ui.onNodeWithContentDescription("Save journey").assertIsDisplayed().performClick()
        assertTrue(savedClicked)
        ui.onNodeWithContentDescription("Share journey").assertIsDisplayed()
        ui.onNodeWithContentDescription("Get a ticket for this journey on sbb.ch").assertIsDisplayed()
        ui.onNodeWithText("CHF 25.50").assertIsDisplayed()

        // Expand intermediate stops
        ui.onNodeWithText("Olten").assertDoesNotExist()
        ui.onAllNodesWithText("2 stops", substring = true).onFirst().performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Olten").assertIsDisplayed()

        // Expand walking directions
        ui.onNodeWithText("Head east on Bahnhofplatz").assertDoesNotExist()
        ui.onNodeWithText("Walking directions (2)").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Head east on Bahnhofplatz").assertIsDisplayed()
        ui.onNodeWithText("Hide directions").assertIsDisplayed()

        // Expand other ways
        ui.onNodeWithText("Each gets you there about as soon").assertDoesNotExist()
        ui.onNodeWithText("Or").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Each gets you there about as soon").assertIsDisplayed()
    }

    @Test
    fun darkRtlAndLargeFontScaleStayUsableWithTransferLadder() {
        val stopA =
            ChangeStop.newBuilder()
                .setAlight(testCall("Bärenplatz", 2, arr = 600))
                .setBoard(testCall("Bärenplatz", 2, dep = 720))
                .setSpareS(120)
                .setPlanned(true)
                .setWalkS(0)
                .build()
        val stopB =
            ChangeStop.newBuilder()
                .setAlight(testCall("Zytglogge", 3, arr = 660))
                .setBoard(testCall("Zytglogge", 3, dep = 780))
                .setSpareS(120)
                .setPlanned(false)
                .setWalkS(0)
                .build()
        val r1 =
            ride("t6", 300, 660) {
                setLine(testLine(Mode.MODE_TRAM, "T", "6", "BERNMOBIL"))
                setHeadsign("Worb Dorf")
                addChangeStops(stopA)
                addChangeStops(stopB)
            }
        val r2 =
            ride("t9", 720, 1200) {
                setLine(testLine(Mode.MODE_TRAM, "T", "9", "BERNMOBIL"))
                setHeadsign("Wabern")
            }
        val journey = trip("ladder-trip", r1, r2)

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = true) {
                    CompositionLocalProvider(
                        LocalLayoutDirection provides LayoutDirection.Rtl,
                        LocalDensity provides Density(density = 1f, fontScale = 1.6f),
                    ) {
                        JourneyDetails(
                            journey = journey,
                            onBack = {},
                            actions = JourneyActions(onFollow = {}, onSave = {}, onTickets = {}),
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithText("Start").assertIsDisplayed()
        ui.onNodeWithText("Bärenplatz").assertIsDisplayed()
        ui.onNodeWithText("Planned").assertIsDisplayed()
    }

    private fun awaitFrenchDictionary() {
        val engine = AppLocalization.engine(host.get())
        ui.waitUntil(5_000) {
            val snap = engine.state.value
            snap.language == "fr" && !snap.loading
        }
        ui.waitForIdle()
    }

    @Test
    @Config(qualifiers = "w411dp-h892dp-mdpi")
    fun resultsScreenGatingInFrenchHidesDuplicateOptionsAndOnboardWhenManualAndNoLocation() {
        val activity = host.get()
        val bern =
            Place.newBuilder()
                .setId("st:bern")
                .setName("Bern")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(46.9487, 7.4392))
                .build()
        val zurich =
            Place.newBuilder()
                .setId("st:zh")
                .setName("Zürich HB")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(47.3782, 8.5402))
                .build()
        val leg =
            ride("ic1", 300, 3900) {
                setLine(testLine(Mode.MODE_RAIL, "IC", "1", "SBB"))
                setHeadsign("St. Gallen")
                setFrom(testCall("Bern", 1, dep = 300))
                setTo(testCall("Zürich HB", 4, arr = 3900))
            }
        val first = trip("trip-1", leg)
        val model =
            Planner(activity.application).apply {
                ready = true
                origin = bern
                destination = zurich
                plannedFrom = bern
                plannedTo = zurich
                plan = offer(first)
                active = first
                sheetFraction = 0.52f
            }

        activity.setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "fr", dark = false) {
                    ResultsScreen(model = model, modifier = Modifier.fillMaxSize())
                }
            }
        }
        awaitFrenchDictionary()

        // Half sheet at 411dp with manual origin and no location: planner already shows Options and time
        ui.onNodeWithText("Options").assertDoesNotExist()
        ui.onNodeWithText("Déjà à bord?").assertDoesNotExist()
        ui.onNodeWithContentDescription("Date et heure").assertDoesNotExist()
        ui.onNodeWithContentDescription("Mode de déplacement").assertDoesNotExist()
        ui.onNodeWithContentDescription("Fermer le trajet").assertIsDisplayed()

        // Full sheet at 411dp hides the planner bar, so sheet restores Options and Date and time access
        ui.runOnIdle { model.sheetFraction = 0.97f }
        ui.waitForIdle()
        ui.onNodeWithText("Options").assertIsDisplayed()
        ui.onNodeWithContentDescription("Date et heure").assertIsDisplayed()
        ui.onNodeWithContentDescription("Mode de déplacement").assertDoesNotExist()
        ui.onNodeWithContentDescription("Fermer le trajet").assertIsDisplayed()
        ui.onNodeWithText("Déjà à bord?").assertDoesNotExist()

        // Clearing origin and supplying current location unlocks Already on board?
        Shadows.shadowOf(activity.application).grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        ui.runOnIdle {
            model.origin = null
            model.fix = Fix(coord(46.9487, 7.4392), 10f, SystemClock.elapsedRealtime(), null, null)
        }
        ui.waitForIdle()
        ui.onNodeWithText("Déjà à bord?").assertIsDisplayed()
        ui.onNodeWithContentDescription("Date et heure").performClick()
        ui.runOnIdle { assertEquals(Panel.Time, model.panel) }
    }

    @Test
    fun frenchResultsDelaySpeechTimeButtonAndYesterdayDateHeader() {
        val yesterdayDep =
            Instant.ofEpochSecond(EngineClock.nowS().toLong())
                .atZone(swissZone)
                .toLocalDate()
                .minusDays(1)
                .atTime(10, 0)
                .atZone(swissZone)
                .toEpochSecond()
                .toInt()
        val lateFrom =
            StopCall.newBuilder()
                .setQuay(
                    Quay.newBuilder().setStationName("Bern").setStationId("st:bern").setId("bern:7").setLabel("7"),
                )
                .setSeq(1)
                .setAimedDep(yesterdayDep)
                .setDep(yesterdayDep + 60)
                .setLive(true)
                .build()
        val lateRide =
            Leg.newBuilder()
                .setRide(
                    RideLeg.newBuilder()
                        .setTripId("ic-late")
                        .setServiceDate("20261216")
                        .setLine(testLine(Mode.MODE_RAIL, "IC", "1", "SBB"))
                        .setHeadsign("Zürich HB")
                        .setFrom(lateFrom)
                        .setTo(
                            StopCall.newBuilder()
                                .setQuay(
                                    Quay.newBuilder()
                                        .setStationName("Zürich HB")
                                        .setStationId("st:zh")
                                        .setId("zh:12")
                                        .setLabel("12"),
                                )
                                .setSeq(2)
                                .setAimedArr(yesterdayDep + 3600)
                                .setArr(yesterdayDep + 3600),
                        ),
                )
                .build()
        // Past services show "Left … ago" only. Pair yesterday's service with
        // a live departure so the assertions exercise both states.
        val yesterdayTrip = trip("yesterday", lateRide)
        val dep = EngineClock.nowS().toInt() + 300
        val upcoming =
            lateRide.ride
                .toBuilder()
                .setTripId("ic-current")
                .setFrom(lateFrom.toBuilder().setAimedDep(dep).setDep(dep + 120))
                .setTo(lateRide.ride.to.toBuilder().setAimedArr(dep + 3600).setArr(dep + 3600))
        val lateTrip = trip("late-1", Leg.newBuilder().setRide(upcoming).build())
        var timeClicked = false

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "fr", dark = false) {
                    JourneyResults(
                        plan = offer(yesterdayTrip, lateTrip),
                        onSelect = {},
                        onTime = { timeClicked = true },
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }
        awaitFrenchDictionary()

        ui.onNodeWithContentDescription("2 minutes de retard").assertExists()
        ui.onNodeWithContentDescription("2 minutes late").assertDoesNotExist()
        ui.onNodeWithText("Hier").assertIsDisplayed()
        ui.onNodeWithContentDescription("Date et heure").performClick()
        assertTrue(timeClicked)
    }

    @Test
    fun frenchDetailsSideTextDirectionAndCrossStationTransfer() {
        val tramRide =
            ride("t9", 300, 900) {
                setLine(testLine(Mode.MODE_TRAM, "T", "9", "BERNMOBIL"))
                setHeadsign("Wabern")
                setTowards("Hirschengraben")
                setBearing(90f)
                setFrom(
                    testCall("Bern", 1, dep = 300).toBuilder().apply {
                        setQuay(
                            quay
                                .toBuilder()
                                .setLabel("B")
                                .setSide(
                                    QuaySide.newBuilder()
                                        .setSide(Compass.COMPASS_E)
                                        .setOf(SideOf.SIDE_OF_TRAM_TRACK)
                                        .setStreet("Bahnhofplatz")
                                        .setText("east side of Bahnhofplatz"),
                                ),
                        )
                    },
                )
                setTo(testCall("Zytglogge", 3, arr = 900))
            }
        val crossTransfer =
            trip(
                "detail-fr",
                tramRide,
                walk(900, 0),
                ride("s3", 1200, 1800) {
                    setLine(testLine(Mode.MODE_BUS, "B", "12", "VBZ"))
                    setHeadsign("Länggasse")
                    setFrom(
                        testCall("Bern, Zytglogge", 1, dep = 1200).toBuilder().apply {
                            setQuay(quay.toBuilder().setLabel("A"))
                        },
                    )
                    setTo(testCall("Länggasse", 4, arr = 1800))
                },
            )

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "fr", dark = false) {
                    JourneyDetails(
                        journey = crossTransfer,
                        onBack = {},
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }
        awaitFrenchDictionary()

        ui.onNodeWithText("Côté est de Bahnhofplatz").assertIsDisplayed()
        ui.onNodeWithContentDescription("Part vers l’est").assertExists()
        ui.onNodeWithText("Correspondance vers", substring = true).assertIsDisplayed()
        ui.onNodeWithText("Modifier →", substring = true).assertDoesNotExist()
    }
}
